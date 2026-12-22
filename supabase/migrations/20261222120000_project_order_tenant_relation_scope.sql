-- Project Order tenant relation guards and HPP snapshot scoping.
-- Requires tenant foundation, Project Order schema/payroll, and atomic HPP migrations.

begin;

alter table public.project_order_product_hpp_snapshots
  add column if not exists tenant_id uuid;
update public.project_order_product_hpp_snapshots
set tenant_id = public.app_current_tenant_id()
where tenant_id is null;
alter table public.project_order_product_hpp_snapshots
  alter column tenant_id set default public.app_current_tenant_id(),
  alter column tenant_id set not null;

do $snapshot_tenant_fk$
begin
  if not exists(select 1 from pg_constraint where conname='tenant_id_fkey' and conrelid='public.project_order_product_hpp_snapshots'::regclass) then
    alter table public.project_order_product_hpp_snapshots
      add constraint tenant_id_fkey foreign key (tenant_id)
      references public.tenants(tenant_id) on delete restrict;
  end if;
end;
$snapshot_tenant_fk$;

create index if not exists tenant_scope_idx
  on public.project_order_product_hpp_snapshots(tenant_id);
alter table public.project_order_product_hpp_snapshots enable row level security;
drop policy if exists tenant_isolation_guard on public.project_order_product_hpp_snapshots;
create policy tenant_isolation_guard on public.project_order_product_hpp_snapshots
  as restrictive for all to authenticated
  using (tenant_id = public.app_current_tenant_id())
  with check (tenant_id = public.app_current_tenant_id());

create unique index if not exists project_order_products_tenant_product_key
  on public.project_order_products(tenant_id, product_id);
create unique index if not exists project_order_product_sizes_tenant_size_key
  on public.project_order_product_sizes(tenant_id, product_size_id);
create unique index if not exists project_order_sewing_components_tenant_component_key
  on public.project_order_sewing_components(tenant_id, component_id);
create unique index if not exists project_order_sewing_assignments_tenant_assignment_key
  on public.project_order_sewing_assignments(tenant_id, assignment_id);
create unique index if not exists project_order_sewing_completions_tenant_completion_key
  on public.project_order_sewing_completions(tenant_id, completion_id);
create unique index if not exists sewing_rate_catalog_tenant_rate_key
  on public.sewing_rate_catalog(tenant_id, rate_id);
create unique index if not exists employees_tenant_employee_key
  on public.employees(tenant_id, employee_id);
create unique index if not exists payroll_periods_tenant_period_key
  on public.payroll_periods(tenant_id, period_id);
create unique index if not exists payroll_items_tenant_item_key
  on public.payroll_items(tenant_id, payroll_item_id);
create unique index if not exists project_order_payroll_sources_tenant_source_key
  on public.project_order_payroll_sources(tenant_id, payroll_source_id);
create unique index if not exists project_order_payroll_sources_tenant_completion_key
  on public.project_order_payroll_sources(tenant_id, completion_id);

do $constraints$
begin
  if not exists(select 1 from pg_constraint where conname='project_order_products_tenant_order_fk' and conrelid='public.project_order_products'::regclass) then
    alter table public.project_order_products add constraint project_order_products_tenant_order_fk
      foreign key (tenant_id, order_id) references public.orders(tenant_id, order_id) on delete cascade;
  end if;
  if not exists(select 1 from pg_constraint where conname='project_order_products_tenant_material_fk' and conrelid='public.project_order_products'::regclass) then
    alter table public.project_order_products add constraint project_order_products_tenant_material_fk
      foreign key (tenant_id, material_id) references public.hpp_material_rates(tenant_id, material_id)
      on update cascade on delete set null (material_id);
  end if;
  if not exists(select 1 from pg_constraint where conname='project_order_sizes_tenant_product_fk' and conrelid='public.project_order_product_sizes'::regclass) then
    alter table public.project_order_product_sizes add constraint project_order_sizes_tenant_product_fk
      foreign key (tenant_id, product_id) references public.project_order_products(tenant_id, product_id) on delete cascade;
  end if;
  if not exists(select 1 from pg_constraint where conname='project_order_logs_tenant_product_fk' and conrelid='public.project_order_production_logs'::regclass) then
    alter table public.project_order_production_logs add constraint project_order_logs_tenant_product_fk
      foreign key (tenant_id, product_id) references public.project_order_products(tenant_id, product_id) on delete cascade;
  end if;
  if not exists(select 1 from pg_constraint where conname='project_sewing_components_tenant_product_fk' and conrelid='public.project_order_sewing_components'::regclass) then
    alter table public.project_order_sewing_components add constraint project_sewing_components_tenant_product_fk
      foreign key (tenant_id, product_id) references public.project_order_products(tenant_id, product_id) on delete cascade;
  end if;
  if not exists(select 1 from pg_constraint where conname='project_sewing_components_tenant_rate_fk' and conrelid='public.project_order_sewing_components'::regclass) then
    alter table public.project_order_sewing_components add constraint project_sewing_components_tenant_rate_fk
      foreign key (tenant_id, rate_id) references public.sewing_rate_catalog(tenant_id, rate_id) on delete restrict;
  end if;
  if not exists(select 1 from pg_constraint where conname='project_sewing_sizes_tenant_component_fk' and conrelid='public.project_order_sewing_component_sizes'::regclass) then
    alter table public.project_order_sewing_component_sizes add constraint project_sewing_sizes_tenant_component_fk
      foreign key (tenant_id, component_id) references public.project_order_sewing_components(tenant_id, component_id) on delete cascade;
  end if;
  if not exists(select 1 from pg_constraint where conname='project_sewing_assignments_tenant_component_fk' and conrelid='public.project_order_sewing_assignments'::regclass) then
    alter table public.project_order_sewing_assignments add constraint project_sewing_assignments_tenant_component_fk
      foreign key (tenant_id, component_id) references public.project_order_sewing_components(tenant_id, component_id) on delete cascade;
  end if;
  if not exists(select 1 from pg_constraint where conname='project_sewing_assignments_tenant_employee_fk' and conrelid='public.project_order_sewing_assignments'::regclass) then
    alter table public.project_order_sewing_assignments add constraint project_sewing_assignments_tenant_employee_fk
      foreign key (tenant_id, employee_id) references public.employees(tenant_id, employee_id) on delete restrict;
  end if;
  if not exists(select 1 from pg_constraint where conname='project_sewing_completions_tenant_assignment_fk' and conrelid='public.project_order_sewing_completions'::regclass) then
    alter table public.project_order_sewing_completions add constraint project_sewing_completions_tenant_assignment_fk
      foreign key (tenant_id, assignment_id) references public.project_order_sewing_assignments(tenant_id, assignment_id) on delete restrict;
  end if;
  if not exists(select 1 from pg_constraint where conname='project_payroll_sources_tenant_completion_fk' and conrelid='public.project_order_payroll_sources'::regclass) then
    alter table public.project_order_payroll_sources add constraint project_payroll_sources_tenant_completion_fk
      foreign key (tenant_id, completion_id) references public.project_order_sewing_completions(tenant_id, completion_id) on delete restrict;
  end if;
  if not exists(select 1 from pg_constraint where conname='project_payroll_sources_tenant_period_fk' and conrelid='public.project_order_payroll_sources'::regclass) then
    alter table public.project_order_payroll_sources add constraint project_payroll_sources_tenant_period_fk
      foreign key (tenant_id, period_id) references public.payroll_periods(tenant_id, period_id) on delete restrict;
  end if;
  if not exists(select 1 from pg_constraint where conname='project_payroll_sources_tenant_employee_fk' and conrelid='public.project_order_payroll_sources'::regclass) then
    alter table public.project_order_payroll_sources add constraint project_payroll_sources_tenant_employee_fk
      foreign key (tenant_id, employee_id) references public.employees(tenant_id, employee_id) on delete restrict;
  end if;
  if not exists(select 1 from pg_constraint where conname='project_payroll_sources_tenant_item_fk' and conrelid='public.project_order_payroll_sources'::regclass) then
    alter table public.project_order_payroll_sources add constraint project_payroll_sources_tenant_item_fk
      foreign key (tenant_id, payroll_item_id) references public.payroll_items(tenant_id, payroll_item_id) on delete restrict;
  end if;
  if not exists(select 1 from pg_constraint where conname='project_hpp_snapshots_tenant_order_fk' and conrelid='public.project_order_product_hpp_snapshots'::regclass) then
    alter table public.project_order_product_hpp_snapshots add constraint project_hpp_snapshots_tenant_order_fk
      foreign key (tenant_id, order_id) references public.orders(tenant_id, order_id) on delete restrict;
  end if;
  if not exists(select 1 from pg_constraint where conname='project_hpp_snapshots_tenant_product_fk' and conrelid='public.project_order_product_hpp_snapshots'::regclass) then
    alter table public.project_order_product_hpp_snapshots add constraint project_hpp_snapshots_tenant_product_fk
      foreign key (tenant_id, product_id) references public.project_order_products(tenant_id, product_id) on delete restrict;
  end if;
  if not exists(select 1 from pg_constraint where conname='project_hpp_snapshots_tenant_size_fk' and conrelid='public.project_order_product_hpp_snapshots'::regclass) then
    alter table public.project_order_product_hpp_snapshots add constraint project_hpp_snapshots_tenant_size_fk
      foreign key (tenant_id, product_size_id) references public.project_order_product_sizes(tenant_id, product_size_id) on delete restrict;
  end if;
end;
$constraints$;

create or replace view public.v_project_sewing_active_employees
with (security_invoker = true) as
select employee_id, name, division, active
from public.employees
where coalesce(active, true) = true
  and tenant_id = public.app_current_tenant_id()
  and public.onpoint_project_current_role() in ('owner','cs','produksi');

commit;
