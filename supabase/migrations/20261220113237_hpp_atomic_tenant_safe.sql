-- Tenant-safe atomic persistence for regular orders and HPP snapshots.
-- Designed for ONPOINT multi-tenant Staging. Do not apply to Production without approval.
begin;

-- Replace permissive policies that previously allowed any active user to read
-- rows across tenants. Every permissive policy now includes the tenant predicate.
drop policy if exists orders_active_select on public.orders;
create policy orders_active_select on public.orders
  for select to authenticated
  using (public.app_is_active_user() and tenant_id = public.app_current_tenant_id());

drop policy if exists orders_active_update on public.orders;
create policy orders_active_update on public.orders
  for update to authenticated
  using (public.app_is_active_user()
    and tenant_id = public.app_current_tenant_id()
    and public.app_current_role() = any (array['owner'::text,'cs'::text,'produksi'::text]))
  with check (public.app_is_active_user()
    and tenant_id = public.app_current_tenant_id()
    and public.app_current_role() = any (array['owner'::text,'cs'::text,'produksi'::text]));

drop policy if exists orders_owner_cs_delete on public.orders;
create policy orders_owner_cs_delete on public.orders
  for delete to authenticated
  using (public.app_is_active_user()
    and tenant_id = public.app_current_tenant_id()
    and public.app_current_role() = any (array['owner'::text,'cs'::text]));

drop policy if exists orders_owner_cs_insert on public.orders;
create policy orders_owner_cs_insert on public.orders
  for insert to authenticated
  with check (public.app_is_active_user()
    and tenant_id = public.app_current_tenant_id()
    and public.app_current_role() = any (array['owner'::text,'cs'::text]));

drop policy if exists order_items_active_select on public.order_items;
create policy order_items_active_select on public.order_items
  for select to authenticated
  using (public.app_is_active_user() and tenant_id = public.app_current_tenant_id());

drop policy if exists order_items_owner_cs_delete on public.order_items;
create policy order_items_owner_cs_delete on public.order_items
  for delete to authenticated
  using (public.app_is_active_user()
    and tenant_id = public.app_current_tenant_id()
    and public.app_current_role() = any (array['owner'::text,'cs'::text]));

drop policy if exists order_items_owner_cs_insert on public.order_items;
create policy order_items_owner_cs_insert on public.order_items
  for insert to authenticated
  with check (public.app_is_active_user()
    and tenant_id = public.app_current_tenant_id()
    and public.app_current_role() = any (array['owner'::text,'cs'::text]));

drop policy if exists order_items_owner_cs_update on public.order_items;
create policy order_items_owner_cs_update on public.order_items
  for update to authenticated
  using (public.app_is_active_user()
    and tenant_id = public.app_current_tenant_id()
    and public.app_current_role() = any (array['owner'::text,'cs'::text]))
  with check (public.app_is_active_user()
    and tenant_id = public.app_current_tenant_id()
    and public.app_current_role() = any (array['owner'::text,'cs'::text]));

create or replace function public.save_regular_order_with_hpp_atomic(
  p_order jsonb,
  p_items jsonb,
  p_recalculate_hpp boolean,
  p_hpp_complete boolean,
  p_snapshots jsonb default '[]'::jsonb,
  p_hpp_totals jsonb default '{}'::jsonb
)
returns jsonb
language plpgsql
security invoker
set search_path = public, auth, pg_temp
as $$
declare
  v_order public.orders%rowtype;
  v_item public.order_items%rowtype;
  v_snapshot public.order_item_hpp_snapshots%rowtype;
  v_order_id text;
  v_tenant_id uuid := public.app_current_tenant_id();
  v_role text := public.onpoint_piecework_current_role();
  v_existing_order_type text;
  v_item_json jsonb;
  v_snapshot_json jsonb;
  v_rows integer;
  v_items_count integer;
  v_snapshot_count integer;
begin
  if auth.uid() is null or v_tenant_id is null then
    raise exception 'Sesi autentikasi atau tenant aktif tidak valid.';
  end if;
  if v_role not in ('owner','cs') then
    raise exception 'Hanya Owner/CS yang dapat menyimpan order reguler.';
  end if;
  if coalesce(jsonb_typeof(p_order), '') <> 'object'
     or coalesce(jsonb_typeof(p_items), '') <> 'array'
     or (p_recalculate_hpp and p_hpp_complete and coalesce(jsonb_typeof(p_snapshots),'') <> 'array') then
    raise exception 'Payload order, item, atau snapshot tidak valid.';
  end if;

  v_order := jsonb_populate_record(null::public.orders, p_order);
  v_order_id := nullif(trim(v_order.order_id), '');
  if v_order_id is null then raise exception 'Order ID wajib diisi.'; end if;
  if coalesce(v_order.order_type, 'REGULAR') <> 'REGULAR' then
    raise exception 'RPC ini hanya untuk order reguler.';
  end if;
  v_order.order_type := 'REGULAR';
  -- Never trust tenant_id supplied by the browser; tolerate absent optional color input.
  v_order.tenant_id := v_tenant_id;
  v_order.color := coalesce(v_order.color, '');

  select o.order_type into v_existing_order_type
  from public.orders o
  where o.tenant_id = v_tenant_id and o.order_id = v_order_id
  for update;
  if found and coalesce(v_existing_order_type, 'REGULAR') <> 'REGULAR' then
    raise exception 'ID ini milik Project Order. Proses HPP reguler dibatalkan.';
  end if;

  if exists (
    select 1 from jsonb_array_elements(p_items) e
    where coalesce(e->>'order_id', v_order_id) <> v_order_id
       or nullif(trim(e->>'item_id'), '') is null
  ) then
    raise exception 'Item mengarah ke order berbeda atau tidak memiliki ID.';
  end if;
  select count(*), count(distinct e->>'item_id')
    into v_items_count, v_rows
  from jsonb_array_elements(p_items) e;
  if v_items_count <> v_rows then
    raise exception 'Terdapat ID item duplikat dalam order.';
  end if;

  if p_recalculate_hpp and p_hpp_complete then
    select count(*), count(distinct s->>'item_id')
      into v_snapshot_count, v_rows
    from jsonb_array_elements(p_snapshots) s;
    if v_snapshot_count <> v_items_count or v_rows <> v_items_count then
      raise exception 'Jumlah snapshot HPP tidak sesuai atau terdapat ID duplikat.';
    end if;
    if exists (
      select 1 from jsonb_array_elements(p_snapshots) s
      where coalesce(s->>'order_id','') <> v_order_id
         or not exists (select 1 from jsonb_array_elements(p_items) i
                        where i->>'item_id' = s->>'item_id')
    ) then
      raise exception 'Snapshot HPP tidak cocok dengan item order.';
    end if;
  end if;

  update public.orders o
  set created_at=coalesce(v_order.created_at,now()),
      updated_at=coalesce(v_order.updated_at,now()),
      customer=v_order.customer, phone=v_order.phone, sablon=v_order.sablon,
      kain=v_order.kain, deadline=v_order.deadline, dp=v_order.dp,
      status=v_order.status, design_status=v_order.design_status,
      design_version=v_order.design_version, design_mockup_local=v_order.design_mockup_local,
      design_mockup_cloud=v_order.design_mockup_cloud, notes=v_order.notes,
      total_qty=v_order.total_qty, total_price=v_order.total_price,
      total_hpp=case when p_recalculate_hpp and p_hpp_complete then coalesce((p_hpp_totals->>'total')::numeric,0)
                     when p_recalculate_hpp then 0 else v_order.total_hpp end,
      hpp_fabric=case when p_recalculate_hpp and p_hpp_complete then coalesce((p_hpp_totals->>'fabric')::numeric,0)
                      when p_recalculate_hpp then 0 else v_order.hpp_fabric end,
      hpp_print=case when p_recalculate_hpp and p_hpp_complete then coalesce((p_hpp_totals->>'print')::numeric,0)
                     when p_recalculate_hpp then 0 else v_order.hpp_print end,
      hpp_sew=case when p_recalculate_hpp and p_hpp_complete then coalesce((p_hpp_totals->>'sew')::numeric,0)
                   when p_recalculate_hpp then 0 else v_order.hpp_sew end,
      hpp_pack=case when p_recalculate_hpp and p_hpp_complete then coalesce((p_hpp_totals->>'pack')::numeric,0)
                    when p_recalculate_hpp then 0 else v_order.hpp_pack end,
      created_by=v_order.created_by, updated_by=v_order.updated_by,
      approval_token=v_order.approval_token, approval_status=v_order.approval_status,
      approval_note=v_order.approval_note, approval_created_at=v_order.approval_created_at,
      approved_at=v_order.approved_at, approved_by_customer=v_order.approved_by_customer,
      approval_revision_count=v_order.approval_revision_count, color=v_order.color,
      order_type='REGULAR', material_id=v_order.material_id,
      fabric_price_per_kg_snapshot=v_order.fabric_price_per_kg_snapshot,
      fabric_waste_percent_snapshot=v_order.fabric_waste_percent_snapshot,
      material_group_snapshot=v_order.material_group_snapshot
  where o.tenant_id=v_tenant_id and o.order_id=v_order_id;

  if not found then
    if p_recalculate_hpp then
      v_order.total_hpp := case when p_hpp_complete then coalesce((p_hpp_totals->>'total')::numeric,0) else 0 end;
      v_order.hpp_fabric := case when p_hpp_complete then coalesce((p_hpp_totals->>'fabric')::numeric,0) else 0 end;
      v_order.hpp_print := case when p_hpp_complete then coalesce((p_hpp_totals->>'print')::numeric,0) else 0 end;
      v_order.hpp_sew := case when p_hpp_complete then coalesce((p_hpp_totals->>'sew')::numeric,0) else 0 end;
      v_order.hpp_pack := case when p_hpp_complete then coalesce((p_hpp_totals->>'pack')::numeric,0) else 0 end;
    end if;
    insert into public.orders select (v_order).*;
  end if;

  if p_recalculate_hpp then
    delete from public.order_items
    where tenant_id=v_tenant_id and order_id=v_order_id;

    for v_item_json in select value from jsonb_array_elements(p_items)
    loop
      v_item := jsonb_populate_record(null::public.order_items, v_item_json);
      v_item.order_id := v_order_id;
      v_item.tenant_id := v_tenant_id;
      insert into public.order_items
        (item_id,order_id,category,size,sleeve,qty,price,subtotal,bonus,tenant_id,dtf_designs)
      values
        (v_item.item_id,v_item.order_id,v_item.category,v_item.size,v_item.sleeve,
         v_item.qty,v_item.price,v_item.subtotal,v_item.bonus,v_item.tenant_id,
         coalesce(v_item.dtf_designs,'[]'::jsonb));
    end loop;

    if p_hpp_complete then
      for v_snapshot_json in select value from jsonb_array_elements(p_snapshots)
      loop
        v_snapshot := jsonb_populate_record(null::public.order_item_hpp_snapshots, v_snapshot_json);
        v_snapshot.order_id := v_order_id;
        v_snapshot.tenant_id := v_tenant_id;
        insert into public.order_item_hpp_snapshots (
          tenant_id,order_id,item_id,category,size,sleeve,qty,material_id,material_name_snapshot,
          fabric_kg_per_piece,fabric_price_per_kg,fabric_cost_per_piece,cut_cost_per_piece,
          sew_cost_per_piece,application_type,application_cost_per_piece,packing_cost_per_piece,
          overhead_cost_per_piece,finishing_cost_per_piece,accessories_cost_per_piece,
          total_unit_hpp,total_hpp,calculation_version,calculated_at,calculated_by,
          fabric_waste_percent,dtf_designs_snapshot,dtf_total_area_cm2,dtf_roll_width_cm,
          dtf_price_per_meter,dtf_efficiency_percent,dtf_film_length_meter,dtf_cost_per_piece
        ) values (
          v_snapshot.tenant_id,v_snapshot.order_id,v_snapshot.item_id,coalesce(v_snapshot.category,'Dewasa'),coalesce(v_snapshot.size,''),
          coalesce(v_snapshot.sleeve,'Pendek'),coalesce(v_snapshot.qty,0),v_snapshot.material_id,v_snapshot.material_name_snapshot,
          coalesce(v_snapshot.fabric_kg_per_piece,0),coalesce(v_snapshot.fabric_price_per_kg,0),coalesce(v_snapshot.fabric_cost_per_piece,0),
          coalesce(v_snapshot.cut_cost_per_piece,0),coalesce(v_snapshot.sew_cost_per_piece,0),v_snapshot.application_type,
          coalesce(v_snapshot.application_cost_per_piece,0),coalesce(v_snapshot.packing_cost_per_piece,0),
          coalesce(v_snapshot.overhead_cost_per_piece,0),coalesce(v_snapshot.finishing_cost_per_piece,0),
          coalesce(v_snapshot.accessories_cost_per_piece,0),coalesce(v_snapshot.total_unit_hpp,0),coalesce(v_snapshot.total_hpp,0),
          coalesce(v_snapshot.calculation_version,'HPP-V1'),coalesce(v_snapshot.calculated_at,now()),v_snapshot.calculated_by,
          coalesce(v_snapshot.fabric_waste_percent,0),coalesce(v_snapshot.dtf_designs_snapshot,'[]'::jsonb),coalesce(v_snapshot.dtf_total_area_cm2,0),
          v_snapshot.dtf_roll_width_cm,v_snapshot.dtf_price_per_meter,v_snapshot.dtf_efficiency_percent,
          coalesce(v_snapshot.dtf_film_length_meter,0),coalesce(v_snapshot.dtf_cost_per_piece,0)
        );
      end loop;
    end if;
  else
    for v_item_json in select value from jsonb_array_elements(p_items)
    loop
      v_item := jsonb_populate_record(null::public.order_items, v_item_json);
      v_item.order_id := v_order_id;
      v_item.tenant_id := v_tenant_id;
      insert into public.order_items
        (item_id,order_id,category,size,sleeve,qty,price,subtotal,bonus,tenant_id,dtf_designs)
      values
        (v_item.item_id,v_item.order_id,v_item.category,v_item.size,v_item.sleeve,
         v_item.qty,v_item.price,v_item.subtotal,v_item.bonus,v_item.tenant_id,
         coalesce(v_item.dtf_designs,'[]'::jsonb))
      on conflict (item_id) do update set
        category=excluded.category,size=excluded.size,sleeve=excluded.sleeve,
        qty=excluded.qty,price=excluded.price,subtotal=excluded.subtotal,
        bonus=excluded.bonus,dtf_designs=excluded.dtf_designs
      where public.order_items.tenant_id=v_tenant_id
        and public.order_items.order_id=v_order_id;
      get diagnostics v_rows = row_count;
      if v_rows <> 1 then
        raise exception 'Item ID sudah digunakan oleh data lain atau tenant lain.';
      end if;
    end loop;
  end if;

  return jsonb_build_object(
    'ok',true,'order_id',v_order_id,
    'hpp_complete',case when p_recalculate_hpp then p_hpp_complete else true end,
    'total_hpp',case when p_recalculate_hpp and p_hpp_complete then coalesce((p_hpp_totals->>'total')::numeric,0)
                     when p_recalculate_hpp then 0 else v_order.total_hpp end
  );
end;
$$;

revoke all on function public.save_regular_order_with_hpp_atomic(jsonb,jsonb,boolean,boolean,jsonb,jsonb)
  from public, anon;
grant execute on function public.save_regular_order_with_hpp_atomic(jsonb,jsonb,boolean,boolean,jsonb,jsonb)
  to authenticated;

commit;
