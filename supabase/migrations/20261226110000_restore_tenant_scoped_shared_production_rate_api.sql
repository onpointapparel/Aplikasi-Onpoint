-- Restore the shared production-rate API without rewriting or seeding any HPP rows.
-- All reads are tenant-scoped. Existing payroll/completion snapshots remain untouched.
begin;

create or replace function public.onpoint_normalize_material_group(p_material text)
returns text
language sql
immutable
parallel safe
set search_path = public, pg_temp
as $$
  select case
    when lower(coalesce(p_material, '')) ~ '(polyester|poliester|(^|[^a-z])pe([^a-z]|$))' then 'poliester'
    when lower(coalesce(p_material, '')) ~ '(jersey|dry[[:space:]-]*fit|drifit)' then 'jersey'
    when lower(coalesce(p_material, '')) ~ '(cotton|katun|combed|carded)' then 'cotton'
    else null
  end;
$$;

create or replace function public.onpoint_get_shared_production_rate(
  p_division text,
  p_material text,
  p_application_type text
)
returns table(cost_rule_id uuid, rate_amount numeric, material_group text)
language plpgsql
stable
security definer
set search_path = public, auth, pg_temp
as $$
declare
  v_tenant uuid := public.app_current_tenant_id();
  v_group text;
  v_role text := coalesce(
    public.onpoint_piecework_current_role(),
    public.onpoint_project_current_role(),
    public.community_current_role()
  );
begin
  if auth.uid() is null or v_tenant is null or v_role not in ('owner','cs','produksi') then
    raise exception 'Akses tarif produksi tidak diizinkan.' using errcode='42501';
  end if;

  if lower(trim(coalesce(p_division,''))) = 'jahit' then
    v_group := public.onpoint_normalize_material_group(p_material);
    if v_group is null then
      raise exception 'Bahan tidak dikenali untuk tarif Jahit. Gunakan Cotton, Poliester, atau Jersey.';
    end if;
    return query
      select r.cost_rule_id,r.rate_amount,r.material_group
      from public.hpp_cost_rules r
      where r.tenant_id=v_tenant and r.product_group='Kaos'
        and r.cost_component='jahit' and r.material_group=v_group
        and r.application_type is null and r.category is null
        and r.size is null and r.sleeve is null
        and r.rate_basis='per_piece' and r.active=true
      order by r.updated_at desc,r.created_at desc
      limit 1;
    if not found then
      raise exception 'Tarif Jahit % belum diatur pada HPP tenant ini.',v_group;
    end if;
    return;
  elsif lower(trim(coalesce(p_division,''))) = 'sablon' then
    if p_application_type is distinct from 'Sablon Plastisol' then
      raise exception 'Upah Sablon hanya berlaku untuk Plastisol. DTF dan Jersey tidak memiliki upah sablon.';
    end if;
    return query
      select r.cost_rule_id,r.rate_amount,r.material_group
      from public.hpp_cost_rules r
      where r.tenant_id=v_tenant and r.product_group='Kaos'
        and r.cost_component='aplikasi' and r.material_group is null
        and r.application_type='Sablon Plastisol'
        and r.category is null and r.size is null and r.sleeve is null
        and r.rate_basis='per_piece' and r.active=true
      order by r.updated_at desc,r.created_at desc
      limit 1;
    if not found then
      raise exception 'Tarif Sablon Plastisol belum diatur pada HPP tenant ini.';
    end if;
    return;
  else
    raise exception 'Divisi produksi tidak valid.';
  end if;
end;
$$;

revoke all on function public.onpoint_normalize_material_group(text) from public,anon,authenticated;
revoke all on function public.onpoint_get_shared_production_rate(text,text,text) from public,anon,authenticated;
grant execute on function public.onpoint_get_shared_production_rate(text,text,text) to authenticated;

create or replace view public.v_onpoint_shared_production_rates as
select r.cost_rule_id,r.product_group,r.cost_component,r.material_group,
       r.application_type,r.rate_amount,r.active,r.updated_at
from public.hpp_cost_rules r
where r.tenant_id=public.app_current_tenant_id()
  and r.active=true and r.rate_basis='per_piece'
  and r.cost_component in ('jahit','aplikasi')
  and coalesce(public.onpoint_piecework_current_role(),
               public.onpoint_project_current_role(),
               public.community_current_role()) in ('owner','cs');

create or replace view public.v_production_shared_rate_options as
select r.cost_rule_id,r.product_group,r.cost_component,r.material_group,
       r.application_type,r.active
from public.hpp_cost_rules r
where r.tenant_id=public.app_current_tenant_id()
  and r.active=true and r.rate_basis='per_piece'
  and r.cost_component in ('jahit','aplikasi')
  and coalesce(public.onpoint_piecework_current_role(),
               public.onpoint_project_current_role(),
               public.community_current_role()) in ('owner','cs','produksi');

grant select on public.v_onpoint_shared_production_rates to authenticated;
grant select on public.v_production_shared_rate_options to authenticated;

notify pgrst,'reload schema';
commit;
