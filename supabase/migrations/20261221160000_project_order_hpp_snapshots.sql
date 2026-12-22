create table if not exists public.project_order_hpp_snapshots (
  snapshot_id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null default public.app_current_tenant_id(),
  order_id text not null,
  product_id text not null,
  product_size_id text not null unique,
  hpp_complete boolean not null default false,
  missing_inputs jsonb not null default '[]'::jsonb,
  material_id uuid,
  material_name_snapshot text,
  application_type text,
  quantity integer not null default 0 check (quantity >= 0),
  fabric_cost numeric(14,2) not null default 0,
  print_cost numeric(14,2) not null default 0,
  sewing_cost numeric(14,2) not null default 0,
  packing_cost numeric(14,2) not null default 0,
  total_hpp numeric(14,2) not null default 0,
  calculation_version text,
  calculated_at timestamptz,
  calculated_by text,
  snapshot jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint project_order_hpp_snapshots_tenant_product_size_uk unique (tenant_id, product_size_id)
);

create index if not exists project_order_hpp_snapshots_tenant_order_idx
  on public.project_order_hpp_snapshots(tenant_id, order_id);
create index if not exists project_order_hpp_snapshots_tenant_product_idx
  on public.project_order_hpp_snapshots(tenant_id, product_id);

alter table public.project_order_hpp_snapshots enable row level security;

drop policy if exists project_order_hpp_snapshots_read on public.project_order_hpp_snapshots;
create policy project_order_hpp_snapshots_read
  on public.project_order_hpp_snapshots for select to authenticated
  using (tenant_id = public.app_current_tenant_id()
    and public.onpoint_project_current_role() = any(array['owner','cs']));

drop policy if exists project_order_hpp_snapshots_insert on public.project_order_hpp_snapshots;
create policy project_order_hpp_snapshots_insert
  on public.project_order_hpp_snapshots for insert to authenticated
  with check (tenant_id = public.app_current_tenant_id()
    and public.onpoint_project_current_role() = any(array['owner','cs']));

drop policy if exists project_order_hpp_snapshots_update on public.project_order_hpp_snapshots;
create policy project_order_hpp_snapshots_update
  on public.project_order_hpp_snapshots for update to authenticated
  using (tenant_id = public.app_current_tenant_id()
    and public.onpoint_project_current_role() = any(array['owner','cs']))
  with check (tenant_id = public.app_current_tenant_id()
    and public.onpoint_project_current_role() = any(array['owner','cs']));

drop policy if exists project_order_hpp_snapshots_delete on public.project_order_hpp_snapshots;
create policy project_order_hpp_snapshots_delete
  on public.project_order_hpp_snapshots for delete to authenticated
  using (tenant_id = public.app_current_tenant_id()
    and public.onpoint_project_current_role() = 'owner');

grant select, insert, update, delete on public.project_order_hpp_snapshots to authenticated;
