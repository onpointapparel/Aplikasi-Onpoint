-- Separate production-operational visibility from payroll rates and amounts.
-- Owner keeps full payroll visibility. Produksi receives only safe work-status views.
begin;

do $preflight$
begin
  if to_regprocedure('public.onpoint_piecework_current_role()') is null
     or to_regprocedure('public.onpoint_project_current_role()') is null then
    raise exception 'Required ONPOINT role helpers are missing.';
  end if;
  if to_regclass('public.production_piecework_rates') is null
     or to_regclass('public.production_piecework_completions') is null
     or to_regclass('public.project_order_sewing_components') is null then
    raise exception 'Required piecework/project sewing tables are missing.';
  end if;
end
$preflight$;

-- Direct tariff reads are limited to Owner and CS.
drop policy if exists piecework_rates_read on public.production_piecework_rates;
create policy piecework_rates_read on public.production_piecework_rates
for select to authenticated
using (public.onpoint_piecework_current_role() in ('owner','cs'));

drop policy if exists sewing_rates_read on public.sewing_rate_catalog;
create policy sewing_rates_read on public.sewing_rate_catalog
for select to authenticated
using (public.onpoint_project_current_role() in ('owner','cs'));

-- Component snapshots contain rate_snapshot and must not be directly readable by Produksi.
drop policy if exists sewing_components_read on public.project_order_sewing_components;
create policy sewing_components_read on public.project_order_sewing_components
for select to authenticated
using (public.onpoint_project_current_role() in ('owner','cs'));

-- Piecework completion rows contain rate_per_piece and amount; only Owner can read them.
drop policy if exists piecework_completions_read on public.production_piecework_completions;
create policy piecework_completions_read on public.production_piecework_completions
for select to authenticated
using (public.onpoint_piecework_current_role() = 'owner');

-- Produksi can still read the safe component workload, without the pay-rate snapshot.
create or replace view public.v_project_sewing_components_worklist
with (security_invoker = false) as
select
  component_id, product_id, component_name, component_type,
  paid_qty, bonus_qty, sewing_target_qty, sewing_status
from public.project_order_sewing_components
where public.onpoint_project_current_role() = 'produksi';

-- Produksi can check whether a tariff is configured, without seeing the tariff value.
create or replace view public.v_production_piecework_rate_options
with (security_invoker = false) as
select application_type, division, active
from public.production_piecework_rates
where active = true
  and public.onpoint_piecework_current_role() = 'produksi';

-- Produksi can see work completion quantities and dates, but never rate or amount.
create or replace view public.v_production_piecework_completion_operational
with (security_invoker = false) as
select
  completion_id, order_id, product_ref, application_type, division,
  employee_id, period_id, qty_completed, completed_at, note, created_at
from public.production_piecework_completions
where public.onpoint_piecework_current_role() = 'produksi';

revoke all on public.v_project_sewing_components_worklist from public, anon;
revoke all on public.v_production_piecework_rate_options from public, anon;
revoke all on public.v_production_piecework_completion_operational from public, anon;

grant select on public.v_project_sewing_components_worklist to authenticated;
grant select on public.v_production_piecework_rate_options to authenticated;
grant select on public.v_production_piecework_completion_operational to authenticated;

commit;
