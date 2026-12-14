-- Safe Owner-only deletion for HPP master materials.
-- Associated size-consumption setup is removed; historic orders and item HPP
-- snapshots keep their stored text/cost snapshots and only lose the master FK.

begin;

create or replace function public.hpp_delete_material(p_material_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = public, auth, pg_temp
as $$
declare
  v_name text;
  v_consumption_rows integer := 0;
  v_order_rows integer := 0;
  v_snapshot_rows integer := 0;
  v_deleted_rows integer := 0;
begin
  if not exists (
    select 1
    from public.users u
    where u.auth_user_id = auth.uid()
      and lower(u.role) = 'owner'
      and u.active = true
  ) then
    raise insufficient_privilege
      using message = 'Hanya Owner aktif yang dapat menghapus Master Bahan.';
  end if;

  select m.material_name
    into v_name
  from public.hpp_material_rates m
  where m.material_id = p_material_id
  for update;

  if not found then
    raise exception 'Bahan tidak ditemukan di Master Harga Bahan.';
  end if;

  select count(*)::integer into v_order_rows
  from public.orders o
  where o.material_id = p_material_id;

  select count(*)::integer into v_snapshot_rows
  from public.order_item_hpp_snapshots s
  where s.material_id = p_material_id;

  -- Consumption rows are configuration children of this master material.
  -- Delete them first because the FK intentionally uses ON DELETE RESTRICT.
  delete from public.hpp_size_consumption
  where material_id = p_material_id;
  get diagnostics v_consumption_rows = row_count;

  -- The orders and item snapshots use ON DELETE SET NULL for material_id.
  -- Their material names, prices, waste and calculated HPP remain untouched.
  delete from public.hpp_material_rates
  where material_id = p_material_id;
  get diagnostics v_deleted_rows = row_count;

  if v_deleted_rows <> 1 then
    raise exception 'Bahan gagal dihapus. Tidak ada perubahan parsial yang disimpan.';
  end if;

  return jsonb_build_object(
    'material_id', p_material_id,
    'material_name', v_name,
    'deleted_consumption_rows', v_consumption_rows,
    'detached_orders', v_order_rows,
    'detached_item_snapshots', v_snapshot_rows
  );
end;
$$;

revoke all on function public.hpp_delete_material(uuid) from public, anon;
grant execute on function public.hpp_delete_material(uuid) to authenticated;

notify pgrst, 'reload schema';

commit;
