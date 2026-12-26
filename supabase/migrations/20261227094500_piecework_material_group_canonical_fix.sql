-- Align automatic worker allocation with canonical material_group values
-- already used by ONPOINT HPP: cotton, poliester, jersey.
begin;

alter table public.piecework_worker_templates
  drop constraint if exists piecework_worker_templates_material_rule;

alter table public.piecework_worker_templates
  add constraint piecework_worker_templates_material_rule
  check (
    (division = 'Jahit'
      and material_group in ('cotton','poliester','jersey')
      and application_type in ('Sablon DTF','Sablon Plastisol','Jersey','Bordir'))
    or
    (division = 'Sablon'
      and material_group is null
      and application_type = 'Sablon Plastisol')
  );

create or replace function public.owner_replace_piecework_worker_templates(
  p_division text,
  p_material_group text,
  p_application_type text,
  p_workers jsonb
)
returns integer
language plpgsql
security definer
set search_path = public, auth, pg_temp
as $$
declare
  v_tenant uuid := public.app_current_tenant_id();
  v_role text := public.onpoint_piecework_current_role();
  v_target numeric(14,2);
  v_sum numeric(14,2);
  v_count integer;
  v_today date := current_date;
  v_worker jsonb;
  v_employee_id text;
  v_employee_division text;
begin
  if auth.uid() is null or v_tenant is null or v_role <> 'owner' then
    raise exception 'Hanya Owner tenant aktif yang dapat mengatur pembagian upah.'
      using errcode = '42501';
  end if;

  if p_division not in ('Jahit','Sablon')
     or jsonb_typeof(p_workers) <> 'array'
     or jsonb_array_length(p_workers) = 0 then
    raise exception 'Divisi atau daftar pekerja tidak valid.';
  end if;

  if p_division = 'Jahit' then
    if p_material_group not in ('cotton','poliester','jersey')
       or p_application_type not in ('Sablon DTF','Sablon Plastisol','Jersey','Bordir') then
      raise exception 'Bahan atau jenis aplikasi Jahit tidak valid.';
    end if;
    select r.rate_amount into v_target
    from public.hpp_cost_rules r
    where r.tenant_id=v_tenant and r.product_group='Kaos'
      and r.cost_component='jahit' and r.material_group=p_material_group
      and r.application_type is null and r.category is null
      and r.size is null and r.sleeve is null
      and r.rate_basis='per_piece' and r.active=true
    order by r.updated_at desc,r.created_at desc limit 1;
  else
    if p_material_group is not null or p_application_type <> 'Sablon Plastisol' then
      raise exception 'Upah Sablon hanya berlaku untuk Plastisol.';
    end if;
    select r.rate_amount into v_target
    from public.hpp_cost_rules r
    where r.tenant_id=v_tenant and r.product_group='Kaos'
      and r.cost_component='aplikasi' and r.material_group is null
      and r.application_type=p_application_type and r.category is null
      and r.size is null and r.sleeve is null
      and r.rate_basis='per_piece' and r.active=true
    order by r.updated_at desc,r.created_at desc limit 1;
  end if;

  if v_target is null or v_target <= 0 then
    raise exception 'Tarif HPP aktif untuk konfigurasi ini tidak ditemukan.';
  end if;

  if exists (
    select 1 from jsonb_array_elements(p_workers) as w(value)
    where nullif(trim(w.value->>'employee_id'),'') is null
       or coalesce((w.value->>'rate_per_piece')::numeric,0) <= 0
  ) then
    raise exception 'Setiap pekerja harus memiliki ID dan tarif per pcs lebih dari nol.';
  end if;

  if (select count(*) from jsonb_array_elements(p_workers))
     <> (select count(distinct w.value->>'employee_id')
         from jsonb_array_elements(p_workers) as w(value)) then
    raise exception 'Pekerja yang sama tidak boleh dimasukkan dua kali.';
  end if;

  select coalesce(sum((w.value->>'rate_per_piece')::numeric),0),count(*)
    into v_sum,v_count
  from jsonb_array_elements(p_workers) as w(value);

  if round(v_sum,2) <> round(v_target,2) then
    raise exception 'Total pembagian Rp% harus sama dengan tarif HPP Rp%.',
      to_char(v_sum,'FM999G999G990D00'),to_char(v_target,'FM999G999G990D00');
  end if;

  for v_worker in select value from jsonb_array_elements(p_workers) as w(value) loop
    v_employee_id := trim(v_worker->>'employee_id');
    select lower(e.division) into v_employee_division
    from public.employees e
    where e.employee_id=v_employee_id and e.tenant_id=v_tenant and e.active=true;
    if not found then
      raise exception 'Pekerja % tidak aktif atau bukan milik tenant ini.',v_employee_id;
    end if;
    if v_employee_division <> lower(p_division) then
      raise exception 'Divisi pekerja % tidak sesuai dengan konfigurasi.',v_employee_id;
    end if;
  end loop;

  perform pg_advisory_xact_lock(hashtextextended(
    v_tenant::text||'|'||p_division||'|'||coalesce(p_material_group,'-')||'|'||p_application_type,0));

  update public.piecework_worker_templates
  set is_active=false,effective_until=greatest(v_today-1,effective_from),
      updated_at=now(),updated_by=auth.uid()
  where tenant_id=v_tenant and division=p_division
    and material_group is not distinct from p_material_group
    and application_type=p_application_type and is_active=true
    and effective_from < v_today;

  update public.piecework_worker_templates
  set is_active=false,effective_until=effective_from,updated_at=now(),updated_by=auth.uid()
  where tenant_id=v_tenant and division=p_division
    and material_group is not distinct from p_material_group
    and application_type=p_application_type and is_active=true
    and effective_from >= v_today;

  for v_worker in select value from jsonb_array_elements(p_workers) as w(value) loop
    insert into public.piecework_worker_templates(
      tenant_id,division,material_group,application_type,employee_id,
      rate_per_piece,is_active,effective_from,created_by,updated_by
    ) values (
      v_tenant,p_division,p_material_group,p_application_type,
      trim(v_worker->>'employee_id'),(v_worker->>'rate_per_piece')::numeric,
      true,v_today,auth.uid(),auth.uid()
    );
  end loop;

  return v_count;
end;
$$;

revoke all on function public.owner_replace_piecework_worker_templates(text,text,text,jsonb)
  from public,anon;
grant execute on function public.owner_replace_piecework_worker_templates(text,text,text,jsonb)
  to authenticated;

notify pgrst, 'reload schema';
commit;
