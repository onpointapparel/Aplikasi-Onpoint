-- Idempotent automatic posting from validated production completions into payroll_items.
create table if not exists public.piecework_payroll_postings(
  posting_id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null,
  source_type text not null check(source_type in ('REGULAR_PIECEWORK','PROJECT_ORDER','COMMUNITY_ORDER')),
  source_key text not null,
  period_id text not null,
  employee_id text not null,
  division text not null,
  qty numeric(14,2) not null,
  amount numeric(14,2) not null,
  payroll_item_id text not null,
  posted_at timestamptz not null default now(),
  unique(tenant_id,source_type,source_key)
);
alter table public.piecework_payroll_postings enable row level security;
revoke all on public.piecework_payroll_postings from public,anon,authenticated;

create or replace function public.onpoint_post_piecework_payroll(
  p_source_type text,p_source_key text,p_tenant_id uuid,p_period_id text,
  p_employee_id text,p_division text,p_qty numeric,p_rate numeric
)
returns boolean
language plpgsql
security definer
set search_path to 'public','pg_temp'
as $function$
declare
  v_employee_name text;
  v_item public.payroll_items%rowtype;
  v_item_id text;
  v_paid numeric(14,2);
  v_amount numeric(14,2);
  v_qty numeric(14,2);
  v_gross numeric(14,2);
  v_status text;
begin
  if p_source_type not in ('REGULAR_PIECEWORK','PROJECT_ORDER','COMMUNITY_ORDER')
     or p_source_key is null or p_tenant_id is null or p_period_id is null
     or p_employee_id is null or p_qty<=0 or p_rate<0 then
    raise exception 'Sumber payroll piecework tidak valid.';
  end if;
  v_amount:=round(p_qty*p_rate,2);
  insert into public.piecework_payroll_postings(
    tenant_id,source_type,source_key,period_id,employee_id,division,qty,amount,payroll_item_id
  ) values(
    p_tenant_id,p_source_type,p_source_key,p_period_id,p_employee_id,p_division,p_qty,v_amount,
    'PW-AUTO:'||p_period_id||':'||p_employee_id
  ) on conflict(tenant_id,source_type,source_key) do nothing;
  if not found then return false; end if;

  select e.name into v_employee_name from public.employees e
  where e.employee_id=p_employee_id and e.tenant_id=p_tenant_id;
  if v_employee_name is null then raise exception 'Karyawan sumber payroll tidak ditemukan pada tenant.'; end if;

  select * into v_item from public.payroll_items
  where period_id=p_period_id and employee_id=p_employee_id and tenant_id=p_tenant_id
  for update;
  if found then
    v_item_id:=v_item.payroll_item_id;
    v_qty:=coalesce(v_item.qty,0)+p_qty;
    v_gross:=coalesce(v_item.gross_amount,0)+v_amount;
    v_paid:=coalesce(v_item.paid_amount,0);
  else
    v_item_id:='PW-AUTO:'||p_period_id||':'||p_employee_id;
    v_qty:=p_qty;v_gross:=v_amount;v_paid:=0;
  end if;
  select coalesce(sum(pp.amount),0)::numeric(14,2) into v_paid
  from public.payroll_payments pp
  where pp.payroll_item_id=v_item_id and pp.tenant_id=p_tenant_id;
  v_status:=case when v_gross<=0 then 'BELUM ADA' when v_paid<=0 then 'BELUM DIBAYAR' when v_paid<v_gross then 'SEBAGIAN' else 'LUNAS' end;
  insert into public.payroll_items(
    payroll_item_id,period_id,employee_id,employee_name,division,qty,rate,
    gross_amount,paid_amount,remaining_amount,status,notes,tenant_id
  ) values(
    v_item_id,p_period_id,p_employee_id,v_employee_name,p_division,v_qty,
    case when v_qty>0 then round(v_gross/v_qty,2) else 0 end,
    v_gross,v_paid,greatest(0,v_gross-v_paid),v_status,
    'Otomatis dari roster piecework',p_tenant_id
  )
  on conflict(period_id,employee_id) do update set
    employee_name=excluded.employee_name,
    division=excluded.division,
    qty=excluded.qty,
    rate=excluded.rate,
    gross_amount=excluded.gross_amount,
    paid_amount=excluded.paid_amount,
    remaining_amount=excluded.remaining_amount,
    status=excluded.status,
    notes=case when position('Otomatis dari roster piecework' in public.payroll_items.notes)>0
      then public.payroll_items.notes else concat_ws(E'\n',nullif(public.payroll_items.notes,''),'Otomatis dari roster piecework') end,
    updated_at=now();
  return true;
end;
$function$;

create or replace function public.trg_post_regular_piecework_payroll()
returns trigger language plpgsql security definer
set search_path to 'public','pg_temp'
as $function$
begin
  perform public.onpoint_post_piecework_payroll(
    'REGULAR_PIECEWORK',new.completion_id,new.tenant_id,new.period_id,
    new.employee_id,new.division,new.qty_completed,new.rate_per_piece
  );
  return new;
end;
$function$;
drop trigger if exists trg_post_regular_piecework_payroll on public.production_piecework_completions;
create trigger trg_post_regular_piecework_payroll after insert on public.production_piecework_completions
for each row execute function public.trg_post_regular_piecework_payroll();

create or replace function public.trg_post_project_order_payroll()
returns trigger language plpgsql security definer
set search_path to 'public','pg_temp'
as $function$
begin
  perform public.onpoint_post_piecework_payroll(
    'PROJECT_ORDER',new.completion_id::text,new.tenant_id,new.period_id,
    new.employee_id,new.division,new.qty,new.rate_per_piece
  );
  return new;
end;
$function$;
drop trigger if exists trg_post_project_order_payroll on public.project_order_payroll_sources;
create trigger trg_post_project_order_payroll after insert on public.project_order_payroll_sources
for each row execute function public.trg_post_project_order_payroll();

create or replace function public.trg_post_community_piecework_payroll()
returns trigger language plpgsql security definer
set search_path to 'public','pg_temp'
as $function$
begin
  perform public.onpoint_post_piecework_payroll(
    'COMMUNITY_ORDER',new.completion_id::text,new.tenant_id,new.period_id,
    new.employee_id,new.division,new.qty_completed,new.rate_per_piece
  );
  return new;
end;
$function$;
drop trigger if exists trg_post_community_piecework_payroll on public.community_piecework_completions;
create trigger trg_post_community_piecework_payroll after insert on public.community_piecework_completions
for each row execute function public.trg_post_community_piecework_payroll();

-- Community Sablon manual sync must process only sources not already posted automatically.
create or replace function public.community_sync_sablon_payroll(p_period_id text)
returns integer
language plpgsql
security definer
set search_path to 'public','pg_temp'
as $function$
declare
  v_period public.payroll_periods%rowtype;
  v_emp record;
  v_item public.payroll_items%rowtype;
  v_previous public.community_payroll_sync_snapshots%rowtype;
  v_paid numeric(14,2);
  v_base_qty bigint;v_base_gross numeric(14,2);
  v_total_qty bigint;v_total_gross numeric(14,2);
  v_item_id text;v_status text;v_count integer:=0;
begin
  if public.community_current_role()<>'owner' then raise exception 'Hanya Owner yang dapat sinkronisasi payroll.'; end if;
  select * into v_period from public.payroll_periods where period_id=p_period_id and tenant_id=public.app_current_tenant_id() for update;
  if not found then raise exception 'Periode payroll tidak ditemukan.'; end if;
  if upper(v_period.status)<>'OPEN' then raise exception 'Periode payroll sudah ditutup.'; end if;
  for v_emp in
    select e.employee_id,e.name,coalesce(s.qty,0)::bigint source_qty,coalesce(s.gross_amount,0)::numeric(14,2) source_gross
    from public.employees e
    left join (
      select src.employee_id,sum(src.qty)::bigint qty,sum(src.amount)::numeric(14,2) gross_amount
      from public.v_onpoint_piecework_payroll_sources src
      join public.community_piecework_completions pc on pc.completion_id=src.completion_id::uuid and pc.tenant_id=public.app_current_tenant_id()
      where src.period_id=p_period_id and src.division='Sablon' and src.source_type='COMMUNITY_ORDER'
        and not exists(select 1 from public.piecework_payroll_postings x where x.tenant_id=public.app_current_tenant_id()
          and x.source_type='COMMUNITY_ORDER' and x.source_key=pc.completion_id::text)
      group by src.employee_id
    ) s on s.employee_id=e.employee_id
    where e.division='Sablon' and e.tenant_id=public.app_current_tenant_id()
      and (s.employee_id is not null or exists(select 1 from public.community_payroll_sync_snapshots ss
        where ss.period_id=p_period_id and ss.employee_id=e.employee_id and ss.division='Sablon' and ss.tenant_id=public.app_current_tenant_id()))
  loop
    select * into v_item from public.payroll_items where period_id=p_period_id and employee_id=v_emp.employee_id
      and tenant_id=public.app_current_tenant_id() for update;
    select * into v_previous from public.community_payroll_sync_snapshots
      where period_id=p_period_id and employee_id=v_emp.employee_id and division='Sablon'
        and tenant_id=public.app_current_tenant_id() for update;
    if not found then v_previous.synced_qty:=0;v_previous.synced_gross_amount:=0;
    elsif v_item.payroll_item_id is null then raise exception 'Snapshot payroll % hilang; sinkronisasi dihentikan.',v_emp.employee_id; end if;
    v_base_qty:=coalesce(v_item.qty,0)-coalesce(v_previous.synced_qty,0);
    v_base_gross:=coalesce(v_item.gross_amount,0)-coalesce(v_previous.synced_gross_amount,0);
    if v_base_qty<0 or v_base_gross<0 then raise exception 'Snapshot payroll % tidak konsisten.',v_emp.employee_id; end if;
    v_total_qty:=v_base_qty+v_emp.source_qty;v_total_gross:=v_base_gross+v_emp.source_gross;
    v_item_id:=coalesce(v_item.payroll_item_id,'COMM-SAB-'||p_period_id||'-'||v_emp.employee_id);
    select coalesce(sum(amount),0)::numeric(14,2) into v_paid from public.payroll_payments
    where payroll_item_id=v_item_id and tenant_id=public.app_current_tenant_id();
    v_status:=case when v_total_gross<=0 then 'BELUM ADA' when v_paid<=0 then 'BELUM DIBAYAR' when v_paid<v_total_gross then 'SEBAGIAN' else 'LUNAS' end;
    insert into public.payroll_items(payroll_item_id,period_id,employee_id,employee_name,division,qty,rate,gross_amount,paid_amount,remaining_amount,status,notes,created_at,updated_at,tenant_id)
    values(v_item_id,p_period_id,v_emp.employee_id,v_emp.name,'Sablon',v_total_qty,
      case when v_total_qty>0 then round(v_total_gross/v_total_qty,2) else 0 end,
      v_total_gross,v_paid,greatest(0,v_total_gross-v_paid),v_status,
      coalesce(v_item.notes,'Sinkronisasi manual + sumber komunitas yang belum diposting otomatis'),
      coalesce(v_item.created_at,now()),now(),public.app_current_tenant_id())
    on conflict(period_id,employee_id) do update set employee_name=excluded.employee_name,division=excluded.division,
      qty=excluded.qty,rate=excluded.rate,gross_amount=excluded.gross_amount,paid_amount=excluded.paid_amount,
      remaining_amount=excluded.remaining_amount,status=excluded.status,updated_at=now();
    insert into public.community_payroll_sync_snapshots(period_id,employee_id,division,synced_qty,synced_gross_amount,synced_at)
    values(p_period_id,v_emp.employee_id,'Sablon',v_emp.source_qty,v_emp.source_gross,now())
    on conflict(period_id,employee_id,division) do update set synced_qty=excluded.synced_qty,
      synced_gross_amount=excluded.synced_gross_amount,synced_at=now();
    v_count:=v_count+1;
  end loop;
  return v_count;
end;
$function$;

revoke all on function public.onpoint_post_piecework_payroll(text,text,uuid,text,text,text,numeric,numeric) from public,anon,authenticated;
revoke all on function public.trg_post_regular_piecework_payroll() from public,anon,authenticated;
revoke all on function public.trg_post_project_order_payroll() from public,anon,authenticated;
revoke all on function public.trg_post_community_piecework_payroll() from public,anon,authenticated;
