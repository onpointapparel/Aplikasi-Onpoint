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

commit;
