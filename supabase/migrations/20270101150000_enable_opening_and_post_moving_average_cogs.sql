-- Allow opening valuation as a first-class inventory movement.
alter table public.inventory_movements
  drop constraint if exists inventory_movements_movement_type_check;
alter table public.inventory_movements
  add constraint inventory_movements_movement_type_check
  check (movement_type = any (array['PURCHASE','ISSUE','RETURN','ADJUSTMENT','OPENING']::text[]));

-- Always post COGS using the unit cost captured by the inventory trigger,
-- not the legacy caller-supplied p_unit_cost parameter.
create or replace function public.issue_inventory_and_post_cogs(
  p_stock_id text,
  p_order_id text,
  p_quantity numeric,
  p_unit_cost numeric,
  p_movement_date date default current_date,
  p_note text default ''
)
returns jsonb
language plpgsql
security definer
set search_path = public, auth, pg_temp
as $$
declare
  v_tenant uuid := public.app_current_tenant_id();
  v_stock public.stock%rowtype;
  v_existing public.inventory_movements%rowtype;
  v_move uuid;
  v_journal uuid;
  v_inv uuid;
  v_cogs uuid;
  v_amount numeric(16,2);
begin
  if auth.uid() is null or public.app_current_role()<>'owner' or v_tenant is null then
    raise exception 'Hanya Owner tenant aktif yang dapat mencatat pemakaian persediaan.';
  end if;
  if coalesce(trim(p_order_id),'')='' or p_quantity is null or p_quantity<=0 then
    raise exception 'Order dan jumlah pemakaian wajib valid.';
  end if;
  select * into v_stock from public.stock
   where stock_id=p_stock_id and tenant_id=v_tenant for update;
  if not found then raise exception 'Bahan tidak ditemukan.'; end if;
  select * into v_existing from public.inventory_movements
   where tenant_id=v_tenant and order_id=p_order_id and stock_id=p_stock_id and movement_type='ISSUE';
  if found then
    return jsonb_build_object('movement_id',v_existing.movement_id,'journal_id',null,
      'duplicate',true,'amount',v_existing.total_cost);
  end if;
  if v_stock.qty<p_quantity then raise exception 'Stok tidak cukup. Tersedia % %.',v_stock.qty,v_stock.unit; end if;
  if v_stock.average_unit_cost<=0 then
    raise exception 'Harga rata-rata stok belum ditetapkan untuk bahan %.',v_stock.name;
  end if;
  select account_id into v_inv from public.financial_accounts
   where tenant_id=v_tenant and account_code='1310' and is_active order by account_id limit 1;
  select account_id into v_cogs from public.financial_accounts
   where tenant_id=v_tenant and account_code='5100' and is_active order by account_id limit 1;
  if v_inv is null or v_cogs is null then
    raise exception 'Akun Persediaan Bahan Baku atau HPP Bahan Baku belum tersedia.';
  end if;
  insert into public.inventory_movements(
    tenant_id,stock_id,movement_type,movement_date,quantity,unit,unit_cost,order_id,note,created_by
  ) values(v_tenant,p_stock_id,'ISSUE',coalesce(p_movement_date,current_date),
    p_quantity,v_stock.unit,v_stock.average_unit_cost,p_order_id,coalesce(p_note,''),auth.uid())
  returning movement_id into v_move;
  select total_cost into v_amount from public.inventory_movements
   where movement_id=v_move and tenant_id=v_tenant;
  update public.stock set qty=qty-p_quantity,updated_at=now()
   where stock_id=p_stock_id and tenant_id=v_tenant;
  v_journal:=public.financial_post_expense_journal(
    v_tenant,coalesce(p_movement_date,current_date),
    'Pemakaian bahan order '||p_order_id||' - '||v_stock.name,
    'expense','inventory-issue:'||v_move::text,v_cogs,v_inv,v_amount,null
  );
  return jsonb_build_object('movement_id',v_move,'journal_id',v_journal,
    'duplicate',false,'amount',v_amount);
end;
$$;
