
-- Owner-managed expense categories and tenant-safe automatic double-entry journals.
-- This migration seeds only the ONPOINT DEVELOPMENT tenant in the staging project.
create table if not exists public.expense_categories (
  category_id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null default public.app_current_tenant_id(),
  category_name text not null,
  debit_account_id uuid not null references public.financial_accounts(account_id),
  is_active boolean not null default true,
  created_by uuid,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint expense_categories_tenant_category_unique unique (tenant_id, category_id)
);
create unique index if not exists expense_categories_tenant_name_unique
  on public.expense_categories (tenant_id, lower(category_name));
create index if not exists expense_categories_tenant_active_idx
  on public.expense_categories (tenant_id, is_active, category_name);

alter table public.expenses
  add column if not exists category_id uuid,
  add column if not exists journal_id uuid;

do $$
begin
  if not exists (select 1 from pg_constraint where conname='expenses_tenant_category_fk' and conrelid='public.expenses'::regclass) then
    alter table public.expenses add constraint expenses_tenant_category_fk
      foreign key (tenant_id, category_id) references public.expense_categories(tenant_id, category_id);
  end if;
end $$;
create index if not exists expenses_tenant_category_idx on public.expenses (tenant_id, category_id);

alter table public.expense_categories enable row level security;
drop policy if exists expense_categories_tenant_read on public.expense_categories;
create policy expense_categories_tenant_read on public.expense_categories
  for select to authenticated
  using (tenant_id = public.app_current_tenant_id() and public.app_is_active_user());
drop policy if exists expense_categories_owner_insert on public.expense_categories;
create policy expense_categories_owner_insert on public.expense_categories
  for insert to authenticated
  with check (tenant_id = public.app_current_tenant_id() and public.app_current_role()='owner' and created_by=auth.uid());
drop policy if exists expense_categories_owner_update on public.expense_categories;
create policy expense_categories_owner_update on public.expense_categories
  for update to authenticated
  using (tenant_id = public.app_current_tenant_id() and public.app_current_role()='owner')
  with check (tenant_id = public.app_current_tenant_id() and public.app_current_role()='owner');

insert into public.expense_categories (tenant_id,category_name,debit_account_id,is_active,created_by)
select t.tenant_id,v.category_name,a.account_id,v.is_active,null
from public.tenants t
cross join (values
 ('Sewa Toko','6100',true),
 ('Listrik dan Utilitas','6200',true),
 ('Transportasi','6300',true),
 ('Pemasaran','6400',true),
 ('Administrasi dan Perlengkapan','6500',true),
 ('Gaji Nonproduksi','6600',true),
 ('Penyusutan','6700',true),
 ('Perbaikan dan Pemeliharaan','6800',true),
 ('Pengeluaran Lainnya','6900',true),
 ('Bunga dan Biaya Bank','8100',true),
 ('Pembelian Bahan Baku','1310',true),
 ('Pembelian Mesin dan Peralatan','1510',true),
 ('Konsumsi','6500',true),
 ('Operasional','6500',true),
 ('Biaya Produksi Pembuatan Kaos','1320',false),
 ('Biaya Produksi Sablon DTF','1320',false),
 ('Biaya Produksi Sablon Manual','1320',false),
 ('Biaya Produksi Print Press Jersey','1320',false)
) v(category_name,account_code,is_active)
join public.financial_accounts a on a.tenant_id=t.tenant_id and a.account_code=v.account_code and a.is_active
where t.slug='onpoint-apparel-dev'
on conflict do nothing;

create or replace function public.financial_post_expense_journal(
 p_tenant_id uuid,p_journal_date date,p_description text,p_source_type text,p_source_id text,
 p_debit_account_id uuid default null,p_credit_account_id uuid default null,
 p_amount numeric default null,p_reverse_journal_id uuid default null
) returns uuid
language plpgsql security definer
set search_path=public,auth,pg_temp
as $$
declare
 v_journal_id uuid; v_number text; v_line record; v_line_no integer:=0;
 v_total_debit numeric(18,2):=0; v_total_credit numeric(18,2):=0;
begin
 if auth.uid() is null or public.app_current_role()<>'owner'
    or p_tenant_id is distinct from public.app_current_tenant_id() then
  raise exception 'Akses pencatatan jurnal pengeluaran hanya untuk Owner tenant aktif.';
 end if;
 if p_journal_date is null or p_journal_date<date '2027-01-01' then
  raise exception 'Jurnal operasional resmi dimulai 1 Januari 2027.';
 end if;
 if exists(select 1 from public.financial_period_closures c where c.status='closed' and p_journal_date between c.period_start and c.period_end) then
  raise exception 'Periode keuangan sudah ditutup.';
 end if;
 if p_source_type not in ('expense','reversal') or nullif(trim(coalesce(p_source_id,'')),'') is null then
  raise exception 'Sumber jurnal pengeluaran tidak valid.';
 end if;
 perform pg_advisory_xact_lock(hashtextextended(p_tenant_id::text||':'||p_source_type||':'||p_source_id,0));
 select j.journal_id into v_journal_id from public.financial_journals j
 where j.tenant_id=p_tenant_id and j.source_type=p_source_type and j.source_id=p_source_id and j.status<>'void'
 order by j.created_at desc limit 1;
 if v_journal_id is not null then return v_journal_id; end if;

 if p_reverse_journal_id is null then
  if p_amount is null or p_amount<=0 or p_debit_account_id is null or p_credit_account_id is null then
   raise exception 'Akun dan nominal jurnal pengeluaran wajib valid.';
  end if;
  if not exists(select 1 from public.financial_accounts a where a.account_id=p_debit_account_id and a.tenant_id=p_tenant_id and a.is_active
   and not exists(select 1 from public.financial_accounts c where c.tenant_id=p_tenant_id and c.parent_code=a.account_code)) then
   raise exception 'Akun debit kategori tidak valid untuk tenant aktif.';
  end if;
  if not exists(select 1 from public.financial_accounts a where a.account_id=p_credit_account_id and a.tenant_id=p_tenant_id and a.account_type='asset' and a.is_active
   and not exists(select 1 from public.financial_accounts c where c.tenant_id=p_tenant_id and c.parent_code=a.account_code)) then
   raise exception 'Akun kas/bank tidak valid untuk tenant aktif.';
  end if;
 elsif not exists(select 1 from public.financial_journals j where j.journal_id=p_reverse_journal_id and j.tenant_id=p_tenant_id and j.status='posted') then
  raise exception 'Jurnal asal untuk pembalikan tidak ditemukan atau belum posted.';
 end if;

 v_number:='FIN-'||to_char(p_journal_date,'YYYYMMDD')||'-'||upper(substr(replace(gen_random_uuid()::text,'-',''),1,8));
 insert into public.financial_journals(journal_number,journal_date,description,source_type,source_id,status,created_by,tenant_id)
 values(v_number,p_journal_date,trim(p_description),p_source_type,p_source_id,'draft',auth.uid(),p_tenant_id)
 returning journal_id into v_journal_id;

 if p_reverse_journal_id is null then
  insert into public.financial_journal_lines(journal_id,line_number,account_id,line_description,debit,credit,tenant_id)
  values
   (v_journal_id,1,p_debit_account_id,trim(p_description),p_amount,0,p_tenant_id),
   (v_journal_id,2,p_credit_account_id,trim(p_description),0,p_amount,p_tenant_id);
  v_line_no:=2; v_total_debit:=p_amount; v_total_credit:=p_amount;
 else
  for v_line in select l.account_id,l.debit,l.credit,l.line_description from public.financial_journal_lines l
   where l.journal_id=p_reverse_journal_id order by l.line_number
  loop
   v_line_no:=v_line_no+1;
   insert into public.financial_journal_lines(journal_id,line_number,account_id,line_description,debit,credit,tenant_id)
   values(v_journal_id,v_line_no,v_line.account_id,'Pembalikan: '||coalesce(v_line.line_description,p_description),v_line.credit,v_line.debit,p_tenant_id);
   v_total_debit:=v_total_debit+v_line.credit; v_total_credit:=v_total_credit+v_line.debit;
  end loop;
 end if;
 if v_line_no<2 or abs(v_total_debit-v_total_credit)>0.01 then raise exception 'Jurnal pengeluaran tidak seimbang.'; end if;
 update public.financial_journals set status='posted',posted_at=now(),posted_by=auth.uid(),updated_at=now() where journal_id=v_journal_id;
 return v_journal_id;
end;
$$;

create or replace function public.financial_save_expense_with_journal(
 p_expense_id text,p_expense_date date,p_category_id uuid,p_description text,
 p_amount numeric,p_payment_method text,p_created_by text default null
) returns jsonb
language plpgsql security definer
set search_path=public,auth,pg_temp
as $$
declare
 v_tenant_id uuid:=public.app_current_tenant_id();
 v_category public.expense_categories%rowtype; v_cash_account_id uuid;
 v_expense public.expenses%rowtype; v_old_journal_id uuid; v_new_journal_id uuid; v_reverse_id uuid;
 v_source_id text; v_is_new boolean; v_journal_date date;
begin
 if auth.uid() is null or public.app_current_role()<>'owner' or v_tenant_id is null then
  raise exception 'Hanya Owner tenant aktif yang dapat mencatat pengeluaran.';
 end if;
 if nullif(trim(coalesce(p_expense_id,'')),'') is null or p_expense_date is null
  or nullif(trim(coalesce(p_description,'')),'') is null or p_amount is null or p_amount<=0 then
  raise exception 'Tanggal, keterangan, dan nominal pengeluaran wajib diisi dengan benar.';
 end if;
 select * into v_category from public.expense_categories c
 where c.category_id=p_category_id and c.tenant_id=v_tenant_id and c.is_active=true;
 if not found then raise exception 'Kategori pengeluaran tidak aktif atau bukan milik tenant ini.'; end if;
 select a.account_id into v_cash_account_id from public.financial_accounts a
 where a.tenant_id=v_tenant_id and a.account_code=public.financial_cash_account(p_payment_method)
  and a.account_type='asset' and a.is_active
  and not exists(select 1 from public.financial_accounts child where child.tenant_id=v_tenant_id and child.parent_code=a.account_code)
 limit 1;
 if v_cash_account_id is null then raise exception 'Akun kas/bank untuk metode pembayaran ini belum tersedia.'; end if;

 select * into v_expense from public.expenses e where e.expense_id=p_expense_id and e.tenant_id=v_tenant_id for update;
 v_is_new:=not found;
 if not v_is_new then
  v_old_journal_id:=v_expense.journal_id;
  if v_expense.date=p_expense_date and v_expense.category_id=p_category_id
   and v_expense.description=trim(p_description) and v_expense.amount=p_amount
   and coalesce(v_expense.payment_method,'')=coalesce(p_payment_method,'')
   and v_old_journal_id is not null then
   return jsonb_build_object('expense_id',p_expense_id,'journal_id',v_old_journal_id,'unchanged',true);
  end if;
 end if;

 if p_expense_date>=date '2027-01-01' then
  v_journal_date:=p_expense_date;
  if exists(select 1 from public.financial_period_closures c where c.status='closed' and v_journal_date between c.period_start and c.period_end) then
   raise exception 'Periode pengeluaran sudah ditutup.';
  end if;
 else
  v_journal_date:=null;
  if not v_is_new and v_old_journal_id is not null then
   raise exception 'Pengeluaran yang sudah dijurnal tidak dapat dipindahkan ke tanggal sebelum 1 Januari 2027.';
  end if;
 end if;

 if not v_is_new and v_old_journal_id is not null and exists(
  select 1 from public.financial_journals j where j.journal_id=v_old_journal_id and j.tenant_id=v_tenant_id and j.status='posted'
 ) then
  v_reverse_id:=public.financial_post_expense_journal(
   v_tenant_id,(now() at time zone 'Asia/Jakarta')::date,
   'Pembalikan jurnal pengeluaran '||p_expense_id||' sebelum perubahan',
   'reversal',p_expense_id||':REV:'||gen_random_uuid()::text,null,null,null,v_old_journal_id
  );
 end if;

 if v_is_new then
  insert into public.expenses(expense_id,date,category,description,amount,created_by,status,payment_method,tenant_id,category_id,created_at,updated_at)
  values(p_expense_id,p_expense_date,v_category.category_name,trim(p_description),p_amount,
   coalesce(nullif(trim(p_created_by),''),public.app_current_role()),'Approved',p_payment_method,v_tenant_id,p_category_id,now(),now());
 else
  update public.expenses set date=p_expense_date,category=v_category.category_name,description=trim(p_description),
   amount=p_amount,payment_method=p_payment_method,category_id=p_category_id,journal_id=null,updated_at=now()
  where expense_id=p_expense_id and tenant_id=v_tenant_id;
 end if;

 if v_journal_date is not null then
  v_source_id:=case when v_is_new then p_expense_id else p_expense_id||':REV:'||gen_random_uuid()::text end;
  v_new_journal_id:=public.financial_post_expense_journal(
   v_tenant_id,v_journal_date,'Pengeluaran: '||trim(p_description)||' ('||v_category.category_name||')',
   'expense',v_source_id,v_category.debit_account_id,v_cash_account_id,p_amount,null
  );
  update public.expenses set journal_id=v_new_journal_id,updated_at=now()
   where expense_id=p_expense_id and tenant_id=v_tenant_id;
 end if;
 return jsonb_build_object('expense_id',p_expense_id,'journal_id',v_new_journal_id,
  'reversal_journal_id',v_reverse_id,'journal_created',v_new_journal_id is not null,'unchanged',false);
end;
$$;

create or replace function public.financial_delete_expense_with_reversal(p_expense_id text)
returns jsonb language plpgsql security definer
set search_path=public,auth,pg_temp
as $$
declare
 v_tenant_id uuid:=public.app_current_tenant_id(); v_expense public.expenses%rowtype; v_reverse_id uuid;
begin
 if auth.uid() is null or public.app_current_role()<>'owner' or v_tenant_id is null then
  raise exception 'Hanya Owner tenant aktif yang dapat menghapus pengeluaran.';
 end if;
 select * into v_expense from public.expenses e where e.expense_id=p_expense_id and e.tenant_id=v_tenant_id for update;
 if not found then raise exception 'Pengeluaran tidak ditemukan.'; end if;
 if v_expense.journal_id is not null and exists(
  select 1 from public.financial_journals j where j.journal_id=v_expense.journal_id and j.tenant_id=v_tenant_id and j.status='posted'
 ) then
  v_reverse_id:=public.financial_post_expense_journal(
   v_tenant_id,(now() at time zone 'Asia/Jakarta')::date,
   'Pembalikan jurnal pengeluaran yang dihapus: '||p_expense_id,
   'reversal',p_expense_id||':DELETE:'||gen_random_uuid()::text,null,null,null,v_expense.journal_id
  );
 end if;
 delete from public.expenses where expense_id=p_expense_id and tenant_id=v_tenant_id;
 return jsonb_build_object('deleted',true,'reversal_journal_id',v_reverse_id);
end;
$$;

revoke all on function public.financial_post_expense_journal(uuid,date,text,text,text,uuid,uuid,numeric,uuid) from public,anon;
revoke all on function public.financial_save_expense_with_journal(text,date,uuid,text,numeric,text,text) from public,anon;
revoke all on function public.financial_delete_expense_with_reversal(text) from public,anon;
grant execute on function public.financial_post_expense_journal(uuid,date,text,text,text,uuid,uuid,numeric,uuid) to authenticated;
grant execute on function public.financial_save_expense_with_journal(text,date,uuid,text,numeric,text,text) to authenticated;
grant execute on function public.financial_delete_expense_with_reversal(text) to authenticated;
