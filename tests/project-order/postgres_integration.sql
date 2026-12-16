\set ON_ERROR_STOP on
\ir postgres_fixture.sql
\ir ../../supabase/migrations/20261216150000_project_order_schema_payroll.sql
\ir ../../supabase/migrations/20261216160000_project_order_atomic_hpp.sql

-- Owner creates a multi-product Project Order and immutable HPP snapshot.
set role authenticated;
set request.jwt.claim.sub = '00000000-0000-0000-0000-000000000001';
do $$
declare
  v_payload jsonb;
  v_products jsonb;
  v_snapshots jsonb;
  v_result jsonb;
begin
  v_payload := jsonb_build_object(
    'order_id','PO-TEST-001','order_type','PROJECT',
    'customer','Customer Test','phone','0800000000',
    'status','Order Baru','design_status','Belum Desain',
    'deadline','2026-12-31','dp',500000,
    'created_by','owner-test','updated_by','owner-test'
  );
  v_products := jsonb_build_array(jsonb_build_object(
    'id','PROD-TEST-001','name','Kaos Cotton Test','fabric','Cotton',
    'printMethod','Sablon Plastisol','qtyTotal',100,'unitPrice',50000,
    'subtotal',5000000,'materialId',null,'materialGroupSnapshot','cotton',
    'sizes',jsonb_build_array(jsonb_build_object(
      'id','SIZE-TEST-001','category','Dewasa','size','L',
      'sleeve','Pendek','qty',100,'price',50000,'bonus',false
    ))
  ));
  v_snapshots := jsonb_build_array(jsonb_build_object(
    'order_id','PO-TEST-001','product_id','PROD-TEST-001',
    'product_size_id','SIZE-TEST-001','category','Dewasa','size','L',
    'sleeve','Pendek','qty',100,'material_name_snapshot','Cotton',
    'fabric_kg_per_piece',0.2,'fabric_price_per_kg',100000,
    'fabric_waste_percent',0,'fabric_cost_per_piece',20000,
    'cut_cost_per_piece',0,'sew_cost_per_piece',4000,
    'application_type','Sablon Plastisol','application_cost_per_piece',4000,
    'packing_cost_per_piece',220,'per_order_cost_total',400,
    'per_order_allocation_per_piece',4,'total_unit_hpp',28224,
    'total_hpp',2822400,'calculation_version','test-v1',
    'calculated_at','2026-12-16T10:00:00Z'
  ));

  v_result := public.save_project_order_atomic(
    v_payload,v_products,
    jsonb_build_object('payment_id','PAY-TEST-001','order_id','PO-TEST-001',
      'date','2026-12-16','amount',500000,'method','Transfer',
      'note','DP test','payer_name','Customer Test','payment_type','DP',
      'created_by','owner-test'),
    jsonb_build_object('customer_id','CUS-TEST-001','name','Customer Test',
      'phone','0800000000','notes','Integration test'),
    true,v_snapshots,
    jsonb_build_object('total',2822400,'fabric',2000000,'print',400000,
      'sew',400000,'pack',22000)
  );
  if coalesce((v_result->>'ok')::boolean,false) is not true then
    raise exception 'Atomic save did not return ok: %',v_result;
  end if;

  -- Retry with same stable calculated_at: no duplicate snapshot or payment.
  perform public.save_project_order_atomic(
    v_payload,v_products,
    jsonb_build_object('payment_id','PAY-TEST-001','order_id','PO-TEST-001',
      'date','2026-12-16','amount',500000,'method','Transfer',
      'note','DP test','payer_name','Customer Test','payment_type','DP',
      'created_by','owner-test'),
    jsonb_build_object('customer_id','CUS-TEST-001','name','Customer Test',
      'phone','0800000000','notes','Integration test'),
    true,v_snapshots,
    jsonb_build_object('total',2822400,'fabric',2000000,'print',400000,
      'sew',400000,'pack',22000)
  );

  if (select count(*) from public.project_order_products where order_id='PO-TEST-001') <> 1
     or (select count(*) from public.project_order_product_sizes where product_id='PROD-TEST-001') <> 1
     or (select count(*) from public.project_order_product_hpp_snapshots where order_id='PO-TEST-001') <> 1
     or (select count(*) from public.payments where payment_id='PAY-TEST-001') <> 1
     or (select count(*) from public.customers where customer_id='CUS-TEST-001') <> 1 then
    raise exception 'Atomic save retry created duplicate or missing rows.';
  end if;
end;
$$;

-- A below-minimum order is rejected and the parent/product inserts roll back.
do $under100$
begin
  begin
    perform public.save_project_order_atomic(
      jsonb_build_object('order_id','PO-TEST-UNDER-100','order_type','PROJECT'),
      jsonb_build_array(jsonb_build_object(
        'id','PROD-UNDER-100','name','Invalid small order','qtyTotal',99,
        'subtotal',990000,'sizes',jsonb_build_array(jsonb_build_object(
          'id','SIZE-UNDER-100','qty',99,'price',10000,'bonus',false
        ))
      )),
      null,null,false,'[]'::jsonb,'{}'::jsonb
    );
    raise exception 'Project Order under 100 pcs was unexpectedly accepted.';
  exception when others then
    if sqlerrm not like '%minimal 100 pcs%' then raise; end if;
  end;
  if exists(select 1 from public.orders where order_id='PO-TEST-UNDER-100')
     or exists(select 1 from public.project_order_products where product_id='PROD-UNDER-100') then
    raise exception 'Failed Project Order left partial parent/child rows.';
  end if;
end;
$under100$;

-- Production may read Project Order products but cannot create one.
set request.jwt.claim.sub = '00000000-0000-0000-0000-000000000003';
do $$
begin
  if (select count(*) from public.project_order_products where order_id='PO-TEST-001') <> 1 then
    raise exception 'Produksi cannot read Project Order products.';
  end if;
  update public.project_order_products
    set product_name='Unauthorized production edit'
    where product_id='PROD-TEST-001';
  if (select product_name from public.project_order_products where product_id='PROD-TEST-001')
       <> 'Kaos Cotton Test' then
    raise exception 'Produksi unexpectedly modified Project Order product data.';
  end if;
  begin
    perform public.save_project_order_atomic(
      '{}'::jsonb,'[]'::jsonb,null,null,false,'[]'::jsonb,'{}'::jsonb
    );
    raise exception 'Produksi unexpectedly saved a Project Order.';
  exception when others then
    if sqlerrm not like '%Hanya Owner/CS%' then raise; end if;
  end;
end;
$$;

-- Owner records sewing component; assignment and completion guards enforce
-- piece totals, and the completion trigger creates exactly one payroll source.
set request.jwt.claim.sub = '00000000-0000-0000-0000-000000000001';
insert into public.project_order_sewing_components(
  component_id,product_id,component_name,component_type,paid_qty,bonus_qty,
  rate_snapshot,material_group_snapshot
) values ('COMP-TEST-001','PROD-TEST-001','Kaos','Jahit',98,2,4000,'cotton');

insert into public.project_order_sewing_assignments(
  assignment_id,component_id,employee_id,assigned_qty,assigned_by
) values ('ASSIGN-TEST-001','COMP-TEST-001','EMP-TEST',100,'owner-test');

insert into public.project_order_sewing_completions(
  completion_id,assignment_id,completed_qty,completed_at,reported_by
) values ('DONE-TEST-001','ASSIGN-TEST-001',40,'2026-12-16T11:00:00Z','produksi-test');

do $$
begin
  if (select count(*) from public.project_order_payroll_sources where completion_id='DONE-TEST-001') <> 1 then
    raise exception 'Completion did not create a single payroll source.';
  end if;
  if (select amount from public.project_order_payroll_sources where completion_id='DONE-TEST-001') <> 160000 then
    raise exception 'Payroll amount does not use immutable rate snapshot.';
  end if;
  begin
    insert into public.project_order_sewing_completions(
      completion_id,assignment_id,completed_qty,completed_at
    ) values ('DONE-OVER-001','ASSIGN-TEST-001',61,'2026-12-16T12:00:00Z');
    raise exception 'Completion guard allowed quantity beyond assignment.';
  exception when others then
    if sqlerrm not like '%melebihi jumlah penugasan%' then raise; end if;
  end;
end;
$$;

-- CS and Produksi cannot read Owner-only payroll source ledger.
set request.jwt.claim.sub = '00000000-0000-0000-0000-000000000002';
do $cs_guard$
begin
  begin
    insert into public.sewing_rate_catalog(
      rate_id,product_category,component_type,component_name,rate_per_piece
    ) values ('RATE-CS-DENIED','Kaos','Jahit','Tarif CS',4000);
    raise exception 'CS unexpectedly changed Owner-only sewing rate catalog.';
  exception when others then
    if sqlerrm not like '%row-level security%' then raise; end if;
  end;
  if (select count(*) from public.project_order_payroll_sources) <> 0 then
    raise exception 'CS can read Owner-only payroll sources.';
  end if;
end;
$cs_guard$;
set request.jwt.claim.sub = '00000000-0000-0000-0000-000000000003';
do $$
begin
  if (select count(*) from public.project_order_payroll_sources) <> 0 then
    raise exception 'Produksi can read Owner-only payroll sources.';
  end if;
end;
$$;

reset role;
select 'PASS: Project Order PostgreSQL integration tests' as result;
