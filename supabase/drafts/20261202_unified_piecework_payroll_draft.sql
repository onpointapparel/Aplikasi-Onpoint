-- DRAFT ONLY — Unified ONPOINT piecework payroll source
-- Branch: feature/project-order
-- Depends on:
--   1) supabase/drafts/20261130_project_order_schema_draft.sql
--   2) supabase/drafts/20261130_project_order_payroll_bridge_draft.sql
--   3) supabase/drafts/20261202_piecework_rates_payroll_draft.sql
-- DO NOT EXECUTE ON PRODUCTION. Review and test only in an isolated staging DB.
--
-- Source ownership:
--   REGULAR order -> production_piecework_completions
--   PROJECT order -> project_order_sewing_completions -> project_order_payroll_sources
-- A PROJECT order must never be entered into the generic production completion ledger.
-- A REGULAR order with any explicit Jahit completion ledger row is excluded from
-- the legacy whole-order fallback in syncJahitPayroll().

begin;

-- Generic completion ledger is exclusively for REGULAR orders.
-- This prevents the same Project Order batch being recorded in both ledgers.
create or replace function public.validate_production_piecework_completion()
returns trigger
language plpgsql
security invoker
set search_path = public, pg_temp
as $$
declare
  v_rate numeric(14,2);
  v_employee_division text;
  v_order_type text;
  v_period_status text;
  v_start date;
  v_end date;
begin
  if tg_op = 'UPDATE' then
    raise exception 'Catatan hasil kerja bersifat tetap; buat koreksi ter-audit, jangan ubah catatan lama';
  end if;

  select upper(coalesce(order_type, 'REGULAR'))
    into v_order_type
  from public.orders
  where order_id = new.order_id;

  if not found then
    raise exception 'Order tidak ditemukan';
  end if;
  if v_order_type <> 'REGULAR' then
    raise exception 'Project Order wajib menggunakan ledger penyelesaian komponen Project Order';
  end if;

  if new.application_type in ('Sablon DTF','Jersey','Bordir') and new.division <> 'Jahit' then
    raise exception 'Aplikasi ini hanya memiliki komponen upah Jahit';
  end if;
  if new.application_type = 'Sablon Plastisol' and new.division not in ('Jahit','Sablon') then
    raise exception 'Divisi Plastisol harus Jahit atau Sablon';
  end if;

  select division into v_employee_division
  from public.employees
  where employee_id = new.employee_id and active = true;

  if not found then
    raise exception 'Karyawan tidak aktif atau tidak ditemukan';
  end if;
  if lower(v_employee_division) <> lower(new.division) then
    raise exception 'Divisi karyawan tidak sesuai dengan komponen pekerjaan';
  end if;

  select rate_per_piece into v_rate
  from public.production_piecework_rates
  where application_type = new.application_type
    and division = new.division
    and active = true
  for share;

  if not found then
    raise exception 'Tarif aktif untuk aplikasi dan divisi ini belum diatur Owner';
  end if;

  select status, start_date, end_date into v_period_status, v_start, v_end
  from public.payroll_periods
  where period_id = new.period_id
  for share;

  if not found then
    raise exception 'Periode payroll tidak ditemukan';
  end if;
  if upper(v_period_status) <> 'OPEN' then
    raise exception 'Periode payroll sudah ditutup';
  end if;
  if new.completed_at::date < v_start or new.completed_at::date > v_end then
    raise exception 'Tanggal hasil kerja berada di luar tanggal periode payroll';
  end if;

  new.rate_per_piece := v_rate;
  new.created_by := auth.uid();
  return new;
end;
$$;

-- One canonical read-only source for payroll aggregation and drill-down.
-- source_type/source_key retain provenance and make reconciliation possible.
create or replace view public.v_onpoint_piecework_payroll_sources
with (security_invoker = true) as
select
  'REGULAR_PIECEWORK'::text as source_type,
  ('REGULAR:' || c.completion_id)::text as source_key,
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
join public.orders o on o.order_id = c.order_id
where upper(coalesce(o.order_type, 'REGULAR')) = 'REGULAR'

union all

select
  'PROJECT_ORDER'::text as source_type,
  ('PROJECT:' || src.payroll_source_id)::text as source_key,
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
  on done.completion_id = src.completion_id
join public.project_order_sewing_assignments a
  on a.assignment_id = done.assignment_id
join public.project_order_sewing_components c
  on c.component_id = a.component_id
join public.project_order_products p
  on p.product_id = c.product_id;

grant select on public.v_onpoint_piecework_payroll_sources to authenticated;

-- Reconciliation helper: totals by source type, period, employee and division.
create or replace view public.v_onpoint_piecework_payroll_summary
with (security_invoker = true) as
select
  period_id,
  employee_id,
  division,
  source_type,
  sum(qty)::bigint as qty,
  sum(amount)::numeric(14,2) as gross_amount,
  count(*)::bigint as batch_count
from public.v_onpoint_piecework_payroll_sources
group by period_id, employee_id, division, source_type;

grant select on public.v_onpoint_piecework_payroll_summary to authenticated;

commit;

-- Validation checklist (staging only):
-- 1. REGULAR order completion inserts into production_piecework_completions and appears once.
-- 2. PROJECT order insert into production_piecework_completions is rejected by trigger.
-- 3. PROJECT sewing completion is sourced only through project_order_payroll_sources.
-- 4. One project completion cannot create two project payroll source rows (unique completion_id).
-- 5. Unified view shows both source types without duplicate completion IDs.
-- 6. A REGULAR order with any Jahit completion row is excluded from legacy fallback in frontend.
-- 7. A REGULAR order without completion rows remains eligible for legacy fallback.
-- 8. Re-running sync reads totals; it does not increment source rows or payroll payments.
-- 9. Paid amount remains derived from payroll_payments and is not reset by sync.
