-- DRAFT ONLY — ONPOINT production piecework rates and individual completion ledger
-- Branch: feature/project-order
-- DO NOT EXECUTE ON PRODUCTION without separate explicit user approval.
-- This extends the existing payroll model without changing existing payroll rows.
begin;

-- Owner-maintained tariff catalog. Effective rates are copied into completion rows.
create table if not exists public.production_piecework_rates (
  rate_id text primary key,
  application_type text not null check (application_type in ('Sablon DTF','Sablon Plastisol','Jersey','Bordir')),
  division text not null check (division in ('Jahit','Sablon')),
  rate_per_piece numeric(14,2) not null default 0 check (rate_per_piece >= 0),
  active boolean not null default true,
  updated_at timestamptz not null default now(),
  updated_by uuid
);
create unique index if not exists uq_production_piecework_rates_type_division
  on public.production_piecework_rates(application_type, division);

-- One immutable line per employee, order/product, production stage and completion event.
-- Includes bonus pieces because qty_completed is actual physical pieces completed.
create table if not exists public.production_piecework_completions (
  completion_id text primary key,
  order_id text not null references public.orders(order_id) on delete restrict,
  product_ref text,
  application_type text not null check (application_type in ('Sablon DTF','Sablon Plastisol','Jersey','Bordir')),
  division text not null check (division in ('Jahit','Sablon')),
  employee_id text not null references public.employees(employee_id) on delete restrict,
  period_id text not null references public.payroll_periods(period_id) on delete restrict,
  qty_completed integer not null check (qty_completed > 0),
  rate_per_piece numeric(14,2) not null check (rate_per_piece >= 0),
  amount numeric(14,2) generated always as (qty_completed * rate_per_piece) stored,
  completed_at timestamptz not null default now(),
  note text,
  created_by uuid,
  created_at timestamptz not null default now()
);
create index if not exists idx_piecework_completion_period_employee
  on public.production_piecework_completions(period_id, employee_id, division);
create index if not exists idx_piecework_completion_order
  on public.production_piecework_completions(order_id, completed_at);

-- Read-only rollup; payroll_items remains the existing employee-period summary.
create or replace view public.v_production_piecework_payroll_rollup
with (security_invoker = true) as
select c.period_id, c.employee_id, e.name as employee_name, c.division,
       sum(c.qty_completed)::bigint as qty,
       sum(c.amount)::numeric(14,2) as gross_amount,
       case when sum(c.qty_completed)=0 then 0
            else round(sum(c.amount)/sum(c.qty_completed),2) end as weighted_rate,
       count(*)::bigint as completion_count
from public.production_piecework_completions c
join public.employees e on e.employee_id=c.employee_id
group by c.period_id,c.employee_id,e.name,c.division;

-- Trusted authorization uses the existing public.users mapping:
-- public.users.auth_user_id = auth.uid(), public.users.role in owner/cs/produksi.
-- This helper is scoped to the new piecework feature.
create or replace function public.onpoint_piecework_current_role()
returns text
language sql
stable
security definer
set search_path = public, pg_temp
as $$
  select u.role
  from public.users u
  where u.auth_user_id = auth.uid()
    and coalesce(u.active, true) = true
  limit 1;
$$;

revoke all on function public.onpoint_piecework_current_role() from public;
grant execute on function public.onpoint_piecework_current_role() to authenticated;

alter table public.production_piecework_rates enable row level security;
alter table public.production_piecework_completions enable row level security;

drop policy if exists piecework_rates_read on public.production_piecework_rates;
create policy piecework_rates_read on public.production_piecework_rates
for select to authenticated
using (public.onpoint_piecework_current_role() in ('owner','cs','produksi'));

drop policy if exists piecework_rates_owner_manage on public.production_piecework_rates;
create policy piecework_rates_owner_manage on public.production_piecework_rates
for all to authenticated
using (public.onpoint_piecework_current_role() = 'owner')
with check (public.onpoint_piecework_current_role() = 'owner');

drop policy if exists piecework_completions_read on public.production_piecework_completions;
create policy piecework_completions_read on public.production_piecework_completions
for select to authenticated
using (public.onpoint_piecework_current_role() in ('owner','produksi'));

drop policy if exists piecework_completions_report on public.production_piecework_completions;
create policy piecework_completions_report on public.production_piecework_completions
for insert to authenticated
with check (public.onpoint_piecework_current_role() in ('owner','produksi'));

grant select, insert, update, delete on public.production_piecework_rates to authenticated;
grant select, insert on public.production_piecework_completions to authenticated;
grant select on public.v_production_piecework_payroll_rollup to authenticated;

-- Resolve the rate from the trusted catalog and validate employee + period.
-- Client-supplied rate_per_piece and amount are never trusted.
create or replace function public.validate_production_piecework_completion()
returns trigger
language plpgsql
security invoker
set search_path = public, pg_temp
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

drop trigger if exists trg_validate_production_piecework_completion
  on public.production_piecework_completions;
create trigger trg_validate_production_piecework_completion
before insert or update on public.production_piecework_completions
for each row execute function public.validate_production_piecework_completion();

-- Rates can be edited only by Owner. Completion rows have no UPDATE/DELETE
-- policy: correction/reversal workflow must be designed before production use.

-- This draft intentionally stops before enabling policies or writing payroll_items.
commit;
