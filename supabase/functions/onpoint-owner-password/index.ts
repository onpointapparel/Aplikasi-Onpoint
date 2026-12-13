// ONPOINT APPAREL - Owner-only password management
// Supabase Edge Function. Verify JWT must remain enabled.
// SUPABASE_SERVICE_ROLE_KEY is used server-side only and is never returned.

import { createClient } from "https://esm.sh/@supabase/supabase-js@2.120.0";

const corsHeaders = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
  "Content-Type": "application/json",
};

function respond(status: number, body: Record<string, unknown>) {
  return new Response(JSON.stringify(body), { status, headers: corsHeaders });
}

function isMissingTenantColumn(error: { code?: string; message?: string } | null) {
  if (!error) return false;
  const code = String(error.code ?? "");
  const message = String(error.message ?? "").toLowerCase();
  return (
    code === "42703" ||
    code === "PGRST204" ||
    (message.includes("tenant_id") &&
      (message.includes("does not exist") || message.includes("could not find")))
  );
}

function isMissingTenantTable(error: { code?: string; message?: string } | null) {
  if (!error) return false;
  const code = String(error.code ?? "");
  const message = String(error.message ?? "").toLowerCase();
  return (
    code === "42P01" ||
    code === "PGRST205" ||
    (message.includes("tenants") &&
      (message.includes("does not exist") || message.includes("could not find the table")))
  );
}

Deno.serve(async (req: Request) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: corsHeaders });
  if (req.method !== "POST") {
    return respond(405, { ok: false, code: "METHOD_NOT_ALLOWED", error: "Metode tidak diizinkan." });
  }

  const authorization = req.headers.get("Authorization") ?? "";
  const token = authorization.replace(/^Bearer\s+/i, "").trim();
  if (!token) {
    return respond(401, { ok: false, code: "AUTH_REQUIRED", error: "Sesi Owner diperlukan." });
  }

  const supabaseUrl = Deno.env.get("SUPABASE_URL");
  const serviceRoleKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");
  const anonKey = Deno.env.get("SUPABASE_ANON_KEY") ?? Deno.env.get("SUPABASE_PUBLISHABLE_KEY");
  if (!supabaseUrl || !serviceRoleKey || !anonKey) {
    console.error("onpoint-owner-password configuration missing", {
      hasUrl: Boolean(supabaseUrl),
      hasServiceRoleKey: Boolean(serviceRoleKey),
      hasAnonOrPublishableKey: Boolean(anonKey),
    });
    return respond(500, { ok: false, code: "SERVER_CONFIGURATION_ERROR", error: "Layanan pengelolaan password belum dikonfigurasi." });
  }

  const admin = createClient(supabaseUrl, serviceRoleKey, {
    auth: { persistSession: false, autoRefreshToken: false, detectSessionInUrl: false },
  });
  const caller = createClient(supabaseUrl, anonKey, {
    global: { headers: { Authorization: authorization } },
    auth: { persistSession: false, autoRefreshToken: false, detectSessionInUrl: false },
  });

  try {
    const { data: authData, error: authError } = await caller.auth.getUser(token);
    if (authError || !authData.user) {
      return respond(401, { ok: false, code: "INVALID_SESSION", error: "Sesi tidak valid atau sudah kedaluwarsa." });
    }

    // Support both the dedicated single-business Production schema and the
    // tenant-aware Development schema. A tenant-scoped schema must fail closed
    // if the tenant record is missing or inactive.
    const ownerWithTenant = await admin
      .from("users")
      .select("user_id, auth_user_id, role, active, name, tenant_id")
      .eq("auth_user_id", authData.user.id)
      .maybeSingle();

    let owner: Record<string, unknown> | null = null;
    let tenantScoped = false;

    if (ownerWithTenant.error && isMissingTenantColumn(ownerWithTenant.error)) {
      // Do not silently drop tenant scoping if a multi-tenant schema has a
      // stale PostgREST cache or partial migration. The single-business
      // fallback is allowed only when public.tenants itself is absent.
      const tenantSchemaProbe = await admin
        .from("tenants")
        .select("tenant_id")
        .limit(1);

      if (!isMissingTenantTable(tenantSchemaProbe.error)) {
        console.error("onpoint-owner-password tenant schema mismatch", {
          code: tenantSchemaProbe.error?.code,
          message: tenantSchemaProbe.error?.message,
        });
        return respond(503, { ok: false, code: "TENANT_SCHEMA_UNAVAILABLE", error: "Struktur tenant tidak dapat diverifikasi. Pengelolaan password dihentikan demi keamanan." });
      }

      // Production currently has one business per Supabase project and does
      // not have public.tenants or users.tenant_id. Its active Owner mapping
      // is the business boundary.
      const singleBusinessOwner = await admin
        .from("users")
        .select("user_id, auth_user_id, role, active, name")
        .eq("auth_user_id", authData.user.id)
        .maybeSingle();

      if (singleBusinessOwner.error) {
        console.error("onpoint-owner-password owner lookup failed", {
          code: singleBusinessOwner.error.code,
          message: singleBusinessOwner.error.message,
        });
        return respond(503, { ok: false, code: "OWNER_LOOKUP_UNAVAILABLE", error: "Data akun Owner tidak dapat diverifikasi." });
      }
      owner = singleBusinessOwner.data as Record<string, unknown> | null;
    } else if (ownerWithTenant.error) {
      console.error("onpoint-owner-password tenant-aware owner lookup failed", {
        code: ownerWithTenant.error.code,
        message: ownerWithTenant.error.message,
      });
      return respond(503, { ok: false, code: "OWNER_LOOKUP_UNAVAILABLE", error: "Data akun Owner tidak dapat diverifikasi." });
    } else {
      owner = ownerWithTenant.data as Record<string, unknown> | null;
      if (owner?.tenant_id) {
        const { data: tenant, error: tenantError } = await admin
          .from("tenants")
          .select("tenant_id, status")
          .eq("tenant_id", String(owner.tenant_id))
          .maybeSingle();

        if (tenantError || !tenant || String(tenant.status).toLowerCase() !== "active") {
          return respond(403, { ok: false, code: "TENANT_INACTIVE", error: "Tenant tidak ditemukan atau tidak aktif." });
        }
        tenantScoped = true;
      }
    }

    if (
      !owner ||
      owner.active !== true ||
      String(owner.role ?? "").toLowerCase() !== "owner" ||
      (ownerWithTenant.error === null && !owner.tenant_id)
    ) {
      return respond(403, { ok: false, code: "OWNER_REQUIRED", error: "Fitur ini hanya dapat digunakan oleh Owner aktif." });
    }

    let body: Record<string, unknown>;
    try {
      const parsed = await req.json();
      if (!parsed || typeof parsed !== "object" || Array.isArray(parsed)) {
        return respond(400, { ok: false, code: "INVALID_REQUEST", error: "Format permintaan tidak valid." });
      }
      body = parsed as Record<string, unknown>;
    } catch {
      return respond(400, { ok: false, code: "INVALID_JSON", error: "Format JSON tidak valid." });
    }

    const action = String(body.action ?? "");

    if (action === "list") {
      let staffQuery = admin
        .from("users")
        .select("user_id, auth_user_id, role, name, active")
        .in("role", ["cs", "produksi"])
        .not("auth_user_id", "is", null)
        .order("role", { ascending: true })
        .order("created_at", { ascending: true });

      if (tenantScoped) staffQuery = staffQuery.eq("tenant_id", String(owner.tenant_id));
      const { data: staff, error: staffError } = await staffQuery;

      if (staffError) {
        console.error("onpoint-owner-password list failed", { code: staffError.code, message: staffError.message });
        return respond(503, { ok: false, code: "ACCOUNT_LIST_UNAVAILABLE", error: "Daftar akun tidak dapat dimuat." });
      }

      const users = [
        {
          user_id: owner.user_id,
          role: "owner",
          name: owner.name ?? "Owner",
          username: owner.name ?? "Owner",
          active: owner.active === true,
          is_self: true,
        },
        ...(staff ?? []).map((user: Record<string, unknown>) => ({
          user_id: user.user_id,
          role: String(user.role ?? "").toLowerCase(),
          name: user.name ?? "",
          username: user.name ?? "",
          active: user.active === true,
          is_self: false,
        })),
      ];

      return respond(200, { ok: true, users });
    }

    if (action !== "update_password") {
      return respond(400, { ok: false, code: "UNKNOWN_ACTION", error: "Permintaan tidak dikenali." });
    }

    const targetUserId = typeof body.target_user_id === "string" ? body.target_user_id.trim() : "";
    const currentPassword = typeof body.current_password === "string" ? body.current_password : "";
    const newPassword = typeof body.new_password === "string" ? body.new_password : "";

    // public.users.user_id is a text identifier in the single-business
    // Production schema; do not assume it is the Auth UUID. Supabase Auth
    // identity is independently checked through auth_user_id below.
    if (!targetUserId || targetUserId.length > 128 || /[\u0000-\u001f]/.test(targetUserId)) {
      return respond(400, { ok: false, code: "INVALID_TARGET", error: "Akun tujuan tidak valid." });
    }
    if (!currentPassword || currentPassword.length > 128) {
      return respond(400, { ok: false, code: "CURRENT_PASSWORD_REQUIRED", error: "Masukkan password Owner saat ini untuk verifikasi." });
    }
    if (newPassword.length < 8 || newPassword.length > 128) {
      return respond(400, { ok: false, code: "INVALID_NEW_PASSWORD", error: "Password baru harus terdiri dari 8-128 karakter." });
    }
    if (!authData.user.email) {
      return respond(403, { ok: false, code: "OWNER_EMAIL_MISSING", error: "Email autentikasi Owner tidak tersedia." });
    }

    // Re-authenticate the Owner before every password reset using a
    // dedicated non-persistent client, separate from the caller JWT client.
    const reauthClient = createClient(supabaseUrl, anonKey, {
      auth: { persistSession: false, autoRefreshToken: false, detectSessionInUrl: false },
    });
    const { data: reauth, error: reauthError } = await reauthClient.auth.signInWithPassword({
      email: authData.user.email,
      password: currentPassword,
    });
    if (reauthError || !reauth.user || reauth.user.id !== authData.user.id) {
      return respond(401, { ok: false, code: "OWNER_REAUTH_FAILED", error: "Password Owner saat ini tidak cocok." });
    }

    // The target must be in the Owner's tenant. Only CS/Produksi may be reset;
    // Owner can only reset their own currently authenticated account.
    let target: Record<string, unknown> | null = null;
    let targetError: { code?: string; message?: string } | null = null;

    if (tenantScoped) {
      const targetResult = await admin
        .from("users")
        .select("user_id, auth_user_id, role, name, tenant_id")
        .eq("user_id", targetUserId)
        .eq("tenant_id", String(owner.tenant_id))
        .maybeSingle();
      target = targetResult.data as Record<string, unknown> | null;
      targetError = targetResult.error;
    } else {
      const targetResult = await admin
        .from("users")
        .select("user_id, auth_user_id, role, name")
        .eq("user_id", targetUserId)
        .maybeSingle();
      target = targetResult.data as Record<string, unknown> | null;
      targetError = targetResult.error;
    }

    const targetAuthUserId = target && typeof target.auth_user_id === "string"
      ? target.auth_user_id
      : "";
    if (targetError || !target || !targetAuthUserId) {
      return respond(404, { ok: false, code: "TARGET_NOT_FOUND", error: "Akun tujuan tidak ditemukan atau belum terhubung ke Supabase Auth." });
    }

    const targetRole = String(target.role ?? "").toLowerCase();
    if (!["owner", "cs", "produksi"].includes(targetRole)) {
      return respond(403, { ok: false, code: "ROLE_NOT_ALLOWED", error: "Role akun ini tidak dapat diubah melalui menu Owner." });
    }
    if (targetRole === "owner" && targetAuthUserId !== authData.user.id) {
      return respond(403, { ok: false, code: "OWNER_TARGET_PROTECTED", error: "Owner hanya dapat mengganti password akunnya sendiri." });
    }
    if (targetRole !== "owner" && targetAuthUserId === authData.user.id) {
      return respond(403, { ok: false, code: "ROLE_MAPPING_INVALID", error: "Pemetaan role akun tidak valid." });
    }
    if (newPassword === currentPassword) {
      return respond(400, { ok: false, code: "PASSWORD_MATCHES_OWNER", error: "Password baru tidak boleh sama dengan password Owner." });
    }

    const { error: updateError } = await admin.auth.admin.updateUserById(
      targetAuthUserId,
      { password: newPassword },
    );
    if (updateError) {
      console.error("onpoint-owner-password update failed", { code: updateError.status, message: updateError.message });
      return respond(500, { ok: false, code: "PASSWORD_UPDATE_FAILED", error: "Password akun gagal diperbarui." });
    }

    return respond(200, {
      ok: true,
      code: "PASSWORD_UPDATED",
      target: {
        user_id: target.user_id,
        role: targetRole,
        name: target.name ?? "",
        username: target.name ?? "",
      },
      message: "Password akun berhasil diperbarui.",
    });
  } catch (error) {
    console.error("onpoint-owner-password unexpected error", {
      message: error instanceof Error ? error.message : "Unknown error",
    });
    return respond(500, { ok: false, code: "INTERNAL_ERROR", error: "Terjadi kesalahan saat mengelola password." });
  }
});
