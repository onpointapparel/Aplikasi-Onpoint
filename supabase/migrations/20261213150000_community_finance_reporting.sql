-- Owner/CS finance reporting for Community Order invoice and payment activity.
-- Does not mix Community invoice cashflow with legacy payments table.
begin;

do $preflight$
begin
  if to_regprocedure('public.community_current_role()') is null
     or to_regclass('public.community_invoices') is null
     or to_regclass('public.community_invoice_payments') is null
     or to_regclass('public.community_projects') is null then
    raise exception 'Community invoice reporting prerequisites are missing.';
  end if;
end
$preflight$;

create or replace view public.v_community_finance_transactions
with (security_invoker = false) as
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
  i.total_amount::numeric(14,2) as amount,
  null::text as payer_name,
  null::text as payment_method,
  i.status as invoice_status
from public.community_invoices i
join public.community_projects p on p.project_id=i.project_id
where public.community_current_role() in ('owner','cs')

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
  pay.amount::numeric(14,2) as amount,
  pay.payer_name,
  pay.method as payment_method,
  i.status as invoice_status
from public.community_invoice_payments pay
join public.community_invoices i on i.invoice_id=pay.invoice_id
join public.community_projects p on p.project_id=i.project_id
where public.community_current_role() in ('owner','cs');

comment on view public.v_community_finance_transactions is
'Invoice and payment transactions for Community Order, visible only to verified Owner and CS. Amounts are not included in payroll or COGS.';

revoke all on public.v_community_finance_transactions from public, anon;
grant select on public.v_community_finance_transactions to authenticated;

commit;
