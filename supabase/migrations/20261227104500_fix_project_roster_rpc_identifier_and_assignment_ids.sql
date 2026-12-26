create or replace function public.project_order_assign_worker_roster(p_component_id text,p_note text default null)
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
      assignment_id,component_id,employee_id,assigned_qty,assigned_by,is_active,note,tenant_id
    ) values(
      'PSA:'||replace(gen_random_uuid()::text,'-',''),p_component_id,v_worker.employee_id,
      v_target,auth.uid()::text,true,nullif(trim(coalesce(p_note,'')),''),v_tenant
    );
    v_count:=v_count+1;
  end loop;
  if v_count=0 then raise exception 'Roster tidak memiliki penjahit aktif.'; end if;
  return v_count;
end;
$function$;
revoke all on function public.project_order_assign_worker_roster(text,text) from public,anon;
grant execute on function public.project_order_assign_worker_roster(text,text) to authenticated;
