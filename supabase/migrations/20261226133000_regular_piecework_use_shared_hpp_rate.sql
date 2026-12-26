begin;

create or replace function public.validate_production_piecework_completion()
returns trigger
language plpgsql
set search_path = public, pg_temp
as $function$
declare
  v_rate numeric(14,2);
  v_employee_division text;
  v_order_type text;
  v_material text;
  v_period_status text;
  v_start date;
  v_end date;
  v_tenant uuid := public.app_current_tenant_id();
begin
  if tg_op = 'UPDATE' then
    raise exception 'Catatan hasil kerja bersifat tetap; buat koreksi ter-audit, jangan ubah catatan lama';
  end if;

  select upper(coalesce(o.order_type, 'REGULAR')), o.kain
    into v_order_type, v_material
  from public.orders o
  where o.order_id = new.order_id
    and o.tenant_id = new.tenant_id;

  if not found then raise exception 'Order tidak ditemukan pada tenant aktif'; end if;
  if v_order_type <> 'REGULAR' then
    raise exception 'Project Order wajib menggunakan ledger penyelesaian komponen Project Order';
  end if;

  if new.application_type not in ('Sablon DTF','Sablon Plastisol','Jersey','Bordir') then
    raise exception 'Jenis aplikasi tidak valid';
  end if;
  if new.division = 'Jahit' then
    if public.onpoint_normalize_material_group(v_material) is null then
      raise exception 'Order ini tidak memiliki bahan Jahit yang dikenali; upah Jahit tidak boleh dibuat untuk order print-only atau bahan tidak terklasifikasi';
    end if;
  elsif new.division = 'Sablon' then
    if new.application_type <> 'Sablon Plastisol' then
      raise exception 'Upah Sablon hanya berlaku untuk Plastisol';
    end if;
  else
    raise exception 'Divisi produksi tidak valid';
  end if;

  select e.division into v_employee_division
  from public.employees e
  where e.employee_id = new.employee_id
    and e.tenant_id = new.tenant_id
    and e.active = true;

  if not found then raise exception 'Karyawan tidak aktif atau tidak ditemukan pada tenant aktif'; end if;
  if lower(v_employee_division) <> lower(new.division) then
    raise exception 'Divisi karyawan tidak sesuai dengan komponen pekerjaan';
  end if;

  select r.rate_amount into v_rate
  from public.onpoint_get_shared_production_rate(new.division, v_material, new.application_type) r;

  if v_rate is null or v_rate <= 0 then
    raise exception 'Tarif aktif HPP untuk divisi dan bahan ini belum diatur Owner';
  end if;

  select pp.status, pp.start_date, pp.end_date
    into v_period_status, v_start, v_end
  from public.payroll_periods pp
  where pp.period_id = new.period_id
    and pp.tenant_id = new.tenant_id
  for share;

  if not found then raise exception 'Periode payroll tidak ditemukan pada tenant aktif'; end if;
  if upper(v_period_status) <> 'OPEN' then raise exception 'Periode payroll sudah ditutup'; end if;
  if new.completed_at::date < v_start or new.completed_at::date > v_end then
    raise exception 'Tanggal hasil kerja berada di luar tanggal periode payroll';
  end if;

  new.rate_per_piece := v_rate;
  new.amount := round(new.qty_completed * v_rate, 2);
  new.created_by := auth.uid();
  return new;
end;
$function$;

commit;