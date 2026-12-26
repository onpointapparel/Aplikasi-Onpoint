-- Enforce ONPOINT worker roster rates and full per-worker quantities.
-- Existing completion, assignment, payroll, and payment rows are intentionally untouched.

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
  v_tenant uuid := public.app_current_tenant_id();
begin
  if tg_op = 'UPDATE' then
    raise exception 'Catatan hasil kerja bersifat tetap; buat koreksi ter-audit, jangan ubah catatan lama';
  end if;

  select upper(coalesce(o.order_type,'REGULAR')),o.kain
    into v_order_type,v_material
  from public.orders o
  where o.order_id=new.order_id and o.tenant_id=new.tenant_id;
  if not found then raise exception 'Order tidak ditemukan pada tenant aktif'; end if;
  if v_order_type <> 'REGULAR' then
    raise exception 'Project Order wajib menggunakan ledger penyelesaian komponen Project Order';
  end if;

  if new.application_type not in ('Sablon DTF','Sablon Plastisol','Jersey','Bordir') then
    raise exception 'Jenis aplikasi tidak valid';
  end if;
  if new.division='Jahit' then
    v_material_group:=public.onpoint_normalize_material_group(v_material);
    if v_material_group is null then
      raise exception 'Order ini tidak memiliki bahan Jahit yang dikenali; upah Jahit tidak boleh dibuat untuk order print-only atau bahan tidak terklasifikasi';
    end if;
  elsif new.division='Sablon' then
    if new.application_type <> 'Sablon Plastisol' then
      raise exception 'Upah Sablon hanya berlaku untuk Plastisol';
    end if;
    v_material_group:=null;
  else
    raise exception 'Divisi produksi tidak valid';
  end if;

  select e.division into v_employee_division
  from public.employees e
  where e.employee_id=new.employee_id and e.tenant_id=new.tenant_id and e.active=true;
  if not found then raise exception 'Karyawan tidak aktif atau tidak ditemukan pada tenant aktif'; end if;
  if lower(v_employee_division)<>lower(new.division) then
    raise exception 'Divisi karyawan tidak sesuai dengan komponen pekerjaan';
  end if;

  select sum(t.rate_per_piece)::numeric(14,2),
         max(t.rate_per_piece)::numeric(14,2)
    into v_roster_total,v_rate
  from public.piecework_worker_templates t
  where t.tenant_id=new.tenant_id
    and t.division=new.division
    and t.material_group is not distinct from v_material_group
    and t.application_type=new.application_type
    and t.is_active=true
    and t.effective_from<=new.completed_at::date
    and (t.effective_until is null or t.effective_until>=new.completed_at::date);

  if v_roster_total is null then
    raise exception 'Roster upah aktif belum dikonfigurasi Owner untuk % / % / %',new.division,coalesce(v_material_group,'-'),new.application_type;
  end if;

  select t.rate_per_piece into v_rate
  from public.piecework_worker_templates t
  where t.tenant_id=new.tenant_id
    and t.division=new.division
    and t.material_group is not distinct from v_material_group
    and t.application_type=new.application_type
    and t.employee_id=new.employee_id
    and t.is_active=true
    and t.effective_from<=new.completed_at::date
    and (t.effective_until is null or t.effective_until>=new.completed_at::date);
  if v_rate is null then
    raise exception 'Karyawan tidak tercantum dalam roster aktif untuk jenis pekerjaan ini';
  end if;

  select r.rate_amount into v_tariff
  from public.onpoint_get_shared_production_rate(new.division,v_material,new.application_type) r;
  if v_tariff is null or v_roster_total<>v_tariff then
    raise exception 'Total tarif roster (%) tidak sama dengan tarif HPP (%)',coalesce(v_roster_total,0),coalesce(v_tariff,0);
  end if;

  select pp.status,pp.start_date,pp.end_date into v_period_status,v_start,v_end
  from public.payroll_periods pp
  where pp.period_id=new.period_id and pp.tenant_id=new.tenant_id
  for share;
  if not found then raise exception 'Periode payroll tidak ditemukan pada tenant aktif'; end if;
  if upper(v_period_status)<>'OPEN' then raise exception 'Periode payroll sudah ditutup'; end if;
  if new.completed_at::date<v_start or new.completed_at::date>v_end then
    raise exception 'Tanggal hasil kerja berada di luar tanggal periode payroll';
  end if;

  new.rate_per_piece:=v_rate;
  new.amount:=round(new.qty_completed*v_rate,2);
  new.created_by:=auth.uid();
  return new;
end;
$function$;

create or replace function public.guard_project_sewing_assignment_qty()
returns trigger
language plpgsql
security definer
set search_path to 'public','pg_temp'
as $function$
declare
  v_target integer;
  v_tenant uuid;
  v_employee_division text;
  v_employee_active boolean;
  v_material_group text;
  v_application_type text;
  v_tariff numeric(14,2);
  v_roster_total numeric(14,2);
  v_worker_rate numeric(14,2);
begin
  select c.sewing_target_qty,c.tenant_id,p.material_group_snapshot,p.print_method
    into v_target,v_tenant,v_material_group,v_application_type
  from public.project_order_sewing_components c
  join public.project_order_products p
    on p.product_id=c.product_id and p.tenant_id=c.tenant_id
  where c.component_id=new.component_id and c.tenant_id=new.tenant_id
  for update of c;
  if not found then raise exception 'Komponen jahit tidak ditemukan pada tenant aktif'; end if;

  if not new.is_active then return new; end if;
  if new.assigned_qty is distinct from v_target then
    raise exception 'Setiap penjahit harus mendapat target penuh komponen (%) pcs, bukan pembagian kuantitas',v_target;
  end if;
  if v_material_group is null or public.onpoint_normalize_material_group(v_material_group) is null then
    raise exception 'Snapshot bahan Project Order belum valid; lengkapi klasifikasi bahan sebelum membuat penugasan';
  end if;
  if v_application_type is null then raise exception 'Jenis aplikasi Project Order belum tersedia'; end if;
  v_material_group:=public.onpoint_normalize_material_group(v_material_group);

  select e.division,e.active into v_employee_division,v_employee_active
  from public.employees e
  where e.employee_id=new.employee_id and e.tenant_id=new.tenant_id;
  if not found or v_employee_active is not true or v_employee_division<>'Jahit' then
    raise exception 'Penjahit aktif pada tenant ini tidak ditemukan';
  end if;

  if exists (
    select 1 from public.project_order_sewing_assignments a
    where a.component_id=new.component_id and a.tenant_id=new.tenant_id
      and a.employee_id=new.employee_id and a.is_active=true
      and a.assignment_id<>new.assignment_id
  ) then raise exception 'Penjahit ini sudah memiliki penugasan aktif pada komponen tersebut'; end if;

  select sum(t.rate_per_piece)::numeric(14,2) into v_roster_total
  from public.piecework_worker_templates t
  where t.tenant_id=new.tenant_id and t.division='Jahit'
    and t.material_group=v_material_group and t.application_type=v_application_type
    and t.is_active=true and t.effective_from<=current_date
    and (t.effective_until is null or t.effective_until>=current_date);
  select t.rate_per_piece into v_worker_rate
  from public.piecework_worker_templates t
  where t.tenant_id=new.tenant_id and t.division='Jahit'
    and t.material_group=v_material_group and t.application_type=v_application_type
    and t.employee_id=new.employee_id and t.is_active=true
    and t.effective_from<=current_date
    and (t.effective_until is null or t.effective_until>=current_date);
  select r.rate_amount into v_tariff
  from public.onpoint_get_shared_production_rate('Jahit',v_material_group,v_application_type) r;
  if v_worker_rate is null then raise exception 'Penjahit belum terdaftar dalam roster aktif untuk bahan dan aplikasi ini'; end if;
  if v_roster_total is null or v_roster_total<>v_tariff then
    raise exception 'Total roster Jahit (%) belum sama dengan tarif HPP (%)',coalesce(v_roster_total,0),coalesce(v_tariff,0);
  end if;

  if new.rate_per_piece_snapshot is not null and new.rate_per_piece_snapshot<>v_worker_rate then
    raise exception 'Tarif penugasan tidak boleh diubah dari tarif roster Owner';
  end if;
  new.rate_per_piece_snapshot:=v_worker_rate;
  return new;
end;
$function$;

create or replace function public.community_assign_worker(
  p_allocation_id uuid,
  p_employee_id text,
  p_division text,
  p_quantity integer,
  p_note text default null
)
returns uuid
language plpgsql
security definer
set search_path to 'public','pg_temp'
as $function$
declare
  v_tenant_id uuid:=public.app_current_tenant_id();
  v_allocation_qty integer;
  v_application_type text;
  v_fabric_name text;
  v_material_group text;
  v_employee_division text;
  v_employee_active boolean;
  v_rate numeric(14,2);
  v_roster_total numeric(14,2);
  v_tariff numeric(14,2);
  v_assignment_id uuid;
  v_batch_id uuid;
begin
  if v_tenant_id is null then raise exception 'Tenant aktif tidak ditemukan.'; end if;
  if public.community_current_role()<>'owner' then
    raise exception 'Hanya Owner yang dapat menetapkan pekerja berdasarkan roster.';
  end if;
  if p_division not in ('Jahit','Sablon') or p_quantity is null or p_quantity<=0 then
    raise exception 'Divisi atau jumlah penugasan tidak valid.';
  end if;

  select a.quantity,i.application_type,i.fabric_name,a.batch_id
    into v_allocation_qty,v_application_type,v_fabric_name,v_batch_id
  from public.community_batch_allocations a
  join public.community_deposit_items i on i.deposit_item_id=a.deposit_item_id and i.tenant_id=v_tenant_id
  join public.community_production_batches b on b.batch_id=a.batch_id and b.tenant_id=v_tenant_id
  where a.allocation_id=p_allocation_id and a.tenant_id=v_tenant_id and b.status<>'CANCELLED'
  for update of a;
  if not found then raise exception 'Alokasi batch tidak ditemukan atau dibatalkan.'; end if;
  if p_quantity<>v_allocation_qty then
    raise exception 'Setiap pekerja harus mendapat kuantitas penuh alokasi (% pcs).',v_allocation_qty;
  end if;
  if v_application_type is null then raise exception 'Jenis aplikasi pada setoran belum dipilih.'; end if;
  if p_division='Sablon' and v_application_type<>'Sablon Plastisol' then
    raise exception 'Upah sablon hanya berlaku untuk Plastisol. DTF dan Jersey tidak memiliki upah sablon.';
  end if;
  v_material_group:=case when p_division='Jahit' then public.onpoint_normalize_material_group(v_fabric_name) else null end;
  if p_division='Jahit' and v_material_group is null then
    raise exception 'Bahan setoran belum dapat diklasifikasikan untuk upah Jahit.';
  end if;

  select e.division,e.active into v_employee_division,v_employee_active
  from public.employees e where e.employee_id=p_employee_id and e.tenant_id=v_tenant_id;
  if not found or v_employee_active is not true or v_employee_division<>p_division then
    raise exception 'Karyawan aktif dengan divisi yang sesuai tidak ditemukan.';
  end if;
  if exists (
    select 1 from public.community_batch_worker_assignments a
    where a.allocation_id=p_allocation_id and a.employee_id=p_employee_id
      and a.division=p_division and a.tenant_id=v_tenant_id
  ) then raise exception 'Pekerja ini sudah memiliki penugasan pada alokasi tersebut.'; end if;

  select sum(t.rate_per_piece)::numeric(14,2) into v_roster_total
  from public.piecework_worker_templates t
  where t.tenant_id=v_tenant_id and t.division=p_division
    and t.material_group is not distinct from v_material_group
    and t.application_type=v_application_type
    and t.is_active=true and t.effective_from<=current_date
    and (t.effective_until is null or t.effective_until>=current_date);
  select t.rate_per_piece into v_rate
  from public.piecework_worker_templates t
  where t.tenant_id=v_tenant_id and t.division=p_division
    and t.material_group is not distinct from v_material_group
    and t.application_type=v_application_type
    and t.employee_id=p_employee_id and t.is_active=true
    and t.effective_from<=current_date
    and (t.effective_until is null or t.effective_until>=current_date);
  select r.rate_amount into v_tariff
  from public.onpoint_get_shared_production_rate(p_division,v_fabric_name,v_application_type) r;
  if v_rate is null then raise exception 'Pekerja belum terdaftar dalam roster aktif untuk jenis pekerjaan ini.'; end if;
  if v_roster_total is null or v_roster_total<>v_tariff then
    raise exception 'Total roster (%) belum sama dengan tarif HPP (%).',coalesce(v_roster_total,0),coalesce(v_tariff,0);
  end if;

  insert into public.community_batch_worker_assignments(
    allocation_id,employee_id,application_type,division,assigned_qty,rate_snapshot,note,tenant_id
  ) values (
    p_allocation_id,p_employee_id,v_application_type,p_division,v_allocation_qty,v_rate,
    nullif(trim(coalesce(p_note,'')),''),v_tenant_id
  ) returning assignment_id into v_assignment_id;

  update public.community_production_batches
  set status='IN_PROGRESS'
  where batch_id=v_batch_id and tenant_id=v_tenant_id and status='PLANNED';
  return v_assignment_id;
end;
$function$;

revoke all on function public.community_assign_worker(uuid,text,text,integer,text) from public,anon;
grant execute on function public.community_assign_worker(uuid,text,text,integer,text) to authenticated;
