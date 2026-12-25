# Supabase Edge Functions

These sources are maintained in the ONPOINT APPAREL repository as the KMS operational codebase.

| Function | Verify JWT | Purpose |
|---|---:|---|
| `kms-master-admin` | true | Master Admin verification, tenant/account listing, account creation and status changes, audit history |
| `kms-admin` | true | Tenant-scoped account administration |
| `kms-auth` | false | Username/role/password login; verifies credentials and active tenant itself |
| `onpoint-owner-password` | true | Owner password management with tenant checks |
| `approval-gateway` | false | Public approval-token validation and 15-minute signed mockup URLs |

## Deployment guardrails

- Never place `SUPABASE_SERVICE_ROLE_KEY` in browser code.
- `kms-auth` must keep Verify JWT disabled only because its handler performs credential verification and creates the user session.
- `approval-gateway` must keep Verify JWT disabled because customer approval links are bearer-token links. It validates a 48-64 character high-entropy token against a single order, checks tenant status, and only then creates a short-lived signed URL.
- Keep `design-mockups` private. Do not call `getPublicUrl()` for this bucket.
- `kms-master-admin` invokes privileged database RPCs with the verified caller JWT so PostgreSQL can validate `auth.uid()`. Service-role credentials are used only for server-side Auth administration and read operations.
- ONPOINT Production has a legacy text `users.user_id` key. Its KMS RPCs preserve that format; do not replay the UUID-based Development schema blindly into Production.
- The production `kms_private.master_admins` table has no provisioned identity yet. Do not elevate a tenant Owner automatically. Provision a separate Master Admin Auth identity through a controlled server-side bootstrap process.
- Reconcile the ONPOINT Production and KMS Development migration ledgers before automated deployment.
- Keep the source of truth in this repository; deploy from reviewed files rather than editing Edge Functions directly in the dashboard.
