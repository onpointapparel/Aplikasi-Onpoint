-- Bridge the detailed Project Order HPP snapshot into the finance COGS snapshot.
-- The bridge is transactionally invoked whenever a per-size snapshot is saved.

create or replace function public.project_order_sync_financial_hpp_snapshot()
returns trigger
language plpgsql
set search_path = public, pg_temp
as $project_snapshot$
begin
  insert into public.project_order_hpp_snapshots(
    tenant_id,order_id,product_id,product_size_id,hpp_complete,missing_inputs,
    material_id,material_name_snapshot,application_type,quantity,
    fabric_cost,print_cost,sewing_cost,packing_cost,total_hpp,
    calculation_version,calculated_at,calculated_by,snapshot
  ) values (
    new.tenant_id,new.order_id,new.product_id,new.product_size_id,true,'[]'::jsonb,
    nullif(new.material_id,'')::uuid,new.material_name_snapshot,new.application_type,new.qty,
    coalesce(new.fabric_cost_per_piece,0)*new.qty,
    (coalesce(new.application_cost_per_piece,0)+coalesce(new.dtf_cost_per_piece,0))*new.qty,
    coalesce(new.sew_cost_per_piece,0)*new.qty,
    coalesce(new.packing_cost_per_piece,0)*new.qty,
    coalesce(new.total_hpp,0),
    new.calculation_version,new.calculated_at,new.calculated_by,to_jsonb(new)
  )
  on conflict (tenant_id,product_size_id) do update set
    order_id=excluded.order_id,
    product_id=excluded.product_id,
    hpp_complete=excluded.hpp_complete,
    missing_inputs=excluded.missing_inputs,
    material_id=excluded.material_id,
    material_name_snapshot=excluded.material_name_snapshot,
    application_type=excluded.application_type,
    quantity=excluded.quantity,
    fabric_cost=excluded.fabric_cost,
    print_cost=excluded.print_cost,
    sewing_cost=excluded.sewing_cost,
    packing_cost=excluded.packing_cost,
    total_hpp=excluded.total_hpp,
    calculation_version=excluded.calculation_version,
    calculated_at=excluded.calculated_at,
    calculated_by=excluded.calculated_by,
    snapshot=excluded.snapshot,
    updated_at=now();
  return new;
end;
$project_snapshot$;

drop trigger if exists project_order_sync_financial_hpp_snapshot_trg
  on public.project_order_product_hpp_snapshots;
create trigger project_order_sync_financial_hpp_snapshot_trg
after insert or update on public.project_order_product_hpp_snapshots
for each row execute function public.project_order_sync_financial_hpp_snapshot();

revoke all on function public.project_order_sync_financial_hpp_snapshot() from public, anon, authenticated;
