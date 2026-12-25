-- KMS tenant foundation hardening.
-- Targeted first rollout: KMS Development only.
-- Production ONPOINT is intentionally not modified by this migration.
--
-- Tenant registry is a control-plane table. Browser clients must never read
-- or mutate it directly. Application Master Edge Functions use service_role.
begin;

alter table public.tenants enable row level security;
alter table public.tenants force row level security;
drop policy if exists tenants_master_admin_select on public.tenants;
drop policy if exists tenants_master_admin_manage on public.tenants;
revoke all on table public.tenants from public, anon, authenticated;
grant all on table public.tenants to service_role;

-- Trigger functions are not RPC endpoints. PostgreSQL triggers continue to
-- invoke the trigger function after direct EXECUTE is revoked.
revoke all on function public.expense_category_guard() from public, anon, authenticated;

-- Current object keys use orders/<order_id>/<filename>. Resolve the order and
-- verify its tenant before permitting browser-side mutations. Keep the existing
-- public-read behavior temporarily because the current app uses getPublicUrl().
drop policy if exists design_mockups_owner_cs_upload on storage.objects;
drop policy if exists design_mockups_owner_delete on storage.objects;
drop policy if exists design_mockups_owner_update on storage.objects;

create policy design_mockups_owner_cs_upload
on storage.objects
for insert
to authenticated
with check (
  bucket_id = 'design-mockups'
  and public.app_is_active_user()
  and public.app_current_role() in ('owner','cs')
  and split_part(name, '/', 1) = 'orders'
  and exists (
    select 1 from public.orders o
    where o.order_id = split_part(name, '/', 2)
      and o.tenant_id = public.app_current_tenant_id()
  )
);

create policy design_mockups_owner_delete
on storage.objects
for delete
to authenticated
using (
  bucket_id = 'design-mockups'
  and public.app_is_active_user()
  and public.app_current_role() = 'owner'
  and split_part(name, '/', 1) = 'orders'
  and exists (
    select 1 from public.orders o
    where o.order_id = split_part(name, '/', 2)
      and o.tenant_id = public.app_current_tenant_id()
  )
);

create policy design_mockups_owner_update
on storage.objects
for update
to authenticated
using (
  bucket_id = 'design-mockups'
  and public.app_is_active_user()
  and public.app_current_role() = 'owner'
  and split_part(name, '/', 1) = 'orders'
  and exists (
    select 1 from public.orders o
    where o.order_id = split_part(name, '/', 2)
      and o.tenant_id = public.app_current_tenant_id()
  )
)
with check (
  bucket_id = 'design-mockups'
  and public.app_is_active_user()
  and public.app_current_role() = 'owner'
  and split_part(name, '/', 1) = 'orders'
  and exists (
    select 1 from public.orders o
    where o.order_id = split_part(name, '/', 2)
      and o.tenant_id = public.app_current_tenant_id()
  )
);

commit;
