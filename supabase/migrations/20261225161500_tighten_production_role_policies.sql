-- Align Production role permissions with the explicit Owner/CS/Production matrix
-- already enforced in KMS Development. Tenant-isolation policies remain RESTRICTIVE.
drop policy if exists customers_team_access on public.customers;
drop policy if exists expenses_team_access on public.expenses;
drop policy if exists defects_team_access on public.defects;
drop policy if exists order_items_team_access on public.order_items;
drop policy if exists orders_team_access on public.orders;
drop policy if exists payments_team_access on public.payments;
drop policy if exists settings_team_access on public.settings;
drop policy if exists stock_team_access on public.stock;
drop policy if exists payroll_periods_team_read on public.payroll_periods;

drop policy if exists customers_owner_cs_delete on public.customers;
drop policy if exists customers_owner_cs_insert on public.customers;
drop policy if exists customers_owner_cs_select on public.customers;
drop policy if exists customers_owner_cs_update on public.customers;
create policy customers_owner_cs_delete on public.customers for delete to authenticated
using (app_is_active_user() and app_current_role() in ('owner','cs'));
create policy customers_owner_cs_insert on public.customers for insert to authenticated
with check (app_is_active_user() and app_current_role() in ('owner','cs'));
create policy customers_owner_cs_select on public.customers for select to authenticated
using (app_is_active_user() and app_current_role() in ('owner','cs'));
create policy customers_owner_cs_update on public.customers for update to authenticated
using (app_is_active_user() and app_current_role() in ('owner','cs'))
with check (app_is_active_user() and app_current_role() in ('owner','cs'));

drop policy if exists expenses_owner_all on public.expenses;
create policy expenses_owner_all on public.expenses for all to authenticated
using (app_is_active_user() and app_current_role()='owner')
with check (app_is_active_user() and app_current_role()='owner');

drop policy if exists defects_active_select on public.defects;
drop policy if exists defects_owner_delete on public.defects;
drop policy if exists defects_owner_produksi_insert on public.defects;
drop policy if exists defects_owner_update on public.defects;
create policy defects_active_select on public.defects for select to authenticated
using (app_is_active_user());
create policy defects_owner_delete on public.defects for delete to authenticated
using (app_is_active_user() and app_current_role()='owner');
create policy defects_owner_produksi_insert on public.defects for insert to authenticated
with check (app_is_active_user() and app_current_role() in ('owner','produksi'));
create policy defects_owner_update on public.defects for update to authenticated
using (app_is_active_user() and app_current_role()='owner')
with check (app_is_active_user() and app_current_role()='owner');

drop policy if exists order_items_active_select on public.order_items;
drop policy if exists order_items_owner_cs_delete on public.order_items;
drop policy if exists order_items_owner_cs_insert on public.order_items;
drop policy if exists order_items_owner_cs_update on public.order_items;
create policy order_items_active_select on public.order_items for select to authenticated
using (app_is_active_user() and tenant_id=app_current_tenant_id());
create policy order_items_owner_cs_delete on public.order_items for delete to authenticated
using (app_is_active_user() and tenant_id=app_current_tenant_id() and app_current_role() in ('owner','cs'));
create policy order_items_owner_cs_insert on public.order_items for insert to authenticated
with check (app_is_active_user() and tenant_id=app_current_tenant_id() and app_current_role() in ('owner','cs'));
create policy order_items_owner_cs_update on public.order_items for update to authenticated
using (app_is_active_user() and tenant_id=app_current_tenant_id() and app_current_role() in ('owner','cs'))
with check (app_is_active_user() and tenant_id=app_current_tenant_id() and app_current_role() in ('owner','cs'));

drop policy if exists payments_owner_cs_insert on public.payments;
drop policy if exists payments_owner_cs_select on public.payments;
drop policy if exists payments_owner_cs_update on public.payments;
drop policy if exists payments_owner_delete on public.payments;
create policy payments_owner_cs_insert on public.payments for insert to authenticated
with check (app_is_active_user() and app_current_role() in ('owner','cs'));
create policy payments_owner_cs_select on public.payments for select to authenticated
using (app_is_active_user() and app_current_role() in ('owner','cs'));
create policy payments_owner_cs_update on public.payments for update to authenticated
using (app_is_active_user() and app_current_role() in ('owner','cs'))
with check (app_is_active_user() and app_current_role() in ('owner','cs'));
create policy payments_owner_delete on public.payments for delete to authenticated
using (app_is_active_user() and app_current_role()='owner');

drop policy if exists settings_owner_all on public.settings;
create policy settings_owner_all on public.settings for all to authenticated
using (app_is_active_user() and app_current_role()='owner')
with check (app_is_active_user() and app_current_role()='owner');

drop policy if exists stock_active_select on public.stock;
drop policy if exists stock_owner_delete on public.stock;
drop policy if exists stock_owner_produksi_insert on public.stock;
drop policy if exists stock_owner_produksi_update on public.stock;
create policy stock_active_select on public.stock for select to authenticated
using (app_is_active_user() and app_current_role() in ('owner','cs','produksi'));
create policy stock_owner_delete on public.stock for delete to authenticated
using (app_is_active_user() and app_current_role()='owner');
create policy stock_owner_produksi_insert on public.stock for insert to authenticated
with check (app_is_active_user() and app_current_role() in ('owner','produksi'));
create policy stock_owner_produksi_update on public.stock for update to authenticated
using (app_is_active_user() and app_current_role() in ('owner','produksi'))
with check (app_is_active_user() and app_current_role() in ('owner','produksi'));
