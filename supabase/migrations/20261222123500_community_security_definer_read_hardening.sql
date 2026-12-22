-- Tenant-scope SECURITY DEFINER Community read helpers.
-- Master Admin KMS functions are intentionally managed by a separate KMS migration.
begin;
create or replace function public.community_get_batch_work_detail()
 RETURNS TABLE(project_id uuid, batch_id uuid, batch_code text, batch_date date, allocation_id uuid, deposit_item_id uuid, product_name text, fabric_name text, size_label text, application_type text, assignment_id uuid, employee_id text, employee_name text, division text, assigned_qty integer, completed_qty bigint, remaining_qty bigint, last_completed_at timestamp with time zone)
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
  select
    p.project_id, b.batch_id, b.batch_code, b.batch_date, a.allocation_id,
    i.deposit_item_id, i.product_name, i.fabric_name, i.size_label, i.application_type,
    wa.assignment_id, wa.employee_id, e.name as employee_name, wa.division, wa.assigned_qty,
    coalesce(sum(pc.qty_completed), 0)::bigint as completed_qty,
    greatest(0::bigint, wa.assigned_qty - coalesce(sum(pc.qty_completed), 0)::bigint) as remaining_qty,
    max(pc.completed_at) as last_completed_at
  from public.community_batch_worker_assignments wa
  join public.community_batch_allocations a on a.allocation_id = wa.allocation_id
  join public.community_production_batches b on b.batch_id = a.batch_id
  join public.community_projects p on p.project_id = b.project_id
  join public.community_deposit_items i on i.deposit_item_id = a.deposit_item_id
  join public.employees e on e.employee_id = wa.employee_id
  left join public.community_piecework_completions pc on pc.assignment_id = wa.assignment_id and pc.tenant_id = public.app_current_tenant_id()
  where public.community_current_role() in ('owner','cs','produksi')
    and p.tenant_id = public.app_current_tenant_id()
    and b.tenant_id = public.app_current_tenant_id()
    and a.tenant_id = public.app_current_tenant_id()
    and i.tenant_id = public.app_current_tenant_id()
    and wa.tenant_id = public.app_current_tenant_id()
    and e.tenant_id = public.app_current_tenant_id()
  group by
    p.project_id, b.batch_id, b.batch_code, b.batch_date, a.allocation_id,
    i.deposit_item_id, i.product_name, i.fabric_name, i.size_label, i.application_type,
    wa.assignment_id, wa.employee_id, e.name, wa.division, wa.assigned_qty;
$function$;

CREATE OR REPLACE FUNCTION public.community_get_piecework_payroll_detail()
 RETURNS TABLE(completion_id uuid, request_key uuid, period_id text, employee_id text, employee_name text, division text, application_type text, qty integer, rate_per_piece numeric, amount numeric, completed_at timestamp with time zone, note text, project_id uuid, project_code text, project_name text, batch_id uuid, batch_code text, deposit_id uuid, deposit_code text, deposit_item_id uuid, product_name text, fabric_name text, size_label text)
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
  select
    pc.completion_id, pc.request_key, pc.period_id, pc.employee_id, e.name as employee_name,
    pc.division, pc.application_type, pc.qty_completed as qty, pc.rate_per_piece, pc.amount,
    pc.completed_at, pc.note, p.project_id, p.project_code, p.project_name, b.batch_id,
    b.batch_code, d.deposit_id, d.deposit_code, i.deposit_item_id, i.product_name,
    i.fabric_name, i.size_label
  from public.community_piecework_completions pc
  join public.community_batch_worker_assignments wa on wa.assignment_id = pc.assignment_id
  join public.community_batch_allocations a on a.allocation_id = wa.allocation_id
  join public.community_production_batches b on b.batch_id = a.batch_id
  join public.community_projects p on p.project_id = b.project_id
  join public.community_deposit_items i on i.deposit_item_id = a.deposit_item_id
  join public.community_deposits d on d.deposit_id = i.deposit_id
  join public.employees e on e.employee_id = pc.employee_id
  where public.community_current_role() = 'owner'
    and pc.tenant_id = public.app_current_tenant_id()
    and wa.tenant_id = public.app_current_tenant_id()
    and a.tenant_id = public.app_current_tenant_id()
    and b.tenant_id = public.app_current_tenant_id()
    and p.tenant_id = public.app_current_tenant_id()
    and i.tenant_id = public.app_current_tenant_id()
    and d.tenant_id = public.app_current_tenant_id()
    and e.tenant_id = public.app_current_tenant_id();
$function$;


commit;
