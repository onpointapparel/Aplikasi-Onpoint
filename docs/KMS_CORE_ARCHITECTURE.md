# KMS Core Architecture

## Product foundation

ONPOINT APPAREL V2 is the operational application core for KONVEKSI Management System (KMS). Preserve its existing operational workflows and UI while extending it with a commercial control plane.

### Operational core (ONPOINT)

- Customers, orders, order items, payments and approvals
- Production, Project Order, Community Order and SPK
- HPP, materials, production rates and payroll
- Stock, expenses, accounting and financial reporting

### Commercial control plane (KMS)

- Application Master / Master Admin
- Tenant provisioning and business profile configuration
- Account provisioning, activation and audit history
- License / quota and payment-capacity foundations
- Secure password recovery and tenant lifecycle controls

## Deployment model

Use one shared multi-tenant Supabase project for the commercial KMS service, with tenant isolation enforced in database policies and server-side privileged operations. Browser clients must not directly access the tenant registry. Master Admin operations use authenticated Edge Functions and server-only service-role credentials.

## Current integration status

- The ONPOINT repository remains the primary application codebase.
- KMS Edge Function sources are versioned under `supabase/functions/`.
- Database hardening and KMS control-plane migrations are versioned under `supabase/migrations/`.
- ONPOINT Production and KMS Development have tenant registry, sewing-worklist view, storage-mutation, function search-path and community transaction RPC hardening.
- `design-mockups` is private in both projects. Existing Supabase public URLs were normalized to object paths; internal previews use short-lived signed URLs.
- Customer approval uses `approval-gateway`: it validates the high-entropy per-order token and issues a 15-minute signed mockup URL. The browser never receives a service-role key.
- The main app stores mockup object paths, not permanent public URLs. Its login cache and sync queue are scoped by tenant.
- `kms-auth` uses username + role + password and refuses login when the mapped user is inactive, has no tenant, or belongs to an inactive tenant.
- KMS quota, payment-capacity, audit and password-recovery tables are present in ONPOINT Production. The production schema retains its existing text `users.user_id`; KMS account RPCs generate and accept text user IDs rather than converting existing operational identifiers.
- The production `kms_private.master_admins` table is intentionally empty. No existing business Owner account was automatically elevated to Master Admin. The schema and Edge Functions are deployed, but a separate Master Admin identity must be securely provisioned before Master Admin actions can succeed.
- Direct schema usage and table privileges on `kms_private.master_admins` are revoked from `anon` and `authenticated`. RLS is not yet enabled on this private table and must be enabled before the final security sign-off.
- ONPOINT Production and KMS Development still have divergent migration ledgers. Reconcile the ledgers before using automated migration replay against either database.

## Non-negotiable safeguards

1. Every operational table, view, RPC, and Storage mutation must enforce the active tenant.
2. No browser client receives service-role credentials.
3. No tenant registry or Master Admin registry access is granted directly to `anon` or `authenticated`.
4. All Master Admin actions that affect accounts or tenant state are audited.
5. Keep private mockup access token-gated or authenticated; never revert to public bucket access.
6. Preserve the current ONPOINT UI unless a deliberate KMS feature requires a specific addition.
