import { createClient } from "https://esm.sh/@supabase/supabase-js@2";

const corsHeaders = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};

function jsonResponse(body: unknown, status = 200) {
  return new Response(JSON.stringify(body), {
    status,
    headers: { ...corsHeaders, "Content-Type": "application/json" },
  });
}

Deno.serve(async (req: Request) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: corsHeaders });
  if (req.method !== "POST") return jsonResponse({ error: "Method not allowed." }, 405);

  try {
    const body = await req.json();
    const action = String(body?.action ?? "");
    const role = String(body?.role ?? "").trim().toLowerCase();
    const username = String(body?.username ?? "").trim().toLowerCase();
    const password = String(body?.password ?? "");

    if (action !== "login") return jsonResponse({ error: "Action tidak valid." }, 400);
    if (!/^[a-z0-9._-]{3,30}$/.test(username) ||
        !["owner", "cs", "produksi"].includes(role) || !password) {
      return jsonResponse({ error: "Username, role, atau password tidak sesuai." }, 401);
    }

    const supabaseUrl = Deno.env.get("SUPABASE_URL");
    const serviceRoleKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");
    const anonKey = Deno.env.get("SUPABASE_ANON_KEY") ??
      Deno.env.get("SUPABASE_PUBLISHABLE_KEY");

    if (!supabaseUrl || !serviceRoleKey || !anonKey) {
      console.error("kms-auth configuration missing", {
        hasUrl: Boolean(supabaseUrl),
        hasServiceRoleKey: Boolean(serviceRoleKey),
        hasAnonOrPublishableKey: Boolean(anonKey),
      });
      return jsonResponse({
        error: "Konfigurasi autentikasi server belum lengkap. Hubungi administrator."
      }, 500);
    }

    const adminClient = createClient(supabaseUrl, serviceRoleKey, {
      auth: { persistSession: false, autoRefreshToken: false },
    });

    const { data: profile, error: profileError } = await adminClient
      .from("users")
      .select("auth_user_id, role, active, tenant_id")
      .eq("username", username)
      .maybeSingle();

    if (profileError) {
      console.error("kms-auth profile lookup failed", {
        code: profileError.code, message: profileError.message,
      });
      return jsonResponse({
        error: "Tidak dapat memeriksa akun pengguna. Periksa konfigurasi database."
      }, 500);
    }

    if (!profile || profile.active !== true ||
        String(profile.role ?? "").toLowerCase() !== role ||
        !profile.auth_user_id || !profile.tenant_id) {
      return jsonResponse({
        error: "Username, role, atau password tidak sesuai."
      }, 401);
    }

    // Block login for suspended/closed tenants before issuing a session.
    const { data: tenant, error: tenantError } = await adminClient
      .from("tenants")
      .select("status")
      .eq("tenant_id", profile.tenant_id)
      .maybeSingle();

    if (tenantError) {
      console.error("kms-auth tenant status lookup failed:", {
        code: tenantError.code, message: tenantError.message
      });
      return jsonResponse({
        error: "Status bisnis belum dapat diverifikasi. Silakan coba kembali."
      }, 503);
    }
    if (!tenant || tenant.status !== "active") {
      return jsonResponse({
        error: "Akun bisnis sedang tidak aktif. Hubungi administrator."
      }, 403);
    }

    const { data: authResult, error: authLookupError } =
      await adminClient.auth.admin.getUserById(profile.auth_user_id);
    const internalEmail = authResult?.user?.email;

    if (authLookupError || !internalEmail) {
      console.error("kms-auth linked Auth user lookup failed", {
        message: authLookupError?.message ?? "Email tidak tersedia.",
      });
      return jsonResponse({
        error: "Akun login belum terhubung dengan benar. Hubungi administrator."
      }, 401);
    }

    const authClient = createClient(supabaseUrl, anonKey, {
      auth: { persistSession: false, autoRefreshToken: false },
    });

    const { data: signInData, error: signInError } =
      await authClient.auth.signInWithPassword({
        email: internalEmail, password,
      });

    if (signInError || !signInData.session) {
      console.warn("kms-auth password verification rejected", {
        status: signInError?.status, message: signInError?.message,
      });
      return jsonResponse({
        error: "Username, role, atau password tidak sesuai."
      }, 401);
    }

    return jsonResponse({
      ok: true,
      session: {
        access_token: signInData.session.access_token,
        refresh_token: signInData.session.refresh_token,
      },
    });
  } catch (error) {
    console.error("kms-auth unexpected error", {
      message: error instanceof Error ? error.message : "Unknown error",
    });
    return jsonResponse({
      error: "Terjadi kesalahan pada layanan login. Periksa Logs Edge Function."
    }, 500);
  }
});
