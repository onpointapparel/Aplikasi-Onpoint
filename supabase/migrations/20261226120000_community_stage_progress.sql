-- Additive, tenant-scoped production stage tracking for Community Orders.
-- Existing batch assignments and payroll completion RPCs remain unchanged.

create table if not exists public.community_production_stage_progress (
  progress_id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null default public.app_current_tenant_id(),
  project_id uuid not null references public.community_projects(project_id) on delete restrict,
  batch_id uuid not null references public.community_production_batches(batch_id) on delete restrict,
  allocation_id uuid not null references public.community_batch_allocations(allocation_id) on delete restrict,
  stage text not null check (stage in ('POTONG','JAHIT','APLIKASI','QC','PACKING')),
  target_qty integer not null check (target_qty >= 0),
  completed_qty integer not null default 0 check (completed_qty >= 0),
  defect_qty integer not null default 0 check (defect_qty >= 0),
  status text not null default 'BELUM' check (status in ('BELUM','PROSES','SELESAI')),
  note text,
  created_by uuid default auth.uid(),
  updated_by uuid default auth.uid(),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint community_stage_progress_allocation_stage_uq unique (tenant_id, allocation_id, stage),
  constraint community_stage_progress_qty_ck check (completed_qty + defect_qty <= target_qty)
);

create index if not exists community_stage_progress_project_idx
  on public.community_production_stage_progress (tenant_id, project_id, batch_id);

create or replace function public.community_validate_stage_progress_tenant()
returns trigger
language plpgsql
security invoker
set search_path = public, pg_temp
as $$
declare
  v_project_id uuid;
  v_batch_tenant uuid;
  v_project_tenant uuid;
begin
  select b.project_id, b.tenant_id
    into v_project_id, v_batch_tenant
  from public.community_batch_allocations a
  join public.community_production_batches b on b.batch_id = a.batch_id
  where a.allocation_id = new.allocation_id
    and a.batch_id = new.batch_id
    and a.tenant_id = new.tenant_id;

  if not found or v_batch_tenant is distinct from new.tenant_id
     or v_project_id is distinct from new.project_id then
    raise exception 'Alokasi produksi tidak cocok dengan proyek atau tenant.';
  end if;

  select tenant_id into v_project_tenant
  from public.community_projects
  where project_id = new.project_id;

  if v_project_tenant is distinct from new.tenant_id then
    raise exception 'Tenant proyek tidak cocok.';
  end if;

  new.updated_at := now();
  return new;
end;
$$;

drop trigger if exists community_validate_stage_progress_tenant_trg
  on public.community_production_stage_progress;
create trigger community_validate_stage_progress_tenant_trg
before insert or update on public.community_production_stage_progress
for each row execute function public.community_validate_stage_progress_tenant();

alter table public.community_production_stage_progress enable row level security;
drop policy if exists community_stage_progress_tenant_select on public.community_production_stage_progress;
create policy community_stage_progress_tenant_select
  on public.community_production_stage_progress
  for select to authenticated
  using (
    tenant_id = public.app_current_tenant_id()
    and public.community_current_role() in ('owner','cs','produksi')
  );
grant select on public.community_production_stage_progress to authenticated;

-- Writes are deliberately RPC-only. This avoids clients changing tenant, target,
-- status, or historical quantities directly.
revoke insert, update, delete on public.community_production_stage_progress from anon, authenticated;

create or replace function public.community_report_stage_progress(
  p_allocation_id uuid,
  p_stage text,
  p_good_qty integer,
  p_defect_qty integer default 0,
  p_note text default null
)
returns uuid
language plpgsql
security definer
set search_path = public, auth, pg_temp
as $$
declare
  v_tenant_id uuid := public.app_current_tenant_id();
  v_role text := public.community_current_role();
  v_project_id uuid;
  v_batch_id uuid;
  v_allocation_qty integer;
  v_target_qty integer;
  v_prior_stage text;
  v_prior_qty integer;
  v_progress_id uuid;
  v_progress_target integer;
  v_done integer;
  v_defects integer;
begin
  if v_tenant_id is null then raise exception 'Tenant aktif tidak ditemukan.'; end if;
  if v_role not in ('owner','produksi') then
    raise exception 'Hanya Owner/Produksi yang dapat mencatat progres produksi.';
  end if;
  if p_stage is null or p_stage not in ('POTONG','JAHIT','APLIKASI','QC','PACKING')
     or p_good_qty is null or p_defect_qty is null
     or p_good_qty < 0 or p_defect_qty < 0
     or p_good_qty + p_defect_qty <= 0 then
    raise exception 'Tahap atau jumlah hasil produksi tidak valid.';
  end if;

  select b.project_id, b.batch_id, a.quantity
    into v_project_id, v_batch_id, v_allocation_qty
  from public.community_batch_allocations a
  join public.community_production_batches b
    on b.batch_id = a.batch_id and b.tenant_id = v_tenant_id
  where a.allocation_id = p_allocation_id
    and a.tenant_id = v_tenant_id
    and b.status <> 'CANCELLED'
  for update of a;

  if not found then raise exception 'Alokasi batch tidak ditemukan atau dibatalkan.'; end if;

  v_target_qty := v_allocation_qty;
  v_prior_stage := case p_stage
    when 'JAHIT' then 'POTONG'
    when 'APLIKASI' then 'JAHIT'
    when 'QC' then 'APLIKASI'
    when 'PACKING' then 'QC'
    else null
  end;

  if v_prior_stage is not null then
    select completed_qty into v_prior_qty
    from public.community_production_stage_progress
    where tenant_id = v_tenant_id
      and allocation_id = p_allocation_id
      and stage = v_prior_stage;
    v_target_qty := coalesce(v_prior_qty, 0);
  end if;

  if v_target_qty <= 0 then
    raise exception 'Tahap sebelumnya belum menghasilkan barang baik. Selesaikan tahap sebelumnya terlebih dahulu.';
  end if;

  insert into public.community_production_stage_progress
    (tenant_id, project_id, batch_id, allocation_id, stage, target_qty)
  values
    (v_tenant_id, v_project_id, v_batch_id, p_allocation_id, p_stage, v_target_qty)
  on conflict (tenant_id, allocation_id, stage) do update
  set target_qty = greatest(public.community_production_stage_progress.target_qty, excluded.target_qty);

  select progress_id, target_qty, completed_qty, defect_qty
    into v_progress_id, v_progress_target, v_done, v_defects
  from public.community_production_stage_progress
  where tenant_id = v_tenant_id
    and allocation_id = p_allocation_id
    and stage = p_stage
  for update;

  if v_done + v_defects + p_good_qty + p_defect_qty > v_progress_target then
    raise exception 'Jumlah hasil melebihi target tahap (% pcs).', v_progress_target;
  end if;

  update public.community_production_stage_progress
  set completed_qty = completed_qty + p_good_qty,
      defect_qty = defect_qty + p_defect_qty,
      status = case
        when completed_qty + defect_qty + p_good_qty + p_defect_qty >= target_qty then 'SELESAI'
        when completed_qty + defect_qty + p_good_qty + p_defect_qty > 0 then 'PROSES'
        else 'BELUM'
      end,
      note = coalesce(nullif(trim(p_note),''), note),
      updated_by = auth.uid(),
      updated_at = now()
  where progress_id = v_progress_id;

  return v_progress_id;
end;
$$;

revoke all on function public.community_report_stage_progress(uuid,text,integer,integer,text) from public, anon;
grant execute on function public.community_report_stage_progress(uuid,text,integer,integer,text) to authenticated;

comment on table public.community_production_stage_progress is
  'Tenant-scoped production progress per community batch allocation and stage. Separate from payroll completion records.';
