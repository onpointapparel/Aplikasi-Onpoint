-- READ-ONLY Community Order preflight. Run AFTER Project Order migration.
do $preflight$
declare missing text[] := array[]::text[];
begin
  if to_regclass('public.v_onpoint_piecework_payroll_sources') is null then missing:=array_append(missing,'v_onpoint_piecework_payroll_sources'); end if;
  if to_regclass('public.tenants') is null then missing:=array_append(missing,'tenants'); end if;
  if to_regclass('public.orders') is null then missing:=array_append(missing,'orders'); end if;
  if to_regclass('public.customers') is null then missing:=array_append(missing,'customers'); end if;
  if to_regclass('public.users') is null then missing:=array_append(missing,'users'); end if;
  if to_regclass('auth.users') is null then missing:=array_append(missing,'auth.users'); end if;
  if to_regclass('public.employees') is null then missing:=array_append(missing,'employees'); end if;
  if to_regclass('public.payroll_periods') is null then missing:=array_append(missing,'payroll_periods'); end if;
  if to_regclass('public.payroll_items') is null then missing:=array_append(missing,'payroll_items'); end if;
  if to_regclass('public.payroll_payments') is null then missing:=array_append(missing,'payroll_payments'); end if;
  if cardinality(missing)>0 then raise exception 'Missing prerequisites: %',array_to_string(missing,', '); end if;
  if to_regprocedure('public.app_current_tenant_id()') is null or to_regprocedure('public.enforce_row_tenant_id()') is null
     or not exists(select 1 from information_schema.columns where table_schema='public' and table_name='users' and column_name='tenant_id' and data_type='uuid') then
    raise exception 'Tenant-aware KMS helpers and user mapping are required.';
  end if;
  if not exists(select 1 from public.users where coalesce(active,true)=true and lower(role)='owner')
     or not exists(select 1 from public.users where coalesce(active,true)=true and lower(role)='cs')
     or not exists(select 1 from public.users where coalesce(active,true)=true and lower(role)='produksi') then
    raise exception 'Active Owner, CS, and Produksi mappings are required.';
  end if;
  raise notice 'COMMUNITY PREFLIGHT OK: read-only check completed.';
end
$preflight$;
