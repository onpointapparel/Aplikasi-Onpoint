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
  auth_user_id uuid primary key,
  role text not null,
  active boolean default true
);
insert into public.users(auth_user_id,role,active) values
('00000000-0000-0000-0000-000000000001','owner',true),
('00000000-0000-0000-0000-000000000002','cs',true),
('00000000-0000-0000-0000-000000000003','produksi',true);

create table public.employees (
  employee_id text primary key,
  name text not null,
  division text not null,
  active boolean default true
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
  deadline date,
  dp numeric(14,2),
  status text,
  design_status text,
  design_version integer,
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
  approved_by_customer boolean,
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
  date date,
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
  material_group text,
  price_per_kg numeric(14,2),
  waste_percent numeric(7,3)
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
