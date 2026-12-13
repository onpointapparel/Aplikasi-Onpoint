-- ONPOINT APPAREL — SINGLE-BUSINESS DATABASE APPLY PACKAGE
-- Target: Supabase project onpoint-apparel-v2 (feuycibgkdiyzvrvltbc)
-- Architecture: one business database; Owner / CS / Produksi roles; NO tenant table/column.
--
-- SAFETY GATES:
-- 1. Do NOT run this file until a full Production database backup is completed.
-- 2. Back up Storage bucket objects separately and verify a restore in an isolated project.
-- 3. Run production_single_business_preflight.sql and resolve every BLOCKER.
-- 4. Review the 14 legacy broad RLS policies and the 4 orphan payment records first.
-- 5. Run this package in an isolated restore/staging database and complete all regression tests.
-- 6. Apply to Production only after separate explicit approval from the Owner.
--
-- This package contains additive Project Order / Community Order objects and role security.
-- It intentionally does NOT create, alter, or depend on multi-tenant infrastructure.
-- It does NOT delete, move, or rewrite existing ONPOINT orders/payments/customers.
-- Apply as one transaction. Source components are listed before each section.
--
begin;

-- ======================================================================
-- SOURCE 1/6: supabase/migrations/20261204172249_project_order_complete.sql
-- ======================================================================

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

-- ======================================================================
-- SOURCE 2/6: supabase/migrations/20261206120000_community_order_persistence.sql
-- ======================================================================

-- ONPOINT Community Order Phase 2: persistence foundation
-- DRAFT FOR REVIEW ONLY. Do not execute on production without separate approval.
-- Additive schema; does not alter orders, order_items, payments, payroll, or existing customers.


create or replace function public.community_current_role()
returns text
language sql
stable
security definer
set search_path = public
as $$
  select lower(u.role)
  from public.users u
  where u.auth_user_id = auth.uid()
    and coalesce(u.active, true) = true
  limit 1
$$;

revoke all on function public.community_current_role() from public;
grant execute on function public.community_current_role() to authenticated;

create table if not exists public.community_projects (
  project_id uuid primary key default gen_random_uuid(),
  project_code text not null unique default ('COM-' || to_char(now(), 'YYYYMMDD') || '-' || upper(substr(replace(gen_random_uuid()::text, '-', ''), 1, 6))),
  project_name text not null check (length(trim(project_name)) > 0),
  customer_name text not null check (length(trim(customer_name)) > 0),
  customer_phone text,
  customer_id text references public.customers(customer_id) on update cascade on delete set null,
  deadline date,
  status text not null default 'ACTIVE' check (status in ('ACTIVE','WAITING_BATCH','CLOSED')),
  billing_mode text not null default 'PROJECT' check (billing_mode in ('PROJECT','DEPOSIT')),
  notes text,
  created_by uuid not null default auth.uid() references auth.users(id),
  updated_by uuid references auth.users(id),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  closed_at timestamptz,
  closed_by uuid references auth.users(id)
);

create table if not exists public.community_deposits (
  deposit_id uuid primary key default gen_random_uuid(),
  project_id uuid not null references public.community_projects(project_id) on delete restrict,
  deposit_code text not null,
  deposit_date date not null default current_date,
  notes text,
  created_by uuid not null default auth.uid() references auth.users(id),
  created_at timestamptz not null default now(),
  unique(project_id, deposit_code)
);

create table if not exists public.community_deposit_items (
  deposit_item_id uuid primary key default gen_random_uuid(),
  deposit_id uuid not null references public.community_deposits(deposit_id) on delete restrict,
  product_name text not null check (length(trim(product_name)) > 0),
  fabric_name text not null default '',
  size_label text not null check (length(trim(size_label)) > 0),
  quantity integer not null check (quantity > 0),
  unit_price numeric(14,2) not null default 0 check (unit_price >= 0),
  product_ref text,
  price_snapshot jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create table if not exists public.community_deposit_revisions (
  revision_id uuid primary key default gen_random_uuid(),
  deposit_item_id uuid not null references public.community_deposit_items(deposit_item_id) on delete restrict,
  old_quantity integer not null check (old_quantity >= 0),
  new_quantity integer not null check (new_quantity >= 0),
  reason text not null check (length(trim(reason)) > 0),
  changed_by uuid not null default auth.uid() references auth.users(id),
  changed_at timestamptz not null default now(),
  check (old_quantity <> new_quantity)
);

create table if not exists public.community_production_batches (
  batch_id uuid primary key default gen_random_uuid(),
  project_id uuid not null references public.community_projects(project_id) on delete restrict,
  batch_code text not null,
  batch_date date not null default current_date,
  status text not null default 'PLANNED' check (status in ('PLANNED','IN_PROGRESS','COMPLETED','CANCELLED')),
  notes text,
  created_by uuid not null default auth.uid() references auth.users(id),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique(project_id, batch_code)
);

create table if not exists public.community_batch_allocations (
  allocation_id uuid primary key default gen_random_uuid(),
  batch_id uuid not null references public.community_production_batches(batch_id) on delete restrict,
  deposit_item_id uuid not null references public.community_deposit_items(deposit_item_id) on delete restrict,
  quantity integer not null check (quantity > 0),
  created_by uuid not null default auth.uid() references auth.users(id),
  created_at timestamptz not null default now(),
  unique(batch_id, deposit_item_id)
);

create index if not exists idx_community_projects_status on public.community_projects(status);
create index if not exists idx_community_projects_customer on public.community_projects(customer_name);
create index if not exists idx_community_deposits_project_date on public.community_deposits(project_id, deposit_date);
create index if not exists idx_community_deposit_items_deposit on public.community_deposit_items(deposit_id);
create index if not exists idx_community_revisions_item on public.community_deposit_revisions(deposit_item_id, changed_at desc);
create index if not exists idx_community_batches_project on public.community_production_batches(project_id, batch_date);
create index if not exists idx_community_allocations_item on public.community_batch_allocations(deposit_item_id);

create or replace function public.community_set_updated_at()
returns trigger language plpgsql set search_path = public as $$
begin
  new.updated_at := now();
  return new;
end
$$;

drop trigger if exists trg_community_projects_updated_at on public.community_projects;
create trigger trg_community_projects_updated_at before update on public.community_projects
for each row execute function public.community_set_updated_at();
drop trigger if exists trg_community_items_updated_at on public.community_deposit_items;
create trigger trg_community_items_updated_at before update on public.community_deposit_items
for each row execute function public.community_set_updated_at();
drop trigger if exists trg_community_batches_updated_at on public.community_production_batches;
create trigger trg_community_batches_updated_at before update on public.community_production_batches
for each row execute function public.community_set_updated_at();

-- Serialize allocations per item so concurrent CS/production requests cannot over-allocate.
create or replace function public.community_validate_batch_allocation()
returns trigger language plpgsql security definer set search_path = public as $$
declare
  item_qty integer;
  item_project uuid;
  batch_project uuid;
  allocated_elsewhere integer;
begin
  select i.quantity, d.project_id
    into item_qty, item_project
  from public.community_deposit_items i
  join public.community_deposits d on d.deposit_id = i.deposit_id
  where i.deposit_item_id = new.deposit_item_id
  for update of i;

  if item_qty is null then raise exception 'Setoran item tidak ditemukan.'; end if;

  select project_id into batch_project
  from public.community_production_batches
  where batch_id = new.batch_id;

  if batch_project is null or batch_project <> item_project then
    raise exception 'Batch dan setoran harus berasal dari proyek yang sama.';
  end if;

  select coalesce(sum(a.quantity), 0)::integer into allocated_elsewhere
  from public.community_batch_allocations a
  where a.deposit_item_id = new.deposit_item_id
    and a.allocation_id <> coalesce(new.allocation_id, '00000000-0000-0000-0000-000000000000'::uuid);

  if allocated_elsewhere + new.quantity > item_qty then
    raise exception 'Alokasi batch melebihi jumlah setoran yang tersedia.';
  end if;
  return new;
end
$$;

drop trigger if exists trg_community_validate_batch_allocation on public.community_batch_allocations;
create trigger trg_community_validate_batch_allocation
before insert or update of batch_id, deposit_item_id, quantity
on public.community_batch_allocations
for each row execute function public.community_validate_batch_allocation();

-- RLS: Owner and CS manage records; Produksi can read projects/deposits/batches only.
alter table public.community_projects enable row level security;
alter table public.community_deposits enable row level security;
alter table public.community_deposit_items enable row level security;
alter table public.community_deposit_revisions enable row level security;
alter table public.community_production_batches enable row level security;
alter table public.community_batch_allocations enable row level security;

do $policies$
declare t text;
begin
  foreach t in array array[
    'community_projects','community_deposits','community_deposit_items',
    'community_deposit_revisions','community_production_batches','community_batch_allocations'
  ] loop
    execute format('drop policy if exists %I on public.%I', t || '_select_team', t);
    execute format('create policy %I on public.%I for select to authenticated using (public.community_current_role() in (''owner'',''cs'',''produksi''))', t || '_select_team', t);
    execute format('drop policy if exists %I on public.%I', t || '_manage_owner_cs', t);
    execute format('drop policy if exists %I on public.%I', t || '_insert_owner_cs', t);
    if t = 'community_deposit_revisions' then
      execute format('create policy %I on public.%I for insert to authenticated with check (public.community_current_role() in (''owner'',''cs''))', t || '_insert_owner_cs', t);
    else
      execute format('create policy %I on public.%I for all to authenticated using (public.community_current_role() in (''owner'',''cs'')) with check (public.community_current_role() in (''owner'',''cs''))', t || '_manage_owner_cs', t);
    end if;
  end loop;
end
$policies$;

comment on table public.community_projects is 'Order Komunitas projects; separate from regular orders and Project Order.';
comment on table public.community_deposit_items is 'Quantity and unit-price snapshots per product/fabric/size in a community deposit.';
comment on table public.community_deposit_revisions is 'Append-only audit trail for deposit item quantity changes.';
comment on table public.community_batch_allocations is 'Partial allocations from deposit items into production batches; total cannot exceed deposited quantity.';


-- Atomic deposit creation: a header and its first item either both persist or neither does.
create or replace function public.community_add_deposit(
  p_project_id uuid, p_deposit_date date, p_product_name text, p_fabric_name text,
  p_size_label text, p_quantity integer, p_unit_price numeric
) returns uuid
language plpgsql security invoker set search_path = public as $community$
declare v_deposit_id uuid; v_item_id uuid; v_code text;
begin
  if public.community_current_role() not in ('owner','cs') then raise exception 'Akses ditolak.'; end if;
  if p_quantity is null or p_quantity <= 0 or p_unit_price is null or p_unit_price < 0 then raise exception 'Qty/harga tidak valid.'; end if;
  if not exists(select 1 from public.community_projects where project_id=p_project_id and status <> 'CLOSED') then raise exception 'Proyek tidak ditemukan atau sudah ditutup.'; end if;
  v_code := 'SET-' || upper(substr(replace(gen_random_uuid()::text,'-',''),1,8));
  insert into public.community_deposits(project_id,deposit_code,deposit_date)
  values(p_project_id,v_code,coalesce(p_deposit_date,current_date)) returning deposit_id into v_deposit_id;
  insert into public.community_deposit_items(deposit_id,product_name,fabric_name,size_label,quantity,unit_price)
  values(v_deposit_id,trim(p_product_name),coalesce(trim(p_fabric_name),''),trim(p_size_label),p_quantity,p_unit_price)
  returning deposit_item_id into v_item_id;
  return v_item_id;
end $community$;

-- Atomic quantity revision with immutable audit entry and protection of already allocated pieces.
create or replace function public.community_revise_deposit_item(
  p_deposit_item_id uuid, p_new_quantity integer, p_reason text
) returns void
language plpgsql security invoker set search_path = public as $community$
declare v_old integer; v_allocated integer;
begin
  if public.community_current_role() not in ('owner','cs') then raise exception 'Akses ditolak.'; end if;
  if p_new_quantity is null or p_new_quantity < 0 or length(trim(coalesce(p_reason,''))) = 0 then raise exception 'Qty dan alasan revisi wajib valid.'; end if;
  select quantity into v_old from public.community_deposit_items where deposit_item_id=p_deposit_item_id for update;
  if v_old is null then raise exception 'Item setoran tidak ditemukan.'; end if;
  if exists(select 1 from public.community_invoice_items where deposit_item_id=p_deposit_item_id) then
    raise exception 'Item yang sudah ditagihkan tidak dapat direvisi.';
  end if;
  select coalesce(sum(quantity),0)::integer into v_allocated from public.community_batch_allocations where deposit_item_id=p_deposit_item_id;
  if p_new_quantity < v_allocated then raise exception 'Qty revisi tidak boleh di bawah qty yang sudah masuk batch.'; end if;
  if p_new_quantity = v_old then raise exception 'Qty baru sama dengan qty saat ini.'; end if;
  insert into public.community_deposit_revisions(deposit_item_id,old_quantity,new_quantity,reason)
  values(p_deposit_item_id,v_old,p_new_quantity,trim(p_reason));
  update public.community_deposit_items set quantity=p_new_quantity where deposit_item_id=p_deposit_item_id;
end $community$;

-- Atomic batch header and partial allocations; trigger validates total availability under item lock.
create or replace function public.community_create_batch(
  p_project_id uuid, p_batch_date date, p_allocations jsonb
) returns uuid
language plpgsql security invoker set search_path = public as $community$
declare v_batch_id uuid; v_code text; v_line jsonb;
begin
  if public.community_current_role() not in ('owner','cs') then raise exception 'Akses ditolak.'; end if;
  if jsonb_typeof(p_allocations) <> 'array' or jsonb_array_length(p_allocations)=0 then raise exception 'Pilih minimal satu alokasi batch.'; end if;
  if not exists(select 1 from public.community_projects where project_id=p_project_id and status <> 'CLOSED') then raise exception 'Proyek tidak ditemukan atau sudah ditutup.'; end if;
  v_code := 'BATCH-' || upper(substr(replace(gen_random_uuid()::text,'-',''),1,8));
  insert into public.community_production_batches(project_id,batch_code,batch_date)
  values(p_project_id,v_code,coalesce(p_batch_date,current_date)) returning batch_id into v_batch_id;
  for v_line in select value from jsonb_array_elements(p_allocations) loop
    insert into public.community_batch_allocations(batch_id,deposit_item_id,quantity)
    values(v_batch_id,(v_line->>'deposit_item_id')::uuid,(v_line->>'quantity')::integer);
  end loop;
  return v_batch_id;
end $community$;

create or replace function public.community_close_project(p_project_id uuid)
returns void language plpgsql security invoker set search_path = public as $community$
begin
  if public.community_current_role() <> 'owner' then raise exception 'Hanya Owner yang dapat menutup proyek.'; end if;
  update public.community_projects
  set status='CLOSED', closed_at=now(), closed_by=auth.uid(), updated_by=auth.uid()
  where project_id=p_project_id and status <> 'CLOSED';
  if not found then raise exception 'Proyek tidak ditemukan atau sudah ditutup.'; end if;
end $community$;



revoke all on function public.community_add_deposit(uuid,date,text,text,text,integer,numeric) from public;
revoke all on function public.community_revise_deposit_item(uuid,integer,text) from public;
revoke all on function public.community_create_batch(uuid,date,jsonb) from public;
revoke all on function public.community_close_project(uuid) from public;
grant execute on function public.community_add_deposit(uuid,date,text,text,text,integer,numeric) to authenticated;
grant execute on function public.community_revise_deposit_item(uuid,integer,text) to authenticated;
grant execute on function public.community_create_batch(uuid,date,jsonb) to authenticated;
grant execute on function public.community_close_project(uuid) to authenticated;



-- Community invoices and payments are isolated from the legacy regular-order payments ledger.
create table if not exists public.community_invoices (
  invoice_id uuid primary key default gen_random_uuid(),
  invoice_number text not null unique default ('KOM-' || to_char(now(),'YYYYMMDD') || '-' || upper(substr(replace(gen_random_uuid()::text,'-',''),1,6))),
  project_id uuid not null references public.community_projects(project_id) on delete restrict,
  billing_scope text not null check (billing_scope in ('PROJECT','DEPOSIT')),
  deposit_id uuid references public.community_deposits(deposit_id) on delete restrict,
  status text not null default 'ISSUED' check (status in ('ISSUED','PARTIAL','PAID','VOID')),
  total_amount numeric(14,2) not null check (total_amount > 0),
  issued_at timestamptz not null default now(),
  created_by uuid not null default auth.uid() references auth.users(id),
  created_at timestamptz not null default now(),
  check ((billing_scope='PROJECT' and deposit_id is null) or (billing_scope='DEPOSIT' and deposit_id is not null))
);
drop index if exists public.uq_community_invoice_project_scope;
drop index if exists public.uq_community_invoice_deposit_scope;
create index if not exists idx_community_invoices_project on public.community_invoices(project_id,issued_at desc);

create table if not exists public.community_invoice_items (
  invoice_item_id uuid primary key default gen_random_uuid(),
  invoice_id uuid not null references public.community_invoices(invoice_id) on delete restrict,
  deposit_item_id uuid not null references public.community_deposit_items(deposit_item_id) on delete restrict,
  product_name text not null,
  fabric_name text not null default '',
  size_label text not null,
  quantity integer not null check (quantity > 0),
  unit_price numeric(14,2) not null check (unit_price >= 0),
  line_total numeric(14,2) not null check (line_total >= 0),
  created_at timestamptz not null default now()
);
-- A source deposit item can be invoiced only once, while later deposits may receive later invoices.
create unique index if not exists uq_community_invoice_item_source
  on public.community_invoice_items(deposit_item_id);
create index if not exists idx_community_invoice_items_invoice on public.community_invoice_items(invoice_id);

create or replace function public.community_guard_billing_mode_change()
returns trigger language plpgsql set search_path=public as $billing$
begin
  if new.billing_mode is distinct from old.billing_mode
     and exists(select 1 from public.community_invoices where project_id=old.project_id) then
    raise exception 'Metode tagihan tidak dapat diubah setelah invoice pertama diterbitkan.';
  end if;
  return new;
end $billing$;
drop trigger if exists trg_community_guard_billing_mode on public.community_projects;
create trigger trg_community_guard_billing_mode
before update of billing_mode on public.community_projects
for each row execute function public.community_guard_billing_mode_change();

create table if not exists public.community_invoice_payments (
  payment_id uuid primary key default gen_random_uuid(),
  invoice_id uuid not null references public.community_invoices(invoice_id) on delete restrict,
  payment_date date not null default current_date,
  payer_name text not null check (length(trim(payer_name)) > 0),
  amount numeric(14,2) not null check (amount > 0),
  method text not null default 'TRANSFER',
  note text,
  created_by uuid not null default auth.uid() references auth.users(id),
  created_at timestamptz not null default now()
);
create index if not exists idx_community_invoice_payments_invoice on public.community_invoice_payments(invoice_id,payment_date);

alter table public.community_invoices enable row level security;
alter table public.community_invoice_items enable row level security;
alter table public.community_invoice_payments enable row level security;
drop policy if exists community_invoices_select_team on public.community_invoices;
create policy community_invoices_select_team on public.community_invoices
  for select to authenticated using (public.community_current_role() in ('owner','cs','produksi'));
drop policy if exists community_invoice_items_select_team on public.community_invoice_items;
create policy community_invoice_items_select_team on public.community_invoice_items
  for select to authenticated using (public.community_current_role() in ('owner','cs','produksi'));
drop policy if exists community_invoice_payments_select_team on public.community_invoice_payments;
create policy community_invoice_payments_select_team on public.community_invoice_payments
  for select to authenticated using (public.community_current_role() in ('owner','cs','produksi'));

create or replace function public.community_create_invoice(p_project_id uuid,p_deposit_id uuid default null)
returns uuid language plpgsql security definer set search_path=public as $invoice$
declare
  v_project public.community_projects%rowtype;
  v_invoice_id uuid;
  v_scope text;
  v_total numeric(14,2);
begin
  if public.community_current_role() not in ('owner','cs') then raise exception 'Akses ditolak.'; end if;
  select * into v_project from public.community_projects where project_id=p_project_id for update;
  if not found or v_project.status='CLOSED' then raise exception 'Proyek tidak ditemukan atau sudah ditutup.'; end if;
  if v_project.billing_mode='PROJECT' then
    if p_deposit_id is not null then raise exception 'Mode invoice proyek tidak menerima ID setoran.'; end if;
    v_scope := 'PROJECT';
    select coalesce(sum(i.quantity*i.unit_price),0) into v_total
    from public.community_deposit_items i join public.community_deposits d on d.deposit_id=i.deposit_id
    where d.project_id=p_project_id
      and not exists(select 1 from public.community_invoice_items ii where ii.deposit_item_id=i.deposit_item_id);
  else
    if p_deposit_id is null then raise exception 'Pilih setoran untuk membuat invoice.'; end if;
    if not exists(select 1 from public.community_deposits where deposit_id=p_deposit_id and project_id=p_project_id) then
      raise exception 'Setoran tidak ditemukan pada proyek ini.';
    end if;
    v_scope := 'DEPOSIT';
    select coalesce(sum(i.quantity*i.unit_price),0) into v_total
    from public.community_deposit_items i where i.deposit_id=p_deposit_id
      and not exists(select 1 from public.community_invoice_items ii where ii.deposit_item_id=i.deposit_item_id);
  end if;
  if v_total <= 0 then raise exception 'Nilai invoice harus lebih dari nol.'; end if;
  insert into public.community_invoices(project_id,billing_scope,deposit_id,total_amount)
  values(p_project_id,v_scope,p_deposit_id,v_total) returning invoice_id into v_invoice_id;
  insert into public.community_invoice_items(invoice_id,deposit_item_id,product_name,fabric_name,size_label,quantity,unit_price,line_total)
  select v_invoice_id,i.deposit_item_id,i.product_name,i.fabric_name,i.size_label,i.quantity,i.unit_price,(i.quantity*i.unit_price)
  from public.community_deposit_items i
  join public.community_deposits d on d.deposit_id=i.deposit_id
  where d.project_id=p_project_id and (v_scope='PROJECT' or d.deposit_id=p_deposit_id)
    and not exists(select 1 from public.community_invoice_items prior where prior.deposit_item_id=i.deposit_item_id);
  return v_invoice_id;
end $invoice$;

create or replace function public.community_record_invoice_payment(
  p_invoice_id uuid,p_payment_date date,p_payer_name text,p_amount numeric,p_method text default 'TRANSFER',p_note text default null
) returns uuid language plpgsql security definer set search_path=public as $payment$
declare
  v_invoice public.community_invoices%rowtype;
  v_paid numeric(14,2);
  v_payment_id uuid;
begin
  if public.community_current_role() not in ('owner','cs') then raise exception 'Akses ditolak.'; end if;
  select * into v_invoice from public.community_invoices where invoice_id=p_invoice_id for update;
  if not found or v_invoice.status='VOID' then raise exception 'Invoice tidak ditemukan atau sudah dibatalkan.'; end if;
  if p_amount is null or p_amount<=0 or length(trim(coalesce(p_payer_name,'')))=0 then raise exception 'Nominal dan nama pembayar wajib valid.'; end if;
  select coalesce(sum(amount),0) into v_paid from public.community_invoice_payments where invoice_id=p_invoice_id;
  if v_paid+p_amount>v_invoice.total_amount then raise exception 'Pembayaran melebihi sisa tagihan.'; end if;
  insert into public.community_invoice_payments(invoice_id,payment_date,payer_name,amount,method,note)
  values(p_invoice_id,coalesce(p_payment_date,current_date),trim(p_payer_name),p_amount,coalesce(nullif(trim(p_method),''),'TRANSFER'),p_note)
  returning payment_id into v_payment_id;
  update public.community_invoices set status=case when v_paid+p_amount=v_invoice.total_amount then 'PAID' else 'PARTIAL' end
  where invoice_id=p_invoice_id;
  return v_payment_id;
end $payment$;

revoke all on function public.community_create_invoice(uuid,uuid) from public;
revoke all on function public.community_record_invoice_payment(uuid,date,text,numeric,text,text) from public;
grant execute on function public.community_create_invoice(uuid,uuid) to authenticated;
grant execute on function public.community_record_invoice_payment(uuid,date,text,numeric,text,text) to authenticated;

-- Explicit Data API privileges; RLS remains the row-level authority.
revoke all on public.community_projects, public.community_deposits,
  public.community_deposit_items, public.community_deposit_revisions,
  public.community_production_batches, public.community_batch_allocations,
  public.community_invoices, public.community_invoice_items, public.community_invoice_payments
from anon, public;
grant select on public.community_projects, public.community_deposits,
  public.community_deposit_items, public.community_deposit_revisions,
  public.community_production_batches, public.community_batch_allocations,
  public.community_invoices, public.community_invoice_items, public.community_invoice_payments
to authenticated;
grant insert, update, delete on public.community_projects, public.community_deposits,
  public.community_deposit_items, public.community_production_batches,
  public.community_batch_allocations to authenticated;
grant insert on public.community_deposit_revisions to authenticated;

-- ======================================================================
-- SOURCE 3/6: supabase/migrations/20261212100000_community_order_piecework_payroll.sql
-- ======================================================================

-- ONPOINT Community Order piecework payroll bridge.
-- Additive migration for feature/project-order. Never apply to production without
-- a verified full backup, staging validation, and explicit owner approval.

-- Existing community deposits predate the payroll classification. Keep them NULL
-- until an operator explicitly classifies them; new deposits must provide a type.
alter table public.community_deposit_items
  add column if not exists application_type text;
alter table public.community_deposit_items
  drop constraint if exists community_deposit_items_application_type_check;
alter table public.community_deposit_items
  add constraint community_deposit_items_application_type_check
  check (application_type is null or application_type in ('Sablon DTF','Sablon Plastisol','Jersey','Bordir'));

-- Replace the earlier RPC with a version that captures the product/application
-- type at deposit creation. Existing rows remain untouched.
drop function if exists public.community_add_deposit(uuid,date,text,text,text,integer,numeric);
create or replace function public.community_add_deposit(
  p_project_id uuid,
  p_deposit_date date,
  p_product_name text,
  p_fabric_name text,
  p_size_label text,
  p_quantity integer,
  p_unit_price numeric,
  p_application_type text
) returns uuid
language plpgsql security invoker set search_path = public, pg_temp as $$
declare v_deposit_id uuid; v_item_id uuid; v_code text;
begin
  if public.community_current_role() not in ('owner','cs') then raise exception 'Akses ditolak.'; end if;
  if p_application_type not in ('Sablon DTF','Sablon Plastisol','Jersey','Bordir') then raise exception 'Jenis aplikasi/produksi wajib dipilih.'; end if;
  if p_quantity is null or p_quantity <= 0 or p_unit_price is null or p_unit_price < 0 then raise exception 'Qty/harga tidak valid.'; end if;
  if length(trim(coalesce(p_product_name,'')))=0 or length(trim(coalesce(p_size_label,'')))=0 then raise exception 'Nama produk dan ukuran wajib diisi.'; end if;
  if not exists(select 1 from public.community_projects where project_id=p_project_id and status <> 'CLOSED') then raise exception 'Proyek tidak ditemukan atau sudah ditutup.'; end if;
  v_code := 'SET-' || upper(substr(replace(gen_random_uuid()::text,'-',''),1,8));
  insert into public.community_deposits(project_id,deposit_code,deposit_date)
  values(p_project_id,v_code,coalesce(p_deposit_date,current_date)) returning deposit_id into v_deposit_id;
  insert into public.community_deposit_items(deposit_id,product_name,fabric_name,size_label,quantity,unit_price,application_type)
  values(v_deposit_id,trim(p_product_name),coalesce(trim(p_fabric_name),''),trim(p_size_label),p_quantity,p_unit_price,p_application_type)
  returning deposit_item_id into v_item_id;
  return v_item_id;
end $$;
revoke all on function public.community_add_deposit(uuid,date,text,text,text,integer,numeric,text) from public;
grant execute on function public.community_add_deposit(uuid,date,text,text,text,integer,numeric,text) to authenticated;

create table if not exists public.community_batch_worker_assignments (
  assignment_id uuid primary key default gen_random_uuid(),
  allocation_id uuid not null references public.community_batch_allocations(allocation_id) on delete restrict,
  employee_id text not null references public.employees(employee_id) on delete restrict,
  application_type text not null check (application_type in ('Sablon DTF','Sablon Plastisol','Jersey','Bordir')),
  division text not null check (division in ('Jahit','Sablon')),
  assigned_qty integer not null check (assigned_qty > 0),
  rate_snapshot numeric(14,2) not null check (rate_snapshot >= 0),
  assigned_by uuid not null default auth.uid() references auth.users(id),
  assigned_at timestamptz not null default now(),
  note text
);
create index if not exists idx_community_worker_assignments_allocation
  on public.community_batch_worker_assignments(allocation_id,division);
create index if not exists idx_community_worker_assignments_employee
  on public.community_batch_worker_assignments(employee_id,division);

create table if not exists public.community_piecework_completions (
  completion_id uuid primary key default gen_random_uuid(),
  request_key uuid not null unique,
  assignment_id uuid not null references public.community_batch_worker_assignments(assignment_id) on delete restrict,
  period_id text not null references public.payroll_periods(period_id) on delete restrict,
  employee_id text not null references public.employees(employee_id) on delete restrict,
  division text not null check (division in ('Jahit','Sablon')),
  application_type text not null check (application_type in ('Sablon DTF','Sablon Plastisol','Jersey','Bordir')),
  qty_completed integer not null check (qty_completed > 0),
  rate_per_piece numeric(14,2) not null check (rate_per_piece >= 0),
  amount numeric(14,2) generated always as (qty_completed * rate_per_piece) stored,
  completed_at timestamptz not null,
  note text,
  reported_by uuid not null default auth.uid() references auth.users(id),
  created_at timestamptz not null default now()
);
create index if not exists idx_community_piecework_period_employee
  on public.community_piecework_completions(period_id,employee_id,division);
create index if not exists idx_community_piecework_assignment
  on public.community_piecework_completions(assignment_id,completed_at);

alter table public.community_batch_worker_assignments enable row level security;
alter table public.community_piecework_completions enable row level security;
drop policy if exists community_worker_assignments_owner_cs_read on public.community_batch_worker_assignments;
drop policy if exists community_piecework_owner_cs_read on public.community_piecework_completions;
drop policy if exists community_worker_assignments_owner_read on public.community_batch_worker_assignments;
create policy community_worker_assignments_owner_read
  on public.community_batch_worker_assignments for select to authenticated
  using (public.community_current_role()='owner');
drop policy if exists community_piecework_owner_read on public.community_piecework_completions;
create policy community_piecework_owner_read
  on public.community_piecework_completions for select to authenticated
  using (public.community_current_role()='owner');
grant select on public.community_batch_worker_assignments,public.community_piecework_completions to authenticated;
revoke insert,update,delete on public.community_batch_worker_assignments,public.community_piecework_completions from authenticated;

-- Owner/CS assign work. Quantity limits are per production stage: Plastisol may
-- have both Jahit and Sablon assignments for the same physical pieces.
create or replace function public.community_assign_worker(
  p_allocation_id uuid,p_employee_id text,p_division text,p_quantity integer,p_note text default null
) returns uuid
language plpgsql security definer set search_path = public,pg_temp as $$
declare
  v_allocation_qty integer; v_application_type text; v_employee_division text;
  v_employee_active boolean; v_rate numeric(14,2); v_assigned integer; v_assignment_id uuid;
begin
  if public.community_current_role() not in ('owner','cs') then raise exception 'Hanya Owner/CS yang dapat membagi pekerjaan.'; end if;
  if p_division not in ('Jahit','Sablon') or p_quantity is null or p_quantity<=0 then raise exception 'Divisi atau jumlah penugasan tidak valid.'; end if;
  select a.quantity,i.application_type into v_allocation_qty,v_application_type
  from public.community_batch_allocations a
  join public.community_deposit_items i on i.deposit_item_id=a.deposit_item_id
  join public.community_production_batches b on b.batch_id=a.batch_id
  where a.allocation_id=p_allocation_id and b.status<>'CANCELLED'
  for update of a;
  if not found then raise exception 'Alokasi batch tidak ditemukan atau dibatalkan.'; end if;
  if v_application_type is null then raise exception 'Jenis aplikasi pada setoran lama belum dipilih. Perbarui klasifikasi setoran terlebih dahulu.'; end if;
  if v_application_type<>'Sablon Plastisol' and p_division<>'Jahit' then raise exception 'Jenis ini hanya memiliki proses upah Jahit.'; end if;
  select division,active into v_employee_division,v_employee_active
  from public.employees where employee_id=p_employee_id;
  if not found or v_employee_active is not true or v_employee_division<>p_division then raise exception 'Karyawan aktif dengan divisi yang sesuai tidak ditemukan.'; end if;
  select rate_per_piece into v_rate
  from public.production_piecework_rates
  where application_type=v_application_type and division=p_division and active=true;
  if not found then raise exception 'Tarif Owner untuk jenis aplikasi dan divisi ini belum diaktifkan.'; end if;
  select coalesce(sum(assigned_qty),0)::integer into v_assigned
  from public.community_batch_worker_assignments
  where allocation_id=p_allocation_id and division=p_division;
  if v_assigned+p_quantity>v_allocation_qty then
    raise exception 'Total penugasan % melebihi alokasi batch % untuk divisi %.',v_assigned+p_quantity,v_allocation_qty,p_division;
  end if;
  insert into public.community_batch_worker_assignments(
    allocation_id,employee_id,application_type,division,assigned_qty,rate_snapshot,note
  ) values(p_allocation_id,p_employee_id,v_application_type,p_division,p_quantity,v_rate,nullif(trim(coalesce(p_note,'')),''))
  returning assignment_id into v_assignment_id;
  update public.community_production_batches b
  set status='IN_PROGRESS'
  where b.batch_id=(select batch_id from public.community_batch_allocations where allocation_id=p_allocation_id)
    and b.status='PLANNED';
  return v_assignment_id;
end $$;

-- Produksi reports completed quantities. Assignment-row locking serializes
-- concurrent reports, while request_key makes client retries idempotent.
create or replace function public.community_report_completion(
  p_assignment_id uuid,p_quantity integer,p_completed_date date,p_request_key uuid,p_note text default null
) returns uuid
language plpgsql security definer set search_path = public,pg_temp as $$
declare
  v_existing public.community_piecework_completions%rowtype;
  v_assignment public.community_batch_worker_assignments%rowtype;
  v_period_id text; v_period_count integer; v_done integer; v_completion_id uuid;
begin
  if public.community_current_role() not in ('owner','produksi') then raise exception 'Hanya Owner/Produksi yang dapat melaporkan hasil produksi.'; end if;
  if p_request_key is null or p_quantity is null or p_quantity<=0 or p_completed_date is null then raise exception 'Data hasil produksi tidak valid.'; end if;
  select * into v_existing from public.community_piecework_completions where request_key=p_request_key;
  if found then
    if v_existing.assignment_id<>p_assignment_id or v_existing.qty_completed<>p_quantity or v_existing.completed_at::date<>p_completed_date then
      raise exception 'Kunci permintaan sudah dipakai untuk data hasil produksi yang berbeda.';
    end if;
    return v_existing.completion_id;
  end if;
  select * into v_assignment from public.community_batch_worker_assignments
  where assignment_id=p_assignment_id for update;
  if not found then raise exception 'Penugasan pekerja tidak ditemukan.'; end if;
  if exists (
    select 1
    from public.community_batch_allocations a
    join public.community_production_batches b on b.batch_id=a.batch_id
    where a.allocation_id=v_assignment.allocation_id and b.status='CANCELLED'
  ) then
    raise exception 'Batch sudah dibatalkan; hasil produksi baru tidak dapat dicatat.';
  end if;
  select coalesce(sum(qty_completed),0)::integer into v_done
  from public.community_piecework_completions where assignment_id=p_assignment_id;
  if v_done+p_quantity>v_assignment.assigned_qty then
    raise exception 'Hasil selesai % pcs melebihi sisa penugasan % pcs.',v_done+p_quantity,v_assignment.assigned_qty;
  end if;
  select count(*) into v_period_count from public.payroll_periods
  where upper(status)='OPEN' and p_completed_date between start_date and end_date;
  if v_period_count<>1 then raise exception 'Tanggal selesai harus berada pada tepat satu periode gaji terbuka (ditemukan %).',v_period_count; end if;
  select period_id into v_period_id from public.payroll_periods
  where upper(status)='OPEN' and p_completed_date between start_date and end_date limit 1;
  insert into public.community_piecework_completions(
    request_key,assignment_id,period_id,employee_id,division,application_type,
    qty_completed,rate_per_piece,completed_at,note
  ) values(
    p_request_key,p_assignment_id,v_period_id,v_assignment.employee_id,v_assignment.division,
    v_assignment.application_type,p_quantity,v_assignment.rate_snapshot,
    (p_completed_date::timestamp + interval '12 hours') at time zone 'Asia/Jakarta',
    nullif(trim(coalesce(p_note,'')),'')
  ) returning completion_id into v_completion_id;
  update public.community_production_batches b
  set status='COMPLETED'
  where b.batch_id=(select a.batch_id from public.community_batch_allocations a where a.allocation_id=v_assignment.allocation_id)
    and not exists(
      select 1
      from public.community_batch_allocations a2
      join public.community_deposit_items i2 on i2.deposit_item_id=a2.deposit_item_id
      cross join lateral unnest(
        case when i2.application_type='Sablon Plastisol' then array['Jahit','Sablon']::text[]
             else array['Jahit']::text[] end
      ) required_division(division)
      where a2.batch_id=b.batch_id
        and (
          coalesce((select sum(wa2.assigned_qty) from public.community_batch_worker_assignments wa2
                    where wa2.allocation_id=a2.allocation_id and wa2.division=required_division.division),0)<>a2.quantity
          or exists(
            select 1 from public.community_batch_worker_assignments wa2
            where wa2.allocation_id=a2.allocation_id and wa2.division=required_division.division
              and (select coalesce(sum(pc.qty_completed),0) from public.community_piecework_completions pc
                   where pc.assignment_id=wa2.assignment_id)<wa2.assigned_qty
          )
        )
    );
  return v_completion_id;
end $$;

revoke all on function public.community_assign_worker(uuid,text,text,integer,text) from public;
revoke all on function public.community_report_completion(uuid,integer,date,uuid,text) from public;
grant execute on function public.community_assign_worker(uuid,text,text,integer,text) to authenticated;
grant execute on function public.community_report_completion(uuid,integer,date,uuid,text) to authenticated;

-- Safe operational view: Produksi can see assignment/progress but not wage rates.
create or replace view public.v_community_batch_work_detail
with (security_invoker=false) as
select
  p.project_id,b.batch_id,b.batch_code,b.batch_date,a.allocation_id,
  i.deposit_item_id,i.product_name,i.fabric_name,i.size_label,i.application_type,
  wa.assignment_id,wa.employee_id,e.name as employee_name,wa.division,wa.assigned_qty,
  coalesce(sum(pc.qty_completed),0)::bigint as completed_qty,
  greatest(0,wa.assigned_qty-coalesce(sum(pc.qty_completed),0))::bigint as remaining_qty,
  max(pc.completed_at) as last_completed_at
from public.community_batch_worker_assignments wa
join public.community_batch_allocations a on a.allocation_id=wa.allocation_id
join public.community_production_batches b on b.batch_id=a.batch_id
join public.community_projects p on p.project_id=b.project_id
join public.community_deposit_items i on i.deposit_item_id=a.deposit_item_id
join public.employees e on e.employee_id=wa.employee_id
left join public.community_piecework_completions pc on pc.assignment_id=wa.assignment_id
where public.community_current_role() in ('owner','cs','produksi')
group by p.project_id,b.batch_id,b.batch_code,b.batch_date,a.allocation_id,
  i.deposit_item_id,i.product_name,i.fabric_name,i.size_label,i.application_type,
  wa.assignment_id,wa.employee_id,e.name,wa.division,wa.assigned_qty;
grant select on public.v_community_batch_work_detail to authenticated;

-- Extend the canonical payroll source with Community Order completions.
-- Existing REGULAR and PROJECT source rows and column order remain unchanged.
create or replace view public.v_onpoint_piecework_payroll_sources
with (security_invoker=true) as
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
join public.orders o on o.order_id=c.order_id
where upper(coalesce(o.order_type,'REGULAR'))='REGULAR'
union all
select
  'PROJECT_ORDER'::text,
  ('PROJECT:' || src.payroll_source_id)::text,
  src.completion_id,
  p.order_id,
  p.product_id as product_ref,
  src.period_id,
  src.employee_id,
  src.division,
  src.qty::bigint,
  src.rate_per_piece,
  src.amount,
  done.completed_at,
  done.note
from public.project_order_payroll_sources src
join public.project_order_sewing_completions done on done.completion_id=src.completion_id
join public.project_order_sewing_assignments a on a.assignment_id=done.assignment_id
join public.project_order_sewing_components c on c.component_id=a.component_id
join public.project_order_products p on p.product_id=c.product_id
union all
select
  'COMMUNITY_ORDER'::text,
  ('COMMUNITY:' || c.completion_id::text)::text,
  c.completion_id::text,
  ('COMMUNITY:' || p.project_code)::text as order_id,
  c.assignment_id::text as product_ref,
  c.period_id,
  c.employee_id,
  c.division,
  c.qty_completed::bigint,
  c.rate_per_piece,
  c.amount,
  c.completed_at,
  c.note
from public.community_piecework_completions c
join public.community_batch_worker_assignments wa on wa.assignment_id=c.assignment_id
join public.community_batch_allocations a on a.allocation_id=wa.allocation_id
join public.community_production_batches b on b.batch_id=a.batch_id
join public.community_projects p on p.project_id=b.project_id;
grant select on public.v_onpoint_piecework_payroll_sources to authenticated;

-- Existing Sablon payroll is partly manual. Store only the Community contribution
-- separately so repeated syncs replace, rather than add, the same contribution.
create table if not exists public.community_payroll_sync_snapshots (
  period_id text not null references public.payroll_periods(period_id) on delete restrict,
  employee_id text not null references public.employees(employee_id) on delete restrict,
  division text not null check (division='Sablon'),
  synced_qty bigint not null default 0 check (synced_qty>=0),
  synced_gross_amount numeric(14,2) not null default 0 check (synced_gross_amount>=0),
  synced_at timestamptz not null default now(),
  primary key(period_id,employee_id,division)
);
alter table public.community_payroll_sync_snapshots enable row level security;
drop policy if exists community_payroll_sync_owner_manage on public.community_payroll_sync_snapshots;
create policy community_payroll_sync_owner_manage
  on public.community_payroll_sync_snapshots for all to authenticated
  using (public.community_current_role()='owner')
  with check (public.community_current_role()='owner');
grant select,insert,update,delete on public.community_payroll_sync_snapshots to authenticated;

create or replace function public.community_sync_sablon_payroll(p_period_id text)
returns integer
language plpgsql security definer set search_path = public,pg_temp as $$
declare
  v_period public.payroll_periods%rowtype;
  v_emp record;
  v_item public.payroll_items%rowtype;
  v_previous public.community_payroll_sync_snapshots%rowtype;
  v_paid numeric(14,2);
  v_base_qty bigint; v_base_gross numeric(14,2);
  v_total_qty bigint; v_total_gross numeric(14,2);
  v_item_id text; v_status text; v_count integer:=0;
begin
  if public.community_current_role()<>'owner' then raise exception 'Hanya Owner yang dapat sinkronisasi payroll.'; end if;
  select * into v_period from public.payroll_periods where period_id=p_period_id for update;
  if not found then raise exception 'Periode payroll tidak ditemukan.'; end if;
  if upper(v_period.status)<>'OPEN' then raise exception 'Periode payroll sudah ditutup.'; end if;

  for v_emp in
    select e.employee_id,e.name,coalesce(s.qty,0)::bigint as source_qty,
      coalesce(s.gross_amount,0)::numeric(14,2) as source_gross
    from public.employees e
    left join (
      select employee_id,sum(qty)::bigint as qty,sum(amount)::numeric(14,2) as gross_amount
      from public.v_onpoint_piecework_payroll_sources
      where period_id=p_period_id and division='Sablon' and source_type='COMMUNITY_ORDER'
      group by employee_id
    ) s on s.employee_id=e.employee_id
    where e.division='Sablon'
      and (s.employee_id is not null or exists(
        select 1 from public.community_payroll_sync_snapshots ss
        where ss.period_id=p_period_id and ss.employee_id=e.employee_id and ss.division='Sablon'
      ))
  loop
    select * into v_item from public.payroll_items
    where period_id=p_period_id and employee_id=v_emp.employee_id
    for update;
    select * into v_previous from public.community_payroll_sync_snapshots
    where period_id=p_period_id and employee_id=v_emp.employee_id and division='Sablon'
    for update;
    if not found then
      v_previous.synced_qty:=0;
      v_previous.synced_gross_amount:=0;
    elsif v_item.payroll_item_id is null then
      raise exception 'Snapshot payroll % hilang; sinkronisasi dihentikan agar tidak menggandakan upah.',v_emp.employee_id;
    end if;
    v_base_qty:=coalesce(v_item.qty,0)-coalesce(v_previous.synced_qty,0);
    v_base_gross:=coalesce(v_item.gross_amount,0)-coalesce(v_previous.synced_gross_amount,0);
    if v_base_qty<0 or v_base_gross<0 then raise exception 'Snapshot payroll % tidak konsisten dengan kontribusi sinkronisasi sebelumnya.',v_emp.employee_id; end if;
    v_total_qty:=v_base_qty+v_emp.source_qty;
    v_total_gross:=v_base_gross+v_emp.source_gross;
    v_item_id:=coalesce(v_item.payroll_item_id,'COMM-SAB-'||p_period_id||'-'||v_emp.employee_id);
    select coalesce(sum(amount),0)::numeric(14,2) into v_paid
    from public.payroll_payments where payroll_item_id=v_item_id;
    v_status:=case when v_total_gross<=0 then 'BELUM ADA' when v_paid<=0 then 'BELUM DIBAYAR' when v_paid<v_total_gross then 'SEBAGIAN' else 'LUNAS' end;

    insert into public.payroll_items(
      payroll_item_id,period_id,employee_id,employee_name,division,qty,rate,
      gross_amount,paid_amount,remaining_amount,status,notes,created_at,updated_at
    ) values(
      v_item_id,p_period_id,v_emp.employee_id,v_emp.name,'Sablon',v_total_qty,
      case when v_total_qty>0 then round(v_total_gross/v_total_qty,2) else 0 end,
      v_total_gross,v_paid,greatest(0,v_total_gross-v_paid),v_status,
      coalesce(v_item.notes,'Sinkronisasi borongan Sablon (manual + Order Komunitas)'),
      coalesce(v_item.created_at,now()),now()
    )
    on conflict(period_id,employee_id) do update set
      employee_name=excluded.employee_name,division=excluded.division,qty=excluded.qty,rate=excluded.rate,
      gross_amount=excluded.gross_amount,paid_amount=excluded.paid_amount,
      remaining_amount=excluded.remaining_amount,status=excluded.status,updated_at=now();

    insert into public.community_payroll_sync_snapshots(period_id,employee_id,division,synced_qty,synced_gross_amount,synced_at)
    values(p_period_id,v_emp.employee_id,'Sablon',v_emp.source_qty,v_emp.source_gross,now())
    on conflict(period_id,employee_id,division) do update set
      synced_qty=excluded.synced_qty,synced_gross_amount=excluded.synced_gross_amount,synced_at=now();
    v_count:=v_count+1;
  end loop;
  return v_count;
end $$;
revoke all on function public.community_sync_sablon_payroll(text) from public;
grant execute on function public.community_sync_sablon_payroll(text) to authenticated;


-- Owner-only detail for Community Order piecework in the existing payroll breakdown.
-- The view owner reads underlying tables; the explicit role predicate limits rows to verified Owner sessions.
create or replace view public.v_community_piecework_payroll_detail
with (security_invoker=false) as
select
  pc.completion_id,
  pc.request_key,
  pc.period_id,
  pc.employee_id,
  e.name as employee_name,
  pc.division,
  pc.application_type,
  pc.qty_completed as qty,
  pc.rate_per_piece,
  pc.amount,
  pc.completed_at,
  pc.note,
  p.project_id,
  p.project_code,
  p.project_name,
  b.batch_id,
  b.batch_code,
  d.deposit_id,
  d.deposit_code,
  i.deposit_item_id,
  i.product_name,
  i.fabric_name,
  i.size_label
from public.community_piecework_completions pc
join public.community_batch_worker_assignments wa on wa.assignment_id=pc.assignment_id
join public.community_batch_allocations a on a.allocation_id=wa.allocation_id
join public.community_production_batches b on b.batch_id=a.batch_id
join public.community_projects p on p.project_id=b.project_id
join public.community_deposit_items i on i.deposit_item_id=a.deposit_item_id
join public.community_deposits d on d.deposit_id=i.deposit_id
join public.employees e on e.employee_id=pc.employee_id
where public.community_current_role()='owner';
grant select on public.v_community_piecework_payroll_detail to authenticated;

-- ======================================================================
-- SOURCE 4/6: supabase/migrations/20261212120000_community_revision_immutability.sql
-- ======================================================================

-- Make Community Order revision history append-only at both privilege and trigger layers.
-- Additive safety fix; apply only through the reviewed migration process.

revoke update, delete, truncate
  on table public.community_deposit_revisions
  from public, anon, authenticated;

create or replace function public.community_block_revision_mutation()
returns trigger
language plpgsql
set search_path = public
as $$
begin
  raise exception 'Riwayat revisi Order Komunitas bersifat permanen dan tidak dapat diubah atau dihapus.'
    using errcode = '55000';
end
$$;

drop trigger if exists trg_community_revisions_immutable
  on public.community_deposit_revisions;

create trigger trg_community_revisions_immutable
before update or delete on public.community_deposit_revisions
for each row execute function public.community_block_revision_mutation();

comment on function public.community_block_revision_mutation()
  is 'Blocks UPDATE/DELETE on Community Order revision audit rows.';

-- ======================================================================
-- SOURCE 5/6: supabase/migrations/20261213123000_community_order_privilege_hardening.sql
-- ======================================================================

-- Least-privilege grants for Community Order audit and payroll tables.

revoke all on table
 public.community_projects,public.community_deposits,public.community_deposit_items,
 public.community_deposit_revisions,public.community_production_batches,public.community_batch_allocations,
 public.community_invoices,public.community_invoice_items,public.community_invoice_payments,
 public.community_batch_worker_assignments,public.community_piecework_completions,
 public.community_payroll_sync_snapshots
from authenticated;

grant select,insert,update,delete on
 public.community_projects,public.community_deposits,public.community_deposit_items,
 public.community_production_batches,public.community_batch_allocations to authenticated;
grant select,insert on public.community_deposit_revisions to authenticated;
grant select on
 public.community_invoices,public.community_invoice_items,public.community_invoice_payments,
 public.community_batch_worker_assignments,public.community_piecework_completions,
 public.community_payroll_sync_snapshots to authenticated;

-- ======================================================================
-- SOURCE 6/6: supabase/deployment/single_business_security.sql
-- ======================================================================

-- ONPOINT personal application: one business, three authenticated roles.
-- Run only after the four feature base migrations and Community privilege hardening.
-- This file intentionally contains no tenant columns, tenant helpers, or tenant predicates.

-- Read the role from the trusted Auth-to-public.users mapping.
create or replace function public.onpoint_project_current_role()
returns text
language sql
stable
security definer
set search_path = public, auth, pg_temp
as $$
  select lower(u.role)
  from public.users u
  where u.auth_user_id = (select auth.uid())
    and coalesce(u.active, true) = true
    and lower(u.role) in ('owner','cs','produksi')
  limit 1;
$$;

create or replace function public.onpoint_piecework_current_role()
returns text
language sql
stable
security definer
set search_path = public, auth, pg_temp
as $$
  select lower(u.role)
  from public.users u
  where u.auth_user_id = (select auth.uid())
    and coalesce(u.active, true) = true
    and lower(u.role) in ('owner','cs','produksi')
  limit 1;
$$;

create or replace function public.community_current_role()
returns text
language sql
stable
security definer
set search_path = public, auth, pg_temp
as $$
  select lower(u.role)
  from public.users u
  where u.auth_user_id = (select auth.uid())
    and coalesce(u.active, true) = true
    and lower(u.role) in ('owner','cs','produksi')
  limit 1;
$$;

revoke all on function public.onpoint_project_current_role() from public, anon;
revoke all on function public.onpoint_piecework_current_role() from public, anon;
revoke all on function public.community_current_role() from public, anon;
grant execute on function public.onpoint_project_current_role() to authenticated;
grant execute on function public.onpoint_piecework_current_role() to authenticated;
grant execute on function public.community_current_role() to authenticated;

-- Project Order employee selector exposes only operational employee fields.
create or replace view public.v_project_sewing_active_employees
with (security_invoker = false) as
select employee_id, name, division, active
from public.employees
where active = true
  and public.onpoint_project_current_role() in ('owner','cs','produksi');

revoke all on public.v_project_sewing_active_employees from public, anon;
grant select on public.v_project_sewing_active_employees to authenticated;

-- Operational Community Order view: intentionally excludes wage/rate columns.
create or replace function public.community_get_batch_work_detail()
returns table(
  project_id uuid, batch_id uuid, batch_code text, batch_date date, allocation_id uuid,
  deposit_item_id uuid, product_name text, fabric_name text, size_label text, application_type text,
  assignment_id uuid, employee_id text, employee_name text, division text, assigned_qty integer,
  completed_qty bigint, remaining_qty bigint, last_completed_at timestamptz
)
language sql
stable
security definer
set search_path = public, pg_temp
as $fn$
  select
    p.project_id, b.batch_id, b.batch_code, b.batch_date, a.allocation_id,
    i.deposit_item_id, i.product_name, i.fabric_name, i.size_label, i.application_type,
    wa.assignment_id, wa.employee_id, e.name as employee_name, wa.division, wa.assigned_qty,
    coalesce(sum(pc.qty_completed), 0)::bigint as completed_qty,
    greatest(0::bigint, wa.assigned_qty - coalesce(sum(pc.qty_completed), 0)::bigint) as remaining_qty,
    max(pc.completed_at) as last_completed_at
  from public.community_batch_worker_assignments wa
  join public.community_batch_allocations a on a.allocation_id = wa.allocation_id
  join public.community_production_batches b on b.batch_id = a.batch_id
  join public.community_projects p on p.project_id = b.project_id
  join public.community_deposit_items i on i.deposit_item_id = a.deposit_item_id
  join public.employees e on e.employee_id = wa.employee_id
  left join public.community_piecework_completions pc on pc.assignment_id = wa.assignment_id
  where public.community_current_role() in ('owner','cs','produksi')
  group by
    p.project_id, b.batch_id, b.batch_code, b.batch_date, a.allocation_id,
    i.deposit_item_id, i.product_name, i.fabric_name, i.size_label, i.application_type,
    wa.assignment_id, wa.employee_id, e.name, wa.division, wa.assigned_qty;
$fn$;

revoke all on function public.community_get_batch_work_detail() from public, anon;
grant execute on function public.community_get_batch_work_detail() to authenticated;

create or replace view public.v_community_batch_work_detail
with (security_invoker = true) as
select * from public.community_get_batch_work_detail();

revoke all on public.v_community_batch_work_detail from public, anon;
grant select on public.v_community_batch_work_detail to authenticated;

-- Owner-only Community Order payroll detail includes financial rate and amount fields.
create or replace function public.community_get_piecework_payroll_detail()
returns table(
  completion_id uuid, request_key uuid, period_id text, employee_id text, employee_name text,
  division text, application_type text, qty integer, rate_per_piece numeric(14,2), amount numeric(14,2),
  completed_at timestamptz, note text, project_id uuid, project_code text, project_name text,
  batch_id uuid, batch_code text, deposit_id uuid, deposit_code text, deposit_item_id uuid,
  product_name text, fabric_name text, size_label text
)
language sql
stable
security definer
set search_path = public, pg_temp
as $fn$
  select
    pc.completion_id, pc.request_key, pc.period_id, pc.employee_id, e.name as employee_name,
    pc.division, pc.application_type, pc.qty_completed as qty, pc.rate_per_piece, pc.amount,
    pc.completed_at, pc.note, p.project_id, p.project_code, p.project_name, b.batch_id,
    b.batch_code, d.deposit_id, d.deposit_code, i.deposit_item_id, i.product_name,
    i.fabric_name, i.size_label
  from public.community_piecework_completions pc
  join public.community_batch_worker_assignments wa on wa.assignment_id = pc.assignment_id
  join public.community_batch_allocations a on a.allocation_id = wa.allocation_id
  join public.community_production_batches b on b.batch_id = a.batch_id
  join public.community_projects p on p.project_id = b.project_id
  join public.community_deposit_items i on i.deposit_item_id = a.deposit_item_id
  join public.community_deposits d on d.deposit_id = i.deposit_id
  join public.employees e on e.employee_id = pc.employee_id
  where public.community_current_role() = 'owner';
$fn$;

revoke all on function public.community_get_piecework_payroll_detail() from public, anon;
grant execute on function public.community_get_piecework_payroll_detail() to authenticated;

create or replace view public.v_community_piecework_payroll_detail
with (security_invoker = true) as
select
  completion_id, request_key, period_id, employee_id, employee_name, division, application_type, qty,
  rate_per_piece::numeric(14,2) as rate_per_piece, amount::numeric(14,2) as amount,
  completed_at, note, project_id, project_code, project_name, batch_id, batch_code,
  deposit_id, deposit_code, deposit_item_id, product_name, fabric_name, size_label
from public.community_get_piecework_payroll_detail();

revoke all on public.v_community_piecework_payroll_detail from public, anon;
grant select on public.v_community_piecework_payroll_detail to authenticated;

-- Restrict callable RPCs to signed-in clients; each RPC also checks the verified role.
revoke all on function public.onpoint_project_upsert_jsonb_row(text, text, jsonb) from public, anon;
grant execute on function public.onpoint_project_upsert_jsonb_row(text, text, jsonb) to authenticated;
revoke all on function public.save_project_order_atomic(jsonb, jsonb, jsonb, jsonb) from public, anon;
grant execute on function public.save_project_order_atomic(jsonb, jsonb, jsonb, jsonb) to authenticated;

-- Production may still retain the original seven-argument overload. Harden whichever
-- overloads are present after the feature migrations have been applied.
do $block$
begin
  if to_regprocedure('public.community_add_deposit(uuid,date,text,text,text,integer,numeric)') is not null then
    execute 'revoke all on function public.community_add_deposit(uuid,date,text,text,text,integer,numeric) from public, anon';
    execute 'grant execute on function public.community_add_deposit(uuid,date,text,text,text,integer,numeric) to authenticated';
  end if;
  if to_regprocedure('public.community_add_deposit(uuid,date,text,text,text,integer,numeric,text)') is not null then
    execute 'revoke all on function public.community_add_deposit(uuid,date,text,text,text,integer,numeric,text) from public, anon';
    execute 'grant execute on function public.community_add_deposit(uuid,date,text,text,text,integer,numeric,text) to authenticated';
  end if;
end
$block$;
revoke all on function public.community_revise_deposit_item(uuid, integer, text) from public, anon;
grant execute on function public.community_revise_deposit_item(uuid, integer, text) to authenticated;
revoke all on function public.community_create_batch(uuid, date, jsonb) from public, anon;
grant execute on function public.community_create_batch(uuid, date, jsonb) to authenticated;
revoke all on function public.community_close_project(uuid) from public, anon;
grant execute on function public.community_close_project(uuid) to authenticated;
revoke all on function public.community_create_invoice(uuid, uuid) from public, anon;
grant execute on function public.community_create_invoice(uuid, uuid) to authenticated;
revoke all on function public.community_record_invoice_payment(uuid, date, text, numeric, text, text) from public, anon;
grant execute on function public.community_record_invoice_payment(uuid, date, text, numeric, text, text) to authenticated;
revoke all on function public.community_assign_worker(uuid, text, text, integer, text) from public, anon;
grant execute on function public.community_assign_worker(uuid, text, text, integer, text) to authenticated;
revoke all on function public.community_report_completion(uuid, integer, date, uuid, text) from public, anon;
grant execute on function public.community_report_completion(uuid, integer, date, uuid, text) to authenticated;
revoke all on function public.community_sync_sablon_payroll(text) from public, anon;
grant execute on function public.community_sync_sablon_payroll(text) to authenticated;

-- Trigger-only functions are not a client API.
revoke all on function public.community_set_updated_at() from public, anon, authenticated;
revoke all on function public.community_validate_batch_allocation() from public, anon, authenticated;
revoke all on function public.community_guard_billing_mode_change() from public, anon, authenticated;
revoke all on function public.community_block_revision_mutation() from public, anon, authenticated;
revoke all on function public.validate_project_order_sewing_component_rate() from public, anon, authenticated;
revoke all on function public.guard_project_sewing_assignment_qty() from public, anon, authenticated;
revoke all on function public.guard_project_sewing_completion_qty() from public, anon, authenticated;
revoke all on function public.validate_project_order_payroll_source() from public, anon, authenticated;
revoke all on function public.create_project_order_payroll_source_after_completion() from public, anon, authenticated;
revoke all on function public.validate_production_piecework_completion() from public, anon, authenticated;

commit;
