-- Composite tenant relationships and write guards for community and project workflows.
-- Security-definer RPCs cannot move or create rows across the active tenant.

begin;

create unique index if not exists community_projects_tenant_project_key on public.community_projects(tenant_id,project_id);
create unique index if not exists community_deposits_tenant_deposit_key on public.community_deposits(tenant_id,deposit_id);
create unique index if not exists community_deposit_items_tenant_item_key on public.community_deposit_items(tenant_id,deposit_item_id);
create unique index if not exists community_production_batches_tenant_batch_key on public.community_production_batches(tenant_id,batch_id);
create unique index if not exists community_batch_allocations_tenant_allocation_key on public.community_batch_allocations(tenant_id,allocation_id);
create unique index if not exists community_batch_worker_assignments_tenant_assignment_key on public.community_batch_worker_assignments(tenant_id,assignment_id);
create unique index if not exists community_piecework_completions_tenant_completion_key on public.community_piecework_completions(tenant_id,completion_id);
create unique index if not exists community_invoices_tenant_invoice_key on public.community_invoices(tenant_id,invoice_id);
create unique index if not exists community_invoice_items_tenant_item_key on public.community_invoice_items(tenant_id,invoice_item_id);
create unique index if not exists community_invoice_payments_tenant_payment_key on public.community_invoice_payments(tenant_id,payment_id);
create unique index if not exists community_payroll_sync_tenant_period_employee_key
  on public.community_payroll_sync_snapshots(tenant_id,period_id,employee_id,division);

do $community_constraints$
begin
  if not exists(select 1 from pg_constraint where conname='community_deposits_tenant_project_fk' and conrelid='public.community_deposits'::regclass) then
    alter table public.community_deposits add constraint community_deposits_tenant_project_fk
      foreign key (tenant_id,project_id) references public.community_projects(tenant_id,project_id) on delete restrict;
  end if;
  if not exists(select 1 from pg_constraint where conname='community_deposit_items_tenant_deposit_fk' and conrelid='public.community_deposit_items'::regclass) then
    alter table public.community_deposit_items add constraint community_deposit_items_tenant_deposit_fk
      foreign key (tenant_id,deposit_id) references public.community_deposits(tenant_id,deposit_id) on delete restrict;
  end if;
  if not exists(select 1 from pg_constraint where conname='community_deposit_revisions_tenant_item_fk' and conrelid='public.community_deposit_revisions'::regclass) then
    alter table public.community_deposit_revisions add constraint community_deposit_revisions_tenant_item_fk
      foreign key (tenant_id,deposit_item_id) references public.community_deposit_items(tenant_id,deposit_item_id) on delete restrict;
  end if;
  if not exists(select 1 from pg_constraint where conname='community_batches_tenant_project_fk' and conrelid='public.community_production_batches'::regclass) then
    alter table public.community_production_batches add constraint community_batches_tenant_project_fk
      foreign key (tenant_id,project_id) references public.community_projects(tenant_id,project_id) on delete restrict;
  end if;
  if not exists(select 1 from pg_constraint where conname='community_allocations_tenant_batch_fk' and conrelid='public.community_batch_allocations'::regclass) then
    alter table public.community_batch_allocations add constraint community_allocations_tenant_batch_fk
      foreign key (tenant_id,batch_id) references public.community_production_batches(tenant_id,batch_id) on delete restrict;
  end if;
  if not exists(select 1 from pg_constraint where conname='community_allocations_tenant_item_fk' and conrelid='public.community_batch_allocations'::regclass) then
    alter table public.community_batch_allocations add constraint community_allocations_tenant_item_fk
      foreign key (tenant_id,deposit_item_id) references public.community_deposit_items(tenant_id,deposit_item_id) on delete restrict;
  end if;
  if not exists(select 1 from pg_constraint where conname='community_assignments_tenant_allocation_fk' and conrelid='public.community_batch_worker_assignments'::regclass) then
    alter table public.community_batch_worker_assignments add constraint community_assignments_tenant_allocation_fk
      foreign key (tenant_id,allocation_id) references public.community_batch_allocations(tenant_id,allocation_id) on delete restrict;
  end if;
  if not exists(select 1 from pg_constraint where conname='community_assignments_tenant_employee_fk' and conrelid='public.community_batch_worker_assignments'::regclass) then
    alter table public.community_batch_worker_assignments add constraint community_assignments_tenant_employee_fk
      foreign key (tenant_id,employee_id) references public.employees(tenant_id,employee_id) on delete restrict;
  end if;
  if not exists(select 1 from pg_constraint where conname='community_completions_tenant_assignment_fk' and conrelid='public.community_piecework_completions'::regclass) then
    alter table public.community_piecework_completions add constraint community_completions_tenant_assignment_fk
      foreign key (tenant_id,assignment_id) references public.community_batch_worker_assignments(tenant_id,assignment_id) on delete restrict;
  end if;
  if not exists(select 1 from pg_constraint where conname='community_completions_tenant_employee_fk' and conrelid='public.community_piecework_completions'::regclass) then
    alter table public.community_piecework_completions add constraint community_completions_tenant_employee_fk
      foreign key (tenant_id,employee_id) references public.employees(tenant_id,employee_id) on delete restrict;
  end if;
  if not exists(select 1 from pg_constraint where conname='community_completions_tenant_period_fk' and conrelid='public.community_piecework_completions'::regclass) then
    alter table public.community_piecework_completions add constraint community_completions_tenant_period_fk
      foreign key (tenant_id,period_id) references public.payroll_periods(tenant_id,period_id) on delete restrict;
  end if;
  if not exists(select 1 from pg_constraint where conname='community_invoices_tenant_project_fk' and conrelid='public.community_invoices'::regclass) then
    alter table public.community_invoices add constraint community_invoices_tenant_project_fk
      foreign key (tenant_id,project_id) references public.community_projects(tenant_id,project_id) on delete restrict;
  end if;
  if not exists(select 1 from pg_constraint where conname='community_invoices_tenant_deposit_fk' and conrelid='public.community_invoices'::regclass) then
    alter table public.community_invoices add constraint community_invoices_tenant_deposit_fk
      foreign key (tenant_id,deposit_id) references public.community_deposits(tenant_id,deposit_id) on delete restrict;
  end if;
  if not exists(select 1 from pg_constraint where conname='community_invoice_items_tenant_invoice_fk' and conrelid='public.community_invoice_items'::regclass) then
    alter table public.community_invoice_items add constraint community_invoice_items_tenant_invoice_fk
      foreign key (tenant_id,invoice_id) references public.community_invoices(tenant_id,invoice_id) on delete restrict;
  end if;
  if not exists(select 1 from pg_constraint where conname='community_invoice_items_tenant_deposit_item_fk' and conrelid='public.community_invoice_items'::regclass) then
    alter table public.community_invoice_items add constraint community_invoice_items_tenant_deposit_item_fk
      foreign key (tenant_id,deposit_item_id) references public.community_deposit_items(tenant_id,deposit_item_id) on delete restrict;
  end if;
  if not exists(select 1 from pg_constraint where conname='community_invoice_payments_tenant_invoice_fk' and conrelid='public.community_invoice_payments'::regclass) then
    alter table public.community_invoice_payments add constraint community_invoice_payments_tenant_invoice_fk
      foreign key (tenant_id,invoice_id) references public.community_invoices(tenant_id,invoice_id) on delete restrict;
  end if;
  if not exists(select 1 from pg_constraint where conname='community_payroll_sync_tenant_period_fk' and conrelid='public.community_payroll_sync_snapshots'::regclass) then
    alter table public.community_payroll_sync_snapshots add constraint community_payroll_sync_tenant_period_fk
      foreign key (tenant_id,period_id) references public.payroll_periods(tenant_id,period_id) on delete restrict;
  end if;
  if not exists(select 1 from pg_constraint where conname='community_payroll_sync_tenant_employee_fk' and conrelid='public.community_payroll_sync_snapshots'::regclass) then
    alter table public.community_payroll_sync_snapshots add constraint community_payroll_sync_tenant_employee_fk
      foreign key (tenant_id,employee_id) references public.employees(tenant_id,employee_id) on delete restrict;
  end if;
end;
$community_constraints$;

create or replace function public.app_enforce_current_tenant_write()
returns trigger
language plpgsql
set search_path = public, auth, pg_temp
as $tenant_write$
declare
  v_tenant uuid;
begin
  if auth.uid() is null then
    if tg_op = 'DELETE' then return old; end if;
    if new.tenant_id is null then
      raise exception 'tenant_id wajib diisi untuk proses backend.';
    end if;
    return new;
  end if;

  v_tenant := public.app_current_tenant_id();
  if v_tenant is null then
    raise exception 'Tenant aktif tidak ditemukan untuk sesi ini.';
  end if;

  if tg_op = 'DELETE' then
    if old.tenant_id is distinct from v_tenant then
      raise exception 'Data tenant lain tidak dapat dihapus.';
    end if;
    return old;
  end if;

  if tg_op = 'UPDATE' and old.tenant_id is distinct from v_tenant then
    raise exception 'Data tenant lain tidak dapat diubah.';
  end if;

  new.tenant_id := v_tenant;
  return new;
end;
$tenant_write$;

do $tenant_triggers$
declare
  v_table text;
begin
  foreach v_table in array array[
    'orders','order_items','payments','customers','employees','payroll_periods','payroll_items','payroll_payments',
    'community_projects','community_deposits','community_deposit_items','community_deposit_revisions',
    'community_production_batches','community_batch_allocations','community_batch_worker_assignments',
    'community_piecework_completions','community_invoices','community_invoice_items','community_invoice_payments',
    'community_payroll_sync_snapshots','project_order_products','project_order_product_sizes',
    'project_order_production_logs','project_order_sewing_components','project_order_sewing_component_sizes',
    'project_order_sewing_assignments','project_order_sewing_completions','project_order_payroll_sources',
    'project_order_product_hpp_snapshots','project_order_hpp_snapshots','sewing_rate_catalog'
  ]
  loop
    if to_regclass(format('public.%I',v_table)) is not null then
      execute format('drop trigger if exists app_tenant_write_guard on public.%I',v_table);
      execute format('create trigger app_tenant_write_guard before insert or update or delete on public.%I for each row execute function public.app_enforce_current_tenant_write()',v_table);
    end if;
  end loop;
end;
$tenant_triggers$;

revoke all on function public.app_enforce_current_tenant_write() from public, anon, authenticated;

commit;
