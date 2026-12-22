-- Adopt legacy ONPOINT data into tenant isolation while preserving existing tenant mappings.
-- Safe for both a legacy single-tenant production schema and an already tenant-aware staging schema.

begin;

create table if not exists public.tenants (
  tenant_id uuid primary key default gen_random_uuid(),
  business_name text not null,
  slug text not null unique,
  status text not null default 'active',
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

do $ensure_onpoint_tenant$
declare
  v_has_tenant_column boolean;
  v_has_mapped_users boolean := false;
begin
  select exists (
    select 1 from information_schema.columns
    where table_schema='public' and table_name='users' and column_name='tenant_id'
  ) into v_has_tenant_column;

  if v_has_tenant_column then
    execute 'select exists(select 1 from public.users where tenant_id is not null)' into v_has_mapped_users;
  end if;

  if not v_has_mapped_users then
    insert into public.tenants (business_name, slug, status)
    values ('ONPOINT APPAREL', 'onpoint-apparel', 'active')
    on conflict (slug) do nothing;
  end if;
end;
$ensure_onpoint_tenant$;

alter table public.users add column if not exists tenant_id uuid;

create or replace function public.app_current_tenant_id()
returns uuid
language sql
stable
security definer
set search_path = public, auth, pg_temp
as $tenant$
  select u.tenant_id
  from public.users u
  where u.auth_user_id = auth.uid()
    and u.active = true
  limit 1;
$tenant$;

create or replace function public.app_current_role()
returns text
language sql
stable
security definer
set search_path = public, auth, pg_temp
as $role$
  select lower(u.role)
  from public.users u
  where u.auth_user_id = auth.uid()
    and u.active = true
  limit 1;
$role$;

do $migration$
declare
  v_tenant uuid;
  r record;
begin
  select tenant_id into v_tenant
  from public.tenants
  where slug = 'onpoint-apparel';

  if v_tenant is null then
    select tenant_id into v_tenant
    from public.users
    where tenant_id is not null
    order by user_id
    limit 1;
  end if;

  if v_tenant is null then
    raise exception 'Tidak ada tenant untuk mengadopsi data lama.';
  end if;

  update public.users
  set tenant_id = v_tenant
  where tenant_id is null;

  for r in
    select table_name
    from information_schema.tables
    where table_schema = 'public'
      and table_type = 'BASE TABLE'
      and table_name <> 'tenants'
    order by table_name
  loop
    execute format('alter table public.%I add column if not exists tenant_id uuid', r.table_name);
    execute format('update public.%I set tenant_id = $1 where tenant_id is null', r.table_name)
      using v_tenant;
    execute format('alter table public.%I alter column tenant_id set default public.app_current_tenant_id()', r.table_name);
    execute format('alter table public.%I alter column tenant_id set not null', r.table_name);

    if not exists (
      select 1 from pg_constraint
      where conrelid = format('public.%I', r.table_name)::regclass
        and conname = 'tenant_id_fkey'
    ) then
      execute format(
        'alter table public.%I add constraint tenant_id_fkey foreign key (tenant_id) references public.tenants(tenant_id) on delete restrict',
        r.table_name
      );
    end if;

    execute format('create index if not exists tenant_scope_idx on public.%I (tenant_id)', r.table_name);
    execute format('alter table public.%I enable row level security', r.table_name);
    execute format('drop policy if exists tenant_isolation_guard on public.%I', r.table_name);
    execute format(
      'create policy tenant_isolation_guard on public.%I as restrictive for all to authenticated using (tenant_id = public.app_current_tenant_id()) with check (tenant_id = public.app_current_tenant_id())',
      r.table_name
    );
  end loop;
end;
$migration$;

revoke all on function public.app_current_tenant_id() from public, anon;
revoke all on function public.app_current_role() from public, anon;
grant execute on function public.app_current_tenant_id() to authenticated;
grant execute on function public.app_current_role() to authenticated;

commit;
