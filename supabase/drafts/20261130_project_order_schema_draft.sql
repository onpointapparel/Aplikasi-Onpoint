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
