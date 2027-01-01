-- Link each HPP material master to at most one stock item in the same tenant.
-- Existing rows remain unlinked; no stock balance, movement, price, or journal is changed.

alter table public.stock
  add constraint stock_tenant_stock_id_unique unique (tenant_id, stock_id);

alter table public.hpp_material_rates
  add column stock_id text null;

alter table public.hpp_material_rates
  add constraint hpp_material_rates_stock_tenant_fkey
  foreign key (tenant_id, stock_id)
  references public.stock (tenant_id, stock_id)
  on update cascade
  on delete restrict;

create unique index hpp_material_rates_tenant_stock_uq
  on public.hpp_material_rates (tenant_id, stock_id)
  where stock_id is not null;

create index hpp_material_rates_tenant_stock_idx
  on public.hpp_material_rates (tenant_id, stock_id)
  where stock_id is not null;
