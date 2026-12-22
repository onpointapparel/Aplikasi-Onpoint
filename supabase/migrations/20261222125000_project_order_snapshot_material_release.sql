-- Preserve historical Project Order HPP snapshots when a material master is deleted.
alter table public.project_order_hpp_snapshots
  drop constraint if exists project_order_fin_hpp_tenant_material_fk;
alter table public.project_order_hpp_snapshots
  add constraint project_order_fin_hpp_tenant_material_fk
  foreign key (tenant_id,material_id)
  references public.hpp_material_rates(tenant_id,material_id)
  on delete set null (material_id);
