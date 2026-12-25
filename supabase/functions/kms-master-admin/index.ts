// supabase/functions/kms-master-admin/index.ts
// KONVEKSI Management System - Development
// Deploy with Verify JWT = ON.
// Never expose SUPABASE_SERVICE_ROLE_KEY to the browser.

import { createClient } from "https://esm.sh/@supabase/supabase-js@2";

const corsHeaders = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
  "Content-Type": "application/json",
};

function respond(status: number, body: Record<string, unknown>) {
  return new Response(JSON.stringify(body), { status, headers: corsHeaders });
}

Deno.serve(async (req: Request) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: corsHeaders });
  if (req.method !== "POST") {
    return respond(405, { ok: false, code: "METHOD_NOT_ALLOWED", error: "Metode tidak diizinkan." });
  }

  const authorization = req.headers.get("Authorization");
  if (!authorization?.startsWith("Bearer ")) {
    return respond(401, { ok: false, code: "AUTH_REQUIRED", error: "Sesi login diperlukan." });
  }

  const url = Deno.env.get("SUPABASE_URL");
  const anonKey = Deno.env.get("SUPABASE_ANON_KEY");
  if (!url || !anonKey) {
    return respond(500, { ok: false, code: "SERVER_CONFIGURATION_ERROR", error: "Layanan belum dikonfigurasi." });
  }

  const token = authorization.slice("Bearer ".length).trim();
  if (!token) {
    return respond(401, { ok: false, code: "AUTH_REQUIRED", error: "Sesi login tidak valid." });
  }

  let body: Record<string, unknown> = {};
  try {
    body = await req.json();
  } catch {
    return respond(400, { ok: false, code: "INVALID_REQUEST", error: "Format permintaan tidak valid." });
  }
  const action = typeof body.action === "string" ? body.action : "verify";

  const userClient = createClient(url, anonKey, {
    global: { headers: { Authorization: authorization } },
    auth: { persistSession: false, autoRefreshToken: false, detectSessionInUrl: false },
  });

  const { data: authData, error: authError } = await userClient.auth.getUser(token);
  if (authError || !authData.user) {
    return respond(401, { ok: false, code: "INVALID_SESSION", error: "Sesi tidak valid atau kedaluwarsa." });
  }

  const { data: allowed, error: rpcError } = await userClient.rpc("is_master_admin");
  if (rpcError) {
    return respond(503, { ok: false, code: "AUTHORIZATION_CHECK_FAILED", error: "Pemeriksaan hak akses sementara tidak tersedia." });
  }
  if (allowed !== true) {
    return respond(403, { ok: false, code: "MASTER_ADMIN_REQUIRED", error: "Akun ini tidak memiliki akses Master Admin." });
  }

  if (action === "verify") {
    return respond(200, {
      ok: true,
      code: "MASTER_ADMIN_VERIFIED",
      authorized: true,
      user: { id: authData.user.id, email: authData.user.email ?? null },
    });
  }

  if (![
    "dashboard_overview", "tenant_list", "tenant_detail", "account_list",
    "account_create", "account_set_active", "account_audit_list",
  ].includes(action)) {
    return respond(400, { ok: false, code: "UNKNOWN_ACTION", error: "Permintaan tidak dikenali." });
  }

  // Privileged access is created only after successful Master Admin verification.
  const serviceRoleKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");
  if (!serviceRoleKey) {
    return respond(500, { ok: false, code: "SERVER_CONFIGURATION_ERROR", error: "Konfigurasi layanan data belum tersedia." });
  }

  const adminClient = createClient(url, serviceRoleKey, {
    auth: { persistSession: false, autoRefreshToken: false, detectSessionInUrl: false },
  });

  const uuidPattern = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

  // CREATE ACCOUNT: Auth identity + tenant profile + immutable audit event.
  // The database RPC validates Master Admin, tenant status, role and quota.
  if (action === "account_create") {
    const tenantId = typeof body.tenant_id === "string" ? body.tenant_id.trim() : "";
    const name = typeof body.name === "string" ? body.name.trim() : "";
    const username = typeof body.username === "string" ? body.username.trim().toLowerCase() : "";
    const role = typeof body.role === "string" ? body.role.trim().toLowerCase() : "";
    const password = typeof body.password === "string" ? body.password : "";
    const reason = typeof body.reason === "string" ? body.reason.trim() : "";

    if (!uuidPattern.test(tenantId)) {
      return respond(400, { ok: false, code: "INVALID_TENANT_ID", error: "ID tenant tidak valid." });
    }
    if (!name || name.length > 100) {
      return respond(400, { ok: false, code: "INVALID_NAME", error: "Nama wajib diisi, maksimal 100 karakter." });
    }
    if (!/^[a-z0-9._-]{3,30}$/.test(username)) {
      return respond(400, { ok: false, code: "INVALID_USERNAME", error: "Username harus 3-30 karakter: huruf kecil, angka, titik, garis bawah, atau strip." });
    }
    if (!["cs", "produksi"].includes(role)) {
      return respond(400, { ok: false, code: "INVALID_ROLE", error: "Hanya akun CS dan Produksi yang dapat dibuat." });
    }
    if (password.length < 8 || password.length > 128) {
      return respond(400, { ok: false, code: "INVALID_PASSWORD", error: "Password harus terdiri dari 8-128 karakter." });
    }
    if (reason.length < 3 || reason.length > 500) {
      return respond(400, { ok: false, code: "INVALID_REASON", error: "Alasan pembuatan akun wajib diisi (3-500 karakter)." });
    }

    // Auth email is internal and never returned to the browser.
    const internalEmail = `${username}.${crypto.randomUUID()}@login.konveksi-management.invalid`;
    const { data: created, error: createError } = await adminClient.auth.admin.createUser({
      email: internalEmail,
      password,
      email_confirm: true,
      user_metadata: { username, display_name: name },
    });

    if (createError || !created.user) {
      console.error("Master Admin account Auth creation failed:", createError?.message);
      return respond(500, { ok: false, code: "AUTH_ACCOUNT_CREATE_FAILED", error: "Gagal membuat identitas autentikasi akun." });
    }

    // Invoke the SECURITY DEFINER RPC with the caller JWT so auth.uid()
    // remains the verified Master Admin identity inside PostgreSQL.
    const { data: profileId, error: profileError } = await userClient.rpc(
      "kms_master_admin_create_account",
      {
        p_auth_user_id: created.user.id,
        p_tenant_id: tenantId,
        p_role: role,
        p_name: name,
        p_username: username,
        p_actor_auth_user_id: authData.user.id,
        p_reason: reason,
      },
    );

    if (profileError || !profileId) {
      // Compensating cleanup: remove the Auth identity if profile + audit transaction failed.
      const { error: cleanupError } = await adminClient.auth.admin.deleteUser(created.user.id);
      if (cleanupError) {
        console.error("Master Admin account rollback failed:", {
          profileError: profileError?.message,
          cleanupError: cleanupError.message,
          authUserId: created.user.id,
        });
        return respond(500, {
          ok: false,
          code: "ACCOUNT_ROLLBACK_REQUIRED",
          error: "Profil akun gagal dibuat dan pembersihan identitas Auth otomatis gagal. Perlu pemeriksaan administrator.",
        });
      }

      const dbCode = profileError?.code ?? "";
      const dbMessage = (profileError?.message ?? "").toLowerCase();
      if (dbCode === "23505") {
        return respond(409, { ok: false, code: "USERNAME_ALREADY_USED", error: "Username sudah digunakan." });
      }
      if (dbMessage.includes("kuota")) {
        return respond(409, { ok: false, code: "QUOTA_EXCEEDED", error: profileError?.message ?? "Kuota akun sudah habis." });
      }
      if (dbMessage.includes("tenant") && (dbMessage.includes("tidak aktif") || dbMessage.includes("tidak ditemukan"))) {
        return respond(409, { ok: false, code: "TENANT_NOT_ACTIVE", error: "Tenant tidak ditemukan atau tidak aktif." });
      }
      console.error("Master Admin account profile creation failed:", {
        code: profileError?.code,
        message: profileError?.message,
      });
      return respond(500, { ok: false, code: "ACCOUNT_PROFILE_CREATE_FAILED", error: "Profil akun gagal dibuat. Identitas Auth yang dibuat telah dibatalkan." });
    }

    return respond(201, {
      ok: true,
      code: "ACCOUNT_CREATED",
      data: { user_id: profileId, tenant_id: tenantId, role, username },
      message: "Akun berhasil dibuat dan aktivitasnya tercatat.",
    });
  }

  // ACTIVATE / DEACTIVATE ACCOUNT. The database function performs the
  // status update and audit insert atomically, with tenant locking.
  if (action === "account_set_active") {
    const tenantId = typeof body.tenant_id === "string" ? body.tenant_id.trim() : "";
    const userId = typeof body.user_id === "string" ? body.user_id.trim() : "";
    const active = typeof body.active === "boolean" ? body.active : null;
    const reason = typeof body.reason === "string" ? body.reason.trim() : "";

    if (!uuidPattern.test(tenantId) || !/^[a-z0-9_-]{3,64}$/i.test(userId)) {
      return respond(400, { ok: false, code: "INVALID_ACCOUNT_REFERENCE", error: "ID tenant atau akun tidak valid." });
    }
    if (active === null) {
      return respond(400, { ok: false, code: "INVALID_ACCOUNT_STATUS", error: "Status akun harus true atau false." });
    }
    if (reason.length < 3 || reason.length > 500) {
      return respond(400, { ok: false, code: "INVALID_REASON", error: "Alasan perubahan wajib diisi (3-500 karakter)." });
    }

    // Keep the caller JWT on the RPC so PostgreSQL can verify auth.uid()
    // against the Master Admin actor supplied by this request.
    const { data, error } = await userClient.rpc("kms_master_admin_set_account_active", {
      p_tenant_id: tenantId,
      p_target_user_id: userId,
      p_active: active,
      p_actor_auth_user_id: authData.user.id,
      p_reason: reason,
    });

    if (error) {
      const message = (error.message ?? "").toLowerCase();
      if (message.includes("kuota")) {
        return respond(409, { ok: false, code: "QUOTA_EXCEEDED", error: error.message });
      }
      if (message.includes("owner")) {
        return respond(403, { ok: false, code: "OWNER_PROTECTED", error: "Akun Owner tidak dapat diubah melalui fungsi ini." });
      }
      if (message.includes("tidak ditemukan")) {
        return respond(404, { ok: false, code: "ACCOUNT_NOT_FOUND", error: "Tenant atau akun tidak ditemukan." });
      }
      if (message.includes("master admin")) {
        return respond(403, { ok: false, code: "MASTER_ADMIN_REQUIRED", error: "Akun tidak memiliki kewenangan Master Admin aktif." });
      }
      if (message.includes("tenant") && message.includes("tidak aktif")) {
        return respond(409, { ok: false, code: "TENANT_NOT_ACTIVE", error: "Tenant tidak aktif; akun tidak dapat diaktifkan." });
      }
      console.error("Master Admin account status update failed:", { code: error.code, message: error.message });
      return respond(500, { ok: false, code: "ACCOUNT_STATUS_UPDATE_FAILED", error: "Gagal memperbarui status akun." });
    }

    return respond(200, {
      ok: true,
      code: data?.changed ? "ACCOUNT_STATUS_UPDATED" : "ACCOUNT_STATUS_UNCHANGED",
      data,
    });
  }

  // READ-ONLY AUDIT HISTORY. No update/delete action is exposed.
  if (action === "account_audit_list") {
    const tenantId = typeof body.tenant_id === "string" ? body.tenant_id.trim() : "";
    const limitRaw = Number(body.limit ?? 50);
    const offsetRaw = Number(body.offset ?? 0);
    const limit = Number.isInteger(limitRaw) ? Math.min(Math.max(limitRaw, 1), 100) : 50;
    const offset = Number.isInteger(offsetRaw) ? Math.max(offsetRaw, 0) : 0;
    const actionFilter = typeof body.audit_action === "string" ? body.audit_action.trim().slice(0, 80) : "";

    if (!uuidPattern.test(tenantId)) {
      return respond(400, { ok: false, code: "INVALID_TENANT_ID", error: "ID tenant tidak valid." });
    }

    let auditQuery = adminClient
      .from("kms_account_audit_logs")
      .select("audit_id,tenant_id,actor_auth_user_id,actor_type,target_user_id,account_role,action,before_data,after_data,reason,metadata,created_at", { count: "exact" })
      .eq("tenant_id", tenantId)
      .order("created_at", { ascending: false })
      .range(offset, offset + limit - 1);

    if (actionFilter) auditQuery = auditQuery.eq("action", actionFilter);
    const { data: auditRows, error: auditError, count } = await auditQuery;

    if (auditError) {
      console.error("Master Admin account audit query failed:", { code: auditError.code, message: auditError.message });
      return respond(503, { ok: false, code: "ACCOUNT_AUDIT_UNAVAILABLE", error: "Riwayat aktivitas akun belum dapat dimuat." });
    }

    return respond(200, {
      ok: true,
      code: "ACCOUNT_AUDIT_READY",
      data: {
        records: auditRows ?? [],
        total: count ?? 0,
        limit,
        offset,
        generated_at: new Date().toISOString(),
      },
    });
  }

  if (action === "tenant_list") {
    // Read-only tenant listing. Data is fetched server-side only after
    // the authenticated caller has passed the Master Admin authorization check.
    const [tenantsResult, usersResult] = await Promise.all([
      adminClient
        .from("tenants")
        .select("tenant_id,business_name,slug,status,created_at,updated_at")
        .order("created_at", { ascending: false })
        .range(0, 999),
      adminClient
        .from("users")
        .select("user_id,tenant_id,role,active")
        .range(0, 999),
    ]);

    if (tenantsResult.error || usersResult.error) {
      console.error("Master Admin tenant list query failed:", tenantsResult.error, usersResult.error);
      return respond(503, {
        ok: false,
        code: "TENANT_LIST_UNAVAILABLE",
        error: "Daftar tenant belum dapat dimuat. Silakan coba kembali.",
      });
    }

    const accountSummary = new Map<string, {
      total: number;
      owner: number;
      cs: number;
      produksi: number;
      active: number;
      inactive: number;
    }>();

    for (const user of usersResult.data ?? []) {
      if (!user.tenant_id) continue;
      const key = String(user.tenant_id);
      const summary = accountSummary.get(key) ?? {
        total: 0, owner: 0, cs: 0, produksi: 0, active: 0, inactive: 0,
      };
      summary.total += 1;
      const role = String(user.role ?? "").toLowerCase();
      if (role === "owner") summary.owner += 1;
      if (role === "cs") summary.cs += 1;
      if (role === "produksi") summary.produksi += 1;
      if (user.active === true) summary.active += 1;
      else summary.inactive += 1;
      accountSummary.set(key, summary);
    }

    const tenants = (tenantsResult.data ?? []).map((tenant) => ({
      tenant_id: tenant.tenant_id,
      business_name: tenant.business_name,
      slug: tenant.slug,
      status: tenant.status,
      created_at: tenant.created_at,
      updated_at: tenant.updated_at,
      accounts: accountSummary.get(String(tenant.tenant_id)) ?? {
        total: 0, owner: 0, cs: 0, produksi: 0, active: 0, inactive: 0,
      },
    }));

    return respond(200, {
      ok: true,
      code: "TENANT_LIST_READY",
      data: { tenants, returned: tenants.length, generated_at: new Date().toISOString() },
    });
  }

  if (action === "account_list") {
    const roleFilter = typeof body.role === "string" ? body.role.trim().toLowerCase() : "";
    const activeFilter = typeof body.active === "boolean" ? body.active : null;
    const search = typeof body.search === "string" ? body.search.trim().slice(0, 100) : "";

    if (roleFilter && !["owner", "cs", "produksi"].includes(roleFilter)) {
      return respond(400, {
        ok: false,
        code: "INVALID_ROLE_FILTER",
        error: "Filter peran tidak valid.",
      });
    }

    let usersQuery = adminClient
      .from("users")
      .select("user_id,name,username,role,active,created_at,tenant_id")
      .order("created_at", { ascending: false })
      .range(0, 999);

    if (roleFilter) usersQuery = usersQuery.eq("role", roleFilter);
    if (activeFilter !== null) usersQuery = usersQuery.eq("active", activeFilter);

    const [usersResult, tenantsResult] = await Promise.all([
      usersQuery,
      adminClient
        .from("tenants")
        .select("tenant_id,business_name,slug,status")
        .range(0, 999),
    ]);

    if (usersResult.error || tenantsResult.error) {
      console.error("Master Admin account list query failed:", usersResult.error, tenantsResult.error);
      return respond(503, {
        ok: false,
        code: "ACCOUNT_LIST_UNAVAILABLE",
        error: "Daftar akun belum dapat dimuat. Silakan coba kembali.",
      });
    }

    const tenantMap = new Map<string, { business_name: string; slug: string | null; status: string }>(
      (tenantsResult.data ?? []).map((tenant: any) => [
        String(tenant.tenant_id),
        {
          business_name: String(tenant.business_name ?? ""),
          slug: tenant.slug == null ? null : String(tenant.slug),
          status: String(tenant.status ?? ""),
        },
      ])
    );

    const accounts = (usersResult.data ?? []).map((user) => {
      const tenant = user.tenant_id ? tenantMap.get(String(user.tenant_id)) : null;
      return {
        user_id: user.user_id,
        name: user.name,
        username: user.username,
        role: user.role,
        active: user.active,
        created_at: user.created_at,
        tenant_id: user.tenant_id,
        business_name: tenant?.business_name ?? "Tenant tidak ditemukan",
        tenant_slug: tenant?.slug ?? null,
        tenant_status: tenant?.status ?? null,
      };
    }).filter((account) => {
      if (!search) return true;
      const needle = search.toLowerCase();
      return [
        account.name,
        account.username,
        account.business_name,
      ].some((value) => String(value ?? "").toLowerCase().includes(needle));
    });

    return respond(200, {
      ok: true,
      code: "ACCOUNT_LIST_READY",
      data: {
        accounts,
        returned: accounts.length,
        generated_at: new Date().toISOString(),
      },
    });
  }

  if (action === "tenant_detail") {
    const tenantId = typeof body.tenant_id === "string" ? body.tenant_id.trim() : "";
    const uuidPattern = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

    if (!uuidPattern.test(tenantId)) {
      return respond(400, {
        ok: false,
        code: "INVALID_TENANT_ID",
        error: "ID tenant tidak valid.",
      });
    }

    const [
      tenantResult,
      usersResult,
      ordersResult,
      customersResult,
      paymentsResult,
    ] = await Promise.all([
      adminClient
        .from("tenants")
        .select("tenant_id,business_name,slug,status,created_at,updated_at")
        .eq("tenant_id", tenantId)
        .maybeSingle(),
      adminClient
        .from("users")
        .select("user_id,name,username,role,active,created_at")
        .eq("tenant_id", tenantId)
        .order("created_at", { ascending: true })
        .range(0, 499),
      adminClient
        .from("orders")
        .select("order_id", { count: "exact", head: true })
        .eq("tenant_id", tenantId),
      adminClient
        .from("customers")
        .select("customer_id", { count: "exact", head: true })
        .eq("tenant_id", tenantId),
      adminClient
        .from("payments")
        .select("payment_id,amount", { count: "exact" })
        .eq("tenant_id", tenantId)
        .range(0, 999),
    ]);

    const detailErrors = [
      tenantResult.error,
      usersResult.error,
      ordersResult.error,
      customersResult.error,
      paymentsResult.error,
    ].filter(Boolean);

    if (detailErrors.length > 0) {
      console.error("Master Admin tenant detail query failed:", detailErrors);
      return respond(503, {
        ok: false,
        code: "TENANT_DETAIL_UNAVAILABLE",
        error: "Detail tenant belum dapat dimuat. Silakan coba kembali.",
      });
    }

    if (!tenantResult.data) {
      return respond(404, {
        ok: false,
        code: "TENANT_NOT_FOUND",
        error: "Tenant tidak ditemukan.",
      });
    }

    const users = usersResult.data ?? [];
    const payments = paymentsResult.data ?? [];
    const accountSummary = {
      total: users.length,
      owner: users.filter((user) => String(user.role).toLowerCase() === "owner").length,
      cs: users.filter((user) => String(user.role).toLowerCase() === "cs").length,
      produksi: users.filter((user) => String(user.role).toLowerCase() === "produksi").length,
      active: users.filter((user) => user.active === true).length,
      inactive: users.filter((user) => user.active !== true).length,
    };

    return respond(200, {
      ok: true,
      code: "TENANT_DETAIL_READY",
      data: {
        tenant: tenantResult.data,
        accounts: accountSummary,
        users,
        operations: {
          orders_total: ordersResult.count ?? 0,
          customers_total: customersResult.count ?? 0,
          payments_count: paymentsResult.count ?? 0,
          payments_amount_total: payments.reduce(
            (sum, payment) => sum + Number(payment.amount ?? 0),
            0
          ),
        },
        generated_at: new Date().toISOString(),
      },
    });
  }

  const [
    tenantsTotalResult,
    tenantsActiveResult,
    tenantsSuspendedResult,
    tenantsClosedResult,
    usersTotalResult,
    usersActiveResult,
    usersInactiveResult,
    ordersResult,
    customersResult,
    paymentsResult,
  ] = await Promise.all([
    adminClient.from("tenants").select("tenant_id", { count: "exact", head: true }),
    adminClient.from("tenants").select("tenant_id", { count: "exact", head: true }).eq("status", "active"),
    adminClient.from("tenants").select("tenant_id", { count: "exact", head: true }).eq("status", "suspended"),
    adminClient.from("tenants").select("tenant_id", { count: "exact", head: true }).eq("status", "closed"),
    adminClient.from("users").select("user_id", { count: "exact", head: true }),
    adminClient.from("users").select("user_id", { count: "exact", head: true }).eq("active", true),
    adminClient.from("users").select("user_id", { count: "exact", head: true }).eq("active", false),
    adminClient.from("orders").select("order_id", { count: "exact", head: true }),
    adminClient.from("customers").select("customer_id", { count: "exact", head: true }),
    adminClient.from("payments").select("payment_id", { count: "exact", head: true }),
  ]);

  const queryErrors = [
    tenantsTotalResult.error, tenantsActiveResult.error, tenantsSuspendedResult.error,
    tenantsClosedResult.error, usersTotalResult.error, usersActiveResult.error,
    usersInactiveResult.error, ordersResult.error, customersResult.error, paymentsResult.error,
  ].filter(Boolean);

  if (queryErrors.length > 0) {
    console.error("Master Admin dashboard query failed:", queryErrors);
    return respond(503, {
      ok: false,
      code: "DASHBOARD_DATA_UNAVAILABLE",
      error: "Data dashboard belum dapat dimuat. Silakan periksa konfigurasi server.",
    });
  }

  return respond(200, {
    ok: true,
    code: "DASHBOARD_OVERVIEW_READY",
    data: {
      tenants: {
        total: tenantsTotalResult.count ?? 0,
        active: tenantsActiveResult.count ?? 0,
        suspended: tenantsSuspendedResult.count ?? 0,
        closed: tenantsClosedResult.count ?? 0,
      },
      users: {
        total: usersTotalResult.count ?? 0,
        active: usersActiveResult.count ?? 0,
        inactive: usersInactiveResult.count ?? 0,
      },
      orders: { total: ordersResult.count ?? 0 },
      customers: { total: customersResult.count ?? 0 },
      payments: { total: paymentsResult.count ?? 0 },
      generated_at: new Date().toISOString(),
    },
  });
});
