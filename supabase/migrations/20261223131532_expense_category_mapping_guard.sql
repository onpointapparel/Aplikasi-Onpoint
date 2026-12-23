
-- Keep expense category mappings tenant-safe and prevent invalid debit account selections.
update public.expense_categories c
set debit_account_id=a.account_id,updated_at=now()
from public.financial_accounts a
where c.tenant_id='c39b605c-5830-4087-92a1-5dca20a6db6b'
  and c.category_name in (
    'Biaya Produksi Pembuatan Kaos',
    'Biaya Produksi Sablon DTF',
    'Biaya Produksi Sablon Manual',
    'Biaya Produksi Print Press Jersey'
  )
  and a.tenant_id=c.tenant_id and a.account_code='1320' and a.is_active;

create or replace function public.expense_category_guard()
returns trigger
language plpgsql
security definer
set search_path=public,auth,pg_temp
as $$
declare v_tenant_id uuid; v_account_type text; v_account_code text;
begin
  if auth.uid() is null then
    if current_setting('request.jwt.claim.role',true)='service_role' then return new; end if;
    raise exception 'Kategori pengeluaran hanya dapat diatur Owner tenant aktif.';
  end if;
  v_tenant_id:=public.app_current_tenant_id();
  if v_tenant_id is null or public.app_current_role()<>'owner' then
    raise exception 'Hanya Owner yang dapat mengatur kategori pengeluaran.';
  end if;
  if new.tenant_id is distinct from v_tenant_id then raise exception 'Kategori tidak dapat dipindahkan ke tenant lain.'; end if;
  new.category_name:=trim(coalesce(new.category_name,''));
  if new.category_name='' then raise exception 'Nama kategori wajib diisi.'; end if;
  select a.account_type,a.account_code into v_account_type,v_account_code
  from public.financial_accounts a
  where a.account_id=new.debit_account_id and a.tenant_id=v_tenant_id and a.is_active
    and not exists(select 1 from public.financial_accounts child where child.tenant_id=v_tenant_id and child.parent_code=a.account_code);
  if not found then raise exception 'Akun debit tidak valid untuk tenant aktif.'; end if;
  if not (v_account_type in ('expense','other_expense','cogs')
    or (v_account_type='asset' and v_account_code ~ '^(13|14|15)' and v_account_code<>'1590')) then
    raise exception 'Akun kategori harus berupa beban, HPP, persediaan, biaya dibayar di muka, atau aset tetap.';
  end if;
  new.updated_at:=now();
  return new;
end;
$$;
drop trigger if exists expense_category_guard_trg on public.expense_categories;
create trigger expense_category_guard_trg before insert or update on public.expense_categories
for each row execute function public.expense_category_guard();
