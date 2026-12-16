-- ONPOINT Order Komunitas HPP snapshots.
-- Prepared migration only; do not apply to production until reviewed and approved.

begin;

alter table public.community_deposit_items
  add column if not exists category text,
  add column if not exists size text,
  add column if not exists sleeve text,
  add column if not exists is_bonus boolean not null default false,
  add column if not exists dtf_designs jsonb not null default '[]'::jsonb,
  add column if not exists hpp_snapshot jsonb not null default '{}'::jsonb;

create or replace function public.community_add_deposit_with_hpp(
  p_project_id uuid,
  p_deposit_date date,
  p_product_name text,
  p_fabric_name text,
  p_category text,
  p_size text,
  p_sleeve text,
  p_quantity integer,
  p_unit_price numeric,
  p_application_type text,
  p_is_bonus boolean,
  p_dtf_designs jsonb,
  p_hpp_snapshot jsonb
)
returns uuid
language plpgsql
set search_path = public, pg_temp
as $function$
declare
  v_deposit_id uuid;
  v_item_id uuid;
  v_code text;
  v_size_label text;
begin
  if public.community_current_role() not in ('owner','cs') then
    raise exception 'Akses ditolak.';
  end if;
  if coalesce(p_application_type,'') not in ('Sablon DTF','Sablon Plastisol','Jersey','Bordir') then
    raise exception 'Jenis aplikasi/produksi wajib dipilih.';
  end if;
  if coalesce(p_category,'') not in ('Bayi','Anak-anak','Dewasa') then
    raise exception 'Kategori ukuran tidak valid.';
  end if;
  if coalesce(p_sleeve,'') not in ('Pendek','3/4','Panjang') then
    raise exception 'Jenis lengan tidak valid.';
  end if;
  if p_quantity is null or p_quantity <= 0 or p_unit_price is null or p_unit_price < 0 then
    raise exception 'Qty/harga tidak valid.';
  end if;
  if coalesce(p_is_bonus,false) and p_unit_price <> 0 then
    raise exception 'Item bonus harus memiliki harga jual Rp0.';
  end if;
  if length(trim(coalesce(p_product_name,'')))=0 or length(trim(coalesce(p_size,'')))=0 then
    raise exception 'Nama produk dan ukuran wajib diisi.';
  end if;
  if coalesce(jsonb_typeof(p_dtf_designs),'') <> 'array' then
    raise exception 'Data posisi desain DTF harus berupa daftar.';
  end if;
  if coalesce(jsonb_typeof(p_hpp_snapshot),'') <> 'object' then
    raise exception 'Snapshot HPP tidak valid.';
  end if;
  if exists (
    select 1 from jsonb_array_elements(p_dtf_designs) d
    where coalesce(nullif(d->>'width_cm','')::numeric,0) <= 0
       or coalesce(nullif(d->>'height_cm','')::numeric,0) <= 0
  ) then
    raise exception 'Dimensi desain DTF harus lebih besar dari nol.';
  end if;
  if p_application_type = 'Sablon DTF'
     and coalesce((p_hpp_snapshot->>'complete')::boolean,false)
     and jsonb_array_length(p_dtf_designs)=0 then
    raise exception 'Snapshot HPP DTF lengkap harus menyertakan ukuran desain.';
  end if;
  if not exists (
    select 1 from public.community_projects
    where project_id=p_project_id and status <> 'CLOSED' and deleted_at is null
  ) then
    raise exception 'Proyek tidak ditemukan, sudah ditutup, atau diarsipkan.';
  end if;

  v_code := 'SET-' || upper(substr(replace(gen_random_uuid()::text,'-',''),1,8));
  v_size_label := trim(p_category) || ' / Lengan ' || trim(p_sleeve) || ' / ' ||
                  trim(p_size) || case when coalesce(p_is_bonus,false) then ' / BONUS' else '' end;

  insert into public.community_deposits(project_id,deposit_code,deposit_date)
  values(p_project_id,v_code,coalesce(p_deposit_date,current_date))
  returning deposit_id into v_deposit_id;

  insert into public.community_deposit_items(
    deposit_id,product_name,fabric_name,size_label,quantity,unit_price,application_type,
    category,size,sleeve,is_bonus,dtf_designs,hpp_snapshot
  ) values (
    v_deposit_id,trim(p_product_name),coalesce(trim(p_fabric_name),''),v_size_label,
    p_quantity,case when coalesce(p_is_bonus,false) then 0 else p_unit_price end,
    p_application_type,trim(p_category),trim(p_size),trim(p_sleeve),
    coalesce(p_is_bonus,false),p_dtf_designs,p_hpp_snapshot
  ) returning deposit_item_id into v_item_id;

  return v_item_id;
end;
$function$;

revoke all on function public.community_add_deposit_with_hpp(
  uuid,date,text,text,text,text,text,integer,numeric,text,boolean,jsonb,jsonb
) from public, anon;
grant execute on function public.community_add_deposit_with_hpp(
  uuid,date,text,text,text,text,text,integer,numeric,text,boolean,jsonb,jsonb
) to authenticated;


create or replace function public.community_add_deposit_with_hpp_batch(
  p_project_id uuid,
  p_deposit_date date,
  p_items jsonb
)
returns uuid
language plpgsql
set search_path = public, pg_temp
as $function$
declare
  v_deposit_id uuid;
  v_item jsonb;
  v_code text;
  v_size_label text;
  v_count integer := 0;
begin
  if public.community_current_role() not in ('owner','cs') then
    raise exception 'Akses ditolak.';
  end if;
  if coalesce(jsonb_typeof(p_items),'') <> 'array' or jsonb_array_length(p_items)=0 then
    raise exception 'Rincian setoran wajib diisi.';
  end if;
  if not exists (
    select 1 from public.community_projects
    where project_id=p_project_id and status <> 'CLOSED' and deleted_at is null
  ) then
    raise exception 'Proyek tidak ditemukan, sudah ditutup, atau diarsipkan.';
  end if;

  for v_item in select value from jsonb_array_elements(p_items)
  loop
    if coalesce(v_item->>'application_type','') not in ('Sablon DTF','Sablon Plastisol','Jersey','Bordir')
       or coalesce(v_item->>'category','') not in ('Bayi','Anak-anak','Dewasa')
       or coalesce(v_item->>'sleeve','') not in ('Pendek','3/4','Panjang')
       or nullif(trim(v_item->>'product_name'),'') is null
       or nullif(trim(v_item->>'size'),'') is null
       or coalesce((v_item->>'quantity')::integer,0)<=0
       or coalesce((v_item->>'unit_price')::numeric,-1)<0
       or (coalesce((v_item->>'is_bonus')::boolean,false) and coalesce((v_item->>'unit_price')::numeric,0)<>0)
       or coalesce(jsonb_typeof(v_item->'dtf_designs'),'')<>'array'
       or coalesce(jsonb_typeof(v_item->'hpp_snapshot'),'')<>'object' then
      raise exception 'Ada rincian setoran yang tidak valid.';
    end if;
    if exists (
      select 1 from jsonb_array_elements(v_item->'dtf_designs') d
      where coalesce(nullif(d->>'width_cm','')::numeric,0)<=0
         or coalesce(nullif(d->>'height_cm','')::numeric,0)<=0
    ) then
      raise exception 'Dimensi desain DTF harus lebih besar dari nol.';
    end if;
    if v_item->>'application_type'='Sablon DTF'
       and coalesce((v_item->'hpp_snapshot'->>'complete')::boolean,false)
       and jsonb_array_length(v_item->'dtf_designs')=0 then
      raise exception 'Snapshot HPP DTF lengkap harus menyertakan dimensi desain.';
    end if;
    v_count:=v_count+1;
  end loop;

  v_code := 'SET-' || upper(substr(replace(gen_random_uuid()::text,'-',''),1,8));
  insert into public.community_deposits(project_id,deposit_code,deposit_date)
  values(p_project_id,v_code,coalesce(p_deposit_date,current_date))
  returning deposit_id into v_deposit_id;

  for v_item in select value from jsonb_array_elements(p_items)
  loop
    v_size_label := trim(v_item->>'category') || ' / Lengan ' || trim(v_item->>'sleeve') || ' / ' ||
                    trim(v_item->>'size') || case when coalesce((v_item->>'is_bonus')::boolean,false) then ' / BONUS' else '' end;
    insert into public.community_deposit_items(
      deposit_id,product_name,fabric_name,size_label,quantity,unit_price,application_type,
      category,size,sleeve,is_bonus,dtf_designs,hpp_snapshot
    ) values (
      v_deposit_id,trim(v_item->>'product_name'),coalesce(trim(v_item->>'fabric_name'),''),
      v_size_label,(v_item->>'quantity')::integer,
      case when coalesce((v_item->>'is_bonus')::boolean,false) then 0 else (v_item->>'unit_price')::numeric end,
      v_item->>'application_type',v_item->>'category',v_item->>'size',v_item->>'sleeve',
      coalesce((v_item->>'is_bonus')::boolean,false),v_item->'dtf_designs',v_item->'hpp_snapshot'
    );
  end loop;
  return v_deposit_id;
end;
$function$;

revoke all on function public.community_add_deposit_with_hpp_batch(uuid,date,jsonb) from public, anon;
grant execute on function public.community_add_deposit_with_hpp_batch(uuid,date,jsonb) to authenticated;

create or replace function public.community_revise_deposit_item(
  p_deposit_item_id uuid,
  p_new_quantity integer,
  p_reason text
)
returns void
language plpgsql
set search_path = public, pg_temp
as $function$
declare
  v_old integer;
  v_deposit_id uuid;
  v_allocated integer;
  v_total_qty integer;
  v_order_cost numeric := 0;
  v_item record;
  v_snapshot jsonb;
  v_base_unit numeric;
  v_base_pack numeric;
  v_allocation numeric;
  v_new_unit numeric;
  v_new_pack numeric;
begin
  if public.community_current_role() not in ('owner','cs') then
    raise exception 'Akses ditolak.';
  end if;
  if p_new_quantity is null or p_new_quantity < 0 or length(trim(coalesce(p_reason,''))) = 0 then
    raise exception 'Qty dan alasan revisi wajib valid.';
  end if;

  select quantity,deposit_id into v_old,v_deposit_id
  from public.community_deposit_items
  where deposit_item_id=p_deposit_item_id
  for update;
  if v_old is null then raise exception 'Item setoran tidak ditemukan.'; end if;
  if p_new_quantity=v_old then raise exception 'Qty baru sama dengan qty saat ini.'; end if;

  if exists (
    select 1 from public.community_invoice_items ii
    join public.community_deposit_items di on di.deposit_item_id=ii.deposit_item_id
    where di.deposit_id=v_deposit_id
  ) then
    raise exception 'Item dalam setoran yang sudah ditagihkan tidak dapat direvisi.';
  end if;

  select coalesce(sum(quantity),0)::integer into v_allocated
  from public.community_batch_allocations
  where deposit_item_id=p_deposit_item_id;
  if p_new_quantity < v_allocated then
    raise exception 'Qty revisi tidak boleh di bawah qty yang sudah masuk batch.';
  end if;

  insert into public.community_deposit_revisions(deposit_item_id,old_quantity,new_quantity,reason)
  values(p_deposit_item_id,v_old,p_new_quantity,trim(p_reason));

  update public.community_deposit_items
  set quantity=p_new_quantity,updated_at=now()
  where deposit_item_id=p_deposit_item_id;

  select coalesce(sum(quantity),0)::integer into v_total_qty
  from public.community_deposit_items where deposit_id=v_deposit_id;

  select coalesce(max(nullif(hpp_snapshot->>'per_order_cost_total','')::numeric),0)
  into v_order_cost
  from public.community_deposit_items
  where deposit_id=v_deposit_id and coalesce((hpp_snapshot->>'complete')::boolean,false);

  for v_item in
    select deposit_item_id,quantity,hpp_snapshot
    from public.community_deposit_items
    where deposit_id=v_deposit_id
    for update
  loop
    v_snapshot:=coalesce(v_item.hpp_snapshot,'{}'::jsonb);
    if coalesce((v_snapshot->>'complete')::boolean,false) then
      v_base_unit:=nullif(v_snapshot->>'unit_hpp_before_per_order','')::numeric;
      v_base_pack:=coalesce(nullif(v_snapshot->>'packing_cost_before_per_order_per_piece','')::numeric,0);
      if v_base_unit is not null then
        v_allocation:=case when v_total_qty>0 then v_order_cost/v_total_qty else 0 end;
        v_new_unit:=v_base_unit+v_allocation;
        v_new_pack:=v_base_pack+v_allocation;
        v_snapshot:=jsonb_set(v_snapshot,'{quantity}',to_jsonb(v_item.quantity),true);
        v_snapshot:=jsonb_set(v_snapshot,'{per_order_allocation_per_piece}',to_jsonb(v_allocation),true);
        v_snapshot:=jsonb_set(v_snapshot,'{unit_hpp}',to_jsonb(v_new_unit),true);
        v_snapshot:=jsonb_set(v_snapshot,'{total_hpp}',to_jsonb(v_new_unit*v_item.quantity),true);
        v_snapshot:=jsonb_set(v_snapshot,'{breakdown,qty}',to_jsonb(v_item.quantity),true);
        v_snapshot:=jsonb_set(v_snapshot,'{breakdown,packing_cost_per_piece}',to_jsonb(v_new_pack),true);
        v_snapshot:=jsonb_set(v_snapshot,'{breakdown,total_unit_hpp}',to_jsonb(v_new_unit),true);
        v_snapshot:=jsonb_set(v_snapshot,'{breakdown,total_hpp}',to_jsonb(v_new_unit*v_item.quantity),true);
        update public.community_deposit_items
        set hpp_snapshot=v_snapshot,updated_at=now()
        where deposit_item_id=v_item.deposit_item_id;
      end if;
    end if;
  end loop;
end;
$function$;

revoke all on function public.community_revise_deposit_item(uuid,integer,text) from public, anon;
grant execute on function public.community_revise_deposit_item(uuid,integer,text) to authenticated;

comment on column public.community_deposit_items.hpp_snapshot is
  'Immutable-at-entry HPP calculation snapshot; quantity revisions update the per-order allocation and totals.';
comment on column public.community_deposit_items.dtf_designs is
  'Per-piece DTF design positions and dimensions in centimeters.';

commit;
