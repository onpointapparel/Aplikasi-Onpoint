# ONPOINT APPAREL — Single-business architecture

## Decision

The personal ONPOINT APPAREL application uses the Supabase Production project **onpoint-apparel-v2** (`feuycibgkdiyzvrvltbc`) as one business database. It does not need a tenant table, `tenant_id` columns, tenant provisioning, or tenant-scoped policies.

The only application roles are:
- Owner
- CS
- Produksi

Role identity is resolved by the existing Auth mapping: `public.users.auth_user_id = auth.uid()`, with `public.users.role` and `public.users.active` as the trusted authorization fields.

The commercial KONVEKSI Management System remains a separate project and is not part of this application's database or release.

## Current source change

Commit `2c407f86979be3199950d83f9d00cd099b7bacfb` on `feature/project-order` removes the client login dependency on `tenant_id`. The login profile lookup now reads `user_id,role,name,active,auth_user_id`. The password-management description no longer refers to a tenant.

The feature preview remains connected to the isolated Development project. This is intentional: preview testing must not send feature-branch requests to the Production database before the backup and schema rollout gates are met.

## Database deployment rule

The Development project contains multi-tenant test scaffolding from an earlier architecture experiment. It has 46 `tenant_id` columns, tenant-aware row policies/triggers, and commercial tenant/quota objects. These are Development-only and must not be copied into the personal ONPOINT Production project.

For Production, use only the tenant-free feature base migrations:
1. `20261204172249_project_order_complete.sql`
2. `20261206120000_community_order_persistence.sql`
3. `20261212100000_community_order_piecework_payroll.sql`
4. `20261212120000_community_revision_immutability.sql`
5. `20261213123000_community_order_privilege_hardening.sql`
6. `supabase/deployment/single_business_security.sql`

Do **not** apply these Development tenant migrations to ONPOINT Production:
- `20261213110000_project_order_tenant_isolation.sql`
- `20261213113000_community_order_tenant_isolation.sql`
- `20261213120000_core_app_tenant_isolation.sql`
- `20261213130000_community_rpc_tenant_hardening.sql`
- `20261213139000_project_safe_employee_view.sql`
- `20261213140000_safe_tenant_views.sql`

The new tenant-free security file recreates the trusted role helpers and safe employee / Community Order views without any tenant predicates. It also limits the feature RPCs to authenticated callers; each write RPC must retain its internal Owner/CS/Produksi role check.

## Release gates

1. Complete a real Production database backup and a separate Storage object backup.
2. Restore the backup into an isolated target and verify table counts, key relationships, and Storage objects.
3. Run `production_single_business_preflight.sql` against Production and resolve all BLOCKER findings.
4. Review the Production-specific schema drift. Keep Production's existing types and extra columns; do not perform blanket schema alignment with Development.
5. Apply the tenant-free feature SQL to a staging clone first, then run the Auth / Project Order / Community Order / payroll regression tests.
6. Only after all checks pass, plan Production migration and deployment as a separate, explicitly approved step.

## Data preservation constraints

The Production audit found historical payment rows with no matching order. They must be preserved and reconciled manually; no deployment migration may delete or auto-attach them. The current backup attempt was not completed, so Production is not yet cleared for schema changes or deployment.

No Production database, Production Vercel configuration, or `main` branch was changed by this architecture work.
