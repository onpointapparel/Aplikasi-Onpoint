
import { createClient } from "https://esm.sh/@supabase/supabase-js@2";

const corsHeaders = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers":
    "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};

function jsonResponse(body: unknown, status = 200) {
  return new Response(JSON.stringify(body), {
    status,
    headers: {
      ...corsHeaders,
      "Content-Type": "application/json",
    },
  });
}

Deno.serve(async (req: Request) => {
  if (req.method === "OPTIONS") {
    return new Response("ok", { headers: corsHeaders });
  }

  if (req.method !== "POST") {
    return jsonResponse({ error: "Method not allowed." }, 405);
  }

  try {
    // 1. Validasi sesi Owner.
    const authorization = req.headers.get("Authorization") ?? "";
    const accessToken = authorization.replace(/^Bearer\s+/i, "").trim();

    if (!accessToken) {
      return jsonResponse({ error: "Sesi Owner diperlukan." }, 401);
    }

    // 2. Ambil konfigurasi Supabase.
    const supabaseUrl = Deno.env.get("SUPABASE_URL");
    const serviceRoleKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");

    const anonKey =
      Deno.env.get("SUPABASE_ANON_KEY") ??
      Deno.env.get("SUPABASE_PUBLISHABLE_KEY");

    if (!supabaseUrl || !serviceRoleKey || !anonKey) {
      console.error("kms-admin configuration missing");
      return jsonResponse(
        { error: "Konfigurasi layanan admin belum lengkap." },
        500,
      );
    }

    // 3. Client backend dan client untuk validasi sesi.
    const admin = createClient(supabaseUrl, serviceRoleKey, {
      auth: {
        persistSession: false,
        autoRefreshToken: false,
      },
    });

    const caller = createClient(supabaseUrl, anonKey, {
      global: {
        headers: {
          Authorization: `Bearer ${accessToken}`,
        },
      },
      auth: {
        persistSession: false,
        autoRefreshToken: false,
      },
    });

    // 4. Validasi token Auth.
    const { data: authData, error: authError } =
      await caller.auth.getUser(accessToken);

    if (authError || !authData.user) {
      return jsonResponse(
        { error: "Sesi tidak valid atau sudah kedaluwarsa." },
        401,
      );
    }

    // 5. Ambil profil Owner beserta tenant.
    const { data: ownerProfile, error: ownerError } = await admin
      .from("users")
      .select("role, active, tenant_id")
      .eq("auth_user_id", authData.user.id)
      .maybeSingle();

    if (
      ownerError ||
      !ownerProfile ||
      ownerProfile.active !== true ||
      String(ownerProfile.role).toLowerCase() !== "owner" ||
      !ownerProfile.tenant_id
    ) {
      return jsonResponse(
        { error: "Hanya Owner aktif dengan tenant yang valid." },
        403,
      );
    }

    const tenantId = ownerProfile.tenant_id;

    // 6. Pastikan tenant masih aktif.
    const { data: tenant, error: tenantError } = await admin
      .from("tenants")
      .select("tenant_id, status")
      .eq("tenant_id", tenantId)
      .maybeSingle();

    if (
      tenantError ||
      !tenant ||
      tenant.status !== "active"
    ) {
      return jsonResponse(
        { error: "Tenant tidak ditemukan atau sedang tidak aktif." },
        403,
      );
    }

    // 7. Baca permintaan.
    let body: Record<string, unknown>;

    try {
      const parsedBody = await req.json();

      if (
        !parsedBody ||
        typeof parsedBody !== "object" ||
        Array.isArray(parsedBody)
      ) {
        return jsonResponse({ error: "Format permintaan tidak valid." }, 400);
      }

      body = parsedBody as Record<string, unknown>;
    } catch {
      return jsonResponse({ error: "Format JSON tidak valid." }, 400);
    }

    const action = String(body.action ?? "");

    // =====================================================
    // ACTION: LIST
    // Hanya menampilkan pengguna tenant Owner yang login.
    // =====================================================

    if (action === "list") {
      const { data, error } = await admin
        .from("users")
        .select("user_id, name, username, role, active, created_at")
        .eq("tenant_id", tenantId)
        .order("created_at", { ascending: true });

      if (error) {
        console.error("kms-admin list failed", {
          code: error.code,
          message: error.message,
        });

        return jsonResponse(
          { error: "Gagal mengambil daftar pengguna." },
          500,
        );
      }

      return jsonResponse({
        ok: true,
        users: data ?? [],
      });
    }

    // =====================================================
    // ACTION: CREATE
    // Membuat Auth user dan profil dengan validasi kuota DB.
    // =====================================================

    if (action === "create") {
      const name = String(body.name ?? "").trim();
      const username = String(body.username ?? "").trim().toLowerCase();
      const role = String(body.role ?? "").trim().toLowerCase();
      const password = String(body.password ?? "");

      if (!name || name.length > 100) {
        return jsonResponse(
          { error: "Nama wajib diisi, maksimal 100 karakter." },
          400,
        );
      }

      if (!/^[a-z0-9._-]{3,30}$/.test(username)) {
        return jsonResponse(
          {
            error:
              "Username harus 3-30 karakter: huruf kecil, angka, titik, garis bawah, atau strip.",
          },
          400,
        );
      }

      if (!["cs", "produksi"].includes(role)) {
        return jsonResponse(
          {
            error:
              "Role yang dapat dibuat melalui menu ini hanya CS/Admin atau Produksi.",
          },
          400,
        );
      }

      if (password.length < 8) {
        return jsonResponse(
          { error: "Password minimal 8 karakter." },
          400,
        );
      }

      // Periksa username secara tepat.
      // Username diperiksa secara global agar tidak duplikat.
      const { data: existing, error: existingError } = await admin
        .from("users")
        .select("user_id")
        .eq("username", username)
        .limit(1)
        .maybeSingle();

      if (existingError) {
        console.error("kms-admin username check failed", {
          code: existingError.code,
          message: existingError.message,
        });

        return jsonResponse(
          { error: "Tidak dapat memeriksa ketersediaan username." },
          500,
        );
      }

      if (existing) {
        return jsonResponse(
          { error: "Username sudah digunakan." },
          409,
        );
      }

      // Buat akun Auth terlebih dahulu.
      const internalEmail =
        `${username}.${crypto.randomUUID().slice(0, 8)}` +
        "@login.konveksi-management.invalid";

      const { data: created, error: createError } =
        await admin.auth.admin.createUser({
          email: internalEmail,
          password,
          email_confirm: true,
          user_metadata: {
            username,
            display_name: name,
          },
        });

      if (createError || !created.user) {
        console.error("kms-admin Auth user creation failed", {
          message: createError?.message,
        });

        return jsonResponse(
          { error: "Gagal membuat akun autentikasi." },
          500,
        );
      }

      // Buat profil melalui fungsi database.
      // Fungsi ini mengunci tenant dan memeriksa kuota
      // sebelum profil akun dibuat.
      const { data: profileId, error: profileError } =
        await admin.rpc("kms_create_tenant_user_profile", {
          p_auth_user_id: created.user.id,
          p_tenant_id: tenantId,
          p_role: role,
          p_name: name,
          p_username: username,
        });

      if (profileError || !profileId) {
        console.error("kms-admin profile creation failed", {
          code: profileError?.code,
          message: profileError?.message,
        });

        // Rollback Auth user jika profil gagal dibuat.
        const { error: cleanupError } =
          await admin.auth.admin.deleteUser(created.user.id);

        if (cleanupError) {
          console.error("kms-admin Auth cleanup failed", {
            message: cleanupError.message,
            authUserId: created.user.id,
          });

          return jsonResponse(
            {
              error:
                "Profil gagal dibuat dan penghapusan akun Auth otomatis juga gagal. Perlu pemeriksaan administrator.",
            },
            500,
          );
        }

        // Kuota habis.
        if (
          profileError?.message?.toLowerCase().includes("kuota")
        ) {
          return jsonResponse(
            {
              error: profileError.message,
              code: "QUOTA_EXCEEDED",
            },
            409,
          );
        }

        return jsonResponse(
          {
            error:
              "Gagal menyimpan profil pengguna. Akun Auth yang dibuat telah dibatalkan.",
          },
          500,
        );
      }

      return jsonResponse({
        ok: true,
        user_id: profileId,
        message: "Pengguna berhasil dibuat.",
      });
    }

    // =====================================================
    // ACTION: SET-ACTIVE
    // Hanya mengelola akun CS/Produksi dalam tenant sendiri.
    // =====================================================

    if (action === "set-active") {
      const userId = String(body.user_id ?? "").trim();

      if (typeof body.active !== "boolean") {
        return jsonResponse(
          { error: "Status akun harus berupa true atau false." },
          400,
        );
      }

      if (!userId) {
        return jsonResponse(
          { error: "ID pengguna wajib diisi." },
          400,
        );
      }

      const active = body.active;

      // Target wajib berasal dari tenant Owner.
      const { data: target, error: targetError } = await admin
        .from("users")
        .select("user_id, role, auth_user_id, active")
        .eq("user_id", userId)
        .eq("tenant_id", tenantId)
        .maybeSingle();

      if (targetError || !target) {
        return jsonResponse(
          { error: "Pengguna tidak ditemukan." },
          404,
        );
      }

      const targetRole = String(target.role).toLowerCase();

      if (targetRole === "owner") {
        return jsonResponse(
          { error: "Akun Owner tidak dapat dinonaktifkan melalui menu ini." },
          403,
        );
      }

      if (!["cs", "produksi"].includes(targetRole)) {
        return jsonResponse(
          { error: "Role pengguna tidak dapat dikelola melalui menu ini." },
          403,
        );
      }

      if (target.auth_user_id === authData.user.id) {
        return jsonResponse(
          { error: "Anda tidak dapat mengubah status akun sendiri." },
          403,
        );
      }

      const { error: updateError } = await admin
        .from("users")
        .update({
          active,
          updated_at: new Date().toISOString(),
        })
        .eq("user_id", userId)
        .eq("tenant_id", tenantId);

      if (updateError) {
        console.error("kms-admin set-active failed", {
          code: updateError.code,
          message: updateError.message,
        });

        return jsonResponse(
          { error: "Gagal memperbarui status akun." },
          500,
        );
      }

      return jsonResponse({
        ok: true,
        message: "Status akun berhasil diperbarui.",
      });
    }

    return jsonResponse(
      { error: "Action tidak dikenal." },
      400,
    );

  } catch (error) {
    console.error("kms-admin unexpected error", {
      message:
        error instanceof Error ? error.message : "Unknown error",
    });

    return jsonResponse(
      { error: "Terjadi kesalahan pada layanan manajemen pengguna." },
      500,
    );
  }
});
