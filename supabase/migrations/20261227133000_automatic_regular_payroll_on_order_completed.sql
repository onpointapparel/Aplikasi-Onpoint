create table if not exists public.order_completion_automation_keys (
  tenant_id uuid not null,
  order_id text not null,
  period_id text not null,
  created_at timestamptz not null default now(),
  primary key (tenant_id, order_id, period_id)
);

alter table public.order_completion_automation_keys enable row level security;
revoke all on public.order_completion_automation_keys from anon, authenticated;

create or replace function public.owner_update_order_status_with_payroll(
  p_order_id text,
  p_new_status text
) returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_tenant uuid := public.app_current_tenant_id();
  v_role text := public.onpoint_piecework_current_role();
  v_order public.orders%rowtype;
  v_period public.payroll_periods%rowtype;
  v_completed_at timestamptz := (date_trunc('day', now() at time zone 'Asia/Jakarta') + interval '12 hours') at time zone 'Asia/Jakarta';
  v_claimed boolean := false;
  v_jahit_count integer := 0;
  v_sablon_count integer := 0;
  v_request_jahit uuid;
  v_request_sablon uuid;
  v_existing_jahit integer := 0;
  v_existing_sablon integer := 0;
begin
  if auth.uid() is null or v_tenant is null then
    raise exception 'Sesi login atau tenant tidak valid.' using errcode = '42501';
  end if;
  if v_role not in ('owner','produksi') then
    raise exception 'Hanya Owner/Produksi yang dapat mengubah status produksi.' using errcode = '42501';
  end if;
  if p_order_id is null or btrim(p_order_id) = '' or p_new_status is null or btrim(p_new_status) = '' then
    raise exception 'Nomor order dan status wajib diisi.';
  end if;

  select * into v_order
  from public.orders
  where order_id = p_order_id and tenant_id = v_tenant
  for update;
  if not found then raise exception 'Order tidak ditemukan pada tenant aktif.'; end if;
  if upper(coalesce(v_order.order_type,'REGULAR')) <> 'REGULAR' then
    raise exception 'Order Project/Komunitas menggunakan alur penyelesaian khusus.';
  end if;

  if p_new_status = 'Selesai / Lunas' then
    select * into v_period
    from public.payroll_periods
    where tenant_id = v_tenant
      and upper(status) = 'OPEN'
      and (now() at time zone 'Asia/Jakarta')::date between start_date and end_date
    order by start_date desc
    limit 1;
    if not found then
      raise exception 'Tidak ada periode Payroll terbuka untuk tanggal hari ini. Buat atau buka periode Payroll terlebih dahulu.';
    end if;

    insert into public.order_completion_automation_keys(tenant_id,order_id,period_id)
    values(v_tenant,p_order_id,v_period.period_id)
    on conflict do nothing
    returning true into v_claimed;

    if coalesce(v_claimed,false) then
      if coalesce(v_order.total_qty,0) < 1 then raise exception 'Total qty order tidak valid.'; end if;
      if coalesce(v_order.sablon,'') not in ('Sablon DTF','Sablon Plastisol','Jersey','Bordir') then
        raise exception 'Jenis aplikasi order belum valid untuk perhitungan upah.';
      end if;

      select count(*) into v_existing_jahit
      from public.production_piecework_completions
      where tenant_id=v_tenant and order_id=p_order_id and period_id=v_period.period_id and division='Jahit';
      if v_existing_jahit=0 then
        v_request_jahit := gen_random_uuid();
        v_jahit_count := public.record_regular_piecework_completion_roster(
          p_order_id, null, v_order.sablon, v_order.total_qty, v_period.period_id,
          v_completed_at, v_request_jahit,
          'Otomatis saat status order diubah menjadi Selesai / Lunas'
        );
      end if;

      if v_order.sablon = 'Sablon Plastisol' then
        select count(*) into v_existing_sablon
        from public.production_piecework_completions
        where tenant_id=v_tenant and order_id=p_order_id and period_id=v_period.period_id and division='Sablon';
        if v_existing_sablon=0 then
          v_request_sablon := gen_random_uuid();
          v_sablon_count := public.record_regular_sablon_completion_roster(
            p_order_id, p_order_id, v_order.total_qty, v_period.period_id,
            v_completed_at, v_request_sablon,
            'Otomatis saat status order diubah menjadi Selesai / Lunas'
          );
        end if;
      end if;
    end if;
  end if;

  update public.orders
  set status = p_new_status, updated_at = now()
  where order_id = p_order_id and tenant_id = v_tenant;

  return jsonb_build_object(
    'ok',true,'order_id',p_order_id,'status',p_new_status,
    'payroll_created',coalesce(v_claimed,false),
    'jahit_workers',v_jahit_count,'sablon_workers',v_sablon_count,
    'legacy_jahit_skipped',v_existing_jahit>0,'legacy_sablon_skipped',v_existing_sablon>0
  );
end;
$$;

revoke all on function public.owner_update_order_status_with_payroll(text,text) from public, anon;
grant execute on function public.owner_update_order_status_with_payroll(text,text) to authenticated;
