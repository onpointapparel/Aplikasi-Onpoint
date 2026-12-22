-- Add tenant-composite keys when adopting legacy HPP master tables.
begin;

alter table public.hpp_material_rates
  drop constraint if exists hpp_material_rates_material_name_key;

do $hpp_keys$
begin
  if not exists(select 1 from pg_constraint where conname='hpp_material_rates_tenant_name_key' and conrelid='public.hpp_material_rates'::regclass) then
    alter table public.hpp_material_rates add constraint hpp_material_rates_tenant_name_key unique (tenant_id,material_name);
  end if;
  if not exists(select 1 from pg_constraint where conname='hpp_material_rates_tenant_material_key' and conrelid='public.hpp_material_rates'::regclass) then
    alter table public.hpp_material_rates add constraint hpp_material_rates_tenant_material_key unique (tenant_id,material_id);
  end if;
  alter table public.hpp_size_consumption
    drop constraint if exists hpp_size_consumption_material_id_fkey,
    drop constraint if exists hpp_size_consumption_product_group_material_id_category_siz_key;
  if not exists(select 1 from pg_constraint where conname='hpp_size_consumption_material_tenant_fk' and conrelid='public.hpp_size_consumption'::regclass) then
    alter table public.hpp_size_consumption add constraint hpp_size_consumption_material_tenant_fk
      foreign key (tenant_id,material_id) references public.hpp_material_rates(tenant_id,material_id)
      on update cascade on delete restrict;
  end if;
  if not exists(select 1 from pg_constraint where conname='hpp_size_consumption_tenant_unique' and conrelid='public.hpp_size_consumption'::regclass) then
    alter table public.hpp_size_consumption add constraint hpp_size_consumption_tenant_unique
      unique (tenant_id,product_group,material_id,category,size,sleeve);
  end if;
end;
$hpp_keys$;

create unique index if not exists orders_tenant_order_key on public.orders(tenant_id,order_id);
create unique index if not exists order_items_tenant_item_key on public.order_items(tenant_id,item_id);
create unique index if not exists order_item_hpp_snapshots_tenant_item_key on public.order_item_hpp_snapshots(tenant_id,item_id);
commit;
