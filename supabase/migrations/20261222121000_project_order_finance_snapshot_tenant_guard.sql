-- Tenant-scoped finance snapshot table for Project Order.
-- Requires project_order_hpp_snapshots and Project Order tenant relation keys.

begin;

alter table public.project_order_hpp_snapshots
  drop constraint if exists project_order_hpp_snapshots_product_size_id_key;

create unique index if not exists project_order_hpp_snapshots_tenant_size_key
  on public.project_order_hpp_snapshots(tenant_id,product_size_id);
create unique index if not exists project_order_hpp_snapshots_tenant_id_key
  on public.project_order_hpp_snapshots(tenant_id,snapshot_id);

do $snapshot_constraints$
begin
  if not exists(select 1 from pg_constraint where conname='tenant_id_fkey' and conrelid='public.project_order_hpp_snapshots'::regclass) then
    alter table public.project_order_hpp_snapshots add constraint tenant_id_fkey
      foreign key (tenant_id) references public.tenants(tenant_id) on delete restrict;
  end if;
  if not exists(select 1 from pg_constraint where conname='project_order_fin_hpp_tenant_order_fk' and conrelid='public.project_order_hpp_snapshots'::regclass) then
    alter table public.project_order_hpp_snapshots add constraint project_order_fin_hpp_tenant_order_fk
      foreign key (tenant_id,order_id) references public.orders(tenant_id,order_id) on delete restrict;
  end if;
  if not exists(select 1 from pg_constraint where conname='project_order_fin_hpp_tenant_product_fk' and conrelid='public.project_order_hpp_snapshots'::regclass) then
    alter table public.project_order_hpp_snapshots add constraint project_order_fin_hpp_tenant_product_fk
      foreign key (tenant_id,product_id) references public.project_order_products(tenant_id,product_id) on delete restrict;
  end if;
  if not exists(select 1 from pg_constraint where conname='project_order_fin_hpp_tenant_size_fk' and conrelid='public.project_order_hpp_snapshots'::regclass) then
    alter table public.project_order_hpp_snapshots add constraint project_order_fin_hpp_tenant_size_fk
      foreign key (tenant_id,product_size_id) references public.project_order_product_sizes(tenant_id,product_size_id) on delete restrict;
  end if;
  if not exists(select 1 from pg_constraint where conname='project_order_fin_hpp_tenant_material_fk' and conrelid='public.project_order_hpp_snapshots'::regclass) then
    alter table public.project_order_hpp_snapshots add constraint project_order_fin_hpp_tenant_material_fk
      foreign key (tenant_id,material_id) references public.hpp_material_rates(tenant_id,material_id)
      on delete set null (material_id);
  end if;
end;
$snapshot_constraints$;

drop policy if exists tenant_isolation_guard on public.project_order_hpp_snapshots;
create policy tenant_isolation_guard on public.project_order_hpp_snapshots
  as restrictive for all to authenticated
  using (tenant_id=public.app_current_tenant_id())
  with check (tenant_id=public.app_current_tenant_id());

create index if not exists project_order_hpp_snapshots_tenant_order_idx
  on public.project_order_hpp_snapshots(tenant_id,order_id);

commit;
