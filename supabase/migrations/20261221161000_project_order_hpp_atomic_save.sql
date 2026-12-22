alter table public.project_order_products
  add column if not exists material_id uuid,
  add column if not exists material_group_snapshot text,
  add column if not exists fabric_price_per_kg_snapshot numeric(14,2),
  add column if not exists fabric_waste_percent_snapshot numeric(8,3),
  add column if not exists dtf_designs jsonb not null default '[]'::jsonb;

do $migration$
declare
  v_def text;
  v_old text := 'p_initial_payment jsonb DEFAULT NULL::jsonb, p_customer jsonb DEFAULT NULL::jsonb)';
  v_new text := 'p_initial_payment jsonb DEFAULT NULL::jsonb, p_customer jsonb DEFAULT NULL::jsonb, p_hpp_snapshots jsonb DEFAULT ''[]''::jsonb)';
  v_insert_old text := 'product_id,order_id,product_name,fabric,print_method,color,specifications,';
  v_insert_new text := 'product_id,order_id,product_name,fabric,print_method,color,specifications,material_id,material_group_snapshot,fabric_price_per_kg_snapshot,fabric_waste_percent_snapshot,dtf_designs,';
  v_values_old text := 'v_product->>''printMethod'',v_product->>''color'',v_product->>''specifications'',';
  v_values_new text := 'v_product->>''printMethod'',v_product->>''color'',v_product->>''specifications'',nullif(v_product->>''materialId'','''')::uuid,v_product->>''materialGroupSnapshot'',nullif(v_product->>''fabricPricePerKgSnapshot'','''')::numeric,nullif(v_product->>''fabricWastePercentSnapshot'','''')::numeric,coalesce(v_product->''dtfDesigns'',''[]''::jsonb),';
  v_update_old text := 'specifications=excluded.specifications,';
  v_update_new text := 'specifications=excluded.specifications,material_id=excluded.material_id,material_group_snapshot=excluded.material_group_snapshot,fabric_price_per_kg_snapshot=excluded.fabric_price_per_kg_snapshot,fabric_waste_percent_snapshot=excluded.fabric_waste_percent_snapshot,dtf_designs=excluded.dtf_designs,';
  v_marker text := '  return jsonb_build_object(';
  v_extra text := $body$
  if p_hpp_snapshots is null or jsonb_typeof(p_hpp_snapshots) <> 'array' then
    raise exception 'Snapshot HPP Project Order harus berupa array.';
  end if;
  if jsonb_array_length(p_hpp_snapshots) > 0 then
    delete from public.project_order_hpp_snapshots
    where tenant_id=public.app_current_tenant_id() and order_id=v_order_id;
    for v_snapshot in select value from jsonb_array_elements(p_hpp_snapshots)
    loop
      insert into public.project_order_hpp_snapshots(
        tenant_id,order_id,product_id,product_size_id,hpp_complete,missing_inputs,
        material_id,material_name_snapshot,application_type,quantity,
        fabric_cost,print_cost,sewing_cost,packing_cost,total_hpp,
        calculation_version,calculated_at,calculated_by,snapshot
      ) values (
        public.app_current_tenant_id(),v_order_id,v_snapshot->>'product_id',
        v_snapshot->>'item_id',true,'[]'::jsonb,
        nullif(v_snapshot->>'material_id','')::uuid,
        v_snapshot->>'material_name_snapshot',v_snapshot->>'application_type',
        coalesce((v_snapshot->>'qty')::integer,0),
        coalesce((v_snapshot->>'fabric_cost_per_piece')::numeric,0)*coalesce((v_snapshot->>'qty')::numeric,0),
        (coalesce((v_snapshot->>'application_cost_per_piece')::numeric,0)+coalesce((v_snapshot->>'dtf_cost_per_piece')::numeric,0))*coalesce((v_snapshot->>'qty')::numeric,0),
        coalesce((v_snapshot->>'sew_cost_per_piece')::numeric,0)*coalesce((v_snapshot->>'qty')::numeric,0),
        coalesce((v_snapshot->>'packing_cost_per_piece')::numeric,0)*coalesce((v_snapshot->>'qty')::numeric,0),
        coalesce((v_snapshot->>'total_hpp')::numeric,0),
        v_snapshot->>'calculation_version',
        coalesce((v_snapshot->>'calculated_at')::timestamptz,now()),
        v_snapshot->>'calculated_by',v_snapshot
      );
    end loop;
  else
    delete from public.project_order_hpp_snapshots
    where tenant_id=public.app_current_tenant_id() and order_id=v_order_id;
  end if;

$body$;
begin
  v_def := pg_get_functiondef('public.save_project_order_atomic(jsonb,jsonb,jsonb,jsonb)'::regprocedure);
  if position(v_old in v_def)=0 then raise exception 'Signature lama save_project_order_atomic tidak ditemukan.'; end if;
  v_def := replace(v_def,v_old,v_new);
  v_def := replace(v_def,'v_dp numeric(14,2) := 0;','v_dp numeric(14,2) := 0; v_snapshot jsonb;');
  if position(v_insert_old in v_def)=0 or position(v_values_old in v_def)=0 or position(v_update_old in v_def)=0 then
    raise exception 'Bagian INSERT produk Project Order tidak sesuai versi yang diharapkan.';
  end if;
  v_def := replace(v_def,v_insert_old,v_insert_new);
  v_def := replace(v_def,v_values_old,v_values_new);
  v_def := replace(v_def,v_update_old,v_update_new);
  if position(v_marker in v_def)=0 then raise exception 'Titik penyimpanan snapshot tidak ditemukan.'; end if;
  v_def := replace(v_def,v_marker,v_extra||v_marker);
  execute 'drop function public.save_project_order_atomic(jsonb,jsonb,jsonb,jsonb)';
  execute v_def;
end
$migration$;
