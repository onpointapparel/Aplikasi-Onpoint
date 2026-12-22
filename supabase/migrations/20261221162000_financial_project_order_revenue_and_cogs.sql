do $migration$
declare
  v_def text;
  v_old text;
  v_new text;
  v_project_block text := $block$
  for r in
    select o.*,coalesce(o.financial_revenue_date,(o.updated_at at time zone 'Asia/Jakarta')::date) as project_revenue_date
    from public.orders o
    where o.order_type='PROJECT' and o.status='Selesai / Lunas'
      and coalesce(o.financial_revenue_date,(o.updated_at at time zone 'Asia/Jakarta')::date) between p_start_date and p_end_date
      and coalesce(o.financial_revenue_amount,o.total_price,0)>0
      and not exists(select 1 from public.financial_journals j where j.source_type='project_order_revenue' and j.source_id=o.order_id and j.status<>'void')
    order by coalesce(o.financial_revenue_date,(o.updated_at at time zone 'Asia/Jakarta')::date),o.order_id
  loop
    select coalesce(sum(p.amount),0) into v_received from public.payments p
    where p.order_id=r.order_id and (coalesce(p.date,p.created_at) at time zone 'Asia/Jakarta')::date<=r.project_revenue_date;
    v_total:=coalesce(r.financial_revenue_amount,r.total_price,0);
    v_ar_part:=greatest(v_total-least(v_total,v_received),0);
    v_advance_part:=least(v_total,v_received);
    v_lines:=jsonb_build_array(
      jsonb_build_object('account_code','2300','debit',v_advance_part,'credit',0,'description','Pengakuan uang muka Project Order'),
      jsonb_build_object('account_code','1200','debit',v_ar_part,'credit',0,'description','Piutang Project Order'),
      jsonb_build_object('account_code','4100','debit',0,'credit',v_total,'description','Pendapatan Project Order')
    );
    perform public.financial_create_journal(r.project_revenue_date,'Pengakuan pendapatan Project Order '||r.order_id,'project_order_revenue',r.order_id,v_lines,'posted');
    v_created:=v_created+1;
  end loop;

  for r in
    select o.*,coalesce(o.financial_revenue_date,(o.updated_at at time zone 'Asia/Jakarta')::date) as project_revenue_date
    from public.orders o
    where o.order_type='PROJECT' and o.status='Selesai / Lunas'
      and coalesce(o.financial_revenue_date,(o.updated_at at time zone 'Asia/Jakarta')::date) between p_start_date and p_end_date
      and exists(select 1 from public.financial_journals j where j.source_type='project_order_revenue' and j.source_id=o.order_id and j.status='posted')
      and not exists(select 1 from public.financial_journals j where j.source_type='project_order_cogs' and j.source_id=o.order_id and j.status<>'void')
    order by coalesce(o.financial_revenue_date,(o.updated_at at time zone 'Asia/Jakarta')::date),o.order_id
  loop
    select count(*) into v_item_count
    from public.project_order_product_sizes z join public.project_order_products p on p.product_id=z.product_id
    where p.order_id=r.order_id;
    select count(*),coalesce(sum(fabric_cost),0),coalesce(sum(sewing_cost),0),
      coalesce(sum(print_cost+packing_cost),0),coalesce(sum(total_hpp),0)
    into v_snapshot_count,v_fabric,v_sew,v_other,v_hpp
    from public.project_order_hpp_snapshots
    where tenant_id=public.app_current_tenant_id() and order_id=r.order_id and hpp_complete=true;
    if v_item_count>0 and v_snapshot_count=v_item_count and v_hpp>0 and v_fabric+v_sew+v_other<=v_hpp+0.01 then
      v_lines:=jsonb_build_array(
        jsonb_build_object('account_code','5100','debit',v_fabric,'credit',0,'description','HPP bahan Project Order'),
        jsonb_build_object('account_code','5200','debit',v_sew,'credit',0,'description','HPP jahit Project Order'),
        jsonb_build_object('account_code','5300','debit',greatest(v_hpp-v_fabric-v_sew,0),'credit',0,'description','HPP aplikasi, kemasan dan biaya tambahan Project Order'),
        jsonb_build_object('account_code','1320','debit',0,'credit',v_hpp,'description','Pengurangan biaya dalam proses Project Order')
      );
      perform public.financial_create_journal(r.project_revenue_date,'HPP Project Order '||r.order_id,'project_order_cogs',r.order_id,v_lines,'posted');
      v_created:=v_created+1;
    else
      v_skipped_count:=v_skipped_count+1;
      if v_skipped_count<=50 then v_skipped:=v_skipped||jsonb_build_array(jsonb_build_object('source','project_order_cogs','id',r.order_id,'reason','Snapshot HPP Project Order belum lengkap atau jumlah baris ukuran tidak cocok; HPP belum diposting.')); end if;
    end if;
  end loop;

$block$;
begin
  v_def:=pg_get_functiondef('public.financial_sync_operational_transactions(date,date)'::regprocedure);
  v_old:='select p.*,o.total_price,o.financial_revenue_date';
  v_new:='select p.*,o.total_price,coalesce(o.financial_revenue_date,case when o.order_type=''PROJECT'' and o.status=''Selesai / Lunas'' then (o.updated_at at time zone ''Asia/Jakarta'')::date else null end) as financial_revenue_date';
  if position(v_old in v_def)=0 then raise exception 'Query pembayaran awal tidak ditemukan.'; end if;
  v_def:=replace(v_def,v_old,v_new);
  v_old:='o.financial_revenue_date is null';
  v_new:='coalesce(o.financial_revenue_date,case when o.order_type=''PROJECT'' and o.status=''Selesai / Lunas'' then (o.updated_at at time zone ''Asia/Jakarta'')::date else null end) is null';
  if position(v_old in v_def)=0 then raise exception 'Filter DP awal tidak ditemukan.'; end if;
  v_def:=replace(v_def,v_old,v_new);
  v_old:='<=o.financial_revenue_date';
  v_new:='<=coalesce(o.financial_revenue_date,case when o.order_type=''PROJECT'' and o.status=''Selesai / Lunas'' then (o.updated_at at time zone ''Asia/Jakarta'')::date else null end)';
  if position(v_old in v_def)=0 then raise exception 'Filter tanggal DP tidak ditemukan.'; end if;
  v_def:=replace(v_def,v_old,v_new);
  v_old:='select p.*,o.financial_revenue_date';
  v_new:='select p.*,coalesce(o.financial_revenue_date,case when o.order_type=''PROJECT'' and o.status=''Selesai / Lunas'' then (o.updated_at at time zone ''Asia/Jakarta'')::date else null end) as financial_revenue_date';
  if position(v_old in v_def)=0 then raise exception 'Query pembayaran setelah pengakuan tidak ditemukan.'; end if;
  v_def:=replace(v_def,v_old,v_new);
  v_old:='j.source_type=''order_revenue'' and j.source_id=r.order_id';
  v_new:='j.source_type in (''order_revenue'',''project_order_revenue'') and j.source_id=r.order_id';
  if position(v_old in v_def)=0 then raise exception 'Lookup pendapatan untuk pelunasan piutang tidak ditemukan.'; end if;
  v_def:=replace(v_def,v_old,v_new);
  v_old:='  return jsonb_build_object(';
  if position(v_old in v_def)=0 then raise exception 'Titik akhir fungsi sinkronisasi tidak ditemukan.'; end if;
  v_def:=replace(v_def,v_old,v_project_block||v_old);
  execute v_def;
end
$migration$;