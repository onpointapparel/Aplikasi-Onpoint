-- Tenant isolation for ONPOINT financial accounting.
-- Safe bootstrap: current financial journals/lines/closures must be empty because the
-- previous prototype used global records that cannot be attributed safely to tenants.

begin;

do $$
declare
  v_tenant_count integer;
  v_account_count integer;
  v_journal_count integer;
  v_line_count integer;
  v_closure_count integer;
begin
  select count(distinct tenant_id) into v_tenant_count
  from public.users where active=true and tenant_id is not null;
  select count(*) into v_account_count from public.financial_accounts;
  select count(*) into v_journal_count from public.financial_journals;
  select count(*) into v_line_count from public.financial_journal_lines;
  select count(*) into v_closure_count from public.financial_period_closures;
  if v_tenant_count < 1 or v_account_count < 1 then
    raise exception 'Tenant aktif atau Chart of Accounts tidak ditemukan; migrasi dibatalkan.';
  end if;
  if v_journal_count > 0 or v_line_count > 0 or v_closure_count > 0 then
    raise exception 'Jurnal/penutupan global sudah berisi data. Atribusi tenant wajib direkonsiliasi sebelum migrasi.';
  end if;
end $$;

alter table public.financial_accounts add column tenant_id uuid;
alter table public.financial_journals add column tenant_id uuid;
alter table public.financial_journal_lines add column tenant_id uuid;
alter table public.financial_period_closures add column tenant_id uuid;

update public.financial_accounts
set tenant_id = (
  select tenant_id from public.users
  where active=true and tenant_id is not null
  order by tenant_id limit 1
);

alter table public.financial_accounts drop constraint financial_accounts_parent_code_fkey;
alter table public.financial_accounts drop constraint financial_accounts_account_code_key;

insert into public.financial_accounts
  (account_id,tenant_id,account_code,account_name,account_type,normal_balance,parent_code,
   is_system,is_active,description,created_at,updated_at)
select gen_random_uuid(),t.tenant_id,a.account_code,a.account_name,a.account_type,a.normal_balance,
       a.parent_code,a.is_system,a.is_active,a.description,a.created_at,a.updated_at
from public.financial_accounts a
cross join (
  select distinct tenant_id from public.users
  where active=true and tenant_id is not null
) t
where t.tenant_id <> (
  select tenant_id from public.users
  where active=true and tenant_id is not null
  order by tenant_id limit 1
);

alter table public.financial_accounts alter column tenant_id set not null;
alter table public.financial_accounts
  add constraint financial_accounts_tenant_code_key unique (tenant_id,account_code);
alter table public.financial_accounts
  add constraint financial_accounts_tenant_id_key unique (tenant_id,account_id);
alter table public.financial_accounts
  add constraint financial_accounts_parent_tenant_fkey
  foreign key (tenant_id,parent_code)
  references public.financial_accounts(tenant_id,account_code)
  on update cascade on delete restrict;

alter table public.financial_journals drop constraint financial_journals_journal_number_key;
drop index if exists public.financial_journals_source_unique;
alter table public.financial_journals alter column tenant_id set not null;
alter table public.financial_journals
  add constraint financial_journals_tenant_number_key unique (tenant_id,journal_number);
alter table public.financial_journals
  add constraint financial_journals_tenant_id_key unique (tenant_id,journal_id);
create unique index financial_journals_source_tenant_unique
  on public.financial_journals(tenant_id,source_type,source_id)
  where source_id is not null and status <> 'void';

alter table public.financial_journal_lines
  drop constraint financial_journal_lines_account_id_fkey;
alter table public.financial_journal_lines
  drop constraint financial_journal_lines_journal_id_fkey;
alter table public.financial_journal_lines
  drop constraint financial_journal_lines_number_unique;
alter table public.financial_journal_lines alter column tenant_id set not null;
alter table public.financial_journal_lines
  add constraint financial_journal_lines_tenant_number_key unique (tenant_id,journal_id,line_number);
alter table public.financial_journal_lines
  add constraint financial_journal_lines_journal_tenant_fkey
  foreign key (tenant_id,journal_id)
  references public.financial_journals(tenant_id,journal_id) on delete restrict;
alter table public.financial_journal_lines
  add constraint financial_journal_lines_account_tenant_fkey
  foreign key (tenant_id,account_id)
  references public.financial_accounts(tenant_id,account_id) on delete restrict;

alter table public.financial_period_closures drop constraint financial_period_closures_unique;
alter table public.financial_period_closures alter column tenant_id set not null;
alter table public.financial_period_closures
  add constraint financial_period_closures_tenant_dates_key unique (tenant_id,period_start,period_end);
alter table public.financial_period_closures
  add constraint financial_period_closures_tenant_id_key unique (tenant_id,closure_id);

create index if not exists financial_journals_tenant_date_status_idx
  on public.financial_journals(tenant_id,journal_date,status);
create index if not exists financial_journal_lines_tenant_account_idx
  on public.financial_journal_lines(tenant_id,account_id,journal_id);
create index if not exists financial_period_closures_tenant_dates_idx
  on public.financial_period_closures(tenant_id,period_start,period_end);

create or replace function public.financial_enforce_tenant()
returns trigger
language plpgsql
set search_path = public, auth, pg_temp
as $$
declare
  v_tenant_id uuid;
begin
  if auth.uid() is null then
    if new.tenant_id is null then
      raise exception 'tenant_id wajib diisi untuk proses backend.';
    end if;
    return new;
  end if;
  v_tenant_id := public.app_current_tenant_id();
  if v_tenant_id is null or public.app_current_role() <> 'owner' then
    raise exception 'Akses modul keuangan hanya untuk Owner tenant aktif.';
  end if;
  if tg_op = 'UPDATE' and old.tenant_id is distinct from v_tenant_id then
    raise exception 'Data keuangan tenant lain tidak dapat diubah.';
  end if;
  new.tenant_id := v_tenant_id;
  return new;
end;
$$;

drop trigger if exists financial_tenant_enforce on public.financial_accounts;
create trigger financial_tenant_enforce before insert or update on public.financial_accounts
for each row execute function public.financial_enforce_tenant();
drop trigger if exists financial_tenant_enforce on public.financial_journals;
create trigger financial_tenant_enforce before insert or update on public.financial_journals
for each row execute function public.financial_enforce_tenant();
drop trigger if exists financial_tenant_enforce on public.financial_journal_lines;
create trigger financial_tenant_enforce before insert or update on public.financial_journal_lines
for each row execute function public.financial_enforce_tenant();
drop trigger if exists financial_tenant_enforce on public.financial_period_closures;
create trigger financial_tenant_enforce before insert or update on public.financial_period_closures
for each row execute function public.financial_enforce_tenant();

alter table public.financial_accounts enable row level security;
alter table public.financial_journals enable row level security;
alter table public.financial_journal_lines enable row level security;
alter table public.financial_period_closures enable row level security;

drop policy if exists financial_accounts_owner_all on public.financial_accounts;
create policy financial_accounts_owner_all on public.financial_accounts
for all to authenticated
using (tenant_id=public.app_current_tenant_id() and public.app_current_role()='owner')
with check (tenant_id=public.app_current_tenant_id() and public.app_current_role()='owner');

drop policy if exists financial_journals_owner_all on public.financial_journals;
create policy financial_journals_owner_all on public.financial_journals
for all to authenticated
using (tenant_id=public.app_current_tenant_id() and public.app_current_role()='owner')
with check (tenant_id=public.app_current_tenant_id() and public.app_current_role()='owner');

drop policy if exists financial_journal_lines_owner_all on public.financial_journal_lines;
create policy financial_journal_lines_owner_all on public.financial_journal_lines
for all to authenticated
using (tenant_id=public.app_current_tenant_id() and public.app_current_role()='owner')
with check (tenant_id=public.app_current_tenant_id() and public.app_current_role()='owner');

drop policy if exists financial_period_closures_owner_all on public.financial_period_closures;
create policy financial_period_closures_owner_all on public.financial_period_closures
for all to authenticated
using (tenant_id=public.app_current_tenant_id() and public.app_current_role()='owner')
with check (tenant_id=public.app_current_tenant_id() and public.app_current_role()='owner');

alter function public.financial_cash_account(text) set search_path=public,pg_temp;
revoke all on function public.financial_cash_account(text) from public,anon;
grant execute on function public.financial_cash_account(text) to authenticated;
revoke all on function public.financial_enforce_tenant() from public,anon,authenticated;
revoke all on function public.financial_journal_guard() from public,anon,authenticated;
revoke all on function public.financial_journal_line_guard() from public,anon,authenticated;
revoke all on function public.financial_stamp_order_revenue_date() from public,anon,authenticated;
grant execute on function public.financial_create_journal(date,text,text,text,jsonb,text) to authenticated;
grant execute on function public.financial_sync_operational_transactions(date,date) to authenticated;
grant execute on function public.financial_get_reports(date,date) to authenticated;
grant execute on function public.financial_close_period(date,date,text) to authenticated;
grant execute on function public.financial_reopen_period(uuid,text) to authenticated;
grant execute on function public.financial_close_fiscal_year(integer,text) to authenticated;

create or replace function public.financial_get_reports(
  p_start_date date,
  p_end_date date
)
returns jsonb
language plpgsql
stable
set search_path = public, auth, pg_temp
as $$
declare v_result jsonb;
begin
  if not exists(select 1 from public.users u where u.auth_user_id=auth.uid() and lower(u.role)='owner' and u.active=true) then
    raise exception 'Hanya Owner yang dapat melihat laporan akuntansi.';
  end if;
  if p_start_date is null or p_end_date is null or p_end_date<p_start_date then
    raise exception 'Rentang tanggal laporan tidak valid.';
  end if;

  with period_lines as (
    select j.journal_id,j.journal_number,j.journal_date,j.description,j.source_type,j.source_id,
           l.line_number,l.line_description,l.debit,l.credit,a.account_code,a.account_name,a.account_type,a.normal_balance
    from public.financial_journals j
    join public.financial_journal_lines l on l.journal_id=j.journal_id and l.tenant_id=j.tenant_id
    join public.financial_accounts a on a.account_id=l.account_id and a.tenant_id=j.tenant_id
    where j.status='posted' and j.tenant_id=public.app_current_tenant_id() and j.journal_date between p_start_date and p_end_date
  ),
  asof_lines as (
    select j.journal_id,j.journal_number,j.journal_date,j.description,j.source_type,j.source_id,
           l.line_number,l.line_description,l.debit,l.credit,a.account_code,a.account_name,a.account_type,a.normal_balance
    from public.financial_journals j
    join public.financial_journal_lines l on l.journal_id=j.journal_id
    join public.financial_accounts a on a.account_id=l.account_id
    where j.status='posted' and j.tenant_id=public.app_current_tenant_id() and j.journal_date<=p_end_date
  ),
  pl as (
    select account_code,account_name,account_type,
      sum(debit) debit,sum(credit) credit,
      case when account_type in ('revenue','other_income') then sum(credit-debit)
           else sum(debit-credit) end amount
    from period_lines
    where source_type<>'year_end_closing'
      and account_type in ('revenue','cogs','expense','other_income','other_expense')
    group by account_code,account_name,account_type
  ),
  tb as (
    select a.account_code,a.account_name,a.account_type,
      coalesce(sum(l.debit),0) total_debit,coalesce(sum(l.credit),0) total_credit,
      greatest(coalesce(sum(l.debit),0)-coalesce(sum(l.credit),0),0) balance_debit,
      greatest(coalesce(sum(l.credit),0)-coalesce(sum(l.debit),0),0) balance_credit
    from public.financial_accounts a
    left join asof_lines l on l.account_code=a.account_code
    group by a.account_code,a.account_name,a.account_type
  ),
  bs_base as (
    select a.account_code,a.account_name,a.account_type,
      case
        when a.account_type='asset' then coalesce(sum(l.debit-l.credit),0)
        when a.account_type='equity' and a.normal_balance='debit' then -coalesce(sum(l.debit-l.credit),0)
        else coalesce(sum(l.credit-l.debit),0)
      end balance
    from public.financial_accounts a
    left join asof_lines l on l.account_code=a.account_code
    where a.account_type in ('asset','liability','equity') and a.account_code<>'3900'
    group by a.account_code,a.account_name,a.account_type,a.normal_balance
  ),
  net_income as (
    select coalesce(sum(
      case when account_type in ('revenue','other_income') then credit-debit
           when account_type in ('cogs','expense','other_expense') then debit-credit
           else 0 end
    ),0) value
    from asof_lines
  ),
  cash as (
    select account_code,account_name,
      coalesce(sum(debit),0) amount_in,coalesce(sum(credit),0) amount_out
    from period_lines
    where account_code in ('1110','1121','1122','1123','1124')
    group by account_code,account_name
  ),
  cash_activity as (
    select c.journal_id,c.journal_number,c.journal_date,c.description,c.source_type,
      c.account_code,c.account_name,
      case
        when bool_or(cp.account_code in ('1510','1590')) then 'Investasi'
        when bool_or(cp.account_code in ('2400','3100','3200')) then 'Pendanaan'
        when c.source_type in (
          'customer_payment','community_invoice_payment','expense','payroll_payment',
          'inventory','order_revenue','order_cogs','community_invoice','community_invoice_cogs'
        ) then 'Operasi'
        else 'Perlu klasifikasi Owner'
      end activity_type,
      sum(c.debit) amount_in,sum(c.credit) amount_out
    from period_lines c
    left join period_lines cp
      on cp.journal_id=c.journal_id
      and cp.account_code not in ('1110','1121','1122','1123','1124')
    where c.account_code in ('1110','1121','1122','1123','1124')
    group by c.journal_id,c.journal_number,c.journal_date,c.description,c.source_type,c.account_code,c.account_name
  ),
  journal_totals as (
    select journal_id,journal_number,journal_date,description,source_type,source_id,
      sum(debit) total_debit,sum(credit) total_credit
    from period_lines group by journal_id,journal_number,journal_date,description,source_type,source_id
  )
  select jsonb_build_object(
    'profit_loss',coalesce((select jsonb_agg(to_jsonb(pl) order by account_type,account_code) from pl),'[]'::jsonb),
    'trial_balance',coalesce((select jsonb_agg(to_jsonb(tb) order by account_code) from tb),'[]'::jsonb),
    'balance_sheet',coalesce((
      select jsonb_agg(to_jsonb(x) order by account_type,account_code)
      from (
        select account_code,account_name,account_type,balance from bs_base where abs(balance)>0.005
        union all
        select '3900','Laba/Rugi Berjalan','equity',value from net_income where abs(value)>0.005
      ) x
    ),'[]'::jsonb),
    'cash_flow',coalesce((
      select jsonb_agg(jsonb_build_object(
        'journal_date',journal_date,'journal_number',journal_number,
        'description',description,'source_type',source_type,
        'activity_type',activity_type,
        'account_code',account_code,'account_name',account_name,
        'amount_in',amount_in,'amount_out',amount_out,'net',amount_in-amount_out
      ) order by journal_date,journal_number,account_code) from cash_activity
    ),'[]'::jsonb),
    'general_ledger',coalesce((
      select jsonb_agg(jsonb_build_object(
        'journal_id',journal_id,'journal_number',journal_number,'journal_date',journal_date,
        'description',description,'source_type',source_type,'source_id',source_id,
        'line_number',line_number,'line_description',line_description,
        'account_code',account_code,'account_name',account_name,'debit',debit,'credit',credit
      ) order by journal_date,journal_number,line_number) from period_lines
    ),'[]'::jsonb),
    'journals',coalesce((
      select jsonb_agg(to_jsonb(journal_totals) order by journal_date,journal_number) from journal_totals
    ),'[]'::jsonb),
    'totals',jsonb_build_object(
      'revenue',coalesce((select sum(amount) from pl where account_type='revenue'),0),
      'cogs',coalesce((select sum(amount) from pl where account_type='cogs'),0),
      'expenses',coalesce((select sum(amount) from pl where account_type='expense'),0),
      'other_income',coalesce((select sum(amount) from pl where account_type='other_income'),0),
      'other_expense',coalesce((select sum(amount) from pl where account_type='other_expense'),0),
      'net_profit',coalesce((select sum(case when account_type in ('revenue','other_income') then amount else -amount end) from pl),0),
      'cash_in',coalesce((select sum(amount_in) from cash),0),
      'cash_out',coalesce((select sum(amount_out) from cash),0),
      'cash_opening',coalesce((
        select sum(l.debit-l.credit)
        from public.financial_journals j
        join public.financial_journal_lines l on l.journal_id=j.journal_id
        join public.financial_accounts a on a.account_id=l.account_id
        where j.status='posted' and j.tenant_id=public.app_current_tenant_id() and j.journal_date<p_start_date
          and a.account_code in ('1110','1121','1122','1123','1124')
      ),0),
      'cash_closing',coalesce((
        select sum(l.debit-l.credit)
        from public.financial_journals j
        join public.financial_journal_lines l on l.journal_id=j.journal_id
        join public.financial_accounts a on a.account_id=l.account_id
        where j.status='posted' and j.tenant_id=public.app_current_tenant_id() and j.journal_date<=p_end_date
          and a.account_code in ('1110','1121','1122','1123','1124')
      ),0),
      'assets',coalesce((select sum(balance) from bs_base where account_type='asset'),0),
      'liabilities',coalesce((select sum(balance) from bs_base where account_type='liability'),0),
      'equity',coalesce((select sum(balance) from bs_base where account_type='equity'),0)+(select value from net_income),
      'balance_check',
        coalesce((select sum(balance) from bs_base where account_type='asset'),0)
        - coalesce((select sum(balance) from bs_base where account_type='liability'),0)
        - coalesce((select sum(balance) from bs_base where account_type='equity'),0)
        - (select value from net_income)
    )
  ) into v_result;

  return v_result;
end;
$$;

commit;
