-- Defense-in-depth tenant predicates inside Community Order SECURITY DEFINER routines.
begin;
create or replace function public.community_validate_batch_allocation()
returns trigger language plpgsql security definer set search_path = public as $$
declare
  item_qty integer;
  item_project uuid;
  batch_project uuid;
  allocated_elsewhere integer;
begin
  select i.quantity, d.project_id
    into item_qty, item_project
  from public.community_deposit_items i
  join public.community_deposits d on d.deposit_id = i.deposit_id
  where i.deposit_item_id = new.deposit_item_id and i.tenant_id=public.app_current_tenant_id() and d.tenant_id=public.app_current_tenant_id()
  for update of i;

  if item_qty is null then raise exception 'Setoran item tidak ditemukan.'; end if;

  select project_id into batch_project
  from public.community_production_batches
  where batch_id = new.batch_id and tenant_id=public.app_current_tenant_id();

  if batch_project is null or batch_project <> item_project then
    raise exception 'Batch dan setoran harus berasal dari proyek yang sama.';
  end if;

  select coalesce(sum(a.quantity), 0)::integer into allocated_elsewhere
  from public.community_batch_allocations a
  where a.deposit_item_id = new.deposit_item_id and a.tenant_id=public.app_current_tenant_id()
    and a.allocation_id <> coalesce(new.allocation_id, '00000000-0000-0000-0000-000000000000'::uuid);

  if allocated_elsewhere + new.quantity > item_qty then
    raise exception 'Alokasi batch melebihi jumlah setoran yang tersedia.';
  end if;
  return new;
end
$$;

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
  where a.allocation_id=p_allocation_id and a.tenant_id=public.app_current_tenant_id() and i.tenant_id=public.app_current_tenant_id() and b.tenant_id=public.app_current_tenant_id() and b.status<>'CANCELLED'
  for update of a;
  if not found then raise exception 'Alokasi batch tidak ditemukan atau dibatalkan.'; end if;
  if v_application_type is null then raise exception 'Jenis aplikasi pada setoran lama belum dipilih. Perbarui klasifikasi setoran terlebih dahulu.'; end if;
  if v_application_type<>'Sablon Plastisol' and p_division<>'Jahit' then raise exception 'Jenis ini hanya memiliki proses upah Jahit.'; end if;
  select division,active into v_employee_division,v_employee_active
  from public.employees where employee_id=p_employee_id and tenant_id=public.app_current_tenant_id();
  if not found or v_employee_active is not true or v_employee_division<>p_division then raise exception 'Karyawan aktif dengan divisi yang sesuai tidak ditemukan.'; end if;
  select rate_per_piece into v_rate
  from public.production_piecework_rates
  where application_type=v_application_type and division=p_division and active=true and tenant_id=public.app_current_tenant_id();
  if not found then raise exception 'Tarif Owner untuk jenis aplikasi dan divisi ini belum diaktifkan.'; end if;
  select coalesce(sum(assigned_qty),0)::integer into v_assigned
  from public.community_batch_worker_assignments
  where allocation_id=p_allocation_id and division=p_division and tenant_id=public.app_current_tenant_id();
  if v_assigned+p_quantity>v_allocation_qty then
    raise exception 'Total penugasan % melebihi alokasi batch % untuk divisi %.',v_assigned+p_quantity,v_allocation_qty,p_division;
  end if;
  insert into public.community_batch_worker_assignments(
    allocation_id,employee_id,application_type,division,assigned_qty,rate_snapshot,note
  ) values(p_allocation_id,p_employee_id,v_application_type,p_division,p_quantity,v_rate,nullif(trim(coalesce(p_note,'')),''))
  returning assignment_id into v_assignment_id;
  update public.community_production_batches b
  set status='IN_PROGRESS'
  where b.batch_id=(select batch_id from public.community_batch_allocations where allocation_id=p_allocation_id and tenant_id=public.app_current_tenant_id())
    and b.tenant_id=public.app_current_tenant_id() and b.status='PLANNED';
  return v_assignment_id;
end $$;

create or replace function public.community_create_invoice(p_project_id uuid,p_deposit_id uuid default null)
returns uuid language plpgsql security definer set search_path=public as $invoice$
declare
  v_project public.community_projects%rowtype;
  v_invoice_id uuid;
  v_scope text;
  v_total numeric(14,2);
begin
  if public.community_current_role() not in ('owner','cs') then raise exception 'Akses ditolak.'; end if;
  select * into v_project from public.community_projects where project_id=p_project_id and tenant_id=public.app_current_tenant_id() for update;
  if not found or v_project.status='CLOSED' then raise exception 'Proyek tidak ditemukan atau sudah ditutup.'; end if;
  if v_project.billing_mode='PROJECT' then
    if p_deposit_id is not null then raise exception 'Mode invoice proyek tidak menerima ID setoran.'; end if;
    v_scope := 'PROJECT';
    select coalesce(sum(i.quantity*i.unit_price),0) into v_total
    from public.community_deposit_items i join public.community_deposits d on d.deposit_id=i.deposit_id and d.tenant_id=public.app_current_tenant_id()
    where i.tenant_id=public.app_current_tenant_id() and d.project_id=p_project_id
      and not exists(select 1 from public.community_invoice_items ii where ii.deposit_item_id=i.deposit_item_id and ii.tenant_id=public.app_current_tenant_id());
  else
    if p_deposit_id is null then raise exception 'Pilih setoran untuk membuat invoice.'; end if;
    if not exists(select 1 from public.community_deposits where deposit_id=p_deposit_id and project_id=p_project_id and tenant_id=public.app_current_tenant_id()) then
      raise exception 'Setoran tidak ditemukan pada proyek ini.';
    end if;
    v_scope := 'DEPOSIT';
    select coalesce(sum(i.quantity*i.unit_price),0) into v_total
    from public.community_deposit_items i where i.deposit_id=p_deposit_id and i.tenant_id=public.app_current_tenant_id()
      and not exists(select 1 from public.community_invoice_items ii where ii.deposit_item_id=i.deposit_item_id and ii.tenant_id=public.app_current_tenant_id());
  end if;
  if v_total <= 0 then raise exception 'Nilai invoice harus lebih dari nol.'; end if;
  insert into public.community_invoices(project_id,billing_scope,deposit_id,total_amount)
  values(p_project_id,v_scope,p_deposit_id,v_total) returning invoice_id into v_invoice_id;
  insert into public.community_invoice_items(invoice_id,deposit_item_id,product_name,fabric_name,size_label,quantity,unit_price,line_total)
  select v_invoice_id,i.deposit_item_id,i.product_name,i.fabric_name,i.size_label,i.quantity,i.unit_price,(i.quantity*i.unit_price)
  from public.community_deposit_items i
  join public.community_deposits d on d.deposit_id=i.deposit_id and d.tenant_id=public.app_current_tenant_id()
  where i.tenant_id=public.app_current_tenant_id() and d.project_id=p_project_id and (v_scope='PROJECT' or d.deposit_id=p_deposit_id)
    and not exists(select 1 from public.community_invoice_items prior where prior.deposit_item_id=i.deposit_item_id and prior.tenant_id=public.app_current_tenant_id());
  return v_invoice_id;
end $invoice$;

create or replace function public.community_record_invoice_payment(
  p_invoice_id uuid,p_payment_date date,p_payer_name text,p_amount numeric,p_method text default 'TRANSFER',p_note text default null
) returns uuid language plpgsql security definer set search_path=public as $payment$
declare
  v_invoice public.community_invoices%rowtype;
  v_paid numeric(14,2);
  v_payment_id uuid;
begin
  if public.community_current_role() not in ('owner','cs') then raise exception 'Akses ditolak.'; end if;
  select * into v_invoice from public.community_invoices where invoice_id=p_invoice_id and tenant_id=public.app_current_tenant_id() for update;
  if not found or v_invoice.status='VOID' then raise exception 'Invoice tidak ditemukan atau sudah dibatalkan.'; end if;
  if p_amount is null or p_amount<=0 or length(trim(coalesce(p_payer_name,'')))=0 then raise exception 'Nominal dan nama pembayar wajib valid.'; end if;
  select coalesce(sum(amount),0) into v_paid from public.community_invoice_payments where invoice_id=p_invoice_id and tenant_id=public.app_current_tenant_id();
  if v_paid+p_amount>v_invoice.total_amount then raise exception 'Pembayaran melebihi sisa tagihan.'; end if;
  insert into public.community_invoice_payments(invoice_id,payment_date,payer_name,amount,method,note)
  values(p_invoice_id,coalesce(p_payment_date,current_date),trim(p_payer_name),p_amount,coalesce(nullif(trim(p_method),''),'TRANSFER'),p_note)
  returning payment_id into v_payment_id;
  update public.community_invoices set status=case when v_paid+p_amount=v_invoice.total_amount then 'PAID' else 'PARTIAL' end
  where invoice_id=p_invoice_id and tenant_id=public.app_current_tenant_id();
  return v_payment_id;
end $payment$;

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
  select * into v_existing from public.community_piecework_completions where request_key=p_request_key and tenant_id=public.app_current_tenant_id();
  if found then
    if v_existing.assignment_id<>p_assignment_id or v_existing.qty_completed<>p_quantity or v_existing.completed_at::date<>p_completed_date then
      raise exception 'Kunci permintaan sudah dipakai untuk data hasil produksi yang berbeda.';
    end if;
    return v_existing.completion_id;
  end if;
  select * into v_assignment from public.community_batch_worker_assignments
  where assignment_id=p_assignment_id and tenant_id=public.app_current_tenant_id() for update;
  if not found then raise exception 'Penugasan pekerja tidak ditemukan.'; end if;
  if exists (
    select 1
    from public.community_batch_allocations a
    join public.community_production_batches b on b.batch_id=a.batch_id
    where a.allocation_id=v_assignment.allocation_id and a.tenant_id=public.app_current_tenant_id() and b.tenant_id=public.app_current_tenant_id() and b.status='CANCELLED'
  ) then
    raise exception 'Batch sudah dibatalkan; hasil produksi baru tidak dapat dicatat.';
  end if;
  select coalesce(sum(qty_completed),0)::integer into v_done
  from public.community_piecework_completions where assignment_id=p_assignment_id and tenant_id=public.app_current_tenant_id();
  if v_done+p_quantity>v_assignment.assigned_qty then
    raise exception 'Hasil selesai % pcs melebihi sisa penugasan % pcs.',v_done+p_quantity,v_assignment.assigned_qty;
  end if;
  select count(*) into v_period_count from public.payroll_periods
  where upper(status)='OPEN' and p_completed_date between start_date and end_date and tenant_id=public.app_current_tenant_id();
  if v_period_count<>1 then raise exception 'Tanggal selesai harus berada pada tepat satu periode gaji terbuka (ditemukan %).',v_period_count; end if;
  select period_id into v_period_id from public.payroll_periods
  where upper(status)='OPEN' and p_completed_date between start_date and end_date and tenant_id=public.app_current_tenant_id() limit 1;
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
  where b.batch_id=(select a.batch_id from public.community_batch_allocations a where a.allocation_id=v_assignment.allocation_id and a.tenant_id=public.app_current_tenant_id())
    and b.tenant_id=public.app_current_tenant_id()
    and not exists(
      select 1
      from public.community_batch_allocations a2
      join public.community_deposit_items i2 on i2.deposit_item_id=a2.deposit_item_id and i2.tenant_id=public.app_current_tenant_id()
      cross join lateral unnest(
        case when i2.application_type='Sablon Plastisol' then array['Jahit','Sablon']::text[]
             else array['Jahit']::text[] end
      ) required_division(division)
      where a2.batch_id=b.batch_id and a2.tenant_id=public.app_current_tenant_id()
        and (
          coalesce((select sum(wa2.assigned_qty) from public.community_batch_worker_assignments wa2
                    where wa2.allocation_id=a2.allocation_id and wa2.division=required_division.division and wa2.tenant_id=public.app_current_tenant_id()),0)<>a2.quantity
          or exists(
            select 1 from public.community_batch_worker_assignments wa2
            where wa2.allocation_id=a2.allocation_id and wa2.division=required_division.division and wa2.tenant_id=public.app_current_tenant_id()
              and (select coalesce(sum(pc.qty_completed),0) from public.community_piecework_completions pc
                   where pc.assignment_id=wa2.assignment_id and pc.tenant_id=public.app_current_tenant_id())<wa2.assigned_qty
          )
        )
    );
  return v_completion_id;
end $$;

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
  select * into v_period from public.payroll_periods where period_id=p_period_id and tenant_id=public.app_current_tenant_id() for update;
  if not found then raise exception 'Periode payroll tidak ditemukan.'; end if;
  if upper(v_period.status)<>'OPEN' then raise exception 'Periode payroll sudah ditutup.'; end if;

  for v_emp in
    select e.employee_id,e.name,coalesce(s.qty,0)::bigint as source_qty,
      coalesce(s.gross_amount,0)::numeric(14,2) as source_gross
    from public.employees e
    left join (
      select src.employee_id,sum(src.qty)::bigint as qty,sum(src.amount)::numeric(14,2) as gross_amount
      from public.v_onpoint_piecework_payroll_sources src
      join public.community_piecework_completions pc on pc.completion_id=src.completion_id::uuid and pc.tenant_id=public.app_current_tenant_id()
      where src.period_id=p_period_id and src.division='Sablon' and src.source_type='COMMUNITY_ORDER'
      group by src.employee_id
    ) s on s.employee_id=e.employee_id
    where e.division='Sablon' and e.tenant_id=public.app_current_tenant_id()
      and (s.employee_id is not null or exists(
        select 1 from public.community_payroll_sync_snapshots ss
        where ss.period_id=p_period_id and ss.employee_id=e.employee_id and ss.division='Sablon' and ss.tenant_id=public.app_current_tenant_id()
      ))
  loop
    select * into v_item from public.payroll_items
    where period_id=p_period_id and employee_id=v_emp.employee_id and tenant_id=public.app_current_tenant_id()
    for update;
    select * into v_previous from public.community_payroll_sync_snapshots
    where period_id=p_period_id and employee_id=v_emp.employee_id and division='Sablon' and tenant_id=public.app_current_tenant_id()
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
    from public.payroll_payments where payroll_item_id=v_item_id and tenant_id=public.app_current_tenant_id();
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
revoke all on function public.community_assign_worker(uuid,text,text,integer,text) from public;
grant execute on function public.community_assign_worker(uuid,text,text,integer,text) to authenticated;
revoke all on function public.community_create_invoice(uuid,uuid) from public;
grant execute on function public.community_create_invoice(uuid,uuid) to authenticated;
revoke all on function public.community_record_invoice_payment(uuid,date,text,numeric,text,text) from public;
grant execute on function public.community_record_invoice_payment(uuid,date,text,numeric,text,text) to authenticated;
revoke all on function public.community_report_completion(uuid,integer,date,uuid,text) from public;
grant execute on function public.community_report_completion(uuid,integer,date,uuid,text) to authenticated;
revoke all on function public.community_sync_sablon_payroll(text) from public;
grant execute on function public.community_sync_sablon_payroll(text) to authenticated;
commit;
