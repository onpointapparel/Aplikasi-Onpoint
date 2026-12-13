-- ONPOINT Project Order + tenant-aware core app package.
-- Run after a verified full backup and tenant-aware KMS preflight.
-- All DDL is wrapped in one PostgreSQL transaction.
-- READ-ONLY preflight for ONPOINT Project Order migration.
-- Run before backup and before project_order_apply.sql.
do $$
declare missing text[] := array[]::text[]; bad_order_type boolean := false;
begin
  if to_regclass('public.orders') is null then missing := array_append(missing,'public.orders'); end if;
  if to_regclass('public.tenants') is null then missing := array_append(missing,'public.tenants'); end if;
  if to_regclass('public.users') is null then missing := array_append(missing,'public.users'); end if;
  if to_regclass('public.employees') is null then missing := array_append(missing,'public.employees'); end if;
  if to_regclass('public.payroll_periods') is null then missing := array_append(missing,'public.payroll_periods'); end if;
  if to_regclass('public.payroll_items') is null then missing := array_append(missing,'public.payroll_items'); end if;
  if to_regclass('public.payroll_payments') is null then missing := array_append(missing,'public.payroll_payments'); end if;
  if cardinality(missing)>0 then raise exception 'Missing required relations: %',array_to_string(missing,', '); end if;
  if to_regprocedure('public.app_current_tenant_id()') is null or to_regprocedure('public.enforce_row_tenant_id()') is null
  or not exists(select 1 from information_schema.columns where table_schema='public' and table_name='users' and column_name='tenant_id' and data_type='uuid')
  or not exists(select 1 from information_schema.columns where table_schema='public' and table_name='orders' and column_name='tenant_id' and data_type='uuid')
  or not exists(select 1 from information_schema.columns where table_schema='public' and table_name='customers' and column_name='tenant_id' and data_type='uuid')
  or not exists(select 1 from information_schema.columns where table_schema='public' and table_name='payments' and column_name='tenant_id' and data_type='uuid')
  or not exists(select 1 from information_schema.columns where table_schema='public' and table_name='employees' and column_name='tenant_id' and data_type='uuid')
  or not exists(select 1 from information_schema.columns where table_schema='public' and table_name='payroll_periods' and column_name='tenant_id' and data_type='uuid')
  or not exists(select 1 from information_schema.columns where table_schema='public' and table_name='payroll_items' and column_name='tenant_id' and data_type='uuid')
  or not exists(select 1 from information_schema.columns where table_schema='public' and table_name='payroll_payments' and column_name='tenant_id' and data_type='uuid') then
    raise exception 'Tenant-aware KMS schema and helpers are required before Project Order.';
  end if;
  if not exists(select 1 from information_schema.columns where table_schema='public' and table_name='orders' and column_name='order_id' and data_type='text')
  or not exists(select 1 from information_schema.columns where table_schema='public' and table_name='employees' and column_name='employee_id' and data_type='text')
  or not exists(select 1 from information_schema.columns where table_schema='public' and table_name='payroll_periods' and column_name='period_id' and data_type='text')
  or not exists(select 1 from information_schema.columns where table_schema='public' and table_name='payroll_items' and column_name='payroll_item_id' and data_type='text')
  or not exists(select 1 from information_schema.columns where table_schema='public' and table_name='users' and column_name='auth_user_id' and data_type='uuid')
  or not exists(select 1 from information_schema.columns where table_schema='public' and table_name='users' and column_name='role')
  or not exists(select 1 from information_schema.columns where table_schema='public' and table_name='users' and column_name='active')
  or not exists(select 1 from information_schema.columns where table_schema='public' and table_name='employees' and column_name='division')
  or not exists(select 1 from information_schema.columns where table_schema='public' and table_name='employees' and column_name='active')
  or not exists(select 1 from information_schema.columns where table_schema='public' and table_name='payroll_periods' and column_name='status')
  or not exists(select 1 from information_schema.columns where table_schema='public' and table_name='payroll_periods' and column_name='start_date')
  or not exists(select 1 from information_schema.columns where table_schema='public' and table_name='payroll_periods' and column_name='end_date') then
    raise exception 'Column/type compatibility check failed.';
  end if;
  if exists(select 1 from information_schema.columns where table_schema='public' and table_name='orders' and column_name='order_type') then
    execute 'select exists(select 1 from public.orders where order_type is not null and order_type not in (''REGULAR'',''PROJECT''))' into bad_order_type;
    if bad_order_type then raise exception 'orders.order_type contains unsupported values.'; end if;
  end if;
  if not exists(select 1 from public.users where coalesce(active,true)=true and lower(role) in ('owner','cs','produksi')) then
    raise exception 'No ONPOINT role mapping found.';
  end if;
  raise notice 'PREFLIGHT OK: core schema, tenant helpers, required columns and role mapping found. This script made no changes.';
end $$;

begin;
-- ONPOINT Project Order + piecework payroll migration package
-- GENERATED FROM REVIEWED DRAFTS. Apply only after separate explicit approval.
-- Run with psql -v ON_ERROR_STOP=1 -f supabase/deployment/project_order_apply.sql
-- Preflight is also embedded here. All DDL is wrapped in one transaction.

do $preflight$
declare missing text[] := array[]::text[]; bad_order_type boolean := false;
begin
  if to_regclass('public.orders') is null then missing := array_append(missing,'public.orders'); end if;
  if to_regclass('public.users') is null then missing := array_append(missing,'public.users'); end if;
  if to_regclass('public.employees') is null then missing := array_append(missing,'public.employees'); end if;
  if to_regclass('public.payroll_periods') is null then missing := array_append(missing,'public.payroll_periods'); end if;
  if to_regclass('public.payroll_items') is null then missing := array_append(missing,'public.payroll_items'); end if;
  if to_regclass('public.payroll_payments') is null then missing := array_append(missing,'public.payroll_payments'); end if;
  if cardinality(missing) > 0 then
    raise exception 'PREFLIGHT FAILED: missing required relations: %', array_to_string(missing, ', ');
  end if;

  if not exists(select 1 from information_schema.columns where table_schema='public' and table_name='orders' and column_name='order_id' and data_type='text')
     or not exists(select 1 from information_schema.columns where table_schema='public' and table_name='employees' and column_name='employee_id' and data_type='text')
     or not exists(select 1 from information_schema.columns where table_schema='public' and table_name='payroll_periods' and column_name='period_id' and data_type='text')
     or not exists(select 1 from information_schema.columns where table_schema='public' and table_name='payroll_items' and column_name='payroll_item_id' and data_type='text')
     or not exists(select 1 from information_schema.columns where table_schema='public' and table_name='users' and column_name='auth_user_id' and data_type='uuid')
     or not exists(select 1 from information_schema.columns where table_schema='public' and table_name='users' and column_name='role')
     or not exists(select 1 from information_schema.columns where table_schema='public' and table_name='users' and column_name='active')
     or not exists(select 1 from information_schema.columns where table_schema='public' and table_name='employees' and column_name='division')
     or not exists(select 1 from information_schema.columns where table_schema='public' and table_name='employees' and column_name='active')
     or not exists(select 1 from information_schema.columns where table_schema='public' and table_name='payroll_periods' and column_name='status')
     or not exists(select 1 from information_schema.columns where table_schema='public' and table_name='payroll_periods' and column_name='start_date')
     or not exists(select 1 from information_schema.columns where table_schema='public' and table_name='payroll_periods' and column_name='end_date') then
    raise exception 'PREFLIGHT FAILED: schema columns/types do not match the reviewed ONPOINT assumptions. No changes applied.';
  end if;

  if exists(select 1 from information_schema.columns where table_schema='public' and table_name='orders' and column_name='order_type') then
    execute 'select exists(select 1 from public.orders where order_type is not null and order_type not in (''REGULAR'',''PROJECT''))' into bad_order_type;
    if bad_order_type then raise exception 'PREFLIGHT FAILED: orders.order_type contains unsupported values.'; end if;
  end if;

  if not exists(select 1 from public.users where coalesce(active,true)=true and lower(role) in ('owner','cs','produksi')) then
    raise exception 'PREFLIGHT FAILED: no active ONPOINT role mapping found in public.users.';
  end if;
end
$preflight$;

begin;

-- ===== SOURCE: supabase/drafts/20261130_project_order_schema_draft.sql =====
-- DRAFT ONLY — Project Order schema extension
-- Target: Supabase project feuycibgkdiyzvrvltbc
-- Branch: feature/project-order
-- IMPORTANT: DO NOT RUN against production yet.
-- This file is for review only. RLS policies, role permissions, backup/rollback,
-- and compatibility tests must be finalized before applying anywhere.

-- Preserve all existing orders as regular orders.
alter table public.orders
  add column if not exists order_type text not null default 'REGULAR';

-- Restrict values without changing existing records.
do $$
begin
  if not exists (
    select 1 from pg_constraint
    where conname = 'orders_order_type_check'
      and conrelid = 'public.orders'::regclass
  ) then
    alter table public.orders
      add constraint orders_order_type_check
      check (order_type in ('REGULAR', 'PROJECT'));
  end if;
end $$;

-- One row per product type within a single parent order.
create table if not exists public.project_order_products (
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
  constraint project_order_products_status_check check (
    production_status in (
      'Menunggu Desain',
      'Desain Disetujui',
      'Persiapan Produksi',
      'Proses Produksi',
      'Quality Control',
      'Selesai',
      'Dikirim / Diambil'
    )
  )
);

create index if not exists idx_project_order_products_order_id
  on public.project_order_products(order_id);

create index if not exists idx_project_order_products_status
  on public.project_order_products(production_status);

-- Size/variant breakdown belongs to a specific product, not directly to the order.
create table if not exists public.project_order_product_sizes (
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

create index if not exists idx_project_order_product_sizes_product_id
  on public.project_order_product_sizes(product_id);

-- Audit trail for product-level production progress.
create table if not exists public.project_order_production_logs (
  log_id text primary key,
  product_id text not null references public.project_order_products(product_id) on delete cascade,
  previous_status text,
  new_status text not null,
  note text,
  changed_by text,
  changed_at timestamptz not null default now()
);

create index if not exists idx_project_order_production_logs_product_id
  on public.project_order_production_logs(product_id, changed_at desc);


-- ============================================================
-- COMPONENT-BASED SEWING PAYROLL (DRAFT)
-- Owner decisions:
-- - Jersey top and shorts have separate per-piece rates.
-- - One component may be split among multiple sewing workers.
-- - Payroll eligibility begins when a sewing completion batch is recorded.
-- - All pieces count, including free/bonus pieces.
-- - Only Owner may maintain the rate catalog.
-- ============================================================

-- Rate catalog: nominal standard rates are managed by Owner only.
create table if not exists public.sewing_rate_catalog (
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
  updated_at timestamptz not null default now(),
  constraint sewing_rate_catalog_effective_dates_check
    check (effective_until is null or effective_until >= effective_from)
);

create index if not exists idx_sewing_rate_catalog_active
  on public.sewing_rate_catalog(product_category, component_type, is_active, effective_from desc);

-- One product can have several sewing components (jersey top, shorts, etc.).
-- paid_qty and bonus_qty are captured separately; both count for piecework.
create table if not exists public.project_order_sewing_components (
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
  rate_source text not null default 'DEFAULT'
    check (rate_source in ('DEFAULT', 'OWNER_OVERRIDE')),
  sewing_status text not null default 'Menunggu Jahit'
    check (sewing_status in ('Menunggu Jahit', 'Proses Jahit', 'Selesai Jahit')),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create index if not exists idx_project_order_sewing_components_product
  on public.project_order_sewing_components(product_id);

-- Size breakdown for each sewing component.
create table if not exists public.project_order_sewing_component_sizes (
  component_size_id text primary key,
  component_id text not null references public.project_order_sewing_components(component_id) on delete cascade,
  size text not null,
  paid_qty integer not null default 0 check (paid_qty >= 0),
  bonus_qty integer not null default 0 check (bonus_qty >= 0),
  created_at timestamptz not null default now()
);

create index if not exists idx_project_order_sewing_component_sizes_component
  on public.project_order_sewing_component_sizes(component_id);

-- Assign target quantities of a component to one or more sewing workers.
-- employee_id is text intentionally; confirm the employees table PK/type before adding FK.
create table if not exists public.project_order_sewing_assignments (
  assignment_id text primary key,
  component_id text not null references public.project_order_sewing_components(component_id) on delete cascade,
  employee_id text not null,
  assigned_qty integer not null check (assigned_qty > 0),
  assigned_by text,
  assigned_at timestamptz not null default now(),
  is_active boolean not null default true,
  note text
);

create index if not exists idx_project_order_sewing_assignments_component
  on public.project_order_sewing_assignments(component_id);
create index if not exists idx_project_order_sewing_assignments_employee
  on public.project_order_sewing_assignments(employee_id);

-- Completion is recorded in batches, so partial work can be paid in the correct period.
create table if not exists public.project_order_sewing_completions (
  completion_id text primary key,
  assignment_id text not null references public.project_order_sewing_assignments(assignment_id) on delete restrict,
  completed_qty integer not null check (completed_qty > 0),
  completed_at timestamptz not null default now(),
  reported_by text,
  note text,
  created_at timestamptz not null default now()
);

create index if not exists idx_project_order_sewing_completions_assignment
  on public.project_order_sewing_completions(assignment_id, completed_at);

-- Idempotent payroll source: one completion batch can be included only once.
-- period_id is text to match the existing payroll_periods identifier only after validation.
-- payroll_item_id is intentionally not FK-bound until existing payroll_items keys are verified.
create table if not exists public.project_order_payroll_sources (
  payroll_source_id text primary key,
  completion_id text not null unique references public.project_order_sewing_completions(completion_id) on delete restrict,
  period_id text not null,
  employee_id text not null,
  division text not null default 'Jahit',
  qty integer not null check (qty > 0),
  rate_per_piece numeric(14,2) not null check (rate_per_piece >= 0),
  amount numeric(14,2) not null check (amount >= 0),
  payroll_item_id text,
  created_at timestamptz not null default now(),
  created_by text
);

create index if not exists idx_project_order_payroll_sources_period_employee
  on public.project_order_payroll_sources(period_id, employee_id, division);

-- IMPORTANT validation still required before applying:
-- * Enforce sum(active assigned_qty) <= component.sewing_target_qty transactionally.
-- * Enforce sum(completed_qty) <= assignment.assigned_qty transactionally.
-- * Validate that completion batches map to payroll period by completed_at.
-- * Confirm payroll_periods/payroll_items key types and upsert strategy.
-- * Confirm public.users role mapping and implement Owner-only rate write policies.
-- * Confirm role policies for Produksi completion reporting and Owner corrections.
-- * Closed payroll periods must reject new or changed source rows.
-- * Do not alter legacy regular-order payroll sync as part of this migration.

-- RLS intentionally not enabled in this draft.
-- Before applying: define authenticated role policies for Owner, CS/Admin,
-- and Produksi, based on the actual public.users role mapping.
-- Do not copy broad all-authenticated write policies without a role review.


-- ============================================================
-- AUTHORIZATION, RLS AND QUANTITY GUARDS
-- Role source: public.users.auth_user_id -> auth.uid(), roles owner/cs/produksi.
-- This applies only to the newly introduced Project Order tables.
-- ============================================================

create or replace function public.onpoint_project_current_role()
returns text
language sql
stable
security definer
set search_path = public, pg_temp
as $$
  select u.role
  from public.users u
  where u.auth_user_id = auth.uid()
    and coalesce(u.active, true) = true
  limit 1;
$$;

revoke all on function public.onpoint_project_current_role() from public;
grant execute on function public.onpoint_project_current_role() to authenticated;

-- Narrow employee directory for sewing assignment selectors. This view exposes
-- only identifiers and display fields, not payroll/rate or private employee data.
create or replace view public.v_project_sewing_active_employees
with (security_invoker = false) as
select employee_id, name, division, active
from public.employees
where coalesce(active, true) = true
  and public.onpoint_project_current_role() in ('owner','cs','produksi');
grant select on public.v_project_sewing_active_employees to authenticated;


alter table public.project_order_products enable row level security;
alter table public.project_order_product_sizes enable row level security;
alter table public.project_order_production_logs enable row level security;
alter table public.sewing_rate_catalog enable row level security;
alter table public.project_order_sewing_components enable row level security;
alter table public.project_order_sewing_component_sizes enable row level security;
alter table public.project_order_sewing_assignments enable row level security;
alter table public.project_order_sewing_completions enable row level security;
alter table public.project_order_payroll_sources enable row level security;

-- Read access for authenticated ONPOINT team members.
drop policy if exists project_products_read on public.project_order_products;
create policy project_products_read on public.project_order_products
for select to authenticated using (public.onpoint_project_current_role() in ('owner','cs','produksi'));
drop policy if exists project_sizes_read on public.project_order_product_sizes;
create policy project_sizes_read on public.project_order_product_sizes
for select to authenticated using (public.onpoint_project_current_role() in ('owner','cs','produksi'));
drop policy if exists project_logs_read on public.project_order_production_logs;
create policy project_logs_read on public.project_order_production_logs
for select to authenticated using (public.onpoint_project_current_role() in ('owner','cs','produksi'));
drop policy if exists sewing_rates_read on public.sewing_rate_catalog;
create policy sewing_rates_read on public.sewing_rate_catalog
for select to authenticated using (public.onpoint_project_current_role() in ('owner','cs','produksi'));
drop policy if exists sewing_components_read on public.project_order_sewing_components;
create policy sewing_components_read on public.project_order_sewing_components
for select to authenticated using (public.onpoint_project_current_role() in ('owner','cs','produksi'));
drop policy if exists sewing_component_sizes_read on public.project_order_sewing_component_sizes;
create policy sewing_component_sizes_read on public.project_order_sewing_component_sizes
for select to authenticated using (public.onpoint_project_current_role() in ('owner','cs','produksi'));
drop policy if exists sewing_assignments_read on public.project_order_sewing_assignments;
create policy sewing_assignments_read on public.project_order_sewing_assignments
for select to authenticated using (public.onpoint_project_current_role() in ('owner','cs','produksi'));
drop policy if exists sewing_completions_read on public.project_order_sewing_completions;
create policy sewing_completions_read on public.project_order_sewing_completions
for select to authenticated using (public.onpoint_project_current_role() in ('owner','cs','produksi'));
drop policy if exists project_payroll_sources_owner_read on public.project_order_payroll_sources;
create policy project_payroll_sources_owner_read on public.project_order_payroll_sources
for select to authenticated using (public.onpoint_project_current_role() = 'owner');

-- CS and Owner maintain order/product specifications.
drop policy if exists project_products_manage on public.project_order_products;
create policy project_products_manage on public.project_order_products
for all to authenticated
using (public.onpoint_project_current_role() in ('owner','cs'))
with check (public.onpoint_project_current_role() in ('owner','cs'));
drop policy if exists project_sizes_manage on public.project_order_product_sizes;
create policy project_sizes_manage on public.project_order_product_sizes
for all to authenticated
using (public.onpoint_project_current_role() in ('owner','cs'))
with check (public.onpoint_project_current_role() in ('owner','cs'));

-- Production status log may be submitted by all operational roles.
drop policy if exists project_logs_insert on public.project_order_production_logs;
create policy project_logs_insert on public.project_order_production_logs
for insert to authenticated
with check (public.onpoint_project_current_role() in ('owner','cs','produksi'));

-- Only Owner can maintain the sewing rate catalog.
drop policy if exists sewing_rates_owner_manage on public.sewing_rate_catalog;
create policy sewing_rates_owner_manage on public.sewing_rate_catalog
for all to authenticated
using (public.onpoint_project_current_role() = 'owner')
with check (public.onpoint_project_current_role() = 'owner');

-- Owner/CS configure sewing components and worker allocations.
drop policy if exists sewing_components_manage on public.project_order_sewing_components;
create policy sewing_components_manage on public.project_order_sewing_components
for all to authenticated
using (public.onpoint_project_current_role() in ('owner','cs'))
with check (public.onpoint_project_current_role() in ('owner','cs'));
drop policy if exists sewing_component_sizes_manage on public.project_order_sewing_component_sizes;
create policy sewing_component_sizes_manage on public.project_order_sewing_component_sizes
for all to authenticated
using (public.onpoint_project_current_role() in ('owner','cs'))
with check (public.onpoint_project_current_role() in ('owner','cs'));
drop policy if exists sewing_assignments_manage on public.project_order_sewing_assignments;
create policy sewing_assignments_manage on public.project_order_sewing_assignments
for all to authenticated
using (public.onpoint_project_current_role() in ('owner','cs'))
with check (public.onpoint_project_current_role() in ('owner','cs'));

-- Production can report completed sewing batches; Owner can correct them.
drop policy if exists sewing_completions_report on public.project_order_sewing_completions;
create policy sewing_completions_report on public.project_order_sewing_completions
for insert to authenticated
with check (public.onpoint_project_current_role() in ('owner','produksi'));
drop policy if exists sewing_completions_owner_update on public.project_order_sewing_completions;
create policy sewing_completions_owner_update on public.project_order_sewing_completions
for update to authenticated
using (public.onpoint_project_current_role() = 'owner')
with check (public.onpoint_project_current_role() = 'owner');

-- Payroll source rows are written/read by Owner only; do not expose to CS/Produksi.
drop policy if exists project_payroll_sources_owner_manage on public.project_order_payroll_sources;
create policy project_payroll_sources_owner_manage on public.project_order_payroll_sources
for all to authenticated
using (public.onpoint_project_current_role() = 'owner')
with check (public.onpoint_project_current_role() = 'owner');

-- Explicit table grants for Supabase Data API; RLS remains the row-level gate.
grant select, insert, update, delete on
  public.project_order_products,
  public.project_order_product_sizes,
  public.project_order_production_logs,
  public.sewing_rate_catalog,
  public.project_order_sewing_components,
  public.project_order_sewing_component_sizes,
  public.project_order_sewing_assignments,
  public.project_order_sewing_completions
to authenticated;
grant select, insert, update, delete on public.project_order_payroll_sources to authenticated;


-- Enforce trusted rate snapshots. CS may use the catalog rate but cannot
-- submit an arbitrary snapshot or mark a component as an Owner override.
create or replace function public.validate_project_order_sewing_component_rate()
returns trigger
language plpgsql
security invoker
set search_path = public, pg_temp
as $guard$
declare
  v_catalog_rate numeric(14,2);
begin
  if tg_op = 'UPDATE'
     and new.rate_id is not distinct from old.rate_id
     and new.rate_snapshot is not distinct from old.rate_snapshot
     and new.rate_source is not distinct from old.rate_source then
    return new;
  end if;

  if new.rate_source = 'OWNER_OVERRIDE' then
    if public.onpoint_project_current_role() is distinct from 'owner' then
      raise insufficient_privilege
        using message = 'Hanya Owner yang boleh menetapkan override tarif jahit';
    end if;

    select rate_per_piece into v_catalog_rate
    from public.sewing_rate_catalog
    where rate_id = new.rate_id
      and component_type = new.component_type
      and is_active = true
      and effective_from <= current_date
      and (effective_until is null or effective_until >= current_date);

    if not found then
      raise exception 'Tarif dasar aktif tidak ditemukan atau tipe komponen tidak sesuai';
    end if;

    new.rate_snapshot_at := now();
    return new;
  end if;

  select rate_per_piece into v_catalog_rate
  from public.sewing_rate_catalog
  where rate_id = new.rate_id
    and component_type = new.component_type
    and is_active = true
    and effective_from <= current_date
    and (effective_until is null or effective_until >= current_date);

  if not found then
    raise exception 'Tarif aktif untuk tipe komponen ini tidak ditemukan';
  end if;

  new.rate_snapshot := v_catalog_rate;
  new.rate_snapshot_at := now();
  return new;
end;
$guard$;

revoke all on function public.validate_project_order_sewing_component_rate() from public;
grant execute on function public.validate_project_order_sewing_component_rate() to authenticated;

drop trigger if exists trg_validate_project_order_sewing_component_rate
  on public.project_order_sewing_components;
create trigger trg_validate_project_order_sewing_component_rate
before insert or update on public.project_order_sewing_components
for each row execute function public.validate_project_order_sewing_component_rate();

-- Prevent assignments exceeding the component target. The parent row lock
-- serializes concurrent allocations for the same component.
create or replace function public.guard_project_sewing_assignment_qty()
returns trigger
language plpgsql
set search_path = public, pg_temp
as $$
declare
  v_target integer;
  v_assigned integer;
begin
  select sewing_target_qty into v_target
  from public.project_order_sewing_components
  where component_id = new.component_id
  for update;

  if not found then
    raise exception 'Komponen jahit tidak ditemukan';
  end if;

  select coalesce(sum(assigned_qty),0) into v_assigned
  from public.project_order_sewing_assignments
  where component_id = new.component_id
    and is_active = true
    and assignment_id <> new.assignment_id;

  if new.is_active and v_assigned + new.assigned_qty > v_target then
    raise exception 'Total pembagian penjahit (%) melebihi target komponen (%)', v_assigned + new.assigned_qty, v_target;
  end if;
  return new;
end;
$$;

drop trigger if exists trg_guard_project_sewing_assignment_qty on public.project_order_sewing_assignments;
create trigger trg_guard_project_sewing_assignment_qty
before insert or update on public.project_order_sewing_assignments
for each row execute function public.guard_project_sewing_assignment_qty();

-- Prevent completion batches exceeding the assigned quantity. Lock the
-- assignment row so concurrent reports cannot over-complete it.
create or replace function public.guard_project_sewing_completion_qty()
returns trigger
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_assigned integer;
  v_completed integer;
  v_assignment_id text;
begin
  v_assignment_id := new.assignment_id;
  select assigned_qty into v_assigned
  from public.project_order_sewing_assignments
  where assignment_id = v_assignment_id and is_active = true
  for update;

  if not found then
    raise exception 'Penugasan jahit tidak aktif atau tidak ditemukan';
  end if;

  select coalesce(sum(completed_qty),0) into v_completed
  from public.project_order_sewing_completions
  where assignment_id = v_assignment_id
    and completion_id <> new.completion_id;

  if v_completed + new.completed_qty > v_assigned then
    raise exception 'Total hasil jahit (%) melebihi jumlah penugasan (%)', v_completed + new.completed_qty, v_assigned;
  end if;
  return new;
end;
$$;

revoke all on function public.guard_project_sewing_completion_qty() from public;
drop trigger if exists trg_guard_project_sewing_completion_qty on public.project_order_sewing_completions;
create trigger trg_guard_project_sewing_completion_qty
before insert or update on public.project_order_sewing_completions
for each row execute function public.guard_project_sewing_completion_qty();

-- POST-MIGRATION VALIDATION (run only after an approved migration):
-- 1. Existing orders retain order_type='REGULAR'.
-- 2. Project order parent row is inserted once into public.orders.
-- 3. Each product row references that parent order_id.
-- 4. Product size totals reconcile to product qty_total.
-- 5. Sum of product subtotals reconciles to orders.total_price.
-- 6. payments continue to reference only the parent orders.order_id.
-- 7. No Project Order quantities are added to legacy payroll sync until
--    an idempotent payroll source ledger and double-count prevention are implemented.


-- ===== SOURCE: supabase/drafts/20261130_project_order_payroll_bridge_draft.sql =====
-- DRAFT ONLY — Project Order payroll bridge to existing ONPOINT payroll tables
-- Run order: after supabase/drafts/20261130_project_order_schema_draft.sql
-- Target schema inspected: public.employees, public.payroll_periods,
-- public.payroll_items, public.payroll_payments.
-- DO NOT EXECUTE ON PRODUCTION. This is a review artifact only.
--
-- Design choice:
--   Project Order completion batches are stored as immutable source rows.
--   A view aggregates those rows by employee and period.
--   This draft deliberately does NOT write payroll_items because the current
--   regular-order sync overwrites the whole employee-period snapshot. A safe
--   combined rollup requires a separate refactor of syncJahitPayroll() first.

-- Strengthen the initial draft by linking assignments to the actual employee master.
do $$
begin
  if not exists (
    select 1 from pg_constraint
    where conname = 'project_order_sewing_assignments_employee_fk'
      and conrelid = 'public.project_order_sewing_assignments'::regclass
  ) then
    alter table public.project_order_sewing_assignments
      add constraint project_order_sewing_assignments_employee_fk
      foreign key (employee_id) references public.employees(employee_id) on delete restrict;
  end if;
end $$;

-- Payroll source table is already declared in the base Project Order draft.
-- Add validated foreign keys to existing ONPOINT payroll masters idempotently.
do $$
begin
  if not exists (select 1 from pg_constraint where conname = 'project_order_payroll_sources_period_fk') then
    alter table public.project_order_payroll_sources
      add constraint project_order_payroll_sources_period_fk
      foreign key (period_id) references public.payroll_periods(period_id) on delete restrict;
  end if;
  if not exists (select 1 from pg_constraint where conname = 'project_order_payroll_sources_employee_fk') then
    alter table public.project_order_payroll_sources
      add constraint project_order_payroll_sources_employee_fk
      foreign key (employee_id) references public.employees(employee_id) on delete restrict;
  end if;
  if not exists (select 1 from pg_constraint where conname = 'project_order_payroll_sources_item_fk') then
    alter table public.project_order_payroll_sources
      add constraint project_order_payroll_sources_item_fk
      foreign key (payroll_item_id) references public.payroll_items(payroll_item_id) on delete restrict;
  end if;
  if not exists (select 1 from pg_constraint where conname = 'project_order_payroll_sources_amount_check') then
    alter table public.project_order_payroll_sources
      add constraint project_order_payroll_sources_amount_check
      check (amount = qty * rate_per_piece);
  end if;
end $$;

create index if not exists idx_project_order_payroll_sources_period_employee
  on public.project_order_payroll_sources(period_id, employee_id, division);

-- Check period is OPEN and completed_at is inside its date range.
-- Check assignment employee and component snapshot rate; source amount cannot
-- be supplied using a client-controlled rate.
create or replace function public.validate_project_order_payroll_source()
returns trigger
language plpgsql
security invoker
set search_path = public
as $$
declare
  v_employee_id text;
  v_rate numeric(14,2);
  v_completed_at timestamptz;
  v_period_status text;
  v_start date;
  v_end date;
begin
  select a.employee_id, c.rate_snapshot, done.completed_at
    into v_employee_id, v_rate, v_completed_at
  from public.project_order_sewing_completions done
  join public.project_order_sewing_assignments a on a.assignment_id = done.assignment_id
  join public.project_order_sewing_components c on c.component_id = a.component_id
  where done.completion_id = new.completion_id;

  if not found then
    raise exception 'Completion batch tidak ditemukan';
  end if;

  if new.employee_id <> v_employee_id then
    raise exception 'Employee payroll source tidak sesuai dengan penjahit pada assignment';
  end if;

  if new.rate_per_piece <> v_rate then
    raise exception 'Tarif payroll harus sama dengan rate snapshot komponen';
  end if;

  if new.qty <> (select completed_qty
                 from public.project_order_sewing_completions
                 where completion_id = new.completion_id) then
    raise exception 'Qty payroll harus sama dengan qty completion batch';
  end if;

  select status, start_date, end_date
    into v_period_status, v_start, v_end
  from public.payroll_periods
  where period_id = new.period_id;

  if not found then
    raise exception 'Periode payroll tidak ditemukan';
  end if;

  if v_period_status <> 'OPEN' then
    raise exception 'Periode payroll sudah ditutup';
  end if;

  if v_completed_at::date < v_start or v_completed_at::date > v_end then
    raise exception 'Tanggal selesai jahit berada di luar periode payroll';
  end if;

  new.division := 'Jahit';
  new.amount := new.qty * new.rate_per_piece;
  return new;
end;
$$;

drop trigger if exists trg_validate_project_order_payroll_source
  on public.project_order_payroll_sources;
create trigger trg_validate_project_order_payroll_source
before insert or update on public.project_order_payroll_sources
for each row execute function public.validate_project_order_payroll_source();

-- Automatically materialize one payroll source for each completion batch.
-- This runs with a restricted SECURITY DEFINER context because Produksi may
-- report a completion but must not write payroll-source rows directly.
create or replace function public.create_project_order_payroll_source_after_completion()
returns trigger
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_period_id text;
  v_period_count integer;
begin
  select count(*) into v_period_count
  from public.payroll_periods
  where upper(status) = 'OPEN'
    and new.completed_at::date between start_date and end_date;

  if v_period_count <> 1 then
    raise exception 'Tanggal penyelesaian harus cocok dengan tepat satu periode payroll terbuka (ditemukan %)', v_period_count;
  end if;

  select period_id into v_period_id
  from public.payroll_periods
  where upper(status) = 'OPEN'
    and new.completed_at::date between start_date and end_date
  limit 1;

  insert into public.project_order_payroll_sources(
    payroll_source_id, completion_id, period_id, employee_id, division,
    qty, rate_per_piece, amount, created_by
  )
  select
    'PPS:' || new.completion_id,
    new.completion_id,
    v_period_id,
    a.employee_id,
    'Jahit',
    new.completed_qty,
    c.rate_snapshot,
    new.completed_qty * c.rate_snapshot,
    auth.uid()
  from public.project_order_sewing_assignments a
  join public.project_order_sewing_components c on c.component_id = a.component_id
  where a.assignment_id = new.assignment_id
  on conflict (completion_id) do nothing;

  return new;
end;
$$;

revoke all on function public.create_project_order_payroll_source_after_completion() from public;
drop trigger if exists trg_create_project_order_payroll_source_after_completion
  on public.project_order_sewing_completions;
create trigger trg_create_project_order_payroll_source_after_completion
after insert on public.project_order_sewing_completions
for each row execute function public.create_project_order_payroll_source_after_completion();

-- Read-only rollup for the Project Order contribution by employee and period.
create or replace view public.v_project_order_payroll_by_employee_period
with (security_invoker = true) as
select
  src.period_id,
  src.employee_id,
  emp.name as employee_name,
  src.division,
  sum(src.qty)::bigint as project_qty,
  sum(src.amount)::numeric(14,2) as project_gross_amount,
  count(*)::bigint as completion_batch_count
from public.project_order_payroll_sources src
join public.employees emp on emp.employee_id = src.employee_id
group by src.period_id, src.employee_id, emp.name, src.division;


-- Detailed read-only view for payroll drill-down.
-- Join path follows the verified draft FKs:
-- payroll source -> completion -> assignment -> component -> product -> parent order.
create or replace view public.v_project_order_payroll_detail
with (security_invoker = true) as
select
  src.payroll_source_id,
  src.period_id,
  src.employee_id,
  src.division,
  src.completion_id,
  src.qty,
  src.rate_per_piece,
  src.amount,
  src.created_at as source_created_at,
  done.completed_at,
  a.assignment_id,
  c.component_id,
  c.component_name,
  c.component_type,
  p.product_id,
  p.product_name,
  p.order_id
from public.project_order_payroll_sources src
join public.project_order_sewing_completions done
  on done.completion_id = src.completion_id
join public.project_order_sewing_assignments a
  on a.assignment_id = done.assignment_id
join public.project_order_sewing_components c
  on c.component_id = a.component_id
join public.project_order_products p
  on p.product_id = c.product_id;


-- Views execute with caller privileges so the underlying payroll-source RLS
-- remains effective; only Owner can see source rows under the base policies.
grant select on public.v_project_order_payroll_by_employee_period,
                public.v_project_order_payroll_detail
to authenticated;

-- Explicitly do not auto-upsert payroll_items here. Current legacy syncJahitPayroll()
-- owns the employee-period summary and can overwrite it. First refactor that
-- function to calculate REGULAR + PROJECT components deterministically.
--
-- RLS for the Project Order source tables is enabled by the base schema draft.
-- The payroll-source table is Owner-only there; these views use security_invoker
-- so that the underlying Owner-only policy remains effective.

-- Review checklist before any execution:
-- 1. Apply the base Project Order draft to the approved target only after review and backup.
-- 2. Verify actual employees/payroll_periods/payroll_items schemas and FKs match.
-- 3. Base draft includes row-locking triggers for assignment and completion totals.
-- 4. Implement trusted server-side authorization: Owner creates payroll source;
--    Produksi can report completion but cannot set employee/rate/period/payroll.
-- 5. Refactor legacy syncJahitPayroll() so its regular subtotal is not overwritten
--    and total gross = regular gross + Project Order source gross.
-- 6. Preserve paid_amount from payroll_payments and recompute remaining_amount.
-- 7. Closed periods must reject new sources and edits; corrections require audited reversal.
-- 8. Test idempotency: unique completion_id prevents a second source row for same batch.


-- ===== SOURCE: supabase/drafts/20261202_piecework_rates_payroll_draft.sql =====
-- DRAFT ONLY — ONPOINT production piecework rates and individual completion ledger
-- Branch: feature/project-order
-- DO NOT EXECUTE ON PRODUCTION without separate explicit user approval.
-- This extends the existing payroll model without changing existing payroll rows.

-- Owner-maintained tariff catalog. Effective rates are copied into completion rows.
create table if not exists public.production_piecework_rates (
  rate_id text primary key,
  application_type text not null check (application_type in ('Sablon DTF','Sablon Plastisol','Jersey','Bordir')),
  division text not null check (division in ('Jahit','Sablon')),
  rate_per_piece numeric(14,2) not null default 0 check (rate_per_piece >= 0),
  active boolean not null default true,
  updated_at timestamptz not null default now(),
  updated_by uuid
);
create unique index if not exists uq_production_piecework_rates_type_division
  on public.production_piecework_rates(application_type, division);

-- One immutable line per employee, order/product, production stage and completion event.
-- Includes bonus pieces because qty_completed is actual physical pieces completed.
create table if not exists public.production_piecework_completions (
  completion_id text primary key,
  order_id text not null references public.orders(order_id) on delete restrict,
  product_ref text,
  application_type text not null check (application_type in ('Sablon DTF','Sablon Plastisol','Jersey','Bordir')),
  division text not null check (division in ('Jahit','Sablon')),
  employee_id text not null references public.employees(employee_id) on delete restrict,
  period_id text not null references public.payroll_periods(period_id) on delete restrict,
  qty_completed integer not null check (qty_completed > 0),
  rate_per_piece numeric(14,2) not null check (rate_per_piece >= 0),
  amount numeric(14,2) generated always as (qty_completed * rate_per_piece) stored,
  completed_at timestamptz not null default now(),
  note text,
  created_by uuid,
  created_at timestamptz not null default now()
);
create index if not exists idx_piecework_completion_period_employee
  on public.production_piecework_completions(period_id, employee_id, division);
create index if not exists idx_piecework_completion_order
  on public.production_piecework_completions(order_id, completed_at);

-- Read-only rollup; payroll_items remains the existing employee-period summary.
create or replace view public.v_production_piecework_payroll_rollup
with (security_invoker = true) as
select c.period_id, c.employee_id, e.name as employee_name, c.division,
       sum(c.qty_completed)::bigint as qty,
       sum(c.amount)::numeric(14,2) as gross_amount,
       case when sum(c.qty_completed)=0 then 0
            else round(sum(c.amount)/sum(c.qty_completed),2) end as weighted_rate,
       count(*)::bigint as completion_count
from public.production_piecework_completions c
join public.employees e on e.employee_id=c.employee_id
group by c.period_id,c.employee_id,e.name,c.division;

-- Trusted authorization uses the existing public.users mapping:
-- public.users.auth_user_id = auth.uid(), public.users.role in owner/cs/produksi.
-- This helper is scoped to the new piecework feature.
create or replace function public.onpoint_piecework_current_role()
returns text
language sql
stable
security definer
set search_path = public, pg_temp
as $$
  select u.role
  from public.users u
  where u.auth_user_id = auth.uid()
    and coalesce(u.active, true) = true
  limit 1;
$$;

revoke all on function public.onpoint_piecework_current_role() from public;
grant execute on function public.onpoint_piecework_current_role() to authenticated;

alter table public.production_piecework_rates enable row level security;
alter table public.production_piecework_completions enable row level security;

drop policy if exists piecework_rates_read on public.production_piecework_rates;
create policy piecework_rates_read on public.production_piecework_rates
for select to authenticated
using (public.onpoint_piecework_current_role() in ('owner','cs','produksi'));

drop policy if exists piecework_rates_owner_manage on public.production_piecework_rates;
create policy piecework_rates_owner_manage on public.production_piecework_rates
for all to authenticated
using (public.onpoint_piecework_current_role() = 'owner')
with check (public.onpoint_piecework_current_role() = 'owner');

drop policy if exists piecework_completions_read on public.production_piecework_completions;
create policy piecework_completions_read on public.production_piecework_completions
for select to authenticated
using (public.onpoint_piecework_current_role() in ('owner','produksi'));

drop policy if exists piecework_completions_report on public.production_piecework_completions;
create policy piecework_completions_report on public.production_piecework_completions
for insert to authenticated
with check (public.onpoint_piecework_current_role() in ('owner','produksi'));

grant select, insert, update, delete on public.production_piecework_rates to authenticated;
grant select, insert on public.production_piecework_completions to authenticated;
grant select on public.v_production_piecework_payroll_rollup to authenticated;

-- Resolve the rate from the trusted catalog and validate employee + period.
-- Client-supplied rate_per_piece and amount are never trusted.
create or replace function public.validate_production_piecework_completion()
returns trigger
language plpgsql
security invoker
set search_path = public, pg_temp
as $$
declare
  v_rate numeric(14,2);
  v_employee_division text;
  v_period_status text;
  v_start date;
  v_end date;
begin
  if tg_op = 'UPDATE' then
    raise exception 'Catatan hasil kerja bersifat tetap; buat koreksi ter-audit, jangan ubah catatan lama';
  end if;

  if new.application_type in ('Sablon DTF','Jersey','Bordir') and new.division <> 'Jahit' then
    raise exception 'Aplikasi ini hanya memiliki komponen upah Jahit';
  end if;
  if new.application_type = 'Sablon Plastisol' and new.division not in ('Jahit','Sablon') then
    raise exception 'Divisi Plastisol harus Jahit atau Sablon';
  end if;

  select division into v_employee_division
  from public.employees
  where employee_id = new.employee_id and active = true;

  if not found then
    raise exception 'Karyawan tidak aktif atau tidak ditemukan';
  end if;
  if lower(v_employee_division) <> lower(new.division) then
    raise exception 'Divisi karyawan tidak sesuai dengan komponen pekerjaan';
  end if;

  select rate_per_piece into v_rate
  from public.production_piecework_rates
  where application_type = new.application_type
    and division = new.division
    and active = true
  for share;

  if not found then
    raise exception 'Tarif aktif untuk aplikasi dan divisi ini belum diatur Owner';
  end if;

  select status, start_date, end_date into v_period_status, v_start, v_end
  from public.payroll_periods
  where period_id = new.period_id
  for share;

  if not found then
    raise exception 'Periode payroll tidak ditemukan';
  end if;
  if upper(v_period_status) <> 'OPEN' then
    raise exception 'Periode payroll sudah ditutup';
  end if;
  if new.completed_at::date < v_start or new.completed_at::date > v_end then
    raise exception 'Tanggal hasil kerja berada di luar tanggal periode payroll';
  end if;

  new.rate_per_piece := v_rate;
  new.created_by := auth.uid();
  return new;
end;
$$;

drop trigger if exists trg_validate_production_piecework_completion
  on public.production_piecework_completions;
create trigger trg_validate_production_piecework_completion
before insert or update on public.production_piecework_completions
for each row execute function public.validate_production_piecework_completion();

-- Rates can be edited only by Owner. Completion rows have no UPDATE/DELETE
-- policy: correction/reversal workflow must be designed before production use.

-- This draft intentionally stops before enabling policies or writing payroll_items.


-- ===== SOURCE: supabase/drafts/20261202_unified_piecework_payroll_draft.sql =====
-- DRAFT ONLY — Unified ONPOINT piecework payroll source
-- Branch: feature/project-order
-- Depends on:
--   1) supabase/drafts/20261130_project_order_schema_draft.sql
--   2) supabase/drafts/20261130_project_order_payroll_bridge_draft.sql
--   3) supabase/drafts/20261202_piecework_rates_payroll_draft.sql
-- DO NOT EXECUTE ON PRODUCTION. Review and test only in an isolated staging DB.
--
-- Source ownership:
--   REGULAR order -> production_piecework_completions
--   PROJECT order -> project_order_sewing_completions -> project_order_payroll_sources
-- A PROJECT order must never be entered into the generic production completion ledger.
-- A REGULAR order with any explicit Jahit completion ledger row is excluded from
-- the legacy whole-order fallback in syncJahitPayroll().

-- Generic completion ledger is exclusively for REGULAR orders.
-- This prevents the same Project Order batch being recorded in both ledgers.
create or replace function public.validate_production_piecework_completion()
returns trigger
language plpgsql
security invoker
set search_path = public, pg_temp
as $$
declare
  v_rate numeric(14,2);
  v_employee_division text;
  v_order_type text;
  v_period_status text;
  v_start date;
  v_end date;
begin
  if tg_op = 'UPDATE' then
    raise exception 'Catatan hasil kerja bersifat tetap; buat koreksi ter-audit, jangan ubah catatan lama';
  end if;

  select upper(coalesce(order_type, 'REGULAR'))
    into v_order_type
  from public.orders
  where order_id = new.order_id;

  if not found then
    raise exception 'Order tidak ditemukan';
  end if;
  if v_order_type <> 'REGULAR' then
    raise exception 'Project Order wajib menggunakan ledger penyelesaian komponen Project Order';
  end if;

  if new.application_type in ('Sablon DTF','Jersey','Bordir') and new.division <> 'Jahit' then
    raise exception 'Aplikasi ini hanya memiliki komponen upah Jahit';
  end if;
  if new.application_type = 'Sablon Plastisol' and new.division not in ('Jahit','Sablon') then
    raise exception 'Divisi Plastisol harus Jahit atau Sablon';
  end if;

  select division into v_employee_division
  from public.employees
  where employee_id = new.employee_id and active = true;

  if not found then
    raise exception 'Karyawan tidak aktif atau tidak ditemukan';
  end if;
  if lower(v_employee_division) <> lower(new.division) then
    raise exception 'Divisi karyawan tidak sesuai dengan komponen pekerjaan';
  end if;

  select rate_per_piece into v_rate
  from public.production_piecework_rates
  where application_type = new.application_type
    and division = new.division
    and active = true
  for share;

  if not found then
    raise exception 'Tarif aktif untuk aplikasi dan divisi ini belum diatur Owner';
  end if;

  select status, start_date, end_date into v_period_status, v_start, v_end
  from public.payroll_periods
  where period_id = new.period_id
  for share;

  if not found then
    raise exception 'Periode payroll tidak ditemukan';
  end if;
  if upper(v_period_status) <> 'OPEN' then
    raise exception 'Periode payroll sudah ditutup';
  end if;
  if new.completed_at::date < v_start or new.completed_at::date > v_end then
    raise exception 'Tanggal hasil kerja berada di luar tanggal periode payroll';
  end if;

  new.rate_per_piece := v_rate;
  new.created_by := auth.uid();
  return new;
end;
$$;

-- One canonical read-only source for payroll aggregation and drill-down.
-- source_type/source_key retain provenance and make reconciliation possible.
create or replace view public.v_onpoint_piecework_payroll_sources
with (security_invoker = true) as
select
  'REGULAR_PIECEWORK'::text as source_type,
  ('REGULAR:' || c.completion_id)::text as source_key,
  c.completion_id,
  c.order_id,
  c.product_ref,
  c.period_id,
  c.employee_id,
  c.division,
  c.qty_completed::bigint as qty,
  c.rate_per_piece,
  c.amount,
  c.completed_at,
  c.note
from public.production_piecework_completions c
join public.orders o on o.order_id = c.order_id
where upper(coalesce(o.order_type, 'REGULAR')) = 'REGULAR'

union all

select
  'PROJECT_ORDER'::text as source_type,
  ('PROJECT:' || src.payroll_source_id)::text as source_key,
  src.completion_id,
  p.order_id,
  p.product_id as product_ref,
  src.period_id,
  src.employee_id,
  src.division,
  src.qty::bigint as qty,
  src.rate_per_piece,
  src.amount,
  done.completed_at,
  done.note
from public.project_order_payroll_sources src
join public.project_order_sewing_completions done
  on done.completion_id = src.completion_id
join public.project_order_sewing_assignments a
  on a.assignment_id = done.assignment_id
join public.project_order_sewing_components c
  on c.component_id = a.component_id
join public.project_order_products p
  on p.product_id = c.product_id;

grant select on public.v_onpoint_piecework_payroll_sources to authenticated;

-- Reconciliation helper: totals by source type, period, employee and division.
create or replace view public.v_onpoint_piecework_payroll_summary
with (security_invoker = true) as
select
  period_id,
  employee_id,
  division,
  source_type,
  sum(qty)::bigint as qty,
  sum(amount)::numeric(14,2) as gross_amount,
  count(*)::bigint as batch_count
from public.v_onpoint_piecework_payroll_sources
group by period_id, employee_id, division, source_type;

grant select on public.v_onpoint_piecework_payroll_summary to authenticated;

-- Validation checklist (staging only):
-- 1. REGULAR order completion inserts into production_piecework_completions and appears once.
-- 2. PROJECT order insert into production_piecework_completions is rejected by trigger.
-- 3. PROJECT sewing completion is sourced only through project_order_payroll_sources.
-- 4. One project completion cannot create two project payroll source rows (unique completion_id).
-- 5. Unified view shows both source types without duplicate completion IDs.
-- 6. A REGULAR order with any Jahit completion row is excluded from legacy fallback in frontend.
-- 7. A REGULAR order without completion rows remains eligible for legacy fallback.
-- 8. Re-running sync reads totals; it does not increment source rows or payroll payments.
-- 9. Paid amount remains derived from payroll_payments and is not reset by sync.


-- Atomic Project Order persistence. SECURITY INVOKER keeps table grants and RLS in force.
create or replace function public.onpoint_project_upsert_jsonb_row(
  p_table text, p_conflict_column text, p_row jsonb
) returns void
language plpgsql security invoker
set search_path = public, pg_temp
as $upsert$
declare v_columns text; v_values text; v_updates text;
begin
  if public.onpoint_project_current_role() not in ('owner','cs') then
    raise exception 'Akses ditolak: hanya Owner/CS yang dapat menyimpan Project Order.';
  end if;
  if p_table not in ('orders','payments','customers') then
    raise exception 'Tabel tidak diizinkan untuk upsert Project Order.';
  end if;
  if p_row is null or jsonb_typeof(p_row) <> 'object'
     or not (p_row ? p_conflict_column)
     or nullif(p_row->>p_conflict_column,'') is null then
    raise exception 'Payload/kunci konflik tidak valid untuk tabel %.',p_table;
  end if;
  if (p_table,p_conflict_column) not in (('orders','order_id'),('payments','payment_id'),('customers','customer_id')) then
    raise exception 'Kunci konflik tidak diizinkan.';
  end if;
  select
    string_agg(format('%I',c.column_name),', ' order by c.ordinal_position),
    string_agg(format('(jsonb_populate_record(NULL::public.%I,$1)).%I',p_table,c.column_name),', ' order by c.ordinal_position),
    string_agg(format('%I = EXCLUDED.%I',c.column_name,c.column_name),', ' order by c.ordinal_position)
      filter (where c.column_name <> p_conflict_column)
  into v_columns,v_values,v_updates
  from information_schema.columns c
  where c.table_schema='public' and c.table_name=p_table
    and c.is_generated='NEVER' and c.is_identity='NO'
    and p_row ? c.column_name;
  if v_columns is null then raise exception 'Tidak ada kolom yang cocok untuk tabel %.',p_table; end if;
  if v_updates is null then
    execute format('insert into public.%I (%s) select %s on conflict (%I) do nothing',p_table,v_columns,v_values,p_conflict_column) using p_row;
  else
    execute format('insert into public.%I (%s) select %s on conflict (%I) do update set %s',p_table,v_columns,v_values,p_conflict_column,v_updates) using p_row;
  end if;
end
$upsert$;
revoke all on function public.onpoint_project_upsert_jsonb_row(text,text,jsonb) from public;
grant execute on function public.onpoint_project_upsert_jsonb_row(text,text,jsonb) to authenticated;

create or replace function public.save_project_order_atomic(
  p_order jsonb, p_products jsonb, p_initial_payment jsonb default null, p_customer jsonb default null
) returns jsonb
language plpgsql security invoker
set search_path = public, pg_temp
as $save$
declare
  v_order_id text; v_product jsonb; v_size jsonb;
  v_product_qty integer; v_total_qty integer := 0;
  v_product_count integer := 0; v_size_count integer := 0;
  v_dp numeric(14,2) := 0;
begin
  if public.onpoint_project_current_role() not in ('owner','cs') then
    raise exception 'Akses ditolak: hanya Owner/CS yang dapat membuat Project Order.';
  end if;
  if p_order is null or jsonb_typeof(p_order) <> 'object'
     or p_products is null or jsonb_typeof(p_products) <> 'array'
     or jsonb_array_length(p_products)=0 then
    raise exception 'Data Project Order tidak lengkap.';
  end if;
  v_order_id := nullif(trim(p_order->>'order_id'),'');
  if v_order_id is null then raise exception 'Order ID wajib diisi.'; end if;
  if upper(coalesce(p_order->>'order_type','')) <> 'PROJECT' then
    raise exception 'Jenis order harus PROJECT.';
  end if;

  for v_product in select value from jsonb_array_elements(p_products)
  loop
    if nullif(trim(v_product->>'id'),'') is null
       or nullif(trim(v_product->>'name'),'') is null
       or jsonb_typeof(coalesce(v_product->'sizes','null'::jsonb)) <> 'array'
       or jsonb_array_length(coalesce(v_product->'sizes','[]'::jsonb))=0 then
      raise exception 'Setiap produk wajib memiliki ID, nama, dan rincian ukuran.';
    end if;
    select coalesce(sum(coalesce((z.value->>'qty')::integer,0)),0)
      into v_product_qty
    from jsonb_array_elements(v_product->'sizes') z(value);
    if v_product_qty <= 0 then raise exception 'Qty produk harus lebih dari nol.'; end if;
    if coalesce((v_product->>'qtyTotal')::integer,v_product_qty) <> v_product_qty then
      raise exception 'Total qty produk tidak sama dengan rincian ukuran.';
    end if;
    if exists (
      select 1 from jsonb_array_elements(v_product->'sizes') z(value)
      where nullif(trim(z.value->>'size'),'') is null or coalesce((z.value->>'qty')::integer,0) <= 0
    ) then raise exception 'Ukuran wajib diisi dan qty setiap baris harus lebih dari nol.'; end if;
    v_total_qty := v_total_qty + v_product_qty;
  end loop;
  if v_total_qty < 100 then raise exception 'Project Order minimal 100 pcs. Total saat ini % pcs.',v_total_qty; end if;
  if coalesce((p_order->>'total_qty')::integer,v_total_qty) <> v_total_qty then
    raise exception 'Total qty order tidak sama dengan rincian produk.';
  end if;

  perform public.onpoint_project_upsert_jsonb_row('orders','order_id',p_order);

  for v_product in select value from jsonb_array_elements(p_products)
  loop
    insert into public.project_order_products(
      product_id,order_id,product_name,fabric,print_method,color,specifications,
      qty_total,unit_price,subtotal,production_status,sort_order
    ) values (
      v_product->>'id',v_order_id,v_product->>'name',v_product->>'fabric',
      v_product->>'printMethod',v_product->>'color',v_product->>'specifications',
      coalesce((v_product->>'qtyTotal')::integer,0),
      coalesce((v_product->>'unitPrice')::numeric,0),
      coalesce((v_product->>'subtotal')::numeric,0),
      'Menunggu Desain',v_product_count
    )
    on conflict (product_id) do update set
      order_id=excluded.order_id,product_name=excluded.product_name,fabric=excluded.fabric,
      print_method=excluded.print_method,color=excluded.color,specifications=excluded.specifications,
      qty_total=excluded.qty_total,unit_price=excluded.unit_price,subtotal=excluded.subtotal,updated_at=now();
    v_product_count := v_product_count + 1;

    for v_size in select value from jsonb_array_elements(v_product->'sizes')
    loop
      insert into public.project_order_product_sizes(
        product_size_id,product_id,category,size,sleeve,qty,unit_price,subtotal,bonus
      ) values (
        v_size->>'id',v_product->>'id',v_size->>'category',v_size->>'size',v_size->>'sleeve',
        coalesce((v_size->>'qty')::integer,0),
        case when coalesce((v_size->>'bonus')::boolean,false) then 0 else coalesce((v_size->>'price')::numeric,0) end,
        case when coalesce((v_size->>'bonus')::boolean,false) then 0
             else coalesce((v_size->>'qty')::numeric,0)*coalesce((v_size->>'price')::numeric,0) end,
        coalesce((v_size->>'bonus')::boolean,false)
      )
      on conflict (product_size_id) do update set
        product_id=excluded.product_id,category=excluded.category,size=excluded.size,sleeve=excluded.sleeve,
        qty=excluded.qty,unit_price=excluded.unit_price,subtotal=excluded.subtotal,bonus=excluded.bonus;
      v_size_count := v_size_count + 1;
    end loop;
  end loop;

  v_dp := coalesce((p_order->>'dp')::numeric,0);
  if v_dp > 0 then
    if p_initial_payment is null or p_initial_payment->>'order_id' <> v_order_id
       or coalesce((p_initial_payment->>'amount')::numeric,0) <> v_dp then
      raise exception 'Transaksi DP awal wajib tersedia dan harus sama dengan nominal DP order.';
    end if;
    perform public.onpoint_project_upsert_jsonb_row('payments','payment_id',p_initial_payment);
  elsif p_initial_payment is not null then
    raise exception 'Transaksi DP tidak boleh dikirim jika nominal DP order nol.';
  end if;
  if p_customer is null or nullif(trim(p_customer->>'customer_id'),'') is null then
    raise exception 'Data pelanggan wajib disertakan.';
  end if;
  perform public.onpoint_project_upsert_jsonb_row('customers','customer_id',p_customer);

  return jsonb_build_object('ok',true,'order_id',v_order_id,'total_qty',v_total_qty,
    'product_count',v_product_count,'size_count',v_size_count,'initial_dp_saved',(v_dp>0));
end
$save$;
revoke all on function public.save_project_order_atomic(jsonb,jsonb,jsonb,jsonb) from public;
grant execute on function public.save_project_order_atomic(jsonb,jsonb,jsonb,jsonb) to authenticated;
-- Tenant hardening for Project Order and its regular piecework bridge.
-- Requires the Project Order base migration and the existing KMS tenant helpers.
begin;

do $$
declare r record; v_has_null boolean;
begin
  if to_regclass('public.tenants') is null
     or to_regclass('public.users') is null
     or to_regprocedure('public.app_current_tenant_id()') is null
     or to_regprocedure('public.enforce_row_tenant_id()') is null then
    raise exception 'TENANT PREFLIGHT: KMS tenant helpers and public.tenants are required.';
  end if;

  for r in
    select unnest(array[
      'project_order_products','project_order_product_sizes','project_order_production_logs',
      'sewing_rate_catalog','project_order_sewing_components','project_order_sewing_component_sizes',
      'project_order_sewing_assignments','project_order_sewing_completions','project_order_payroll_sources',
      'production_piecework_rates','production_piecework_completions'
    ]) as table_name
  loop
    execute format('alter table public.%I add column if not exists tenant_id uuid',r.table_name);
    execute format('alter table public.%I alter column tenant_id set default public.app_current_tenant_id()',r.table_name);
    if exists (select 1 from pg_attribute where attrelid=format('public.%I',r.table_name)::regclass and attname='tenant_id' and not attisdropped) then
      execute format('select exists(select 1 from public.%I where tenant_id is null)',r.table_name) into v_has_null;
    if v_has_null then raise exception 'TENANT PREFLIGHT: table % contains rows without tenant_id; map them explicitly before applying.',r.table_name; end if;
    end if;
    if not exists (
      select 1 from pg_constraint
      where conrelid = format('public.%I',r.table_name)::regclass
        and conname = r.table_name || '_tenant_id_fkey'
    ) then
      execute format('alter table public.%I add constraint %I foreign key (tenant_id) references public.tenants(tenant_id) on delete restrict',r.table_name,r.table_name || '_tenant_id_fkey');
    end if;
    execute format('alter table public.%I alter column tenant_id set not null',r.table_name);
  end loop;
end $$;

-- Existing core tables must receive tenant_id from the authenticated profile
-- when Project Order atomically creates/updates the parent order, DP payment,
-- and customer. This trigger never permits changing an existing row's tenant.
do $$
declare t text;
begin
  foreach t in array array['orders','payments','customers'] loop
    execute format('drop trigger if exists trg_enforce_tenant_id on public.%I',t);
    execute format('create trigger trg_enforce_tenant_id before insert or update on public.%I for each row execute function public.enforce_row_tenant_id()',t);
  end loop;
end $$;

-- The same trusted tenant enforcement applies to every Project Order table.
do $$
declare t text;
begin
  foreach t in array array[
    'project_order_products','project_order_product_sizes','project_order_production_logs',
    'sewing_rate_catalog','project_order_sewing_components','project_order_sewing_component_sizes',
    'project_order_sewing_assignments','project_order_sewing_completions','project_order_payroll_sources',
    'production_piecework_rates','production_piecework_completions'
  ] loop
    execute format('drop trigger if exists trg_enforce_tenant_id on public.%I',t);
    execute format('create trigger trg_enforce_tenant_id before insert or update on public.%I for each row execute function public.enforce_row_tenant_id()',t);
  end loop;
end $$;

-- Validate every cross-table reference against the active tenant, including
-- references made by SECURITY DEFINER payroll triggers.
create or replace function public.onpoint_assert_project_tenant_relations()
returns trigger
language plpgsql
security invoker
set search_path = public, pg_temp
as $$
declare v_parent_tenant uuid;
begin
  if tg_table_name = 'project_order_products' then
    select tenant_id into v_parent_tenant from public.orders where order_id=new.order_id;
  elsif tg_table_name in ('project_order_product_sizes','project_order_production_logs','project_order_sewing_components') then
    select tenant_id into v_parent_tenant from public.project_order_products where product_id=new.product_id;
    if tg_table_name='project_order_sewing_components' then
      if new.rate_id is not null then
        if v_parent_tenant is distinct from new.tenant_id then raise exception 'Tenant produk jahit tidak sesuai.'; end if;
        select tenant_id into v_parent_tenant from public.sewing_rate_catalog where rate_id=new.rate_id;
      end if;
    end if;
  elsif tg_table_name = 'project_order_sewing_component_sizes' then
    select tenant_id into v_parent_tenant from public.project_order_sewing_components where component_id=new.component_id;
  elsif tg_table_name = 'project_order_sewing_assignments' then
    select tenant_id into v_parent_tenant from public.project_order_sewing_components where component_id=new.component_id;
    if v_parent_tenant is distinct from new.tenant_id then raise exception 'Tenant komponen jahit tidak sesuai.'; end if;
    select tenant_id into v_parent_tenant from public.employees where employee_id=new.employee_id;
  elsif tg_table_name = 'project_order_sewing_completions' then
    select tenant_id into v_parent_tenant from public.project_order_sewing_assignments where assignment_id=new.assignment_id;
  elsif tg_table_name = 'project_order_payroll_sources' then
    select tenant_id into v_parent_tenant from public.project_order_sewing_completions where completion_id=new.completion_id;
    if v_parent_tenant is distinct from new.tenant_id then raise exception 'Tenant penyelesaian jahit tidak sesuai.'; end if;
    select tenant_id into v_parent_tenant from public.payroll_periods where period_id=new.period_id;
    if v_parent_tenant is distinct from new.tenant_id then raise exception 'Tenant periode payroll tidak sesuai.'; end if;
    select tenant_id into v_parent_tenant from public.employees where employee_id=new.employee_id;
  elsif tg_table_name = 'production_piecework_completions' then
    select tenant_id into v_parent_tenant from public.orders where order_id=new.order_id;
    if v_parent_tenant is distinct from new.tenant_id then raise exception 'Tenant order tidak sesuai.'; end if;
    select tenant_id into v_parent_tenant from public.employees where employee_id=new.employee_id;
    if v_parent_tenant is distinct from new.tenant_id then raise exception 'Tenant karyawan tidak sesuai.'; end if;
    select tenant_id into v_parent_tenant from public.payroll_periods where period_id=new.period_id;
  end if;

  if v_parent_tenant is null or v_parent_tenant is distinct from new.tenant_id then
    raise exception 'Relasi data tidak ditemukan atau berasal dari tenant lain.';
  end if;
  return new;
end;
$$;

do $$
declare t text;
begin
  foreach t in array array[
    'project_order_products','project_order_product_sizes','project_order_production_logs',
    'project_order_sewing_components','project_order_sewing_component_sizes',
    'project_order_sewing_assignments','project_order_sewing_completions',
    'project_order_payroll_sources','production_piecework_completions'
  ] loop
    execute format('drop trigger if exists trg_project_tenant_relations on public.%I',t);
    execute format('create trigger trg_project_tenant_relations before insert or update on public.%I for each row execute function public.onpoint_assert_project_tenant_relations()',t);
  end loop;
end $$;

-- Normalize role helpers and expose the tenant-scoped employee selector.
create or replace function public.onpoint_project_current_role()
returns text language sql stable security definer
set search_path = public, auth, pg_temp
as $$
  select lower(u.role) from public.users u
  where u.auth_user_id=auth.uid() and u.active=true
  limit 1;
$$;
revoke all on function public.onpoint_project_current_role() from public;
grant execute on function public.onpoint_project_current_role() to authenticated;

create or replace function public.onpoint_piecework_current_role()
returns text language sql stable security definer
set search_path = public, auth, pg_temp
as $$
  select lower(u.role) from public.users u
  where u.auth_user_id=auth.uid() and u.active=true
  limit 1;
$$;
revoke all on function public.onpoint_piecework_current_role() from public;
grant execute on function public.onpoint_piecework_current_role() to authenticated;

create or replace view public.v_project_sewing_active_employees
with (security_invoker=false) as
select employee_id,name,division,active
from public.employees
where active=true and tenant_id=public.app_current_tenant_id()
  and public.onpoint_project_current_role() in ('owner','cs','produksi');

-- Tenant isolation is restrictive so existing role policies cannot widen access.
alter table public.orders enable row level security;
alter table public.customers enable row level security;
alter table public.payments enable row level security;

drop policy if exists orders_tenant_isolation on public.orders;
create policy orders_tenant_isolation on public.orders as restrictive
for all to authenticated
using (tenant_id=public.app_current_tenant_id())
with check (tenant_id=public.app_current_tenant_id());
drop policy if exists customers_tenant_isolation on public.customers;
create policy customers_tenant_isolation on public.customers as restrictive
for all to authenticated
using (tenant_id=public.app_current_tenant_id())
with check (tenant_id=public.app_current_tenant_id());
drop policy if exists payments_tenant_isolation on public.payments;
create policy payments_tenant_isolation on public.payments as restrictive
for all to authenticated
using (tenant_id=public.app_current_tenant_id())
with check (tenant_id=public.app_current_tenant_id());

-- Rebuild Project Order RLS with tenant boundary plus role permissions.
do $$
declare t text; p record;
begin
  foreach t in array array[
    'project_order_products','project_order_product_sizes','project_order_production_logs',
    'sewing_rate_catalog','project_order_sewing_components','project_order_sewing_component_sizes',
    'project_order_sewing_assignments','project_order_sewing_completions','project_order_payroll_sources',
    'production_piecework_rates','production_piecework_completions'
  ] loop
    for p in select policyname from pg_policies where schemaname='public' and tablename=t loop
      execute format('drop policy %I on public.%I',p.policyname,t);
    end loop;
  end loop;
end $$;

create policy project_products_read on public.project_order_products
for select to authenticated using (tenant_id=public.app_current_tenant_id() and public.onpoint_project_current_role() in ('owner','cs','produksi'));
create policy project_products_manage on public.project_order_products
for all to authenticated using (tenant_id=public.app_current_tenant_id() and public.onpoint_project_current_role() in ('owner','cs'))
with check (tenant_id=public.app_current_tenant_id() and public.onpoint_project_current_role() in ('owner','cs'));

create policy project_sizes_read on public.project_order_product_sizes
for select to authenticated using (tenant_id=public.app_current_tenant_id() and public.onpoint_project_current_role() in ('owner','cs','produksi'));
create policy project_sizes_manage on public.project_order_product_sizes
for all to authenticated using (tenant_id=public.app_current_tenant_id() and public.onpoint_project_current_role() in ('owner','cs'))
with check (tenant_id=public.app_current_tenant_id() and public.onpoint_project_current_role() in ('owner','cs'));

create policy project_logs_read on public.project_order_production_logs
for select to authenticated using (tenant_id=public.app_current_tenant_id() and public.onpoint_project_current_role() in ('owner','cs','produksi'));
create policy project_logs_insert on public.project_order_production_logs
for insert to authenticated with check (tenant_id=public.app_current_tenant_id() and public.onpoint_project_current_role() in ('owner','cs','produksi'));

create policy sewing_rates_read on public.sewing_rate_catalog
for select to authenticated using (tenant_id=public.app_current_tenant_id() and public.onpoint_project_current_role() in ('owner','cs','produksi'));
create policy sewing_rates_owner_manage on public.sewing_rate_catalog
for all to authenticated using (tenant_id=public.app_current_tenant_id() and public.onpoint_project_current_role()='owner')
with check (tenant_id=public.app_current_tenant_id() and public.onpoint_project_current_role()='owner');

create policy sewing_components_read on public.project_order_sewing_components
for select to authenticated using (tenant_id=public.app_current_tenant_id() and public.onpoint_project_current_role() in ('owner','cs','produksi'));
create policy sewing_components_manage on public.project_order_sewing_components
for all to authenticated using (tenant_id=public.app_current_tenant_id() and public.onpoint_project_current_role() in ('owner','cs'))
with check (tenant_id=public.app_current_tenant_id() and public.onpoint_project_current_role() in ('owner','cs'));

create policy sewing_component_sizes_read on public.project_order_sewing_component_sizes
for select to authenticated using (tenant_id=public.app_current_tenant_id() and public.onpoint_project_current_role() in ('owner','cs','produksi'));
create policy sewing_component_sizes_manage on public.project_order_sewing_component_sizes
for all to authenticated using (tenant_id=public.app_current_tenant_id() and public.onpoint_project_current_role() in ('owner','cs'))
with check (tenant_id=public.app_current_tenant_id() and public.onpoint_project_current_role() in ('owner','cs'));

create policy sewing_assignments_read on public.project_order_sewing_assignments
for select to authenticated using (tenant_id=public.app_current_tenant_id() and public.onpoint_project_current_role() in ('owner','cs','produksi'));
create policy sewing_assignments_manage on public.project_order_sewing_assignments
for all to authenticated using (tenant_id=public.app_current_tenant_id() and public.onpoint_project_current_role() in ('owner','cs'))
with check (tenant_id=public.app_current_tenant_id() and public.onpoint_project_current_role() in ('owner','cs'));

create policy sewing_completions_read on public.project_order_sewing_completions
for select to authenticated using (tenant_id=public.app_current_tenant_id() and public.onpoint_project_current_role() in ('owner','cs','produksi'));
create policy sewing_completions_report on public.project_order_sewing_completions
for insert to authenticated with check (tenant_id=public.app_current_tenant_id() and public.onpoint_project_current_role() in ('owner','produksi'));
create policy sewing_completions_owner_update on public.project_order_sewing_completions
for update to authenticated using (tenant_id=public.app_current_tenant_id() and public.onpoint_project_current_role()='owner')
with check (tenant_id=public.app_current_tenant_id() and public.onpoint_project_current_role()='owner');

create policy project_payroll_sources_owner_read on public.project_order_payroll_sources
for select to authenticated using (tenant_id=public.app_current_tenant_id() and public.onpoint_project_current_role()='owner');
create policy project_payroll_sources_owner_manage on public.project_order_payroll_sources
for all to authenticated using (tenant_id=public.app_current_tenant_id() and public.onpoint_project_current_role()='owner')
with check (tenant_id=public.app_current_tenant_id() and public.onpoint_project_current_role()='owner');

create policy piecework_rates_read on public.production_piecework_rates
for select to authenticated using (tenant_id=public.app_current_tenant_id() and public.onpoint_piecework_current_role() in ('owner','cs','produksi'));
create policy piecework_rates_owner_manage on public.production_piecework_rates
for all to authenticated using (tenant_id=public.app_current_tenant_id() and public.onpoint_piecework_current_role()='owner')
with check (tenant_id=public.app_current_tenant_id() and public.onpoint_piecework_current_role()='owner');

create policy piecework_completions_read on public.production_piecework_completions
for select to authenticated using (tenant_id=public.app_current_tenant_id() and public.onpoint_piecework_current_role() in ('owner','produksi'));
create policy piecework_completions_report on public.production_piecework_completions
for insert to authenticated with check (tenant_id=public.app_current_tenant_id() and public.onpoint_piecework_current_role() in ('owner','produksi'));

grant select,insert,update,delete on
  public.project_order_products,public.project_order_product_sizes,
  public.project_order_production_logs,public.sewing_rate_catalog,
  public.project_order_sewing_components,public.project_order_sewing_component_sizes,
  public.project_order_sewing_assignments,public.project_order_sewing_completions,
  public.project_order_payroll_sources,public.production_piecework_rates,
  public.production_piecework_completions to authenticated;
grant select on public.v_project_sewing_active_employees to authenticated;
-- Safe Project Order employee selector for installations without Community Order.
begin;
create or replace function public.onpoint_get_project_sewing_active_employees()
returns table(employee_id text,name text,division text,active boolean)
language sql stable security definer
set search_path=public,pg_temp
as $fn$
  select e.employee_id,e.name,e.division,e.active
  from public.employees e
  where e.active=true
    and e.tenant_id=public.app_current_tenant_id()
    and public.onpoint_project_current_role() in ('owner','cs','produksi');
$fn$;
revoke all on function public.onpoint_get_project_sewing_active_employees() from public,anon;
grant execute on function public.onpoint_get_project_sewing_active_employees() to authenticated;
create or replace view public.v_project_sewing_active_employees
with (security_invoker=true) as
select * from public.onpoint_get_project_sewing_active_employees();
grant select on public.v_project_sewing_active_employees to authenticated;

revoke all on function public.onpoint_project_current_role() from public,anon;
grant execute on function public.onpoint_project_current_role() to authenticated;
-- Tenant isolation for the existing ONPOINT operational tables used by the web app.
begin;

do $block$
declare t text;
begin
  foreach t in array array['order_items','expenses','stock','defects','notifications','settings'] loop
    execute format('alter table public.%I enable row level security',t);
    execute format('drop trigger if exists trg_enforce_tenant_id on public.%I',t);
    execute format('create trigger trg_enforce_tenant_id before insert or update on public.%I for each row execute function public.enforce_row_tenant_id()',t);
    execute format('drop policy if exists %I on public.%I',t||'_tenant_isolation',t);
    execute format('create policy %I on public.%I as restrictive for all to authenticated using (tenant_id=public.app_current_tenant_id()) with check (tenant_id=public.app_current_tenant_id())',t||'_tenant_isolation',t);
  end loop;
end $block$;

create or replace function public.onpoint_assert_core_order_tenant()
returns trigger language plpgsql security invoker
set search_path=public,pg_temp as $$
declare v_tenant uuid;
begin
  if tg_table_name='order_items' then
    select tenant_id into v_tenant from public.orders where order_id=new.order_id;
  elsif tg_table_name='payments' then
    select tenant_id into v_tenant from public.orders where order_id=new.order_id;
  end if;
  if v_tenant is null or v_tenant is distinct from new.tenant_id then
    raise exception 'Order tidak ditemukan atau berasal dari tenant lain.';
  end if;
  return new;
end $$;

drop trigger if exists trg_order_items_tenant_relation on public.order_items;
create trigger trg_order_items_tenant_relation before insert or update on public.order_items
for each row execute function public.onpoint_assert_core_order_tenant();
drop trigger if exists trg_payments_tenant_relation on public.payments;
create trigger trg_payments_tenant_relation before insert or update on public.payments
for each row execute function public.onpoint_assert_core_order_tenant();
commit;
