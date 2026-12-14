-- ONPOINT: one shared tariff master for HPP and production payroll.
-- Sewing is differentiated by material only. Sablon rates are differentiated
-- by application type, never by order workflow (regular/community/project).
-- Existing completion/assignment snapshots are intentionally not rewritten.

begin;

alter table public.hpp_cost_rules
  add column if not exists material_group text;

alter table public.hpp_cost_rules
  add column if not exists cost_label text;

alter table public.hpp_cost_rules
  drop constraint if exists hpp_cost_rules_cost_component_check;

alter table public.hpp_cost_rules
  add constraint hpp_cost_rules_cost_component_check
  check (cost_component in ('potong','jahit','aplikasi','packing','bahan_tambahan','overhead','finishing','aksesoris'));

alter table public.hpp_cost_rules
  drop constraint if exists hpp_cost_rules_rate_basis_check;

alter table public.hpp_cost_rules
  add constraint hpp_cost_rules_rate_basis_check
  check (rate_basis in ('per_piece','per_kg','per_order'));

alter table public.project_order_sewing_components
  add column if not exists material_group_snapshot text;

alter table public.production_piecework_completions
  add column if not exists material_group text;

do $$
begin
  if not exists (
    select 1 from pg_constraint
    where conrelid='public.production_piecework_completions'::regclass
      and conname='production_piecework_completions_material_group_check'
  ) then
    alter table public.production_piecework_completions
      add constraint production_piecework_completions_material_group_check
      check (material_group is null or material_group in ('cotton','poliester','jersey'));
  end if;
end;
$$;

create or replace function public.onpoint_normalize_material_group(p_material text)
returns text
language sql
immutable
parallel safe
set search_path = public, pg_temp
as $$
  select case
    when lower(coalesce(p_material, '')) ~ '(polyester|poliester|(^|[^a-z])pe([^a-z]|$))'
      then 'poliester'
    when lower(coalesce(p_material, '')) ~ '(jersey|dry[[:space:]-]*fit|drifit)'
      then 'jersey'
    when lower(coalesce(p_material, '')) ~ '(cotton|katun|combed|carded)'
      then 'cotton'
    else null
  end;
$$;

-- The existing global Jahit Rp4.000 rule becomes the Cotton master rule.
-- Polyester and Jersey are inserted only when no active canonical rule exists.
update public.hpp_cost_rules
set material_group = 'cotton',
    application_type = null,
    category = null,
    size = null,
    sleeve = null,
    rate_basis = 'per_piece',
    rate_amount = 4000,
    updated_at = now()
where cost_component = 'jahit'
  and material_group is null
  and application_type is null
  and category is null
  and size is null
  and sleeve is null
  and active = true;

insert into public.hpp_cost_rules
  (product_group, application_type, cost_component, material_group,
   category, size, sleeve, rate_basis, rate_amount, active, notes, updated_at)
select 'Kaos', null, 'jahit', seed.material_group,
       null, null, null, 'per_piece', seed.rate_amount, true,
       'Tarif jahit bersama ONPOINT berdasarkan bahan.', now()
from (values ('cotton'::text, 4000::numeric),
             ('poliester'::text, 4000::numeric),
             ('jersey'::text, 7000::numeric)) as seed(material_group, rate_amount)
where not exists (
  select 1
  from public.hpp_cost_rules r
  where r.product_group = 'Kaos'
    and r.cost_component = 'jahit'
    and r.material_group = seed.material_group
    and r.application_type is null
    and r.category is null
    and r.size is null
    and r.sleeve is null
    and r.active = true
);

-- Enforce the requested fixed sewing rates even if older material-specific
-- entries already existed with different values.
update public.hpp_cost_rules r
set rate_amount = seed.rate_amount,
    rate_basis = 'per_piece',
    active = true,
    updated_at = now()
from (values ('cotton'::text, 4000::numeric),
             ('poliester'::text, 4000::numeric),
             ('jersey'::text, 7000::numeric)) as seed(material_group, rate_amount)
where r.product_group = 'Kaos'
  and r.cost_component = 'jahit'
  and r.material_group = seed.material_group
  and r.application_type is null
  and r.category is null
  and r.size is null
  and r.sleeve is null;

-- Keep one active canonical row per material; retain historical rows but
-- deactivate duplicate or workflow/size-specific sewing tariffs.
with ranked as (
  select r.cost_rule_id,
         row_number() over (
           partition by r.material_group
           order by r.created_at asc, r.cost_rule_id
         ) as row_number
  from public.hpp_cost_rules r
  where r.product_group = 'Kaos'
    and r.cost_component = 'jahit'
    and r.material_group in ('cotton','poliester','jersey')
    and r.application_type is null
    and r.category is null
    and r.size is null
    and r.sleeve is null
    and r.rate_basis = 'per_piece'
    and r.active = true
)
update public.hpp_cost_rules r
set active = false,
    updated_at = now(),
    notes = concat_ws(' · ', nullif(r.notes,''), 'Tarif duplikat dinonaktifkan oleh master tarif bersama ONPOINT')
where r.cost_rule_id in (select cost_rule_id from ranked where row_number > 1);

update public.hpp_cost_rules r
set active = false,
    updated_at = now(),
    notes = concat_ws(' · ', nullif(r.notes,''), 'Tarif jahit lama dinonaktifkan; gunakan tarif berdasarkan bahan')
where r.cost_component = 'jahit'
  and r.active = true
  and not (
    r.product_group = 'Kaos'
    and r.material_group in ('cotton','poliester','jersey')
    and r.application_type is null
    and r.category is null
    and r.size is null
    and r.sleeve is null
    and r.rate_basis = 'per_piece'
  );

-- Potong is included in the shared Jahit tariff and must never be counted twice.
update public.hpp_cost_rules
set active = false,
    updated_at = now(),
    notes = concat_ws(' · ', nullif(notes,''), 'Potong sudah termasuk dalam tarif Jahit ONPOINT')
where cost_component = 'potong' and active = true;

-- Additional HPP materials have their own name and calculation basis.
-- Migrate any older packing rows into the generic additional-material component.
update public.hpp_cost_rules
set cost_component='bahan_tambahan',
    cost_label=coalesce(nullif(trim(cost_label),''),'Kemasan tambahan'),
    application_type=null, material_group=null,
    category=null, size=null, sleeve=null,
    rate_basis=case when rate_basis='per_order' then 'per_order' else 'per_piece' end,
    updated_at=now()
where cost_component='packing';

-- Seed the two confirmed ONPOINT packaging costs. These remain editable by Owner.
update public.hpp_cost_rules
set product_group='Kaos', cost_component='bahan_tambahan',
    cost_label='Plastik Packing', application_type=null, material_group=null,
    category=null, size=null, sleeve=null, rate_basis='per_piece',
    rate_amount=220, active=true, updated_at=now(),
    notes='Plastik packing satuan; dibebankan Rp220 untuk setiap pcs.'
where cost_component='bahan_tambahan' and cost_label='Plastik Packing';

update public.hpp_cost_rules
set product_group='Kaos', cost_component='bahan_tambahan',
    cost_label='Plastik Kresek', application_type=null, material_group=null,
    category=null, size=null, sleeve=null, rate_basis='per_order',
    rate_amount=400, active=true, updated_at=now(),
    notes='Plastik kantong kresek; dibebankan satu kali untuk setiap order.'
where cost_component='bahan_tambahan' and cost_label='Plastik Kresek';

insert into public.hpp_cost_rules
  (product_group, application_type, cost_component, cost_label, material_group,
   category, size, sleeve, rate_basis, rate_amount, active, notes, updated_at)
select 'Kaos', null, 'bahan_tambahan', seed.cost_label, null,
       null, null, null, seed.rate_basis, seed.rate_amount, true,
       seed.notes, now()
from (values
  ('Plastik Packing'::text, 'per_piece'::text, 220::numeric,
   'Plastik packing satuan; dibebankan Rp220 untuk setiap pcs.'::text),
  ('Plastik Kresek'::text, 'per_order'::text, 400::numeric,
   'Plastik kantong kresek; dibebankan satu kali untuk setiap order.'::text)
) as seed(cost_label, rate_basis, rate_amount, notes)
where not exists (
  select 1 from public.hpp_cost_rules r
  where r.product_group='Kaos' and r.cost_component='bahan_tambahan'
    and r.cost_label=seed.cost_label
    and r.application_type is null and r.material_group is null
    and r.category is null and r.size is null and r.sleeve is null
    and r.active=true
);

-- Preserve one active canonical row per additional material name.
with ranked as (
  select r.cost_rule_id,
         row_number() over (
           partition by r.product_group, r.cost_label, r.rate_basis
           order by r.created_at, r.cost_rule_id
         ) as rn
  from public.hpp_cost_rules r
  where r.product_group='Kaos'
    and r.cost_component='bahan_tambahan'
    and r.cost_label in ('Plastik Packing','Plastik Kresek')
    and r.active=true
    and r.application_type is null and r.material_group is null
    and r.category is null and r.size is null and r.sleeve is null
)
update public.hpp_cost_rules r
set active=false, updated_at=now(),
    notes=concat_ws(' · ',nullif(r.notes,''),'Duplikat bahan tambahan dinonaktifkan')
where r.cost_rule_id in (select cost_rule_id from ranked where rn>1);

-- The confirmed Plastisol worker rate is one shared Rp4.000/pcs rule.
update public.hpp_cost_rules
set product_group='Kaos', material_group=null, category=null, size=null,
    sleeve=null, rate_basis='per_piece', rate_amount=4000, active=true,
    updated_at=now(), notes='Upah sablon Plastisol ONPOINT; berlaku sama untuk semua jenis order.'
where cost_component='aplikasi' and application_type='Sablon Plastisol'
  and category is null and size is null and sleeve is null;

insert into public.hpp_cost_rules
  (product_group, application_type, cost_component, material_group,
   category, size, sleeve, rate_basis, rate_amount, active, notes, updated_at)
select 'Kaos','Sablon Plastisol','aplikasi',null,null,null,null,
       'per_piece',4000,true,
       'Upah sablon Plastisol ONPOINT; berlaku sama untuk semua jenis order.',now()
where not exists (
  select 1 from public.hpp_cost_rules r
  where r.product_group='Kaos' and r.cost_component='aplikasi'
    and r.application_type='Sablon Plastisol'
    and r.material_group is null and r.category is null
    and r.size is null and r.sleeve is null and r.active=true
);

create index if not exists idx_hpp_cost_rules_shared_material_rate
  on public.hpp_cost_rules (product_group, cost_component, material_group, application_type)
  where active = true and rate_basis = 'per_piece';

create index if not exists idx_hpp_cost_rules_packaging_basis
  on public.hpp_cost_rules (product_group, cost_label, rate_basis)
  where active = true and cost_component = 'packing';

revoke all on function public.onpoint_normalize_material_group(text)
  from public, anon, authenticated;

create or replace function public.onpoint_get_shared_production_rate(
  p_division text,
  p_material text,
  p_application_type text
)
returns table (
  cost_rule_id uuid,
  rate_amount numeric,
  material_group text
)
language plpgsql
stable
security definer
set search_path = public, pg_temp
as $$
declare
  v_material_group text;
  v_division text := lower(trim(coalesce(p_division, '')));
begin
  if v_division = 'jahit' then
    v_material_group := public.onpoint_normalize_material_group(p_material);

    if v_material_group is null then
      raise exception 'Bahan tidak dikenali untuk menghitung tarif jahit. Pilih Cotton, Poliester, atau Jersey.';
    end if;

    return query
    select r.cost_rule_id, r.rate_amount, r.material_group
    from public.hpp_cost_rules r
    where r.product_group = 'Kaos'
      and r.cost_component = 'jahit'
      and r.material_group = v_material_group
      and r.application_type is null
      and r.category is null
      and r.size is null
      and r.sleeve is null
      and r.rate_basis = 'per_piece'
      and r.active = true
    order by r.updated_at desc, r.created_at desc
    limit 1;

    if not found then
      raise exception 'Tarif jahit untuk bahan % belum diatur di HPP.', v_material_group;
    end if;
    return;
  elsif v_division = 'sablon' then
    if p_application_type is distinct from 'Sablon Plastisol' then
      raise exception 'Upah sablon hanya berlaku untuk Sablon Plastisol. DTF dan Jersey tidak memiliki upah sablon.';
    end if;

    return query
    select r.cost_rule_id, r.rate_amount, r.material_group
    from public.hpp_cost_rules r
    where r.product_group = 'Kaos'
      and r.cost_component = 'aplikasi'
      and r.material_group is null
      and r.application_type = p_application_type
      and r.category is null
      and r.size is null
      and r.sleeve is null
      and r.rate_basis = 'per_piece'
      and r.active = true
    order by r.updated_at desc, r.created_at desc
    limit 1;

    if not found then
      raise exception 'Tarif % belum diatur di HPP.', p_application_type;
    end if;
    return;
  else
    raise exception 'Divisi upah tidak valid: %.', p_division;
  end if;
end;
$$;

revoke all on function public.onpoint_get_shared_production_rate(text, text, text)
  from public, anon, authenticated;

-- Owner/CS may see the actual tariff in controlled screens.
create or replace view public.v_onpoint_shared_production_rates as
select r.cost_rule_id, r.product_group, r.cost_component,
       r.material_group, r.application_type, r.rate_amount, r.active, r.updated_at
from public.hpp_cost_rules r
where r.active = true
  and r.rate_basis = 'per_piece'
  and r.cost_component in ('jahit', 'aplikasi')
  and coalesce(
    public.onpoint_piecework_current_role(),
    public.onpoint_project_current_role(),
    public.community_current_role()
  ) in ('owner', 'cs');

-- Production can check that a rate exists, but cannot read its amount.
create or replace view public.v_production_shared_rate_options as
select r.cost_rule_id, r.product_group, r.cost_component,
       r.material_group, r.application_type, r.active
from public.hpp_cost_rules r
where r.active = true
  and r.rate_basis = 'per_piece'
  and r.cost_component in ('jahit', 'aplikasi')
  and coalesce(
    public.onpoint_piecework_current_role(),
    public.onpoint_project_current_role(),
    public.community_current_role()
  ) in ('owner', 'cs', 'produksi');

grant select on public.v_onpoint_shared_production_rates to authenticated;
grant select on public.v_production_shared_rate_options to authenticated;

-- Regular workflow: material comes from orders.kain; the workflow name does not
-- participate in tariff selection.
create or replace function public.validate_production_piecework_completion()
returns trigger
language plpgsql
security definer
set search_path = public, auth, pg_temp
as $$
declare
  v_rate numeric(14,2);
  v_material text;
  v_material_group text;
  v_employee_division text;
  v_period_status text;
  v_start date;
  v_end date;
begin
  if tg_op = 'UPDATE' then
    raise exception 'Catatan hasil kerja bersifat tetap; buat koreksi ter-audit, jangan ubah catatan lama';
  end if;

  if new.division not in ('Jahit', 'Sablon') then
    raise exception 'Divisi hanya boleh Jahit atau Sablon';
  end if;

  if new.division = 'Sablon'
     and new.application_type is distinct from 'Sablon Plastisol' then
    raise exception 'Upah sablon hanya berlaku untuk Sablon Plastisol. DTF dan Jersey tidak memiliki upah sablon.';
  end if;

  select division into v_employee_division
  from public.employees
  where employee_id = new.employee_id and active = true;

  if not found then
    raise exception 'Karyawan tidak aktif atau tidak ditemukan';
  end if;
  if lower(v_employee_division) <> lower(new.division) then
    raise exception 'Divisi karyawan tidak sesuai dengan komponen pekerjaan';
  end if;

  if new.division = 'Jahit' then
    select kain into v_material
    from public.orders
    where order_id = new.order_id;
    if not found then
      raise exception 'Order tidak ditemukan untuk menentukan bahan jahit';
    end if;

    if new.material_group is not null
       and new.material_group not in ('cotton','poliester','jersey') then
      raise exception 'Kelompok bahan jahit tidak valid.';
    end if;
    v_material_group := coalesce(new.material_group, public.onpoint_normalize_material_group(v_material));
    if v_material_group is null then
      raise exception 'Bahan order belum terklasifikasi. Pilih Cotton, Poliester, atau Jersey saat mencatat hasil jahit.';
    end if;
  end if;

  select shared.rate_amount into v_rate
  from public.onpoint_get_shared_production_rate(
    new.division,
    case when new.division='Jahit' then v_material_group else v_material end,
    new.application_type
  ) shared;

  if v_rate is null then
    raise exception 'Tarif produksi bersama belum tersedia';
  end if;
  if new.division='Jahit' then
    new.material_group := v_material_group;
  end if;

  select status, start_date, end_date into v_period_status, v_start, v_end
  from public.payroll_periods
  where period_id = new.period_id
  for share;

  if not found then
    raise exception 'Periode payroll tidak ditemukan';
  end if;
  if upper(v_period_status) <> 'OPEN' then
    raise exception 'Periode payroll sudah ditutup';
  end if;
  if new.completed_at::date < v_start or new.completed_at::date > v_end then
    raise exception 'Tanggal hasil kerja berada di luar tanggal periode payroll';
  end if;

  new.rate_per_piece := v_rate;
  new.created_by := auth.uid();
  return new;
end;
$$;

-- Community workflow: the same HPP tariff is snapshotted at worker assignment.
create or replace function public.community_assign_worker(
  p_allocation_id uuid,
  p_employee_id text,
  p_division text,
  p_quantity integer,
  p_note text default null
)
returns uuid
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_allocation_qty integer;
  v_application_type text;
  v_fabric_name text;
  v_employee_division text;
  v_employee_active boolean;
  v_rate numeric(14,2);
  v_assigned integer;
  v_assignment_id uuid;
begin
  if public.community_current_role() not in ('owner','cs') then
    raise exception 'Hanya Owner/CS yang dapat membagi pekerjaan.';
  end if;
  if p_division not in ('Jahit','Sablon') or p_quantity is null or p_quantity <= 0 then
    raise exception 'Divisi atau jumlah penugasan tidak valid.';
  end if;

  select a.quantity, i.application_type, i.fabric_name
    into v_allocation_qty, v_application_type, v_fabric_name
  from public.community_batch_allocations a
  join public.community_deposit_items i on i.deposit_item_id = a.deposit_item_id
  join public.community_production_batches b on b.batch_id = a.batch_id
  where a.allocation_id = p_allocation_id and b.status <> 'CANCELLED'
  for update of a;

  if not found then
    raise exception 'Alokasi batch tidak ditemukan atau dibatalkan.';
  end if;
  if v_application_type is null then
    raise exception 'Jenis aplikasi pada setoran lama belum dipilih. Perbarui klasifikasi setoran terlebih dahulu.';
  end if;
  if p_division = 'Sablon'
     and v_application_type is distinct from 'Sablon Plastisol' then
    raise exception 'Upah sablon hanya berlaku untuk Plastisol. DTF dan Jersey tidak memiliki upah sablon.';
  end if;

  select division, active into v_employee_division, v_employee_active
  from public.employees where employee_id = p_employee_id;
  if not found or v_employee_active is not true or v_employee_division <> p_division then
    raise exception 'Karyawan aktif dengan divisi yang sesuai tidak ditemukan.';
  end if;

  select shared.rate_amount into v_rate
  from public.onpoint_get_shared_production_rate(
    p_division, v_fabric_name, v_application_type
  ) shared;

  select coalesce(sum(assigned_qty),0)::integer into v_assigned
  from public.community_batch_worker_assignments
  where allocation_id = p_allocation_id and division = p_division;

  if v_assigned + p_quantity > v_allocation_qty then
    raise exception 'Total penugasan % melebihi alokasi batch % untuk divisi %.',
      v_assigned + p_quantity, v_allocation_qty, p_division;
  end if;

  insert into public.community_batch_worker_assignments(
    allocation_id, employee_id, application_type, division,
    assigned_qty, rate_snapshot, note
  ) values (
    p_allocation_id, p_employee_id, v_application_type, p_division,
    p_quantity, v_rate, nullif(trim(coalesce(p_note,'')),'')
  )
  returning assignment_id into v_assignment_id;

  update public.community_production_batches b
  set status = 'IN_PROGRESS'
  where b.batch_id = (
    select batch_id from public.community_batch_allocations
    where allocation_id = p_allocation_id
  )
  and b.status = 'PLANNED';

  return v_assignment_id;
end;
$$;

-- Project Order: no separate sewing rate catalog. Rate is read from HPP using
-- the product fabric and frozen on the component at creation time.
create or replace function public.validate_project_order_sewing_component_rate()
returns trigger
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_fabric text;
  v_rate numeric(14,2);
  v_material_group text;
begin
  if tg_op = 'UPDATE'
     and new.product_id is not distinct from old.product_id
     and new.rate_snapshot is not distinct from old.rate_snapshot
     and new.rate_id is not distinct from old.rate_id
     and new.rate_source is not distinct from old.rate_source then
    return new;
  end if;

  if public.onpoint_project_current_role() not in ('owner','cs') then
    raise insufficient_privilege
      using message = 'Hanya Owner/CS yang dapat mengatur komponen jahit Project Order';
  end if;

  if new.rate_source = 'OWNER_OVERRIDE' then
    raise exception 'Tarif jahit tidak dapat di-override per Project Order. Gunakan tarif bersama di menu HPP.';
  end if;

  select fabric into v_fabric
  from public.project_order_products
  where product_id = new.product_id;

  if not found then
    raise exception 'Produk Project Order tidak ditemukan untuk menentukan bahan.';
  end if;

  select shared.rate_amount, shared.material_group
    into v_rate, v_material_group
  from public.onpoint_get_shared_production_rate('Jahit', v_fabric, null) shared;

  new.rate_id := null;
  new.component_type := 'Jahit';
  new.rate_snapshot := v_rate;
  new.material_group_snapshot := v_material_group;
  new.rate_snapshot_at := now();
  new.rate_source := 'DEFAULT';
  return new;
end;
$$;

notify pgrst, 'reload schema';

commit;
