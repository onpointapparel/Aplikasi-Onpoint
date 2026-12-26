-- Per-worker rate snapshots for Project Order piecework.
-- Nullable by design: legacy assignments keep using the component rate snapshot.
begin;

alter table public.project_order_sewing_assignments
  add column if not exists rate_per_piece_snapshot numeric(14,2);

do $$
begin
  if not exists (
    select 1 from pg_constraint
    where conrelid='public.project_order_sewing_assignments'::regclass
      and conname='project_order_sewing_assignments_rate_snapshot_check'
  ) then
    alter table public.project_order_sewing_assignments
      add constraint project_order_sewing_assignments_rate_snapshot_check
      check (rate_per_piece_snapshot is null or rate_per_piece_snapshot > 0);
  end if;
end $$;

create or replace function public.validate_project_order_payroll_source()
returns trigger
language plpgsql
set search_path = public
as $function$
declare
  v_employee_id text;
  v_rate numeric(14,2);
  v_completed_at timestamptz;
  v_period_status text;
  v_start date;
  v_end date;
begin
  select a.employee_id, coalesce(a.rate_per_piece_snapshot,c.rate_snapshot), done.completed_at
    into v_employee_id, v_rate, v_completed_at
  from public.project_order_sewing_completions done
  join public.project_order_sewing_assignments a on a.assignment_id=done.assignment_id
  join public.project_order_sewing_components c on c.component_id=a.component_id
  where done.completion_id=new.completion_id
    and done.tenant_id=new.tenant_id
    and a.tenant_id=new.tenant_id
    and c.tenant_id=new.tenant_id;

  if not found then
    raise exception 'Completion batch tidak ditemukan pada tenant yang sama';
  end if;
  if new.employee_id <> v_employee_id then
    raise exception 'Employee payroll source tidak sesuai dengan penjahit pada assignment';
  end if;
  if new.rate_per_piece <> v_rate then
    raise exception 'Tarif payroll harus sama dengan snapshot tarif pekerja';
  end if;
  if new.qty <> (
    select completed_qty from public.project_order_sewing_completions
    where completion_id=new.completion_id and tenant_id=new.tenant_id
  ) then
    raise exception 'Qty payroll harus sama dengan qty completion batch';
  end if;

  select status,start_date,end_date into v_period_status,v_start,v_end
  from public.payroll_periods
  where period_id=new.period_id and tenant_id=new.tenant_id;

  if not found then raise exception 'Periode payroll tidak ditemukan pada tenant yang sama'; end if;
  if upper(v_period_status) <> 'OPEN' then raise exception 'Periode payroll sudah ditutup'; end if;
  if v_completed_at::date < v_start or v_completed_at::date > v_end then
    raise exception 'Tanggal selesai jahit berada di luar periode payroll';
  end if;

  new.division := 'Jahit';
  new.amount := new.qty * new.rate_per_piece;
  return new;
end;
$function$;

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

  if v_tenant_id is null then
    raise exception 'Penugasan jahit tidak ditemukan';
  end if;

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
    payroll_source_id,completion_id,period_id,employee_id,division,
    qty,rate_per_piece,amount,created_by,tenant_id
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
  join public.project_order_sewing_components c on c.component_id=a.component_id and c.tenant_id=a.tenant_id
  where a.assignment_id=new.assignment_id and a.tenant_id=v_tenant_id
  on conflict (completion_id) do nothing;

  return new;
end;
$function$;

commit;