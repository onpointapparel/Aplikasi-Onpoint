-- Tenant hardening for Project Order and its regular piecework bridge.
-- Requires the Project Order base migration and the existing KMS tenant helpers.
begin;

do $$
declare r record; v_has_null boolean;
begin
  if to_regclass('public.tenants') is null
     or to_regclass('public.users') is null
     or to_regprocedure('public.app_current_tenant_id()') is null
     or to_regprocedure('public.enforce_row_tenant_id()') is null then
    raise exception 'TENANT PREFLIGHT: KMS tenant helpers and public.tenants are required.';
  end if;

  for r in
    select unnest(array[
      'project_order_products','project_order_product_sizes','project_order_production_logs',
      'sewing_rate_catalog','project_order_sewing_components','project_order_sewing_component_sizes',
      'project_order_sewing_assignments','project_order_sewing_completions','project_order_payroll_sources',
      'production_piecework_rates','production_piecework_completions'
    ]) as table_name
  loop
    execute format('alter table public.%I add column if not exists tenant_id uuid',r.table_name);
    execute format('alter table public.%I alter column tenant_id set default public.app_current_tenant_id()',r.table_name);
    if exists (select 1 from pg_attribute where attrelid=format('public.%I',r.table_name)::regclass and attname='tenant_id' and not attisdropped) then
      execute format('select exists(select 1 from public.%I where tenant_id is null)',r.table_name) into v_has_null;
    if v_has_null then raise exception 'TENANT PREFLIGHT: table % contains rows without tenant_id; map them explicitly before applying.',r.table_name; end if;
    end if;
    if not exists (
      select 1 from pg_constraint
      where conrelid = format('public.%I',r.table_name)::regclass
        and conname = r.table_name || '_tenant_id_fkey'
    ) then
      execute format('alter table public.%I add constraint %I foreign key (tenant_id) references public.tenants(tenant_id) on delete restrict',r.table_name,r.table_name || '_tenant_id_fkey');
    end if;
    execute format('alter table public.%I alter column tenant_id set not null',r.table_name);
  end loop;
end $$;

-- Existing core tables must receive tenant_id from the authenticated profile
-- when Project Order atomically creates/updates the parent order, DP payment,
-- and customer. This trigger never permits changing an existing row's tenant.
do $$
declare t text;
begin
  foreach t in array array['orders','payments','customers'] loop
    execute format('drop trigger if exists trg_enforce_tenant_id on public.%I',t);
    execute format('create trigger trg_enforce_tenant_id before insert or update on public.%I for each row execute function public.enforce_row_tenant_id()',t);
  end loop;
end $$;

-- The same trusted tenant enforcement applies to every Project Order table.
do $$
declare t text;
begin
  foreach t in array array[
    'project_order_products','project_order_product_sizes','project_order_production_logs',
    'sewing_rate_catalog','project_order_sewing_components','project_order_sewing_component_sizes',
    'project_order_sewing_assignments','project_order_sewing_completions','project_order_payroll_sources',
    'production_piecework_rates','production_piecework_completions'
  ] loop
    execute format('drop trigger if exists trg_enforce_tenant_id on public.%I',t);
    execute format('create trigger trg_enforce_tenant_id before insert or update on public.%I for each row execute function public.enforce_row_tenant_id()',t);
  end loop;
end $$;

-- Validate every cross-table reference against the active tenant, including
-- references made by SECURITY DEFINER payroll triggers.
create or replace function public.onpoint_assert_project_tenant_relations()
returns trigger
language plpgsql
security invoker
set search_path = public, pg_temp
as $$
declare v_parent_tenant uuid;
begin
  if tg_table_name = 'project_order_products' then
    select tenant_id into v_parent_tenant from public.orders where order_id=new.order_id;
  elsif tg_table_name in ('project_order_product_sizes','project_order_production_logs','project_order_sewing_components') then
    select tenant_id into v_parent_tenant from public.project_order_products where product_id=new.product_id;
    if tg_table_name='project_order_sewing_components' then
      if new.rate_id is not null then
        if v_parent_tenant is distinct from new.tenant_id then raise exception 'Tenant produk jahit tidak sesuai.'; end if;
        select tenant_id into v_parent_tenant from public.sewing_rate_catalog where rate_id=new.rate_id;
      end if;
    end if;
  elsif tg_table_name = 'project_order_sewing_component_sizes' then
    select tenant_id into v_parent_tenant from public.project_order_sewing_components where component_id=new.component_id;
  elsif tg_table_name = 'project_order_sewing_assignments' then
    select tenant_id into v_parent_tenant from public.project_order_sewing_components where component_id=new.component_id;
    if v_parent_tenant is distinct from new.tenant_id then raise exception 'Tenant komponen jahit tidak sesuai.'; end if;
    select tenant_id into v_parent_tenant from public.employees where employee_id=new.employee_id;
  elsif tg_table_name = 'project_order_sewing_completions' then
    select tenant_id into v_parent_tenant from public.project_order_sewing_assignments where assignment_id=new.assignment_id;
  elsif tg_table_name = 'project_order_payroll_sources' then
    select tenant_id into v_parent_tenant from public.project_order_sewing_completions where completion_id=new.completion_id;
    if v_parent_tenant is distinct from new.tenant_id then raise exception 'Tenant penyelesaian jahit tidak sesuai.'; end if;
    select tenant_id into v_parent_tenant from public.payroll_periods where period_id=new.period_id;
    if v_parent_tenant is distinct from new.tenant_id then raise exception 'Tenant periode payroll tidak sesuai.'; end if;
    select tenant_id into v_parent_tenant from public.employees where employee_id=new.employee_id;
  elsif tg_table_name = 'production_piecework_completions' then
    select tenant_id into v_parent_tenant from public.orders where order_id=new.order_id;
    if v_parent_tenant is distinct from new.tenant_id then raise exception 'Tenant order tidak sesuai.'; end if;
    select tenant_id into v_parent_tenant from public.employees where employee_id=new.employee_id;
    if v_parent_tenant is distinct from new.tenant_id then raise exception 'Tenant karyawan tidak sesuai.'; end if;
    select tenant_id into v_parent_tenant from public.payroll_periods where period_id=new.period_id;
  end if;

  if v_parent_tenant is null or v_parent_tenant is distinct from new.tenant_id then
    raise exception 'Relasi data tidak ditemukan atau berasal dari tenant lain.';
  end if;
  return new;
end;
$$;

do $$
declare t text;
begin
  foreach t in array array[
    'project_order_products','project_order_product_sizes','project_order_production_logs',
    'project_order_sewing_components','project_order_sewing_component_sizes',
    'project_order_sewing_assignments','project_order_sewing_completions',
    'project_order_payroll_sources','production_piecework_completions'
  ] loop
    execute format('drop trigger if exists trg_project_tenant_relations on public.%I',t);
    execute format('create trigger trg_project_tenant_relations before insert or update on public.%I for each row execute function public.onpoint_assert_project_tenant_relations()',t);
  end loop;
end $$;

-- Normalize role helpers and expose the tenant-scoped employee selector.
create or replace function public.onpoint_project_current_role()
returns text language sql stable security definer
set search_path = public, auth, pg_temp
as $$
  select lower(u.role) from public.users u
  where u.auth_user_id=auth.uid() and u.active=true
  limit 1;
$$;
revoke all on function public.onpoint_project_current_role() from public;
grant execute on function public.onpoint_project_current_role() to authenticated;

create or replace function public.onpoint_piecework_current_role()
returns text language sql stable security definer
set search_path = public, auth, pg_temp
as $$
  select lower(u.role) from public.users u
  where u.auth_user_id=auth.uid() and u.active=true
  limit 1;
$$;
revoke all on function public.onpoint_piecework_current_role() from public;
grant execute on function public.onpoint_piecework_current_role() to authenticated;

create or replace view public.v_project_sewing_active_employees
with (security_invoker=false) as
select employee_id,name,division,active
from public.employees
where active=true and tenant_id=public.app_current_tenant_id()
  and public.onpoint_project_current_role() in ('owner','cs','produksi');

-- Tenant isolation is restrictive so existing role policies cannot widen access.
alter table public.orders enable row level security;
alter table public.customers enable row level security;
alter table public.payments enable row level security;

drop policy if exists orders_tenant_isolation on public.orders;
create policy orders_tenant_isolation on public.orders as restrictive
for all to authenticated
using (tenant_id=public.app_current_tenant_id())
with check (tenant_id=public.app_current_tenant_id());
drop policy if exists customers_tenant_isolation on public.customers;
create policy customers_tenant_isolation on public.customers as restrictive
for all to authenticated
using (tenant_id=public.app_current_tenant_id())
with check (tenant_id=public.app_current_tenant_id());
drop policy if exists payments_tenant_isolation on public.payments;
create policy payments_tenant_isolation on public.payments as restrictive
for all to authenticated
using (tenant_id=public.app_current_tenant_id())
with check (tenant_id=public.app_current_tenant_id());

-- Rebuild Project Order RLS with tenant boundary plus role permissions.
do $$
declare t text; p record;
begin
  foreach t in array array[
    'project_order_products','project_order_product_sizes','project_order_production_logs',
    'sewing_rate_catalog','project_order_sewing_components','project_order_sewing_component_sizes',
    'project_order_sewing_assignments','project_order_sewing_completions','project_order_payroll_sources',
    'production_piecework_rates','production_piecework_completions'
  ] loop
    for p in select policyname from pg_policies where schemaname='public' and tablename=t loop
      execute format('drop policy %I on public.%I',p.policyname,t);
    end loop;
  end loop;
end $$;

create policy project_products_read on public.project_order_products
for select to authenticated using (tenant_id=public.app_current_tenant_id() and public.onpoint_project_current_role() in ('owner','cs','produksi'));
create policy project_products_manage on public.project_order_products
for all to authenticated using (tenant_id=public.app_current_tenant_id() and public.onpoint_project_current_role() in ('owner','cs'))
with check (tenant_id=public.app_current_tenant_id() and public.onpoint_project_current_role() in ('owner','cs'));

create policy project_sizes_read on public.project_order_product_sizes
for select to authenticated using (tenant_id=public.app_current_tenant_id() and public.onpoint_project_current_role() in ('owner','cs','produksi'));
create policy project_sizes_manage on public.project_order_product_sizes
for all to authenticated using (tenant_id=public.app_current_tenant_id() and public.onpoint_project_current_role() in ('owner','cs'))
with check (tenant_id=public.app_current_tenant_id() and public.onpoint_project_current_role() in ('owner','cs'));

create policy project_logs_read on public.project_order_production_logs
for select to authenticated using (tenant_id=public.app_current_tenant_id() and public.onpoint_project_current_role() in ('owner','cs','produksi'));
create policy project_logs_insert on public.project_order_production_logs
for insert to authenticated with check (tenant_id=public.app_current_tenant_id() and public.onpoint_project_current_role() in ('owner','cs','produksi'));

create policy sewing_rates_read on public.sewing_rate_catalog
for select to authenticated using (tenant_id=public.app_current_tenant_id() and public.onpoint_project_current_role() in ('owner','cs','produksi'));
create policy sewing_rates_owner_manage on public.sewing_rate_catalog
for all to authenticated using (tenant_id=public.app_current_tenant_id() and public.onpoint_project_current_role()='owner')
with check (tenant_id=public.app_current_tenant_id() and public.onpoint_project_current_role()='owner');

create policy sewing_components_read on public.project_order_sewing_components
for select to authenticated using (tenant_id=public.app_current_tenant_id() and public.onpoint_project_current_role() in ('owner','cs','produksi'));
create policy sewing_components_manage on public.project_order_sewing_components
for all to authenticated using (tenant_id=public.app_current_tenant_id() and public.onpoint_project_current_role() in ('owner','cs'))
with check (tenant_id=public.app_current_tenant_id() and public.onpoint_project_current_role() in ('owner','cs'));

create policy sewing_component_sizes_read on public.project_order_sewing_component_sizes
for select to authenticated using (tenant_id=public.app_current_tenant_id() and public.onpoint_project_current_role() in ('owner','cs','produksi'));
create policy sewing_component_sizes_manage on public.project_order_sewing_component_sizes
for all to authenticated using (tenant_id=public.app_current_tenant_id() and public.onpoint_project_current_role() in ('owner','cs'))
with check (tenant_id=public.app_current_tenant_id() and public.onpoint_project_current_role() in ('owner','cs'));

create policy sewing_assignments_read on public.project_order_sewing_assignments
for select to authenticated using (tenant_id=public.app_current_tenant_id() and public.onpoint_project_current_role() in ('owner','cs','produksi'));
create policy sewing_assignments_manage on public.project_order_sewing_assignments
for all to authenticated using (tenant_id=public.app_current_tenant_id() and public.onpoint_project_current_role() in ('owner','cs'))
with check (tenant_id=public.app_current_tenant_id() and public.onpoint_project_current_role() in ('owner','cs'));

create policy sewing_completions_read on public.project_order_sewing_completions
for select to authenticated using (tenant_id=public.app_current_tenant_id() and public.onpoint_project_current_role() in ('owner','cs','produksi'));
create policy sewing_completions_report on public.project_order_sewing_completions
for insert to authenticated with check (tenant_id=public.app_current_tenant_id() and public.onpoint_project_current_role() in ('owner','produksi'));
create policy sewing_completions_owner_update on public.project_order_sewing_completions
for update to authenticated using (tenant_id=public.app_current_tenant_id() and public.onpoint_project_current_role()='owner')
with check (tenant_id=public.app_current_tenant_id() and public.onpoint_project_current_role()='owner');

create policy project_payroll_sources_owner_read on public.project_order_payroll_sources
for select to authenticated using (tenant_id=public.app_current_tenant_id() and public.onpoint_project_current_role()='owner');
create policy project_payroll_sources_owner_manage on public.project_order_payroll_sources
for all to authenticated using (tenant_id=public.app_current_tenant_id() and public.onpoint_project_current_role()='owner')
with check (tenant_id=public.app_current_tenant_id() and public.onpoint_project_current_role()='owner');

create policy piecework_rates_read on public.production_piecework_rates
for select to authenticated using (tenant_id=public.app_current_tenant_id() and public.onpoint_piecework_current_role() in ('owner','cs','produksi'));
create policy piecework_rates_owner_manage on public.production_piecework_rates
for all to authenticated using (tenant_id=public.app_current_tenant_id() and public.onpoint_piecework_current_role()='owner')
with check (tenant_id=public.app_current_tenant_id() and public.onpoint_piecework_current_role()='owner');

create policy piecework_completions_read on public.production_piecework_completions
for select to authenticated using (tenant_id=public.app_current_tenant_id() and public.onpoint_piecework_current_role() in ('owner','produksi'));
create policy piecework_completions_report on public.production_piecework_completions
for insert to authenticated with check (tenant_id=public.app_current_tenant_id() and public.onpoint_piecework_current_role() in ('owner','produksi'));

grant select,insert,update,delete on
  public.project_order_products,public.project_order_product_sizes,
  public.project_order_production_logs,public.sewing_rate_catalog,
  public.project_order_sewing_components,public.project_order_sewing_component_sizes,
  public.project_order_sewing_assignments,public.project_order_sewing_completions,
  public.project_order_payroll_sources,public.production_piecework_rates,
  public.production_piecework_completions to authenticated;
grant select on public.v_project_sewing_active_employees to authenticated;

commit;
