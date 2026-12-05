-- DRAFT ONLY — Project Order payroll bridge to existing ONPOINT payroll tables
-- Run order: after supabase/drafts/20261130_project_order_schema_draft.sql
-- Target schema inspected: public.employees, public.payroll_periods,
-- public.payroll_items, public.payroll_payments.
-- DO NOT EXECUTE ON PRODUCTION. This is a review artifact only.
--
-- Design choice:
--   Project Order completion batches are stored as immutable source rows.
--   A view aggregates those rows by employee and period.
--   This draft deliberately does NOT write payroll_items because the current
--   regular-order sync overwrites the whole employee-period snapshot. A safe
--   combined rollup requires a separate refactor of syncJahitPayroll() first.

begin;

-- Strengthen the initial draft by linking assignments to the actual employee master.
do $$
begin
  if not exists (
    select 1 from pg_constraint
    where conname = 'project_order_sewing_assignments_employee_fk'
      and conrelid = 'public.project_order_sewing_assignments'::regclass
  ) then
    alter table public.project_order_sewing_assignments
      add constraint project_order_sewing_assignments_employee_fk
      foreign key (employee_id) references public.employees(employee_id) on delete restrict;
  end if;
end $$;

-- Payroll source table is already declared in the base Project Order draft.
-- Add validated foreign keys to existing ONPOINT payroll masters idempotently.
do $$
begin
  if not exists (select 1 from pg_constraint where conname = 'project_order_payroll_sources_period_fk') then
    alter table public.project_order_payroll_sources
      add constraint project_order_payroll_sources_period_fk
      foreign key (period_id) references public.payroll_periods(period_id) on delete restrict;
  end if;
  if not exists (select 1 from pg_constraint where conname = 'project_order_payroll_sources_employee_fk') then
    alter table public.project_order_payroll_sources
      add constraint project_order_payroll_sources_employee_fk
      foreign key (employee_id) references public.employees(employee_id) on delete restrict;
  end if;
  if not exists (select 1 from pg_constraint where conname = 'project_order_payroll_sources_item_fk') then
    alter table public.project_order_payroll_sources
      add constraint project_order_payroll_sources_item_fk
      foreign key (payroll_item_id) references public.payroll_items(payroll_item_id) on delete restrict;
  end if;
  if not exists (select 1 from pg_constraint where conname = 'project_order_payroll_sources_amount_check') then
    alter table public.project_order_payroll_sources
      add constraint project_order_payroll_sources_amount_check
      check (amount = qty * rate_per_piece);
  end if;
end $$;

create index if not exists idx_project_order_payroll_sources_period_employee
  on public.project_order_payroll_sources(period_id, employee_id, division);

-- Check period is OPEN and completed_at is inside its date range.
-- Check assignment employee and component snapshot rate; source amount cannot
-- be supplied using a client-controlled rate.
create or replace function public.validate_project_order_payroll_source()
returns trigger
language plpgsql
security invoker
set search_path = public
as $$
declare
  v_employee_id text;
  v_rate numeric(14,2);
  v_completed_at timestamptz;
  v_period_status text;
  v_start date;
  v_end date;
begin
  select a.employee_id, c.rate_snapshot, done.completed_at
    into v_employee_id, v_rate, v_completed_at
  from public.project_order_sewing_completions done
  join public.project_order_sewing_assignments a on a.assignment_id = done.assignment_id
  join public.project_order_sewing_components c on c.component_id = a.component_id
  where done.completion_id = new.completion_id;

  if not found then
    raise exception 'Completion batch tidak ditemukan';
  end if;

  if new.employee_id <> v_employee_id then
    raise exception 'Employee payroll source tidak sesuai dengan penjahit pada assignment';
  end if;

  if new.rate_per_piece <> v_rate then
    raise exception 'Tarif payroll harus sama dengan rate snapshot komponen';
  end if;

  if new.qty <> (select completed_qty
                 from public.project_order_sewing_completions
                 where completion_id = new.completion_id) then
    raise exception 'Qty payroll harus sama dengan qty completion batch';
  end if;

  select status, start_date, end_date
    into v_period_status, v_start, v_end
  from public.payroll_periods
  where period_id = new.period_id;

  if not found then
    raise exception 'Periode payroll tidak ditemukan';
  end if;

  if v_period_status <> 'OPEN' then
    raise exception 'Periode payroll sudah ditutup';
  end if;

  if v_completed_at::date < v_start or v_completed_at::date > v_end then
    raise exception 'Tanggal selesai jahit berada di luar periode payroll';
  end if;

  new.division := 'Jahit';
  new.amount := new.qty * new.rate_per_piece;
  return new;
end;
$$;

drop trigger if exists trg_validate_project_order_payroll_source
  on public.project_order_payroll_sources;
create trigger trg_validate_project_order_payroll_source
before insert or update on public.project_order_payroll_sources
for each row execute function public.validate_project_order_payroll_source();

-- Automatically materialize one payroll source for each completion batch.
-- This runs with a restricted SECURITY DEFINER context because Produksi may
-- report a completion but must not write payroll-source rows directly.
create or replace function public.create_project_order_payroll_source_after_completion()
returns trigger
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_period_id text;
  v_period_count integer;
begin
  select count(*) into v_period_count
  from public.payroll_periods
  where upper(status) = 'OPEN'
    and new.completed_at::date between start_date and end_date;

  if v_period_count <> 1 then
    raise exception 'Tanggal penyelesaian harus cocok dengan tepat satu periode payroll terbuka (ditemukan %)', v_period_count;
  end if;

  select period_id into v_period_id
  from public.payroll_periods
  where upper(status) = 'OPEN'
    and new.completed_at::date between start_date and end_date
  limit 1;

  insert into public.project_order_payroll_sources(
    payroll_source_id, completion_id, period_id, employee_id, division,
    qty, rate_per_piece, amount, created_by
  )
  select
    'PPS:' || new.completion_id,
    new.completion_id,
    v_period_id,
    a.employee_id,
    'Jahit',
    new.completed_qty,
    c.rate_snapshot,
    new.completed_qty * c.rate_snapshot,
    auth.uid()
  from public.project_order_sewing_assignments a
  join public.project_order_sewing_components c on c.component_id = a.component_id
  where a.assignment_id = new.assignment_id
  on conflict (completion_id) do nothing;

  return new;
end;
$$;

revoke all on function public.create_project_order_payroll_source_after_completion() from public;
drop trigger if exists trg_create_project_order_payroll_source_after_completion
  on public.project_order_sewing_completions;
create trigger trg_create_project_order_payroll_source_after_completion
after insert on public.project_order_sewing_completions
for each row execute function public.create_project_order_payroll_source_after_completion();

-- Read-only rollup for the Project Order contribution by employee and period.
create or replace view public.v_project_order_payroll_by_employee_period
with (security_invoker = true) as
select
  src.period_id,
  src.employee_id,
  emp.name as employee_name,
  src.division,
  sum(src.qty)::bigint as project_qty,
  sum(src.amount)::numeric(14,2) as project_gross_amount,
  count(*)::bigint as completion_batch_count
from public.project_order_payroll_sources src
join public.employees emp on emp.employee_id = src.employee_id
group by src.period_id, src.employee_id, emp.name, src.division;


-- Detailed read-only view for payroll drill-down.
-- Join path follows the verified draft FKs:
-- payroll source -> completion -> assignment -> component -> product -> parent order.
create or replace view public.v_project_order_payroll_detail
with (security_invoker = true) as
select
  src.payroll_source_id,
  src.period_id,
  src.employee_id,
  src.division,
  src.completion_id,
  src.qty,
  src.rate_per_piece,
  src.amount,
  src.created_at as source_created_at,
  done.completed_at,
  a.assignment_id,
  c.component_id,
  c.component_name,
  c.component_type,
  p.product_id,
  p.product_name,
  p.order_id
from public.project_order_payroll_sources src
join public.project_order_sewing_completions done
  on done.completion_id = src.completion_id
join public.project_order_sewing_assignments a
  on a.assignment_id = done.assignment_id
join public.project_order_sewing_components c
  on c.component_id = a.component_id
join public.project_order_products p
  on p.product_id = c.product_id;


-- Views execute with caller privileges so the underlying payroll-source RLS
-- remains effective; only Owner can see source rows under the base policies.
grant select on public.v_project_order_payroll_by_employee_period,
                public.v_project_order_payroll_detail
to authenticated;

-- Explicitly do not auto-upsert payroll_items here. Current legacy syncJahitPayroll()
-- owns the employee-period summary and can overwrite it. First refactor that
-- function to calculate REGULAR + PROJECT components deterministically.
--
-- RLS for the Project Order source tables is enabled by the base schema draft.
-- The payroll-source table is Owner-only there; these views use security_invoker
-- so that the underlying Owner-only policy remains effective.

commit;

-- Review checklist before any execution:
-- 1. Apply the base Project Order draft to the approved target only after review and backup.
-- 2. Verify actual employees/payroll_periods/payroll_items schemas and FKs match.
-- 3. Base draft includes row-locking triggers for assignment and completion totals.
-- 4. Implement trusted server-side authorization: Owner creates payroll source;
--    Produksi can report completion but cannot set employee/rate/period/payroll.
-- 5. Refactor legacy syncJahitPayroll() so its regular subtotal is not overwritten
--    and total gross = regular gross + Project Order source gross.
-- 6. Preserve paid_amount from payroll_payments and recompute remaining_amount.
-- 7. Closed periods must reject new sources and edits; corrections require audited reversal.
-- 8. Test idempotency: unique completion_id prevents a second source row for same batch.
