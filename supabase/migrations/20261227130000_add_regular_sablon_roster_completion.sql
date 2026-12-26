create or replace function public.record_regular_sablon_completion_roster(
  p_order_id text,p_description text,p_qty integer,p_period_id text,
  p_completed_at timestamptz,p_request_key uuid,p_note text default null
)
returns integer
language plpgsql
security definer
set search_path to 'public','pg_temp'
as $function$
declare
  v_tenant uuid:=public.app_current_tenant_id();
  v_order public.orders%rowtype;
  v_tariff numeric(14,2);
  v_roster_total numeric(14,2);
  v_worker record;
  v_existing public.production_piecework_request_keys%rowtype;
  v_count integer:=0;
  v_period_count integer;
begin
  if public.onpoint_piecework_current_role() not in ('owner','produksi') then raise exception 'Hanya Owner/Produksi yang dapat mencatat hasil Sablon.'; end if;
  if v_tenant is null or p_request_key is null or p_qty is null or p_qty<1 or p_completed_at is null then raise exception 'Data hasil Sablon tidak valid.'; end if;
  select * into v_order from public.orders where order_id=p_order_id and tenant_id=v_tenant for update;
  if not found or upper(coalesce(v_order.order_type,'REGULAR'))<>'REGULAR' then raise exception 'Order Reguler tidak ditemukan pada tenant aktif.'; end if;
  select * into v_existing from public.production_piecework_request_keys where request_key=p_request_key and tenant_id=v_tenant;
  if found then
    if v_existing.order_id<>p_order_id or v_existing.qty_completed<>p_qty or v_existing.period_id<>p_period_id or v_existing.application_type<>'Sablon Plastisol' then
      raise exception 'Kunci permintaan sudah digunakan untuk data berbeda.';
    end if;
    select count(*) into v_count from public.production_piecework_completions where completion_id like 'PS:'||p_request_key::text||':%' and tenant_id=v_tenant;
    return v_count;
  end if;
  select count(*) into v_period_count from public.payroll_periods where period_id=p_period_id and tenant_id=v_tenant
    and upper(status)='OPEN' and p_completed_at::date between start_date and end_date;
  if v_period_count<>1 then raise exception 'Tanggal hasil Sablon tidak berada dalam tepat satu periode payroll terbuka.'; end if;
  select sum(t.rate_per_piece)::numeric(14,2) into v_roster_total
  from public.piecework_worker_templates t where t.tenant_id=v_tenant and t.division='Sablon'
    and t.material_group is null and t.application_type='Sablon Plastisol'
    and t.is_active and t.effective_from<=p_completed_at::date and (t.effective_until is null or t.effective_until>=p_completed_at::date);
  select r.rate_amount into v_tariff from public.onpoint_get_shared_production_rate('Sablon',null,'Sablon Plastisol') r;
  if v_roster_total is null or v_roster_total<>v_tariff then
    raise exception 'Total roster Sablon (%) tidak sama dengan HPP Plastisol (%).',coalesce(v_roster_total,0),coalesce(v_tariff,0);
  end if;
  insert into public.production_piecework_request_keys(request_key,tenant_id,order_id,application_type,qty_completed,period_id)
  values(p_request_key,v_tenant,p_order_id,'Sablon Plastisol',p_qty,p_period_id);
  for v_worker in
    select t.employee_id,t.rate_per_piece from public.piecework_worker_templates t
    join public.employees e on e.employee_id=t.employee_id and e.tenant_id=t.tenant_id and e.active and e.division='Sablon'
    where t.tenant_id=v_tenant and t.division='Sablon' and t.material_group is null
      and t.application_type='Sablon Plastisol' and t.is_active
      and t.effective_from<=p_completed_at::date and (t.effective_until is null or t.effective_until>=p_completed_at::date)
    order by t.employee_id
  loop
    insert into public.production_piecework_completions(
      completion_id,order_id,product_ref,application_type,division,employee_id,period_id,
      qty_completed,rate_per_piece,completed_at,note,tenant_id
    ) values(
      'PS:'||p_request_key::text||':'||v_worker.employee_id,p_order_id,p_description,
      'Sablon Plastisol','Sablon',v_worker.employee_id,p_period_id,p_qty,v_worker.rate_per_piece,
      p_completed_at,nullif(trim(coalesce(p_note,'')),''),v_tenant
    );
    v_count:=v_count+1;
  end loop;
  if v_count=0 then raise exception 'Roster Sablon Plastisol belum memiliki pekerja aktif.'; end if;
  return v_count;
end;
$function$;
revoke all on function public.record_regular_sablon_completion_roster(text,text,integer,text,timestamptz,uuid,text) from public,anon;
grant execute on function public.record_regular_sablon_completion_roster(text,text,integer,text,timestamptz,uuid,text) to authenticated;
