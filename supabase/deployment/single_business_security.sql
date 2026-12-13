-- ONPOINT personal application: one business, three authenticated roles.
-- Run only after the four feature base migrations and Community privilege hardening.
-- This file intentionally contains no tenant columns, tenant helpers, or tenant predicates.
begin;

-- Read the role from the trusted Auth-to-public.users mapping.
create or replace function public.onpoint_project_current_role()
returns text
language sql
stable
security definer
set search_path = public, auth, pg_temp
as $$
  select lower(u.role)
  from public.users u
  where u.auth_user_id = (select auth.uid())
    and coalesce(u.active, true) = true
    and lower(u.role) in ('owner','cs','produksi')
  limit 1;
$$;

create or replace function public.onpoint_piecework_current_role()
returns text
language sql
stable
security definer
set search_path = public, auth, pg_temp
as $$
  select lower(u.role)
  from public.users u
  where u.auth_user_id = (select auth.uid())
    and coalesce(u.active, true) = true
    and lower(u.role) in ('owner','cs','produksi')
  limit 1;
$$;

create or replace function public.community_current_role()
returns text
language sql
stable
security definer
set search_path = public, auth, pg_temp
as $$
  select lower(u.role)
  from public.users u
  where u.auth_user_id = (select auth.uid())
    and coalesce(u.active, true) = true
    and lower(u.role) in ('owner','cs','produksi')
  limit 1;
$$;

revoke all on function public.onpoint_project_current_role() from public, anon;
revoke all on function public.onpoint_piecework_current_role() from public, anon;
revoke all on function public.community_current_role() from public, anon;
grant execute on function public.onpoint_project_current_role() to authenticated;
grant execute on function public.onpoint_piecework_current_role() to authenticated;
grant execute on function public.community_current_role() to authenticated;

-- Project Order employee selector exposes only operational employee fields.
create or replace view public.v_project_sewing_active_employees
with (security_invoker = false) as
select employee_id, name, division, active
from public.employees
where active = true
  and public.onpoint_project_current_role() in ('owner','cs','produksi');

revoke all on public.v_project_sewing_active_employees from public, anon;
grant select on public.v_project_sewing_active_employees to authenticated;

-- Operational Community Order view: intentionally excludes wage/rate columns.
create or replace function public.community_get_batch_work_detail()
returns table(
  project_id uuid, batch_id uuid, batch_code text, batch_date date, allocation_id uuid,
  deposit_item_id uuid, product_name text, fabric_name text, size_label text, application_type text,
  assignment_id uuid, employee_id text, employee_name text, division text, assigned_qty integer,
  completed_qty bigint, remaining_qty bigint, last_completed_at timestamptz
)
language sql
stable
security definer
set search_path = public, pg_temp
as $fn$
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
  left join public.community_piecework_completions pc on pc.assignment_id = wa.assignment_id
  where public.community_current_role() in ('owner','cs','produksi')
  group by
    p.project_id, b.batch_id, b.batch_code, b.batch_date, a.allocation_id,
    i.deposit_item_id, i.product_name, i.fabric_name, i.size_label, i.application_type,
    wa.assignment_id, wa.employee_id, e.name, wa.division, wa.assigned_qty;
$fn$;

revoke all on function public.community_get_batch_work_detail() from public, anon;
grant execute on function public.community_get_batch_work_detail() to authenticated;

create or replace view public.v_community_batch_work_detail
with (security_invoker = true) as
select * from public.community_get_batch_work_detail();

revoke all on public.v_community_batch_work_detail from public, anon;
grant select on public.v_community_batch_work_detail to authenticated;

-- Owner-only Community Order payroll detail includes financial rate and amount fields.
create or replace function public.community_get_piecework_payroll_detail()
returns table(
  completion_id uuid, request_key uuid, period_id text, employee_id text, employee_name text,
  division text, application_type text, qty integer, rate_per_piece numeric(14,2), amount numeric(14,2),
  completed_at timestamptz, note text, project_id uuid, project_code text, project_name text,
  batch_id uuid, batch_code text, deposit_id uuid, deposit_code text, deposit_item_id uuid,
  product_name text, fabric_name text, size_label text
)
language sql
stable
security definer
set search_path = public, pg_temp
as $fn$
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
  where public.community_current_role() = 'owner';
$fn$;

revoke all on function public.community_get_piecework_payroll_detail() from public, anon;
grant execute on function public.community_get_piecework_payroll_detail() to authenticated;

create or replace view public.v_community_piecework_payroll_detail
with (security_invoker = true) as
select
  completion_id, request_key, period_id, employee_id, employee_name, division, application_type, qty,
  rate_per_piece::numeric(14,2) as rate_per_piece, amount::numeric(14,2) as amount,
  completed_at, note, project_id, project_code, project_name, batch_id, batch_code,
  deposit_id, deposit_code, deposit_item_id, product_name, fabric_name, size_label
from public.community_get_piecework_payroll_detail();

revoke all on public.v_community_piecework_payroll_detail from public, anon;
grant select on public.v_community_piecework_payroll_detail to authenticated;

-- Restrict callable RPCs to signed-in clients; each RPC also checks the verified role.
revoke all on function public.onpoint_project_upsert_jsonb_row(text, text, jsonb) from public, anon;
grant execute on function public.onpoint_project_upsert_jsonb_row(text, text, jsonb) to authenticated;
revoke all on function public.save_project_order_atomic(jsonb, jsonb, jsonb, jsonb) from public, anon;
grant execute on function public.save_project_order_atomic(jsonb, jsonb, jsonb, jsonb) to authenticated;

-- Production may still retain the original seven-argument overload. Harden whichever
-- overloads are present after the feature migrations have been applied.
do $block$
begin
  if to_regprocedure('public.community_add_deposit(uuid,date,text,text,text,integer,numeric)') is not null then
    execute 'revoke all on function public.community_add_deposit(uuid,date,text,text,text,integer,numeric) from public, anon';
    execute 'grant execute on function public.community_add_deposit(uuid,date,text,text,text,integer,numeric) to authenticated';
  end if;
  if to_regprocedure('public.community_add_deposit(uuid,date,text,text,text,integer,numeric,text)') is not null then
    execute 'revoke all on function public.community_add_deposit(uuid,date,text,text,text,integer,numeric,text) from public, anon';
    execute 'grant execute on function public.community_add_deposit(uuid,date,text,text,text,integer,numeric,text) to authenticated';
  end if;
end
$block$;
revoke all on function public.community_revise_deposit_item(uuid, integer, text) from public, anon;
grant execute on function public.community_revise_deposit_item(uuid, integer, text) to authenticated;
revoke all on function public.community_create_batch(uuid, date, jsonb) from public, anon;
grant execute on function public.community_create_batch(uuid, date, jsonb) to authenticated;
revoke all on function public.community_close_project(uuid) from public, anon;
grant execute on function public.community_close_project(uuid) to authenticated;
revoke all on function public.community_create_invoice(uuid, uuid) from public, anon;
grant execute on function public.community_create_invoice(uuid, uuid) to authenticated;
revoke all on function public.community_record_invoice_payment(uuid, date, text, numeric, text, text) from public, anon;
grant execute on function public.community_record_invoice_payment(uuid, date, text, numeric, text, text) to authenticated;
revoke all on function public.community_assign_worker(uuid, text, text, integer, text) from public, anon;
grant execute on function public.community_assign_worker(uuid, text, text, integer, text) to authenticated;
revoke all on function public.community_report_completion(uuid, integer, date, uuid, text) from public, anon;
grant execute on function public.community_report_completion(uuid, integer, date, uuid, text) to authenticated;
revoke all on function public.community_sync_sablon_payroll(text) from public, anon;
grant execute on function public.community_sync_sablon_payroll(text) to authenticated;

-- Trigger-only functions are not a client API.
revoke all on function public.community_set_updated_at() from public, anon, authenticated;
revoke all on function public.community_validate_batch_allocation() from public, anon, authenticated;
revoke all on function public.community_guard_billing_mode_change() from public, anon, authenticated;
revoke all on function public.community_block_revision_mutation() from public, anon, authenticated;
revoke all on function public.validate_project_order_sewing_component_rate() from public, anon, authenticated;
revoke all on function public.guard_project_sewing_assignment_qty() from public, anon, authenticated;
revoke all on function public.guard_project_sewing_completion_qty() from public, anon, authenticated;
revoke all on function public.validate_project_order_payroll_source() from public, anon, authenticated;
revoke all on function public.create_project_order_payroll_source_after_completion() from public, anon, authenticated;
revoke all on function public.validate_production_piecework_completion() from public, anon, authenticated;

commit;
