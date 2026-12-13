-- Least-privilege grants for Community Order audit and payroll tables.
begin;
revoke all on table
 public.community_projects,public.community_deposits,public.community_deposit_items,
 public.community_deposit_revisions,public.community_production_batches,public.community_batch_allocations,
 public.community_invoices,public.community_invoice_items,public.community_invoice_payments,
 public.community_batch_worker_assignments,public.community_piecework_completions,
 public.community_payroll_sync_snapshots
from authenticated;

grant select,insert,update,delete on
 public.community_projects,public.community_deposits,public.community_deposit_items,
 public.community_production_batches,public.community_batch_allocations to authenticated;
grant select,insert on public.community_deposit_revisions to authenticated;
grant select on
 public.community_invoices,public.community_invoice_items,public.community_invoice_payments,
 public.community_batch_worker_assignments,public.community_piecework_completions,
 public.community_payroll_sync_snapshots to authenticated;
commit;
