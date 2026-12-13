-- READ-ONLY preflight for ONPOINT Project Order migration.
-- Run before backup and before project_order_apply.sql.
do $$
declare missing text[] := array[]::text[]; bad_order_type boolean := false;
begin
  if to_regclass('public.orders') is null then missing := array_append(missing,'public.orders'); end if;
  if to_regclass('public.tenants') is null then missing := array_append(missing,'public.tenants'); end if;
  if to_regclass('public.users') is null then missing := array_append(missing,'public.users'); end if;
  if to_regclass('public.employees') is null then missing := array_append(missing,'public.employees'); end if;
  if to_regclass('public.payroll_periods') is null then missing := array_append(missing,'public.payroll_periods'); end if;
  if to_regclass('public.payroll_items') is null then missing := array_append(missing,'public.payroll_items'); end if;
  if to_regclass('public.payroll_payments') is null then missing := array_append(missing,'public.payroll_payments'); end if;
  if cardinality(missing)>0 then raise exception 'Missing required relations: %',array_to_string(missing,', '); end if;
  if to_regprocedure('public.app_current_tenant_id()') is null or to_regprocedure('public.enforce_row_tenant_id()') is null
  or not exists(select 1 from information_schema.columns where table_schema='public' and table_name='users' and column_name='tenant_id' and data_type='uuid')
  or not exists(select 1 from information_schema.columns where table_schema='public' and table_name='orders' and column_name='tenant_id' and data_type='uuid')
  or not exists(select 1 from information_schema.columns where table_schema='public' and table_name='customers' and column_name='tenant_id' and data_type='uuid')
  or not exists(select 1 from information_schema.columns where table_schema='public' and table_name='payments' and column_name='tenant_id' and data_type='uuid')
  or not exists(select 1 from information_schema.columns where table_schema='public' and table_name='employees' and column_name='tenant_id' and data_type='uuid')
  or not exists(select 1 from information_schema.columns where table_schema='public' and table_name='payroll_periods' and column_name='tenant_id' and data_type='uuid')
  or not exists(select 1 from information_schema.columns where table_schema='public' and table_name='payroll_items' and column_name='tenant_id' and data_type='uuid')
  or not exists(select 1 from information_schema.columns where table_schema='public' and table_name='payroll_payments' and column_name='tenant_id' and data_type='uuid') then
    raise exception 'Tenant-aware KMS schema and helpers are required before Project Order.';
  end if;
  if not exists(select 1 from information_schema.columns where table_schema='public' and table_name='orders' and column_name='order_id' and data_type='text')
  or not exists(select 1 from information_schema.columns where table_schema='public' and table_name='employees' and column_name='employee_id' and data_type='text')
  or not exists(select 1 from information_schema.columns where table_schema='public' and table_name='payroll_periods' and column_name='period_id' and data_type='text')
  or not exists(select 1 from information_schema.columns where table_schema='public' and table_name='payroll_items' and column_name='payroll_item_id' and data_type='text')
  or not exists(select 1 from information_schema.columns where table_schema='public' and table_name='users' and column_name='auth_user_id' and data_type='uuid')
  or not exists(select 1 from information_schema.columns where table_schema='public' and table_name='users' and column_name='role')
  or not exists(select 1 from information_schema.columns where table_schema='public' and table_name='users' and column_name='active')
  or not exists(select 1 from information_schema.columns where table_schema='public' and table_name='employees' and column_name='division')
  or not exists(select 1 from information_schema.columns where table_schema='public' and table_name='employees' and column_name='active')
  or not exists(select 1 from information_schema.columns where table_schema='public' and table_name='payroll_periods' and column_name='status')
  or not exists(select 1 from information_schema.columns where table_schema='public' and table_name='payroll_periods' and column_name='start_date')
  or not exists(select 1 from information_schema.columns where table_schema='public' and table_name='payroll_periods' and column_name='end_date') then
    raise exception 'Column/type compatibility check failed.';
  end if;
  if exists(select 1 from information_schema.columns where table_schema='public' and table_name='orders' and column_name='order_type') then
    execute 'select exists(select 1 from public.orders where order_type is not null and order_type not in (''REGULAR'',''PROJECT''))' into bad_order_type;
    if bad_order_type then raise exception 'orders.order_type contains unsupported values.'; end if;
  end if;
  if not exists(select 1 from public.users where coalesce(active,true)=true and lower(role) in ('owner','cs','produksi')) then
    raise exception 'No ONPOINT role mapping found.';
  end if;
  raise notice 'PREFLIGHT OK: core schema, tenant helpers, required columns and role mapping found. This script made no changes.';
end $$;
