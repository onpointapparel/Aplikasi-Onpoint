-- Moving Average valuation for stock balances.
-- Opening valuation records the current on-hand quantity without changing it.
alter table public.stock
  add column if not exists average_unit_cost numeric(16,4) not null default 0;

create or replace function public.inventory_apply_moving_average()
returns trigger
language plpgsql
set search_path = public
as $$
declare
  v_stock public.stock%rowtype;
  v_new_qty numeric;
  v_new_value numeric;
begin
  select * into v_stock from public.stock
   where tenant_id=new.tenant_id and stock_id=new.stock_id for update;
  if not found then raise exception 'Bahan tidak ditemukan pada tenant aktif.'; end if;

  if new.movement_type = 'PURCHASE' then
    if new.quantity <= 0 or new.unit_cost < 0 then raise exception 'Kuantitas atau harga pembelian tidak valid.'; end if;
    v_new_qty := v_stock.qty + new.quantity;
    v_new_value := (v_stock.qty * v_stock.average_unit_cost) + (new.quantity * new.unit_cost);
    update public.stock set average_unit_cost=case when v_new_qty>0 then round(v_new_value/v_new_qty,4) else 0 end,
      updated_at=now() where tenant_id=new.tenant_id and stock_id=new.stock_id;
    new.total_cost := round(new.quantity * new.unit_cost,2);
  elsif new.movement_type = 'OPENING' then
    if v_stock.qty <= 0 or new.unit_cost <= 0 then raise exception 'Stok awal harus memiliki kuantitas dan harga valid.'; end if;
    if exists(select 1 from public.inventory_movements im where im.tenant_id=new.tenant_id and im.stock_id=new.stock_id) then
      raise exception 'Nilai stok awal hanya dapat ditetapkan sebelum mutasi persediaan pertama.';
    end if;
    update public.stock set average_unit_cost=round(new.unit_cost,4),updated_at=now()
     where tenant_id=new.tenant_id and stock_id=new.stock_id;
    new.quantity := v_stock.qty;
    new.total_cost := round(v_stock.qty * new.unit_cost,2);
  elsif new.movement_type = 'ISSUE' then
    if v_stock.average_unit_cost <= 0 then
      raise exception 'Harga rata-rata stok belum ditetapkan. Tetapkan nilai stok awal atau catat pembelian terlebih dahulu.';
    end if;
    new.unit_cost := v_stock.average_unit_cost;
    new.total_cost := round(new.quantity * new.unit_cost,2);
  elsif new.movement_type = 'RETURN' then
    v_new_qty := v_stock.qty + new.quantity;
    v_new_value := (v_stock.qty * v_stock.average_unit_cost) + (new.quantity * new.unit_cost);
    if v_new_qty > 0 then
      update public.stock set average_unit_cost=round(v_new_value/v_new_qty,4),updated_at=now()
       where tenant_id=new.tenant_id and stock_id=new.stock_id;
    end if;
    new.total_cost := round(new.quantity * new.unit_cost,2);
  end if;
  return new;
end;
$$;

drop trigger if exists trg_inventory_apply_moving_average on public.inventory_movements;
create trigger trg_inventory_apply_moving_average
before insert on public.inventory_movements
for each row execute function public.inventory_apply_moving_average();

create or replace function public.inventory_set_opening_valuation(
  p_stock_id text,
  p_unit_cost numeric,
  p_note text default 'Penetapan nilai stok awal'
)
returns jsonb
language plpgsql
security invoker
set search_path = public, auth
as $$
declare
  v_tenant uuid := public.app_current_tenant_id();
  v_stock public.stock%rowtype;
  v_move uuid;
begin
  if auth.uid() is null or public.app_current_role() <> 'owner' or v_tenant is null then
    raise exception 'Hanya Owner tenant aktif yang dapat menetapkan nilai stok awal.';
  end if;
  if p_unit_cost is null or p_unit_cost <= 0 then raise exception 'Harga stok awal harus lebih besar dari nol.'; end if;
  select * into v_stock from public.stock where tenant_id=v_tenant and stock_id=p_stock_id for update;
  if not found then raise exception 'Bahan tidak ditemukan.'; end if;
  if v_stock.qty <= 0 then raise exception 'Kuantitas stok harus lebih besar dari nol.'; end if;
  if exists(select 1 from public.inventory_movements where tenant_id=v_tenant and stock_id=p_stock_id) then
    raise exception 'Stok ini sudah memiliki riwayat mutasi. Gunakan proses koreksi nilai stok, bukan penetapan stok awal.';
  end if;
  insert into public.inventory_movements(tenant_id,stock_id,movement_type,movement_date,quantity,unit,unit_cost,note,created_by)
  values(v_tenant,p_stock_id,'OPENING',current_date,v_stock.qty,v_stock.unit,p_unit_cost,
    coalesce(nullif(trim(p_note),''),'Penetapan nilai stok awal'),auth.uid())
  returning movement_id into v_move;
  return jsonb_build_object('movement_id',v_move,'stock_id',p_stock_id,'quantity',v_stock.qty,
    'unit_cost',p_unit_cost,'total_value',round(v_stock.qty*p_unit_cost,2));
end;
$$;

revoke all on function public.inventory_set_opening_valuation(text,numeric,text) from public;
grant execute on function public.inventory_set_opening_valuation(text,numeric,text) to authenticated;
