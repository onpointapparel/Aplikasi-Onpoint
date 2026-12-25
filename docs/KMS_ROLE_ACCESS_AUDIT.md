# KMS / ONPOINT role-access audit

Date: 2026-12-25  
Environment: ONPOINT Production (Supabase project `feuycibgkdiyzvrvltbc`), compared with KMS Development.

## Production policy hardening applied

The Production database had permissive `*_team_access` policies granting `ALL` operations to Owner, CS, and Production on tables where Development used narrower per-command policies. PostgreSQL permissive policies combine with OR, so those broad policies could override the intended command-specific restrictions.

Removed broad policies:
- `customers_team_access`
- `expenses_team_access`
- `defects_team_access`
- `order_items_team_access`
- `orders_team_access`
- `payments_team_access`
- `settings_team_access`
- `stock_team_access`
- `payroll_periods_team_read`

Replaced them with explicit per-role/per-command policies matching the Development model. Existing RESTRICTIVE tenant isolation guards remain enabled and unchanged.

## Expected role matrix

| Resource | Owner | CS | Produksi |
|---|---|---|---|
| Customers | Read/write | Read/write | No direct access |
| Expenses | Read/write | No direct access | No direct access |
| Defects | Read/update/delete; create | Read | Read/create |
| Orders | Read/update; create/delete | Read/update; create/delete | Read/update |
| Order items | Read | Read | Read |
| Payments | Read/create/update/delete | Read/create/update | No direct access |
| Settings | Read/write | No direct access | No direct access |
| Stock | Read/write/delete | Read | Read/write |
| Payroll periods | Read/write | No direct access | No direct access |
| Employees | Read/write | No direct access | No direct access |
| Payroll items/payments | Read/write | No direct access | No direct access |

## Database-level verification

Tested using actual active Production Auth user IDs while switching the SQL session to the `authenticated` database role. The session identity was set through the Postgres JWT claim context; no password was read or changed.

Observed visible row counts:
- Owner: customers 52, expenses 41, orders 56, order items 269, payments 102, settings 5, stock 5, payroll periods 4.
- CS: customers 52, expenses 0, orders 56, order items 269, payments 102, settings 0, stock 5, payroll periods 0.
- Produksi: customers 0, expenses 0, orders 56, order items 269, payments 0, settings 0, stock 5, payroll periods 0.

The defects table currently returns zero rows for all three roles; its command-level policies were compared with Development but row visibility cannot be proven from an empty table.

All base tables in the exposed `public` schema have RLS enabled in both environments. The Production and Development tenant guards remain RESTRICTIVE.

## Important distinction

These are database RLS tests, not full browser/API tests. They verify read visibility and inspect write policies; they do not replace a real client test of every insert/update/delete flow. The Production and Development policy catalogs still differ in names/counts because their migration histories diverged. Keep the schema/migration reconciliation task open and do not replay historical migrations automatically.

## Additional security checks

- Public base tables with RLS disabled: 0 in Production and 0 in Development.
- Public `SECURITY DEFINER` functions: 28 in Production and 27 in Development; every one has a pinned `search_path`.
- A static guard-presence scan of authenticated-callable public `SECURITY DEFINER` functions found no function missing all recognized identity/tenant/role guard patterns. This is a heuristic source scan, not a substitute for manual review of every code path.
- Supabase Security Advisor still reports 21 callable `SECURITY DEFINER` warnings in Production and 22 in Development. These include intended RPCs and context helpers; each requires individual review before changing its grant or security mode. No blanket revoke was applied.
- Leaked Password Protection remains disabled because the organization is on the Free plan; Supabase documents this feature as Pro and above.

## Cross-tenant isolation test

- A temporary tenant row was created inside a transaction for each active Production role (Owner, CS, Produksi).
- Each user's tenant mapping was temporarily switched to that test tenant, the SQL session was set to `authenticated`, and the same tenant-scoped resources were queried.
- All three roles saw 0 rows for orders, customers, payments, and expenses while mapped to the temporary tenant.
- The transaction was rolled back. A follow-up query confirmed 0 leftover test tenants.
- This validates the restrictive tenant guards against existing Production rows without leaving test data behind.
