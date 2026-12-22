-- ONPOINT: DTF maklon area-based costing and atomic regular-order HPP persistence.
-- This migration is prepared for review; it is not applied to production here.

begin;

create table if not exists public.hpp_dtf_master (
  tenant_id uuid primary key default public.app_current_tenant_id()
    references public.tenants(tenant_id) on delete restrict,
  price_per_meter numeric(14,2) not null default 28000 check (price_per_meter >= 0),
  roll_width_cm numeric(8,2) not null default 58 check (roll_width_cm > 0),
  efficiency_percent numeric(5,2) not null default 90
    check (efficiency_percent > 0 and efficiency_percent <= 100),
  active boolean not null default false,
  updated_by text,
  updated_at timestamptz not null default now()
);

alter table public.hpp_dtf_master enable row level security;
drop policy if exists hpp_dtf_master_read_order_team on public.hpp_dtf_master;
drop policy if exists hpp_dtf_master_owner_write on public.hpp_dtf_master;
drop policy if exists hpp_dtf_master_tenant_read on public.hpp_dtf_master;
create policy hpp_dtf_master_tenant_read
  on public.hpp_dtf_master for select to authenticated
  using (tenant_id = public.app_current_tenant_id()
    and public.onpoint_piecework_current_role() = any (array['owner'::text,'cs'::text]));
drop policy if exists hpp_dtf_master_tenant_owner_write on public.hpp_dtf_master;
create policy hpp_dtf_master_tenant_owner_write
  on public.hpp_dtf_master for all to authenticated
  using (tenant_id = public.app_current_tenant_id()
    and public.onpoint_piecework_current_role() = 'owner')
  with check (tenant_id = public.app_current_tenant_id()
    and public.onpoint_piecework_current_role() = 'owner');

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

-- Atomic save RPC is installed by the later tenant-safe migration 20261220190000.

commit;
