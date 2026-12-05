\set ON_ERROR_STOP on
-- Separate empty database only. Proves conservative rollback on a no-data install.
\ir ../fixtures/project_order_core_fixture.sql
insert into public.users(auth_user_id,role,active)
values ('00000000-0000-0000-0000-000000000001','owner',true);
insert into public.orders(order_id) values ('LEGACY-REG');
\ir ../../../supabase/deployment/project_order_preflight.sql
\ir ../../../supabase/deployment/project_order_apply.sql
\ir ../../../supabase/deployment/project_order_rollback.sql

do $$
begin
  if to_regclass('public.sewing_rate_catalog') is not null
     or to_regclass('public.project_order_products') is not null
     or to_regclass('public.project_order_sewing_completions') is not null
     or to_regclass('public.production_piecework_completions') is not null then
    raise exception 'ROLLBACK TEST FAILED: feature tables remain';
  end if;
  if not exists(select 1 from information_schema.columns where table_schema='public' and table_name='orders' and column_name='order_type') then
    raise exception 'ROLLBACK TEST FAILED: compatibility column unexpectedly removed';
  end if;
  if (select order_type from public.orders where order_id='LEGACY-REG') <> 'REGULAR' then
    raise exception 'ROLLBACK TEST FAILED: legacy regular order changed';
  end if;
end $$;
