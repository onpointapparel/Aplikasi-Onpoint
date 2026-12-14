-- Link regular order form to the single HPP material master.
-- The historical kain text is retained as a readable snapshot.
-- Only Owner and CS can read the catalog; writes remain Owner-only.

begin;

alter table public.hpp_material_rates
  drop constraint if exists hpp_material_rates_material_group_check;

alter table public.hpp_material_rates
  add constraint hpp_material_rates_material_group_check
  check (material_group in ('cotton','polyester','jersey','other'));

alter table public.orders
  add column if not exists material_id uuid;

alter table public.orders
  add column if not exists fabric_price_per_kg_snapshot numeric(14,2);

alter table public.orders
  add column if not exists fabric_waste_percent_snapshot numeric(6,2);

do $$
begin
  if not exists (
    select 1
    from pg_constraint
    where conrelid = 'public.orders'::regclass
      and conname = 'orders_material_id_fkey'
  ) then
    alter table public.orders
      add constraint orders_material_id_fkey
      foreign key (material_id)
      references public.hpp_material_rates(material_id)
      on delete set null;
  end if;
end;
$$;

create index if not exists idx_orders_material_id
  on public.orders(material_id)
  where material_id is not null;

-- The order form is used by Owner and CS. This policy is read-only;
-- existing hpp_materials_manage_owner policy remains the only write policy.
drop policy if exists hpp_materials_read_order_team on public.hpp_material_rates;

create policy hpp_materials_read_order_team
  on public.hpp_material_rates
  for select
  to authenticated
  using (public.onpoint_piecework_current_role() in ('owner','cs'));

grant select on public.hpp_material_rates to authenticated;

notify pgrst, 'reload schema';

commit;
