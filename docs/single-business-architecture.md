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

The Development database still contains legacy tenant scaffolding for compatibility with its existing preview/test environment. We did not drop those Development objects or alter its existing records. The personal Production schema is already tenant-free, and the release package below is tested against a tenant-free database fixture.

The feature preview remains connected to the isolated Development project. This is intentional: preview testing must not send feature-branch requests to the Production database before the backup and schema rollout gates are met.

## Database deployment rule

The Development project contains multi-tenant test scaffolding from an earlier architecture experiment. It has 46 `tenant_id` columns, tenant-aware row policies/triggers, and commercial tenant/quota objects. These are Development-only and must not be copied into the personal ONPOINT Production project.

For Production, use the consolidated, tenant-free package:

- `supabase/deployment/single_business_apply.sql`

It combines the reviewed base migrations and the role-security layer into one transaction. Do not run the component migrations separately and then run the consolidated package again. `single_business_security.sql` is retained as a reviewable source component; it is already included in the consolidated package.

Do **not** apply these Development tenant migrations to ONPOINT Production:
- `20261213110000_project_order_tenant_isolation.sql`
- `20261213113000_community_order_tenant_isolation.sql`
- `20261213120000_core_app_tenant_isolation.sql`
- `20261213130000_community_rpc_tenant_hardening.sql`
- `20261213139000_project_safe_employee_view.sql`
- `20261213140000_safe_tenant_views.sql`

The tenant-free security layer recreates the trusted role helpers and safe employee / Community Order views without tenant predicates. It also limits the feature RPCs to authenticated callers; each write RPC retains its internal Owner/CS/Produksi role check.

## Validation completed (2026-12-13)

The dedicated `ONPOINT Single-Business CI` workflow applied the exact consolidated package to a clean PostgreSQL 17 database fixture containing no tenant table, no `tenant_id` column, and no tenant helper. It passed:
- JavaScript syntax checks.
- Tenant-free schema assertion.
- Owner / CS / Produksi role resolution.
- Atomic Project Order save with initial DP and customer.
- Community Order deposit, batch allocation, assignment, and completion reporting.
- Role-based operational and payroll visibility.
- Owner Sablon payroll synchronization and protected RPC grants.

The run completed successfully: [ONPOINT Single-Business CI](https://github.com/onpointapparel/Aplikasi-Onpoint/actions/runs/49092130634). This is isolated CI evidence, not a live Production restore or user-account login test.

The Development database also accepted the tenant-free role/security layer, and its current feature tables remained intact. This did not remove the Development project's older tenant columns/policies.

The read-only Production preflight found:
- No tenant table, `tenant_id` column, or tenant-context helper: PASS.
- All three active role mappings are linked to Auth: PASS.
- RLS is enabled on all existing public tables: PASS.
- Project Order and Community Order tables are still missing: expected before rollout.
- Fourteen legacy authenticated policies have unrestricted predicates and require an access review.
- Four historical payments have no matching order and must be preserved/reconciled.
- Storage has one bucket and 34 objects; Storage backup is still required.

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
