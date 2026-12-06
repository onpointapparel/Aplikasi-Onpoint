-- Isolated CI fixture only. Never pointed at Supabase or production.
create schema if not exists auth;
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
create table public.users (
  auth_user_id uuid primary key,
  role text not null,
  active boolean default true
);
create table public.orders (order_id text primary key);
create table public.employees (
  employee_id text primary key,
  name text not null,
  division text not null,
  active boolean not null default true
);
create table public.payroll_periods (
  period_id text primary key,
  status text not null,
  start_date date not null,
  end_date date not null
);
create table public.payroll_items (
  payroll_item_id text primary key
);

-- Existing payroll payments table required by deployment preflight; fixture only.
create table public.payroll_payments (payment_id text primary key);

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
