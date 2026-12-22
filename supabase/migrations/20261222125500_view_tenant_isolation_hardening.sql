-- Make operational and finance views respect caller RLS and active tenant.

create or replace view public.v_community_finance_transactions
with (security_invoker = true) as
select
  'INVOICE'::text as transaction_type,
  i.invoice_id::text as transaction_id,
  i.invoice_id,
  i.project_id,
  p.project_code,
  p.project_name,
  i.invoice_number,
  i.billing_scope,
  i.issued_at::date as transaction_date,
  i.total_amount as amount,
  null::text as payer_name,
  null::text as payment_method,
  i.status as invoice_status
from public.community_invoices i
join public.community_projects p
  on p.project_id=i.project_id and p.tenant_id=i.tenant_id
where public.community_current_role() = any(array['owner'::text,'cs'::text])
  and i.tenant_id=public.app_current_tenant_id()
  and p.tenant_id=public.app_current_tenant_id()
union all
select
  'PAYMENT'::text as transaction_type,
  pay.payment_id::text as transaction_id,
  i.invoice_id,
  i.project_id,
  p.project_code,
  p.project_name,
  i.invoice_number,
  i.billing_scope,
  pay.payment_date as transaction_date,
  pay.amount,
  pay.payer_name,
  pay.method as payment_method,
  i.status as invoice_status
from public.community_invoice_payments pay
join public.community_invoices i
  on i.invoice_id=pay.invoice_id and i.tenant_id=pay.tenant_id
join public.community_projects p
  on p.project_id=i.project_id and p.tenant_id=i.tenant_id
where public.community_current_role() = any(array['owner'::text,'cs'::text])
  and pay.tenant_id=public.app_current_tenant_id()
  and i.tenant_id=public.app_current_tenant_id()
  and p.tenant_id=public.app_current_tenant_id();

create or replace view public.v_production_piecework_completion_operational
with (security_invoker = true) as
select completion_id,order_id,product_ref,application_type,division,employee_id,period_id,
       qty_completed,completed_at,note,created_at
from public.production_piecework_completions
where tenant_id=public.app_current_tenant_id()
  and public.onpoint_piecework_current_role()='produksi';

create or replace view public.v_production_piecework_rate_options
with (security_invoker = true) as
select application_type,division,active
from public.production_piecework_rates
where active=true
  and tenant_id=public.app_current_tenant_id()
  and public.onpoint_piecework_current_role()='produksi';

create or replace view public.v_onpoint_shared_production_rates
with (security_invoker = true) as
select cost_rule_id,product_group,cost_component,material_group,application_type,rate_amount,active,updated_at
from public.hpp_cost_rules r
where r.tenant_id=public.app_current_tenant_id()
  and active=true
  and rate_basis='per_piece'
  and cost_component=any(array['jahit'::text,'aplikasi'::text])
  and coalesce(onpoint_piecework_current_role(),onpoint_project_current_role(),community_current_role())
      = any(array['owner'::text,'cs'::text]);

create or replace view public.v_production_shared_rate_options
with (security_invoker = true) as
select cost_rule_id,product_group,cost_component,material_group,application_type,active
from public.hpp_cost_rules r
where r.tenant_id=public.app_current_tenant_id()
  and active=true
  and rate_basis='per_piece'
  and cost_component=any(array['jahit'::text,'aplikasi'::text])
  and coalesce(onpoint_piecework_current_role(),onpoint_project_current_role(),community_current_role())
      = any(array['owner'::text,'cs'::text,'produksi'::text]);

create or replace view public.v_production_piecework_payroll_rollup
with (security_invoker = true) as
select c.period_id,c.employee_id,e.name as employee_name,c.division,
       sum(c.qty_completed) as qty,
       sum(c.amount)::numeric(14,2) as gross_amount,
       case when sum(c.qty_completed)=0 then 0::numeric
            else round(sum(c.amount)/sum(c.qty_completed)::numeric,2) end as weighted_rate,
       count(*) as completion_count
from public.production_piecework_completions c
join public.employees e
  on e.employee_id=c.employee_id and e.tenant_id=c.tenant_id
where c.tenant_id=public.app_current_tenant_id()
group by c.period_id,c.employee_id,e.name,c.division;

create or replace view public.v_project_order_payroll_by_employee_period
with (security_invoker = true) as
select src.period_id,src.employee_id,emp.name as employee_name,src.division,
       sum(src.qty) as project_qty,
       sum(src.amount)::numeric(14,2) as project_gross_amount,
       count(*) as completion_batch_count
from public.project_order_payroll_sources src
join public.employees emp
  on emp.employee_id=src.employee_id and emp.tenant_id=src.tenant_id
where src.tenant_id=public.app_current_tenant_id()
group by src.period_id,src.employee_id,emp.name,src.division;

create or replace view public.v_project_order_payroll_detail
with (security_invoker = true) as
select src.payroll_source_id,src.period_id,src.employee_id,src.division,src.completion_id,
       src.qty,src.rate_per_piece,src.amount,src.created_at as source_created_at,
       done.completed_at,a.assignment_id,c.component_id,c.component_name,c.component_type,
       p.product_id,p.product_name,p.order_id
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

create or replace view public.v_project_order_sewing_components_worklist
with (security_invoker = true) as
select component_id,product_id,component_name,component_type,paid_qty,bonus_qty,sewing_target_qty,sewing_status
from public.project_order_sewing_components
where tenant_id=public.app_current_tenant_id()
  and public.onpoint_project_current_role()='produksi';
