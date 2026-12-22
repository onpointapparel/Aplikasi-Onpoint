create or replace function public.financial_capture_project_revenue_date()
returns trigger
language plpgsql
set search_path to 'public','pg_temp'
as $function$
begin
  if upper(coalesce(new.order_type,''))='PROJECT'
     and new.status='Selesai / Lunas'
     and new.financial_revenue_date is null then
    new.financial_revenue_date :=
      (coalesce(new.updated_at,new.created_at,now()) at time zone 'Asia/Jakarta')::date;
  end if;
  return new;
end
$function$;

drop trigger if exists financial_capture_project_revenue_date on public.orders;
create trigger financial_capture_project_revenue_date
before insert or update of status,financial_revenue_date,updated_at
on public.orders
for each row execute function public.financial_capture_project_revenue_date();

revoke all on function public.financial_capture_project_revenue_date() from public,anon,authenticated;