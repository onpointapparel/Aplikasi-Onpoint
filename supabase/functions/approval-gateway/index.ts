// Private mockup approval gateway.
// Public access is limited to high-entropy, per-order approval tokens.
// Service-role credentials remain server-side and are never returned.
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

function storagePath(value: unknown, orderId: string): string | null {
  const raw = typeof value === "string" ? value.trim() : "";
  if (!raw) return null;
  const markers = [
    "/storage/v1/object/public/design-mockups/",
    "/storage/v1/object/sign/design-mockups/",
  ];
  for (const marker of markers) {
    const at = raw.indexOf(marker);
    if (at >= 0) {
      const path = raw.slice(at + marker.length).split("?")[0];
      return path.startsWith(`orders/${orderId}/`) ? path : null;
    }
  }
  if (raw.startsWith(`orders/${orderId}/`)) return raw;
  return null;
}

Deno.serve(async (req: Request) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: corsHeaders });
  if (req.method !== "POST") return respond(405, { ok: false, error: "Metode tidak diizinkan." });

  const url = Deno.env.get("SUPABASE_URL");
  const serviceRoleKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");
  if (!url || !serviceRoleKey) {
    return respond(500, { ok: false, error: "Layanan approval belum dikonfigurasi." });
  }

  let body: Record<string, unknown>;
  try {
    const parsed = await req.json();
    if (!parsed || typeof parsed !== "object" || Array.isArray(parsed)) {
      return respond(400, { ok: false, error: "Format permintaan tidak valid." });
    }
    body = parsed as Record<string, unknown>;
  } catch {
    return respond(400, { ok: false, error: "Format JSON tidak valid." });
  }

  const action = String(body.action ?? "");
  const token = String(body.token ?? "").trim();
  if (!/^[a-f0-9]{48,64}$/i.test(token)) {
    return respond(404, { ok: false, error: "Link approval tidak valid atau sudah kedaluwarsa." });
  }
  if (!["getApproval", "approveDesign"].includes(action)) {
    return respond(400, { ok: false, error: "Permintaan tidak dikenali." });
  }

  const admin = createClient(url, serviceRoleKey, {
    auth: { persistSession: false, autoRefreshToken: false, detectSessionInUrl: false },
  });

  const { data: order, error: orderError } = await admin
    .from("orders")
    .select("order_id,tenant_id,customer,sablon,kain,total_qty,design_version,design_mockup_cloud,approval_status,approval_note,approval_revision_count,approval_created_at,approved_at,approved_by_customer,status")
    .eq("approval_token", token)
    .maybeSingle();

  if (orderError) {
    console.error("Approval order lookup failed:", orderError.message);
    return respond(503, { ok: false, error: "Data approval sementara tidak dapat dimuat." });
  }
  if (!order) return respond(404, { ok: false, error: "Link approval tidak valid atau sudah kedaluwarsa." });

  const { data: tenant, error: tenantError } = await admin
    .from("tenants")
    .select("status")
    .eq("tenant_id", order.tenant_id)
    .maybeSingle();
  if (tenantError || !tenant || tenant.status !== "active") {
    return respond(410, { ok: false, error: "Link approval tidak tersedia karena akun bisnis sedang tidak aktif." });
  }

  if (action === "getApproval") {
    let mockupUrl: string | null = null;
    const path = storagePath(order.design_mockup_cloud, order.order_id);
    if (path) {
      const { data: signed, error: signedError } = await admin.storage
        .from("design-mockups")
        .createSignedUrl(path, 900);
      if (signedError) {
        console.error("Approval signed URL creation failed:", signedError.message);
        return respond(503, { ok: false, error: "Preview mockup sementara tidak dapat dibuat." });
      }
      mockupUrl = signed?.signedUrl ?? null;
    } else if (typeof order.design_mockup_cloud === "string" &&
               /^https:\/\//i.test(order.design_mockup_cloud)) {
      // Preserve explicitly configured third-party image URLs; private bucket paths
      // are never returned as permanent/public URLs.
      mockupUrl = order.design_mockup_cloud;
    }

    return respond(200, {
      ok: true,
      data: {
        orderId: order.order_id,
        customer: order.customer ?? "Customer",
        sablon: order.sablon ?? "",
        kain: order.kain ?? "",
        totalQty: Number(order.total_qty ?? 0),
        designVersion: order.design_version ?? "V1",
        approvalStatus: order.approval_status || "Pending",
        approvalNote: order.approval_note ?? "",
        approvalRevisionCount: Number(order.approval_revision_count ?? 0),
        approvedAt: order.approved_at ?? null,
        mockupUrl,
      },
    });
  }

  const decision = String(body.approvalAction ?? "");
  const note = typeof body.note === "string" ? body.note.trim().slice(0, 2000) : "";
  if (!["approve", "revision"].includes(decision)) {
    return respond(400, { ok: false, error: "Keputusan approval tidak valid." });
  }
  if (decision === "revision" && note.length < 3) {
    return respond(400, { ok: false, error: "Catatan revisi minimal 3 karakter." });
  }
  if (["Approved", "Revision Requested"].includes(String(order.approval_status ?? ""))) {
    return respond(409, { ok: false, error: "Keputusan untuk versi desain ini sudah dikirim." });
  }

  const approved = decision === "approve";
  const patch: Record<string, unknown> = {
    approval_status: approved ? "Approved" : "Revision Requested",
    approval_note: note,
    approved_by_customer: approved,
    approved_at: approved ? new Date().toISOString() : null,
    approval_revision_count: Number(order.approval_revision_count ?? 0) + (approved ? 0 : 1),
    design_status: approved ? "Approved" : "Revisi",
    updated_at: new Date().toISOString(),
  };
  if (approved && order.status === "Desain Pending") patch.status = "Antrian";

  let decisionUpdate = admin
    .from("orders")
    .update(patch)
    .eq("order_id", order.order_id)
    .eq("tenant_id", order.tenant_id)
    .eq("approval_token", token);

  // Optimistic status guard prevents two concurrent customer decisions from
  // overwriting one another after both read the same pending approval.
  if (order.approval_status == null || order.approval_status === "") {
    decisionUpdate = decisionUpdate.is("approval_status", order.approval_status ?? null);
  } else {
    decisionUpdate = decisionUpdate.eq("approval_status", order.approval_status);
  }
  const { data: updated, error: updateError } = await decisionUpdate
    .select("order_id")
    .maybeSingle();

  if (updateError || !updated) {
    console.error("Approval decision update failed:", updateError?.message);
    return respond(409, { ok: false, error: "Keputusan tidak dapat disimpan. Muat ulang link approval dan coba kembali." });
  }

  return respond(200, {
    ok: true,
    message: approved ? "Desain berhasil disetujui. Terima kasih." : "Permintaan revisi berhasil dikirim.",
  });
});
