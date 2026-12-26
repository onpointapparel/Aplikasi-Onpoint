-- ONPOINT automatic piecework worker templates (foundation only).
-- Tenant-scoped Owner-managed worker allocations. This migration deliberately
-- does not rewrite existing completion, payroll, or payment rows.
begin;

create table if not exists public.piecework_worker_templates (
  template_id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null default public.app_current_tenant_id(),
  division text not null check (division in ('Jahit','Sablon')),
  material_group text,
  application_type text not null,
  employee_id text not null references public.employees(employee_id),
  rate_per_piece numeric(14,2) not null check (rate_per_piece > 0),
  is_active boolean not null default true,
  effective_from date not null default current_date,
  effective_until date,
  created_by uuid default auth.uid(),
  updated_by uuid default auth.uid(),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint piecework_worker_templates_effective_dates
    check (effective_until is null or effective_until >= effective_from),
  constraint piecework_worker_templates_material_rule
    check (
      (division = 'Jahit' and material_group in ('Cotton','Polyester','Jersey') and application_type in ('Sablon DTF','Sablon Plastisol','Jersey','Bordir'))
      or
      (division = 'Sablon' and material_group is null and application_type = 'Sablon Plastisol')
    )
);

create index if not exists idx_piecework_worker_templates_lookup
  on public.piecework_worker_templates
  (tenant_id, division, material_group, application_type, is_active, effective_from);

create table if not exists public.piecework_worker_template_audit (
  audit_id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null default public.app_current_tenant_id(),
  template_id uuid,
  action text not null check (action in ('INSERT','UPDATE','DEACTIVATE')),
  before_row jsonb,
  after_row jsonb,
  changed_by uuid default auth.uid(),
  changed_at timestamptz not null default now()
);

create index if not exists idx_piecework_worker_template_audit_tenant
  on public.piecework_worker_template_audit(tenant_id, changed_at desc);

alter table public.piecework_worker_templates enable row level security;
alter table public.piecework_worker_template_audit enable row level security;

drop policy if exists piecework_worker_templates_owner_select on public.piecework_worker_templates;
create policy piecework_worker_templates_owner_select
  on public.piecework_worker_templates for select to authenticated
  using (tenant_id = public.app_current_tenant_id()
    and public.onpoint_piecework_current_role() = 'owner');

drop policy if exists piecework_worker_templates_owner_write on public.piecework_worker_templates;
create policy piecework_worker_templates_owner_write
  on public.piecework_worker_templates for all to authenticated
  using (tenant_id = public.app_current_tenant_id()
    and public.onpoint_piecework_current_role() = 'owner')
  with check (tenant_id = public.app_current_tenant_id()
    and public.onpoint_piecework_current_role() = 'owner');

drop policy if exists piecework_worker_template_audit_owner_select on public.piecework_worker_template_audit;
create policy piecework_worker_template_audit_owner_select
  on public.piecework_worker_template_audit for select to authenticated
  using (tenant_id = public.app_current_tenant_id()
    and public.onpoint_piecework_current_role() = 'owner');

create or replace function public.audit_piecework_worker_template()
returns trigger
language plpgsql
security definer
set search_path = public, pg_temp
as $$
begin
  if tg_op = 'INSERT' then
    insert into public.piecework_worker_template_audit(tenant_id,template_id,action,after_row)
    values(new.tenant_id,new.template_id,'INSERT',to_jsonb(new));
    return new;
  elsif tg_op = 'UPDATE' then
    insert into public.piecework_worker_template_audit(tenant_id,template_id,action,before_row,after_row)
    values(new.tenant_id,new.template_id,
      case when old.is_active and not new.is_active then 'DEACTIVATE' else 'UPDATE' end,
      to_jsonb(old),to_jsonb(new));
    new.updated_at := now();
    new.updated_by := auth.uid();
    return new;
  end if;
  return new;
end;
$$;

drop trigger if exists trg_audit_piecework_worker_template on public.piecework_worker_templates;
create trigger trg_audit_piecework_worker_template
before insert or update on public.piecework_worker_templates
for each row execute function public.audit_piecework_worker_template();

create or replace function public.owner_get_piecework_worker_templates()
returns table (
  template_id uuid,
  division text,
  material_group text,
  application_type text,
  employee_id text,
  employee_name text,
  rate_per_piece numeric,
  is_active boolean,
  effective_from date,
  effective_until date
)
language plpgsql
stable
security definer
set search_path = public, auth, pg_temp
as $$
begin
  if auth.uid() is null
     or public.app_current_tenant_id() is null
     or public.onpoint_piecework_current_role() <> 'owner' then
    raise exception 'Hanya Owner tenant aktif yang dapat mengelola pembagian upah.'
      using errcode = '42501';
  end if;

  return query
  select t.template_id,t.division,t.material_group,t.application_type,
         t.employee_id,e.name,t.rate_per_piece,t.is_active,t.effective_from,t.effective_until
  from public.piecework_worker_templates t
  join public.employees e
    on e.employee_id=t.employee_id and e.tenant_id=t.tenant_id
  where t.tenant_id=public.app_current_tenant_id()
  order by t.division,t.material_group,t.application_type,e.name;
end;
$$;

revoke all on function public.audit_piecework_worker_template() from public, anon, authenticated;
revoke all on function public.owner_get_piecework_worker_templates() from public, anon;
grant execute on function public.owner_get_piecework_worker_templates() to authenticated;

revoke all on public.piecework_worker_templates from anon;
revoke all on public.piecework_worker_template_audit from anon;
grant select, insert, update on public.piecework_worker_templates to authenticated;
grant select on public.piecework_worker_template_audit to authenticated;

commit;
