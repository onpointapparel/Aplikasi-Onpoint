-- ONPOINT PERSONAL PRODUCTION PREFLIGHT
-- READ-ONLY: SELECT statements only.
-- Target: Supabase project onpoint-apparel-v2 (feuycibgkdiyzvrvltbc).
-- This plan intentionally uses one business database with Owner/CS/Produksi roles.
-- Do not apply feature SQL until backup and restore verification are complete.

with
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
expected_column_types(table_name,column_name,expected_type) as (
  values
    ('users','user_id','text'),
    ('orders','deadline','timestamp with time zone'),
    ('payments','date','timestamp with time zone'),
    ('expenses','date','timestamp with time zone'),
    ('defects','date','timestamp with time zone'),
    ('defects','qty','numeric'),
    ('payroll_payments','payment_date','timestamp with time zone')
),
checks as (
  select
    'SINGLE_BUSINESS_SCHEMA'::text as check_id,
    'BLOCKER'::text as severity,
    case when to_regclass('public.tenants') is null
      and not exists(select 1 from information_schema.columns where table_schema='public' and column_name='tenant_id')
      and to_regprocedure('public.app_current_tenant_id()') is null
      then 'PASS' else 'BLOCKED' end as status,
    case when to_regclass('public.tenants') is null
      and not exists(select 1 from information_schema.columns where table_schema='public' and column_name='tenant_id')
      and to_regprocedure('public.app_current_tenant_id()') is null
      then 'No tenant schema or tenant context is present'
      else 'Tenant objects still exist in the target schema' end as finding,
    'Use only the single-business feature SQL; do not apply multi-tenant migrations.'::text as recommendation

  union all
  select
    'PROJECT_ORDER_TABLES','BLOCKER',
    case when count(*)=0 then 'PASS' else 'BLOCKED' end,
    case when count(*)=0 then 'All Project Order tables exist'
      else 'Missing Project Order tables: '||string_agg(e.table_name,', ' order by e.table_name) end,
    'Apply the audited Project Order base migration after backup verification.'
  from expected_project_tables e
  where to_regclass('public.'||e.table_name) is null

  union all
  select
    'COMMUNITY_ORDER_TABLES','BLOCKER',
    case when count(*)=0 then 'PASS' else 'BLOCKED' end,
    case when count(*)=0 then 'All Community Order tables exist'
      else 'Missing Community Order tables: '||string_agg(e.table_name,', ' order by e.table_name) end,
    'Apply the audited Community Order base migrations after Project Order is verified.'
  from expected_community_tables e
  where to_regclass('public.'||e.table_name) is null

  union all
  select
    'AUTH_ROLE_LINKS','BLOCKER',
    case when count(distinct lower(u.role))=3 then 'PASS' else 'BLOCKED' end,
    'Active linked Owner/CS/Produksi roles: '||count(distinct lower(u.role))::text||' of 3',
    'Resolve missing or duplicate role mappings before feature rollout.'
  from public.users u
  join auth.users a on a.id=u.auth_user_id
  where coalesce(u.active,true)=true and lower(u.role) in ('owner','cs','produksi')

  union all
  select
    'CORE_SCHEMA_DRIFT','WARN',
    case when count(*)=0 then 'PASS' else 'REVIEW' end,
    case when count(*)=0 then 'No listed Production-specific type differences'
      else string_agg(format('%s.%s expected=%s actual=%s',e.table_name,e.column_name,e.expected_type,c.data_type),'; ' order by e.table_name,e.column_name) end,
    'Preserve Production types and existing extra columns. Adapt feature SQL only where a proven compatibility issue exists.'
  from expected_column_types e
  left join information_schema.columns c
    on c.table_schema='public' and c.table_name=e.table_name and c.column_name=e.column_name
  where c.data_type is distinct from e.expected_type

  union all
  select
    'ORPHAN_PAYMENTS','WARN',
    case when count(*)=0 then 'PASS' else 'REVIEW' end,
    'Payments without matching order: '||count(*)::text,
    'Preserve the historical rows; reconcile them separately. Never auto-delete or auto-attach them.'
  from public.payments p
  left join public.orders o on o.order_id=p.order_id
  where o.order_id is null

  union all
  select
    'BROAD_AUTHENTICATED_POLICIES','WARN',
    case when count(*)=0 then 'PASS' else 'REVIEW' end,
    'Unrestricted authenticated policies: '||count(*)::text,
    'Review the existing legacy access model before removing or replacing any policy.'
  from pg_policies
  where schemaname='public'
    and 'authenticated'=any(roles)
    and lower(coalesce(qual,'')) in ('true','(true)')
    and lower(coalesce(with_check,'')) in ('true','(true)')

  union all
  select
    'PUBLIC_RLS_COVERAGE','BLOCKER',
    case when count(*)=0 then 'PASS' else 'BLOCKED' end,
    case when count(*)=0 then 'RLS is enabled on all public base tables'
      else 'Tables without RLS: '||string_agg(tablename,', ' order by tablename) end,
    'Enable and verify RLS on every exposed public table before release.'
  from pg_tables
  where schemaname='public' and rowsecurity=false

  union all
  select
    'STORAGE_SNAPSHOT','INFO','INFO',
    'Storage buckets='||(select count(*) from storage.buckets)::text||
    ', objects='||(select count(*) from storage.objects)::text,
    'Back up the design-mockups bucket separately and verify the file inventory.'
)
select check_id,severity,status,finding,recommendation
from checks
order by case severity when 'BLOCKER' then 1 when 'WARN' then 2 else 3 end,check_id;
