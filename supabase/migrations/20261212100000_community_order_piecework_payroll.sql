-- ONPOINT Community Order piecework payroll bridge.
-- Additive migration for feature/project-order. Never apply to production without
-- a verified full backup, staging validation, and explicit owner approval.
begin;

-- Existing community deposits predate the payroll classification. Keep them NULL
-- until an operator explicitly classifies them; new deposits must provide a type.
alter table public.community_deposit_items
  add column if not exists application_type text;
alter table public.community_deposit_items
  drop constraint if exists community_deposit_items_application_type_check;
alter table public.community_deposit_items
  add constraint community_deposit_items_application_type_check
  check (application_type is null or application_type in ('Sablon DTF','Sablon Plastisol','Jersey','Bordir'));

-- Replace the earlier RPC with a version that captures the product/application
-- type at deposit creation. Existing rows remain untouched.
drop function if exists public.community_add_deposit(uuid,date,text,text,text,integer,numeric);
create or replace function public.community_add_deposit(
  p_project_id uuid,
  p_deposit_date date,
  p_product_name text,
  p_fabric_name text,
  p_size_label text,
  p_quantity integer,
  p_unit_price numeric,
  p_application_type text
) returns uuid
language plpgsql security invoker set search_path = public, pg_temp as $$
declare v_deposit_id uuid; v_item_id uuid; v_code text;
begin
  if public.community_current_role() not in ('owner','cs') then raise exception 'Akses ditolak.'; end if;
  if p_application_type not in ('Sablon DTF','Sablon Plastisol','Jersey','Bordir') then raise exception 'Jenis aplikasi/produksi wajib dipilih.'; end if;
  if p_quantity is null or p_quantity <= 0 or p_unit_price is null or p_unit_price < 0 then raise exception 'Qty/harga tidak valid.'; end if;
  if length(trim(coalesce(p_product_name,'')))=0 or length(trim(coalesce(p_size_label,'')))=0 then raise exception 'Nama produk dan ukuran wajib diisi.'; end if;
  if not exists(select 1 from public.community_projects where project_id=p_project_id and status <> 'CLOSED') then raise exception 'Proyek tidak ditemukan atau sudah ditutup.'; end if;
  v_code := 'SET-' || upper(substr(replace(gen_random_uuid()::text,'-',''),1,8));
  insert into public.community_deposits(project_id,deposit_code,deposit_date)
  values(p_project_id,v_code,coalesce(p_deposit_date,current_date)) returning deposit_id into v_deposit_id;
  insert into public.community_deposit_items(deposit_id,product_name,fabric_name,size_label,quantity,unit_price,application_type)
  values(v_deposit_id,trim(p_product_name),coalesce(trim(p_fabric_name),''),trim(p_size_label),p_quantity,p_unit_price,p_application_type)
  returning deposit_item_id into v_item_id;
  return v_item_id;
end $$;
revoke all on function public.community_add_deposit(uuid,date,text,text,text,integer,numeric,text) from public;
grant execute on function public.community_add_deposit(uuid,date,text,text,text,integer,numeric,text) to authenticated;

create table if not exists public.community_batch_worker_assignments (
  assignment_id uuid primary key default gen_random_uuid(),
  allocation_id uuid not null references public.community_batch_allocations(allocation_id) on delete restrict,
  employee_id text not null references public.employees(employee_id) on delete restrict,
  application_type text not null check (application_type in ('Sablon DTF','Sablon Plastisol','Jersey','Bordir')),
  division text not null check (division in ('Jahit','Sablon')),
  assigned_qty integer not null check (assigned_qty > 0),
  rate_snapshot numeric(14,2) not null check (rate_snapshot >= 0),
  assigned_by uuid not null default auth.uid() references auth.users(id),
  assigned_at timestamptz not null default now(),
  note text
);
create index if not exists idx_community_worker_assignments_allocation
  on public.community_batch_worker_assignments(allocation_id,division);
create index if not exists idx_community_worker_assignments_employee
  on public.community_batch_worker_assignments(employee_id,division);

create table if not exists public.community_piecework_completions (
  completion_id uuid primary key default gen_random_uuid(),
  request_key uuid not null unique,
  assignment_id uuid not null references public.community_batch_worker_assignments(assignment_id) on delete restrict,
  period_id text not null references public.payroll_periods(period_id) on delete restrict,
  employee_id text not null references public.employees(employee_id) on delete restrict,
  division text not null check (division in ('Jahit','Sablon')),
  application_type text not null check (application_type in ('Sablon DTF','Sablon Plastisol','Jersey','Bordir')),
  qty_completed integer not null check (qty_completed > 0),
  rate_per_piece numeric(14,2) not null check (rate_per_piece >= 0),
  amount numeric(14,2) generated always as (qty_completed * rate_per_piece) stored,
  completed_at timestamptz not null,
  note text,
  reported_by uuid not null default auth.uid() references auth.users(id),
  created_at timestamptz not null default now()
);
create index if not exists idx_community_piecework_period_employee
  on public.community_piecework_completions(period_id,employee_id,division);
create index if not exists idx_community_piecework_assignment
  on public.community_piecework_completions(assignment_id,completed_at);

alter table public.community_batch_worker_assignments enable row level security;
alter table public.community_piecework_completions enable row level security;
drop policy if exists community_worker_assignments_owner_cs_read on public.community_batch_worker_assignments;
drop policy if exists community_piecework_owner_cs_read on public.community_piecework_completions;
drop policy if exists community_worker_assignments_owner_read on public.community_batch_worker_assignments;
create policy community_worker_assignments_owner_read
  on public.community_batch_worker_assignments for select to authenticated
  using (public.community_current_role()='owner');
drop policy if exists community_piecework_owner_read on public.community_piecework_completions;
create policy community_piecework_owner_read
  on public.community_piecework_completions for select to authenticated
  using (public.community_current_role()='owner');
grant select on public.community_batch_worker_assignments,public.community_piecework_completions to authenticated;
revoke insert,update,delete on public.community_batch_worker_assignments,public.community_piecework_completions from authenticated;

-- Owner/CS assign work. Quantity limits are per production stage: Plastisol may
-- have both Jahit and Sablon assignments for the same physical pieces.
create or replace function public.community_assign_worker(
  p_allocation_id uuid,p_employee_id text,p_division text,p_quantity integer,p_note text default null
) returns uuid
language plpgsql security definer set search_path = public,pg_temp as $$
declare
  v_allocation_qty integer; v_application_type text; v_employee_division text;
  v_employee_active boolean; v_rate numeric(14,2); v_assigned integer; v_assignment_id uuid;
begin
  if public.community_current_role() not in ('owner','cs') then raise exception 'Hanya Owner/CS yang dapat membagi pekerjaan.'; end if;
  if p_division not in ('Jahit','Sablon') or p_quantity is null or p_quantity<=0 then raise exception 'Divisi atau jumlah penugasan tidak valid.'; end if;
  select a.quantity,i.application_type into v_allocation_qty,v_application_type
  from public.community_batch_allocations a
  join public.community_deposit_items i on i.deposit_item_id=a.deposit_item_id
  join public.community_production_batches b on b.batch_id=a.batch_id
  where a.allocation_id=p_allocation_id and b.status<>'CANCELLED'
  for update of a;
  if not found then raise exception 'Alokasi batch tidak ditemukan atau dibatalkan.'; end if;
  if v_application_type is null then raise exception 'Jenis aplikasi pada setoran lama belum dipilih. Perbarui klasifikasi setoran terlebih dahulu.'; end if;
  if v_application_type<>'Sablon Plastisol' and p_division<>'Jahit' then raise exception 'Jenis ini hanya memiliki proses upah Jahit.'; end if;
  select division,active into v_employee_division,v_employee_active
  from public.employees where employee_id=p_employee_id;
  if not found or v_employee_active is not true or v_employee_division<>p_division then raise exception 'Karyawan aktif dengan divisi yang sesuai tidak ditemukan.'; end if;
  select rate_per_piece into v_rate
  from public.production_piecework_rates
  where application_type=v_application_type and division=p_division and active=true;
  if not found then raise exception 'Tarif Owner untuk jenis aplikasi dan divisi ini belum diaktifkan.'; end if;
  select coalesce(sum(assigned_qty),0)::integer into v_assigned
  from public.community_batch_worker_assignments
  where allocation_id=p_allocation_id and division=p_division;
  if v_assigned+p_quantity>v_allocation_qty then
    raise exception 'Total penugasan % melebihi alokasi batch % untuk divisi %.',v_assigned+p_quantity,v_allocation_qty,p_division;
  end if;
  insert into public.community_batch_worker_assignments(
    allocation_id,employee_id,application_type,division,assigned_qty,rate_snapshot,note
  ) values(p_allocation_id,p_employee_id,v_application_type,p_division,p_quantity,v_rate,nullif(trim(coalesce(p_note,'')),''))
  returning assignment_id into v_assignment_id;
  update public.community_production_batches b
  set status='IN_PROGRESS'
  where b.batch_id=(select batch_id from public.community_batch_allocations where allocation_id=p_allocation_id)
    and b.status='PLANNED';
  return v_assignment_id;
end $$;

-- Produksi reports completed quantities. Assignment-row locking serializes
-- concurrent reports, while request_key makes client retries idempotent.
create or replace function public.community_report_completion(
  p_assignment_id uuid,p_quantity integer,p_completed_date date,p_request_key uuid,p_note text default null
) returns uuid
language plpgsql security definer set search_path = public,pg_temp as $$
declare
  v_existing public.community_piecework_completions%rowtype;
  v_assignment public.community_batch_worker_assignments%rowtype;
  v_period_id text; v_period_count integer; v_done integer; v_completion_id uuid;
begin
  if public.community_current_role() not in ('owner','produksi') then raise exception 'Hanya Owner/Produksi yang dapat melaporkan hasil produksi.'; end if;
  if p_request_key is null or p_quantity is null or p_quantity<=0 or p_completed_date is null then raise exception 'Data hasil produksi tidak valid.'; end if;
  select * into v_existing from public.community_piecework_completions where request_key=p_request_key;
  if found then
    if v_existing.assignment_id<>p_assignment_id or v_existing.qty_completed<>p_quantity or v_existing.completed_at::date<>p_completed_date then
      raise exception 'Kunci permintaan sudah dipakai untuk data hasil produksi yang berbeda.';
    end if;
    return v_existing.completion_id;
  end if;
  select * into v_assignment from public.community_batch_worker_assignments
  where assignment_id=p_assignment_id for update;
  if not found then raise exception 'Penugasan pekerja tidak ditemukan.'; end if;
  if exists (
    select 1
    from public.community_batch_allocations a
    join public.community_production_batches b on b.batch_id=a.batch_id
    where a.allocation_id=v_assignment.allocation_id and b.status='CANCELLED'
  ) then
    raise exception 'Batch sudah dibatalkan; hasil produksi baru tidak dapat dicatat.';
  end if;
  select coalesce(sum(qty_completed),0)::integer into v_done
  from public.community_piecework_completions where assignment_id=p_assignment_id;
  if v_done+p_quantity>v_assignment.assigned_qty then
    raise exception 'Hasil selesai % pcs melebihi sisa penugasan % pcs.',v_done+p_quantity,v_assignment.assigned_qty;
  end if;
  select count(*) into v_period_count from public.payroll_periods
  where upper(status)='OPEN' and p_completed_date between start_date and end_date;
  if v_period_count<>1 then raise exception 'Tanggal selesai harus berada pada tepat satu periode gaji terbuka (ditemukan %).',v_period_count; end if;
  select period_id into v_period_id from public.payroll_periods
  where upper(status)='OPEN' and p_completed_date between start_date and end_date limit 1;
  insert into public.community_piecework_completions(
    request_key,assignment_id,period_id,employee_id,division,application_type,
    qty_completed,rate_per_piece,completed_at,note
  ) values(
    p_request_key,p_assignment_id,v_period_id,v_assignment.employee_id,v_assignment.division,
    v_assignment.application_type,p_quantity,v_assignment.rate_snapshot,
    (p_completed_date::timestamp + interval '12 hours') at time zone 'Asia/Jakarta',
    nullif(trim(coalesce(p_note,'')),'')
  ) returning completion_id into v_completion_id;
  update public.community_production_batches b
  set status='COMPLETED'
  where b.batch_id=(select a.batch_id from public.community_batch_allocations a where a.allocation_id=v_assignment.allocation_id)
    and not exists(
      select 1
      from public.community_batch_allocations a2
      join public.community_deposit_items i2 on i2.deposit_item_id=a2.deposit_item_id
      cross join lateral unnest(
        case when i2.application_type='Sablon Plastisol' then array['Jahit','Sablon']::text[]
             else array['Jahit']::text[] end
      ) required_division(division)
      where a2.batch_id=b.batch_id
        and (
          coalesce((select sum(wa2.assigned_qty) from public.community_batch_worker_assignments wa2
                    where wa2.allocation_id=a2.allocation_id and wa2.division=required_division.division),0)<>a2.quantity
          or exists(
            select 1 from public.community_batch_worker_assignments wa2
            where wa2.allocation_id=a2.allocation_id and wa2.division=required_division.division
              and (select coalesce(sum(pc.qty_completed),0) from public.community_piecework_completions pc
                   where pc.assignment_id=wa2.assignment_id)<wa2.assigned_qty
          )
        )
    );
  return v_completion_id;
end $$;

revoke all on function public.community_assign_worker(uuid,text,text,integer,text) from public;
revoke all on function public.community_report_completion(uuid,integer,date,uuid,text) from public;
grant execute on function public.community_assign_worker(uuid,text,text,integer,text) to authenticated;
grant execute on function public.community_report_completion(uuid,integer,date,uuid,text) to authenticated;

-- Safe operational view: Produksi can see assignment/progress but not wage rates.
create or replace view public.v_community_batch_work_detail
with (security_invoker=false) as
select
  p.project_id,b.batch_id,b.batch_code,b.batch_date,a.allocation_id,
  i.deposit_item_id,i.product_name,i.fabric_name,i.size_label,i.application_type,
  wa.assignment_id,wa.employee_id,e.name as employee_name,wa.division,wa.assigned_qty,
  coalesce(sum(pc.qty_completed),0)::bigint as completed_qty,
  greatest(0,wa.assigned_qty-coalesce(sum(pc.qty_completed),0))::bigint as remaining_qty,
  max(pc.completed_at) as last_completed_at
from public.community_batch_worker_assignments wa
join public.community_batch_allocations a on a.allocation_id=wa.allocation_id
join public.community_production_batches b on b.batch_id=a.batch_id
join public.community_projects p on p.project_id=b.project_id
join public.community_deposit_items i on i.deposit_item_id=a.deposit_item_id
join public.employees e on e.employee_id=wa.employee_id
left join public.community_piecework_completions pc on pc.assignment_id=wa.assignment_id
where public.community_current_role() in ('owner','cs','produksi')
group by p.project_id,b.batch_id,b.batch_code,b.batch_date,a.allocation_id,
  i.deposit_item_id,i.product_name,i.fabric_name,i.size_label,i.application_type,
  wa.assignment_id,wa.employee_id,e.name,wa.division,wa.assigned_qty;
grant select on public.v_community_batch_work_detail to authenticated;

-- Extend the canonical payroll source with Community Order completions.
-- Existing REGULAR and PROJECT source rows and column order remain unchanged.
create or replace view public.v_onpoint_piecework_payroll_sources
with (security_invoker=true) as
select
  'REGULAR_PIECEWORK'::text as source_type,
  ('REGULAR:' || c.completion_id)::text as source_key,
  c.completion_id,
  c.order_id,
  c.product_ref,
  c.period_id,
  c.employee_id,
  c.division,
  c.qty_completed::bigint as qty,
  c.rate_per_piece,
  c.amount,
  c.completed_at,
  c.note
from public.production_piecework_completions c
join public.orders o on o.order_id=c.order_id
where upper(coalesce(o.order_type,'REGULAR'))='REGULAR'
union all
select
  'PROJECT_ORDER'::text,
  ('PROJECT:' || src.payroll_source_id)::text,
  src.completion_id,
  p.order_id,
  p.product_id as product_ref,
  src.period_id,
  src.employee_id,
  src.division,
  src.qty::bigint,
  src.rate_per_piece,
  src.amount,
  done.completed_at,
  done.note
from public.project_order_payroll_sources src
join public.project_order_sewing_completions done on done.completion_id=src.completion_id
join public.project_order_sewing_assignments a on a.assignment_id=done.assignment_id
join public.project_order_sewing_components c on c.component_id=a.component_id
join public.project_order_products p on p.product_id=c.product_id
union all
select
  'COMMUNITY_ORDER'::text,
  ('COMMUNITY:' || c.completion_id::text)::text,
  c.completion_id::text,
  ('COMMUNITY:' || p.project_code)::text as order_id,
  c.assignment_id::text as product_ref,
  c.period_id,
  c.employee_id,
  c.division,
  c.qty_completed::bigint,
  c.rate_per_piece,
  c.amount,
  c.completed_at,
  c.note
from public.community_piecework_completions c
join public.community_batch_worker_assignments wa on wa.assignment_id=c.assignment_id
join public.community_batch_allocations a on a.allocation_id=wa.allocation_id
join public.community_production_batches b on b.batch_id=a.batch_id
join public.community_projects p on p.project_id=b.project_id;
grant select on public.v_onpoint_piecework_payroll_sources to authenticated;

-- Existing Sablon payroll is partly manual. Store only the Community contribution
-- separately so repeated syncs replace, rather than add, the same contribution.
create table if not exists public.community_payroll_sync_snapshots (
  period_id text not null references public.payroll_periods(period_id) on delete restrict,
  employee_id text not null references public.employees(employee_id) on delete restrict,
  division text not null check (division='Sablon'),
  synced_qty bigint not null default 0 check (synced_qty>=0),
  synced_gross_amount numeric(14,2) not null default 0 check (synced_gross_amount>=0),
  synced_at timestamptz not null default now(),
  primary key(period_id,employee_id,division)
);
alter table public.community_payroll_sync_snapshots enable row level security;
drop policy if exists community_payroll_sync_owner_manage on public.community_payroll_sync_snapshots;
create policy community_payroll_sync_owner_manage
  on public.community_payroll_sync_snapshots for all to authenticated
  using (public.community_current_role()='owner')
  with check (public.community_current_role()='owner');
grant select,insert,update,delete on public.community_payroll_sync_snapshots to authenticated;

create or replace function public.community_sync_sablon_payroll(p_period_id text)
returns integer
language plpgsql security definer set search_path = public,pg_temp as $$
declare
  v_period public.payroll_periods%rowtype;
  v_emp record;
  v_item public.payroll_items%rowtype;
  v_previous public.community_payroll_sync_snapshots%rowtype;
  v_paid numeric(14,2);
  v_base_qty bigint; v_base_gross numeric(14,2);
  v_total_qty bigint; v_total_gross numeric(14,2);
  v_item_id text; v_status text; v_count integer:=0;
begin
  if public.community_current_role()<>'owner' then raise exception 'Hanya Owner yang dapat sinkronisasi payroll.'; end if;
  select * into v_period from public.payroll_periods where period_id=p_period_id for update;
  if not found then raise exception 'Periode payroll tidak ditemukan.'; end if;
  if upper(v_period.status)<>'OPEN' then raise exception 'Periode payroll sudah ditutup.'; end if;

  for v_emp in
    select e.employee_id,e.name,coalesce(s.qty,0)::bigint as source_qty,
      coalesce(s.gross_amount,0)::numeric(14,2) as source_gross
    from public.employees e
    left join (
      select employee_id,sum(qty)::bigint as qty,sum(amount)::numeric(14,2) as gross_amount
      from public.v_onpoint_piecework_payroll_sources
      where period_id=p_period_id and division='Sablon' and source_type='COMMUNITY_ORDER'
      group by employee_id
    ) s on s.employee_id=e.employee_id
    where e.division='Sablon'
      and (s.employee_id is not null or exists(
        select 1 from public.community_payroll_sync_snapshots ss
        where ss.period_id=p_period_id and ss.employee_id=e.employee_id and ss.division='Sablon'
      ))
  loop
    select * into v_item from public.payroll_items
    where period_id=p_period_id and employee_id=v_emp.employee_id
    for update;
    select * into v_previous from public.community_payroll_sync_snapshots
    where period_id=p_period_id and employee_id=v_emp.employee_id and division='Sablon'
    for update;
    if not found then
      v_previous.synced_qty:=0;
      v_previous.synced_gross_amount:=0;
    elsif v_item.payroll_item_id is null then
      raise exception 'Snapshot payroll % hilang; sinkronisasi dihentikan agar tidak menggandakan upah.',v_emp.employee_id;
    end if;
    v_base_qty:=coalesce(v_item.qty,0)-coalesce(v_previous.synced_qty,0);
    v_base_gross:=coalesce(v_item.gross_amount,0)-coalesce(v_previous.synced_gross_amount,0);
    if v_base_qty<0 or v_base_gross<0 then raise exception 'Snapshot payroll % tidak konsisten dengan kontribusi sinkronisasi sebelumnya.',v_emp.employee_id; end if;
    v_total_qty:=v_base_qty+v_emp.source_qty;
    v_total_gross:=v_base_gross+v_emp.source_gross;
    v_item_id:=coalesce(v_item.payroll_item_id,'COMM-SAB-'||p_period_id||'-'||v_emp.employee_id);
    select coalesce(sum(amount),0)::numeric(14,2) into v_paid
    from public.payroll_payments where payroll_item_id=v_item_id;
    v_status:=case when v_total_gross<=0 then 'BELUM ADA' when v_paid<=0 then 'BELUM DIBAYAR' when v_paid<v_total_gross then 'SEBAGIAN' else 'LUNAS' end;

    insert into public.payroll_items(
      payroll_item_id,period_id,employee_id,employee_name,division,qty,rate,
      gross_amount,paid_amount,remaining_amount,status,notes,created_at,updated_at
    ) values(
      v_item_id,p_period_id,v_emp.employee_id,v_emp.name,'Sablon',v_total_qty,
      case when v_total_qty>0 then round(v_total_gross/v_total_qty,2) else 0 end,
      v_total_gross,v_paid,greatest(0,v_total_gross-v_paid),v_status,
      coalesce(v_item.notes,'Sinkronisasi borongan Sablon (manual + Order Komunitas)'),
      coalesce(v_item.created_at,now()),now()
    )
    on conflict(period_id,employee_id) do update set
      employee_name=excluded.employee_name,division=excluded.division,qty=excluded.qty,rate=excluded.rate,
      gross_amount=excluded.gross_amount,paid_amount=excluded.paid_amount,
      remaining_amount=excluded.remaining_amount,status=excluded.status,updated_at=now();

    insert into public.community_payroll_sync_snapshots(period_id,employee_id,division,synced_qty,synced_gross_amount,synced_at)
    values(p_period_id,v_emp.employee_id,'Sablon',v_emp.source_qty,v_emp.source_gross,now())
    on conflict(period_id,employee_id,division) do update set
      synced_qty=excluded.synced_qty,synced_gross_amount=excluded.synced_gross_amount,synced_at=now();
    v_count:=v_count+1;
  end loop;
  return v_count;
end $$;
revoke all on function public.community_sync_sablon_payroll(text) from public;
grant execute on function public.community_sync_sablon_payroll(text) to authenticated;


-- Owner-only detail for Community Order piecework in the existing payroll breakdown.
-- The view owner reads underlying tables; the explicit role predicate limits rows to verified Owner sessions.
create or replace view public.v_community_piecework_payroll_detail
with (security_invoker=false) as
select
  pc.completion_id,
  pc.request_key,
  pc.period_id,
  pc.employee_id,
  e.name as employee_name,
  pc.division,
  pc.application_type,
  pc.qty_completed as qty,
  pc.rate_per_piece,
  pc.amount,
  pc.completed_at,
  pc.note,
  p.project_id,
  p.project_code,
  p.project_name,
  b.batch_id,
  b.batch_code,
  d.deposit_id,
  d.deposit_code,
  i.deposit_item_id,
  i.product_name,
  i.fabric_name,
  i.size_label
from public.community_piecework_completions pc
join public.community_batch_worker_assignments wa on wa.assignment_id=pc.assignment_id
join public.community_batch_allocations a on a.allocation_id=wa.allocation_id
join public.community_production_batches b on b.batch_id=a.batch_id
join public.community_projects p on p.project_id=b.project_id
join public.community_deposit_items i on i.deposit_item_id=a.deposit_item_id
join public.community_deposits d on d.deposit_id=i.deposit_id
join public.employees e on e.employee_id=pc.employee_id
where public.community_current_role()='owner';
grant select on public.v_community_piecework_payroll_detail to authenticated;

commit;
