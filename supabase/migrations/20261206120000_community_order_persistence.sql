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
-- A source deposit item can be invoiced only once, while later deposits may receive later invoices.
create unique index if not exists uq_community_invoice_item_source
  on public.community_invoice_items(deposit_item_id);
create unique index if not exists uq_community_invoice_deposit_scope
  on public.community_invoices(deposit_id) where billing_scope='DEPOSIT';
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

commit;
