# Production Readiness Audit — 13 December 2026

## Scope

Read-only comparison of:
- Production Supabase project: `onpoint-apparel-v2` (`feuycibgkdiyzvrvltbc`)
- Development Supabase project: `konveksi-management-system-dev` (`dugpkhguktgbmpnlzpfi`)
- Application branch: `feature/project-order`
- Application revision reviewed: `575b995f1f43f950391a2c8acd11ffab6a760de1`

No Production DDL/DML, Auth changes, Storage writes, Vercel configuration changes, or branch merge/deploy actions were performed.

The companion SQL file `supabase/deployment/production_compatibility_preflight.sql` contains SELECT-only checks. It was executed against Production and returned the findings below.

## Executive result

**Production is not yet compatible with the current Project Order / Community Order migration package. Do not apply the package or point the feature branch at Production yet.**

Production is healthy and reachable (PostgreSQL 17.6), but it has the legacy single-business schema. Development has the additional tenant foundation and feature schemas that the current package assumes.

Production's Supabase migration history currently returns zero recorded migrations. Development reports 20 migrations. The Production baseline therefore needs to be established deliberately before adopting the new migration sequence; do not replay Development's migration history wholesale.

## Production data snapshot

Exact row counts read during this audit (counts can change as the live application is used):

| Public table | Rows |
|---|---:|
| audit_log | 414 |
| customers | 49 |
| defects | 0 |
| employees | 2 |
| expenses | 30 |
| notifications | 12 |
| order_items | 262 |
| orders | 55 |
| payments | 96 |
| payroll_items | 3 |
| payroll_payments | 0 |
| payroll_periods | 4 |
| settings | 5 |
| stock | 5 |
| users | 3 |

Production has one Storage bucket, `design-mockups`, containing 34 objects (about 30.8 MB at inspection time). Storage must be backed up separately from PostgreSQL.

All three application profile rows are linked to Auth users, and active Owner, CS, and Produksi mappings were found.

## Confirmed blockers

1. **Tenant foundation is missing in Production.** `public.tenants`, `app_current_tenant_id()`, and `enforce_row_tenant_id()` are absent.
2. **Core tenant columns are missing.** The current package expects `tenant_id uuid` on users, customers, orders, order_items, payments, employees, payroll_periods, payroll_items, payroll_payments, expenses, stock, defects, notifications, and settings.
3. **Project Order objects are missing.** All 11 Project Order / piecework relations required by the current package are absent.
4. **Community Order objects are missing.** All 12 Community Order relations required by the current package are absent.
5. **Production migration history is empty.** Development has 20 recorded migrations. A Production-specific baseline and migration-history plan is required; do not replay Development's full migration list.
6. **Existing role security differs.** RLS is enabled on all 15 Production public tables, but 14 authenticated policies have unrestricted `true` predicates. RLS being enabled does not by itself provide role or tenant isolation. The migration must preserve access during cutover while replacing broad policies with tested role-aware and tenant-scoped policies.

## Data-integrity finding requiring manual review

There are **4 rows in `payments` whose `order_id` has no matching row in `orders`**. They are historical records. Preserve them; do not delete them, auto-attach them to another order, or add a constraint that would make existing data invalid. Reconcile their business meaning separately before any relationship change.

The following checks returned no orphan rows: order_items-to-orders, payroll_items-to-employees, payroll_items-to-payroll_periods, payroll_payments-to-payroll_items. All three users had Auth links.

## Production vs Development schema drift

The two environments must not be treated as identical schemas. Confirmed differences include:

- `users.user_id`: Production text; Development uuid. Production also has `password_hash`; Development has `username` and `tenant_id`.
- `orders.deadline`: Production timestamptz; Development text. Production has an additional `color` field.
- `payments.date`, `expenses.date`, `defects.date`, and `payroll_payments.payment_date`: Production timestamptz; Development date.
- `defects.qty`: Production numeric; Development integer.
- `notifications`: Production has `customer` and `created_by`; Development has `title`, `body`, and `tenant_id`. Both include `message`.
- `settings.description` exists in Production but not Development.
- `audit_log` exists in Production (414 rows) but is absent from the current Development public-table list.

**Compatibility rule:** preserve Production-only columns and the Production data types unless code review and a tested migration prove a conversion is required. Do not replace the Production schema with a Development dump.

## Application and Vercel deployment warning

The reviewed Preview branch hardcodes the Development Supabase URL/publishable key and uses Development-only CS/Produksi Auth email mappings. The existing `main` branch contains Production Supabase configuration and Production Auth mappings. The Vercel project currently has no environment variables listed for Supabase configuration.

Therefore, **do not merge `feature/project-order` directly to `main`**: it would risk shipping the Development endpoint and test login identities. Before release, implement and verify an environment-aware public Supabase config (publishable key only) and role-login mapping for Preview vs Production. Never expose a service-role/secret key in browser code.

## Recommended Production migration sequence

1. Obtain and verify a restorable full backup of PostgreSQL schema/data/functions/triggers/RLS/grants/Auth dependencies, and a separate Storage export. A CSV export alone is not a full backup. Test restore in an isolated environment.
2. Create a Production-specific tenant bootstrap migration: create the ONPOINT tenant; add tenant_id to existing core tables; map existing ONPOINT profiles and all legacy rows to that tenant; preserve existing user_id type and legacy-only columns; add tenant guards and role-aware RLS. Backfill and validate before setting NOT NULL/FKs.
3. Resolve the four orphan payments as documented, without deleting them. Ensure the bootstrap does not impose a new FK on these historic rows unless they are reconciled.
4. Establish a Production migration-history baseline that accurately represents the existing schema; then apply only reviewed additive migrations in dependency order.
5. Apply Project Order and validate regular orders, DP/payment behavior, sewing assignment/completion, and payroll synchronization.
6. Apply Community Order and validate deposits, revisions, batches, invoices, and piecework payroll.
7. Configure Vercel Preview to use Development and Production deployment to use Production. Test both deployment targets and the three roles before release.
8. Only after all gates pass, schedule a maintenance window and obtain explicit approval for Production changes.

## Current status

- Read-only compatibility preflight: **executed successfully** against Production.
- Preflight outcome: **BLOCKED** (expected tenant / Project Order / Community Order prerequisites missing).
- Production changes made by this audit: **none**.
- Branch changes made by this audit: only the two audit artifacts in `feature/project-order`.
- Production backup: **not yet created or restore-tested**.
