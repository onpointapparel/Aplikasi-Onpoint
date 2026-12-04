-- CONSERVATIVE ROLLBACK — run only after deploying the previous app version.
-- This intentionally refuses to delete feature data or payroll history.
-- It does NOT drop orders.order_type: that compatibility column is harmless and
-- dropping it can erase the distinction for Project Orders.
\set ON_ERROR_STOP on
begin;
do $$
begin
  if to_regclass('public.project_order_products') is not null
     and exists(select 1 from public.project_order_products) then
    raise exception 'ROLLBACK STOPPED: Project Order product data exists. Preserve data; use a reviewed forward-fix or restore a verified backup.';
  end if;
  if to_regclass('public.project_order_sewing_completions') is not null
     and exists(select 1 from public.project_order_sewing_completions) then
    raise exception 'ROLLBACK STOPPED: sewing completion history exists.';
  end if;
  if to_regclass('public.project_order_payroll_sources') is not null
     and exists(select 1 from public.project_order_payroll_sources) then
    raise exception 'ROLLBACK STOPPED: payroll source history exists.';
  end if;
  if to_regclass('public.production_piecework_completions') is not null
     and exists(select 1 from public.production_piecework_completions) then
    raise exception 'ROLLBACK STOPPED: regular piecework completion history exists; do not remove shared payroll objects.';
  end if;
end $$;

drop view if exists public.v_onpoint_piecework_payroll_summary;
drop view if exists public.v_onpoint_piecework_payroll_sources;
drop view if exists public.v_project_order_payroll_by_employee_period;
drop view if exists public.v_project_order_payroll_detail;
drop view if exists public.v_production_piecework_payroll_rollup;
drop view if exists public.v_project_sewing_active_employees;

drop trigger if exists trg_create_project_order_payroll_source_after_completion on public.project_order_sewing_completions;
drop trigger if exists trg_validate_project_order_payroll_source on public.project_order_payroll_sources;
drop trigger if exists trg_guard_project_sewing_completion_qty on public.project_order_sewing_completions;
drop trigger if exists trg_guard_project_sewing_assignment_qty on public.project_order_sewing_assignments;
drop trigger if exists trg_validate_production_piecework_completion on public.production_piecework_completions;

drop table if exists public.project_order_payroll_sources;
drop table if exists public.project_order_sewing_completions;
drop table if exists public.project_order_sewing_assignments;
drop table if exists public.project_order_sewing_component_sizes;
drop table if exists public.project_order_sewing_components;
drop table if exists public.sewing_rate_catalog;
drop table if exists public.project_order_production_logs;
drop table if exists public.project_order_product_sizes;
drop table if exists public.project_order_products;
drop table if exists public.production_piecework_completions;
drop table if exists public.production_piecework_rates;

drop function if exists public.create_project_order_payroll_source_after_completion();
drop function if exists public.validate_project_order_payroll_source();
drop function if exists public.guard_project_sewing_completion_qty();
drop function if exists public.guard_project_sewing_assignment_qty();
drop function if exists public.validate_production_piecework_completion();
drop function if exists public.onpoint_project_current_role();
drop function if exists public.onpoint_piecework_current_role();

-- Keep orders.order_type in place; it defaults existing/new regular orders to REGULAR.
commit;
