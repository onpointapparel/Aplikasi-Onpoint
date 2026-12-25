# KMS migration ledger reconciliation

Generated from live Supabase migration ledgers on 2026-12-25. This is a name-level comparison only; matching names do not prove identical SQL, and differing names do not prove missing schema changes.

## Current counts
- ONPOINT Production: 60 ledger entries.
- KMS Development: 50 ledger entries.
- Normalized names in common: 19.
- Production-only normalized names: 41.
- Development-only normalized names: 31.

## Normalized names present in both
- `community_project_item_deletion` — Production 20261222111048; Development 20261222110413.
- `community_rpc_explicit_tenant_guards` — Production 20261225144428; Development 20261225144425.
- `community_single_header_multi_size_deposit` — Production 20261225093217; Development 20261225093139.
- `expense_category_journal_mapping` — Production 20261223140530; Development 20261223131030.
- `expense_category_mapping_guard` — Production 20261223140533; Development 20261223131532.
- `expense_category_seed_all_tenants` — Production 20261223140539; Development 20261223140547.
- `expense_journal_reversal_date_guard` — Production 20261223140536; Development 20261223131644.
- `financial_accounting_foundation` — Production 20261221071007; Development 20261221025432.
- `financial_accounting_reports` — Production 20261221071103; Development 20261221025440.
- `financial_capture_project_revenue_date` — Production 20261222025717; Development 20261221032710.
- `financial_cash_account_search_path_hardening` — Production 20261225143432; Development 20261225143430.
- `financial_project_order_source_types` — Production 20261222025714; Development 20261221032238.
- `hpp_atomic_tenant_safe` — Production 20261222025440; Development 20261220113237.
- `hpp_dtf_area_atomic_save` — Production 20261222025421; Development 20261220113233.
- `hpp_order_team_read_access` — Production 20261222025418; Development 20261220113231.
- `hpp_tenant_compatibility_and_material_delete` — Production 20261222025424; Development 20261220113235.
- `onpoint_username_auth_foundation` — Production 20261225143931; Development 20261225143932.
- `private_design_mockups_signed_url_access` — Production 20261225145420; Development 20261225150053.
- `secure_project_order_hpp_save_rpc` — Production 20261222025747; Development 20261221032402.

## Production-only names (not proof of missing Dev functionality)
- `app_active_user_helper` — 20261222025437.
- `community_definer_tenant_scoped_payroll_and_rates` — 20261222025925.
- `community_finance_reporting` — 20261213121005.
- `community_hpp_snapshots_prod` — 20261222025452.
- `community_projects_soft_delete` — 20261215170640.
- `community_relations_and_definer_write_guards` — 20261222025911.
- `community_report_completion_tenant_scope` — 20261222031245.
- `community_security_definer_tenant_hardening` — 20261222025730.
- `enable_master_admin_private_table_rls` — 20261225151853.
- `financial_accounting_tenant_isolation_prod` — 20261222025622.
- `financial_net_income_sign_fix` — 20261222025644.
- `financial_project_order_revenue_cogs` — 20261222025711.
- `financial_tenant_keys_and_write_guard` — 20261222025310.
- `financial_trigger_function_privilege_hardening` — 20261221071154.
- `hpp_additional_material_tariffs` — 20261214122549.
- `hpp_master_owner_read_only` — 20261214000548.
- `hpp_per_size_v1` — 20261214000402.
- `hpp_safe_material_delete` — 20261214142458.
- `hpp_tenant_foundation_prod_compat` — 20261222025413.
- `hpp_tenant_scoped_snapshots_and_dtf_master` — 20261222025355.
- `kms_admin_profile_rpc_service_role_grant` — 20261225150412.
- `kms_master_admin_schema_prod_compatible` — 20261225150243.
- `link_orders_to_hpp_material_master` — 20261214130033.
- `onpoint_core_role_access_hardening` — 20261213115540.
- `onpoint_single_business_project_community_activation` — 20261213115206.
- `onpoint_tenant_foundation_and_row_isolation` — 20261222025223.
- `order_material_group_snapshot` — 20261214130315.
- `payroll_visibility_separation` — 20261213120655.
- `project_order_atomic_hpp_prod` — 20261222025533.
- `project_order_finance_snapshot_tenant_guard` — 20261222025657.
- `project_order_financial_hpp_snapshot_bridge` — 20261222025706.
- `project_order_financial_hpp_snapshots` — 20261222025647.
- `project_order_hpp_atomic_save_finance_bridge` — 20261222025744.
- `project_order_schema_payroll_prod` — 20261222025517.
- `project_order_snapshot_material_release` — 20261222025940.
- `project_order_tenant_relations_and_snapshot_scope` — 20261222025609.
- `seed_onpoint_active_tenant_dtf_master_config` — 20261222040928.
- `sewing_worklist_security_invoker_tenant_scope` — 20261225143157.
- `shared_production_rates` — 20261214173530.
- `tenant_registry_and_storage_mutation_hardening` — 20261225143216.
- `tenant_scoped_operational_and_finance_views` — 20261222031206.

## Development-only names (not proof of missing Production functionality)
- `community_definer_view_tenant_isolation` — 20261213010909.
- `community_deposit_hpp_snapshot_integration` — 20261221032539.
- `community_order_persistence` — 20261213005741.
- `community_order_piecework_payroll` — 20261213005743.
- `community_order_privilege_hardening` — 20261213010645.
- `community_order_tenant_isolation` — 20261213005906.
- `community_order_tenant_isolation_multitenant_compat` — 20261213010759.
- `community_revision_immutability` — 20261213005745.
- `community_rpc_tenant_hardening` — 20261213011126.
- `community_rpc_tenant_hardening_v1` — 20261213011154.
- `core_app_tenant_isolation` — 20261213005928.
- `create_one_time_dev_password_sync` — 20261213015417.
- `financial_accounting_net_income_sign_fix` — 20261221030609.
- `financial_accounting_tenant_isolation` — 20261221030041.
- `financial_project_order_revenue_and_cogs` — 20261221032208.
- `harden_kms_master_admin_rpc_dev` — 20261225151941.
- `hpp_tenant_foundation` — 20261220113219.
- `kms_sewing_worklist_security_invoker` — 20261225143147.
- `kms_tenant_registry_and_storage_hardening` — 20261225143015.
- `project_order_complete` — 20261213005727.
- `project_order_hpp_atomic_save` — 20261221032039.
- `project_order_hpp_snapshots` — 20261221032014.
- `project_order_tenant_isolation` — 20261213005833.
- `project_order_tenant_isolation_multitenant_compat` — 20261213010757.
- `project_order_tenant_relation_guard_v2` — 20261213011403.
- `project_order_tenant_relation_guard_v3` — 20261213011740.
- `project_safe_employee_view` — 20261213011917.
- `remove_unused_password_sync_staging` — 20261213015436.
- `safe_community_views_v2` — 20261213011935.
- `safe_tenant_views` — 20261213011617.
- `security_tenant_isolation_hardening` — 20261221063534.

## Safety decision
- Do not replay the full Production ledger onto Development or the Development ledger onto Production.
- Do not use `supabase migration repair` or mark versions applied solely from this name comparison.
- Both environments contain divergent legacy migration histories. Reconcile by comparing actual schema objects, policies, function definitions, grants, and data invariants feature by feature.
- Production uses `public.users.user_id text` (legacy `USR-*` identifiers); Development uses `public.users.user_id uuid`. Migrations touching user identifiers must retain environment-specific compatibility or use dynamic SQL with verified type handling.
- The private Master Admin registry has RLS enabled in both environments. Production Master Admin RPCs use text user IDs; Development RPCs use UUID user IDs.
- Three applied security migrations are now committed using their exact database ledger versions: `20261225151853_enable_master_admin_private_table_rls.sql` (Production), `20261225151941_harden_kms_master_admin_rpc_dev.sql` (Development), and `20261225152400_tighten_production_role_policies.sql` (Production).

## Remaining verification
- Complete a semantic schema diff and review all unmatched migrations before any future automated migration replay.
- Keep this document updated after every intentional migration applied directly to either environment.

## Live schema comparison snapshot (2026-12-25)

A direct `information_schema` / catalog comparison was also run; it confirms that ledger drift corresponds to real schema differences, not just version-number naming.

| Object | Production | Development |
|---|---:|---:|
| Public base tables | 58 | 56 |
| Public columns | 892 | 791 |
| Public functions | 61 | 61 |
| Public RLS policies | 163 | 114 |

- Production-only base tables: `audit_log`, `project_order_product_hpp_snapshots`. No Development-only base tables were found.
- Column comparison: 103 columns exist only in Production, 2 only in Development, and 9 shared columns have different types.
- Shared function comparison: 20 function definitions differ; 7 function signatures exist only in Production and 7 only in Development.
- Policy catalogs differ substantially. Tenant-isolation guards are RESTRICTIVE in both environments, and every public base table has RLS enabled.
- Important type differences:
  - `public.users.user_id`: Production `text` (legacy `USR-*`), Development `uuid`.
  - `kms_account_audit_logs.target_user_id` and `kms_password_recovery.target_user_id`: Production `text`, Development `uuid`.
  - `defects.date`, `expenses.date`, `payments.date`, `payroll_payments.payment_date`: Production `timestamptz`, Development `date`.
  - `defects.qty`: Production `numeric`, Development `integer`.
  - `orders.deadline`: Production `timestamptz`, Development `text`.
- Production's broad permissive role policies were found to be more permissive than Development. They were replaced with explicit role/command policies and verified with active Owner, CS, and Produksi session contexts. See `docs/KMS_ROLE_ACCESS_AUDIT.md`.


### Repository filename versus applied ledger versions

Two earlier feature migrations still have repository filenames that do not match the live ledger version(s):
- Repository file `20261225150000_private_design_mockups_signed_url_access.sql`; Production ledger records `private_design_mockups_signed_url_access` as `20261225145420`, while Development records it as `20261225150053`.
- Repository file `20261225150100_kms_master_admin_schema_prod_compatible.sql`; Production ledger records `kms_master_admin_schema_prod_compatible` as `20261225150243`. Development already has its UUID-compatible Master Admin schema under its earlier baseline.

Do not run `supabase db push` against either environment until these version discrepancies are reconciled deliberately. A naive push may replay DDL that has already been applied. The three later security migrations added during this pass use the exact version IDs recorded by the environment where each was applied; the Dev Master Admin grant migration is written with dynamic signature detection so it remains compatible with both text and UUID variants.

## Reconciliation conclusion

The schema differences are significant enough that automated replay or mass migration repair would be unsafe. Reconcile each unmatched migration against the actual object definitions and business semantics; preserve the Production legacy text identifiers and the differing date/quantity types until a separately tested data migration is designed.
