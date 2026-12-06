-- ONPOINT Community Order Phase 2: persistence foundation
-- DRAFT FOR REVIEW ONLY. Do not execute on production without separate approval.
-- Additive schema; does not alter orders, order_items, payments, payroll, or existing customers.

begin;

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
    execute format('create policy %I on public.%I for all to authenticated using (public.community_current_role() in (''owner'',''cs'')) with check (public.community_current_role() in (''owner'',''cs''))', t || '_manage_owner_cs', t);
  end loop;
end
$policies$;

comment on table public.community_projects is 'Order Komunitas projects; separate from regular orders and Project Order.';
comment on table public.community_deposit_items is 'Quantity and unit-price snapshots per product/fabric/size in a community deposit.';
comment on table public.community_deposit_revisions is 'Append-only audit trail for deposit item quantity changes.';
comment on table public.community_batch_allocations is 'Partial allocations from deposit items into production batches; total cannot exceed deposited quantity.';

commit;
