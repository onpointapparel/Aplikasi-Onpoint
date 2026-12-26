-- Atomic roster-based assignment/completion RPCs.
-- New requests are idempotent; historical rows are not rewritten.

create table if not exists public.production_piecework_request_keys (
  request_key uuid primary key,
  tenant_id uuid not null default public.app_current_tenant_id(),
  order_id text not null,
  application_type text not null,
  qty_completed integer not null check (qty_completed>0),
  period_id text not null,
  created_at timestamptz not null default now(),
  created_by uuid default auth.uid()
);
create index if not exists idx_piecework_request_keys_tenant_order
  on public.production_piecework_request_keys(tenant_id,order_id);
alter table public.production_piecework_request_keys enable row level security;
revoke all on public.production_piecework_request_keys from anon,authenticated;

create or replace function public.record_regular_piecework_completion_roster(
  p_order_id text,
  p_product_ref text,
  p_application_type text,
  p_qty integer,
  p_period_id text,
  p_completed_at timestamptz,
  p_request_key uuid,
  p_note text default null
)
returns integer
language plpgsql
security definer
set search_path to 'public','pg_temp'
as $function$
declare
  v_tenant uuid:=public.app_current_tenant_id();
  v_order public.orders%rowtype;
  v_material_group text;
  v_tariff numeric(14,2);
  v_roster_total numeric(14,2);
  v_worker record;
  v_count integer:=0;
  v_existing public.production_piecework_request_keys%rowtype;
begin
  if public.onpoint_piecework_current_role() not in ('owner','produksi') then
    raise exception 'Hanya Owner/Produksi yang dapat mencatat hasil kerja.';
  end if;
  if v_tenant is null or p_request_key is null or p_qty is null or p_qty<1 or p_completed_at is null then
    raise exception 'Data penyelesaian kerja tidak valid.';
  end if;
  select * into v_order from public.orders
  where order_id=p_order_id and tenant_id=v_tenant for update;
  if not found or upper(coalesce(v_order.order_type,'REGULAR'))<>'REGULAR' then
    raise exception 'Order reguler tidak ditemukan pada tenant aktif.';
  end if;
  if p_application_type not in ('Sablon DTF','Sablon Plastisol','Jersey','Bordir') then
    raise exception 'Jenis aplikasi tidak valid.';
  end if;
  v_material_group:=public.onpoint_normalize_material_group(v_order.kain);
  if v_material_group is null then raise exception 'Bahan order tidak dikenali untuk upah Jahit.'; end if;
  select * into v_existing from public.production_piecework_request_keys
  where request_key=p_request_key and tenant_id=v_tenant;
  if found then
    if v_existing.order_id<>p_order_id or v_existing.qty_completed<>p_qty
      or v_existing.period_id<>p_period_id or v_existing.application_type<>p_application_type then
      raise exception 'Kunci permintaan sudah digunakan untuk data berbeda.';
    end if;
    return 0;
  end if;
  select count(*) into v_count from public.payroll_periods
  where period_id=p_period_id and tenant_id=v_tenant and upper(status)='OPEN'
    and p_completed_at::date between start_date and end_date;
  if v_count<>1 then raise exception 'Tanggal tidak berada dalam tepat satu periode payroll terbuka.'; end if;
  select sum(t.rate_per_piece)::numeric(14,2) into v_roster_total
  from public.piecework_worker_templates t
  where t.tenant_id=v_tenant and t.division='Jahit'
    and t.material_group=v_material_group and t.application_type=p_application_type
    and t.is_active=true and t.effective_from<=p_completed_at::date
    and (t.effective_until is null or t.effective_until>=p_completed_at::date);
  select r.rate_amount into v_tariff
  from public.onpoint_get_shared_production_rate('Jahit',v_order.kain,p_application_type) r;
  if v_roster_total is null or v_roster_total<>v_tariff then
    raise exception 'Roster aktif belum lengkap atau total tarif (%) tidak sama dengan HPP (%).',coalesce(v_roster_total,0),coalesce(v_tariff,0);
  end if;
  insert into public.production_piecework_request_keys(request_key,tenant_id,order_id,application_type,qty_completed,period_id)
  values(p_request_key,v_tenant,p_order_id,p_application_type,p_qty,p_period_id);
  for v_worker in
    select t.employee_id,t.rate_per_piece
    from public.piecework_worker_templates t
    join public.employees e on e.employee_id=t.employee_id and e.tenant_id=t.tenant_id and e.active=true and e.division='Jahit'
    where t.tenant_id=v_tenant and t.division='Jahit'
      and t.material_group=v_material_group and t.application_type=p_application_type
      and t.is_active=true and t.effective_from<=p_completed_at::date
      and (t.effective_until is null or t.effective_until>=p_completed_at::date)
    order by t.employee_id
  loop
    insert into public.production_piecework_completions(
      completion_id,order_id,product_ref,application_type,division,employee_id,period_id,
      qty_completed,rate_per_piece,amount,completed_at,note,tenant_id
    ) values (
      'PC:'||p_request_key::text||':'||v_worker.employee_id,
      p_order_id,p_product_ref,p_application_type,'Jahit',v_worker.employee_id,p_period_id,
      p_qty,v_worker.rate_per_piece,p_qty*v_worker.rate_per_piece,p_completed_at,
      nullif(trim(coalesce(p_note,'')),''),v_tenant
    );
    v_count:=v_count+1;
  end loop;
  if v_count=0 then raise exception 'Roster tidak memiliki pekerja Jahit aktif.'; end if;
  return v_count;
end;
$function$;

create or replace function public.project_order_assign_worker_roster(p_component_id uuid,p_note text default null)
returns integer
language plpgsql
security definer
set search_path to 'public','pg_temp'
as $function$
declare
  v_tenant uuid:=public.app_current_tenant_id();
  v_target integer;
  v_material text;
  v_application text;
  v_total numeric(14,2);
  v_tariff numeric(14,2);
  v_worker record;
  v_count integer:=0;
begin
  if public.onpoint_piecework_current_role()<>'owner' then raise exception 'Hanya Owner yang dapat menetapkan roster pekerja.'; end if;
  select c.sewing_target_qty,p.material_group_snapshot,p.print_method
    into v_target,v_material,v_application
  from public.project_order_sewing_components c
  join public.project_order_products p on p.product_id=c.product_id and p.tenant_id=c.tenant_id
  where c.component_id=p_component_id and c.tenant_id=v_tenant
  for update of c;
  if not found then raise exception 'Komponen Project Order tidak ditemukan.'; end if;
  v_material:=public.onpoint_normalize_material_group(v_material);
  if v_target is null or v_target<1 or v_material is null or v_application is null then
    raise exception 'Target, bahan, atau jenis aplikasi komponen belum lengkap.';
  end if;
  if exists(select 1 from public.project_order_sewing_assignments a where a.component_id=p_component_id and a.tenant_id=v_tenant and a.is_active) then
    raise exception 'Komponen sudah memiliki penugasan roster. Penugasan lama tidak akan ditimpa.';
  end if;
  select sum(t.rate_per_piece)::numeric(14,2) into v_total
  from public.piecework_worker_templates t
  where t.tenant_id=v_tenant and t.division='Jahit' and t.material_group=v_material
    and t.application_type=v_application and t.is_active and t.effective_from<=current_date
    and (t.effective_until is null or t.effective_until>=current_date);
  select r.rate_amount into v_tariff from public.onpoint_get_shared_production_rate('Jahit',v_material,v_application) r;
  if v_total is null or v_total<>v_tariff then raise exception 'Total roster (%) tidak sama dengan HPP (%).',coalesce(v_total,0),coalesce(v_tariff,0); end if;
  for v_worker in
    select t.employee_id from public.piecework_worker_templates t
    join public.employees e on e.employee_id=t.employee_id and e.tenant_id=t.tenant_id and e.active and e.division='Jahit'
    where t.tenant_id=v_tenant and t.division='Jahit' and t.material_group=v_material
      and t.application_type=v_application and t.is_active and t.effective_from<=current_date
      and (t.effective_until is null or t.effective_until>=current_date)
    order by t.employee_id
  loop
    insert into public.project_order_sewing_assignments(
      component_id,employee_id,assigned_qty,assigned_by,is_active,note,tenant_id
    ) values(p_component_id,v_worker.employee_id,v_target,auth.uid(),true,nullif(trim(coalesce(p_note,'')),''),v_tenant);
    v_count:=v_count+1;
  end loop;
  if v_count=0 then raise exception 'Roster tidak memiliki penjahit aktif.'; end if;
  return v_count;
end;
$function$;

create or replace function public.community_assign_worker_roster(p_allocation_id uuid,p_division text)
returns integer
language plpgsql
security definer
set search_path to 'public','pg_temp'
as $function$
declare
  v_tenant uuid:=public.app_current_tenant_id();
  v_qty integer;
  v_app text;
  v_fabric text;
  v_worker record;
  v_count integer:=0;
begin
  if public.community_current_role()<>'owner' then raise exception 'Hanya Owner yang dapat membagikan pekerjaan berdasarkan roster.'; end if;
  if p_division not in ('Jahit','Sablon') then raise exception 'Divisi tidak valid.'; end if;
  select a.quantity,i.application_type,i.fabric_name into v_qty,v_app,v_fabric
  from public.community_batch_allocations a
  join public.community_deposit_items i on i.deposit_item_id=a.deposit_item_id and i.tenant_id=v_tenant
  join public.community_production_batches b on b.batch_id=a.batch_id and b.tenant_id=v_tenant
  where a.allocation_id=p_allocation_id and a.tenant_id=v_tenant and b.status<>'CANCELLED'
  for update of a;
  if not found then raise exception 'Alokasi komunitas tidak ditemukan atau dibatalkan.'; end if;
  if p_division='Sablon' and v_app<>'Sablon Plastisol' then raise exception 'Upah Sablon hanya berlaku untuk Plastisol.'; end if;
  for v_worker in
    select t.employee_id from public.piecework_worker_templates t
    join public.employees e on e.employee_id=t.employee_id and e.tenant_id=t.tenant_id and e.active and e.division=p_division
    where t.tenant_id=v_tenant and t.division=p_division
      and t.material_group is not distinct from case when p_division='Jahit' then public.onpoint_normalize_material_group(v_fabric) else null end
      and t.application_type=v_app and t.is_active and t.effective_from<=current_date
      and (t.effective_until is null or t.effective_until>=current_date)
    order by t.employee_id
  loop
    perform public.community_assign_worker(p_allocation_id,v_worker.employee_id,p_division,v_qty,'Roster Owner');
    v_count:=v_count+1;
  end loop;
  if v_count=0 then raise exception 'Roster aktif untuk divisi % belum dikonfigurasi.',p_division; end if;
  return v_count;
end;
$function$;

revoke all on function public.record_regular_piecework_completion_roster(text,text,text,integer,text,timestamptz,uuid,text) from public,anon;
revoke all on function public.project_order_assign_worker_roster(uuid,text) from public,anon;
revoke all on function public.community_assign_worker_roster(uuid,text) from public,anon;
grant execute on function public.record_regular_piecework_completion_roster(text,text,text,integer,text,timestamptz,uuid,text) to authenticated;
grant execute on function public.project_order_assign_worker_roster(uuid,text) to authenticated;
grant execute on function public.community_assign_worker_roster(uuid,text) to authenticated;
