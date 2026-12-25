-- KMS commercial control-plane schema adapted to ONPOINT Production's text user_id.
-- The Development project uses UUID users.user_id; Production keeps its existing
-- text IDs (USR-OWNER / USR-CS / USR-PROD) to avoid breaking operational FKs.
begin;

create schema if not exists kms_private;
revoke all on schema kms_private from public,anon,authenticated;
grant usage on schema kms_private to postgres,service_role;

create table if not exists kms_private.master_admins (
  master_admin_id uuid primary key default gen_random_uuid(),
  auth_user_id uuid not null unique references auth.users(id) on delete restrict,
  display_name text not null,
  active boolean not null default true,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create table if not exists public.tenant_user_quotas (
  tenant_id uuid primary key references public.tenants(tenant_id) on delete cascade,
  base_owner_quota integer not null default 1 check(base_owner_quota>=0),
  base_cs_quota integer not null default 1 check(base_cs_quota>=0),
  base_produksi_quota integer not null default 1 check(base_produksi_quota>=0),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create table if not exists public.tenant_payment_transactions (
  transaction_id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants(tenant_id) on delete restrict,
  provider text not null,
  provider_order_id text not null,
  provider_reference text,
  idempotency_key text not null,
  amount numeric(14,2) not null check(amount>0),
  currency char(3) not null default 'IDR',
  status text not null default 'pending',
  paid_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  metadata jsonb not null default '{}'::jsonb,
  unique(provider,provider_order_id),
  unique(idempotency_key),
  unique(transaction_id,tenant_id)
);

create table if not exists public.tenant_capacity_audit_logs (
  audit_id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants(tenant_id) on delete restrict,
  transaction_id uuid,
  actor_auth_user_id uuid references auth.users(id) on delete set null,
  actor_type text not null,
  action text not null,
  account_role text not null check(account_role in ('cs','produksi')),
  quantity_delta integer not null,
  reason text not null,
  created_at timestamptz not null default now(),
  constraint tenant_capacity_transaction_tenant_fk
    foreign key(transaction_id,tenant_id)
    references public.tenant_payment_transactions(transaction_id,tenant_id)
);

create table if not exists public.tenant_user_purchase_items (
  purchase_item_id uuid primary key default gen_random_uuid(),
  transaction_id uuid not null,
  tenant_id uuid not null references public.tenants(tenant_id) on delete restrict,
  account_role text not null check(account_role in ('cs','produksi')),
  quantity integer not null check(quantity>0),
  unit_price numeric(14,2) not null check(unit_price>=0),
  line_total numeric(14,2),
  created_at timestamptz not null default now(),
  unique(transaction_id,account_role),
  constraint tenant_purchase_transaction_tenant_fk
    foreign key(transaction_id,tenant_id)
    references public.tenant_payment_transactions(transaction_id,tenant_id)
);

create table if not exists public.tenant_payment_webhook_logs (
  webhook_log_id uuid primary key default gen_random_uuid(),
  provider text not null,
  provider_event_id text not null,
  transaction_id uuid,
  tenant_id uuid references public.tenants(tenant_id) on delete set null,
  signature_verified boolean not null default false,
  processing_status text not null default 'received',
  received_at timestamptz not null default now(),
  processed_at timestamptz,
  error_message text,
  payload jsonb not null default '{}'::jsonb,
  unique(provider,provider_event_id)
);

create table if not exists public.kms_account_audit_logs (
  audit_id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants(tenant_id) on delete restrict,
  actor_auth_user_id uuid references auth.users(id) on delete set null,
  actor_type text not null default 'master_admin',
  target_user_id text references public.users(user_id) on delete set null,
  account_role text,
  action text not null,
  before_data jsonb,
  after_data jsonb,
  reason text not null default '',
  metadata jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default now()
);

create table if not exists public.kms_password_recovery (
  recovery_id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants(tenant_id) on delete restrict,
  target_user_id text not null references public.users(user_id) on delete restrict,
  created_by_auth_user_id uuid not null references auth.users(id) on delete restrict,
  code_hash text not null,
  status text not null default 'pending',
  attempt_count integer not null default 0 check(attempt_count>=0),
  expires_at timestamptz not null,
  processing_token uuid,
  processing_expires_at timestamptz,
  used_at timestamptz,
  revoked_at timestamptz,
  reason text not null default '',
  created_at timestamptz not null default now()
);

create index if not exists idx_tenant_capacity_audit_tenant
  on public.tenant_capacity_audit_logs(tenant_id,created_at desc);
create index if not exists idx_tenant_payment_transactions_tenant
  on public.tenant_payment_transactions(tenant_id,created_at desc);
create index if not exists idx_tenant_payment_transactions_status
  on public.tenant_payment_transactions(status);
create index if not exists idx_tenant_webhook_logs_status
  on public.tenant_payment_webhook_logs(processing_status);
create index if not exists idx_tenant_purchase_items_tenant
  on public.tenant_user_purchase_items(tenant_id);
create index if not exists idx_kms_account_audit_tenant_created
  on public.kms_account_audit_logs(tenant_id,created_at desc);
create index if not exists idx_kms_account_audit_target_user
  on public.kms_account_audit_logs(target_user_id);
create index if not exists idx_kms_recovery_tenant_created
  on public.kms_password_recovery(tenant_id,created_at desc);
create index if not exists idx_kms_recovery_target_created
  on public.kms_password_recovery(target_user_id,created_at desc);
create index if not exists idx_kms_recovery_status_expiry
  on public.kms_password_recovery(status,expires_at);
create unique index if not exists uq_kms_recovery_active_target
  on public.kms_password_recovery(target_user_id)
  where status in ('pending','processing');

alter table public.tenant_user_quotas enable row level security;
alter table public.tenant_payment_transactions enable row level security;
alter table public.tenant_capacity_audit_logs enable row level security;
alter table public.tenant_user_purchase_items enable row level security;
alter table public.tenant_payment_webhook_logs enable row level security;
alter table public.kms_account_audit_logs enable row level security;
alter table public.kms_password_recovery enable row level security;

revoke all on public.tenant_user_quotas,public.tenant_payment_transactions,
  public.tenant_capacity_audit_logs,public.tenant_user_purchase_items,
  public.tenant_payment_webhook_logs,public.kms_account_audit_logs,
  public.kms_password_recovery from public,anon,authenticated;
grant all on public.tenant_user_quotas,public.tenant_payment_transactions,
  public.tenant_capacity_audit_logs,public.tenant_user_purchase_items,
  public.tenant_payment_webhook_logs,public.kms_account_audit_logs,
  public.kms_password_recovery to service_role;
revoke all on kms_private.master_admins from public,anon,authenticated,service_role;

insert into public.tenant_user_quotas(tenant_id,base_owner_quota,base_cs_quota,base_produksi_quota)
select tenant_id,1,1,1 from public.tenants
on conflict(tenant_id) do nothing;

create or replace view public.tenant_effective_user_quotas as
with capacity_changes as (
  select a.tenant_id,a.account_role,sum(a.quantity_delta) additional_quota
  from public.tenant_capacity_audit_logs a
  left join public.tenant_payment_transactions p
    on p.transaction_id=a.transaction_id and p.tenant_id=a.tenant_id
  where (a.action='manual_adjustment' and a.transaction_id is null)
     or (a.action in ('purchase_granted','purchase_reversed') and p.status='paid')
  group by a.tenant_id,a.account_role
),
active_accounts as (
  select u.tenant_id,lower(u.role) account_role,count(*) active_count
  from public.users u
  where u.active=true and u.tenant_id is not null
  group by u.tenant_id,lower(u.role)
)
select t.tenant_id,t.business_name,
  1::bigint owner_quota,
  coalesce(ou.active_count,0)::bigint owner_active,
  (1-coalesce(ou.active_count,0))::bigint owner_remaining,
  coalesce(q.base_cs_quota,1)::bigint cs_base_quota,
  coalesce(cc.additional_quota,0)::bigint cs_additional_quota,
  (coalesce(q.base_cs_quota,1)+coalesce(cc.additional_quota,0))::bigint cs_effective_quota,
  coalesce(cu.active_count,0)::bigint cs_active,
  (coalesce(q.base_cs_quota,1)+coalesce(cc.additional_quota,0)-coalesce(cu.active_count,0))::bigint cs_remaining,
  coalesce(q.base_produksi_quota,1)::bigint produksi_base_quota,
  coalesce(pc.additional_quota,0)::bigint produksi_additional_quota,
  (coalesce(q.base_produksi_quota,1)+coalesce(pc.additional_quota,0))::bigint produksi_effective_quota,
  coalesce(pu.active_count,0)::bigint produksi_active,
  (coalesce(q.base_produksi_quota,1)+coalesce(pc.additional_quota,0)-coalesce(pu.active_count,0))::bigint produksi_remaining
from public.tenants t
left join public.tenant_user_quotas q on q.tenant_id=t.tenant_id
left join capacity_changes cc on cc.tenant_id=t.tenant_id and cc.account_role='cs'
left join capacity_changes pc on pc.tenant_id=t.tenant_id and pc.account_role='produksi'
left join active_accounts ou on ou.tenant_id=t.tenant_id and ou.account_role='owner'
left join active_accounts cu on cu.tenant_id=t.tenant_id and cu.account_role='cs'
left join active_accounts pu on pu.tenant_id=t.tenant_id and pu.account_role='produksi';

revoke all on public.tenant_effective_user_quotas from public,anon,authenticated;
grant select on public.tenant_effective_user_quotas to service_role;

create or replace function kms_private.is_master_admin()
returns boolean language sql stable security definer
set search_path to 'pg_catalog','kms_private','auth'
as $function$
  select exists(select 1 from kms_private.master_admins ma
    where ma.auth_user_id=auth.uid() and ma.active=true);
$function$;

create or replace function public.is_master_admin()
returns boolean language sql stable security definer
set search_path to 'pg_catalog','kms_private','auth'
as $function$
  select kms_private.is_master_admin();
$function$;

create or replace function public.kms_create_tenant_user_profile(
  p_auth_user_id uuid,p_tenant_id uuid,p_role text,p_name text,p_username text
)
returns text language plpgsql security definer
set search_path to 'public','auth','pg_temp'
as $function$
declare
  v_role text:=lower(trim(p_role));
  v_tenant_id uuid;
  v_quota bigint;
  v_active_count bigint;
  v_user_id text;
begin
  if p_auth_user_id is null or p_tenant_id is null then raise exception 'Identitas akun dan tenant wajib diisi.'; end if;
  if v_role not in ('cs','produksi') then raise exception 'Role hanya boleh CS atau Produksi.'; end if;
  if p_name is null or trim(p_name)='' or length(trim(p_name))>100 then raise exception 'Nama akun wajib diisi, maksimal 100 karakter.'; end if;
  if p_username is null or lower(trim(p_username)) !~ '^[a-z0-9._-]{3,30}$' then raise exception 'Format username tidak valid.'; end if;

  select tenant_id into v_tenant_id from public.tenants
  where tenant_id=p_tenant_id and status='active' for update;
  if v_tenant_id is null then raise exception 'Tenant tidak ditemukan atau tidak aktif.'; end if;

  if v_role='cs' then
    select cs_effective_quota into v_quota from public.tenant_effective_user_quotas where tenant_id=p_tenant_id;
  else
    select produksi_effective_quota into v_quota from public.tenant_effective_user_quotas where tenant_id=p_tenant_id;
  end if;
  if v_quota is null then raise exception 'Data kuota tenant tidak ditemukan.'; end if;

  select count(*) into v_active_count from public.users
  where tenant_id=p_tenant_id and lower(role)=v_role and active=true;
  if v_active_count>=v_quota then
    raise exception 'Kuota akun % sudah habis. Kuota: %, akun aktif: %.',upper(v_role),v_quota,v_active_count;
  end if;
  if exists(select 1 from public.users where auth_user_id=p_auth_user_id) then
    raise exception 'Profil akun ini sudah terdaftar.';
  end if;

  v_user_id:='USR-'||upper(substr(replace(gen_random_uuid()::text,'-',''),1,16));
  insert into public.users(user_id,auth_user_id,tenant_id,role,name,username,active,created_at,updated_at)
  values(v_user_id,p_auth_user_id,p_tenant_id,v_role,trim(p_name),lower(trim(p_username)),true,now(),now());
  return v_user_id;
end;
$function$;

create or replace function public.kms_master_admin_create_account(
  p_auth_user_id uuid,p_tenant_id uuid,p_role text,p_name text,p_username text,
  p_actor_auth_user_id uuid,p_reason text
)
returns text language plpgsql security definer
set search_path to 'pg_catalog','public','kms_private','auth','pg_temp'
as $function$
declare
  v_role text:=lower(trim(p_role));
  v_user_id text;
begin
  if auth.uid() is distinct from p_actor_auth_user_id then raise exception 'Identitas Master Admin tidak sesuai dengan sesi login.'; end if;
  if not kms_private.is_master_admin() then raise exception 'Pelaku bukan Master Admin aktif.'; end if;
  if p_auth_user_id is null or p_tenant_id is null or p_actor_auth_user_id is null then raise exception 'Identitas akun, tenant, dan pelaku wajib diisi.'; end if;
  if v_role not in ('cs','produksi') then raise exception 'Hanya akun CS dan Produksi yang dapat dibuat.'; end if;
  if p_reason is null or length(trim(p_reason))<3 or length(trim(p_reason))>500 then raise exception 'Alasan pembuatan akun wajib diisi (3-500 karakter).'; end if;

  v_user_id:=public.kms_create_tenant_user_profile(p_auth_user_id,p_tenant_id,v_role,trim(p_name),lower(trim(p_username)));
  insert into public.kms_account_audit_logs(
    tenant_id,actor_auth_user_id,actor_type,target_user_id,account_role,action,
    before_data,after_data,reason,metadata
  ) values (
    p_tenant_id,p_actor_auth_user_id,'master_admin',v_user_id,v_role,'account_created',
    null,jsonb_build_object('user_id',v_user_id,'name',trim(p_name),'username',lower(trim(p_username)),'role',v_role,'active',true),
    trim(p_reason),jsonb_build_object('source','master_admin_prod_text_user_id')
  );
  return v_user_id;
end;
$function$;

create or replace function public.kms_master_admin_set_account_active(
  p_tenant_id uuid,p_target_user_id text,p_active boolean,p_actor_auth_user_id uuid,p_reason text
)
returns jsonb language plpgsql security definer
set search_path to 'pg_catalog','public','kms_private','auth','pg_temp'
as $function$
declare
  v_tenant_status text;
  v_target_role text;
  v_target_active boolean;
  v_target_name text;
  v_target_username text;
  v_quota bigint;
  v_active_count bigint;
begin
  if auth.uid() is distinct from p_actor_auth_user_id then raise exception 'Identitas Master Admin tidak sesuai dengan sesi login.'; end if;
  if not kms_private.is_master_admin() then raise exception 'Pelaku bukan Master Admin aktif.'; end if;
  if p_tenant_id is null or p_target_user_id is null or p_actor_auth_user_id is null or p_active is null then raise exception 'Data perubahan akun belum lengkap.'; end if;
  if p_reason is null or length(trim(p_reason))<3 or length(trim(p_reason))>500 then raise exception 'Alasan perubahan wajib diisi (3-500 karakter).'; end if;

  select status into v_tenant_status from public.tenants where tenant_id=p_tenant_id for update;
  if not found then raise exception 'Tenant tidak ditemukan.'; end if;

  select lower(role),active,name,username into v_target_role,v_target_active,v_target_name,v_target_username
  from public.users where user_id=p_target_user_id and tenant_id=p_tenant_id for update;
  if not found then raise exception 'Akun tidak ditemukan pada tenant tersebut.'; end if;
  if v_target_role not in ('cs','produksi') then raise exception 'Akun Owner tidak dapat diubah melalui fungsi ini.'; end if;
  if v_target_active=p_active then
    return jsonb_build_object('ok',true,'changed',false,'active',v_target_active,'message','Status akun sudah sesuai.');
  end if;

  if p_active then
    if v_tenant_status<>'active' then raise exception 'Akun tidak dapat diaktifkan karena tenant tidak aktif.'; end if;
    if v_target_role='cs' then
      select cs_effective_quota into v_quota from public.tenant_effective_user_quotas where tenant_id=p_tenant_id;
    else
      select produksi_effective_quota into v_quota from public.tenant_effective_user_quotas where tenant_id=p_tenant_id;
    end if;
    if v_quota is null then raise exception 'Data kuota akun tidak ditemukan.'; end if;
    select count(*) into v_active_count from public.users
    where tenant_id=p_tenant_id and lower(role)=v_target_role and active=true;
    if v_active_count>=v_quota then raise exception 'Kuota akun % sudah habis. Kuota: %, akun aktif: %.',upper(v_target_role),v_quota,v_active_count; end if;
  end if;

  update public.users set active=p_active,updated_at=now()
  where user_id=p_target_user_id and tenant_id=p_tenant_id;

  insert into public.kms_account_audit_logs(
    tenant_id,actor_auth_user_id,actor_type,target_user_id,account_role,action,
    before_data,after_data,reason,metadata
  ) values (
    p_tenant_id,p_actor_auth_user_id,'master_admin',p_target_user_id,v_target_role,
    case when p_active then 'account_activated' else 'account_deactivated' end,
    jsonb_build_object('name',v_target_name,'username',v_target_username,'role',v_target_role,'active',v_target_active),
    jsonb_build_object('name',v_target_name,'username',v_target_username,'role',v_target_role,'active',p_active),
    trim(p_reason),jsonb_build_object('source','master_admin_prod_text_user_id')
  );

  return jsonb_build_object('ok',true,'changed',true,'user_id',p_target_user_id,'active',p_active,'message','Status akun berhasil diperbarui.');
end;
$function$;

revoke all on function kms_private.is_master_admin() from public,anon,authenticated;
revoke all on function public.is_master_admin() from public,anon;
grant execute on function public.is_master_admin() to authenticated,service_role;
revoke all on function public.kms_create_tenant_user_profile(uuid,uuid,text,text,text) from public,anon,authenticated;
grant execute on function public.kms_create_tenant_user_profile(uuid,uuid,text,text,text) to service_role;
revoke all on function public.kms_master_admin_create_account(uuid,uuid,text,text,text,uuid,text) from public,anon;
grant execute on function public.kms_master_admin_create_account(uuid,uuid,text,text,text,uuid,text) to authenticated;
revoke all on function public.kms_master_admin_set_account_active(uuid,text,boolean,uuid,text) from public,anon;
grant execute on function public.kms_master_admin_set_account_active(uuid,text,boolean,uuid,text) to authenticated;

commit;
