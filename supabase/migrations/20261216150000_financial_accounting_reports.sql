-- ONPOINT accounting reports, operational posting, period controls and expense payment method.
-- ONPOINT accounting reports, operational posting, period controls and expense payment method.

begin;

alter table public.expenses
  add column if not exists payment_method text;

alter table public.orders
  add column if not exists financial_revenue_date date,
  add column if not exists financial_revenue_amount numeric(14,2),
  add column if not exists financial_revenue_exempt boolean not null default false;

-- Existing completed orders belong to the pre-2027 history and must not be re-recognized by a later edit.
update public.orders
set financial_revenue_exempt=true
where status='Selesai / Lunas' and financial_revenue_date is null;

create or replace function public.financial_stamp_order_revenue_date()
returns trigger
language plpgsql
set search_path = public, pg_temp
as $
begin
  if new.status='Selesai / Lunas' and new.financial_revenue_date is null and new.financial_revenue_exempt is not true then
    if tg_op='INSERT' or (tg_op='UPDATE' and old.status is distinct from new.status) then
      new.financial_revenue_date:=(now() at time zone 'Asia/Jakarta')::date;
      new.financial_revenue_amount:=coalesce(new.total_price,0);
    end if;
  end if;
  return new;
end;
$;

drop trigger if exists financial_stamp_order_revenue_date_trg on public.orders;
create trigger financial_stamp_order_revenue_date_trg
before insert or update of status on public.orders
for each row execute function public.financial_stamp_order_revenue_date();

-- Enforce one active opening-balance journal at the database level.
-- The UI also uses a fixed source_id, but this index protects direct RPC/concurrent calls.
create unique index if not exists financial_journals_single_opening_balance_idx
  on public.financial_journals(source_type)
  where source_type='opening_balance' and status<>'void';

alter table public.financial_journals
  drop constraint if exists financial_journals_source_type_check;
alter table public.financial_journals
  add constraint financial_journals_source_type_check check (
    source_type in (
      'manual','opening_balance','order_revenue','order_cogs','customer_payment','expense',
      'payroll','payroll_payment','community_invoice','community_invoice_cogs','community_invoice_payment',
      'inventory','fixed_asset','adjustment','reversal','year_end_closing'
    )
  );

insert into public.financial_accounts
  (account_code,account_name,account_type,normal_balance,parent_code,is_system,description)
values
  ('1121','Bank BCA','asset','debit','1120',true,'Saldo rekening BCA ONPOINT.'),
  ('1122','Bank Mandiri','asset','debit','1120',true,'Saldo rekening Mandiri ONPOINT.'),
  ('1123','Bank BRI','asset','debit','1120',true,'Saldo rekening BRI ONPOINT.'),
  ('1124','Bank QRIS','asset','debit','1120',true,'Dana masuk melalui QRIS.'),
  ('1390','Penyesuaian Biaya Produksi','asset','debit','1300',true,'Akun penampung penyesuaian biaya produksi jika diperlukan.')
on conflict (account_code) do nothing;

-- 3900 is a computed presentation line for current-year earnings, not a direct posting account.
update public.financial_accounts set is_active=false where account_code='3900';

create index if not exists expenses_financial_date_status_idx
  on public.expenses(date,status);
create index if not exists payments_financial_date_idx
  on public.payments(date,order_id);
create index if not exists payroll_payments_financial_date_idx
  on public.payroll_payments(payment_date,payroll_item_id);
create index if not exists community_invoices_financial_date_idx
  on public.community_invoices(issued_at,status);
create index if not exists community_invoice_payments_financial_date_idx
  on public.community_invoice_payments(payment_date,invoice_id);

create or replace function public.financial_journal_guard()
returns trigger
language plpgsql
set search_path = public, pg_temp
as $$
declare
  v_count integer;
  v_debit numeric(18,2);
  v_credit numeric(18,2);
begin
  if tg_op = 'DELETE' then
    if old.status='posted' then
      raise exception 'Jurnal posted tidak dapat dihapus. Buat jurnal pembalik/penyesuaian.';
    end if;
    return old;
  end if;

  if tg_op = 'INSERT' then
    if new.status <> 'draft' then
      raise exception 'Jurnal harus dibuat sebagai draft sebelum diposting.';
    end if;
    if new.source_type = 'opening_balance' then
      if new.journal_date <> date '2026-12-31' then
        raise exception 'Saldo awal harus bertanggal 31 Desember 2026.';
      end if;
    elsif new.journal_date < date '2027-01-01' then
      raise exception 'Pembukuan resmi dimulai 1 Januari 2027. Transaksi sebelum tanggal tersebut masuk saldo awal.';
    end if;
    return new;
  end if;

  if old.status = 'posted' then
    raise exception 'Jurnal posted tidak dapat diedit atau dihapus. Buat jurnal pembalik/penyesuaian.';
  end if;

  if new.status = 'posted' then
    if new.source_type = 'opening_balance' then
      if new.journal_date <> date '2026-12-31' then
        raise exception 'Saldo awal harus bertanggal 31 Desember 2026.';
      end if;
    elsif new.journal_date < date '2027-01-01' then
      raise exception 'Jurnal operasional hanya boleh diposting mulai 1 Januari 2027.';
    end if;

    if exists (
      select 1 from public.financial_period_closures c
      where c.status = 'closed'
        and new.journal_date between c.period_start and c.period_end
    ) then
      raise exception 'Periode keuangan sudah ditutup. Buka kembali periode sebelum posting.';
    end if;

    select count(*),coalesce(sum(debit),0),coalesce(sum(credit),0)
      into v_count,v_debit,v_credit
    from public.financial_journal_lines
    where journal_id=new.journal_id;

    if v_count < 2 then
      raise exception 'Jurnal minimal harus memiliki dua baris akun.';
    end if;
    if abs(v_debit-v_credit) > 0.01 then
      raise exception 'Jurnal tidak seimbang. Debit % dan kredit %.',v_debit,v_credit;
    end if;
  end if;
  return new;
end;
$$;

drop trigger if exists financial_journal_guard_trg on public.financial_journals;
create trigger financial_journal_guard_trg
before insert or update or delete on public.financial_journals
for each row execute function public.financial_journal_guard();

create or replace function public.financial_journal_line_guard()
returns trigger
language plpgsql
set search_path = public, pg_temp
as $$
declare
  v_status text;
  v_date date;
  v_old_status text;
  v_old_date date;
begin
  if tg_op = 'UPDATE' then
    select status,journal_date into v_old_status,v_old_date
    from public.financial_journals where journal_id=old.journal_id;
    if v_old_status is distinct from 'draft' then
      raise exception 'Baris jurnal posted tidak dapat dipindahkan atau diubah.';
    end if;
    if exists (
      select 1 from public.financial_period_closures c
      where c.status='closed' and v_old_date between c.period_start and c.period_end
    ) then
      raise exception 'Periode keuangan asal sudah ditutup.';
    end if;
  end if;

  if tg_op = 'DELETE' then
    select status,journal_date into v_status,v_date
    from public.financial_journals where journal_id=old.journal_id;
  else
    select status,journal_date into v_status,v_date
    from public.financial_journals where journal_id=new.journal_id;
  end if;

  if v_status is distinct from 'draft' then
    raise exception 'Baris jurnal hanya dapat diubah ketika jurnal masih draft.';
  end if;
  if exists (
    select 1 from public.financial_period_closures c
    where c.status='closed' and v_date between c.period_start and c.period_end
  ) then
    raise exception 'Periode keuangan sudah ditutup.';
  end if;

  if tg_op = 'DELETE' then return old; end if;
  return new;
end;
$$;

drop trigger if exists financial_journal_line_guard_trg on public.financial_journal_lines;
create trigger financial_journal_line_guard_trg
before insert or update or delete on public.financial_journal_lines
for each row execute function public.financial_journal_line_guard();

create or replace function public.financial_create_journal(
  p_journal_date date,
  p_description text,
  p_source_type text,
  p_source_id text,
  p_lines jsonb,
  p_status text default 'posted'
)
returns uuid
language plpgsql
set search_path = public, auth, pg_temp
as $$
declare
  v_journal_id uuid;
  v_existing_id uuid;
  v_account_id uuid;
  v_account_type text;
  v_line jsonb;
  v_debit numeric(18,2);
  v_credit numeric(18,2);
  v_total_debit numeric(18,2):=0;
  v_total_credit numeric(18,2):=0;
  v_count integer:=0;
  v_number text;
begin
  if not exists (
    select 1 from public.users u
    where u.auth_user_id=auth.uid() and lower(u.role)='owner' and u.active=true
  ) then
    raise exception 'Hanya Owner yang dapat membuat jurnal.';
  end if;
  if p_journal_date is null or length(trim(coalesce(p_description,'')))=0 then
    raise exception 'Tanggal dan keterangan jurnal wajib diisi.';
  end if;
  if p_status not in ('draft','posted') then
    raise exception 'Status jurnal tidak valid.';
  end if;
  if p_source_type='year_end_closing' then
    raise exception 'Jurnal penutupan tahun hanya dapat dibuat melalui proses Tutup Tahun Buku.';
  end if;
  if coalesce(jsonb_typeof(p_lines),'') <> 'array' then
    raise exception 'Baris jurnal harus berupa daftar.';
  end if;
  if jsonb_array_length(p_lines)<2 then
    raise exception 'Jurnal minimal memiliki dua baris akun.';
  end if;
  if p_source_type='opening_balance' then
    if p_journal_date <> date '2026-12-31' then
      raise exception 'Saldo awal harus bertanggal 31 Desember 2026.';
    end if;
  elsif p_journal_date < date '2027-01-01' then
    raise exception 'Jurnal operasional hanya boleh dibuat mulai 1 Januari 2027.';
  end if;

  if p_source_id is not null then
    select journal_id into v_existing_id
    from public.financial_journals
    where source_type=p_source_type and source_id=p_source_id and status<>'void'
    limit 1;
    if found then return v_existing_id; end if;
  end if;

  v_number := 'FIN-' || to_char(p_journal_date,'YYYYMMDD') || '-' ||
              upper(substr(replace(gen_random_uuid()::text,'-',''),1,8));

  insert into public.financial_journals(
    journal_number,journal_date,description,source_type,source_id,status,created_by
  ) values (
    v_number,p_journal_date,trim(p_description),p_source_type,p_source_id,'draft',auth.uid()
  ) returning journal_id into v_journal_id;

  for v_line in select value from jsonb_array_elements(p_lines) loop
    v_debit := coalesce(nullif(v_line->>'debit','')::numeric,0);
    v_credit := coalesce(nullif(v_line->>'credit','')::numeric,0);
    if v_debit < 0 or v_credit < 0 or (v_debit>0 and v_credit>0) then
      raise exception 'Nilai debit/kredit baris jurnal tidak valid.';
    end if;
    if v_debit=0 and v_credit=0 then continue; end if;

    select a.account_id,a.account_type into v_account_id,v_account_type
    from public.financial_accounts a
    where a.account_code=trim(coalesce(v_line->>'account_code',''))
      and a.is_active=true
      and not exists(select 1 from public.financial_accounts child where child.parent_code=a.account_code);
    if not found then
      raise exception 'Akun % tidak ditemukan atau tidak aktif.',v_line->>'account_code';
    end if;
    if p_source_type='opening_balance' and (v_account_type not in ('asset','liability','equity') or v_line->>'account_code'='3900') then
      raise exception 'Saldo awal hanya boleh memakai akun Neraca rincian. Gunakan akun 3300 untuk saldo laba awal, bukan akun 3900.';
    end if;

    insert into public.financial_journal_lines(
      journal_id,line_number,account_id,line_description,debit,credit
    ) values (
      v_journal_id,v_count+1,v_account_id,
      nullif(trim(coalesce(v_line->>'description','')),''),
      v_debit,v_credit
    );
    v_count:=v_count+1;
    v_total_debit:=v_total_debit+v_debit;
    v_total_credit:=v_total_credit+v_credit;
  end loop;

  if v_count<2 or abs(v_total_debit-v_total_credit)>0.01 then
    raise exception 'Jurnal tidak seimbang. Debit % dan kredit %.',v_total_debit,v_total_credit;
  end if;

  if p_status='posted' then
    update public.financial_journals
    set status='posted',posted_at=now(),posted_by=auth.uid(),updated_at=now()
    where journal_id=v_journal_id;
  end if;
  return v_journal_id;
end;
$$;

revoke all on function public.financial_create_journal(date,text,text,text,jsonb,text) from public,anon;
grant execute on function public.financial_create_journal(date,text,text,text,jsonb,text) to authenticated;

alter table public.financial_period_closures
  add column if not exists closure_type text not null default 'period';
alter table public.financial_period_closures
  drop constraint if exists financial_period_closures_type_check;
alter table public.financial_period_closures
  add constraint financial_period_closures_type_check check (closure_type in ('period','fiscal_year'));

-- Annual close zeroes temporary P&L accounts and transfers the net result into retained earnings (3300).
-- The fiscal-year lock is permanent; later corrections must be posted in a subsequent open period.
create or replace function public.financial_close_fiscal_year(
  p_year integer,
  p_notes text default null
)
returns jsonb
language plpgsql
set search_path = public, auth, pg_temp
as $
declare
  v_start date;
  v_end date;
  v_net_debit numeric(18,2):=0;
  v_net_profit numeric(18,2):=0;
  v_lines jsonb:='[]'::jsonb;
  v_journal_id uuid;
  v_closure_id uuid;
  v_description text;
  v_number text;
  v_line jsonb;
  v_account_id uuid;
  v_debit numeric(18,2);
  v_credit numeric(18,2);
  v_total_debit numeric(18,2):=0;
  v_total_credit numeric(18,2):=0;
  v_line_count integer:=0;
begin
  if not exists(
    select 1 from public.users u
    where u.auth_user_id=auth.uid() and lower(u.role)='owner' and u.active=true
  ) then
    raise exception 'Hanya Owner yang dapat menutup tahun buku.';
  end if;
  if p_year is null or p_year<2027 then
    raise exception 'Tahun buku resmi dimulai pada 2027.';
  end if;
  v_start:=make_date(p_year,1,1);
  v_end:=make_date(p_year,12,31);
  if v_end>(now() at time zone 'Asia/Jakarta')::date then
    raise exception 'Tahun buku belum berakhir. Penutupan hanya dapat dilakukan setelah 31 Desember tahun tersebut.';
  end if;
  if not exists(
    select 1 from public.financial_journals j
    where j.source_type='opening_balance' and j.status='posted'
  ) then
    raise exception 'Saldo awal per 31 Desember 2026 harus diposting sebelum penutupan tahun buku.';
  end if;
  if p_year>2027 and not exists(
    select 1 from public.financial_period_closures c
    where c.closure_type='fiscal_year' and c.status='closed'
      and c.period_start=make_date(p_year-1,1,1)
      and c.period_end=make_date(p_year-1,12,31)
  ) then
    raise exception 'Tutup tahun buku sebelumnya terlebih dahulu agar saldo laba tidak terakumulasi ganda.';
  end if;
  if exists(
    select 1 from public.financial_period_closures c
    where c.closure_type='fiscal_year' and c.period_start=v_start
  ) then
    raise exception 'Tahun buku ini sudah pernah ditutup.';
  end if;
  if exists(
    select 1 from public.financial_period_closures c
    where c.status='closed' and v_end between c.period_start and c.period_end
  ) then
    raise exception 'Tanggal 31 Desember masih berada dalam periode yang terkunci. Buka kembali periode Desember sebelum menjalankan penutupan tahun.';
  end if;
  if exists(
    select 1 from public.financial_journals j
    where j.status='draft' and j.journal_date between v_start and v_end
  ) then
    raise exception 'Masih ada jurnal draft pada tahun buku ini. Selesaikan atau batalkan sebelum penutupan.';
  end if;

  select coalesce(sum(l.debit-l.credit),0)
    into v_net_debit
  from public.financial_journals j
  join public.financial_journal_lines l on l.journal_id=j.journal_id
  join public.financial_accounts a on a.account_id=l.account_id
  where j.status='posted'
    and j.journal_date between v_start and v_end
    and a.account_type in ('revenue','other_income','cogs','expense','other_expense');
  v_net_profit:=-v_net_debit;

  select coalesce(jsonb_agg(jsonb_build_object(
    'account_code',x.account_code,
    'description','Penutupan saldo akun sementara tahun '||p_year,
    'debit',greatest(-x.net_debit,0),
    'credit',greatest(x.net_debit,0)
  ) order by x.account_code),'[]'::jsonb)
  into v_lines
  from (
    select a.account_code,coalesce(sum(l.debit-l.credit),0) net_debit
    from public.financial_accounts a
    join public.financial_journals j on j.status='posted' and j.journal_date between v_start and v_end
    join public.financial_journal_lines l on l.journal_id=j.journal_id and l.account_id=a.account_id
    where a.account_type in ('revenue','other_income','cogs','expense','other_expense')
      and not exists(select 1 from public.financial_accounts child where child.parent_code=a.account_code)
    group by a.account_code
    having abs(sum(l.debit-l.credit))>0.005
  ) x;

  if abs(v_net_profit)>0.005 then
    v_lines:=v_lines||jsonb_build_array(jsonb_build_object(
      'account_code','3300',
      'description','Pemindahan laba/rugi bersih tahun buku '||p_year,
      'debit',greatest(-v_net_profit,0),
      'credit',greatest(v_net_profit,0)
    ));
  end if;

  if jsonb_array_length(v_lines)>0 then
    if exists(
      select 1 from public.financial_journals j
      where j.source_type='year_end_closing' and j.source_id='YEAR-END-'||p_year and j.status<>'void'
    ) then
      raise exception 'Jurnal penutupan tahun buku sudah ada. Periksa jurnal dan status penutupan sebelum melanjutkan.';
    end if;
    v_description:='Jurnal penutupan tahun buku '||p_year;
    v_number:='FIN-'||to_char(v_end,'YYYYMMDD')||'-'||upper(substr(replace(gen_random_uuid()::text,'-',''),1,8));
    insert into public.financial_journals(
      journal_number,journal_date,description,source_type,source_id,status,created_by
    ) values (
      v_number,v_end,v_description,'year_end_closing','YEAR-END-'||p_year,'draft',auth.uid()
    ) returning journal_id into v_journal_id;

    for v_line in select value from jsonb_array_elements(v_lines) loop
      v_debit:=coalesce(nullif(v_line->>'debit','')::numeric,0);
      v_credit:=coalesce(nullif(v_line->>'credit','')::numeric,0);
      if v_debit<0 or v_credit<0 or (v_debit>0 and v_credit>0) or (v_debit=0 and v_credit=0) then
        raise exception 'Baris jurnal penutupan tidak valid.';
      end if;
      select a.account_id into v_account_id
      from public.financial_accounts a
      where a.account_code=trim(coalesce(v_line->>'account_code',''))
        and a.is_active=true
        and not exists(select 1 from public.financial_accounts child where child.parent_code=a.account_code);
      if not found then raise exception 'Akun penutupan % tidak ditemukan atau tidak aktif.',v_line->>'account_code'; end if;
      insert into public.financial_journal_lines(
        journal_id,line_number,account_id,line_description,debit,credit
      ) values (
        v_journal_id,v_line_count+1,v_account_id,
        nullif(trim(coalesce(v_line->>'description','')),''),v_debit,v_credit
      );
      v_line_count:=v_line_count+1;
      v_total_debit:=v_total_debit+v_debit;
      v_total_credit:=v_total_credit+v_credit;
    end loop;
    if v_line_count<2 or abs(v_total_debit-v_total_credit)>0.01 then
      raise exception 'Jurnal penutupan tidak seimbang. Debit % dan kredit %.',v_total_debit,v_total_credit;
    end if;
    update public.financial_journals
    set status='posted',posted_at=now(),posted_by=auth.uid(),updated_at=now()
    where journal_id=v_journal_id;
  end if;

  insert into public.financial_period_closures(
    period_start,period_end,closure_type,notes,closed_by
  ) values (
    v_start,v_end,'fiscal_year',nullif(trim(coalesce(p_notes,'')),''),auth.uid()
  ) returning closure_id into v_closure_id;

  return jsonb_build_object(
    'closure_id',v_closure_id,
    'closing_journal_id',v_journal_id,
    'fiscal_year',p_year,
    'net_profit_transferred',v_net_profit,
    'closing_journal_created',v_journal_id is not null
  );
end;
$;

revoke all on function public.financial_close_fiscal_year(integer,text) from public,anon;
grant execute on function public.financial_close_fiscal_year(integer,text) to authenticated;

create or replace function public.financial_close_period(
  p_period_start date,
  p_period_end date,
  p_notes text default null
)
returns uuid
language plpgsql
set search_path = public, auth, pg_temp
as $$
declare v_id uuid;
begin
  if not exists(select 1 from public.users u where u.auth_user_id=auth.uid() and lower(u.role)='owner' and u.active=true) then
    raise exception 'Hanya Owner yang dapat menutup periode.';
  end if;
  if p_period_start is null or p_period_end is null or p_period_end<p_period_start or p_period_start<date '2027-01-01' then
    raise exception 'Periode resmi harus dimulai pada atau setelah 1 Januari 2027 dan memiliki rentang tanggal valid.';
  end if;
  if exists(select 1 from public.financial_journals j where j.status='draft' and j.journal_date between p_period_start and p_period_end) then
    raise exception 'Masih ada jurnal draft pada periode ini.';
  end if;
  if exists(select 1 from public.financial_period_closures c where c.status='closed' and daterange(c.period_start,c.period_end,'[]') && daterange(p_period_start,p_period_end,'[]')) then
    raise exception 'Rentang periode bertabrakan dengan periode yang sudah ditutup.';
  end if;
  insert into public.financial_period_closures(period_start,period_end,notes,closed_by)
  values(p_period_start,p_period_end,nullif(trim(coalesce(p_notes,'')),''),auth.uid())
  returning closure_id into v_id;
  return v_id;
end;
$$;

create or replace function public.financial_reopen_period(
  p_closure_id uuid,
  p_reason text
)
returns void
language plpgsql
set search_path = public, auth, pg_temp
as $$
begin
  if not exists(select 1 from public.users u where u.auth_user_id=auth.uid() and lower(u.role)='owner' and u.active=true) then
    raise exception 'Hanya Owner yang dapat membuka kembali periode.';
  end if;
  if length(trim(coalesce(p_reason,'')))=0 then
    raise exception 'Alasan pembukaan periode wajib diisi.';
  end if;
  if exists(select 1 from public.financial_period_closures where closure_id=p_closure_id and closure_type='fiscal_year') then
    raise exception 'Tahun buku yang sudah ditutup tidak dapat dibuka kembali. Koreksi dilakukan melalui jurnal penyesuaian pada periode berikutnya.';
  end if;
  update public.financial_period_closures
  set status='reopened',notes=concat_ws(E'\n',notes,'Dibuka kembali: '||trim(p_reason)),
      reopened_by=auth.uid(),reopened_at=now()
  where closure_id=p_closure_id and status='closed';
  if not found then raise exception 'Periode tidak ditemukan atau sudah dibuka.'; end if;
end;
$$;

revoke all on function public.financial_close_period(date,date,text) from public,anon;
grant execute on function public.financial_close_period(date,date,text) to authenticated;
revoke all on function public.financial_reopen_period(uuid,text) from public,anon;
grant execute on function public.financial_reopen_period(uuid,text) to authenticated;

create or replace function public.financial_cash_account(p_method text)
returns text
language sql
immutable
as $$
  select case
    when lower(coalesce(p_method,'')) like '%bca%' then '1121'
    when lower(coalesce(p_method,'')) like '%mandiri%' then '1122'
    when lower(coalesce(p_method,'')) like '%bri%' then '1123'
    when lower(coalesce(p_method,'')) like '%qris%' then '1124'
    when lower(coalesce(p_method,'')) like '%cash%' or lower(coalesce(p_method,'')) like '%tunai%' then '1110'
    else null
  end;
$$;

create or replace function public.financial_sync_operational_transactions(
  p_start_date date,
  p_end_date date
)
returns jsonb
language plpgsql
set search_path = public, auth, pg_temp
as $$
declare
  r record;
  v_cash_code text;
  v_expense_code text;
  v_ar_part numeric(18,2);
  v_advance_part numeric(18,2);
  v_prior_paid numeric(18,2);
  v_received numeric(18,2);
  v_total numeric(18,2);
  v_fabric numeric(18,2);
  v_sew numeric(18,2);
  v_other numeric(18,2);
  v_hpp numeric(18,2);
  v_item_count integer;
  v_snapshot_count integer;
  v_invoice_count integer;
  v_complete_count integer;
  v_lines jsonb;
  v_created integer:=0;
  v_skipped jsonb:='[]'::jsonb;
  v_skipped_count integer:=0;
  v_id uuid;
begin
  if not exists(select 1 from public.users u where u.auth_user_id=auth.uid() and lower(u.role)='owner' and u.active=true) then
    raise exception 'Hanya Owner yang dapat menyinkronkan jurnal.';
  end if;
  if p_start_date<>date '2027-01-01' or p_end_date is null or p_end_date<p_start_date then
    raise exception 'Sinkronisasi buku resmi harus dimulai 1 Januari 2027 dan memiliki tanggal akhir yang valid.';
  end if;

  -- Regular customer payments: cash/bank against customer advances, or receivables after revenue recognition.
  for r in
    select p.*,o.total_price,o.financial_revenue_date
    from public.payments p
    left join public.orders o on o.order_id=p.order_id
    where (coalesce(p.date,p.created_at) at time zone 'Asia/Jakarta')::date between p_start_date and p_end_date
      and (o.financial_revenue_date is null
        or (coalesce(p.date,p.created_at) at time zone 'Asia/Jakarta')::date<=o.financial_revenue_date)
      and coalesce(p.amount,0)>0
      and not exists(select 1 from public.financial_journals j where j.source_type='customer_payment' and j.source_id=p.payment_id and j.status<>'void')
    order by coalesce(p.date,p.created_at),p.created_at,p.payment_id
  loop
    v_cash_code:=public.financial_cash_account(r.method);
    if v_cash_code is null then
      v_skipped_count:=v_skipped_count+1;
      if v_skipped_count<=50 then v_skipped:=v_skipped||jsonb_build_array(jsonb_build_object('source','customer_payment','id',r.payment_id,'reason','Metode pembayaran belum dipetakan ke akun kas/bank.')); end if;
      continue;
    end if;
    v_ar_part:=0;
    v_advance_part:=coalesce(r.amount,0);
    if exists(
      select 1 from public.financial_journals j
      where j.source_type='order_revenue' and j.source_id=r.order_id
        and j.status='posted'
        and j.journal_date<=(coalesce(r.date,r.created_at) at time zone 'Asia/Jakarta')::date
    ) then
      select coalesce(sum(l.debit-l.credit),0) into v_prior_paid
      from public.financial_journal_lines l
      join public.financial_journals j on j.journal_id=l.journal_id
      join public.financial_accounts a on a.account_id=l.account_id
      left join public.payments p2 on j.source_type='customer_payment' and p2.payment_id=j.source_id
      where a.account_code='1200' and j.status='posted'
        and j.journal_date<=(coalesce(r.date,r.created_at) at time zone 'Asia/Jakarta')::date
        and ((j.source_type='order_revenue' and j.source_id=r.order_id)
          or (j.source_type='customer_payment' and p2.order_id=r.order_id));
      v_ar_part:=least(coalesce(r.amount,0),greatest(coalesce(v_prior_paid,0),0));
      v_advance_part:=greatest(coalesce(r.amount,0)-v_ar_part,0);
    end if;
    v_lines:=jsonb_build_array(
      jsonb_build_object('account_code',v_cash_code,'debit',coalesce(r.amount,0),'credit',0,'description','Penerimaan pembayaran'),
      jsonb_build_object('account_code','1200','debit',0,'credit',v_ar_part,'description','Pelunasan piutang pelanggan'),
      jsonb_build_object('account_code','2300','debit',0,'credit',v_advance_part,'description','Uang muka pelanggan')
    );
    perform public.financial_create_journal(
      (coalesce(r.date,r.created_at) at time zone 'Asia/Jakarta')::date,
      'Pembayaran order '||r.order_id||' ('||coalesce(r.method,'')||')',
      'customer_payment',r.payment_id,v_lines,'posted'
    );
    v_created:=v_created+1;
  end loop;

  -- Approved expenses. Production costs are accumulated in work-in-process; other categories are operating expenses.
  for r in
    select e.*,
      case
        when e.category in ('Biaya Produksi Pembuatan Kaos','Biaya Produksi Sablon DTF','Biaya Produksi Sablon Manual','Biaya Produksi Print Press Jersey') then '1320'
        when e.category='Transportasi' then '6300'
        when e.category='Konsumsi' then '6500'
        when e.category in ('Pengeluaran Lainnya','Lain-Lain') then '6900'
        else null
      end as debit_code
    from public.expenses e
    where e.status='Approved'
      and (coalesce(e.date,e.created_at) at time zone 'Asia/Jakarta')::date between p_start_date and p_end_date
      and coalesce(e.amount,0)>0
      and not exists(select 1 from public.financial_journals j where j.source_type='expense' and j.source_id=e.expense_id and j.status<>'void')
    order by coalesce(e.date,e.created_at),e.expense_id
  loop
    v_cash_code:=public.financial_cash_account(r.payment_method);
    if v_cash_code is null or r.debit_code is null then
      v_skipped_count:=v_skipped_count+1;
      if v_skipped_count<=50 then v_skipped:=v_skipped||jsonb_build_array(jsonb_build_object('source','expense','id',r.expense_id,'reason',case when v_cash_code is null then 'Metode pembayaran belum dipetakan.' else 'Kategori biaya belum memiliki akun.' end)); end if;
      continue;
    end if;
    v_lines:=jsonb_build_array(
      jsonb_build_object('account_code',r.debit_code,'debit',r.amount,'credit',0,'description',coalesce(r.category,'Biaya')),
      jsonb_build_object('account_code',v_cash_code,'debit',0,'credit',r.amount,'description','Pembayaran biaya')
    );
    perform public.financial_create_journal(
      coalesce(r.date,r.created_at)::date,
      coalesce(r.description,r.category,'Pengeluaran'),
      'expense',r.expense_id,v_lines,'posted'
    );
    v_created:=v_created+1;
  end loop;

  -- Payroll accrual from closed payroll periods.
  for r in
    select pi.*,pp.end_date
    from public.payroll_items pi
    join public.payroll_periods pp on pp.period_id=pi.period_id
    where pp.status='CLOSED' and pp.end_date between p_start_date and p_end_date
      and coalesce(pi.gross_amount,0)>0
      and not exists(select 1 from public.financial_journals j where j.source_type='payroll' and j.source_id=pi.payroll_item_id and j.status<>'void')
    order by pp.end_date,pi.payroll_item_id
  loop
    v_expense_code:=case when r.division in ('Jahit','Sablon') then '1320' else '6600' end;
    v_lines:=jsonb_build_array(
      jsonb_build_object('account_code',v_expense_code,'debit',r.gross_amount,'credit',0,'description','Upah '||coalesce(r.division,'Karyawan')),
      jsonb_build_object('account_code','2200','debit',0,'credit',r.gross_amount,'description','Utang upah')
    );
    perform public.financial_create_journal(
      r.end_date,
      'Akrual upah '||coalesce(r.employee_name,'Karyawan')||' · '||r.period_id,
      'payroll',r.payroll_item_id,v_lines,'posted'
    );
    v_created:=v_created+1;
  end loop;

  -- Payroll payments settle the accrued wage payable.
  for r in
    select pp.*
    from public.payroll_payments pp
    where (pp.payment_date at time zone 'Asia/Jakarta')::date between p_start_date and p_end_date
      and pp.amount>0
      and not exists(select 1 from public.financial_journals j where j.source_type='payroll_payment' and j.source_id=pp.payment_id and j.status<>'void')
    order by pp.payment_date,pp.created_at,pp.payment_id
  loop
    v_cash_code:=public.financial_cash_account(r.method);
    if v_cash_code is null then
      v_skipped_count:=v_skipped_count+1;
      if v_skipped_count<=50 then v_skipped:=v_skipped||jsonb_build_array(jsonb_build_object('source','payroll_payment','id',r.payment_id,'reason','Metode pembayaran belum dipetakan.')); end if;
      continue;
    end if;
    v_lines:=jsonb_build_array(
      jsonb_build_object('account_code','2200','debit',r.amount,'credit',0,'description','Pembayaran utang upah'),
      jsonb_build_object('account_code',v_cash_code,'debit',0,'credit',r.amount,'description','Kas/bank keluar')
    );
    perform public.financial_create_journal(
      (r.payment_date at time zone 'Asia/Jakarta')::date,
      'Pembayaran upah '||r.payroll_item_id,
      'payroll_payment',r.payment_id,v_lines,'posted'
    );
    v_created:=v_created+1;
  end loop;

  -- Post community invoice prepayments before revenue recognition so the revenue journal can clear the advance.
  for r in
    select p.*
    from public.community_invoice_payments p
    join public.community_invoices i on i.invoice_id=p.invoice_id
    where p.payment_date<(i.issued_at at time zone 'Asia/Jakarta')::date
      and p.payment_date between p_start_date and p_end_date
      and p.amount>0
      and not exists(
        select 1 from public.financial_journals j
        where j.source_type='community_invoice_payment'
          and j.source_id=p.payment_id::text and j.status<>'void'
      )
    order by p.payment_date,p.created_at,p.payment_id
  loop
    v_cash_code:=public.financial_cash_account(r.method);
    if v_cash_code is null then
      v_skipped_count:=v_skipped_count+1;
      if v_skipped_count<=50 then
        v_skipped:=v_skipped||jsonb_build_array(jsonb_build_object(
          'source','community_invoice_payment','id',r.payment_id,
          'reason','Metode pembayaran uang muka invoice komunitas belum dipetakan.'
        ));
      end if;
      continue;
    end if;
    v_lines:=jsonb_build_array(
      jsonb_build_object('account_code',v_cash_code,'debit',r.amount,'credit',0,'description','Penerimaan uang muka invoice komunitas'),
      jsonb_build_object('account_code','2300','debit',0,'credit',r.amount,'description','Uang muka invoice komunitas')
    );
    perform public.financial_create_journal(
      r.payment_date,
      'Uang muka invoice komunitas '||r.invoice_id::text,
      'community_invoice_payment',r.payment_id::text,v_lines,'posted'
    );
    v_created:=v_created+1;
  end loop;

  -- Community invoices recognize revenue. Cost of goods is posted separately so an incomplete HPP snapshot can be completed later.
  for r in
    select i.*
    from public.community_invoices i
    where (i.issued_at at time zone 'Asia/Jakarta')::date between p_start_date and p_end_date
      and i.status not in ('VOID','CANCELLED','CANCELED','DRAFT')
      and i.total_amount>0
      and not exists(select 1 from public.financial_journals j where j.source_type='community_invoice' and j.source_id=i.invoice_id::text and j.status<>'void')
    order by i.issued_at,i.invoice_id
  loop
    -- Apply customer prepayments received on/before invoice recognition; remaining amount becomes receivable.
    select coalesce(sum(p.amount),0) into v_received
    from public.community_invoice_payments p
    where p.invoice_id=r.invoice_id
      and p.payment_date<=(r.issued_at at time zone 'Asia/Jakarta')::date
      and (
        p.payment_date<date '2027-01-01'
        or exists(
          select 1 from public.financial_journals pj
          where pj.source_type='community_invoice_payment'
            and pj.source_id=p.payment_id::text
            and pj.status='posted'
        )
      );

    v_total:=coalesce(r.total_amount,0);
    v_advance_part:=least(v_total,coalesce(v_received,0));
    v_ar_part:=greatest(v_total-v_advance_part,0);
    v_lines:=jsonb_build_array(
      jsonb_build_object('account_code','2300','debit',v_advance_part,'credit',0,'description','Pengakuan uang muka invoice komunitas'),
      jsonb_build_object('account_code','1200','debit',v_ar_part,'credit',0,'description','Piutang sisa invoice komunitas'),
      jsonb_build_object('account_code','4100','debit',0,'credit',v_total,'description','Pendapatan proyek komunitas')
    );
    perform public.financial_create_journal(
      (r.issued_at at time zone 'Asia/Jakarta')::date,
      'Pendapatan invoice komunitas '||r.invoice_number,
      'community_invoice',r.invoice_id::text,v_lines,'posted'
    );
    v_created:=v_created+1;
  end loop;

  -- Community invoice HPP can be posted later when every billed item has a complete snapshot.
  for r in
    select i.*
    from public.community_invoices i
    where (i.issued_at at time zone 'Asia/Jakarta')::date between p_start_date and p_end_date
      and i.status not in ('VOID','CANCELLED','CANCELED','DRAFT')
      and exists(select 1 from public.financial_journals j where j.source_type='community_invoice' and j.source_id=i.invoice_id::text and j.status='posted')
      and not exists(select 1 from public.financial_journals j where j.source_type='community_invoice_cogs' and j.source_id=i.invoice_id::text and j.status<>'void')
    order by i.issued_at,i.invoice_id
  loop
    select count(*),
      count(*) filter(where coalesce((d.hpp_snapshot->>'complete')::boolean,false)),
      coalesce(sum(coalesce((d.hpp_snapshot->'breakdown'->>'fabric_cost_per_piece')::numeric,0)*ii.quantity),0),
      coalesce(sum(coalesce((d.hpp_snapshot->'breakdown'->>'sew_cost_per_piece')::numeric,0)*ii.quantity),0),
      coalesce(sum(coalesce((d.hpp_snapshot->>'unit_hpp')::numeric,0)*ii.quantity),0)
    into v_invoice_count,v_complete_count,v_fabric,v_sew,v_hpp
    from public.community_invoice_items ii
    join public.community_deposit_items d on d.deposit_item_id=ii.deposit_item_id
    where ii.invoice_id=r.invoice_id;

    if v_invoice_count>0 and v_complete_count=v_invoice_count and v_hpp>0
       and v_fabric+v_sew<=v_hpp+0.01 then
      v_other:=greatest(v_hpp-v_fabric-v_sew,0);
      v_lines:=jsonb_build_array(
        jsonb_build_object('account_code','5100','debit',v_fabric,'credit',0,'description','HPP bahan komunitas'),
        jsonb_build_object('account_code','5200','debit',v_sew,'credit',0,'description','HPP jahit komunitas'),
        jsonb_build_object('account_code','5300','debit',v_other,'credit',0,'description','HPP produksi lainnya komunitas'),
        jsonb_build_object('account_code','1320','debit',0,'credit',v_hpp,'description','Pengurangan biaya dalam proses')
      );
      perform public.financial_create_journal(
        (r.issued_at at time zone 'Asia/Jakarta')::date,
        'HPP invoice komunitas '||r.invoice_number,
        'community_invoice_cogs',r.invoice_id::text,v_lines,'posted'
      );
      v_created:=v_created+1;
    else
      v_skipped_count:=v_skipped_count+1;
      if v_skipped_count<=50 then v_skipped:=v_skipped||jsonb_build_array(jsonb_build_object('source','community_invoice_cogs','id',r.invoice_id,'reason',case when v_complete_count<>v_invoice_count or v_invoice_count=0 then 'Snapshot HPP invoice komunitas belum lengkap; HPP belum diposting. Lengkapi HPP lalu sinkronkan ulang.' else 'Rincian HPP bahan dan jahit melebihi total HPP snapshot; periksa snapshot sebelum sinkronisasi ulang.' end)); end if;
    end if;
  end loop;

  -- Community invoice receipts settle receivables; any overpayment remains a customer advance.
  for r in
    select p.*,i.total_amount
    from public.community_invoice_payments p
    left join public.community_invoices i on i.invoice_id=p.invoice_id
    where p.payment_date between p_start_date and p_end_date
      and p.amount>0
      and not exists(select 1 from public.financial_journals j where j.source_type='community_invoice_payment' and j.source_id=p.payment_id::text and j.status<>'void')
    order by p.payment_date,p.created_at,p.payment_id
  loop
    v_cash_code:=public.financial_cash_account(r.method);
    if v_cash_code is null then
      v_skipped_count:=v_skipped_count+1;
      if v_skipped_count<=50 then v_skipped:=v_skipped||jsonb_build_array(jsonb_build_object('source','community_invoice_payment','id',r.payment_id,'reason','Metode pembayaran belum dipetakan. Gunakan BCA/Mandiri/BRI/QRIS/Tunai.')); end if;
      continue;
    end if;

    if exists(
      select 1 from public.financial_journals j
      where j.source_type='community_invoice'
        and j.source_id=r.invoice_id::text
        and j.status='posted'
        and j.journal_date<=r.payment_date
    ) then
      -- Only receivables already recognized by the payment date may be settled.
      select coalesce(sum(l.debit-l.credit),0) into v_prior_paid
      from public.financial_journal_lines l
      join public.financial_journals j on j.journal_id=l.journal_id
      join public.financial_accounts a on a.account_id=l.account_id
      left join public.community_invoice_payments p2
        on j.source_type='community_invoice_payment' and p2.payment_id::text=j.source_id
      where a.account_code='1200'
        and j.status='posted'
        and j.journal_date<=r.payment_date
        and (
          (j.source_type='community_invoice' and j.source_id=r.invoice_id::text)
          or (j.source_type='community_invoice_payment' and p2.invoice_id=r.invoice_id)
        );
      v_ar_part:=least(r.amount,greatest(coalesce(v_prior_paid,0),0));
    else
      -- A receipt before revenue recognition remains a customer advance.
      v_ar_part:=0;
    end if;
    v_advance_part:=greatest(r.amount-v_ar_part,0);
    v_lines:=jsonb_build_array(
      jsonb_build_object('account_code',v_cash_code,'debit',r.amount,'credit',0,'description','Penerimaan invoice komunitas'),
      jsonb_build_object('account_code','1200','debit',0,'credit',v_ar_part,'description','Pelunasan piutang komunitas'),
      jsonb_build_object('account_code','2300','debit',0,'credit',v_advance_part,'description','Kelebihan pembayaran pelanggan')
    );
    perform public.financial_create_journal(
      r.payment_date,
      'Pembayaran invoice komunitas '||r.invoice_id::text,
      'community_invoice_payment',r.payment_id::text,v_lines,'posted'
    );
    v_created:=v_created+1;
  end loop;

  -- Regular order revenue is recognized on its first completion date.
  for r in
    select o.*
    from public.orders o
    where o.order_type='REGULAR'
      and o.status='Selesai / Lunas'
      and o.financial_revenue_date between p_start_date and p_end_date
      and coalesce(o.financial_revenue_amount,o.total_price,0)>0
      and not exists(select 1 from public.financial_journals j where j.source_type='order_revenue' and j.source_id=o.order_id and j.status<>'void')
    order by o.financial_revenue_date,o.order_id
  loop
    select coalesce(sum(p.amount),0) into v_received
    from public.payments p
    where p.order_id=r.order_id
      and (coalesce(p.date,p.created_at) at time zone 'Asia/Jakarta')::date<=r.financial_revenue_date
      and (
        (coalesce(p.date,p.created_at) at time zone 'Asia/Jakarta')::date<date '2027-01-01'
        or exists(
          select 1 from public.financial_journals pj
          where pj.source_type='customer_payment' and pj.source_id=p.payment_id and pj.status='posted'
        )
      );

    v_total:=coalesce(r.financial_revenue_amount,r.total_price,0);
    v_ar_part:=greatest(v_total-least(v_total,v_received),0);
    v_advance_part:=least(v_total,v_received);
    v_lines:=jsonb_build_array(
      jsonb_build_object('account_code','2300','debit',v_advance_part,'credit',0,'description','Pengakuan uang muka pelanggan'),
      jsonb_build_object('account_code','1200','debit',v_ar_part,'credit',0,'description','Piutang sisa order'),
      jsonb_build_object('account_code','4100','debit',0,'credit',v_total,'description','Pendapatan order reguler')
    );
    perform public.financial_create_journal(
      r.financial_revenue_date,
      'Pengakuan pendapatan order '||r.order_id,
      'order_revenue',r.order_id,v_lines,'posted'
    );
    v_created:=v_created+1;
  end loop;

  -- Payments received after revenue recognition settle receivables, with any excess retained as customer advances.
  for r in
    select p.*,o.financial_revenue_date
    from public.payments p
    join public.orders o on o.order_id=p.order_id
    where o.financial_revenue_date is not null
      and (coalesce(p.date,p.created_at) at time zone 'Asia/Jakarta')::date>o.financial_revenue_date
      and (coalesce(p.date,p.created_at) at time zone 'Asia/Jakarta')::date between p_start_date and p_end_date
      and coalesce(p.amount,0)>0
      and not exists(
        select 1 from public.financial_journals j
        where j.source_type='customer_payment' and j.source_id=p.payment_id and j.status<>'void'
      )
    order by coalesce(p.date,p.created_at),p.created_at,p.payment_id
  loop
    v_cash_code:=public.financial_cash_account(r.method);
    if v_cash_code is null then
      v_skipped_count:=v_skipped_count+1;
      if v_skipped_count<=50 then
        v_skipped:=v_skipped||jsonb_build_array(jsonb_build_object(
          'source','customer_payment','id',r.payment_id,
          'reason','Metode pembayaran belum dipetakan ke akun kas/bank.'
        ));
      end if;
      continue;
    end if;

    select coalesce(sum(l.debit-l.credit),0) into v_prior_paid
    from public.financial_journal_lines l
    join public.financial_journals j on j.journal_id=l.journal_id
    join public.financial_accounts a on a.account_id=l.account_id
    left join public.payments p2
      on j.source_type='customer_payment' and p2.payment_id=j.source_id
    where a.account_code='1200'
      and j.status='posted'
      and j.journal_date<=(coalesce(r.date,r.created_at) at time zone 'Asia/Jakarta')::date
      and (
        (j.source_type='order_revenue' and j.source_id=r.order_id)
        or (j.source_type='customer_payment' and p2.order_id=r.order_id)
      );

    v_ar_part:=least(coalesce(r.amount,0),greatest(coalesce(v_prior_paid,0),0));
    v_advance_part:=greatest(coalesce(r.amount,0)-v_ar_part,0);
    v_lines:=jsonb_build_array(
      jsonb_build_object('account_code',v_cash_code,'debit',coalesce(r.amount,0),'credit',0,'description','Penerimaan pembayaran order'),
      jsonb_build_object('account_code','1200','debit',0,'credit',v_ar_part,'description','Pelunasan piutang pelanggan'),
      jsonb_build_object('account_code','2300','debit',0,'credit',v_advance_part,'description','Kelebihan pembayaran pelanggan')
    );
    perform public.financial_create_journal(
      (coalesce(r.date,r.created_at) at time zone 'Asia/Jakarta')::date,
      'Pembayaran order '||r.order_id||' ('||coalesce(r.method,'')||')',
      'customer_payment',r.payment_id,v_lines,'posted'
    );
    v_created:=v_created+1;
  end loop;

  -- Regular order HPP is a separate idempotent journal. If HPP was incomplete on delivery, it can be posted after the snapshot is corrected.
  for r in
    select o.*
    from public.orders o
    where o.order_type='REGULAR'
      and o.financial_revenue_date between p_start_date and p_end_date
      and exists(select 1 from public.financial_journals j where j.source_type='order_revenue' and j.source_id=o.order_id and j.status='posted')
      and not exists(select 1 from public.financial_journals j where j.source_type='order_cogs' and j.source_id=o.order_id and j.status<>'void')
    order by o.financial_revenue_date,o.order_id
  loop
    select count(*) into v_item_count from public.order_items where order_id=r.order_id;
    select count(*),
      coalesce(sum(fabric_cost_per_piece*qty),0),
      coalesce(sum(sew_cost_per_piece*qty+application_cost_per_piece*qty),0),
      coalesce(sum(total_hpp),0)
    into v_snapshot_count,v_fabric,v_sew,v_hpp
    from public.order_item_hpp_snapshots
    where order_id=r.order_id;

    if v_item_count>0 and v_snapshot_count=v_item_count and v_hpp>0
       and v_fabric+v_sew<=v_hpp+0.01 then
      v_other:=greatest(v_hpp-v_fabric-v_sew,0);
      v_lines:=jsonb_build_array(
        jsonb_build_object('account_code','5100','debit',v_fabric,'credit',0,'description','HPP bahan baku'),
        jsonb_build_object('account_code','5200','debit',v_sew,'credit',0,'description','HPP jahit dan aplikasi'),
        jsonb_build_object('account_code','5300','debit',v_other,'credit',0,'description','HPP maklon, kemasan, overhead dan finishing'),
        jsonb_build_object('account_code','1320','debit',0,'credit',v_hpp,'description','Pengurangan biaya dalam proses')
      );
      perform public.financial_create_journal(
        r.financial_revenue_date,
        'HPP order '||r.order_id,
        'order_cogs',r.order_id,v_lines,'posted'
      );
      v_created:=v_created+1;
    else
      v_skipped_count:=v_skipped_count+1;
      if v_skipped_count<=50 then v_skipped:=v_skipped||jsonb_build_array(jsonb_build_object('source','order_cogs','id',r.order_id,'reason',case when v_snapshot_count<>v_item_count or v_item_count=0 then 'Snapshot HPP order belum lengkap; HPP belum diposting. Lengkapi HPP lalu sinkronkan ulang.' else 'Rincian HPP bahan dan jahit melebihi total HPP snapshot; periksa snapshot sebelum sinkronisasi ulang.' end)); end if;
    end if;
  end loop;

  return jsonb_build_object(
    'created',v_created,
    'skipped_count',v_skipped_count,
    'skipped',v_skipped,
    'period_start',p_start_date,
    'period_end',p_end_date
  );
end;
$$;

revoke all on function public.financial_sync_operational_transactions(date,date) from public,anon;
grant execute on function public.financial_sync_operational_transactions(date,date) to authenticated;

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
    join public.financial_journal_lines l on l.journal_id=j.journal_id
    join public.financial_accounts a on a.account_id=l.account_id
    where j.status='posted' and j.journal_date between p_start_date and p_end_date
  ),
  asof_lines as (
    select j.journal_id,j.journal_number,j.journal_date,j.description,j.source_type,j.source_id,
           l.line_number,l.line_description,l.debit,l.credit,a.account_code,a.account_name,a.account_type,a.normal_balance
    from public.financial_journals j
    join public.financial_journal_lines l on l.journal_id=j.journal_id
    join public.financial_accounts a on a.account_id=l.account_id
    where j.status='posted' and j.journal_date<=p_end_date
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
        where j.status='posted' and j.journal_date<p_start_date
          and a.account_code in ('1110','1121','1122','1123','1124')
      ),0),
      'cash_closing',coalesce((
        select sum(l.debit-l.credit)
        from public.financial_journals j
        join public.financial_journal_lines l on l.journal_id=j.journal_id
        join public.financial_accounts a on a.account_id=l.account_id
        where j.status='posted' and j.journal_date<=p_end_date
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

revoke all on function public.financial_get_reports(date,date) from public,anon;
grant execute on function public.financial_get_reports(date,date) to authenticated;

commit;
