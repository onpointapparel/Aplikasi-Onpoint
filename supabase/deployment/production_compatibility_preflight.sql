-- ONPOINT PRODUCTION COMPATIBILITY PREFLIGHT
-- READ-ONLY: this file contains SELECT statements only.
-- Target: Supabase Production project feuycibgkdiyzvrvltbc.
-- Reviewed against Development project dugpkhguktgbmpnlzpfi.
-- Do not run any migration based only on this report. Resolve BLOCKER findings first.

with
expected_tenant_columns(table_name) as (
  values
    ('users'),('customers'),('orders'),('order_items'),('payments'),
    ('employees'),('payroll_periods'),('payroll_items'),('payroll_payments'),
    ('expenses'),('stock'),('defects'),('notifications'),('settings')
),
expected_project_tables(table_name) as (
  values
    ('project_order_products'),('project_order_product_sizes'),
    ('project_order_production_logs'),('sewing_rate_catalog'),
    ('project_order_sewing_components'),('project_order_sewing_component_sizes'),
    ('project_order_sewing_assignments'),('project_order_sewing_completions'),
    ('project_order_payroll_sources'),('production_piecework_rates'),
    ('production_piecework_completions')
),
expected_community_tables(table_name) as (
  values
    ('community_projects'),('community_deposits'),('community_deposit_items'),
    ('community_deposit_revisions'),('community_production_batches'),
    ('community_batch_allocations'),('community_invoices'),
    ('community_invoice_items'),('community_invoice_payments'),
    ('community_batch_worker_assignments'),('community_piecework_completions'),
    ('community_payroll_sync_snapshots')
),
expected_column_types(table_name,column_name,development_type) as (
  values
    ('users','user_id','uuid'),
    ('orders','deadline','text'),
    ('payments','date','date'),
    ('expenses','date','date'),
    ('defects','date','date'),
    ('defects','qty','integer'),
    ('payroll_payments','payment_date','date')
),
checks as (
  select
    'TENANT_FOUNDATION'::text as check_id,
    'BLOCKER'::text as severity,
    case when to_regclass('public.tenants') is not null then 'PASS' else 'BLOCKED' end as status,
    case when to_regclass('public.tenants') is not null
      then 'public.tenants exists'
      else 'public.tenants is missing' end as finding,
    'Create a reviewed tenant bootstrap and map all legacy rows before applying Project Order.'::text as recommendation

  union all
  select
    'TENANT_HELPERS','BLOCKER',
    case when to_regprocedure('public.app_current_tenant_id()') is not null
           and to_regprocedure('public.enforce_row_tenant_id()') is not null
      then 'PASS' else 'BLOCKED' end,
    case when to_regprocedure('public.app_current_tenant_id()') is not null
           and to_regprocedure('public.enforce_row_tenant_id()') is not null
      then 'Tenant context and row guard functions exist'
      else 'One or both tenant helper functions are missing' end,
    'Deploy and validate least-privilege helper functions before attaching tenant policies.'

  union all
  select
    'CORE_TENANT_COLUMNS','BLOCKER',
    case when count(*) = 0 then 'PASS' else 'BLOCKED' end,
    case when count(*) = 0 then 'All core tables have tenant_id'
      else 'Missing tenant_id on: ' || string_agg(e.table_name, ', ' order by e.table_name) end,
    'Add tenant_id, map existing ONPOINT rows to the same verified tenant, then enforce NOT NULL and tenant foreign keys.'
  from expected_tenant_columns e
  where not exists (
    select 1 from information_schema.columns c
    where c.table_schema='public' and c.table_name=e.table_name
      and c.column_name='tenant_id' and c.data_type='uuid'
  )

  union all
  select
    'PROJECT_ORDER_TABLES','BLOCKER',
    case when count(*) = 0 then 'PASS' else 'BLOCKED' end,
    case when count(*) = 0 then 'All Project Order tables exist'
      else 'Missing Project Order tables: ' || string_agg(e.table_name, ', ' order by e.table_name) end,
    'Apply the reviewed Project Order migration only after tenant prerequisites pass.'
  from expected_project_tables e
  where to_regclass('public.' || e.table_name) is null

  union all
  select
    'COMMUNITY_ORDER_TABLES','BLOCKER',
    case when count(*) = 0 then 'PASS' else 'BLOCKED' end,
    case when count(*) = 0 then 'All Community Order tables exist'
      else 'Missing Community Order tables: ' || string_agg(e.table_name, ', ' order by e.table_name) end,
    'Apply the Community Order package after Project Order and tenant hardening are validated.'
  from expected_community_tables e
  where to_regclass('public.' || e.table_name) is null

  union all
  select
    'AUTH_ROLE_LINKS','BLOCKER',
    case when count(distinct lower(u.role)) = 3 then 'PASS' else 'BLOCKED' end,
    'Active linked Owner/CS/Produksi roles: ' || count(distinct lower(u.role))::text || ' of 3',
    'Resolve missing or duplicate role mappings before enabling the new login profile lookup.'
  from public.users u
  join auth.users a on a.id=u.auth_user_id
  where coalesce(u.active,true)=true and lower(u.role) in ('owner','cs','produksi')

  union all
  select
    'ORPHAN_PAYMENTS','WARN',
    case when count(*) = 0 then 'PASS' else 'REVIEW' end,
    'Payments whose order_id has no matching order: ' || count(*)::text,
    'Preserve these historical payment rows. Reconcile them manually; do not delete or auto-attach them during migration.'
  from public.payments p
  left join public.orders o on o.order_id=p.order_id
  where o.order_id is null

  union all
  select
    'BROAD_AUTHENTICATED_POLICIES','WARN',
    case when count(*) = 0 then 'PASS' else 'REVIEW' end,
    'Authenticated policies with unrestricted true predicates: ' || count(*)::text,
    'Review and replace with role-aware policies plus restrictive tenant isolation. Do not remove working policies until replacement is validated.'
  from pg_policies
  where schemaname='public'
    and 'authenticated' = any(roles)
    and lower(coalesce(qual,'')) in ('true','(true)')
    and lower(coalesce(with_check,'')) in ('true','(true)')

  union all
  select
    'COLUMN_TYPE_DRIFT','WARN',
    case when count(*) = 0 then 'PASS' else 'REVIEW' end,
    case when count(*) = 0 then 'No listed type differences from Development'
      else 'Production columns differ from Development: ' ||
        string_agg(format('%s.%s: production=%s, development=%s',
          e.table_name,e.column_name,coalesce(c.data_type,'MISSING'),e.development_type),
          '; ' order by e.table_name,e.column_name) end,
    'Keep compatible Production types and legacy columns unless an explicit, tested conversion is required.'
  from expected_column_types e
  left join information_schema.columns c
    on c.table_schema='public' and c.table_name=e.table_name and c.column_name=e.column_name
  where c.data_type is distinct from e.development_type

  union all
  select
    'NOTIFICATION_COLUMNS','WARN',
    case when count(*) = 0 then 'PASS' else 'REVIEW' end,
    case when count(*) = 0 then 'Notification fields required by Development exist'
      else 'Missing notification fields: ' || string_agg(e.column_name, ', ' order by e.column_name) end,
    'Preserve existing Production fields (customer, created_by, message) and add only fields proven necessary by the app.'
  from (values ('title'),('body')) as e(column_name)
  where not exists (
    select 1 from information_schema.columns c
    where c.table_schema='public' and c.table_name='notifications' and c.column_name=e.column_name
  )

  union all
  select
    'TENANT_RLS_COVERAGE','BLOCKER',
    case when count(*) = 0 then 'PASS' else 'BLOCKED' end,
    case when count(*) = 0 then 'RLS enabled on all public base tables'
      else 'Public base tables without RLS: ' || string_agg(tablename, ', ' order by tablename) end,
    'Enable RLS and validate row policies for every public table exposed through the Data API.'
  from pg_tables
  where schemaname='public' and rowsecurity=false

  union all
  select
    'STORAGE_SNAPSHOT','INFO',
    'INFO',
    'Storage buckets=' || (select count(*) from storage.buckets)::text ||
      ', objects=' || (select count(*) from storage.objects)::text,
    'Back up bucket contents separately from the PostgreSQL dump and verify file checksums.'
)
select check_id, severity, status, finding, recommendation
from checks
order by case severity when 'BLOCKER' then 1 when 'WARN' then 2 else 3 end, check_id;
