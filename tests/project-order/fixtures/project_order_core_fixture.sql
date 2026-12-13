-- Isolated CI fixture only. Never pointed at Supabase or production.
create schema if not exists auth;
do $auth_users_fixture$ begin
  if not exists (
    select 1 from pg_class c join pg_namespace n on n.oid=c.relnamespace
    where n.nspname='auth' and c.relname='users' and c.relkind='r'
  ) then
    execute 'create table auth.users (id uuid primary key, aud text, role text)';
  end if;
end $auth_users_fixture$;
-- The plain-Postgres CI creates a minimal auth.uid(); local Supabase already
-- provides the real function. Never replace Supabase's implementation.
do $fixture$ begin
  if to_regprocedure('auth.uid()') is null then
    execute $fn$
      create function auth.uid() returns uuid
      language sql stable as $body$
        select coalesce(
          nullif(current_setting('request.jwt.claim.sub', true), ''),
          nullif(current_setting('request.jwt.claims', true)::jsonb ->> 'sub', '')
        )::uuid
      $body$
    $fn$;
  end if;
end $fixture$;
do $$ begin
  if not exists (select 1 from pg_roles where rolname='authenticated') then create role authenticated nologin; end if;
  if not exists (select 1 from pg_roles where rolname='anon') then create role anon nologin; end if;
end $$;
grant usage on schema auth to authenticated,anon;
grant execute on function auth.uid() to authenticated,anon;

create table public.tenants (
  tenant_id uuid primary key,
  business_name text not null,
  slug text unique,
  status text not null default 'active'
);
insert into public.tenants(tenant_id,business_name,slug,status)
values ('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa','ONPOINT CI','onpoint-ci','active');

create table public.users (
  auth_user_id uuid primary key,
  role text not null,
  active boolean default true,
  tenant_id uuid not null default 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa' references public.tenants(tenant_id)
);
create or replace function public.app_current_tenant_id()
returns uuid language sql stable security definer
set search_path=public,auth,pg_temp as $tenantfn$
  select tenant_id from public.users where auth_user_id=auth.uid() and active=true limit 1;
$tenantfn$;
create or replace function public.enforce_row_tenant_id()
returns trigger language plpgsql
set search_path=public,auth,pg_temp as $tenantfn$
declare v_current_tenant uuid; v_jwt_role text;
begin
  v_jwt_role:=current_setting('request.jwt.claim.role',true);
  v_current_tenant:=public.app_current_tenant_id();
  if tg_op='INSERT' then
    if v_jwt_role='service_role' then
      if new.tenant_id is null then raise exception 'Service role wajib menentukan tenant_id.'; end if;
      return new;
    end if;
    if v_current_tenant is null then raise exception 'Akun aktif dengan tenant diperlukan.'; end if;
    if new.tenant_id is null then new.tenant_id:=v_current_tenant;
    elsif new.tenant_id<>v_current_tenant then raise exception 'Tidak diizinkan membuat data untuk tenant lain.'; end if;
    return new;
  elsif tg_op='UPDATE' then
    if new.tenant_id is distinct from old.tenant_id then raise exception 'tenant_id tidak boleh diubah.'; end if;
    if v_current_tenant is null or old.tenant_id is distinct from v_current_tenant then
      raise exception 'Tidak diizinkan mengubah data tenant lain.';
    end if;
    return new;
  end if;
  return new;
end $tenantfn$;
create table public.orders (order_id text primary key, tenant_id uuid not null default 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa' references public.tenants(tenant_id));
grant select,insert,update,delete on public.orders to authenticated;
create table public.employees (
  employee_id text primary key,
  name text not null,
  division text not null,
  active boolean not null default true,
  rate_per_piece numeric(14,2) not null default 0,
  tenant_id uuid not null default 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa' references public.tenants(tenant_id)
);
create table public.payroll_periods (
  period_id text primary key,
  status text not null,
  start_date date not null,
  end_date date not null,
  tenant_id uuid not null default 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa' references public.tenants(tenant_id)
);
create table public.payroll_items (
  payroll_item_id text primary key,
  period_id text not null references public.payroll_periods(period_id),
  employee_id text not null references public.employees(employee_id),
  employee_name text not null,
  division text not null,
  qty integer not null default 0,
  rate numeric(14,2) not null default 0,
  gross_amount numeric(14,2) not null default 0,
  paid_amount numeric(14,2) not null default 0,
  remaining_amount numeric(14,2) not null default 0,
  status text not null default 'BELUM DIBAYAR',
  notes text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique(period_id,employee_id),
  tenant_id uuid not null default 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa' references public.tenants(tenant_id)
);

-- Existing payroll payments table required by deployment preflight; fixture only.
create table public.payroll_payments (
  payment_id text primary key,
  payroll_item_id text not null references public.payroll_items(payroll_item_id),
  amount numeric(14,2) not null default 0,
  tenant_id uuid not null default 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa' references public.tenants(tenant_id)
);
grant select,insert,update,delete on public.payroll_items,public.payroll_payments to authenticated;

-- Existing customer master required by Community Order fixture.
create table if not exists public.customers (
  customer_id text primary key,
  name text not null,
  phone text,
  address text,
  notes text,
  created_at timestamptz default now(),
  updated_at timestamptz default now(),
  tenant_id uuid not null default 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa' references public.tenants(tenant_id)
);


grant select,insert,update,delete on public.customers to authenticated;

-- Existing payments master required by atomic Project Order RPC; fixture only.
create table public.payments (
  payment_id text primary key,
  order_id text not null references public.orders(order_id) on delete cascade,
  date date not null,
  amount numeric(14,2) not null default 0,
  method text,
  note text,
  payer_name text,
  payment_type text,
  created_by text,
  created_at timestamptz not null default now(),
  tenant_id uuid not null default 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa' references public.tenants(tenant_id)
);
grant select,insert,update,delete on public.payments to authenticated;

-- Existing audit trail table required by the core role-hardening migration.
create table public.audit_log (
  audit_id bigint generated always as identity primary key,
  event_type text,
  details jsonb,
  created_at timestamptz not null default now(),
  tenant_id uuid not null default 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa' references public.tenants(tenant_id)
);

-- Core operational fixture tables used by the tenant-hardening migration.
create table public.order_items (
  item_id text primary key, order_id text not null references public.orders(order_id),
  tenant_id uuid not null default 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa' references public.tenants(tenant_id)
);
create table public.expenses (
  expense_id text primary key, tenant_id uuid not null default 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa' references public.tenants(tenant_id)
);
create table public.stock (
  stock_id text primary key, tenant_id uuid not null default 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa' references public.tenants(tenant_id)
);
create table public.defects (
  defect_id text primary key, tenant_id uuid not null default 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa' references public.tenants(tenant_id)
);
create table public.notifications (
  notification_id text primary key,
  recipient_role text not null default 'owner',
  tenant_id uuid not null default 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa' references public.tenants(tenant_id)
);
create table public.settings (
  key text primary key, value text, tenant_id uuid not null default 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa' references public.tenants(tenant_id)
);
grant select,insert,update,delete on public.order_items,public.expenses,public.stock,public.defects,public.notifications,public.settings to authenticated;
