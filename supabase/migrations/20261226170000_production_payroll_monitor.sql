-- Read-only payroll summary for the production workspace.
-- The RPC is tenant-scoped and does not expose payment write operations.
create or replace function public.production_get_payroll_overview()
returns jsonb
language plpgsql
stable
security definer
set search_path = public, auth, pg_temp
as $function$
declare
    v_tenant_id uuid;
    v_role text;
    v_result jsonb;
begin
    v_tenant_id := public.app_current_tenant_id();
    v_role := lower(coalesce(public.onpoint_piecework_current_role(), ''));

    if auth.uid() is null
       or v_tenant_id is null
       or v_role not in ('owner', 'produksi') then
        raise exception 'Akses rekap pembayaran produksi ditolak.'
            using errcode = '42501';
    end if;

    with payment_by_item as (
        select pp.tenant_id, pp.payroll_item_id, sum(pp.amount)::numeric(14,2) as paid_amount
        from public.payroll_payments pp
        where pp.tenant_id = v_tenant_id
        group by pp.tenant_id, pp.payroll_item_id
    ),
    employee_period_totals as (
        select
            pi.period_id,
            p.period_name,
            p.start_date,
            p.end_date,
            p.status as period_status,
            pi.employee_id,
            pi.employee_name,
            pi.division,
            sum(coalesce(pi.qty, 0))::numeric(14,2) as qty,
            sum(coalesce(pi.gross_amount, 0))::numeric(14,2) as gross_amount,
            sum(coalesce(pay.paid_amount, 0))::numeric(14,2) as paid_amount
        from public.payroll_items pi
        join public.payroll_periods p
          on p.period_id = pi.period_id
         and p.tenant_id = pi.tenant_id
        left join payment_by_item pay
          on pay.tenant_id = pi.tenant_id
         and pay.payroll_item_id = pi.payroll_item_id
        where pi.tenant_id = v_tenant_id
        group by pi.period_id, p.period_name, p.start_date, p.end_date, p.status,
                 pi.employee_id, pi.employee_name, pi.division
    )
    select jsonb_build_object(
        'periods',
        coalesce((
            select jsonb_agg(
                jsonb_build_object(
                    'period_id', p.period_id,
                    'period_name', p.period_name,
                    'start_date', p.start_date,
                    'end_date', p.end_date,
                    'status', p.status
                ) order by p.start_date desc, p.created_at desc
            )
            from public.payroll_periods p
            where p.tenant_id = v_tenant_id
        ), '[]'::jsonb),
        'rows',
        coalesce((
            select jsonb_agg(
                jsonb_build_object(
                    'period_id', t.period_id,
                    'period_name', t.period_name,
                    'period_start_date', t.start_date,
                    'period_end_date', t.end_date,
                    'period_status', t.period_status,
                    'employee_id', t.employee_id,
                    'employee_name', t.employee_name,
                    'division', t.division,
                    'qty', t.qty,
                    'gross_amount', t.gross_amount,
                    'paid_amount', t.paid_amount,
                    'remaining_amount', greatest(0, t.gross_amount - t.paid_amount),
                    'status', case
                        when t.gross_amount <= 0 then 'BELUM ADA'
                        when t.paid_amount <= 0 then 'BELUM DIBAYAR'
                        when t.paid_amount < t.gross_amount then 'SEBAGIAN'
                        else 'LUNAS'
                    end
                ) order by t.start_date desc, t.division, t.employee_name
            )
            from employee_period_totals t
        ), '[]'::jsonb)
    )
    into v_result;

    return v_result;
end;
$function$;

revoke all on function public.production_get_payroll_overview() from public, anon;
grant execute on function public.production_get_payroll_overview() to authenticated;
comment on function public.production_get_payroll_overview() is
'Read-only, tenant-scoped payroll totals for Owner and Produksi. Payment recording remains in Owner Management.';
