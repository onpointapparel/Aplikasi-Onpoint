
create or replace function public.financial_save_expense_with_journal(
 p_expense_id text,p_expense_date date,p_category_id uuid,p_description text,
 p_amount numeric,p_payment_method text,p_created_by text default null
) returns jsonb
language plpgsql security definer
set search_path=public,auth,pg_temp
as $$
declare
 v_tenant_id uuid:=public.app_current_tenant_id();
 v_category public.expense_categories%rowtype;
 v_cash_account_id uuid;
 v_expense public.expenses%rowtype;
 v_old_journal_id uuid;
 v_old_journal_date date;
 v_new_journal_id uuid;
 v_reverse_id uuid;
 v_source_id text;
 v_is_new boolean;
 v_journal_date date;
 v_reverse_date date;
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

 select * into v_expense from public.expenses e
 where e.expense_id=p_expense_id and e.tenant_id=v_tenant_id for update;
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

 if not v_is_new and v_old_journal_id is not null then
  select j.journal_date into v_old_journal_date
  from public.financial_journals j
  where j.journal_id=v_old_journal_id and j.tenant_id=v_tenant_id and j.status='posted';
  if v_old_journal_date is not null then
   v_reverse_date:=greatest((now() at time zone 'Asia/Jakarta')::date,v_old_journal_date);
   v_reverse_id:=public.financial_post_expense_journal(
    v_tenant_id,v_reverse_date,
    'Pembalikan jurnal pengeluaran '||p_expense_id||' sebelum perubahan',
    'reversal',p_expense_id||':REV:'||gen_random_uuid()::text,null,null,null,v_old_journal_id
   );
  end if;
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
 v_tenant_id uuid:=public.app_current_tenant_id();
 v_expense public.expenses%rowtype;
 v_old_journal_date date;
 v_reverse_date date;
 v_reverse_id uuid;
begin
 if auth.uid() is null or public.app_current_role()<>'owner' or v_tenant_id is null then
  raise exception 'Hanya Owner tenant aktif yang dapat menghapus pengeluaran.';
 end if;
 select * into v_expense from public.expenses e
 where e.expense_id=p_expense_id and e.tenant_id=v_tenant_id for update;
 if not found then raise exception 'Pengeluaran tidak ditemukan.'; end if;

 if v_expense.journal_id is not null then
  select j.journal_date into v_old_journal_date
  from public.financial_journals j
  where j.journal_id=v_expense.journal_id and j.tenant_id=v_tenant_id and j.status='posted';
  if v_old_journal_date is not null then
   v_reverse_date:=greatest((now() at time zone 'Asia/Jakarta')::date,v_old_journal_date);
   v_reverse_id:=public.financial_post_expense_journal(
    v_tenant_id,v_reverse_date,
    'Pembalikan jurnal pengeluaran yang dihapus: '||p_expense_id,
    'reversal',p_expense_id||':DELETE:'||gen_random_uuid()::text,null,null,null,v_expense.journal_id
   );
  end if;
 end if;
 delete from public.expenses where expense_id=p_expense_id and tenant_id=v_tenant_id;
 return jsonb_build_object('deleted',true,'reversal_journal_id',v_reverse_id);
end;
$$;
