-- ONPOINT HPP: support named additional materials with per-piece/per-order rates.
-- This migration was applied to the main ONPOINT database on 2026-12-14.
-- Scope intentionally limited to hpp_cost_rules; production/payroll workflow
-- functions are handled in a separate, later migration.

begin;

alter table public.hpp_cost_rules
  add column if not exists material_group text;

alter table public.hpp_cost_rules
  add column if not exists cost_label text;

alter table public.hpp_cost_rules
  drop constraint if exists hpp_cost_rules_cost_component_check;

alter table public.hpp_cost_rules
  add constraint hpp_cost_rules_cost_component_check
  check (cost_component in (
    'potong','jahit','aplikasi','packing','bahan_tambahan',
    'overhead','finishing','aksesoris'
  ));

alter table public.hpp_cost_rules
  drop constraint if exists hpp_cost_rules_rate_basis_check;

alter table public.hpp_cost_rules
  add constraint hpp_cost_rules_rate_basis_check
  check (rate_basis in ('per_piece','per_kg','per_order'));

update public.hpp_cost_rules
set cost_component = 'bahan_tambahan',
    cost_label = coalesce(nullif(trim(cost_label),''), 'Kemasan tambahan'),
    application_type = null,
    material_group = null,
    category = null,
    size = null,
    sleeve = null,
    rate_basis = case when rate_basis = 'per_order' then 'per_order' else 'per_piece' end,
    updated_at = now()
where cost_component = 'packing';

insert into public.hpp_cost_rules
  (product_group, application_type, cost_component, cost_label, material_group,
   category, size, sleeve, rate_basis, rate_amount, active, notes, updated_at)
select 'Kaos', null, 'bahan_tambahan', seed.cost_label, null,
       null, null, null, seed.rate_basis, seed.rate_amount, true,
       seed.notes, now()
from (values
  ('Plastik Packing'::text, 'per_piece'::text, 220::numeric,
   'Plastik packing satuan; tarif awal ONPOINT Rp220 per pcs.'::text),
  ('Plastik Kresek'::text, 'per_order'::text, 400::numeric,
   'Plastik kresek; tarif awal ONPOINT Rp400 per order.'::text)
) as seed(cost_label, rate_basis, rate_amount, notes)
where not exists (
  select 1
  from public.hpp_cost_rules r
  where r.product_group = 'Kaos'
    and r.cost_component = 'bahan_tambahan'
    and lower(trim(coalesce(r.cost_label,''))) = lower(seed.cost_label)
    and r.application_type is null
    and r.material_group is null
    and r.category is null
    and r.size is null
    and r.sleeve is null
    and r.active = true
);

notify pgrst, 'reload schema';

commit;
