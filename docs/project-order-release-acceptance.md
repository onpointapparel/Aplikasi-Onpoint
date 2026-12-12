# ONPOINT Project Order & Community Order — Release Acceptance Checklist

**Branch:** `feature/project-order`  
**Status:** Automated database/CI checks pass on the current feature branch. Browser acceptance and production restore validation are still required.  
**Safety:** Run all manual scenarios only against an isolated staging project with test data. Do not use the production Supabase project until a full backup has been restored successfully in an isolated environment and a separate approval is given.

## 1. Test environment

- [ ] Deploy the feature branch to a private Preview/staging URL only after the owner authorizes a staging deployment.
- [ ] Use an isolated Supabase project, never the production project.
- [ ] Apply `project_order_apply.sql`, then run `community_order_preflight.sql`, then `community_order_apply.sql`.
- [ ] Create test accounts for Owner, CS, and Produksi and verify each account maps to the correct active `public.users` role.
- [ ] Create test employees for Jahit and Sablon, one open payroll period, and test customers.
- [ ] Record the migration version, app commit, test date, and tester.

## 2. Project Order — Owner

- [ ] Create a Project Order and confirm it is distinguished from a regular order.
- [ ] Add multiple product types and size breakdowns; refresh and confirm all records persist.
- [ ] Open Master Tarif, add/change a tariff, and confirm only Owner can manage it.
- [ ] Create sewing components with paid and bonus quantities.
- [ ] Split one component across multiple tailors; ensure assigned quantity cannot exceed the target.
- [ ] Record partial completions for each tailor and confirm remaining quantities update.
- [ ] Confirm each completion uses its immutable rate snapshot, including bonus pieces.
- [ ] Sync Jahit payroll and confirm each selected employee's Project Order completions appear once.
- [ ] Open Gaji Karyawan > Rincian and verify the Project Order source rows, qty, tariff, and amount.
- [ ] Record a partial payroll payment and confirm paid/remaining balances remain correct after re-sync.

## 3. Community Order — Owner and CS

- [ ] Create a Community Order project and add a customer/deposit.
- [ ] Add items with product, fabric, size, quantity, unit price, and application type.
- [ ] Revise a deposit quantity with a reason; verify old/new values remain in the append-only revision history.
- [ ] Create a production batch with partial quantities; verify unallocated quantities remain available for later batches.
- [ ] Create another batch from the remaining quantity; ensure allocations across batches never exceed the deposit quantity.
- [ ] Assign Jahit workers. For Plastisol, choose Jahit or Sablon explicitly; Cancel must cancel the operation rather than silently selecting Jahit.
- [ ] Verify CS can create deposits, revise quantities, create batches, and assign workers, but cannot report completions or read wage details.
- [ ] Verify Owner can close the project; CS and Produksi cannot close it.

## 4. Community Order — Produksi

- [ ] Open the Community Order work panel and verify project, batch, product, size, employee, division, assigned qty, completed qty, and remaining qty.
- [ ] Report partial completion and then the remaining completion.
- [ ] Retry a completion using the same request key in the API test; verify it is idempotent and does not duplicate payroll.
- [ ] Attempt over-completion and confirm the database rejects it.
- [ ] Attempt to report against a cancelled batch and confirm the database rejects it.
- [ ] Verify Produksi can report completions but cannot assign workers, sync payroll, or read wage/rate snapshots.

## 5. Payroll integration

- [ ] Confirm Project Order Jahit and Community Order Jahit appear in the unified piecework source view.
- [ ] Sync Jahit payroll and compare total qty/gross against the completion ledger for each employee and period.
- [ ] Sync Community Sablon payroll twice; confirm the second sync does not add duplicate qty or gross.
- [ ] Verify manual Sablon payroll qty/gross and existing payroll payments are preserved by Community Sablon sync.
- [ ] Verify Community Order detail appears in Gaji Karyawan for Owner, with project, batch, deposit, product, size, application, completion date, qty, tariff, and amount.
- [ ] Verify CS and Produksi receive no Community payroll detail rows.
- [ ] Verify closed payroll periods reject new production completions and payroll synchronization.
- [ ] Verify all payment records and historical payroll rows remain unchanged by synchronization.

## 6. Invoices and project closure

- [ ] Test invoice mode per project and per deposit.
- [ ] Record partial invoice payments and confirm balance/status update.
- [ ] Confirm overpayment is rejected.
- [ ] Confirm duplicate invoice/payment requests do not create duplicate financial records.
- [ ] Confirm project closure is Owner-only and closed projects reject further prohibited actions.

## 7. UI and session checks

- [ ] Test login/logout for Owner, CS, and Produksi.
- [ ] Verify role-specific navigation and buttons.
- [ ] Test desktop and mobile widths, including horizontal scrolling for detail tables.
- [ ] Verify light/dark mode persists and does not break Community Order or payroll views.
- [ ] Verify Indonesian date display and Jakarta (WIB) default date for production entries.
- [ ] Verify cancel buttons/prompts leave data unchanged.
- [ ] Check browser console and Network panel for failed requests, permission errors, or missing views.

## 8. Go-live gates

Do not merge, deploy, or apply SQL to production until every item below is evidenced:

- [ ] Project Order CI and Community Order CI pass on the final reviewed commit.
- [ ] Supabase Local CI passes on the final reviewed commit.
- [ ] Browser acceptance passes for all three roles on isolated staging.
- [ ] Full logical backup of database schema/data is stored outside the project.
- [ ] Storage objects are exported separately where applicable.
- [ ] Auth/user mapping and required project settings are documented securely.
- [ ] Backup is restored successfully into an isolated Supabase project and critical row counts/relationships are checked.
- [ ] Project Order and Community Order preflight scripts pass on the approved target.
- [ ] Maintenance window and rollback/forward-fix plan are approved.
- [ ] Owner gives explicit approval for production migration and a separate approval for app deployment/merge.

## Known limitation to review before go-live

The existing regular-order payroll fallback is status-based and treats eligible legacy orders as belonging to the employee selected during sync. It is not a multi-worker attribution ledger. Do not reinterpret or silently change historical regular-order payroll during this feature release; review that existing business rule separately before enabling multi-worker payroll for regular orders.
