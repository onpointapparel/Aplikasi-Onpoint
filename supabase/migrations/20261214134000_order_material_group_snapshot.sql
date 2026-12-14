-- Preserve the master material group on each regular order.
-- Historical order text is linked only when it matches a master name exactly
-- (ignoring case and surrounding whitespace); unmatched records stay unchanged.

begin;

alter table public.orders
  add column if not exists material_group_snapshot text;

do $$
begin
  if not exists (
    select 1
    from pg_constraint
    where conrelid = 'public.orders'::regclass
      and conname = 'orders_material_group_snapshot_check'
  ) then
    alter table public.orders
      add constraint orders_material_group_snapshot_check
      check (
        material_group_snapshot is null
        or material_group_snapshot in ('cotton','polyester','jersey','other')
      );
  end if;
end;
$$;

update public.orders o
set material_id = m.material_id,
    fabric_price_per_kg_snapshot = coalesce(o.fabric_price_per_kg_snapshot, m.price_per_kg),
    fabric_waste_percent_snapshot = coalesce(o.fabric_waste_percent_snapshot, m.waste_percent),
    material_group_snapshot = coalesce(o.material_group_snapshot, m.material_group)
from public.hpp_material_rates m
where o.material_id is null
  and lower(trim(coalesce(o.kain,''))) = lower(trim(m.material_name));

notify pgrst, 'reload schema';

commit;
