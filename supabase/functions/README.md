# Supabase Edge Functions

These sources were synchronized from the KMS Development project on 2026-12-25.

| Function | Source version | Verify JWT | Purpose |
|---|---:|---:|---|
| `kms-master-admin` | 8 | true | Master Admin verification, tenant/account listing, account creation and status changes, audit history |
| `kms-admin` | 3 | true | Tenant-scoped account administration |
| `kms-auth` | 3 | false | Username/role/password login; performs its own credential verification |
| `onpoint-owner-password` | 2 | true | Owner password management with tenant checks |

## Deployment guardrails

- Never place `SUPABASE_SERVICE_ROLE_KEY` in browser code.
- Deploy `kms-auth` with Verify JWT disabled only because its handler validates the supplied credentials itself. Keep all other functions on Verify JWT.
- Do not deploy these functions to a project until their required KMS schema, RPCs, Auth configuration, and secrets have been reconciled and tested in that project.
- The KMS Development database currently contains additional control-plane tables and functions not yet present in ONPOINT Production. These source files are therefore versioned here but are not automatically deployed to Production by this change.
- Keep the source of truth in this repository; deploy from reviewed files rather than editing Edge Functions directly in the dashboard.
