-- Make design mockups private and replace permanent public URLs with object paths.
begin;

drop policy if exists authenticated_design_mockups_insert on storage.objects;
drop policy if exists authenticated_design_mockups_update on storage.objects;
drop policy if exists authenticated_design_mockups_delete on storage.objects;
drop policy if exists design_mockups_public_read on storage.objects;
drop policy if exists design_mockups_owner_cs_upload on storage.objects;
drop policy if exists design_mockups_owner_update on storage.objects;
drop policy if exists design_mockups_owner_delete on storage.objects;
drop policy if exists design_mockups_tenant_read on storage.objects;
drop policy if exists design_mockups_tenant_insert on storage.objects;
drop policy if exists design_mockups_tenant_update on storage.objects;
drop policy if exists design_mockups_tenant_delete on storage.objects;

-- A trusted migration context is required because tenant write triggers are
-- designed to reject unscoped browser writes.
set local role service_role;
select set_config('request.jwt.claim.role','service_role',true);
update public.orders
set
  design_mockup_cloud = case
    when design_mockup_cloud like '%/storage/v1/object/public/design-mockups/%'
      then regexp_replace(design_mockup_cloud, '^https?://[^/]+/storage/v1/object/public/design-mockups/', '')
    else design_mockup_cloud
  end,
  design_mockup_local = case
    when design_mockup_local like '%/storage/v1/object/public/design-mockups/%'
      then regexp_replace(design_mockup_local, '^https?://[^/]+/storage/v1/object/public/design-mockups/', '')
    else design_mockup_local
  end
where design_mockup_cloud like '%/storage/v1/object/public/design-mockups/%'
   or design_mockup_local like '%/storage/v1/object/public/design-mockups/%';
reset role;

update storage.buckets set public=false where id='design-mockups';

create policy design_mockups_tenant_read on storage.objects for select to authenticated
using (
  bucket_id='design-mockups'
  and public.app_is_active_user()
  and public.app_current_role() in ('owner','cs')
  and split_part(name,'/',1)='orders'
  and exists (
    select 1 from public.orders o
    where o.order_id=split_part(storage.objects.name,'/',2)
      and o.tenant_id=public.app_current_tenant_id()
  )
);

create policy design_mockups_tenant_insert on storage.objects for insert to authenticated
with check (
  bucket_id='design-mockups'
  and public.app_is_active_user()
  and public.app_current_role() in ('owner','cs')
  and split_part(name,'/',1)='orders'
  and exists (
    select 1 from public.orders o
    where o.order_id=split_part(storage.objects.name,'/',2)
      and o.tenant_id=public.app_current_tenant_id()
  )
);

create policy design_mockups_tenant_update on storage.objects for update to authenticated
using (
  bucket_id='design-mockups'
  and public.app_is_active_user()
  and public.app_current_role()='owner'
  and split_part(name,'/',1)='orders'
  and exists (
    select 1 from public.orders o
    where o.order_id=split_part(storage.objects.name,'/',2)
      and o.tenant_id=public.app_current_tenant_id()
  )
)
with check (
  bucket_id='design-mockups'
  and public.app_is_active_user()
  and public.app_current_role()='owner'
  and split_part(name,'/',1)='orders'
  and exists (
    select 1 from public.orders o
    where o.order_id=split_part(storage.objects.name,'/',2)
      and o.tenant_id=public.app_current_tenant_id()
  )
);

create policy design_mockups_tenant_delete on storage.objects for delete to authenticated
using (
  bucket_id='design-mockups'
  and public.app_is_active_user()
  and public.app_current_role()='owner'
  and split_part(name,'/',1)='orders'
  and exists (
    select 1 from public.orders o
    where o.order_id=split_part(storage.objects.name,'/',2)
      and o.tenant_id=public.app_current_tenant_id()
  )
);

commit;
