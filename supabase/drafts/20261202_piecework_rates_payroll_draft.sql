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

-- Apply role-aware RLS only after reviewing existing users mapping and policies.
-- This draft intentionally stops before enabling policies or writing payroll_items.
commit;
