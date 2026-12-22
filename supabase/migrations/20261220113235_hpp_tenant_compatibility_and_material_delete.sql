-- ONPOINT HPP compatibility layer for tenant-scoped HPP master data.
-- Staging-first migration. No production project is targeted by this file.

begin;

alter table public.hpp_cost_rules
  add column if not exists material_group text,
  add column if not exists cost_label text;

alter table public.orders
  add column if not exists color text not null default '',
  add column if not exists material_id uuid,
  add column if not exists fabric_price_per_kg_snapshot numeric(14,2),
  add column if not exists fabric_waste_percent_snapshot numeric(7,3),
  add column if not exists material_group_snapshot text;

do $$
begin
  if not exists (
    select 1 from pg_constraint
    where conname = 'orders_tenant_material_fk'
      and conrelid = 'public.orders'::regclass
  ) then
    alter table public.orders
      add constraint orders_tenant_material_fk
      foreign key (tenant_id, material_id)
      references public.hpp_material_rates (tenant_id, material_id)
      on update cascade on delete restrict;
  end if;
end $$;

create index if not exists orders_tenant_material_idx
  on public.orders (tenant_id, material_id)
  where material_id is not null;

create or replace function public.hpp_delete_material(p_material_id uuid)
returns jsonb
language plpgsql
security invoker
set search_path = public, auth, pg_temp
as $$
declare
  v_tenant_id uuid := public.app_current_tenant_id();
  v_name text;
  v_deleted_consumption integer := 0;
  v_deleted_order_refs integer := 0;
  v_deleted_snapshot_refs integer := 0;
begin
  if auth.uid() is null then
    raise exception 'Autentikasi diperlukan.';
  end if;
  if public.onpoint_piecework_current_role() <> 'owner' then
    raise exception 'Hanya Owner yang dapat menghapus master bahan.';
  end if;
  if v_tenant_id is null then
    raise exception 'Tenant aktif tidak ditemukan.';
  end if;

  select material_name into v_name
  from public.hpp_material_rates
  where tenant_id = v_tenant_id and material_id = p_material_id
  for update;

  if not found then
    raise exception 'Bahan tidak ditemukan pada tenant aktif.';
  end if;

  update public.order_item_hpp_snapshots
  set material_id = null
  where tenant_id = v_tenant_id and material_id = p_material_id;
  get diagnostics v_deleted_snapshot_refs = row_count;

  update public.orders
  set material_id = null, updated_at = now()
  where tenant_id = v_tenant_id and material_id = p_material_id;
  get diagnostics v_deleted_order_refs = row_count;

  delete from public.hpp_size_consumption
  where tenant_id = v_tenant_id and material_id = p_material_id;
  get diagnostics v_deleted_consumption = row_count;

  delete from public.hpp_material_rates
  where tenant_id = v_tenant_id and material_id = p_material_id;

  return jsonb_build_object(
    'ok', true,
    'material_name', v_name,
    'deleted_consumption_rows', v_deleted_consumption,
    'released_order_refs', v_deleted_order_refs,
    'released_snapshot_refs', v_deleted_snapshot_refs
  );
end;
$$;

revoke all on function public.hpp_delete_material(uuid) from public, anon;
grant execute on function public.hpp_delete_material(uuid) to authenticated;

commit;
