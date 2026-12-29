import "jsr:@supabase/functions-js/edge-runtime.d.ts";
import { withSupabase } from "npm:@supabase/server@1";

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

const supabaseUrl = Deno.env.get("SUPABASE_URL");
const publishableKeys = (() => {
  try { return JSON.parse(Deno.env.get("SUPABASE_PUBLISHABLE_KEYS") ?? "{}"); }
  catch { return {}; }
})();
const publishableKey = publishableKeys.default ?? Deno.env.get("SUPABASE_ANON_KEY");
if (!supabaseUrl || !publishableKey) throw new Error("Supabase public runtime configuration is incomplete");

async function passwordSignIn(email: string, password: string) {
  const response = await fetch(supabaseUrl + "/auth/v1/token?grant_type=password", {
    method: "POST",
    headers: { apikey: publishableKey, "Content-Type": "application/json" },
    body: JSON.stringify({ email, password }),
  });
  const raw = await response.text();
  let data: Record<string, unknown>;
  try { data = raw ? JSON.parse(raw) : {}; } catch { data = {}; }
  if (!response.ok || !data.access_token || !data.refresh_token || !data.user) return null;
  return {
    session: {
      access_token: data.access_token,
      refresh_token: data.refresh_token,
      token_type: data.token_type,
      expires_in: data.expires_in,
      expires_at: data.expires_at,
    },
    user: data.user,
  };
}

Deno.serve(withSupabase({ auth: "none" }, async (req, ctx) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: corsHeaders });
  if (req.method !== "POST") return reply(405, { error: "الطريقة غير مدعومة." });

  let body: Record<string, unknown>;
  try {
    const parsed = await req.json();
    if (!parsed || typeof parsed !== "object" || Array.isArray(parsed)) return reply(400, { error: "بيانات الطلب غير صالحة." });
    body = parsed as Record<string, unknown>;
  } catch {
    return reply(400, { error: "بيانات الطلب غير صالحة." });
  }

  const action = body.action;
  if (action !== "register" && action !== "login") return reply(400, { error: "طلب غير معروف." });
  const username = normalizeUsername(body.username);
  const password = typeof body.password === "string" ? body.password : "";
  if (!username || password.length < 8 || password.length > 128) return reply(400, { error: "تحقق من اسم العميل وكلمة المرور." });

  const admin = ctx.supabaseAdmin;
  const forwarded = req.headers.get("x-forwarded-for")?.split(",")[0]?.trim()
    ?? req.headers.get("x-real-ip")
    ?? "unknown";
  try {
    const ipHash = await sha256(forwarded);
    const identityHash = await sha256(username.normalized);
    const { data: allowed, error: throttleError } = await admin.rpc("mixone_customer_auth_throttle", {
      p_ip_hash: ipHash,
      p_identity_hash: identityHash,
    });
    if (throttleError || allowed !== true) {
      return reply(throttleError ? 503 : 429, {
        error: throttleError ? "خدمة تسجيل الدخول غير متاحة مؤقتاً." : "محاولات كثيرة. انتظر 15 دقيقة ثم حاول مجدداً.",
      });
    }
  } catch {
    return reply(503, { error: "خدمة تسجيل الدخول غير متاحة مؤقتاً." });
  }

  if (action === "register") {
    const phone = normalizeYemenPhone(body.phone);
    const location = typeof body.location === "string" ? body.location.trim().replace(/\s+/gu, " ") : "";
    if (!phone || !location || location.length > 300) {
      return reply(400, { error: "رقم الهاتف والمحافظة/الموقع مطلوبان، وتأكد من صحة رقم الهاتف." });
    }

    const internalEmail = crypto.randomUUID() + "@customer.mixone.invalid";
    const { data: created, error: createError } = await admin.auth.admin.createUser({
      email: internalEmail,
      password,
      email_confirm: true,
      user_metadata: {
        display_name: username.display,
        phone,
        location,
        governorate: location,
      },
    });
    if (createError || !created.user) {
      return reply(400, { error: "تعذر إنشاء الحساب. تحقق من البيانات أو جرّب اسماً آخر." });
    }

    const userId = created.user.id;
    const cleanup = async () => {
      await admin.from("profiles").delete().eq("id", userId);
      await admin.rpc("mixone_customer_auth_remove_login", { p_user_id: userId });
      await admin.auth.admin.deleteUser(userId);
    };

    const { data: profile, error: profileError } = await admin.from("profiles")
      .select("role")
      .eq("id", userId)
      .maybeSingle();
    if (profileError || profile?.role !== "customer") {
      await cleanup();
      return reply(500, { error: "تعذر إنشاء ملف العميل. حاول مرة أخرى." });
    }

    const { error: clearEmailError } = await admin.from("profiles")
      .update({ email: null })
      .eq("id", userId);
    if (clearEmailError) {
      await cleanup();
      return reply(500, { error: "تعذر إكمال ملف العميل. حاول مرة أخرى." });
    }

    const { data: mapped, error: mapError } = await admin.rpc("mixone_customer_auth_add_login", {
      p_user_id: userId,
      p_username_norm: username.normalized,
      p_username_display: username.display,
      p_login_email: internalEmail,
    });
    if (mapError || mapped !== true) {
      await cleanup();
      return reply(409, { error: "اسم العميل مستخدم بالفعل أو تعذر إتمام التسجيل." });
    }

    const signedIn = await passwordSignIn(internalEmail, password);
    if (!signedIn) {
      return reply(503, { error: "تم إنشاء الحساب، لكن تعذر فتح الجلسة تلقائياً. سجّل الدخول باسم العميل وكلمة المرور." });
    }
    return reply(200, signedIn);
  }

  const { data: mappings, error: mappingError } = await admin.rpc("mixone_customer_auth_find_login", {
    p_username_norm: username.normalized,
  });
  const mapping = Array.isArray(mappings) ? mappings[0] : null;
  if (mappingError || !mapping?.user_id || !mapping?.login_email) {
    return reply(401, { error: "اسم العميل أو كلمة المرور غير صحيحة." });
  }

  const { data: profile, error: profileError } = await admin.from("profiles")
    .select("role,is_blocked")
    .eq("id", mapping.user_id)
    .maybeSingle();
  if (profileError || profile?.role !== "customer" || profile?.is_blocked) {
    return reply(401, { error: "اسم العميل أو كلمة المرور غير صحيحة." });
  }

  const signedIn = await passwordSignIn(mapping.login_email, password);
  if (!signedIn || (signedIn.user as Record<string, unknown>).id !== mapping.user_id) {
    return reply(401, { error: "اسم العميل أو كلمة المرور غير صحيحة." });
  }
  return reply(200, signedIn);
}));
