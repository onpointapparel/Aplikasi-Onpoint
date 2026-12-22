-- ONPOINT Project Order atomic persistence + immutable HPP snapshots.
-- Project Order atomic persistence and immutable HPP snapshots. Requires tenant foundation and HPP tables.

-- Fail closed when adopting an already-provisioned Project Order schema.
-- This preflight is read-only and runs before the migration transaction/DDL.
do $preflight$
declare
  missing text[] := array[]::text[];
  bad_type boolean := false;
begin
  if to_regclass('public.project_order_products') is null
     or to_regclass('public.project_order_product_sizes') is null
     or to_regclass('public.project_order_sewing_components') is null
     or to_regclass('public.hpp_material_rates') is null then
    raise exception 'PREFLIGHT FAILED: Project Order base tables or HPP master are missing. Apply the reviewed base migration first.';
  end if;

  if exists (
    select 1 from (values
      ('project_order_products','product_id'),
      ('project_order_products','order_id'),
      ('project_order_products','product_name'),
      ('project_order_products','fabric'),
      ('project_order_products','print_method'),
      ('project_order_product_sizes','product_size_id'),
      ('project_order_product_sizes','product_id'),
      ('project_order_product_sizes','category'),
      ('project_order_product_sizes','size'),
      ('project_order_product_sizes','sleeve'),
      ('project_order_product_sizes','qty'),
      ('project_order_product_sizes','unit_price'),
      ('project_order_product_sizes','subtotal'),
      ('project_order_product_sizes','bonus'),
      ('project_order_sewing_components','component_id'),
      ('project_order_sewing_components','product_id'),
      ('project_order_sewing_components','rate_snapshot'),
      ('hpp_material_rates','material_id')
    ) required(table_name,column_name)
    where not exists (
      select 1 from information_schema.columns c
      where c.table_schema='public' and c.table_name=required.table_name
        and c.column_name=required.column_name
    )
  ) then
    raise exception 'PREFLIGHT FAILED: existing Project Order/HPP schema is missing required columns.';
  end if;

  select exists (
    select 1 from information_schema.columns
    where table_schema='public' and table_name='project_order_products'
      and column_name='material_id' and data_type <> 'uuid'
    union all
    select 1 from information_schema.columns
    where table_schema='public' and table_name='project_order_products'
      and column_name='dtf_designs' and data_type <> 'jsonb'
    union all
    select 1 from information_schema.columns
    where table_schema='public' and table_name='project_order_products'
      and column_name='material_group_snapshot' and data_type <> 'text'
    union all
    select 1 from information_schema.columns
    where table_schema='public' and table_name='project_order_sewing_components'
      and column_name='material_group_snapshot' and data_type <> 'text'
  ) into bad_type;
  if bad_type then
    raise exception 'PREFLIGHT FAILED: an existing HPP extension column has an incompatible type.';
  end if;

  if to_regclass('public.project_order_product_hpp_snapshots') is not null then
    select array_agg(required.column_name) into missing
    from (values
      ('snapshot_id'),('order_id'),('product_id'),('product_size_id'),('qty'),
      ('material_id'),('material_name_snapshot'),('fabric_kg_per_piece'),
      ('fabric_price_per_kg'),('fabric_waste_percent'),('fabric_cost_per_piece'),
      ('cut_cost_per_piece'),('sew_cost_per_piece'),('application_type'),
      ('application_cost_per_piece'),('dtf_designs_snapshot'),('dtf_total_area_cm2'),
      ('dtf_roll_width_cm'),('dtf_price_per_meter'),('dtf_efficiency_percent'),
      ('dtf_film_length_meter'),('dtf_cost_per_piece'),('packing_cost_per_piece'),
      ('per_order_cost_total'),('per_order_allocation_per_piece'),
      ('unit_hpp_before_per_order'),('packing_cost_before_per_order_per_piece'),
      ('overhead_cost_per_piece'),('finishing_cost_per_piece'),
      ('accessories_cost_per_piece'),('total_unit_hpp'),('total_hpp'),
      ('calculation_version'),('calculated_at'),('calculated_by'),('created_at')
    ) required(column_name)
    where not exists (
      select 1 from information_schema.columns c
      where c.table_schema='public' and c.table_name='project_order_product_hpp_snapshots'
        and c.column_name=required.column_name
    );
    if coalesce(array_length(missing,1),0)>0 then
      raise exception 'PREFLIGHT FAILED: existing HPP snapshot table is incomplete; missing columns: %',array_to_string(missing,', ');
    end if;
  end if;
end
$preflight$;

begin;

alter table public.project_order_products
  add column if not exists material_id uuid references public.hpp_material_rates(material_id) on delete set null,
  add column if not exists dtf_designs jsonb not null default '[]'::jsonb,
  add column if not exists material_group_snapshot text;

alter table public.project_order_sewing_components
  add column if not exists material_group_snapshot text;

create table if not exists public.project_order_product_hpp_snapshots (
  snapshot_id text primary key,
  order_id text not null references public.orders(order_id) on delete restrict,
  product_id text not null references public.project_order_products(product_id) on delete restrict,
  product_size_id text not null references public.project_order_product_sizes(product_size_id) on delete restrict,
  category text,
  size text,
  sleeve text,
  qty integer not null check (qty >= 0),
  material_id text,
  material_name_snapshot text,
  fabric_kg_per_piece numeric(14,6) not null default 0,
  fabric_price_per_kg numeric(14,2) not null default 0,
  fabric_waste_percent numeric(7,3) not null default 0,
  fabric_cost_per_piece numeric(14,4) not null default 0,
  cut_cost_per_piece numeric(14,4) not null default 0,
  sew_cost_per_piece numeric(14,4) not null default 0,
  application_type text,
  application_cost_per_piece numeric(14,4) not null default 0,
  dtf_designs_snapshot jsonb not null default '[]'::jsonb,
  dtf_total_area_cm2 numeric(14,2) not null default 0,
  dtf_roll_width_cm numeric(8,2),
  dtf_price_per_meter numeric(14,2),
  dtf_efficiency_percent numeric(5,2),
  dtf_film_length_meter numeric(12,5) not null default 0,
  dtf_cost_per_piece numeric(14,4) not null default 0,
  packing_cost_per_piece numeric(14,4) not null default 0,
  per_order_cost_total numeric(14,2) not null default 0,
  per_order_allocation_per_piece numeric(14,6) not null default 0,
  unit_hpp_before_per_order numeric(14,4) not null default 0,
  packing_cost_before_per_order_per_piece numeric(14,4) not null default 0,
  overhead_cost_per_piece numeric(14,4) not null default 0,
  finishing_cost_per_piece numeric(14,4) not null default 0,
  accessories_cost_per_piece numeric(14,4) not null default 0,
  total_unit_hpp numeric(14,4) not null default 0,
  total_hpp numeric(16,2) not null default 0,
  calculation_version text not null,
  calculated_at timestamptz not null,
  calculated_by text,
  created_at timestamptz not null default now()
);

create index if not exists idx_project_hpp_snapshots_order
  on public.project_order_product_hpp_snapshots(order_id, calculated_at desc);
create index if not exists idx_project_hpp_snapshots_product
  on public.project_order_product_hpp_snapshots(product_id, calculated_at desc);

alter table public.project_order_product_hpp_snapshots enable row level security;
drop policy if exists project_hpp_snapshots_read on public.project_order_product_hpp_snapshots;
create policy project_hpp_snapshots_read on public.project_order_product_hpp_snapshots
for select to authenticated
using (public.onpoint_project_current_role() in ('owner','cs','produksi'));
drop policy if exists project_hpp_snapshots_insert on public.project_order_product_hpp_snapshots;
create policy project_hpp_snapshots_insert on public.project_order_product_hpp_snapshots
for insert to authenticated
with check (public.onpoint_project_current_role() in ('owner','cs'));
grant select, insert on public.project_order_product_hpp_snapshots to authenticated;

create or replace function public.save_project_order_atomic(
  p_order jsonb,
  p_products jsonb,
  p_initial_payment jsonb default null,
  p_customer jsonb default null,
  p_hpp_complete boolean default false,
  p_hpp_snapshots jsonb default '[]'::jsonb,
  p_hpp_totals jsonb default '{}'::jsonb
)
returns jsonb
language plpgsql
security invoker
set search_path = public, auth, pg_temp
as $$
declare
  v_order public.orders%rowtype;
  v_order_id text;
  v_role text;
  v_product jsonb;
  v_size jsonb;
  v_product_id text;
  v_product_name text;
  v_product_qty integer;
  v_product_subtotal numeric(14,2);
  v_total_qty integer := 0;
  v_total_price numeric(14,2) := 0;
  v_size_count integer := 0;
  v_snapshot_count integer := 0;
  v_existing_type text;
  v_payment public.payments%rowtype;
  v_customer_id text;
  v_snapshot jsonb;
begin
  v_role := public.onpoint_project_current_role();
  if v_role not in ('owner','cs') then
    raise exception 'Hanya Owner/CS yang dapat menyimpan Project Order.';
  end if;
  if coalesce(jsonb_typeof(p_order),'') <> 'object'
     or coalesce(jsonb_typeof(p_products),'') <> 'array'
     or jsonb_array_length(p_products) = 0 then
    raise exception 'Payload Project Order atau daftar produk tidak valid.';
  end if;

  v_order := jsonb_populate_record(null::public.orders, p_order);
  v_order_id := nullif(trim(v_order.order_id), '');
  if v_order_id is null then raise exception 'Order ID wajib diisi.'; end if;
  if coalesce(v_order.order_type,'PROJECT') <> 'PROJECT' then
    raise exception 'RPC ini hanya menerima order_type PROJECT.';
  end if;

  -- Create/lock the parent order before child product rows so FK constraints
  -- remain valid inside this same transaction. Totals are finalized below.
  select order_type into v_existing_type
  from public.orders where order_id=v_order_id for update;
  if found and coalesce(v_existing_type,'REGULAR') <> 'PROJECT' then
    raise exception 'ID order sudah digunakan oleh order reguler.';
  elsif not found then
    v_order.order_type := 'PROJECT';
    v_order.updated_at := coalesce(v_order.updated_at,now());
    insert into public.orders select (v_order).*;
  end if;

  if (select count(*) from jsonb_array_elements(p_products)) <>
     (select count(distinct coalesce(value->>'id',value->>'product_id')) from jsonb_array_elements(p_products)) then
    raise exception 'Terdapat ID produk kosong atau duplikat.';
  end if;
  if exists (
    select 1 from jsonb_array_elements(p_products) p
    where nullif(trim(coalesce(p->>'id',p->>'product_id','')),'') is null
       or nullif(trim(coalesce(p->>'name',p->>'product_name','')),'') is null
       or coalesce(jsonb_typeof(p->'sizes'),'') <> 'array'
       or jsonb_array_length(p->'sizes') = 0
  ) then
    raise exception 'Setiap produk wajib memiliki ID, nama, dan rincian ukuran.';
  end if;
  if exists (
    select 1
    from jsonb_array_elements(p_products) p,
         jsonb_array_elements(p->'sizes') s
    where nullif(trim(coalesce(s->>'id',s->>'product_size_id','')),'') is null
       or coalesce((s->>'qty')::integer,0) < 0
       or coalesce((s->>'price')::numeric,0) < 0
  ) then
    raise exception 'ID ukuran, qty, atau harga tidak valid.';
  end if;
  if (
    select count(*) from (
      select coalesce(s->>'id',s->>'product_size_id') as size_id
      from jsonb_array_elements(p_products) p,
           jsonb_array_elements(p->'sizes') s
    ) q
  ) <> (
    select count(distinct size_id) from (
      select coalesce(s->>'id',s->>'product_size_id') as size_id
      from jsonb_array_elements(p_products) p,
           jsonb_array_elements(p->'sizes') s
    ) q
  ) then
    raise exception 'Terdapat ID rincian ukuran kosong atau duplikat.';
  end if;

  for v_product in select value from jsonb_array_elements(p_products)
  loop
    v_product_id := coalesce(v_product->>'id',v_product->>'product_id');
    v_product_name := coalesce(v_product->>'name',v_product->>'product_name');
    select coalesce(sum(greatest(0,(s->>'qty')::integer)),0)::integer,
           coalesce(sum(case when coalesce((s->>'bonus')::boolean,false)
                             then 0
                             else greatest(0,(s->>'qty')::integer) * greatest(0,coalesce((s->>'price')::numeric,0))
                        end),0)
      into v_product_qty, v_product_subtotal
    from jsonb_array_elements(v_product->'sizes') s;

    if v_product_qty <> coalesce((v_product->>'qtyTotal')::integer,v_product_qty) then
      raise exception 'Total qty produk % tidak sama dengan jumlah rincian ukuran.', v_product_name;
    end if;
    if abs(v_product_subtotal - coalesce((v_product->>'subtotal')::numeric,v_product_subtotal)) > 0.01 then
      raise exception 'Subtotal produk % tidak sama dengan jumlah rincian ukuran.', v_product_name;
    end if;

    v_total_qty := v_total_qty + v_product_qty;
    v_total_price := v_total_price + v_product_subtotal;

    insert into public.project_order_products(
      product_id,order_id,product_name,fabric,print_method,color,specifications,
      design_file_url,qty_total,unit_price,subtotal,production_status,sort_order,material_id,dtf_designs,material_group_snapshot
    ) values (
      v_product_id,v_order_id,v_product_name,
      nullif(v_product->>'fabric',''),nullif(v_product->>'printMethod',''),
      nullif(v_product->>'color',''),nullif(v_product->>'specifications',''),
      nullif(v_product->>'designFileUrl',''),v_product_qty,
      coalesce((v_product->>'unitPrice')::numeric,0),v_product_subtotal,
      coalesce(nullif(v_product->>'productionStatus',''),'Menunggu Desain'),
      coalesce((v_product->>'sortOrder')::integer,0),
      nullif(coalesce(v_product->>'materialId',v_product->>'material_id'),'')::uuid,
      coalesce(v_product->'dtfDesigns','[]'::jsonb),
      nullif(v_product->>'materialGroupSnapshot','')
    )
    on conflict (product_id) do update set
      product_name=excluded.product_name,fabric=excluded.fabric,
      print_method=excluded.print_method,color=excluded.color,
      specifications=excluded.specifications,design_file_url=excluded.design_file_url,
      qty_total=excluded.qty_total,unit_price=excluded.unit_price,
      subtotal=excluded.subtotal,sort_order=excluded.sort_order,
      material_id=excluded.material_id,dtf_designs=excluded.dtf_designs,
      material_group_snapshot=excluded.material_group_snapshot,updated_at=now()
    where public.project_order_products.order_id = excluded.order_id;

    if not found then
      raise exception 'ID produk % sudah digunakan oleh order lain.', v_product_id;
    end if;

    for v_size in select value from jsonb_array_elements(v_product->'sizes')
    loop
      insert into public.project_order_product_sizes(
        product_size_id,product_id,category,size,sleeve,qty,unit_price,subtotal,bonus
      ) values (
        coalesce(v_size->>'id',v_size->>'product_size_id'),v_product_id,
        coalesce(nullif(v_size->>'category',''),'Dewasa'),
        coalesce(v_size->>'size',''),coalesce(v_size->>'sleeve','Pendek'),
        greatest(0,coalesce((v_size->>'qty')::integer,0)),
        case when coalesce((v_size->>'bonus')::boolean,false) then 0 else greatest(0,coalesce((v_size->>'price')::numeric,0)) end,
        case when coalesce((v_size->>'bonus')::boolean,false) then 0 else greatest(0,coalesce((v_size->>'qty')::integer,0))*greatest(0,coalesce((v_size->>'price')::numeric,0)) end,
        coalesce((v_size->>'bonus')::boolean,false)
      )
      on conflict (product_size_id) do update set
        category=excluded.category,size=excluded.size,sleeve=excluded.sleeve,
        qty=excluded.qty,unit_price=excluded.unit_price,
        subtotal=excluded.subtotal,bonus=excluded.bonus
      where public.project_order_product_sizes.product_id = excluded.product_id;

      if not found then
        raise exception 'ID ukuran % sudah digunakan produk lain.', coalesce(v_size->>'id',v_size->>'product_size_id');
      end if;
      v_size_count := v_size_count + 1;
    end loop;
  end loop;

  if v_total_qty < 100 then
    raise exception 'Project Order minimal 100 pcs termasuk bonus. Qty saat ini: %.', v_total_qty;
  end if;

  v_order.order_type := 'PROJECT';
  v_order.total_qty := v_total_qty;
  v_order.total_price := v_total_price;
  v_order.sablon := coalesce(v_order.sablon,'Project Multi Produk');
  v_order.kain := coalesce(v_order.kain,'Multi Bahan');
  v_order.total_hpp := case when p_hpp_complete then coalesce((p_hpp_totals->>'total')::numeric,0) else 0 end;
  v_order.hpp_fabric := case when p_hpp_complete then coalesce((p_hpp_totals->>'fabric')::numeric,0) else 0 end;
  v_order.hpp_print := case when p_hpp_complete then coalesce((p_hpp_totals->>'print')::numeric,0) else 0 end;
  v_order.hpp_sew := case when p_hpp_complete then coalesce((p_hpp_totals->>'sew')::numeric,0) else 0 end;
  v_order.hpp_pack := case when p_hpp_complete then coalesce((p_hpp_totals->>'pack')::numeric,0) else 0 end;
  v_order.updated_at := now();

  update public.orders o
  set updated_at=v_order.updated_at,customer=v_order.customer,phone=v_order.phone,
      sablon=v_order.sablon,kain=v_order.kain,deadline=v_order.deadline,dp=v_order.dp,
      status=v_order.status,design_status=v_order.design_status,
      design_version=v_order.design_version,design_mockup_local=v_order.design_mockup_local,
      design_mockup_cloud=v_order.design_mockup_cloud,notes=v_order.notes,
      total_qty=v_order.total_qty,total_price=v_order.total_price,
      total_hpp=v_order.total_hpp,hpp_fabric=v_order.hpp_fabric,
      hpp_print=v_order.hpp_print,hpp_sew=v_order.hpp_sew,hpp_pack=v_order.hpp_pack,
      created_by=v_order.created_by,updated_by=v_order.updated_by,
      approval_token=v_order.approval_token,approval_status=v_order.approval_status,
      approval_note=v_order.approval_note,approval_created_at=v_order.approval_created_at,
      approved_at=v_order.approved_at,approved_by_customer=v_order.approved_by_customer,
      approval_revision_count=v_order.approval_revision_count,
      color=v_order.color,order_type='PROJECT',
      material_id=v_order.material_id,
      fabric_price_per_kg_snapshot=v_order.fabric_price_per_kg_snapshot,
      fabric_waste_percent_snapshot=v_order.fabric_waste_percent_snapshot,
      material_group_snapshot=v_order.material_group_snapshot
  where o.order_id=v_order_id;

  if not found then
    insert into public.orders select (v_order).*;
  end if;

  if p_customer is not null then
    v_customer_id := nullif(trim(p_customer->>'customer_id'),'');
    if v_customer_id is null then raise exception 'Customer ID wajib diisi.'; end if;
    insert into public.customers(customer_id,name,phone,notes,updated_at)
    values(v_customer_id,coalesce(p_customer->>'name',''),coalesce(p_customer->>'phone',''),
           coalesce(p_customer->>'notes',''),coalesce((p_customer->>'updated_at')::timestamptz,now()))
    on conflict(customer_id) do update set
      name=excluded.name,phone=excluded.phone,notes=excluded.notes,updated_at=excluded.updated_at;
  end if;

  if p_initial_payment is not null then
    if coalesce(p_initial_payment->>'order_id',v_order_id) <> v_order_id then
      raise exception 'Pembayaran awal mengarah ke order yang berbeda.';
    end if;
    if nullif(trim(p_initial_payment->>'payment_id'),'') is null
       or coalesce((p_initial_payment->>'amount')::numeric,0) <= 0 then
      raise exception 'Data pembayaran DP awal tidak valid.';
    end if;
    v_payment := jsonb_populate_record(null::public.payments,
      jsonb_set(p_initial_payment,'{order_id}',to_jsonb(v_order_id),true));
    insert into public.payments select (v_payment).*
    on conflict(payment_id) do update set
      date=excluded.date,amount=excluded.amount,method=excluded.method,
      note=excluded.note,payer_name=excluded.payer_name,
      payment_type=excluded.payment_type,created_by=excluded.created_by
    where public.payments.order_id=excluded.order_id;
  end if;

  if p_hpp_complete then
    if coalesce(jsonb_typeof(p_hpp_snapshots),'') <> 'array'
       or jsonb_array_length(p_hpp_snapshots) <> v_size_count then
      raise exception 'Jumlah snapshot HPP tidak sesuai dengan jumlah rincian ukuran.';
    end if;
    if exists (
      select 1 from jsonb_array_elements(p_hpp_snapshots) s
      where coalesce(s->>'order_id','') <> v_order_id
         or not exists (
           select 1 from jsonb_array_elements(p_products) p,
                        jsonb_array_elements(p->'sizes') z
           where coalesce(p->>'id',p->>'product_id')=s->>'product_id'
             and coalesce(z->>'id',z->>'product_size_id')=coalesce(s->>'product_size_id',s->>'item_id')
         )
    ) then
      raise exception 'Snapshot HPP tidak cocok dengan produk/ukuran Project Order.';
    end if;

    for v_snapshot in select value from jsonb_array_elements(p_hpp_snapshots)
    loop
      insert into public.project_order_product_hpp_snapshots(
        snapshot_id,order_id,product_id,product_size_id,category,size,sleeve,qty,
        material_id,material_name_snapshot,fabric_kg_per_piece,fabric_price_per_kg,
        fabric_waste_percent,fabric_cost_per_piece,cut_cost_per_piece,sew_cost_per_piece,
        application_type,application_cost_per_piece,dtf_designs_snapshot,dtf_total_area_cm2,
        dtf_roll_width_cm,dtf_price_per_meter,dtf_efficiency_percent,dtf_film_length_meter,
        dtf_cost_per_piece,packing_cost_per_piece,per_order_cost_total,
        per_order_allocation_per_piece,unit_hpp_before_per_order,
        packing_cost_before_per_order_per_piece,overhead_cost_per_piece,
        finishing_cost_per_piece,accessories_cost_per_piece,total_unit_hpp,total_hpp,
        calculation_version,calculated_at,calculated_by
      ) values (
        v_order_id||':'||coalesce(v_snapshot->>'product_size_id',v_snapshot->>'item_id')||':'||coalesce(v_snapshot->>'calculated_at',now()::text),
        v_order_id,v_snapshot->>'product_id',
        coalesce(v_snapshot->>'product_size_id',v_snapshot->>'item_id'),
        v_snapshot->>'category',v_snapshot->>'size',v_snapshot->>'sleeve',
        coalesce((v_snapshot->>'qty')::integer,0),nullif(v_snapshot->>'material_id',''),
        v_snapshot->>'material_name_snapshot',coalesce((v_snapshot->>'fabric_kg_per_piece')::numeric,0),
        coalesce((v_snapshot->>'fabric_price_per_kg')::numeric,0),
        coalesce((v_snapshot->>'fabric_waste_percent')::numeric,0),
        coalesce((v_snapshot->>'fabric_cost_per_piece')::numeric,0),
        coalesce((v_snapshot->>'cut_cost_per_piece')::numeric,0),
        coalesce((v_snapshot->>'sew_cost_per_piece')::numeric,0),
        v_snapshot->>'application_type',coalesce((v_snapshot->>'application_cost_per_piece')::numeric,0),
        coalesce(v_snapshot->'dtf_designs_snapshot','[]'::jsonb),
        coalesce((v_snapshot->>'dtf_total_area_cm2')::numeric,0),
        nullif(v_snapshot->>'dtf_roll_width_cm','')::numeric,
        nullif(v_snapshot->>'dtf_price_per_meter','')::numeric,
        nullif(v_snapshot->>'dtf_efficiency_percent','')::numeric,
        coalesce((v_snapshot->>'dtf_film_length_meter')::numeric,0),
        coalesce((v_snapshot->>'dtf_cost_per_piece')::numeric,0),
        coalesce((v_snapshot->>'packing_cost_per_piece')::numeric,0),
        coalesce((v_snapshot->>'per_order_cost_total')::numeric,0),
        coalesce((v_snapshot->>'per_order_allocation_per_piece')::numeric,0),
        coalesce((v_snapshot->>'unit_hpp_before_per_order')::numeric,0),
        coalesce((v_snapshot->>'packing_cost_before_per_order_per_piece')::numeric,0),
        coalesce((v_snapshot->>'overhead_cost_per_piece')::numeric,0),
        coalesce((v_snapshot->>'finishing_cost_per_piece')::numeric,0),
        coalesce((v_snapshot->>'accessories_cost_per_piece')::numeric,0),
        coalesce((v_snapshot->>'total_unit_hpp')::numeric,0),
        coalesce((v_snapshot->>'total_hpp')::numeric,0),
        coalesce(v_snapshot->>'calculation_version','hpp-v4-dtf-area-order-allocation'),
        coalesce((v_snapshot->>'calculated_at')::timestamptz,now()),
        nullif(v_snapshot->>'calculated_by','')
      ) on conflict(snapshot_id) do nothing;
      v_snapshot_count := v_snapshot_count + 1;
    end loop;
  end if;

  return jsonb_build_object(
    'ok',true,'order_id',v_order_id,'product_count',jsonb_array_length(p_products),
    'size_count',v_size_count,'total_qty',v_total_qty,'total_price',v_total_price,
    'hpp_complete',p_hpp_complete,'total_hpp',v_order.total_hpp,
    'hpp_snapshot_count',v_snapshot_count
  );
end;
$$;

revoke all on function public.save_project_order_atomic(jsonb,jsonb,jsonb,jsonb,boolean,jsonb,jsonb)
  from public, anon;
grant execute on function public.save_project_order_atomic(jsonb,jsonb,jsonb,jsonb,boolean,jsonb,jsonb)
  to authenticated;

commit;
