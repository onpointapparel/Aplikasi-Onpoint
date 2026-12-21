alter table public.financial_journals
  drop constraint if exists financial_journals_source_type_check;
alter table public.financial_journals
  add constraint financial_journals_source_type_check
  check (source_type = any (array[
    'manual','opening_balance','order_revenue','order_cogs','customer_payment',
    'expense','payroll','payroll_payment','community_invoice','community_invoice_cogs',
    'community_invoice_payment','inventory','fixed_asset','adjustment','reversal',
    'year_end_closing','project_order_revenue','project_order_cogs'
  ]));