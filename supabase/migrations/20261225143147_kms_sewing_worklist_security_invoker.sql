-- Prevent the sewing worklist from bypassing tenant RLS.
-- Explicit tenant filtering is defense in depth; security_invoker ensures
-- underlying table grants and RLS are evaluated as the requesting user.
begin;

drop policy if exists sewing_components_produksi_read on public.project_order_sewing_components;
create policy sewing_components_produksi_read
on public.project_order_sewing_components
for select
to authenticated
using (
  tenant_id = public.app_current_tenant_id()
  and public.onpoint_project_current_role() = 'produksi'
);

create or replace view public.v_project_sewing_components_worklist
with (security_invoker = true)
as
select
  component_id,
  product_id,
  component_name,
  component_type,
  paid_qty,
  bonus_qty,
  sewing_target_qty,
  sewing_status
from public.project_order_sewing_components
where tenant_id = public.app_current_tenant_id()
  and public.onpoint_project_current_role() = 'produksi';

revoke all on public.v_project_sewing_components_worklist from public, anon;
grant select on public.v_project_sewing_components_worklist to authenticated;

commit;
