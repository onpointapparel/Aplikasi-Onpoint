-- ONPOINT core data access hardening.
-- Requires the trusted public.onpoint_piecework_current_role() helper from the
-- single-business activation migration. Existing mapped Owner/CS/Produksi users
-- retain their operational access; unlinked or inactive Auth users are denied.
-- Payroll masters and money detail are Owner-only. No business rows are changed.

begin;

do $preflight$
begin
  if to_regprocedure('public.onpoint_piecework_current_role()') is null then
    raise exception 'Required role helper public.onpoint_piecework_current_role() is missing.';
  end if;
end
$preflight$;

-- Restore the trusted trigger execution context for piecework validation.
-- Produksi may report a completion, but cannot directly read employee payroll
-- masters. The trigger validates those records as its owner.
create or replace function public.validate_production_piecework_completion()
returns trigger
language plpgsql
security definer
set search_path = public, auth, pg_temp
as $$
declare
  v_rate numeric(14,2);
  v_employee_division text;
  v_period_status text;
  v_start date;
  v_end date;
begin
  if tg_op = 'UPDATE' then
    raise exception 'Catatan hasil kerja bersifat tetap; buat koreksi ter-audit, jangan ubah catatan lama';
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

revoke all on function public.validate_production_piecework_completion() from public, anon, authenticated;

-- All legacy core tables require an active role mapping, not merely any Auth user.
alter table public.audit_log enable row level security;
alter table public.customers enable row level security;
alter table public.defects enable row level security;
alter table public.employees enable row level security;
alter table public.expenses enable row level security;
alter table public.notifications enable row level security;
alter table public.order_items enable row level security;
alter table public.orders enable row level security;
alter table public.payments enable row level security;
alter table public.payroll_items enable row level security;
alter table public.payroll_payments enable row level security;
alter table public.payroll_periods enable row level security;
alter table public.settings enable row level security;
alter table public.stock enable row level security;

-- Remove the old unrestricted authenticated policies.
drop policy if exists authenticated_audit_log_all on public.audit_log;
drop policy if exists authenticated_customers_all on public.customers;
drop policy if exists authenticated_defects_all on public.defects;
drop policy if exists "payroll employees authenticated" on public.employees;
drop policy if exists authenticated_expenses_all on public.expenses;
drop policy if exists authenticated_notifications_all on public.notifications;
drop policy if exists authenticated_order_items_all on public.order_items;
drop policy if exists authenticated_orders_all on public.orders;
drop policy if exists authenticated_payments_all on public.payments;
drop policy if exists "payroll items authenticated" on public.payroll_items;
drop policy if exists "payroll payments authenticated" on public.payroll_payments;
drop policy if exists "payroll periods authenticated" on public.payroll_periods;
drop policy if exists authenticated_settings_all on public.settings;
drop policy if exists authenticated_stock_all on public.stock;

-- Operational records remain available to the three active ONPOINT roles.
create policy customers_team_access on public.customers
for all to authenticated
using (public.onpoint_piecework_current_role() in ('owner','cs','produksi'))
with check (public.onpoint_piecework_current_role() in ('owner','cs','produksi'));

create policy defects_team_access on public.defects
for all to authenticated
using (public.onpoint_piecework_current_role() in ('owner','cs','produksi'))
with check (public.onpoint_piecework_current_role() in ('owner','cs','produksi'));

create policy expenses_team_access on public.expenses
for all to authenticated
using (public.onpoint_piecework_current_role() in ('owner','cs','produksi'))
with check (public.onpoint_piecework_current_role() in ('owner','cs','produksi'));

create policy order_items_team_access on public.order_items
for all to authenticated
using (public.onpoint_piecework_current_role() in ('owner','cs','produksi'))
with check (public.onpoint_piecework_current_role() in ('owner','cs','produksi'));

create policy orders_team_access on public.orders
for all to authenticated
using (public.onpoint_piecework_current_role() in ('owner','cs','produksi'))
with check (public.onpoint_piecework_current_role() in ('owner','cs','produksi'));

create policy payments_team_access on public.payments
for all to authenticated
using (public.onpoint_piecework_current_role() in ('owner','cs','produksi'))
with check (public.onpoint_piecework_current_role() in ('owner','cs','produksi'));

create policy settings_team_access on public.settings
for all to authenticated
using (public.onpoint_piecework_current_role() in ('owner','cs','produksi'))
with check (public.onpoint_piecework_current_role() in ('owner','cs','produksi'));

create policy stock_team_access on public.stock
for all to authenticated
using (public.onpoint_piecework_current_role() in ('owner','cs','produksi'))
with check (public.onpoint_piecework_current_role() in ('owner','cs','produksi'));

-- Audit trail and payroll master data are Owner-only.
create policy audit_log_owner_access on public.audit_log
for all to authenticated
using (public.onpoint_piecework_current_role() = 'owner')
with check (public.onpoint_piecework_current_role() = 'owner');

create policy employees_owner_access on public.employees
for all to authenticated
using (public.onpoint_piecework_current_role() = 'owner')
with check (public.onpoint_piecework_current_role() = 'owner');

create policy payroll_items_owner_access on public.payroll_items
for all to authenticated
using (public.onpoint_piecework_current_role() = 'owner')
with check (public.onpoint_piecework_current_role() = 'owner');

create policy payroll_payments_owner_access on public.payroll_payments
for all to authenticated
using (public.onpoint_piecework_current_role() = 'owner')
with check (public.onpoint_piecework_current_role() = 'owner');

-- Production needs only the open/closed payroll calendar for completion reporting;
-- rates, employee records and payroll amounts remain protected separately.
create policy payroll_periods_team_read on public.payroll_periods
for select to authenticated
using (public.onpoint_piecework_current_role() in ('owner','cs','produksi'));

create policy payroll_periods_owner_manage on public.payroll_periods
for all to authenticated
using (public.onpoint_piecework_current_role() = 'owner')
with check (public.onpoint_piecework_current_role() = 'owner');

-- Notifications are visible and markable only by their intended role.
create policy notifications_recipient_read on public.notifications
for select to authenticated
using (recipient_role = public.onpoint_piecework_current_role());

create policy notifications_recipient_update on public.notifications
for update to authenticated
using (recipient_role = public.onpoint_piecework_current_role())
with check (recipient_role = public.onpoint_piecework_current_role());

-- Remove anonymous/public table grants; authenticated access is governed by RLS.
revoke all on table
  public.audit_log, public.customers, public.defects, public.employees,
  public.expenses, public.notifications, public.order_items, public.orders,
  public.payments, public.payroll_items, public.payroll_payments,
  public.payroll_periods, public.settings, public.stock
from public, anon;

grant select, insert, update, delete on table
  public.audit_log, public.customers, public.defects, public.employees,
  public.expenses, public.notifications, public.order_items, public.orders,
  public.payments, public.payroll_items, public.payroll_payments,
  public.payroll_periods, public.settings, public.stock
to authenticated;

commit;
