# Community Order Phase 2 — Persistence foundation

Status: **draft committed for review; not deployed to Supabase**.

## Scope
This additive migration introduces a separate persistence model for Community Order. It does not modify `orders`, `order_items`, `payments`, employee payroll tables, existing Project Order tables, or existing customer records.

## Data model
- `community_projects`: project/customer snapshot, deadline, status, and billing mode.
- `community_deposits`: dated deposit events within a project.
- `community_deposit_items`: product/fabric/size/quantity and immutable unit-price snapshot. One deposit can contain multiple item rows even though the current UI captures one item at a time.
- `community_deposit_revisions`: append-only before/after quantity history with required reason and actor.
- `community_production_batches`: production batch headers.
- `community_batch_allocations`: partial quantity allocation from a deposit item to a batch.
- `community_invoices` and `community_invoice_items`: invoice headers and immutable product/size/price snapshots, kept separate from legacy regular-order payments.
- `community_invoice_payments`: append-only partial payment records per invoice.

## Authorization
RLS is enabled on all six tables. The role helper resolves the active authenticated user's role from `public.users`. Owner and CS can manage Community Order records; Owner, CS, and Produksi can read them. This is deliberately scoped to these new tables and does not attempt to fix existing application-wide RLS policies.

## Transactional operations
- `community_add_deposit(...)`: creates a deposit header and first item atomically.
- `community_revise_deposit_item(...)`: locks the item, validates existing batch allocations, appends the required before/after/reason audit row, and updates quantity atomically.
- `community_create_batch(...)`: creates a batch and all partial allocations in one transaction.
- `community_close_project(...)`: Owner-only project close operation.
- `community_create_invoice(...)`: creates a project-wide or per-deposit invoice from unbilled deposit items only. Each deposit item can be billed once; later deposits can generate later invoices.
- `community_record_invoice_payment(...)`: records partial payments, rejects overpayment, and updates invoice status to PARTIAL or PAID.
- RPC execution is revoked from PUBLIC and granted to authenticated users; each operation checks the active role.

## Integrity
- Foreign keys prevent deleting projects/deposits/items that have downstream records.
- Quantity and price checks reject invalid values.
- Batch allocations must belong to the same project as their deposit item.
- The allocation trigger locks the source item and rejects aggregate allocation above its deposited quantity, including concurrent allocation attempts.

## Important implementation boundary
The current Community Order UI is still a browser-only preview. This migration is only the persistence foundation. The UI must not be switched to live writes until the client mapping, transactional deposit/revision/batch operations, and isolated role tests are complete. Invoice and payment persistence is now included in this phase. Invoice item snapshots and payments are isolated from the legacy `payments` table; later deposits can be billed without double-billing prior items. Payroll integration remains a later phase.

## Deployment safety
- Do not run this migration against production as part of this commit.
- No Supabase SQL was executed by this work.
- Production deployment requires a verified restorable backup, isolated test project validation, review of the exact SQL, and separate explicit approval.
