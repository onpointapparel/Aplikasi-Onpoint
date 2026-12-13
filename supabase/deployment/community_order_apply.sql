-- ONPOINT Community Order + payroll + tenant isolation package.
-- Run only AFTER project_order_apply.sql succeeds.
-- All DDL is wrapped in one PostgreSQL transaction.
-- READ-ONLY Community Order preflight. Run AFTER Project Order migration.
do $preflight$
declare missing text[] := array[]::text[];
begin
  if to_regclass('public.v_onpoint_piecework_payroll_sources') is null then missing:=array_append(missing,'v_onpoint_piecework_payroll_sources'); end if;
  if to_regclass('public.tenants') is null then missing:=array_append(missing,'tenants'); end if;
  if to_regclass('public.orders') is null then missing:=array_append(missing,'orders'); end if;
  if to_regclass('public.customers') is null then missing:=array_append(missing,'customers'); end if;
  if to_regclass('public.users') is null then missing:=array_append(missing,'users'); end if;
  if to_regclass('auth.users') is null then missing:=array_append(missing,'auth.users'); end if;
  if to_regclass('public.employees') is null then missing:=array_append(missing,'employees'); end if;
  if to_regclass('public.payroll_periods') is null then missing:=array_append(missing,'payroll_periods'); end if;
  if to_regclass('public.payroll_items') is null then missing:=array_append(missing,'payroll_items'); end if;
  if to_regclass('public.payroll_payments') is null then missing:=array_append(missing,'payroll_payments'); end if;
  if cardinality(missing)>0 then raise exception 'Missing prerequisites: %',array_to_string(missing,', '); end if;
  if to_regprocedure('public.app_current_tenant_id()') is null or to_regprocedure('public.enforce_row_tenant_id()') is null
     or not exists(select 1 from information_schema.columns where table_schema='public' and table_name='users' and column_name='tenant_id' and data_type='uuid') then
    raise exception 'Tenant-aware KMS helpers and user mapping are required.';
  end if;
  if not exists(select 1 from public.users where coalesce(active,true)=true and lower(role)='owner')
     or not exists(select 1 from public.users where coalesce(active,true)=true and lower(role)='cs')
     or not exists(select 1 from public.users where coalesce(active,true)=true and lower(role)='produksi') then
    raise exception 'Active Owner, CS, and Produksi mappings are required.';
  end if;
  raise notice 'COMMUNITY PREFLIGHT OK: read-only check completed.';
end
$preflight$;

begin;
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
-- ONPOINT Community Order piecework payroll bridge.
-- Additive migration for feature/project-order. Never apply to production without
-- a verified full backup, staging validation, and explicit owner approval.
begin;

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
-- Make Community Order revision history append-only at both privilege and trigger layers.
-- Additive safety fix; apply only through the reviewed migration process.
begin;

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
-- Tenant isolation for Community Order and shared payroll workflow.
begin;

do $$
declare r record; v_has_null boolean;
begin
  if to_regclass('public.tenants') is null
     or to_regclass('public.users') is null
     or to_regprocedure('public.app_current_tenant_id()') is null
     or to_regprocedure('public.enforce_row_tenant_id()') is null then
    raise exception 'COMMUNITY TENANT PREFLIGHT: KMS tenant helpers and public.tenants are required.';
  end if;
  for r in select unnest(array[
    'community_projects','community_deposits','community_deposit_items','community_deposit_revisions',
    'community_production_batches','community_batch_allocations','community_invoices',
    'community_invoice_items','community_invoice_payments','community_batch_worker_assignments',
    'community_piecework_completions','community_payroll_sync_snapshots'
  ]) as table_name loop
    execute format('alter table public.%I add column if not exists tenant_id uuid',r.table_name);
    execute format('alter table public.%I alter column tenant_id set default public.app_current_tenant_id()',r.table_name);
    execute format('select exists(select 1 from public.%I where tenant_id is null)',r.table_name) into v_has_null;
    if v_has_null then raise exception 'COMMUNITY TENANT PREFLIGHT: table % contains rows without tenant_id; map them explicitly before applying.',r.table_name; end if;
    if not exists(select 1 from pg_constraint where conrelid=format('public.%I',r.table_name)::regclass and conname=r.table_name||'_tenant_id_fkey') then
      execute format('alter table public.%I add constraint %I foreign key(tenant_id) references public.tenants(tenant_id) on delete restrict',r.table_name,r.table_name||'_tenant_id_fkey');
    end if;
    execute format('alter table public.%I alter column tenant_id set not null',r.table_name);
  end loop;
end $$;

-- Keep shared payroll masters and ledger writes inside the active tenant.
do $block$
declare t text;
begin
  foreach t in array array['employees','payroll_periods','payroll_items','payroll_payments'] loop
    execute format('alter table public.%I enable row level security',t);
    execute format('drop trigger if exists trg_enforce_tenant_id on public.%I',t);
    execute format('create trigger trg_enforce_tenant_id before insert or update on public.%I for each row execute function public.enforce_row_tenant_id()',t);
    execute format('drop policy if exists %I on public.%I',t||'_tenant_isolation',t);
    execute format('create policy %I on public.%I as restrictive for all to authenticated using (tenant_id=public.app_current_tenant_id()) with check (tenant_id=public.app_current_tenant_id())',t||'_tenant_isolation',t);
  end loop;
end $block$;

create or replace function public.onpoint_assert_community_tenant_relations()
returns trigger language plpgsql security invoker
set search_path=public,pg_temp as $$
declare v_tenant uuid;
begin
  v_tenant := new.tenant_id;
  if tg_table_name='community_projects' then
    if new.customer_id is not null then
      select tenant_id into v_tenant from public.customers where customer_id=new.customer_id;
      if v_tenant is distinct from new.tenant_id then raise exception 'Pelanggan tidak berasal dari tenant aktif.'; end if;
    end if;
  elsif tg_table_name='community_deposits' then
    select tenant_id into v_tenant from public.community_projects where project_id=new.project_id;
  elsif tg_table_name='community_deposit_items' then
    select tenant_id into v_tenant from public.community_deposits where deposit_id=new.deposit_id;
  elsif tg_table_name='community_deposit_revisions' then
    select tenant_id into v_tenant from public.community_deposit_items where deposit_item_id=new.deposit_item_id;
  elsif tg_table_name='community_production_batches' then
    select tenant_id into v_tenant from public.community_projects where project_id=new.project_id;
  elsif tg_table_name='community_batch_allocations' then
    select tenant_id into v_tenant from public.community_production_batches where batch_id=new.batch_id;
    if v_tenant is distinct from new.tenant_id then raise exception 'Batch tidak berasal dari tenant aktif.'; end if;
    select tenant_id into v_tenant from public.community_deposit_items where deposit_item_id=new.deposit_item_id;
  elsif tg_table_name='community_invoices' then
    select tenant_id into v_tenant from public.community_projects where project_id=new.project_id;
    if v_tenant is distinct from new.tenant_id then raise exception 'Proyek invoice tidak berasal dari tenant aktif.'; end if;
    if new.deposit_id is not null then
      select tenant_id into v_tenant from public.community_deposits where deposit_id=new.deposit_id;
    end if;
  elsif tg_table_name='community_invoice_items' then
    select tenant_id into v_tenant from public.community_invoices where invoice_id=new.invoice_id;
    if v_tenant is distinct from new.tenant_id then raise exception 'Invoice item tidak berasal dari tenant aktif.'; end if;
    select tenant_id into v_tenant from public.community_deposit_items where deposit_item_id=new.deposit_item_id;
  elsif tg_table_name='community_invoice_payments' then
    select tenant_id into v_tenant from public.community_invoices where invoice_id=new.invoice_id;
  elsif tg_table_name='community_batch_worker_assignments' then
    select tenant_id into v_tenant from public.community_batch_allocations where allocation_id=new.allocation_id;
    if v_tenant is distinct from new.tenant_id then raise exception 'Alokasi kerja tidak berasal dari tenant aktif.'; end if;
    select tenant_id into v_tenant from public.employees where employee_id=new.employee_id;
  elsif tg_table_name='community_piecework_completions' then
    select tenant_id into v_tenant from public.community_batch_worker_assignments where assignment_id=new.assignment_id;
    if v_tenant is distinct from new.tenant_id then raise exception 'Penugasan tidak berasal dari tenant aktif.'; end if;
    select tenant_id into v_tenant from public.payroll_periods where period_id=new.period_id;
    if v_tenant is distinct from new.tenant_id then raise exception 'Periode payroll tidak berasal dari tenant aktif.'; end if;
    select tenant_id into v_tenant from public.employees where employee_id=new.employee_id;
  elsif tg_table_name='community_payroll_sync_snapshots' then
    select tenant_id into v_tenant from public.payroll_periods where period_id=new.period_id;
    if v_tenant is distinct from new.tenant_id then raise exception 'Periode payroll tidak berasal dari tenant aktif.'; end if;
    select tenant_id into v_tenant from public.employees where employee_id=new.employee_id;
  end if;
  if v_tenant is null or v_tenant is distinct from new.tenant_id then
    raise exception 'Relasi Community Order tidak ditemukan atau berasal dari tenant lain.';
  end if;
  return new;
end $$;

do $$
declare t text;
begin
  foreach t in array array[
    'community_projects','community_deposits','community_deposit_items','community_deposit_revisions',
    'community_production_batches','community_batch_allocations','community_invoices',
    'community_invoice_items','community_invoice_payments','community_batch_worker_assignments',
    'community_piecework_completions','community_payroll_sync_snapshots'
  ] loop
    execute format('drop trigger if exists trg_enforce_tenant_id on public.%I',t);
    execute format('create trigger trg_enforce_tenant_id before insert or update on public.%I for each row execute function public.enforce_row_tenant_id()',t);
    execute format('drop trigger if exists trg_community_tenant_relations on public.%I',t);
    execute format('create trigger trg_community_tenant_relations before insert or update on public.%I for each row execute function public.onpoint_assert_community_tenant_relations()',t);
  end loop;
end $$;

create or replace function public.community_current_role()
returns text language sql stable security definer
set search_path=public,auth,pg_temp as $$
  select lower(u.role) from public.users u
  where u.auth_user_id=auth.uid() and u.active=true limit 1;
$$;
revoke all on function public.community_current_role() from public;
grant execute on function public.community_current_role() to authenticated;

-- Remove role-only policies and recreate each with tenant boundary.
do $$
declare t text; p record;
begin
  foreach t in array array[
    'community_projects','community_deposits','community_deposit_items','community_deposit_revisions',
    'community_production_batches','community_batch_allocations','community_invoices',
    'community_invoice_items','community_invoice_payments','community_batch_worker_assignments',
    'community_piecework_completions','community_payroll_sync_snapshots'
  ] loop
    for p in select policyname from pg_policies where schemaname='public' and tablename=t loop
      execute format('drop policy %I on public.%I',p.policyname,t);
    end loop;
  end loop;
end $$;

create policy community_projects_select_team on public.community_projects
for select to authenticated using (tenant_id=public.app_current_tenant_id() and public.community_current_role() in ('owner','cs','produksi'));
create policy community_projects_manage_owner_cs on public.community_projects
for all to authenticated using (tenant_id=public.app_current_tenant_id() and public.community_current_role() in ('owner','cs'))
with check (tenant_id=public.app_current_tenant_id() and public.community_current_role() in ('owner','cs'));

create policy community_deposits_select_team on public.community_deposits
for select to authenticated using (tenant_id=public.app_current_tenant_id() and public.community_current_role() in ('owner','cs','produksi'));
create policy community_deposits_manage_owner_cs on public.community_deposits
for all to authenticated using (tenant_id=public.app_current_tenant_id() and public.community_current_role() in ('owner','cs'))
with check (tenant_id=public.app_current_tenant_id() and public.community_current_role() in ('owner','cs'));

create policy community_deposit_items_select_team on public.community_deposit_items
for select to authenticated using (tenant_id=public.app_current_tenant_id() and public.community_current_role() in ('owner','cs','produksi'));
create policy community_deposit_items_manage_owner_cs on public.community_deposit_items
for all to authenticated using (tenant_id=public.app_current_tenant_id() and public.community_current_role() in ('owner','cs'))
with check (tenant_id=public.app_current_tenant_id() and public.community_current_role() in ('owner','cs'));

create policy community_deposit_revisions_select_team on public.community_deposit_revisions
for select to authenticated using (tenant_id=public.app_current_tenant_id() and public.community_current_role() in ('owner','cs','produksi'));
create policy community_deposit_revisions_insert_owner_cs on public.community_deposit_revisions
for insert to authenticated with check (tenant_id=public.app_current_tenant_id() and public.community_current_role() in ('owner','cs'));

create policy community_production_batches_select_team on public.community_production_batches
for select to authenticated using (tenant_id=public.app_current_tenant_id() and public.community_current_role() in ('owner','cs','produksi'));
create policy community_production_batches_manage_owner_cs on public.community_production_batches
for all to authenticated using (tenant_id=public.app_current_tenant_id() and public.community_current_role() in ('owner','cs'))
with check (tenant_id=public.app_current_tenant_id() and public.community_current_role() in ('owner','cs'));

create policy community_batch_allocations_select_team on public.community_batch_allocations
for select to authenticated using (tenant_id=public.app_current_tenant_id() and public.community_current_role() in ('owner','cs','produksi'));
create policy community_batch_allocations_manage_owner_cs on public.community_batch_allocations
for all to authenticated using (tenant_id=public.app_current_tenant_id() and public.community_current_role() in ('owner','cs'))
with check (tenant_id=public.app_current_tenant_id() and public.community_current_role() in ('owner','cs'));

create policy community_invoices_select_team on public.community_invoices
for select to authenticated using (tenant_id=public.app_current_tenant_id() and public.community_current_role() in ('owner','cs','produksi'));
create policy community_invoice_items_select_team on public.community_invoice_items
for select to authenticated using (tenant_id=public.app_current_tenant_id() and public.community_current_role() in ('owner','cs','produksi'));
create policy community_invoice_payments_select_team on public.community_invoice_payments
for select to authenticated using (tenant_id=public.app_current_tenant_id() and public.community_current_role() in ('owner','cs','produksi'));

create policy community_worker_assignments_owner_read on public.community_batch_worker_assignments
for select to authenticated using (tenant_id=public.app_current_tenant_id() and public.community_current_role()='owner');
create policy community_piecework_owner_read on public.community_piecework_completions
for select to authenticated using (tenant_id=public.app_current_tenant_id() and public.community_current_role()='owner');
create policy community_payroll_sync_owner_manage on public.community_payroll_sync_snapshots
for all to authenticated using (tenant_id=public.app_current_tenant_id() and public.community_current_role()='owner')
with check (tenant_id=public.app_current_tenant_id() and public.community_current_role()='owner');

grant select,insert,update,delete on
 public.community_projects,public.community_deposits,public.community_deposit_items,
 public.community_production_batches,public.community_batch_allocations to authenticated;
grant select,insert on public.community_deposit_revisions to authenticated;
grant select on
 public.community_invoices,public.community_invoice_items,public.community_invoice_payments,
 public.community_batch_worker_assignments,public.community_piecework_completions,
 public.community_payroll_sync_snapshots to authenticated;

-- Safe employee selector is intentionally a narrow, tenant-filtered definer view:
-- employees themselves remain Owner-managed by the existing RLS policy.
create or replace view public.v_project_sewing_active_employees
with (security_invoker=false) as
select employee_id,name,division,active
from public.employees
where active=true and tenant_id=public.app_current_tenant_id()
  and public.onpoint_project_current_role() in ('owner','cs','produksi');
grant select on public.v_project_sewing_active_employees to authenticated;


-- Definer views bypass base-table RLS, so explicitly scope their result to the
-- caller's tenant. These views intentionally expose only operational detail
-- to the team and wage detail to Owner.
create or replace view public.v_community_batch_work_detail
with (security_invoker=false) as
select
  p.project_id,b.batch_id,b.batch_code,b.batch_date,a.allocation_id,
  i.deposit_item_id,i.product_name,i.fabric_name,i.size_label,i.application_type,
  wa.assignment_id,wa.employee_id,e.name as employee_name,wa.division,wa.assigned_qty,
  coalesce(sum(pc.qty_completed),0)::bigint as completed_qty,
  greatest(0::bigint,wa.assigned_qty-coalesce(sum(pc.qty_completed),0)::bigint) as remaining_qty,
  max(pc.completed_at) as last_completed_at
from public.community_batch_worker_assignments wa
join public.community_batch_allocations a on a.allocation_id=wa.allocation_id
join public.community_production_batches b on b.batch_id=a.batch_id
join public.community_projects p on p.project_id=b.project_id
join public.community_deposit_items i on i.deposit_item_id=a.deposit_item_id
join public.employees e on e.employee_id=wa.employee_id
left join public.community_piecework_completions pc on pc.assignment_id=wa.assignment_id
where public.community_current_role() in ('owner','cs','produksi')
  and p.tenant_id=public.app_current_tenant_id()
group by p.project_id,b.batch_id,b.batch_code,b.batch_date,a.allocation_id,
  i.deposit_item_id,i.product_name,i.fabric_name,i.size_label,i.application_type,
  wa.assignment_id,wa.employee_id,e.name,wa.division,wa.assigned_qty;
grant select on public.v_community_batch_work_detail to authenticated;

create or replace view public.v_community_piecework_payroll_detail
with (security_invoker=false) as
select
  pc.completion_id,pc.request_key,pc.period_id,pc.employee_id,e.name as employee_name,
  pc.division,pc.application_type,pc.qty_completed as qty,pc.rate_per_piece,pc.amount,
  pc.completed_at,pc.note,p.project_id,p.project_code,p.project_name,b.batch_id,
  b.batch_code,d.deposit_id,d.deposit_code,i.deposit_item_id,i.product_name,
  i.fabric_name,i.size_label
from public.community_piecework_completions pc
join public.community_batch_worker_assignments wa on wa.assignment_id=pc.assignment_id
join public.community_batch_allocations a on a.allocation_id=wa.allocation_id
join public.community_production_batches b on b.batch_id=a.batch_id
join public.community_projects p on p.project_id=b.project_id
join public.community_deposit_items i on i.deposit_item_id=a.deposit_item_id
join public.community_deposits d on d.deposit_id=i.deposit_id
join public.employees e on e.employee_id=pc.employee_id
where public.community_current_role()='owner'
  and pc.tenant_id=public.app_current_tenant_id();
grant select on public.v_community_piecework_payroll_detail to authenticated;
-- Least-privilege grants for Community Order audit and payroll tables.
begin;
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
-- Defense-in-depth tenant predicates inside Community Order SECURITY DEFINER routines.
begin;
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
  where i.deposit_item_id = new.deposit_item_id and i.tenant_id=public.app_current_tenant_id() and d.tenant_id=public.app_current_tenant_id()
  for update of i;

  if item_qty is null then raise exception 'Setoran item tidak ditemukan.'; end if;

  select project_id into batch_project
  from public.community_production_batches
  where batch_id = new.batch_id and tenant_id=public.app_current_tenant_id();

  if batch_project is null or batch_project <> item_project then
    raise exception 'Batch dan setoran harus berasal dari proyek yang sama.';
  end if;

  select coalesce(sum(a.quantity), 0)::integer into allocated_elsewhere
  from public.community_batch_allocations a
  where a.deposit_item_id = new.deposit_item_id and a.tenant_id=public.app_current_tenant_id()
    and a.allocation_id <> coalesce(new.allocation_id, '00000000-0000-0000-0000-000000000000'::uuid);

  if allocated_elsewhere + new.quantity > item_qty then
    raise exception 'Alokasi batch melebihi jumlah setoran yang tersedia.';
  end if;
  return new;
end
$$;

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
  where a.allocation_id=p_allocation_id and a.tenant_id=public.app_current_tenant_id() and i.tenant_id=public.app_current_tenant_id() and b.tenant_id=public.app_current_tenant_id() and b.status<>'CANCELLED'
  for update of a;
  if not found then raise exception 'Alokasi batch tidak ditemukan atau dibatalkan.'; end if;
  if v_application_type is null then raise exception 'Jenis aplikasi pada setoran lama belum dipilih. Perbarui klasifikasi setoran terlebih dahulu.'; end if;
  if v_application_type<>'Sablon Plastisol' and p_division<>'Jahit' then raise exception 'Jenis ini hanya memiliki proses upah Jahit.'; end if;
  select division,active into v_employee_division,v_employee_active
  from public.employees where employee_id=p_employee_id and tenant_id=public.app_current_tenant_id();
  if not found or v_employee_active is not true or v_employee_division<>p_division then raise exception 'Karyawan aktif dengan divisi yang sesuai tidak ditemukan.'; end if;
  select rate_per_piece into v_rate
  from public.production_piecework_rates
  where application_type=v_application_type and division=p_division and active=true and tenant_id=public.app_current_tenant_id();
  if not found then raise exception 'Tarif Owner untuk jenis aplikasi dan divisi ini belum diaktifkan.'; end if;
  select coalesce(sum(assigned_qty),0)::integer into v_assigned
  from public.community_batch_worker_assignments
  where allocation_id=p_allocation_id and division=p_division and tenant_id=public.app_current_tenant_id();
  if v_assigned+p_quantity>v_allocation_qty then
    raise exception 'Total penugasan % melebihi alokasi batch % untuk divisi %.',v_assigned+p_quantity,v_allocation_qty,p_division;
  end if;
  insert into public.community_batch_worker_assignments(
    allocation_id,employee_id,application_type,division,assigned_qty,rate_snapshot,note
  ) values(p_allocation_id,p_employee_id,v_application_type,p_division,p_quantity,v_rate,nullif(trim(coalesce(p_note,'')),''))
  returning assignment_id into v_assignment_id;
  update public.community_production_batches b
  set status='IN_PROGRESS'
  where b.batch_id=(select batch_id from public.community_batch_allocations where allocation_id=p_allocation_id and tenant_id=public.app_current_tenant_id())
    and b.tenant_id=public.app_current_tenant_id() and b.status='PLANNED';
  return v_assignment_id;
end $$;

create or replace function public.community_create_invoice(p_project_id uuid,p_deposit_id uuid default null)
returns uuid language plpgsql security definer set search_path=public as $invoice$
declare
  v_project public.community_projects%rowtype;
  v_invoice_id uuid;
  v_scope text;
  v_total numeric(14,2);
begin
  if public.community_current_role() not in ('owner','cs') then raise exception 'Akses ditolak.'; end if;
  select * into v_project from public.community_projects where project_id=p_project_id and tenant_id=public.app_current_tenant_id() for update;
  if not found or v_project.status='CLOSED' then raise exception 'Proyek tidak ditemukan atau sudah ditutup.'; end if;
  if v_project.billing_mode='PROJECT' then
    if p_deposit_id is not null then raise exception 'Mode invoice proyek tidak menerima ID setoran.'; end if;
    v_scope := 'PROJECT';
    select coalesce(sum(i.quantity*i.unit_price),0) into v_total
    from public.community_deposit_items i join public.community_deposits d on d.deposit_id=i.deposit_id and d.tenant_id=public.app_current_tenant_id()
    where i.tenant_id=public.app_current_tenant_id() and d.project_id=p_project_id
      and not exists(select 1 from public.community_invoice_items ii where ii.deposit_item_id=i.deposit_item_id and ii.tenant_id=public.app_current_tenant_id());
  else
    if p_deposit_id is null then raise exception 'Pilih setoran untuk membuat invoice.'; end if;
    if not exists(select 1 from public.community_deposits where deposit_id=p_deposit_id and project_id=p_project_id and tenant_id=public.app_current_tenant_id()) then
      raise exception 'Setoran tidak ditemukan pada proyek ini.';
    end if;
    v_scope := 'DEPOSIT';
    select coalesce(sum(i.quantity*i.unit_price),0) into v_total
    from public.community_deposit_items i where i.deposit_id=p_deposit_id and i.tenant_id=public.app_current_tenant_id()
      and not exists(select 1 from public.community_invoice_items ii where ii.deposit_item_id=i.deposit_item_id and ii.tenant_id=public.app_current_tenant_id());
  end if;
  if v_total <= 0 then raise exception 'Nilai invoice harus lebih dari nol.'; end if;
  insert into public.community_invoices(project_id,billing_scope,deposit_id,total_amount)
  values(p_project_id,v_scope,p_deposit_id,v_total) returning invoice_id into v_invoice_id;
  insert into public.community_invoice_items(invoice_id,deposit_item_id,product_name,fabric_name,size_label,quantity,unit_price,line_total)
  select v_invoice_id,i.deposit_item_id,i.product_name,i.fabric_name,i.size_label,i.quantity,i.unit_price,(i.quantity*i.unit_price)
  from public.community_deposit_items i
  join public.community_deposits d on d.deposit_id=i.deposit_id and d.tenant_id=public.app_current_tenant_id()
  where i.tenant_id=public.app_current_tenant_id() and d.project_id=p_project_id and (v_scope='PROJECT' or d.deposit_id=p_deposit_id)
    and not exists(select 1 from public.community_invoice_items prior where prior.deposit_item_id=i.deposit_item_id and prior.tenant_id=public.app_current_tenant_id());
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
  select * into v_invoice from public.community_invoices where invoice_id=p_invoice_id and tenant_id=public.app_current_tenant_id() for update;
  if not found or v_invoice.status='VOID' then raise exception 'Invoice tidak ditemukan atau sudah dibatalkan.'; end if;
  if p_amount is null or p_amount<=0 or length(trim(coalesce(p_payer_name,'')))=0 then raise exception 'Nominal dan nama pembayar wajib valid.'; end if;
  select coalesce(sum(amount),0) into v_paid from public.community_invoice_payments where invoice_id=p_invoice_id and tenant_id=public.app_current_tenant_id();
  if v_paid+p_amount>v_invoice.total_amount then raise exception 'Pembayaran melebihi sisa tagihan.'; end if;
  insert into public.community_invoice_payments(invoice_id,payment_date,payer_name,amount,method,note)
  values(p_invoice_id,coalesce(p_payment_date,current_date),trim(p_payer_name),p_amount,coalesce(nullif(trim(p_method),''),'TRANSFER'),p_note)
  returning payment_id into v_payment_id;
  update public.community_invoices set status=case when v_paid+p_amount=v_invoice.total_amount then 'PAID' else 'PARTIAL' end
  where invoice_id=p_invoice_id and tenant_id=public.app_current_tenant_id();
  return v_payment_id;
end $payment$;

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
  select * into v_existing from public.community_piecework_completions where request_key=p_request_key and tenant_id=public.app_current_tenant_id();
  if found then
    if v_existing.assignment_id<>p_assignment_id or v_existing.qty_completed<>p_quantity or v_existing.completed_at::date<>p_completed_date then
      raise exception 'Kunci permintaan sudah dipakai untuk data hasil produksi yang berbeda.';
    end if;
    return v_existing.completion_id;
  end if;
  select * into v_assignment from public.community_batch_worker_assignments
  where assignment_id=p_assignment_id and tenant_id=public.app_current_tenant_id() for update;
  if not found then raise exception 'Penugasan pekerja tidak ditemukan.'; end if;
  if exists (
    select 1
    from public.community_batch_allocations a
    join public.community_production_batches b on b.batch_id=a.batch_id
    where a.allocation_id=v_assignment.allocation_id and a.tenant_id=public.app_current_tenant_id() and b.tenant_id=public.app_current_tenant_id() and b.status='CANCELLED'
  ) then
    raise exception 'Batch sudah dibatalkan; hasil produksi baru tidak dapat dicatat.';
  end if;
  select coalesce(sum(qty_completed),0)::integer into v_done
  from public.community_piecework_completions where assignment_id=p_assignment_id and tenant_id=public.app_current_tenant_id();
  if v_done+p_quantity>v_assignment.assigned_qty then
    raise exception 'Hasil selesai % pcs melebihi sisa penugasan % pcs.',v_done+p_quantity,v_assignment.assigned_qty;
  end if;
  select count(*) into v_period_count from public.payroll_periods
  where upper(status)='OPEN' and p_completed_date between start_date and end_date and tenant_id=public.app_current_tenant_id();
  if v_period_count<>1 then raise exception 'Tanggal selesai harus berada pada tepat satu periode gaji terbuka (ditemukan %).',v_period_count; end if;
  select period_id into v_period_id from public.payroll_periods
  where upper(status)='OPEN' and p_completed_date between start_date and end_date and tenant_id=public.app_current_tenant_id() limit 1;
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
  where b.batch_id=(select a.batch_id from public.community_batch_allocations a where a.allocation_id=v_assignment.allocation_id and a.tenant_id=public.app_current_tenant_id())
    and b.tenant_id=public.app_current_tenant_id()
    and not exists(
      select 1
      from public.community_batch_allocations a2
      join public.community_deposit_items i2 on i2.deposit_item_id=a2.deposit_item_id and i2.tenant_id=public.app_current_tenant_id()
      cross join lateral unnest(
        case when i2.application_type='Sablon Plastisol' then array['Jahit','Sablon']::text[]
             else array['Jahit']::text[] end
      ) required_division(division)
      where a2.batch_id=b.batch_id and a2.tenant_id=public.app_current_tenant_id()
        and (
          coalesce((select sum(wa2.assigned_qty) from public.community_batch_worker_assignments wa2
                    where wa2.allocation_id=a2.allocation_id and wa2.division=required_division.division and wa2.tenant_id=public.app_current_tenant_id()),0)<>a2.quantity
          or exists(
            select 1 from public.community_batch_worker_assignments wa2
            where wa2.allocation_id=a2.allocation_id and wa2.division=required_division.division and wa2.tenant_id=public.app_current_tenant_id()
              and (select coalesce(sum(pc.qty_completed),0) from public.community_piecework_completions pc
                   where pc.assignment_id=wa2.assignment_id and pc.tenant_id=public.app_current_tenant_id())<wa2.assigned_qty
          )
        )
    );
  return v_completion_id;
end $$;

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
  select * into v_period from public.payroll_periods where period_id=p_period_id and tenant_id=public.app_current_tenant_id() for update;
  if not found then raise exception 'Periode payroll tidak ditemukan.'; end if;
  if upper(v_period.status)<>'OPEN' then raise exception 'Periode payroll sudah ditutup.'; end if;

  for v_emp in
    select e.employee_id,e.name,coalesce(s.qty,0)::bigint as source_qty,
      coalesce(s.gross_amount,0)::numeric(14,2) as source_gross
    from public.employees e
    left join (
      select src.employee_id,sum(src.qty)::bigint as qty,sum(src.amount)::numeric(14,2) as gross_amount
      from public.v_onpoint_piecework_payroll_sources src
      join public.community_piecework_completions pc on pc.completion_id=src.completion_id::uuid and pc.tenant_id=public.app_current_tenant_id()
      where src.period_id=p_period_id and src.division='Sablon' and src.source_type='COMMUNITY_ORDER'
      group by src.employee_id
    ) s on s.employee_id=e.employee_id
    where e.division='Sablon' and e.tenant_id=public.app_current_tenant_id()
      and (s.employee_id is not null or exists(
        select 1 from public.community_payroll_sync_snapshots ss
        where ss.period_id=p_period_id and ss.employee_id=e.employee_id and ss.division='Sablon' and ss.tenant_id=public.app_current_tenant_id()
      ))
  loop
    select * into v_item from public.payroll_items
    where period_id=p_period_id and employee_id=v_emp.employee_id and tenant_id=public.app_current_tenant_id()
    for update;
    select * into v_previous from public.community_payroll_sync_snapshots
    where period_id=p_period_id and employee_id=v_emp.employee_id and division='Sablon' and tenant_id=public.app_current_tenant_id()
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
    from public.payroll_payments where payroll_item_id=v_item_id and tenant_id=public.app_current_tenant_id();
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
revoke all on function public.community_assign_worker(uuid,text,text,integer,text) from public;
grant execute on function public.community_assign_worker(uuid,text,text,integer,text) to authenticated;
revoke all on function public.community_create_invoice(uuid,uuid) from public;
grant execute on function public.community_create_invoice(uuid,uuid) to authenticated;
revoke all on function public.community_record_invoice_payment(uuid,date,text,numeric,text,text) from public;
grant execute on function public.community_record_invoice_payment(uuid,date,text,numeric,text,text) to authenticated;
revoke all on function public.community_report_completion(uuid,integer,date,uuid,text) from public;
grant execute on function public.community_report_completion(uuid,integer,date,uuid,text) to authenticated;
revoke all on function public.community_sync_sablon_payroll(text) from public;
grant execute on function public.community_sync_sablon_payroll(text) to authenticated;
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
-- Replace SECURITY DEFINER views with tenant-filtered SECURITY DEFINER table functions
-- behind SECURITY INVOKER views. The functions expose only the fields their role may see.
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

create or replace function public.community_get_batch_work_detail()
returns table(
  project_id uuid,batch_id uuid,batch_code text,batch_date date,allocation_id uuid,
  deposit_item_id uuid,product_name text,fabric_name text,size_label text,application_type text,
  assignment_id uuid,employee_id text,employee_name text,division text,assigned_qty integer,
  completed_qty bigint,remaining_qty bigint,last_completed_at timestamptz
)
language sql stable security definer
set search_path=public,pg_temp
as $fn$
  select
    p.project_id,b.batch_id,b.batch_code,b.batch_date,a.allocation_id,
    i.deposit_item_id,i.product_name,i.fabric_name,i.size_label,i.application_type,
    wa.assignment_id,wa.employee_id,e.name as employee_name,wa.division,wa.assigned_qty,
    coalesce(sum(pc.qty_completed),0)::bigint as completed_qty,
    greatest(0::bigint,wa.assigned_qty-coalesce(sum(pc.qty_completed),0)::bigint) as remaining_qty,
    max(pc.completed_at) as last_completed_at
  from public.community_batch_worker_assignments wa
  join public.community_batch_allocations a on a.allocation_id=wa.allocation_id
  join public.community_production_batches b on b.batch_id=a.batch_id
  join public.community_projects p on p.project_id=b.project_id
  join public.community_deposit_items i on i.deposit_item_id=a.deposit_item_id
  join public.employees e on e.employee_id=wa.employee_id
  left join public.community_piecework_completions pc on pc.assignment_id=wa.assignment_id
  where public.community_current_role() in ('owner','cs','produksi')
    and p.tenant_id=public.app_current_tenant_id()
    and wa.tenant_id=public.app_current_tenant_id()
    and a.tenant_id=public.app_current_tenant_id()
    and b.tenant_id=public.app_current_tenant_id()
    and i.tenant_id=public.app_current_tenant_id()
    and e.tenant_id=public.app_current_tenant_id()
    and (pc.tenant_id is null or pc.tenant_id=public.app_current_tenant_id())
  group by p.project_id,b.batch_id,b.batch_code,b.batch_date,a.allocation_id,
    i.deposit_item_id,i.product_name,i.fabric_name,i.size_label,i.application_type,
    wa.assignment_id,wa.employee_id,e.name,wa.division,wa.assigned_qty;
$fn$;
revoke all on function public.community_get_batch_work_detail() from public,anon;
grant execute on function public.community_get_batch_work_detail() to authenticated;
create or replace view public.v_community_batch_work_detail
with (security_invoker=true) as
select * from public.community_get_batch_work_detail();
grant select on public.v_community_batch_work_detail to authenticated;

create or replace function public.community_get_piecework_payroll_detail()
returns table(
  completion_id uuid,request_key uuid,period_id text,employee_id text,employee_name text,
  division text,application_type text,qty integer,rate_per_piece numeric(14,2),amount numeric(14,2),
  completed_at timestamptz,note text,project_id uuid,project_code text,project_name text,
  batch_id uuid,batch_code text,deposit_id uuid,deposit_code text,deposit_item_id uuid,
  product_name text,fabric_name text,size_label text
)
language sql stable security definer
set search_path=public,pg_temp
as $fn$
  select
    pc.completion_id,pc.request_key,pc.period_id,pc.employee_id,e.name as employee_name,
    pc.division,pc.application_type,pc.qty_completed as qty,pc.rate_per_piece,pc.amount,
    pc.completed_at,pc.note,p.project_id,p.project_code,p.project_name,b.batch_id,
    b.batch_code,d.deposit_id,d.deposit_code,i.deposit_item_id,i.product_name,
    i.fabric_name,i.size_label
  from public.community_piecework_completions pc
  join public.community_batch_worker_assignments wa on wa.assignment_id=pc.assignment_id
  join public.community_batch_allocations a on a.allocation_id=wa.allocation_id
  join public.community_production_batches b on b.batch_id=a.batch_id
  join public.community_projects p on p.project_id=b.project_id
  join public.community_deposit_items i on i.deposit_item_id=a.deposit_item_id
  join public.community_deposits d on d.deposit_id=i.deposit_id
  join public.employees e on e.employee_id=pc.employee_id
  where public.community_current_role()='owner'
    and pc.tenant_id=public.app_current_tenant_id()
    and wa.tenant_id=public.app_current_tenant_id()
    and a.tenant_id=public.app_current_tenant_id()
    and b.tenant_id=public.app_current_tenant_id()
    and p.tenant_id=public.app_current_tenant_id()
    and i.tenant_id=public.app_current_tenant_id()
    and d.tenant_id=public.app_current_tenant_id()
    and e.tenant_id=public.app_current_tenant_id();
$fn$;
revoke all on function public.community_get_piecework_payroll_detail() from public,anon;
grant execute on function public.community_get_piecework_payroll_detail() to authenticated;
create or replace view public.v_community_piecework_payroll_detail
with (security_invoker=true) as
select
  completion_id,request_key,period_id,employee_id,employee_name,division,application_type,qty,
  rate_per_piece::numeric(14,2) as rate_per_piece,amount::numeric(14,2) as amount,
  completed_at,note,project_id,project_code,project_name,batch_id,batch_code,
  deposit_id,deposit_code,deposit_item_id,product_name,fabric_name,size_label
from public.community_get_piecework_payroll_detail();
grant select on public.v_community_piecework_payroll_detail to authenticated;

-- Trigger-only SECURITY DEFINER functions must never be callable through PostgREST.
revoke all on function public.community_validate_batch_allocation() from public,anon,authenticated;
revoke all on function public.create_project_order_payroll_source_after_completion() from public,anon,authenticated;
revoke all on function public.guard_project_sewing_completion_qty() from public,anon,authenticated;

-- RPCs are signed-in only. Keep authenticated execution and remove anonymous access.
revoke all on function public.community_current_role() from public,anon;
grant execute on function public.community_current_role() to authenticated;
revoke all on function public.onpoint_project_current_role() from public,anon;
grant execute on function public.onpoint_project_current_role() to authenticated;
revoke all on function public.onpoint_piecework_current_role() from public,anon;
grant execute on function public.onpoint_piecework_current_role() to authenticated;
revoke all on function public.community_assign_worker(uuid,text,text,integer,text) from public,anon;
grant execute on function public.community_assign_worker(uuid,text,text,integer,text) to authenticated;
revoke all on function public.community_create_invoice(uuid,uuid) from public,anon;
grant execute on function public.community_create_invoice(uuid,uuid) to authenticated;
revoke all on function public.community_record_invoice_payment(uuid,date,text,numeric,text,text) from public,anon;
grant execute on function public.community_record_invoice_payment(uuid,date,text,numeric,text,text) to authenticated;
revoke all on function public.community_report_completion(uuid,integer,date,uuid,text) from public,anon;
grant execute on function public.community_report_completion(uuid,integer,date,uuid,text) to authenticated;
revoke all on function public.community_sync_sablon_payroll(text) from public,anon;
grant execute on function public.community_sync_sablon_payroll(text) to authenticated;
commit;
