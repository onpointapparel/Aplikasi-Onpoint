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
