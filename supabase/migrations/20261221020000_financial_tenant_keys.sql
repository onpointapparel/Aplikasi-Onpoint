-- Replace global accounting keys with tenant-scoped keys.
-- Run after the tenant foundation and financial accounting foundation.

begin;

alter table public.financial_accounts
  drop constraint if exists financial_accounts_parent_code_fkey,
  drop constraint if exists financial_accounts_account_code_key;
alter table public.financial_journals
  drop constraint if exists financial_journals_journal_number_key;
alter table public.financial_journal_lines
  drop constraint if exists financial_journal_lines_account_id_fkey,
  drop constraint if exists financial_journal_lines_journal_id_fkey,
  drop constraint if exists financial_journal_lines_number_unique;
alter table public.financial_period_closures
  drop constraint if exists financial_period_closures_unique;

create unique index if not exists financial_accounts_tenant_code_key
  on public.financial_accounts(tenant_id,account_code);
create unique index if not exists financial_accounts_tenant_account_key
  on public.financial_accounts(tenant_id,account_id);
create unique index if not exists financial_journals_tenant_number_key
  on public.financial_journals(tenant_id,journal_number);
create unique index if not exists financial_journals_tenant_journal_key
  on public.financial_journals(tenant_id,journal_id);
create unique index if not exists financial_journal_lines_tenant_line_number_key
  on public.financial_journal_lines(tenant_id,journal_id,line_number);
create unique index if not exists financial_period_closures_tenant_dates_key
  on public.financial_period_closures(tenant_id,period_start,period_end);
create unique index if not exists financial_period_closures_tenant_closure_key
  on public.financial_period_closures(tenant_id,closure_id);

do $financial_keys$
begin
  if not exists(select 1 from pg_constraint where conname='financial_accounts_parent_tenant_fkey' and conrelid='public.financial_accounts'::regclass) then
    alter table public.financial_accounts add constraint financial_accounts_parent_tenant_fkey
      foreign key (tenant_id,parent_code)
      references public.financial_accounts(tenant_id,account_code)
      on update cascade on delete restrict;
  end if;
  if not exists(select 1 from pg_constraint where conname='financial_journal_lines_journal_tenant_fkey' and conrelid='public.financial_journal_lines'::regclass) then
    alter table public.financial_journal_lines add constraint financial_journal_lines_journal_tenant_fkey
      foreign key (tenant_id,journal_id)
      references public.financial_journals(tenant_id,journal_id) on delete restrict;
  end if;
  if not exists(select 1 from pg_constraint where conname='financial_journal_lines_account_tenant_fkey' and conrelid='public.financial_journal_lines'::regclass) then
    alter table public.financial_journal_lines add constraint financial_journal_lines_account_tenant_fkey
      foreign key (tenant_id,account_id)
      references public.financial_accounts(tenant_id,account_id) on delete restrict;
  end if;
end;
$financial_keys$;

drop index if exists public.financial_journals_source_unique;
create unique index if not exists financial_journals_source_tenant_unique
  on public.financial_journals(tenant_id,source_type,source_id)
  where source_id is not null and status <> 'void';

create index if not exists financial_journals_tenant_date_status_idx
  on public.financial_journals(tenant_id,journal_date,status);
create index if not exists financial_journal_lines_tenant_account_idx
  on public.financial_journal_lines(tenant_id,account_id,journal_id);
create index if not exists financial_period_closures_tenant_dates_idx
  on public.financial_period_closures(tenant_id,period_start,period_end);

commit;
