import "jsr:@supabase/functions-js/edge-runtime.d.ts";
import { createClient } from "npm:@supabase/supabase-js@2.121.0";

const corsHeaders = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
  "Content-Type": "application/json; charset=utf-8",
};
function reply(status: number, body: Record<string, unknown>) {
  return new Response(JSON.stringify(body), { status, headers: corsHeaders });
}
function normalizeUsername(value: unknown): { display: string; normalized: string } | null {
  if (typeof value !== "string") return null;
  const display = value.normalize("NFC").trim().replace(/\s+/gu, " ");
  const normalized = display.normalize("NFKC").toLowerCase();
  if (display.length < 2 || display.length > 100 || /[\u0000-\u001f\u007f]/u.test(display)) return null;
  return { display, normalized };
}
function normalizeYemenPhone(value: unknown): string | null {
  if (typeof value !== "string") return null;
  let digits = value.replace(/\D/g, "");
  if (digits.startsWith("00967")) digits = digits.slice(5);
  else if (digits.startsWith("967")) digits = digits.slice(3);
  else if (digits.startsWith("0") && digits.length === 10) digits = digits.slice(1);
  if (digits.length !== 9 || !digits.startsWith("7")) return null;
  return "+967" + digits;
}
async function sha256(value: string): Promise<string> {
  const digest = await crypto.subtle.digest("SHA-256", new TextEncoder().encode(value));
  return [...new Uint8Array(digest)].map((b) => b.toString(16).padStart(2, "0")).join("");
}
function getSecretKey(): string {
  // Supabase injects this legacy backend-only key into Edge Function runtimes.
  // Never fall back to a publishable key or place a secret in client code.
  const key = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");
  if (!key) throw new Error("SUPABASE_SERVICE_ROLE_KEY is not configured");
  return key;
}
const supabaseUrl = Deno.env.get("SUPABASE_URL")!;
const serviceKey = getSecretKey();
const anonKey = Deno.env.get("SUPABASE_ANON_KEY");
if (!supabaseUrl || !anonKey) throw new Error("Supabase runtime configuration is incomplete");
const admin = createClient(supabaseUrl, serviceKey, { auth: { autoRefreshToken: false, persistSession: false } });
const publicAuth = createClient(supabaseUrl, anonKey, { auth: { autoRefreshToken: false, persistSession: false } });

async function throttle(ip: string, identity: string): Promise<boolean> {
  const retentionCutoff = new Date(Date.now() - 24 * 60 * 60 * 1000).toISOString();
  const cleanup = await admin.from("customer_auth_attempts").delete().lt("created_at", retentionCutoff);
  if (cleanup.error) throw cleanup.error;
  const ipHash = await sha256(ip);
  const identityHash = await sha256(identity);
  const inserted = await admin.from("customer_auth_attempts").insert({ ip_hash: ipHash, identity_hash: identityHash });
  if (inserted.error) throw inserted.error;
  const since = new Date(Date.now() - 15 * 60 * 1000).toISOString();
  const [ipCount, identityCount] = await Promise.all([
    admin.from("customer_auth_attempts").select("id", { count: "exact", head: true }).eq("ip_hash", ipHash).gte("created_at", since),
    admin.from("customer_auth_attempts").select("id", { count: "exact", head: true }).eq("identity_hash", identityHash).gte("created_at", since),
  ]);
  if (ipCount.error || identityCount.error) throw ipCount.error ?? identityCount.error;
  return (ipCount.count ?? 0) <= 12 && (identityCount.count ?? 0) <= 8;
}
async function cleanupUser(userId: string) {
  // profiles.id is not backed by an auth.users foreign key in this project.
  // Remove the trigger-created profile explicitly before deleting the Auth user.
  const profileDelete = await admin.from("profiles").delete().eq("id", userId);
  const mappingDelete = await admin.from("customer_login_map").delete().eq("user_id", userId);
  const authDelete = await admin.auth.admin.deleteUser(userId);
  if (profileDelete.error || mappingDelete.error || authDelete.error) {
    throw profileDelete.error ?? mappingDelete.error ?? authDelete.error;
  }
}
Deno.serve(async (req: Request) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: corsHeaders });
  if (req.method !== "POST") return reply(405, { error: "الطريقة غير مدعومة." });
  let body: Record<string, unknown>;
  try { body = await req.json(); } catch { return reply(400, { error: "بيانات الطلب غير صالحة." }); }
  const action = body.action;
  const username = normalizeUsername(body.username);
  const password = typeof body.password === "string" ? body.password : "";
  if (!username || password.length < 8 || password.length > 128) return reply(400, { error: "تحقق من اسم العميل وكلمة المرور." });
  const forwarded = req.headers.get("x-forwarded-for")?.split(",")[0]?.trim() ?? req.headers.get("x-real-ip") ?? "unknown";
  try {
    if (!(await throttle(forwarded, username.normalized))) return reply(429, { error: "محاولات كثيرة. انتظر 15 دقيقة ثم حاول مجدداً." });
  } catch {
    return reply(503, { error: "خدمة تسجيل الدخول غير متاحة مؤقتاً." });
  }
  if (action === "register") {
    const phone = normalizeYemenPhone(body.phone);
    const location = typeof body.location === "string" ? body.location.trim().replace(/\s+/gu, " ") : "";
    if (!phone || !location || location.length > 300) return reply(400, { error: "رقم الهاتف والموقع/المحافظة مطلوبان، وتأكد من صحة رقم الهاتف." });
    const internalEmail = `${crypto.randomUUID()}@customer.mixone.invalid`;
    const created = await admin.auth.admin.createUser({
      email: internalEmail, password, email_confirm: true,
      user_metadata: { display_name: username.display, phone, governorate: location, location },
    });
    if (created.error || !created.data.user) return reply(400, { error: "تعذر إنشاء الحساب. تحقق من البيانات أو جرّب اسماً آخر." });
    const userId = created.data.user.id;
    const mapped = await admin.from("customer_login_map").insert({ user_id: userId, username_normalized: username.normalized, auth_email: internalEmail });
    if (mapped.error) {
      await cleanupUser(userId);
      return reply(409, { error: "اسم العميل مستخدم بالفعل أو تعذر إتمام التسجيل." });
    }
    const cleared = await admin.from("profiles").update({ email: null }).eq("id", userId).select("id");
    if (cleared.error || !cleared.data?.length) {
      await cleanupUser(userId);
      return reply(500, { error: "تعذر إكمال ملف الحساب. حاول مرة أخرى." });
    }
    const signedIn = await publicAuth.auth.signInWithPassword({ email: internalEmail, password });
    if (signedIn.error || !signedIn.data.session) return reply(503, { error: "تم إنشاء الحساب، لكن تعذر فتح الجلسة تلقائياً. جرّب تسجيل الدخول." });
    return reply(200, { session: signedIn.data.session, user: signedIn.data.user });
  }
  if (action === "login") {
    const mapping = await admin.from("customer_login_map").select("user_id,auth_email").eq("username_normalized", username.normalized).maybeSingle();
    if (mapping.error || !mapping.data) return reply(401, { error: "اسم العميل أو كلمة المرور غير صحيحة." });
    const signedIn = await publicAuth.auth.signInWithPassword({ email: mapping.data.auth_email, password });
    if (signedIn.error || !signedIn.data.session || signedIn.data.user.id !== mapping.data.user_id) return reply(401, { error: "اسم العميل أو كلمة المرور غير صحيحة." });
    const profile = await admin.from("profiles").select("role,is_blocked").eq("id", mapping.data.user_id).maybeSingle();
    if (profile.error || profile.data?.role !== "customer") {
      await publicAuth.auth.signOut();
      return reply(401, { error: "تعذر التحقق من الحساب." });
    }
    if (profile.data.is_blocked) {
      await publicAuth.auth.signOut();
      return reply(403, { error: "هذا الحساب موقوف. تواصل مع إدارة المتجر." });
    }
    return reply(200, { session: signedIn.data.session, user: signedIn.data.user });
  }
  return reply(400, { error: "طلب غير معروف." });
});
