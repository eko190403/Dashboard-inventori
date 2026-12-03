// Owner-only: create a confirmed email/password account and assign its role.
// Runs on Supabase, so the admin key never reaches the browser.
import { createClient } from "npm:@supabase/supabase-js@2.57.0";

const cors = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};

function reply(status: number, body: Record<string, unknown>) {
  return new Response(JSON.stringify(body), {
    status,
    headers: { ...cors, "Content-Type": "application/json" },
  });
}

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: cors });
  if (req.method !== "POST") return reply(405, { error: "Metode tidak didukung." });

  const url = Deno.env.get("SUPABASE_URL");
  const adminKey = Deno.env.get("SB_SECRET_KEY") ?? Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");
  if (!url || !adminKey) return reply(500, { error: "Kunci admin Edge Function belum tersedia." });

  const admin = createClient(url, adminKey, {
    auth: { persistSession: false, autoRefreshToken: false },
  });

  // Who is calling? Verify the session token, then require the owner role.
  const token = (req.headers.get("Authorization") ?? "").replace(/^Bearer\s+/i, "");
  if (!token) return reply(401, { error: "Silakan masuk terlebih dahulu." });
  const { data: caller, error: callerError } = await admin.auth.getUser(token);
  if (callerError || !caller.user) return reply(401, { error: "Sesi tidak valid. Silakan masuk ulang." });

  const { data: callerRole, error: roleError } = await admin
    .from("user_roles").select("role").eq("user_id", caller.user.id).maybeSingle();
  if (roleError) return reply(500, { error: `Peran tidak dapat diperiksa: ${roleError.message}` });
  if (callerRole?.role !== "owner") return reply(403, { error: "Hanya owner yang dapat menambahkan akun." });

  let body: { email?: unknown; password?: unknown; role?: unknown };
  try {
    body = await req.json();
  } catch {
    return reply(400, { error: "Data tidak valid." });
  }
  const email = String(body.email ?? "").trim().toLowerCase();
  const password = String(body.password ?? "");
  const role = String(body.role ?? "");

  if (!/^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(email)) return reply(400, { error: "Format email tidak valid." });
  if (password.length < 8) return reply(400, { error: "Kata sandi minimal 8 karakter." });
  if (!["owner", "viewer"].includes(role)) return reply(400, { error: "Peran harus owner atau viewer." });

  const { data: created, error: createError } = await admin.auth.admin.createUser({
    email,
    password,
    email_confirm: true,
  });
  if (createError || !created.user) {
    const msg = createError?.message ?? "Akun tidak dapat dibuat.";
    const exists = /already|registered|exists/i.test(msg);
    return reply(exists ? 409 : 400, { error: exists ? "Email ini sudah terdaftar." : msg });
  }

  // The database trigger already added the account as viewer.
  const { error: setRoleError } = await admin.from("user_roles")
    .upsert({ user_id: created.user.id, role }, { onConflict: "user_id" });
  if (setRoleError) {
    return reply(500, {
      error: `Akun dibuat sebagai viewer, tetapi peran gagal diatur: ${setRoleError.message}`,
    });
  }

  return reply(200, { user_id: created.user.id, email, role });
});
