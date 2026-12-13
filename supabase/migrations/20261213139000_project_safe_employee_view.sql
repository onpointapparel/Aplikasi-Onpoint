-- Safe Project Order employee selector for installations without Community Order.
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

revoke all on function public.onpoint_project_current_role() from public,anon;
grant execute on function public.onpoint_project_current_role() to authenticated;
commit;
