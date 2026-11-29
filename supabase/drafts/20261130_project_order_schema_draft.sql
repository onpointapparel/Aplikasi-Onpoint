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
