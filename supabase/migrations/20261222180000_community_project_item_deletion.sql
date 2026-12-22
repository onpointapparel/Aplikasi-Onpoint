-- Safe cancellation and item removal for Community Orders.
-- Financial history is retained; this migration never deletes invoices or payments.

begin;

alter table public.community_projects
  add column if not exists deleted_at timestamptz;

alter table public.community_deposit_items
  add column if not exists deleted_at timestamptz,
  add column if not exists deleted_by uuid,
  add column if not exists delete_reason text;

create or replace function public.community_soft_delete_project(p_project_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = public, auth, pg_temp
as $function$
begin
  if public.community_current_role() is distinct from 'owner' then
    raise exception 'Hanya Owner yang dapat membatalkan proyek.' using errcode = '42501';
  end if;

  update public.community_projects
     set deleted_at = now(),
         updated_at = now(),
         updated_by = auth.uid()
   where project_id = p_project_id
     and tenant_id = public.app_current_tenant_id()
     and deleted_at is null;

  if not found then
    return jsonb_build_object('success', false, 'message', 'Proyek tidak ditemukan atau sudah dibatalkan.');
  end if;

  -- Deliberately retain deposits, invoices, payments, production batches,
  -- and their financial history. No automatic refund is created.
  return jsonb_build_object('success', true, 'financial_history_retained', true);
end;
$function$;

create or replace function public.community_soft_delete_deposit_item(
  p_deposit_item_id uuid,
  p_reason text
)
returns jsonb
language plpgsql
security definer
set search_path = public, auth, pg_temp
as $function$
declare
  v_deposit_id uuid;
begin
  if public.community_current_role() not in ('owner','cs') then
    raise exception 'Hanya Owner atau CS yang dapat menghapus item setoran.' using errcode = '42501';
  end if;

  if length(trim(coalesce(p_reason,''))) = 0 then
    raise exception 'Alasan penghapusan wajib diisi.';
  end if;

  select i.deposit_id
    into v_deposit_id
    from public.community_deposit_items i
    join public.community_deposits d on d.deposit_id = i.deposit_id
    join public.community_projects p on p.project_id = d.project_id
   where i.deposit_item_id = p_deposit_item_id
     and i.tenant_id = public.app_current_tenant_id()
     and d.tenant_id = public.app_current_tenant_id()
     and p.tenant_id = public.app_current_tenant_id()
     and i.deleted_at is null
   for update of i;

  if not found then
    return jsonb_build_object('success', false, 'message', 'Item tidak ditemukan atau sudah dihapus.');
  end if;

  if exists (
    select 1 from public.community_batch_allocations a
     where a.deposit_item_id = p_deposit_item_id
       and a.tenant_id = public.app_current_tenant_id()
  ) then
    raise exception 'Item sudah masuk batch produksi dan tidak dapat dihapus.';
  end if;

  if exists (
    select 1 from public.community_invoice_items ii
     where ii.deposit_item_id = p_deposit_item_id
       and ii.tenant_id = public.app_current_tenant_id()
  ) then
    raise exception 'Item sudah masuk invoice. Batalkan atau koreksi invoice melalui prosedur keuangan agar pembayaran tidak hilang.';
  end if;

  update public.community_deposit_items
     set deleted_at = now(),
         deleted_by = auth.uid(),
         delete_reason = trim(p_reason),
         updated_at = now()
   where deposit_item_id = p_deposit_item_id
     and tenant_id = public.app_current_tenant_id()
     and deleted_at is null;

  if not found then
    return jsonb_build_object('success', false, 'message', 'Item tidak ditemukan atau sudah dihapus.');
  end if;

  return jsonb_build_object('success', true, 'deposit_id', v_deposit_id, 'financial_history_retained', true);
end;
$function$;

revoke all on function public.community_soft_delete_project(uuid) from public, anon;
grant execute on function public.community_soft_delete_project(uuid) to authenticated;

revoke all on function public.community_soft_delete_deposit_item(uuid,text) from public, anon;
grant execute on function public.community_soft_delete_deposit_item(uuid,text) to authenticated;

commit;
