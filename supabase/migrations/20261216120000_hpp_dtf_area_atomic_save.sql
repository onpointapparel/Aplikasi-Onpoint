-- ONPOINT: DTF maklon area-based costing and atomic regular-order HPP persistence.
-- This migration is prepared for review; it is not applied to production here.

begin;

create table if not exists public.hpp_dtf_master (
  singleton_id smallint primary key default 1 check (singleton_id = 1),
  price_per_meter numeric(14,2) not null default 28000 check (price_per_meter >= 0),
  roll_width_cm numeric(8,2) check (roll_width_cm is null or roll_width_cm > 0),
  efficiency_percent numeric(5,2) check (efficiency_percent is null or (efficiency_percent > 0 and efficiency_percent <= 100)),
  active boolean not null default false,
  updated_by text,
  updated_at timestamptz not null default now()
);

insert into public.hpp_dtf_master as current_master
  (singleton_id, price_per_meter, roll_width_cm, efficiency_percent, active)
values (1, 28000, 58, 90, false)
on conflict (singleton_id) do update
set roll_width_cm = coalesce(current_master.roll_width_cm, excluded.roll_width_cm),
    efficiency_percent = coalesce(current_master.efficiency_percent, excluded.efficiency_percent),
    updated_at = now();

alter table public.hpp_dtf_master enable row level security;
drop policy if exists hpp_dtf_master_read_order_team on public.hpp_dtf_master;
create policy hpp_dtf_master_read_order_team
  on public.hpp_dtf_master for select to authenticated
  using (public.onpoint_piecework_current_role() = any (array['owner'::text,'cs'::text]));
drop policy if exists hpp_dtf_master_owner_write on public.hpp_dtf_master;
create policy hpp_dtf_master_owner_write
  on public.hpp_dtf_master for all to authenticated
  using (public.onpoint_piecework_current_role() = 'owner')
  with check (public.onpoint_piecework_current_role() = 'owner');

grant select, insert, update, delete on public.hpp_dtf_master to authenticated;

alter table public.order_items
  add column if not exists dtf_designs jsonb not null default '[]'::jsonb;

alter table public.order_item_hpp_snapshots
  add column if not exists fabric_waste_percent numeric(7,3) not null default 0,
  add column if not exists dtf_designs_snapshot jsonb not null default '[]'::jsonb,
  add column if not exists dtf_total_area_cm2 numeric(14,2) not null default 0,
  add column if not exists dtf_roll_width_cm numeric(8,2),
  add column if not exists dtf_price_per_meter numeric(14,2),
  add column if not exists dtf_efficiency_percent numeric(5,2),
  add column if not exists dtf_film_length_meter numeric(12,5) not null default 0,
  add column if not exists dtf_cost_per_piece numeric(14,2) not null default 0;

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
  v_order_id text;
  v_role text;
  v_existing_order_type text;
begin
  v_role := public.onpoint_piecework_current_role();
  if v_role not in ('owner','cs') then
    raise exception 'Hanya Owner/CS yang dapat menyimpan order reguler.';
  end if;
  if coalesce(jsonb_typeof(p_order), '') <> 'object' or coalesce(jsonb_typeof(p_items), '') <> 'array' then
    raise exception 'Payload order atau item tidak valid.';
  end if;

  v_order := jsonb_populate_record(null::public.orders, p_order);
  v_order_id := nullif(trim(v_order.order_id), '');
  if v_order_id is null then raise exception 'Order ID wajib diisi.'; end if;
  if coalesce(v_order.order_type, 'REGULAR') <> 'REGULAR' then
    raise exception 'RPC ini hanya untuk order reguler.';
  end if;
  v_order.order_type := 'REGULAR';

  select o.order_type into v_existing_order_type
  from public.orders o
  where o.order_id = v_order_id
  for update;
  if found and coalesce(v_existing_order_type, 'REGULAR') <> 'REGULAR' then
    raise exception 'ID ini milik Project Order. Proses HPP reguler dibatalkan.';
  end if;

  if exists (
    select 1 from jsonb_array_elements(p_items) e
    where coalesce((e->>'order_id'), v_order_id) <> v_order_id
       or nullif(trim(e->>'item_id'), '') is null
  ) then
    raise exception 'Item mengarah ke order yang berbeda atau tidak memiliki ID.';
  end if;
  if (
    select count(*) from jsonb_array_elements(p_items)
  ) <> (
    select count(distinct e->>'item_id') from jsonb_array_elements(p_items) e
  ) then
    raise exception 'Terdapat ID item duplikat dalam order.';
  end if;

  if p_recalculate_hpp and p_hpp_complete then
    if coalesce(jsonb_typeof(p_snapshots), '') <> 'array'
       or jsonb_array_length(p_snapshots) <> jsonb_array_length(p_items) then
      raise exception 'Jumlah snapshot HPP tidak sesuai dengan jumlah item.';
    end if;
    if exists (
      select 1 from jsonb_array_elements(p_snapshots) s
      where coalesce(s->>'order_id','') <> v_order_id
         or not exists (
           select 1 from jsonb_array_elements(p_items) i
           where i->>'item_id' = s->>'item_id'
         )
    ) then
      raise exception 'Snapshot HPP tidak cocok dengan item order.';
    end if;
    if (
      select count(distinct s->>'item_id') from jsonb_array_elements(p_snapshots) s
    ) <> jsonb_array_length(p_items) then
      raise exception 'Terdapat ID snapshot HPP duplikat atau tidak lengkap.';
    end if;
  end if;

  update public.orders o
  set created_at=v_order.created_at, updated_at=coalesce(v_order.updated_at,now()),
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
  where o.order_id=v_order_id;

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
    delete from public.order_items where order_id=v_order_id;
    if jsonb_array_length(p_items)>0 then
      insert into public.order_items
      select * from jsonb_populate_recordset(null::public.order_items,p_items);
    end if;
    if p_hpp_complete then
      insert into public.order_item_hpp_snapshots (
        order_id,item_id,category,size,sleeve,qty,material_id,material_name_snapshot,
        fabric_kg_per_piece,fabric_price_per_kg,fabric_cost_per_piece,cut_cost_per_piece,
        sew_cost_per_piece,application_type,application_cost_per_piece,packing_cost_per_piece,
        overhead_cost_per_piece,finishing_cost_per_piece,accessories_cost_per_piece,
        total_unit_hpp,total_hpp,calculation_version,calculated_at,calculated_by,
        fabric_waste_percent,dtf_designs_snapshot,dtf_total_area_cm2,dtf_roll_width_cm,
        dtf_price_per_meter,dtf_efficiency_percent,dtf_film_length_meter,dtf_cost_per_piece
      )
      select order_id,item_id,category,size,sleeve,qty,material_id,material_name_snapshot,
        fabric_kg_per_piece,fabric_price_per_kg,fabric_cost_per_piece,cut_cost_per_piece,
        sew_cost_per_piece,application_type,application_cost_per_piece,packing_cost_per_piece,
        overhead_cost_per_piece,finishing_cost_per_piece,accessories_cost_per_piece,
        total_unit_hpp,total_hpp,calculation_version,calculated_at,calculated_by,
        fabric_waste_percent,dtf_designs_snapshot,dtf_total_area_cm2,dtf_roll_width_cm,
        dtf_price_per_meter,dtf_efficiency_percent,dtf_film_length_meter,dtf_cost_per_piece
      from jsonb_populate_recordset(null::public.order_item_hpp_snapshots,p_snapshots);
    end if;
  else
    insert into public.order_items
    select * from jsonb_populate_recordset(null::public.order_items,p_items)
    on conflict (item_id) do update set
      category=excluded.category, size=excluded.size, sleeve=excluded.sleeve,
      qty=excluded.qty, price=excluded.price, subtotal=excluded.subtotal,
      bonus=excluded.bonus, dtf_designs=excluded.dtf_designs;
  end if;

  return jsonb_build_object(
    'ok',true,'order_id',v_order_id,'hpp_complete',case when p_recalculate_hpp then p_hpp_complete else true end,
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
