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
- License / quota management
- Secure password recovery and tenant lifecycle controls

## Deployment model

Use one shared multi-tenant Supabase project for the commercial KMS service, with tenant isolation enforced in database policies and server-side privileged operations. Browser clients must not directly access the tenant registry. Master Admin operations use authenticated Edge Functions and server-only service-role credentials.

## Current integration status

- The ONPOINT repository remains the primary application codebase.
- KMS Edge Function sources have been brought into `supabase/functions/` from the KMS Development project.
- Database hardening migrations are tracked in `supabase/migrations/`.
- ONPOINT Production and KMS Development have received the first tenant registry, sewing-worklist view, storage-mutation, and function search-path hardening changes.
- KMS control-plane tables/RPCs and Edge Functions are not yet deployed together in ONPOINT Production; migration history differs between the two Supabase projects and must be reconciled before automated deployment.
- The `design-mockups` bucket remains public-read for compatibility with the current public-URL flow. A signed-URL migration (including customer approval pages) is required before making it private.
- The current ONPOINT login still uses fixed role-to-email mapping. KMS username login requires a reviewed login UX and a tenant-aware username uniqueness strategy before replacing it.

## Non-negotiable safeguards

1. Every operational table, view, RPC, and Storage mutation must enforce the active tenant.
2. No browser client receives service-role credentials.
3. No tenant registry access is granted directly to `anon` or `authenticated`.
4. All Master Admin actions that affect accounts or tenant state are audited.
5. Preserve the current ONPOINT UI unless a deliberate KMS feature requires a specific addition.
