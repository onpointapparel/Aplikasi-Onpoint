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

create table public.users (
  auth_user_id uuid primary key,
  role text not null,
  active boolean default true
);
create table public.orders (order_id text primary key);
grant select,insert,update,delete on public.orders to authenticated;
create table public.employees (
  employee_id text primary key,
  name text not null,
  division text not null,
  active boolean not null default true,
  rate_per_piece numeric(14,2) not null default 0
);
create table public.payroll_periods (
  period_id text primary key,
  status text not null,
  start_date date not null,
  end_date date not null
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
  unique(period_id,employee_id)
);

-- Existing payroll payments table required by deployment preflight; fixture only.
create table public.payroll_payments (
  payment_id text primary key,
  payroll_item_id text not null references public.payroll_items(payroll_item_id),
  amount numeric(14,2) not null default 0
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
  updated_at timestamptz default now()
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
  created_at timestamptz not null default now()
);
grant select,insert,update,delete on public.payments to authenticated;

-- Audit log table used by legacy core role-access hardening.
create table public.audit_log (
  log_id text primary key,
  timestamp timestamptz default now(),
  role text,
  action text,
  entity text,
  entity_id text,
  detail text
);
grant select,insert,update,delete on public.audit_log to authenticated;

-- Core operational fixture tables used by the tenant-hardening migration.
create table public.order_items (
  item_id text primary key, order_id text not null references public.orders(order_id)
);
create table public.expenses (
  expense_id text primary key
);
create table public.stock (
  stock_id text primary key
);
create table public.defects (
  defect_id text primary key
);
create table public.notifications (
  notification_id text primary key,
  recipient_role text,
  type text,
  order_id text,
  customer text,
  message text,
  created_at timestamptz default now(),
  read_at timestamptz,
  created_by text
);
create table public.settings (
  key text primary key, value text
);
grant select,insert,update,delete on public.order_items,public.expenses,public.stock,public.defects,public.notifications,public.settings to authenticated;
