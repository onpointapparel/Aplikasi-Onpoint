-- Tenant isolation for the existing ONPOINT operational tables used by the web app.
begin;

do $block$
declare t text;
begin
  foreach t in array array['order_items','expenses','stock','defects','notifications','settings'] loop
    execute format('alter table public.%I enable row level security',t);
    execute format('drop trigger if exists trg_enforce_tenant_id on public.%I',t);
    execute format('create trigger trg_enforce_tenant_id before insert or update on public.%I for each row execute function public.enforce_row_tenant_id()',t);
    execute format('drop policy if exists %I on public.%I',t||'_tenant_isolation',t);
    execute format('create policy %I on public.%I as restrictive for all to authenticated using (tenant_id=public.app_current_tenant_id()) with check (tenant_id=public.app_current_tenant_id())',t||'_tenant_isolation',t);
  end loop;
end $block$;

create or replace function public.onpoint_assert_core_order_tenant()
returns trigger language plpgsql security invoker
set search_path=public,pg_temp as $$
declare v_tenant uuid;
begin
  if tg_table_name='order_items' then
    select tenant_id into v_tenant from public.orders where order_id=new.order_id;
  elsif tg_table_name='payments' then
    select tenant_id into v_tenant from public.orders where order_id=new.order_id;
  end if;
  if v_tenant is null or v_tenant is distinct from new.tenant_id then
    raise exception 'Order tidak ditemukan atau berasal dari tenant lain.';
  end if;
  return new;
end $$;

drop trigger if exists trg_order_items_tenant_relation on public.order_items;
create trigger trg_order_items_tenant_relation before insert or update on public.order_items
for each row execute function public.onpoint_assert_core_order_tenant();
drop trigger if exists trg_payments_tenant_relation on public.payments;
create trigger trg_payments_tenant_relation before insert or update on public.payments
for each row execute function public.onpoint_assert_core_order_tenant();

commit;
