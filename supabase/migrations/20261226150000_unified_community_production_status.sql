-- Add a simple order-level production status to Community Orders.
-- Existing deposits, batches, worker assignments, detailed stage tracking and payroll are preserved.

alter table public.community_projects
  add column if not exists production_status text not null default 'Antrian';

alter table public.community_projects
  drop constraint if exists community_projects_production_status_check;

alter table public.community_projects
  add constraint community_projects_production_status_check
  check (production_status in (
    'Antrian',
    'Potong Kain',
    'Sablon / Bordir',
    'Proses Jahit',
    'QC & Packing',
    'Selesai / Lunas'
  ));

create or replace function public.community_update_production_status(
  p_project_id uuid,
  p_status text
)
returns void
language plpgsql
security definer
set search_path = public, auth, pg_temp
as $$
declare
  v_tenant_id uuid := public.app_current_tenant_id();
  v_role text := public.community_current_role();
  v_rows integer;
begin
  if v_tenant_id is null then
    raise exception 'Tenant aktif tidak ditemukan.';
  end if;
  if v_role not in ('owner','produksi') then
    raise exception 'Hanya Owner/Produksi yang dapat mengubah status produksi.';
  end if;
  if p_status is null or p_status not in (
    'Antrian',
    'Potong Kain',
    'Sablon / Bordir',
    'Proses Jahit',
    'QC & Packing',
    'Selesai / Lunas'
  ) then
    raise exception 'Status produksi tidak valid.';
  end if;

  update public.community_projects
  set production_status = p_status,
      updated_by = auth.uid(),
      updated_at = now()
  where project_id = p_project_id
    and tenant_id = v_tenant_id
    and deleted_at is null
    and status <> 'CLOSED';

  get diagnostics v_rows = row_count;
  if v_rows <> 1 then
    raise exception 'Order Komunitas tidak ditemukan, sudah ditutup, atau bukan milik tenant aktif.';
  end if;
end;
$$;

revoke all on function public.community_update_production_status(uuid,text) from public, anon;
grant execute on function public.community_update_production_status(uuid,text) to authenticated;

comment on column public.community_projects.production_status is
  'Simplified order-level production status used in the unified production queue.';
