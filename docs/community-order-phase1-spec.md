# Community Order — Final Specification & Phase 1

## Confirmed operating decisions
- Production flow: batch. Deposits remain in a project queue until Owner/CS selects one or more deposits for a production batch.
- A deposit may be split across multiple batches. Only the quantity assigned to a batch is consumed from the unbatched balance.
- Quantity changes after submission are revisions, not destructive edits. Every revision must preserve before/after values, actor, timestamp, and reason in the eventual data implementation.
- Only Owner may close a community project.
- Billing supports both a project-wide accumulated invoice and separate invoices per deposit.
- Project-wide and per-deposit billing must prevent duplicate invoicing of the same deposit quantity.
- Product and price data must ultimately come from the main product/pricelist catalog. Transaction price is snapshotted so later catalog price changes do not rewrite historical transactions.
- Production completions must eventually feed the existing employee payroll period and payroll summary without duplicate payroll entries. This phase does not implement payroll or production persistence.

## Phase 1 scope delivered
- Add an Order Komunitas navigation entry for Owner and CS.
- Add a responsive dashboard with project KPIs and searchable/filterable project list.
- Add project detail view with project summary, deposit history, size/product recap, billing mode selection, and batch selection preview.
- Add browser-only preview actions for creating a sample project, adding a sample deposit, selecting deposits into a batch, recording a sample quantity revision, and Owner-only project close.
- Clearly mark all sample data and actions as preview-only.

## Explicit exclusions
- No Supabase schema changes, SQL execution, RLS/policy changes, or production database writes.
- No changes to main branch.
- No production payroll, invoice, payment, catalog, or production workflow integration yet.
- No migration or replacement of the existing Project Order implementation.

## Next phases
1. Data model and secure persistence design, including projects, deposits, deposit line items/sizes, revisions/audit trail, production batches, and batch allocations.
2. Integrate product/pricelist snapshots, customers, and project/order identity.
3. Integrate project-wide and per-deposit invoices/payments with duplicate-billing controls.
4. Integrate batch SPK, partial batch allocation, production completions, and existing payroll summaries.
5. Test against an isolated test dataset before any production SQL deployment. Production SQL requires a separate explicit approval after presenting exact SQL, impact, backup, and rollback plan.

## Compact hybrid layout refinement
- Compact project workspace with summary metrics at the top and a compact section navigation.
- Sections: Setoran Item, Rekap Ukuran, Batch Produksi, Invoice & Pembayaran, and Riwayat.
- Batch allocation remains quantity-based and supports partial allocation of a deposit.
- Employee payroll totals, wage breakdowns, and payroll widgets are intentionally not displayed in the Community Order module. Production completion can be integrated with the main Employee Payroll module in a later phase without showing payroll inside this workspace.
