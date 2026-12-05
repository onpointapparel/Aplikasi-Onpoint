-- DRAFT ONLY — Project Order schema extension
-- Target: Supabase project feuycibgkdiyzvrvltbc
-- Branch: feature/project-order
-- IMPORTANT: DO NOT RUN against production yet.
-- This file is for review only. RLS policies, role permissions, backup/rollback,
-- and compatibility tests must be finalized before applying anywhere.

begin;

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

commit;

-- POST-MIGRATION VALIDATION (run only after an approved migration):
-- 1. Existing orders retain order_type='REGULAR'.
-- 2. Project order parent row is inserted once into public.orders.
-- 3. Each product row references that parent order_id.
-- 4. Product size totals reconcile to product qty_total.
-- 5. Sum of product subtotals reconciles to orders.total_price.
-- 6. payments continue to reference only the parent orders.order_id.
-- 7. No Project Order quantities are added to legacy payroll sync until
--    an idempotent payroll source ledger and double-count prevention are implemented.
