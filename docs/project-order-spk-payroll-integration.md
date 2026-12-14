# Project Order — SPK & Payroll Integration Design

Status: design only. No production application code or Supabase schema has been changed by this document.

Branch: `feature/project-order`

## 1. Findings from the existing application

### SPK / print flow
- The order list invokes `openPrintModal('spk', orderId)`.
- The SPK renderer is the `type === 'spk'` branch inside `openPrintModal()`.
- It reads one parent order object from `appData.orders`.
- It expects one shared set of parent fields: `kain`, `sablon`, `notes`, `createdAt`, `deadline`.
- Its size breakdown comes from `o.sizes`; paid and bonus size rows are separated using `isBonusItem()`.
- The SPK currently prints one product-style specification and one size grid. It does not iterate multiple product records.
- The existing SPK already distinguishes paid quantity, free-bonus quantity, and total production quantity. This behavior must be preserved for regular orders.

### Production status flow
- The order list's status dropdown calls `updateOrderStatus(id, newStatus)`.
- `updateOrderStatus()` updates the parent order's single `status`, saves local state, and calls `saveOrderToCloud(o)`.
- The current Kanban and production list filter parent orders by the existing single status.
- Therefore, a Project Order with multiple products cannot safely use only this parent status as the source of truth for product progress.

### Payroll flow
- Payroll periods are stored in `payroll_periods`.
- Payroll snapshots are stored in `payroll_items`; the inspected schema has one row keyed by the period/employee combination (the UI upserts with conflict target `period_id,employee_id`).
- Employees are stored in `employees` with division and per-piece rate.
- `syncJahitPayroll()` currently selects parent orders whose status is `QC & Packing` or `Selesai / Lunas`, and whose `updatedAt` (fallback `createdAt`) falls inside the selected period.
- It sums each selected order's `totalQty` (fallback sum of `sizes[].qty`) and overwrites the employee's aggregate payroll snapshot. It does not store a normalized source row per order or per product.
- Free-bonus quantity is included in the displayed quantity; the current calculation does not subtract bonus pieces from Jahit payroll quantity.
- Sablon payroll is entered manually and increments the aggregate payroll item.

## 2. Project Order SPK behavior

The Project Order SPK should remain one printable document per parent order, but render a separate product section for every row in `project_order_products`.

Each product section should show:
1. Product name/type (e.g. jersey, hoodie, kemeja).
2. Its own material and print/application method.
3. Product-specific notes/specifications.
4. Design/mockup reference or image when available.
5. Its own size breakdown, including paid and free-bonus quantity where applicable.
6. Product quantity and production status.

The document header should show shared parent information once: Project Order number, customer, contact, entry date, deadline, and overall project notes.

The SPK should calculate the total production quantity by summing product quantities, but should not duplicate the parent order into multiple order records. Keep regular-order SPK output unchanged by branching on `order_type === 'PROJECT'` and retaining the existing renderer for regular orders.

## 3. Project production status behavior

- Store status on each project product.
- Keep the parent `orders.status` as a derived summary for existing dashboard compatibility only; it must not overwrite individual product statuses.
- Define the aggregate rule explicitly before implementation. Recommended rule: parent status reflects the least-advanced active product, and becomes complete only when every product is complete. This is a recommendation, not an implemented rule.
- Each product status change should create a row in `project_order_production_logs` with product, previous status, new status, actor, and timestamp.
- Existing regular-order `updateOrderStatus()` should not be repurposed to update project product rows.

## 4. Payroll safety — required before enabling automatic Project Order sync

The existing payroll snapshot is aggregated per employee and period. It cannot reliably answer which order/product quantities were included, nor prevent overlap between regular-order sync and Project Order sync.

Required safeguards:
- Never let the existing regular-order sync count a Project Order parent order.
- Never sum both parent `orders.total_qty` and its child project product quantities.
- Do not add Project Order quantities into the existing aggregate snapshot by a blind increment; re-running sync would duplicate the amount.
- Do not infer completion date from a later unrelated parent-order edit. Project product completion needs a dedicated status-change timestamp/log.
- Do not assume every product attracts the same Jahit or Sablon rate. Rate and eligible division should be explicit per product or per payroll source row.
- **Owner-approved Project Order rule (2026-11-30): all production pieces, including free/bonus pieces, count toward Jahit piecework quantity.** This rule applies to Project Order. Preserve the current regular-order behavior unless separately approved for change.

### Recommended future payroll source ledger

Before Project Order payroll automation, introduce an auditable source ledger with a unique source identity. A proposed logical key is:
`(period_id, employee_id, division, source_type, source_id)`

For Project Order, `source_type` would distinguish product-level sources and `source_id` would be the product record ID. The ledger should retain quantity, rate, amount, completion date, and the linked aggregate `payroll_item_id`. Re-sync should upsert by this unique key, then recompute the aggregate payroll item from its source rows. This is a proposed design only; the exact table name, constraints, RLS policies, and migration must be reviewed before implementation.

For regular orders, a compatible source identity should also be considered if the goal is full duplicate protection across both order types. Do not silently change existing payroll behavior while adding Project Order support.

## 5. Data and UI integration sequence

1. Confirm the final product fields and product status workflow.
2. Add Project Order product sections to the print preview only on the feature branch.
3. Add product-level production board/monitoring, while retaining regular-order views.
4. Design and test the payroll source ledger with duplicate-sync and period-boundary cases.
5. Add Project Order payroll only after the owner approves the rules for division eligibility, rates, and bonus pieces.
6. Add Project Order parent records to shared order/payment/finance flows once transactional persistence and rollback behavior are tested.

## 6. Acceptance tests

### SPK
- Regular order SPK is visually and functionally unchanged.
- One Project Order with three different products prints all three specifications and all size rows.
- Paid and free-bonus rows are clearly distinguished per product.
- Product notes and design references do not leak into another product section.
- Printed total equals the sum of all product quantities exactly once.

### Production
- Changing product A's status does not change product B's status.
- Parent summary changes only according to the approved aggregate rule.
- Every product status transition is auditable.
- Regular order status updates continue working as before.

### Payroll
- Re-running sync twice does not increase quantity or gross pay twice.
- One parent Project Order is never counted in regular-order sync and product sync simultaneously.
- Multiple products in one Project Order are counted as distinct sources.
- A source cannot be counted twice for the same employee/division/period.
- Closed periods reject new or changed source snapshots.
- Bonus-piece treatment is tested against the owner-approved payroll policy.

## 7. Confirmed payroll rule\n\nThe owner confirmed that all Project Order pieces count toward Jahit piecework, including free/bonus pieces. For example, 95 paid pieces plus 5 bonus pieces produce 100 payable piecework units. The rate remains employee/product configuration and is not fixed by this rule. This confirmation does not change the existing regular-order payroll implementation.\n\n## 8. Explicit non-actions
- No SQL migration was applied.
- No production Supabase data was written.
- No production branch or live application file was changed.
- No changes were made to the existing payroll implementation.
