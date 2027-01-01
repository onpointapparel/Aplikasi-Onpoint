create or replace function public.inventory_set_fabric_opening_balances(p_items jsonb)
returns jsonb
language plpgsql
security definer
set search_path = public, auth, pg_temp
as $function$
declare
  v_tenant uuid := public.app_current_tenant_id();
  v_item jsonb;
  v_stock_id text;
  v_name text;
  v_qty numeric;
  v_cost numeric;
  v_material_id uuid;
  v_stock public.stock%rowtype;
  v_created integer := 0;
  v_opened integer := 0;
  v_total numeric := 0;
  v_count integer := 0;
begin
  if auth.uid() is null or v_tenant is null or public.app_current_role() <> 'owner' then
    raise exception 'Hanya Owner tenant aktif yang dapat mencatat saldo awal kain.';
  end if;
  if jsonb_typeof(p_items) <> 'array' or jsonb_array_length(p_items) <> 4 then
    raise exception 'Data saldo awal harus berisi tepat empat jenis kain ONPOINT.';
  end if;

  for v_item in select value from jsonb_array_elements(p_items)
  loop
    v_count := v_count + 1;
    v_stock_id := nullif(trim(v_item->>'stock_id'),'');
    v_name := nullif(trim(v_item->>'name'),'');
    v_qty := (v_item->>'quantity')::numeric;
    v_cost := (v_item->>'unit_cost')::numeric;
    if v_stock_id is null or v_name is null or v_qty is null or v_qty < 0 or v_cost is null or v_cost <= 0 then
      raise exception 'Data kain tidak valid untuk item %.', v_count;
    end if;
    if lower(coalesce(v_item->>'unit','kg')) not in ('kg','kilogram') then
      raise exception 'Satuan saldo awal kain wajib KG.';
    end if;

    select material_id into v_material_id
      from public.hpp_material_rates
     where tenant_id=v_tenant and lower(trim(material_name))=lower(v_name) and active=true
     for update;
    if not found then raise exception 'Master HPP aktif untuk bahan % tidak ditemukan.',v_name; end if;

    select * into v_stock from public.stock
     where tenant_id=v_tenant and stock_id=v_stock_id for update;
    if not found then
      if exists(select 1 from public.stock where tenant_id=v_tenant and lower(trim(name))=lower(v_name)) then
        raise exception 'Nama stok % sudah ada dengan ID berbeda. Perlu pemeriksaan manual.',v_name;
      end if;
      insert into public.stock(stock_id,tenant_id,type,name,qty,unit,min_qty,average_unit_cost,note)
      values(v_stock_id,v_tenant,'Kain',v_name,0,'kg',0,0,'Master stok kain ONPOINT');
      v_created := v_created + 1;
      select * into v_stock from public.stock where tenant_id=v_tenant and stock_id=v_stock_id for update;
    else
      if lower(trim(coalesce(v_stock.name,'')))<>lower(v_name) or lower(trim(coalesce(v_stock.unit,''))) not in ('kg','kilogram') then
        raise exception 'Identitas atau satuan item stok % tidak sesuai.',v_stock_id;
      end if;
    end if;

    if exists(select 1 from public.inventory_movements where tenant_id=v_tenant and stock_id=v_stock_id) then
      raise exception 'Stok % sudah memiliki riwayat mutasi. Saldo awal tidak boleh dicatat ulang.',v_name;
    end if;
    if v_stock.qty <> 0 or v_stock.average_unit_cost <> 0 then
      raise exception 'Stok % tidak kosong. Perlu rekonsiliasi sebelum saldo awal.',v_name;
    end if;
    if exists(select 1 from public.hpp_material_rates where tenant_id=v_tenant and stock_id=v_stock_id and material_id<>v_material_id and active=true) then
      raise exception 'Item stok % sudah dipetakan ke bahan HPP lain.',v_name;
    end if;
    if exists(select 1 from public.hpp_material_rates where tenant_id=v_tenant and material_id=v_material_id and stock_id is not null and stock_id<>v_stock_id) then
      raise exception 'Master HPP % sudah memiliki pemetaan stok lain.',v_name;
    end if;

    update public.stock set qty=v_qty, average_unit_cost=0, updated_at=now()
     where tenant_id=v_tenant and stock_id=v_stock_id;

    if v_qty > 0 then
      insert into public.inventory_movements(tenant_id,stock_id,movement_type,movement_date,quantity,unit,unit_cost,note,created_by,reference_no)
      values(v_tenant,v_stock_id,'OPENING',current_date,v_qty,'kg',v_cost,'Saldo awal fisik kain ONPOINT',auth.uid(),'OPENING-FABRIC-'||v_stock_id);
      v_opened := v_opened + 1;
      v_total := v_total + round(v_qty*v_cost,2);
    end if;

    update public.hpp_material_rates set stock_id=v_stock_id,updated_at=now(),updated_by=auth.uid()::text
     where tenant_id=v_tenant and material_id=v_material_id;
  end loop;

  if (select count(*) from public.hpp_material_rates
       where tenant_id=v_tenant and active=true
         and lower(trim(material_name)) in ('catton combed 24s','embos','milano','poliester pe')
         and stock_id is not null) <> 4 then
    raise exception 'Validasi pemetaan empat bahan kain gagal.';
  end if;

  return jsonb_build_object('success',true,'created_stock_items',v_created,
    'opening_movements',v_opened,'opening_value',v_total,'items_processed',v_count);
end;
$function$;

revoke all on function public.inventory_set_fabric_opening_balances(jsonb) from public, anon;
grant execute on function public.inventory_set_fabric_opening_balances(jsonb) to authenticated;
