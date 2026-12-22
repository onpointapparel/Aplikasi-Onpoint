-- Harden security-definer payroll helpers to read only the active tenant.

create or replace view public.v_onpoint_piecework_payroll_sources
with (security_invoker = true) as
select
  'REGULAR_PIECEWORK'::text as source_type,
  'REGULAR:'::text || c.completion_id as source_key,
  c.completion_id,
  c.order_id,
  c.product_ref,
  c.period_id,
  c.employee_id,
  c.division,
  c.qty_completed::bigint as qty,
  c.rate_per_piece,
  c.amount,
  c.completed_at,
  c.note
from public.production_piecework_completions c
join public.orders o
  on o.order_id=c.order_id and o.tenant_id=c.tenant_id
where upper(coalesce(o.order_type,'REGULAR'))='REGULAR'
  and c.tenant_id=public.app_current_tenant_id()
  and o.tenant_id=public.app_current_tenant_id()
union all
select
  'PROJECT_ORDER'::text as source_type,
  'PROJECT:'::text || src.payroll_source_id as source_key,
  src.completion_id,
  p.order_id,
  p.product_id as product_ref,
  src.period_id,
  src.employee_id,
  src.division,
  src.qty::bigint as qty,
  src.rate_per_piece,
  src.amount,
  done.completed_at,
  done.note
from public.project_order_payroll_sources src
join public.project_order_sewing_completions done
  on done.completion_id=src.completion_id and done.tenant_id=src.tenant_id
join public.project_order_sewing_assignments a
  on a.assignment_id=done.assignment_id and a.tenant_id=src.tenant_id
join public.project_order_sewing_components c
  on c.component_id=a.component_id and c.tenant_id=src.tenant_id
join public.project_order_products p
  on p.product_id=c.product_id and p.tenant_id=src.tenant_id
where src.tenant_id=public.app_current_tenant_id();

do $payroll_tenant_patch$
declare
  v_def text;
  v_old text;
  v_new text;
begin
  v_def := pg_get_functiondef('public.community_sync_sablon_payroll(text)'::regprocedure);

  v_old := 'from public.payroll_periods where period_id=p_period_id for update;';
  v_new := 'from public.payroll_periods where period_id=p_period_id and tenant_id=public.app_current_tenant_id() for update;';
  if position(v_old in v_def)>0 then v_def:=replace(v_def,v_old,v_new);
  elsif position(v_new in v_def)=0 then raise exception 'Community payroll period lookup pattern missing.'; end if;

  v_old := 'where e.division=''Sablon''';
  v_new := 'where e.division=''Sablon'' and e.tenant_id=public.app_current_tenant_id()';
  if position(v_old in v_def)>0 then v_def:=replace(v_def,v_old,v_new);
  elsif position(v_new in v_def)=0 then raise exception 'Community payroll employee filter missing.'; end if;

  v_old := 'where period_id=p_period_id and employee_id=v_emp.employee_id';
  v_new := 'where period_id=p_period_id and employee_id=v_emp.employee_id and tenant_id=public.app_current_tenant_id()';
  if position(v_old in v_def)>0 then v_def:=replace(v_def,v_old,v_new);
  elsif position(v_new in v_def)=0 then raise exception 'Community payroll item/snapshot lookup missing.'; end if;

  v_old := 'where payroll_item_id=v_item_id;';
  v_new := 'where payroll_item_id=v_item_id and tenant_id=public.app_current_tenant_id();';
  if position(v_old in v_def)>0 then v_def:=replace(v_def,v_old,v_new);
  elsif position(v_new in v_def)=0 then raise exception 'Community payroll payment sum missing.'; end if;

  execute v_def;
end;
$payroll_tenant_patch$;

do $shared_rate_patch$
declare
  v_def text;
  v_old text;
  v_new text;
begin
  v_def := pg_get_functiondef('public.onpoint_get_shared_production_rate(text,text,text)'::regprocedure);
  v_old := 'where r.product_group = ''Kaos''';
  v_new := 'where r.tenant_id = public.app_current_tenant_id() and r.product_group = ''Kaos''';
  if position(v_old in v_def)>0 then v_def:=replace(v_def,v_old,v_new);
  elsif position(v_new in v_def)=0 then raise exception 'Shared production rate query pattern missing.'; end if;
  execute v_def;
end;
$shared_rate_patch$;
