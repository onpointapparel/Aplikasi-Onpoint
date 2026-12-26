-- Correct the Project Order payroll source projection and keep tenant-scoped lookup.
begin;
create or replace function public.create_project_order_payroll_source_after_completion()
returns trigger
language plpgsql
security definer
set search_path = public, pg_temp
as $function$
declare
  v_period_id text;
  v_period_count integer;
  v_tenant_id uuid;
begin
  select a.tenant_id into v_tenant_id
  from public.project_order_sewing_assignments a
  where a.assignment_id=new.assignment_id;
  if v_tenant_id is null then raise exception 'Penugasan jahit tidak ditemukan'; end if;

  select count(*) into v_period_count
  from public.payroll_periods p
  where upper(p.status)='OPEN'
    and new.completed_at::date between p.start_date and p.end_date
    and p.tenant_id=v_tenant_id;
  if v_period_count <> 1 then
    raise exception 'Tanggal penyelesaian harus cocok dengan tepat satu periode payroll terbuka pada tenant (ditemukan %)',v_period_count;
  end if;

  select p.period_id into v_period_id
  from public.payroll_periods p
  where upper(p.status)='OPEN'
    and new.completed_at::date between p.start_date and p.end_date
    and p.tenant_id=v_tenant_id
  limit 1;

  insert into public.project_order_payroll_sources(
    payroll_source_id,completion_id,period_id,employee_id,division,qty,
    rate_per_piece,amount,created_by,tenant_id
  )
  select
    'PPS:'||new.completion_id,
    new.completion_id,
    v_period_id,
    a.employee_id,
    'Jahit',
    new.completed_qty,
    coalesce(a.rate_per_piece_snapshot,c.rate_snapshot),
    new.completed_qty*coalesce(a.rate_per_piece_snapshot,c.rate_snapshot),
    auth.uid(),
    v_tenant_id
  from public.project_order_sewing_assignments a
  join public.project_order_sewing_components c
    on c.component_id=a.component_id and c.tenant_id=a.tenant_id
  where a.assignment_id=new.assignment_id and a.tenant_id=v_tenant_id
  on conflict (completion_id) do nothing;
  return new;
end;
$function$;
commit;