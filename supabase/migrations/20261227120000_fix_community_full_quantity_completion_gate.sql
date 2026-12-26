create or replace function public.community_report_completion(
  p_assignment_id uuid,p_quantity integer,p_completed_date date,p_request_key uuid,p_note text default null
)
returns uuid
language plpgsql
security definer
set search_path to 'public','pg_temp'
as $function$
declare
  v_existing public.community_piecework_completions%rowtype;
  v_assignment public.community_batch_worker_assignments%rowtype;
  v_period_id text;
  v_period_count integer;
  v_done integer;
  v_completion_id uuid;
begin
  if public.community_current_role() not in ('owner','produksi') then raise exception 'Hanya Owner/Produksi yang dapat melaporkan hasil produksi.'; end if;
  if p_request_key is null or p_quantity is null or p_quantity<=0 or p_completed_date is null then raise exception 'Data hasil produksi tidak valid.'; end if;
  select * into v_existing from public.community_piecework_completions
  where request_key=p_request_key and tenant_id=public.app_current_tenant_id();
  if found then
    if v_existing.assignment_id<>p_assignment_id or v_existing.qty_completed<>p_quantity or v_existing.completed_at::date<>p_completed_date then
      raise exception 'Kunci permintaan sudah dipakai untuk data hasil produksi yang berbeda.';
    end if;
    return v_existing.completion_id;
  end if;
  select * into v_assignment from public.community_batch_worker_assignments
  where assignment_id=p_assignment_id and tenant_id=public.app_current_tenant_id() for update;
  if not found then raise exception 'Penugasan pekerja tidak ditemukan.'; end if;
  if exists(
    select 1 from public.community_batch_allocations a
    join public.community_production_batches b on b.batch_id=a.batch_id
    where a.allocation_id=v_assignment.allocation_id and a.tenant_id=public.app_current_tenant_id()
      and b.tenant_id=public.app_current_tenant_id() and b.status='CANCELLED'
  ) then raise exception 'Batch sudah dibatalkan; hasil produksi baru tidak dapat dicatat.'; end if;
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
    (p_completed_date::timestamp+interval '12 hours') at time zone 'Asia/Jakarta',
    nullif(trim(coalesce(p_note,'')),'')
  ) returning completion_id into v_completion_id;

  update public.community_production_batches b
  set status='COMPLETED'
  where b.batch_id=(
    select a.batch_id from public.community_batch_allocations a
    where a.allocation_id=v_assignment.allocation_id and a.tenant_id=public.app_current_tenant_id()
  ) and b.tenant_id=public.app_current_tenant_id()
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
        not exists(
          select 1 from public.community_batch_worker_assignments wa
          where wa.allocation_id=a2.allocation_id and wa.division=required_division.division
            and wa.tenant_id=public.app_current_tenant_id()
        )
        or exists(
          select 1 from public.community_batch_worker_assignments wa
          where wa.allocation_id=a2.allocation_id and wa.division=required_division.division
            and wa.tenant_id=public.app_current_tenant_id() and wa.assigned_qty<>a2.quantity
        )
        or exists(
          select 1 from public.community_batch_worker_assignments wa
          where wa.allocation_id=a2.allocation_id and wa.division=required_division.division
            and wa.tenant_id=public.app_current_tenant_id()
            and (select coalesce(sum(pc.qty_completed),0) from public.community_piecework_completions pc
                 where pc.assignment_id=wa.assignment_id and pc.tenant_id=public.app_current_tenant_id())<wa.assigned_qty
        )
      )
  );
  return v_completion_id;
end;
$function$;
revoke all on function public.community_report_completion(uuid,integer,date,uuid,text) from public,anon;
grant execute on function public.community_report_completion(uuid,integer,date,uuid,text) to authenticated;
