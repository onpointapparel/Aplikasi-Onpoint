-- Isolated PostgreSQL fixture for Project Order integration tests.
-- Synthetic baseline only; contains no ONPOINT production data.
create role authenticated;
create role anon;

create schema auth;
create or replace function auth.uid()
returns uuid
language sql
stable
as $$
  select nullif(current_setting('request.jwt.claim.sub', true), '')::uuid;
$$;

create table public.users (
  user_id text primary key,
  auth_user_id uuid unique,
  role text not null,
  active boolean default true
);
insert into public.users(user_id,auth_user_id,role,active) values
('USR-OWNER','00000000-0000-0000-0000-000000000001','owner',true),
('USR-CS','00000000-0000-0000-0000-000000000002','cs',true),
('USR-PROD','00000000-0000-0000-0000-000000000003','produksi',true);

create table public.employees (
  employee_id text primary key,
  name text not null,
  division text not null default 'Jahit',
  rate_per_piece numeric not null default 4000,
  active boolean not null default true,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
insert into public.employees(employee_id,name,division,active)
values ('EMP-TEST','Penjahit Uji','Jahit',true);

create table public.payroll_periods (
  period_id text primary key,
  status text not null,
  start_date date not null,
  end_date date not null
);
insert into public.payroll_periods(period_id,status,start_date,end_date)
values ('PERIOD-TEST','OPEN','2026-12-01','2026-12-31');

create table public.payroll_items (
  payroll_item_id text primary key
);
create table public.payroll_payments (
  payroll_payment_id text primary key
);

create table public.orders (
  order_id text primary key,
  customer text,
  phone text,
  sablon text,
  kain text,
  deadline timestamptz,
  dp numeric(14,2),
  status text,
  design_status text,
  design_version text,
  design_mockup_local text,
  design_mockup_cloud text,
  notes text,
  total_qty integer,
  total_price numeric(14,2),
  total_hpp numeric(16,2),
  hpp_fabric numeric(16,2),
  hpp_print numeric(16,2),
  hpp_sew numeric(16,2),
  hpp_pack numeric(16,2),
  created_by text,
  updated_by text,
  approval_token text,
  approval_status text,
  approval_note text,
  approval_created_at timestamptz,
  approved_at timestamptz,
  approved_by_customer text,
  approval_revision_count integer,
  color text,
  updated_at timestamptz,
  order_type text,
  material_id uuid,
  fabric_price_per_kg_snapshot numeric(14,2),
  fabric_waste_percent_snapshot numeric(7,3),
  material_group_snapshot text
);

create table public.customers (
  customer_id text primary key,
  name text,
  phone text,
  notes text,
  updated_at timestamptz
);

create table public.payments (
  payment_id text primary key,
  order_id text not null references public.orders(order_id),
  date timestamptz,
  amount numeric(14,2),
  method text,
  note text,
  payer_name text,
  payment_type text,
  created_by text
);

create table public.hpp_material_rates (
  material_id uuid primary key default gen_random_uuid(),
  material_name text not null,
  material_group text not null default 'other',
  price_per_kg numeric(14,2) not null default 0,
  waste_percent numeric(7,3) not null default 0,
  active boolean not null default true,
  updated_by text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);


-- Existing ONPOINT Project Order schema baseline, matching the live database.
-- These relations intentionally exist before migrations so CI tests the
-- upgrade-in-place path rather than only a clean install.
create table public.project_order_products (
  product_id text primary key,
  order_id text not null references public.orders(order_id) on delete cascade,
  product_name text not null,
  fabric text,
  print_method text,
  color text,
  specifications text,
  design_file_url text,
  qty_total integer not null default 0 check (qty_total >= 0),
  unit_price numeric(14,2) not null default 0 check (unit_price >= 0),
  subtotal numeric(14,2) not null default 0 check (subtotal >= 0),
  production_status text not null default 'Menunggu Desain',
  sort_order integer not null default 0,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint project_order_products_status_check check (production_status in (
    'Menunggu Desain','Desain Disetujui','Persiapan Produksi','Proses Produksi',
    'Quality Control','Selesai','Dikirim / Diambil'
  ))
);
create table public.project_order_product_sizes (
  product_size_id text primary key,
  product_id text not null references public.project_order_products(product_id) on delete cascade,
  category text,
  size text,
  sleeve text,
  qty integer not null default 0 check (qty >= 0),
  unit_price numeric(14,2) not null default 0 check (unit_price >= 0),
  subtotal numeric(14,2) not null default 0 check (subtotal >= 0),
  bonus boolean not null default false,
  created_at timestamptz not null default now()
);
create table public.project_order_production_logs (
  log_id text primary key,
  product_id text not null references public.project_order_products(product_id) on delete cascade,
  previous_status text,
  new_status text not null,
  note text,
  changed_by text,
  changed_at timestamptz not null default now()
);
create table public.sewing_rate_catalog (
  rate_id text primary key,
  product_category text not null,
  component_type text not null,
  component_name text not null,
  rate_per_piece numeric(14,2) not null check (rate_per_piece >= 0),
  difficulty_note text,
  effective_from date not null default current_date,
  effective_until date,
  is_active boolean not null default true,
  created_by text,
  updated_by text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create table public.project_order_sewing_components (
  component_id text primary key,
  product_id text not null references public.project_order_products(product_id) on delete cascade,
  component_name text not null,
  component_type text not null,
  paid_qty integer not null default 0 check (paid_qty >= 0),
  bonus_qty integer not null default 0 check (bonus_qty >= 0),
  sewing_target_qty integer generated always as (paid_qty + bonus_qty) stored,
  rate_id text references public.sewing_rate_catalog(rate_id) on delete restrict,
  rate_snapshot numeric(14,2) not null check (rate_snapshot >= 0),
  rate_snapshot_at timestamptz not null default now(),
  rate_source text not null default 'DEFAULT' check (rate_source in ('DEFAULT','OWNER_OVERRIDE')),
  sewing_status text not null default 'Menunggu Jahit' check (sewing_status in ('Menunggu Jahit','Proses Jahit','Selesai Jahit')),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  material_group_snapshot text
);
create table public.project_order_sewing_component_sizes (
  component_size_id text primary key,
  component_id text not null references public.project_order_sewing_components(component_id) on delete cascade,
  size text not null,
  paid_qty integer not null default 0 check (paid_qty >= 0),
  bonus_qty integer not null default 0 check (bonus_qty >= 0),
  created_at timestamptz not null default now()
);
create table public.project_order_sewing_assignments (
  assignment_id text primary key,
  component_id text not null references public.project_order_sewing_components(component_id) on delete cascade,
  employee_id text not null references public.employees(employee_id) on delete restrict,
  assigned_qty integer not null check (assigned_qty > 0),
  assigned_by text,
  assigned_at timestamptz not null default now(),
  is_active boolean not null default true,
  note text
);
create table public.project_order_sewing_completions (
  completion_id text primary key,
  assignment_id text not null references public.project_order_sewing_assignments(assignment_id) on delete restrict,
  completed_qty integer not null check (completed_qty > 0),
  completed_at timestamptz not null default now(),
  reported_by text,
  note text,
  created_at timestamptz not null default now()
);
create table public.project_order_payroll_sources (
  payroll_source_id text primary key,
  completion_id text not null unique references public.project_order_sewing_completions(completion_id) on delete restrict,
  period_id text not null references public.payroll_periods(period_id) on delete restrict,
  employee_id text not null references public.employees(employee_id) on delete restrict,
  division text not null default 'Jahit',
  qty integer not null check (qty > 0),
  rate_per_piece numeric(14,2) not null check (rate_per_piece >= 0),
  amount numeric(14,2) not null check (amount >= 0),
  payroll_item_id text references public.payroll_items(payroll_item_id) on delete restrict,
  created_at timestamptz not null default now(),
  created_by text
);

-- Referenced by the existing shared-production view; the production schema
-- supplies this helper. In this synthetic test it resolves to the same role map.
create or replace function public.community_current_role()
returns text language sql stable security definer
set search_path=public,pg_temp
as $$
  select role from public.users
  where auth_user_id=auth.uid() and coalesce(active,true)=true limit 1;
$$;

grant usage on schema public, auth to authenticated, anon;
grant execute on function auth.uid() to authenticated, anon;
grant select on public.users to authenticated;
grant all on all tables in schema public to authenticated;
grant all on all sequences in schema public to authenticated;
