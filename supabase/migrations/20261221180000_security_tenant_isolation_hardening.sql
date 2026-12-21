CREATE OR REPLACE FUNCTION public.community_get_batch_work_detail()
 RETURNS TABLE(project_id uuid, batch_id uuid, batch_code text, batch_date date, allocation_id uuid, deposit_item_id uuid, product_name text, fabric_name text, size_label text, application_type text, assignment_id uuid, employee_id text, employee_name text, division text, assigned_qty integer, completed_qty bigint, remaining_qty bigint, last_completed_at timestamp with time zone)
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
  select
    p.project_id, b.batch_id, b.batch_code, b.batch_date, a.allocation_id,
    i.deposit_item_id, i.product_name, i.fabric_name, i.size_label, i.application_type,
    wa.assignment_id, wa.employee_id, e.name as employee_name, wa.division, wa.assigned_qty,
    coalesce(sum(pc.qty_completed), 0)::bigint as completed_qty,
    greatest(0::bigint, wa.assigned_qty - coalesce(sum(pc.qty_completed), 0)::bigint) as remaining_qty,
    max(pc.completed_at) as last_completed_at
  from public.community_batch_worker_assignments wa
  join public.community_batch_allocations a on a.allocation_id = wa.allocation_id
  join public.community_production_batches b on b.batch_id = a.batch_id
  join public.community_projects p on p.project_id = b.project_id
  join public.community_deposit_items i on i.deposit_item_id = a.deposit_item_id
  join public.employees e on e.employee_id = wa.employee_id
  left join public.community_piecework_completions pc on pc.assignment_id = wa.assignment_id and pc.tenant_id = public.app_current_tenant_id()
  where public.community_current_role() in ('owner','cs','produksi')
    and p.tenant_id = public.app_current_tenant_id()
    and b.tenant_id = public.app_current_tenant_id()
    and a.tenant_id = public.app_current_tenant_id()
    and i.tenant_id = public.app_current_tenant_id()
    and wa.tenant_id = public.app_current_tenant_id()
    and e.tenant_id = public.app_current_tenant_id()
  group by
    p.project_id, b.batch_id, b.batch_code, b.batch_date, a.allocation_id,
    i.deposit_item_id, i.product_name, i.fabric_name, i.size_label, i.application_type,
    wa.assignment_id, wa.employee_id, e.name, wa.division, wa.assigned_qty;
$function$


CREATE OR REPLACE FUNCTION public.community_get_piecework_payroll_detail()
 RETURNS TABLE(completion_id uuid, request_key uuid, period_id text, employee_id text, employee_name text, division text, application_type text, qty integer, rate_per_piece numeric, amount numeric, completed_at timestamp with time zone, note text, project_id uuid, project_code text, project_name text, batch_id uuid, batch_code text, deposit_id uuid, deposit_code text, deposit_item_id uuid, product_name text, fabric_name text, size_label text)
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
  select
    pc.completion_id, pc.request_key, pc.period_id, pc.employee_id, e.name as employee_name,
    pc.division, pc.application_type, pc.qty_completed as qty, pc.rate_per_piece, pc.amount,
    pc.completed_at, pc.note, p.project_id, p.project_code, p.project_name, b.batch_id,
    b.batch_code, d.deposit_id, d.deposit_code, i.deposit_item_id, i.product_name,
    i.fabric_name, i.size_label
  from public.community_piecework_completions pc
  join public.community_batch_worker_assignments wa on wa.assignment_id = pc.assignment_id
  join public.community_batch_allocations a on a.allocation_id = wa.allocation_id
  join public.community_production_batches b on b.batch_id = a.batch_id
  join public.community_projects p on p.project_id = b.project_id
  join public.community_deposit_items i on i.deposit_item_id = a.deposit_item_id
  join public.community_deposits d on d.deposit_id = i.deposit_id
  join public.employees e on e.employee_id = pc.employee_id
  where public.community_current_role() = 'owner'
    and pc.tenant_id = public.app_current_tenant_id()
    and wa.tenant_id = public.app_current_tenant_id()
    and a.tenant_id = public.app_current_tenant_id()
    and b.tenant_id = public.app_current_tenant_id()
    and p.tenant_id = public.app_current_tenant_id()
    and i.tenant_id = public.app_current_tenant_id()
    and d.tenant_id = public.app_current_tenant_id()
    and e.tenant_id = public.app_current_tenant_id();
$function$


CREATE OR REPLACE FUNCTION public.kms_master_admin_create_account(p_auth_user_id uuid, p_tenant_id uuid, p_role text, p_name text, p_username text, p_actor_auth_user_id uuid, p_reason text)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'pg_catalog', 'public', 'kms_private', 'pg_temp'
AS $function$
DECLARE
    v_role TEXT;
    v_user_id UUID;
    v_tenant_status TEXT;
BEGIN
    IF auth.uid() IS DISTINCT FROM p_actor_auth_user_id THEN
        RAISE EXCEPTION 'Identitas Master Admin tidak sesuai dengan sesi login.';
    END IF;

    v_role := LOWER(TRIM(p_role));

    -- Validasi input
    IF p_auth_user_id IS NULL
       OR p_tenant_id IS NULL
       OR p_actor_auth_user_id IS NULL THEN
        RAISE EXCEPTION 'Identitas akun, tenant, dan pelaku wajib diisi.';
    END IF;

    IF v_role NOT IN ('cs', 'produksi') THEN
        RAISE EXCEPTION 'Hanya akun CS dan Produksi yang dapat dibuat.';
    END IF;

    IF p_name IS NULL
       OR LENGTH(TRIM(p_name)) = 0
       OR LENGTH(TRIM(p_name)) > 100 THEN
        RAISE EXCEPTION 'Nama akun tidak valid.';
    END IF;

    IF p_username IS NULL
       OR LOWER(TRIM(p_username)) !~ '^[a-z0-9._-]{3,30}$' THEN
        RAISE EXCEPTION 'Format username tidak valid.';
    END IF;

    IF p_reason IS NULL
       OR LENGTH(TRIM(p_reason)) < 3
       OR LENGTH(TRIM(p_reason)) > 500 THEN
        RAISE EXCEPTION 'Alasan pembuatan akun wajib diisi (3-500 karakter).';
    END IF;

    -- Verifikasi Master Admin aktif
    IF NOT EXISTS (
        SELECT 1
        FROM kms_private.master_admins ma
        WHERE ma.auth_user_id = p_actor_auth_user_id
          AND ma.active = TRUE
    ) THEN
        RAISE EXCEPTION 'Pelaku bukan Master Admin aktif.';
    END IF;

    -- Pastikan tenant aktif
    SELECT t.status
    INTO v_tenant_status
    FROM public.tenants t
    WHERE t.tenant_id = p_tenant_id
    FOR UPDATE;

    IF NOT FOUND OR v_tenant_status <> 'active' THEN
        RAISE EXCEPTION 'Tenant tidak ditemukan atau tidak aktif.';
    END IF;

    -- Gunakan fungsi kuota yang sudah tersedia.
    -- Fungsi lama melakukan penguncian tenant dan validasi kuota.
    v_user_id := public.kms_create_tenant_user_profile(
        p_auth_user_id,
        p_tenant_id,
        v_role,
        TRIM(p_name),
        LOWER(TRIM(p_username))
    );

    -- Catat aktivitas dalam transaksi yang sama.
    INSERT INTO public.kms_account_audit_logs (
        tenant_id,
        actor_auth_user_id,
        actor_type,
        target_user_id,
        account_role,
        action,
        before_data,
        after_data,
        reason,
        metadata
    )
    VALUES (
        p_tenant_id,
        p_actor_auth_user_id,
        'master_admin',
        v_user_id,
        v_role,
        'account_created',
        NULL,
        jsonb_build_object(
            'user_id', v_user_id,
            'name', TRIM(p_name),
            'username', LOWER(TRIM(p_username)),
            'role', v_role,
            'active', TRUE
        ),
        TRIM(p_reason),
        jsonb_build_object('source', 'master_admin_v2')
    );

    RETURN v_user_id;
END;
$function$


CREATE OR REPLACE FUNCTION public.kms_master_admin_set_account_active(p_tenant_id uuid, p_target_user_id uuid, p_active boolean, p_actor_auth_user_id uuid, p_reason text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'pg_catalog', 'public', 'kms_private', 'pg_temp'
AS $function$
DECLARE
    v_tenant_status TEXT;
    v_target_role TEXT;
    v_target_active BOOLEAN;
    v_target_name TEXT;
    v_target_username TEXT;
    v_quota BIGINT;
    v_active_count BIGINT;
BEGIN
    IF auth.uid() IS DISTINCT FROM p_actor_auth_user_id THEN
        RAISE EXCEPTION 'Identitas Master Admin tidak sesuai dengan sesi login.';
    END IF;

    -- Validasi input
    IF p_tenant_id IS NULL
       OR p_target_user_id IS NULL
       OR p_actor_auth_user_id IS NULL
       OR p_active IS NULL THEN
        RAISE EXCEPTION 'Data perubahan akun belum lengkap.';
    END IF;

    IF p_reason IS NULL
       OR LENGTH(TRIM(p_reason)) < 3
       OR LENGTH(TRIM(p_reason)) > 500 THEN
        RAISE EXCEPTION 'Alasan perubahan wajib diisi (3-500 karakter).';
    END IF;

    -- Verifikasi Master Admin aktif
    IF NOT EXISTS (
        SELECT 1
        FROM kms_private.master_admins ma
        WHERE ma.auth_user_id = p_actor_auth_user_id
          AND ma.active = TRUE
    ) THEN
        RAISE EXCEPTION 'Pelaku bukan Master Admin aktif.';
    END IF;

    -- Kunci tenant agar perubahan bersamaan tidak
    -- menyebabkan kuota akun aktif terlampaui.
    SELECT t.status
    INTO v_tenant_status
    FROM public.tenants t
    WHERE t.tenant_id = p_tenant_id
    FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Tenant tidak ditemukan.';
    END IF;

    -- Kunci akun yang akan diubah.
    SELECT
        u.role,
        u.active,
        u.name,
        u.username
    INTO
        v_target_role,
        v_target_active,
        v_target_name,
        v_target_username
    FROM public.users u
    WHERE u.user_id = p_target_user_id
      AND u.tenant_id = p_tenant_id
    FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Akun tidak ditemukan pada tenant tersebut.';
    END IF;

    v_target_role := LOWER(v_target_role);

    -- Master Admin tidak boleh mengubah status Owner.
    IF v_target_role NOT IN ('cs', 'produksi') THEN
        RAISE EXCEPTION 'Akun Owner tidak dapat diubah melalui fungsi ini.';
    END IF;

    -- Tidak perlu mencatat jika status tidak berubah.
    IF v_target_active = p_active THEN
        RETURN jsonb_build_object(
            'ok', TRUE,
            'changed', FALSE,
            'active', v_target_active,
            'message', 'Status akun sudah sesuai.'
        );
    END IF;

    -- Pengaktifan hanya boleh untuk tenant aktif.
    IF p_active = TRUE THEN
        IF v_tenant_status <> 'active' THEN
            RAISE EXCEPTION 'Akun tidak dapat diaktifkan karena tenant tidak aktif.';
        END IF;

        -- Periksa kuota efektif.
        IF v_target_role = 'cs' THEN
            SELECT q.cs_effective_quota
            INTO v_quota
            FROM public.tenant_effective_user_quotas q
            WHERE q.tenant_id = p_tenant_id;
        ELSE
            SELECT q.produksi_effective_quota
            INTO v_quota
            FROM public.tenant_effective_user_quotas q
            WHERE q.tenant_id = p_tenant_id;
        END IF;

        IF v_quota IS NULL THEN
            RAISE EXCEPTION 'Data kuota akun tidak ditemukan.';
        END IF;

        SELECT COUNT(*)
        INTO v_active_count
        FROM public.users u
        WHERE u.tenant_id = p_tenant_id
          AND LOWER(u.role) = v_target_role
          AND u.active = TRUE;

        IF v_active_count >= v_quota THEN
            RAISE EXCEPTION
                'Kuota akun % sudah habis. Kuota: %, akun aktif: %.',
                UPPER(v_target_role),
                v_quota,
                v_active_count;
        END IF;
    END IF;

    -- Perbarui status akun.
    UPDATE public.users
    SET
        active = p_active,
        updated_at = NOW()
    WHERE user_id = p_target_user_id
      AND tenant_id = p_tenant_id;

    -- Catat perubahan dalam transaksi yang sama.
    INSERT INTO public.kms_account_audit_logs (
        tenant_id,
        actor_auth_user_id,
        actor_type,
        target_user_id,
        account_role,
        action,
        before_data,
        after_data,
        reason,
        metadata
    )
    VALUES (
        p_tenant_id,
        p_actor_auth_user_id,
        'master_admin',
        p_target_user_id,
        v_target_role,
        CASE
            WHEN p_active = TRUE THEN 'account_activated'
            ELSE 'account_deactivated'
        END,
        jsonb_build_object(
            'name', v_target_name,
            'username', v_target_username,
            'role', v_target_role,
            'active', v_target_active
        ),
        jsonb_build_object(
            'name', v_target_name,
            'username', v_target_username,
            'role', v_target_role,
            'active', p_active
        ),
        TRIM(p_reason),
        jsonb_build_object('source', 'master_admin_v2')
    );

    RETURN jsonb_build_object(
        'ok', TRUE,
        'changed', TRUE,
        'user_id', p_target_user_id,
        'active', p_active,
        'message', 'Status akun berhasil diperbarui.'
    );
END;
$function$


create or replace view public.v_project_sewing_active_employees
with (security_invoker = true)
as
select employee_id, name, division, active
from public.onpoint_get_project_sewing_active_employees();

revoke execute on function public.kms_create_tenant_user_profile(uuid,uuid,text,text,text) from public, anon, authenticated;
