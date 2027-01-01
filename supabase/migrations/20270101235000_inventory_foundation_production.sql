-- Inventory foundation for production.
-- Additive migration: preserves existing stock quantities and HPP records.
-- Existing stock quantities receive average_unit_cost = 0 until Owner records opening valuation.

alter table public.stock
  add column if not exists average_unit_cost numeric not null default 0;

create unique index if not exists stock_tenant_stock_id_unique
  on public.stock (tenant_id, stock_id);

alter table public.hpp_material_rates
  add column if not exists stock_id text;

create index if not exists hpp_material_rates_tenant_stock_idx
  on public.hpp_material_rates (tenant_id, stock_id)
  where stock_id is not null;

create unique index if not exists hpp_material_rates_tenant_stock_uq
  on public.hpp_material_rates (tenant_id, stock_id)
  where stock_id is not null;

do $$
begin
  if not exists (
    select 1 from pg_constraint
    where conname = 'hpp_material_rates_stock_tenant_fkey'
      and conrelid = 'public.hpp_material_rates'::regclass
  ) then
    alter table public.hpp_material_rates
      add constraint hpp_material_rates_stock_tenant_fkey
      foreign key (tenant_id, stock_id)
      references public.stock (tenant_id, stock_id)
      on update cascade on delete restrict;
  end if;
end $$;

create table if not exists public.inventory_purchases (
  purchase_id text not null,
  tenant_id uuid not null default public.app_current_tenant_id(),
  purchase_date date not null,
  supplier text,
  payment_method text not null,
  note text,
  total_amount numeric not null check (total_amount > 0),
  journal_id uuid,
  status text not null default 'posted' check (status in ('posted','cancelled')),
  created_by uuid,
  created_at timestamptz not null default now(),
  cancelled_at timestamptz,
  cancellation_journal_id uuid,
  constraint inventory_purchases_pkey primary key (tenant_id, purchase_id)
);

create index if not exists inventory_purchases_date_idx
  on public.inventory_purchases (tenant_id, purchase_date desc);

create table if not exists public.inventory_purchase_items (
  item_id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null,
  purchase_id text not null,
  stock_id text not null,
  quantity numeric not null check (quantity > 0),
  unit_cost numeric not null check (unit_cost > 0),
  line_total numeric not null check (line_total > 0),
  created_at timestamptz not null default now(),
  constraint inventory_purchase_items_purchase_fk
    foreign key (tenant_id, purchase_id)
    references public.inventory_purchases (tenant_id, purchase_id)
    on delete restrict,
  constraint inventory_purchase_items_stock_fk
    foreign key (tenant_id, stock_id)
    references public.stock (tenant_id, stock_id)
    on update cascade on delete restrict,
  constraint inventory_purchase_items_stock_unique
    unique (tenant_id, purchase_id, stock_id)
);

create table if not exists public.inventory_movements (
  movement_id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null default public.app_current_tenant_id(),
  stock_id text not null,
  movement_type text not null
    check (movement_type in ('PURCHASE','PURCHASE_CANCEL','ISSUE','RETURN','ADJUSTMENT','OPENING')),
  movement_date date not null default current_date,
  quantity numeric not null check (quantity > 0),
  unit text not null,
  unit_cost numeric not null default 0 check (unit_cost >= 0),
  total_cost numeric,
  expense_id text,
  order_id text,
  reference_no text,
  note text not null default '',
  created_by uuid,
  created_at timestamptz not null default now(),
  constraint inventory_movements_stock_fk
    foreign key (tenant_id, stock_id)
    references public.stock (tenant_id, stock_id)
    on update cascade on delete restrict
);

create index if not exists inventory_movements_tenant_stock_date_idx
  on public.inventory_movements (tenant_id, stock_id, movement_date, created_at);
create index if not exists inventory_movements_tenant_order_idx
  on public.inventory_movements (tenant_id, order_id)
  where order_id is not null;

alter table public.inventory_movements enable row level security;
alter table public.inventory_purchases enable row level security;
alter table public.inventory_purchase_items enable row level security;

drop policy if exists inventory_movements_tenant_select on public.inventory_movements;
create policy inventory_movements_tenant_select
  on public.inventory_movements for select to authenticated
  using (tenant_id = public.app_current_tenant_id());

drop policy if exists inventory_purchases_owner_read on public.inventory_purchases;
create policy inventory_purchases_owner_read
  on public.inventory_purchases for select to authenticated
  using (tenant_id = public.app_current_tenant_id() and public.app_current_role() = 'owner');

drop policy if exists inventory_purchase_items_owner_read on public.inventory_purchase_items;
create policy inventory_purchase_items_owner_read
  on public.inventory_purchase_items for select to authenticated
  using (tenant_id = public.app_current_tenant_id() and public.app_current_role() = 'owner');

revoke insert, update, delete, truncate, references, trigger
  on public.inventory_movements from public, anon, authenticated;
grant select on public.inventory_movements to authenticated;

revoke insert, update, delete, truncate, references, trigger
  on public.inventory_purchases, public.inventory_purchase_items from public, anon, authenticated;
grant select on public.inventory_purchases, public.inventory_purchase_items to authenticated;
