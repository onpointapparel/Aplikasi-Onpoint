alter table public.community_deposit_items
  add column if not exists category text not null default 'Dewasa',
  add column if not exists size text,
  add column if not exists sleeve text not null default 'Pendek',
  add column if not exists is_bonus boolean not null default false,
  add column if not exists dtf_designs jsonb not null default '[]'::jsonb,
  add column if not exists hpp_snapshot jsonb not null default '{}'::jsonb;

update public.community_deposit_items
set size=coalesce(nullif(size,''),size_label)
where size is null or size='';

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
set search_path to 'public','pg_temp'
as $function$
declare
  v_deposit_id uuid;
  v_item_id uuid;
  v_code text;
  v_bonus boolean:=coalesce(p_is_bonus,false);
  v_hpp jsonb:=coalesce(p_hpp_snapshot,'{}'::jsonb);
begin
  if public.community_current_role() not in ('owner','cs') then raise exception 'Akses ditolak.'; end if;
  if p_application_type not in ('Sablon DTF','Sablon Plastisol','Jersey','Bordir') then raise exception 'Jenis aplikasi/produksi wajib dipilih.'; end if;
  if p_quantity is null or p_quantity<=0 or p_unit_price is null or p_unit_price<0 then raise exception 'Qty/harga tidak valid.'; end if;
  if length(trim(coalesce(p_product_name,'')))=0 or length(trim(coalesce(p_size,'')))=0 then raise exception 'Nama produk dan ukuran wajib diisi.'; end if;
  if p_dtf_designs is not null and jsonb_typeof(p_dtf_designs)<>'array' then raise exception 'Rincian desain DTF harus berupa array.'; end if;
  if jsonb_typeof(v_hpp)<>'object' then raise exception 'Snapshot HPP harus berupa object JSON.'; end if;
  if not exists(select 1 from public.community_projects where project_id=p_project_id and status<>'CLOSED' and tenant_id=public.app_current_tenant_id()) then
    raise exception 'Proyek tidak ditemukan atau sudah ditutup.';
  end if;
  v_code:='SET-'||upper(substr(replace(gen_random_uuid()::text,'-',''),1,8));
  insert into public.community_deposits(project_id,deposit_code,deposit_date)
  values(p_project_id,v_code,coalesce(p_deposit_date,current_date)) returning deposit_id into v_deposit_id;
  insert into public.community_deposit_items(
    deposit_id,product_name,fabric_name,size_label,quantity,unit_price,
    application_type,category,size,sleeve,is_bonus,dtf_designs,hpp_snapshot,price_snapshot
  ) values (
    v_deposit_id,trim(p_product_name),coalesce(trim(p_fabric_name),''),trim(p_size),
    p_quantity,case when v_bonus then 0 else p_unit_price end,p_application_type,
    coalesce(nullif(trim(p_category),''),'Dewasa'),trim(p_size),coalesce(nullif(trim(p_sleeve),''),'Pendek'),
    v_bonus,coalesce(p_dtf_designs,'[]'::jsonb),v_hpp,
    jsonb_build_object('unit_price',case when v_bonus then 0 else p_unit_price end,'is_bonus',v_bonus,'application_type',p_application_type)
  ) returning deposit_item_id into v_item_id;
  return v_item_id;
end
$function$;

revoke all on function public.community_add_deposit_with_hpp(uuid,date,text,text,text,text,text,integer,numeric,text,boolean,jsonb,jsonb) from public,anon;
grant execute on function public.community_add_deposit_with_hpp(uuid,date,text,text,text,text,text,integer,numeric,text,boolean,jsonb,jsonb) to authenticated;