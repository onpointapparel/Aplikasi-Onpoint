create or replace function public.validate_production_piecework_completion()
returns trigger
language plpgsql
set search_path to 'public','pg_temp'
as $function$
declare
  v_rate numeric(14,2);
  v_tariff numeric(14,2);
  v_roster_total numeric(14,2);
  v_employee_division text;
  v_order_type text;
  v_material text;
  v_material_group text;
  v_period_status text;
  v_start date;
  v_end date;
begin
  if tg_op='UPDATE' then raise exception 'Catatan hasil kerja bersifat tetap; gunakan proses koreksi ter-audit.'; end if;
  select upper(coalesce(o.order_type,'REGULAR')),o.kain into v_order_type,v_material
  from public.orders o where o.order_id=new.order_id and o.tenant_id=new.tenant_id;
  if not found then raise exception 'Order tidak ditemukan pada tenant aktif.'; end if;
  if v_order_type<>'REGULAR' then raise exception 'Project Order harus menggunakan penyelesaian Project Order.'; end if;
  if new.application_type not in ('Sablon DTF','Sablon Plastisol','Jersey','Bordir') then raise exception 'Jenis aplikasi tidak valid.'; end if;
  if new.division='Jahit' then
    v_material_group:=public.onpoint_normalize_material_group(v_material);
    if v_material_group is null then raise exception 'Bahan order tidak dikenali untuk upah Jahit.'; end if;
  elsif new.division='Sablon' then
    if new.application_type<>'Sablon Plastisol' then raise exception 'Upah Sablon hanya berlaku untuk Plastisol.'; end if;
    v_material_group:=null;
  else raise exception 'Divisi produksi tidak valid.'; end if;
  select e.division into v_employee_division from public.employees e
  where e.employee_id=new.employee_id and e.tenant_id=new.tenant_id and e.active=true;
  if not found or lower(v_employee_division)<>lower(new.division) then
    raise exception 'Karyawan aktif tidak ditemukan atau divisinya tidak sesuai.';
  end if;
  select sum(t.rate_per_piece)::numeric(14,2) into v_roster_total
  from public.piecework_worker_templates t
  where t.tenant_id=new.tenant_id and t.division=new.division
    and t.material_group is not distinct from v_material_group and t.application_type=new.application_type
    and t.is_active and t.effective_from<=new.completed_at::date
    and (t.effective_until is null or t.effective_until>=new.completed_at::date);
  select t.rate_per_piece into v_rate
  from public.piecework_worker_templates t
  where t.tenant_id=new.tenant_id and t.division=new.division
    and t.material_group is not distinct from v_material_group and t.application_type=new.application_type
    and t.employee_id=new.employee_id and t.is_active and t.effective_from<=new.completed_at::date
    and (t.effective_until is null or t.effective_until>=new.completed_at::date);
  if v_rate is null then raise exception 'Karyawan tidak tercantum dalam roster aktif.'; end if;
  select r.rate_amount into v_tariff
  from public.onpoint_get_shared_production_rate(new.division,v_material,new.application_type) r;
  if v_roster_total is null or v_roster_total<>v_tariff then
    raise exception 'Total roster (%) tidak sama dengan tarif HPP (%).',coalesce(v_roster_total,0),coalesce(v_tariff,0);
  end if;
  select pp.status,pp.start_date,pp.end_date into v_period_status,v_start,v_end
  from public.payroll_periods pp where pp.period_id=new.period_id and pp.tenant_id=new.tenant_id for share;
  if not found then raise exception 'Periode payroll tidak ditemukan pada tenant aktif.'; end if;
  if upper(v_period_status)<>'OPEN' then raise exception 'Periode payroll sudah ditutup.'; end if;
  if new.completed_at::date<v_start or new.completed_at::date>v_end then raise exception 'Tanggal hasil kerja di luar periode payroll.'; end if;
  new.rate_per_piece:=v_rate;
  new.created_by:=auth.uid();
  return new;
end;
$function$;

create or replace function public.record_regular_piecework_completion_roster(
  p_order_id text,p_product_ref text,p_application_type text,p_qty integer,p_period_id text,
  p_completed_at timestamptz,p_request_key uuid,p_note text default null
)
returns integer language plpgsql security definer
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
  v_period_count integer;
begin
  if public.onpoint_piecework_current_role() not in ('owner','produksi') then raise exception 'Hanya Owner/Produksi yang dapat mencatat hasil kerja.'; end if;
  if v_tenant is null or p_request_key is null or p_qty is null or p_qty<1 or p_completed_at is null then raise exception 'Data penyelesaian kerja tidak valid.'; end if;
  select * into v_order from public.orders where order_id=p_order_id and tenant_id=v_tenant for update;
  if not found or upper(coalesce(v_order.order_type,'REGULAR'))<>'REGULAR' then raise exception 'Order reguler tidak ditemukan pada tenant aktif.'; end if;
  if p_application_type not in ('Sablon DTF','Sablon Plastisol','Jersey','Bordir') then raise exception 'Jenis aplikasi tidak valid.'; end if;
  v_material_group:=public.onpoint_normalize_material_group(v_order.kain);
  if v_material_group is null then raise exception 'Bahan order tidak dikenali untuk upah Jahit.'; end if;
  select * into v_existing from public.production_piecework_request_keys where request_key=p_request_key and tenant_id=v_tenant;
  if found then
    if v_existing.order_id<>p_order_id or v_existing.qty_completed<>p_qty or v_existing.period_id<>p_period_id or v_existing.application_type<>p_application_type then
      raise exception 'Kunci permintaan sudah digunakan untuk data berbeda.';
    end if;
    return 0;
  end if;
  select count(*) into v_period_count from public.payroll_periods
  where period_id=p_period_id and tenant_id=v_tenant and upper(status)='OPEN'
    and p_completed_at::date between start_date and end_date;
  if v_period_count<>1 then raise exception 'Tanggal tidak berada dalam tepat satu periode payroll terbuka.'; end if;
  select sum(t.rate_per_piece)::numeric(14,2) into v_roster_total
  from public.piecework_worker_templates t where t.tenant_id=v_tenant and t.division='Jahit'
    and t.material_group=v_material_group and t.application_type=p_application_type
    and t.is_active and t.effective_from<=p_completed_at::date and (t.effective_until is null or t.effective_until>=p_completed_at::date);
  select r.rate_amount into v_tariff from public.onpoint_get_shared_production_rate('Jahit',v_order.kain,p_application_type) r;
  if v_roster_total is null or v_roster_total<>v_tariff then raise exception 'Total roster (%) tidak sama dengan HPP (%).',coalesce(v_roster_total,0),coalesce(v_tariff,0); end if;
  insert into public.production_piecework_request_keys(request_key,tenant_id,order_id,application_type,qty_completed,period_id)
  values(p_request_key,v_tenant,p_order_id,p_application_type,p_qty,p_period_id);
  for v_worker in
    select t.employee_id,t.rate_per_piece from public.piecework_worker_templates t
    join public.employees e on e.employee_id=t.employee_id and e.tenant_id=t.tenant_id and e.active and e.division='Jahit'
    where t.tenant_id=v_tenant and t.division='Jahit' and t.material_group=v_material_group
      and t.application_type=p_application_type and t.is_active and t.effective_from<=p_completed_at::date
      and (t.effective_until is null or t.effective_until>=p_completed_at::date)
    order by t.employee_id
  loop
    insert into public.production_piecework_completions(
      completion_id,order_id,product_ref,application_type,division,employee_id,period_id,
      qty_completed,rate_per_piece,completed_at,note,tenant_id
    ) values(
      'PC:'||p_request_key::text||':'||v_worker.employee_id,p_order_id,p_product_ref,
      p_application_type,'Jahit',v_worker.employee_id,p_period_id,p_qty,v_worker.rate_per_piece,
      p_completed_at,nullif(trim(coalesce(p_note,'')),''),v_tenant
    );
    v_count:=v_count+1;
  end loop;
  if v_count=0 then raise exception 'Roster tidak memiliki pekerja Jahit aktif.'; end if;
  return v_count;
end;
$function$;
revoke all on function public.record_regular_piecework_completion_roster(text,text,text,integer,text,timestamptz,uuid,text) from public,anon;
grant execute on function public.record_regular_piecework_completion_roster(text,text,text,integer,text,timestamptz,uuid,text) to authenticated;
