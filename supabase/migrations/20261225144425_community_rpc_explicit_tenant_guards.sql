-- Explicit tenant guards for SECURITY DEFINER community transaction RPCs.
-- These functions bypass table RLS, so each lookup and mutation must enforce
-- the authenticated caller's tenant in the function body.
begin;

create or replace function public.community_assign_worker(
  p_allocation_id uuid, p_employee_id text, p_division text,
  p_quantity integer, p_note text default null
)
returns uuid language plpgsql security definer
set search_path to 'public', 'pg_temp'
as $function$
declare
  v_tenant_id uuid := public.app_current_tenant_id();
  v_allocation_qty integer;
  v_application_type text;
  v_fabric_name text;
  v_employee_division text;
  v_employee_active boolean;
  v_rate numeric(14,2);
  v_assigned integer;
  v_assignment_id uuid;
begin
  if v_tenant_id is null then raise exception 'Tenant aktif tidak ditemukan.'; end if;
  if public.community_current_role() not in ('owner','cs') then
    raise exception 'Hanya Owner/CS yang dapat membagi pekerjaan.';
  end if;
  if p_division not in ('Jahit','Sablon') or p_quantity is null or p_quantity <= 0 then
    raise exception 'Divisi atau jumlah penugasan tidak valid.';
  end if;

  select a.quantity, i.application_type, i.fabric_name
    into v_allocation_qty, v_application_type, v_fabric_name
  from public.community_batch_allocations a
  join public.community_deposit_items i
    on i.deposit_item_id = a.deposit_item_id and i.tenant_id = v_tenant_id
  join public.community_production_batches b
    on b.batch_id = a.batch_id and b.tenant_id = v_tenant_id
  where a.allocation_id = p_allocation_id
    and a.tenant_id = v_tenant_id
    and b.status <> 'CANCELLED'
  for update of a;

  if not found then raise exception 'Alokasi batch tidak ditemukan atau dibatalkan.'; end if;
  if v_application_type is null then
    raise exception 'Jenis aplikasi pada setoran lama belum dipilih. Perbarui klasifikasi setoran terlebih dahulu.';
  end if;
  if p_division = 'Sablon' and v_application_type is distinct from 'Sablon Plastisol' then
    raise exception 'Upah sablon hanya berlaku untuk Plastisol. DTF dan Jersey tidak memiliki upah sablon.';
  end if;

  select division, active into v_employee_division, v_employee_active
  from public.employees where employee_id = p_employee_id and tenant_id = v_tenant_id;
  if not found or v_employee_active is not true or v_employee_division <> p_division then
    raise exception 'Karyawan aktif dengan divisi yang sesuai tidak ditemukan.';
  end if;

  select shared.rate_amount into v_rate
  from public.onpoint_get_shared_production_rate(p_division, v_fabric_name, v_application_type) shared;

  select coalesce(sum(assigned_qty),0)::integer into v_assigned
  from public.community_batch_worker_assignments
  where allocation_id = p_allocation_id and division = p_division and tenant_id = v_tenant_id;

  if v_assigned + p_quantity > v_allocation_qty then
    raise exception 'Total penugasan % melebihi alokasi batch % untuk divisi %.',
      v_assigned + p_quantity, v_allocation_qty, p_division;
  end if;

  insert into public.community_batch_worker_assignments(
    allocation_id, employee_id, application_type, division,
    assigned_qty, rate_snapshot, note, tenant_id
  ) values (
    p_allocation_id, p_employee_id, v_application_type, p_division,
    p_quantity, v_rate, nullif(trim(coalesce(p_note,'')),''), v_tenant_id
  ) returning assignment_id into v_assignment_id;

  update public.community_production_batches b
  set status = 'IN_PROGRESS'
  where b.batch_id = (
    select a.batch_id from public.community_batch_allocations a
    where a.allocation_id = p_allocation_id and a.tenant_id = v_tenant_id
  ) and b.tenant_id = v_tenant_id and b.status = 'PLANNED';

  return v_assignment_id;
end;
$function$;

create or replace function public.community_create_invoice(
  p_project_id uuid, p_deposit_id uuid default null
)
returns uuid language plpgsql security definer
set search_path to 'public', 'pg_temp'
as $function$
declare
  v_tenant_id uuid := public.app_current_tenant_id();
  v_project public.community_projects%rowtype;
  v_invoice_id uuid;
  v_scope text;
  v_total numeric(14,2);
begin
  if v_tenant_id is null then raise exception 'Tenant aktif tidak ditemukan.'; end if;
  if public.community_current_role() not in ('owner','cs') then raise exception 'Akses ditolak.'; end if;

  select * into v_project from public.community_projects
  where project_id = p_project_id and tenant_id = v_tenant_id for update;
  if not found or v_project.status = 'CLOSED' then
    raise exception 'Proyek tidak ditemukan atau sudah ditutup.';
  end if;

  if v_project.billing_mode = 'PROJECT' then
    if p_deposit_id is not null then raise exception 'Mode invoice proyek tidak menerima ID setoran.'; end if;
    v_scope := 'PROJECT';
    select coalesce(sum(i.quantity * i.unit_price),0) into v_total
    from public.community_deposit_items i
    join public.community_deposits d
      on d.deposit_id = i.deposit_id and d.tenant_id = v_tenant_id
    where d.project_id = p_project_id and i.tenant_id = v_tenant_id
      and not exists (
        select 1 from public.community_invoice_items ii
        where ii.deposit_item_id = i.deposit_item_id and ii.tenant_id = v_tenant_id
      );
  else
    if p_deposit_id is null then raise exception 'Pilih setoran untuk membuat invoice.'; end if;
    if not exists (
      select 1 from public.community_deposits d
      where d.deposit_id = p_deposit_id and d.project_id = p_project_id
        and d.tenant_id = v_tenant_id
    ) then raise exception 'Setoran tidak ditemukan pada proyek ini.'; end if;
    v_scope := 'DEPOSIT';
    select coalesce(sum(i.quantity * i.unit_price),0) into v_total
    from public.community_deposit_items i
    where i.deposit_id = p_deposit_id and i.tenant_id = v_tenant_id
      and not exists (
        select 1 from public.community_invoice_items ii
        where ii.deposit_item_id = i.deposit_item_id and ii.tenant_id = v_tenant_id
      );
  end if;

  if v_total <= 0 then raise exception 'Nilai invoice harus lebih dari nol.'; end if;
  insert into public.community_invoices(project_id,billing_scope,deposit_id,total_amount,tenant_id)
  values(p_project_id,v_scope,p_deposit_id,v_total,v_tenant_id)
  returning invoice_id into v_invoice_id;

  insert into public.community_invoice_items(
    invoice_id,deposit_item_id,product_name,fabric_name,size_label,quantity,unit_price,line_total,tenant_id
  )
  select v_invoice_id,i.deposit_item_id,i.product_name,i.fabric_name,i.size_label,
    i.quantity,i.unit_price,(i.quantity*i.unit_price),v_tenant_id
  from public.community_deposit_items i
  join public.community_deposits d
    on d.deposit_id = i.deposit_id and d.tenant_id = v_tenant_id
  where d.project_id = p_project_id and i.tenant_id = v_tenant_id
    and (v_scope = 'PROJECT' or d.deposit_id = p_deposit_id)
    and not exists (
      select 1 from public.community_invoice_items prior
      where prior.deposit_item_id = i.deposit_item_id and prior.tenant_id = v_tenant_id
    );
  return v_invoice_id;
end;
$function$;

create or replace function public.community_record_invoice_payment(
  p_invoice_id uuid, p_payment_date date, p_payer_name text, p_amount numeric,
  p_method text default 'TRANSFER', p_note text default null
)
returns uuid language plpgsql security definer
set search_path to 'public', 'pg_temp'
as $function$
declare
  v_tenant_id uuid := public.app_current_tenant_id();
  v_invoice public.community_invoices%rowtype;
  v_paid numeric(14,2);
  v_payment_id uuid;
begin
  if v_tenant_id is null then raise exception 'Tenant aktif tidak ditemukan.'; end if;
  if public.community_current_role() not in ('owner','cs') then raise exception 'Akses ditolak.'; end if;

  select * into v_invoice from public.community_invoices
  where invoice_id = p_invoice_id and tenant_id = v_tenant_id for update;
  if not found or v_invoice.status = 'VOID' then
    raise exception 'Invoice tidak ditemukan atau sudah dibatalkan.';
  end if;
  if p_amount is null or p_amount <= 0 or length(trim(coalesce(p_payer_name,''))) = 0 then
    raise exception 'Nominal dan nama pembayar wajib valid.';
  end if;

  select coalesce(sum(amount),0) into v_paid
  from public.community_invoice_payments
  where invoice_id = p_invoice_id and tenant_id = v_tenant_id;
  if v_paid + p_amount > v_invoice.total_amount then
    raise exception 'Pembayaran melebihi sisa tagihan.';
  end if;

  insert into public.community_invoice_payments(
    invoice_id,payment_date,payer_name,amount,method,note,tenant_id
  ) values (
    p_invoice_id,coalesce(p_payment_date,current_date),trim(p_payer_name),p_amount,
    coalesce(nullif(trim(p_method),''),'TRANSFER'),p_note,v_tenant_id
  ) returning payment_id into v_payment_id;

  update public.community_invoices
  set status = case when v_paid + p_amount = v_invoice.total_amount then 'PAID' else 'PARTIAL' end
  where invoice_id = p_invoice_id and tenant_id = v_tenant_id;
  return v_payment_id;
end;
$function$;

commit;
