-- ONPOINT HPP tenant-isolated foundation.
-- Must run before 20261216060000_hpp_order_team_read_access.sql.
-- Creates tenant-scoped master data, order snapshot storage, and required order columns.

begin;

alter table public.orders
  add column if not exists color text not null default '',
  add column if not exists material_id uuid,
  add column if not exists fabric_price_per_kg_snapshot numeric(14,2),
  add column if not exists fabric_waste_percent_snapshot numeric(7,3),
  add column if not exists material_group_snapshot text;

alter table public.order_items
  add column if not exists dtf_designs jsonb not null default '[]'::jsonb;

create unique index if not exists orders_tenant_order_key
  on public.orders (tenant_id, order_id);
create unique index if not exists order_items_tenant_item_key
  on public.order_items (tenant_id, item_id);

create table if not exists public.hpp_material_rates (
  material_id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null default public.app_current_tenant_id()
    references public.tenants(tenant_id) on delete restrict,
  material_name text not null,
  material_group text not null default 'other'
    check (material_group in ('cotton','polyester','jersey','other')),
  price_per_kg numeric not null default 0 check (price_per_kg >= 0),
  waste_percent numeric not null default 0 check (waste_percent >= 0 and waste_percent <= 100),
  active boolean not null default true,
  updated_by text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint hpp_material_rates_tenant_name_key unique (tenant_id, material_name),
  constraint hpp_material_rates_tenant_material_key unique (tenant_id, material_id)
);

create table if not exists public.hpp_cost_rules (
  cost_rule_id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null default public.app_current_tenant_id()
    references public.tenants(tenant_id) on delete restrict,
  product_group text not null default 'Kaos',
  application_type text,
  cost_component text not null
    check (cost_component in ('potong','jahit','aplikasi','packing','bahan_tambahan','overhead','finishing','aksesoris')),
  material_group text,
  cost_label text,
  category text,
  size text,
  sleeve text check (sleeve is null or sleeve in ('Pendek','3/4','Panjang')),
  rate_basis text not null default 'per_piece'
    check (rate_basis in ('per_piece','per_kg','per_order')),
  rate_amount numeric not null default 0 check (rate_amount >= 0),
  active boolean not null default true,
  notes text,
  updated_by text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create index if not exists idx_hpp_cost_rules_tenant_lookup
  on public.hpp_cost_rules (tenant_id, product_group, application_type, cost_component)
  where active;

create table if not exists public.hpp_size_consumption (
  consumption_id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null default public.app_current_tenant_id()
    references public.tenants(tenant_id) on delete restrict,
  product_group text not null default 'Kaos',
  material_id uuid not null,
  category text not null check (category in ('Bayi','Anak-anak','Dewasa')),
  size text not null,
  sleeve text not null default 'Pendek' check (sleeve in ('Pendek','3/4','Panjang')),
  kg_per_piece numeric not null default 0 check (kg_per_piece >= 0),
  active boolean not null default true,
  updated_by text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint hpp_size_consumption_material_tenant_fk
    foreign key (tenant_id, material_id)
    references public.hpp_material_rates (tenant_id, material_id)
    on update cascade on delete restrict,
  constraint hpp_size_consumption_unique
    unique (tenant_id, product_group, material_id, category, size, sleeve)
);

create index if not exists idx_hpp_size_consumption_tenant_lookup
  on public.hpp_size_consumption (tenant_id, material_id, category, size, sleeve)
  where active;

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

create table if not exists public.order_item_hpp_snapshots (
  snapshot_id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null default public.app_current_tenant_id()
    references public.tenants(tenant_id) on delete restrict,
  order_id text not null,
  item_id text not null,
  category text not null,
  size text not null,
  sleeve text not null default 'Pendek',
  qty integer not null default 0 check (qty >= 0),
  material_id uuid,
  material_name_snapshot text,
  fabric_kg_per_piece numeric not null default 0,
  fabric_price_per_kg numeric not null default 0,
  fabric_cost_per_piece numeric not null default 0,
  cut_cost_per_piece numeric not null default 0,
  sew_cost_per_piece numeric not null default 0,
  application_type text,
  application_cost_per_piece numeric not null default 0,
  packing_cost_per_piece numeric not null default 0,
  overhead_cost_per_piece numeric not null default 0,
  finishing_cost_per_piece numeric not null default 0,
  accessories_cost_per_piece numeric not null default 0,
  total_unit_hpp numeric not null default 0,
  total_hpp numeric not null default 0,
  calculation_version text not null default 'HPP-V1',
  calculated_at timestamptz not null default now(),
  calculated_by text,
  fabric_waste_percent numeric(7,3) not null default 0,
  dtf_designs_snapshot jsonb not null default '[]'::jsonb,
  dtf_total_area_cm2 numeric(14,2) not null default 0,
  dtf_roll_width_cm numeric(8,2),
  dtf_price_per_meter numeric(14,2),
  dtf_efficiency_percent numeric(5,2),
  dtf_film_length_meter numeric(12,5) not null default 0,
  dtf_cost_per_piece numeric(14,2) not null default 0,
  constraint hpp_snapshot_order_tenant_fk
    foreign key (tenant_id, order_id)
    references public.orders (tenant_id, order_id) on delete cascade,
  constraint hpp_snapshot_item_tenant_fk
    foreign key (tenant_id, item_id)
    references public.order_items (tenant_id, item_id) on delete cascade,
  constraint hpp_snapshot_material_tenant_fk
    foreign key (tenant_id, material_id)
    references public.hpp_material_rates (tenant_id, material_id) on delete restrict,
  constraint order_item_hpp_snapshots_tenant_item_key unique (tenant_id, item_id)
);

create index if not exists idx_order_item_hpp_snapshots_tenant_order
  on public.order_item_hpp_snapshots (tenant_id, order_id);

alter table public.hpp_material_rates enable row level security;
alter table public.hpp_cost_rules enable row level security;
alter table public.hpp_size_consumption enable row level security;
alter table public.hpp_dtf_master enable row level security;
alter table public.order_item_hpp_snapshots enable row level security;

drop policy if exists hpp_material_rates_tenant_read on public.hpp_material_rates;
create policy hpp_material_rates_tenant_read on public.hpp_material_rates
  for select to authenticated
  using (tenant_id = public.app_current_tenant_id()
    and public.onpoint_piecework_current_role() = any (array['owner'::text,'cs'::text]));
drop policy if exists hpp_material_rates_tenant_owner_write on public.hpp_material_rates;
create policy hpp_material_rates_tenant_owner_write on public.hpp_material_rates
  for all to authenticated
  using (tenant_id = public.app_current_tenant_id()
    and public.onpoint_piecework_current_role() = 'owner')
  with check (tenant_id = public.app_current_tenant_id()
    and public.onpoint_piecework_current_role() = 'owner');

drop policy if exists hpp_cost_rules_tenant_read on public.hpp_cost_rules;
create policy hpp_cost_rules_tenant_read on public.hpp_cost_rules
  for select to authenticated
  using (tenant_id = public.app_current_tenant_id()
    and public.onpoint_piecework_current_role() = any (array['owner'::text,'cs'::text]));
drop policy if exists hpp_cost_rules_tenant_owner_write on public.hpp_cost_rules;
create policy hpp_cost_rules_tenant_owner_write on public.hpp_cost_rules
  for all to authenticated
  using (tenant_id = public.app_current_tenant_id()
    and public.onpoint_piecework_current_role() = 'owner')
  with check (tenant_id = public.app_current_tenant_id()
    and public.onpoint_piecework_current_role() = 'owner');

drop policy if exists hpp_size_consumption_tenant_read on public.hpp_size_consumption;
create policy hpp_size_consumption_tenant_read on public.hpp_size_consumption
  for select to authenticated
  using (tenant_id = public.app_current_tenant_id()
    and public.onpoint_piecework_current_role() = any (array['owner'::text,'cs'::text]));
drop policy if exists hpp_size_consumption_tenant_owner_write on public.hpp_size_consumption;
create policy hpp_size_consumption_tenant_owner_write on public.hpp_size_consumption
  for all to authenticated
  using (tenant_id = public.app_current_tenant_id()
    and public.onpoint_piecework_current_role() = 'owner')
  with check (tenant_id = public.app_current_tenant_id()
    and public.onpoint_piecework_current_role() = 'owner');

drop policy if exists hpp_dtf_master_tenant_read on public.hpp_dtf_master;
create policy hpp_dtf_master_tenant_read on public.hpp_dtf_master
  for select to authenticated
  using (tenant_id = public.app_current_tenant_id()
    and public.onpoint_piecework_current_role() = any (array['owner'::text,'cs'::text]));
drop policy if exists hpp_dtf_master_tenant_owner_write on public.hpp_dtf_master;
create policy hpp_dtf_master_tenant_owner_write on public.hpp_dtf_master
  for all to authenticated
  using (tenant_id = public.app_current_tenant_id()
    and public.onpoint_piecework_current_role() = 'owner')
  with check (tenant_id = public.app_current_tenant_id()
    and public.onpoint_piecework_current_role() = 'owner');

drop policy if exists hpp_snapshots_tenant_read on public.order_item_hpp_snapshots;
create policy hpp_snapshots_tenant_read on public.order_item_hpp_snapshots
  for select to authenticated
  using (tenant_id = public.app_current_tenant_id()
    and public.onpoint_piecework_current_role() = 'owner');
drop policy if exists hpp_snapshots_tenant_insert on public.order_item_hpp_snapshots;
create policy hpp_snapshots_tenant_insert on public.order_item_hpp_snapshots
  for insert to authenticated
  with check (tenant_id = public.app_current_tenant_id()
    and public.onpoint_piecework_current_role() = any (array['owner'::text,'cs'::text]));
drop policy if exists hpp_snapshots_tenant_update on public.order_item_hpp_snapshots;
create policy hpp_snapshots_tenant_update on public.order_item_hpp_snapshots
  for update to authenticated
  using (tenant_id = public.app_current_tenant_id()
    and public.onpoint_piecework_current_role() = any (array['owner'::text,'cs'::text]))
  with check (tenant_id = public.app_current_tenant_id()
    and public.onpoint_piecework_current_role() = any (array['owner'::text,'cs'::text]));
drop policy if exists hpp_snapshots_tenant_delete on public.order_item_hpp_snapshots;
create policy hpp_snapshots_tenant_delete on public.order_item_hpp_snapshots
  for delete to authenticated
  using (tenant_id = public.app_current_tenant_id()
    and public.onpoint_piecework_current_role() = 'owner');

grant select, insert, update, delete on public.hpp_material_rates to authenticated;
grant select, insert, update, delete on public.hpp_cost_rules to authenticated;
grant select, insert, update, delete on public.hpp_size_consumption to authenticated;
grant select, insert, update, delete on public.hpp_dtf_master to authenticated;
grant select, insert, update, delete on public.order_item_hpp_snapshots to authenticated;

do $block$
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
end $block$;

commit;
