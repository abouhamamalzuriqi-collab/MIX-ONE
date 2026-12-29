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

Deno.serve(withSupabase({ auth: "none" }, async (req, ctx) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: corsHeaders });
  if (req.method !== "POST") return reply(405, { error: "الطريقة غير مدعومة." });

  const authorization = req.headers.get("authorization") ?? "";
  const token = authorization.match(/^Bearer\s+(.+)$/i)?.[1];
  if (!token) return reply(401, { error: "يجب تسجيل دخول المدير." });

  const admin = ctx.supabaseAdmin;
  const { data: authData, error: authError } = await admin.auth.getUser(token);
  if (authError || !authData.user) return reply(401, { error: "جلسة المدير غير صالحة. سجّل الدخول مجدداً." });

  const { data: actor, error: actorError } = await admin.from("profiles")
    .select("role,is_blocked")
    .eq("id", authData.user.id)
    .maybeSingle();
  if (actorError || actor?.role !== "admin" || actor?.is_blocked) {
    return reply(403, { error: "هذه العملية متاحة للمدير فقط." });
  }

  let body: Record<string, unknown>;
  try {
    const parsed = await req.json();
    if (!parsed || typeof parsed !== "object" || Array.isArray(parsed)) {
      return reply(400, { error: "بيانات الطلب غير صالحة." });
    }
    body = parsed as Record<string, unknown>;
  } catch {
    return reply(400, { error: "بيانات الطلب غير صالحة." });
  }

  const customerId = typeof body.customer_id === "string" ? body.customer_id.trim() : "";
  if (!/^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i.test(customerId)) {
    return reply(400, { error: "معرّف العميل غير صالح." });
  }

  const { data: customer, error: customerError } = await admin.from("profiles")
    .select("id,role,display_name")
    .eq("id", customerId)
    .maybeSingle();
  if (customerError) return reply(500, { error: "تعذر التحقق من حساب العميل." });
  if (!customer || customer.role !== "customer") {
    return reply(404, { error: "حساب العميل غير موجود." });
  }

  // Orders use ON DELETE SET NULL, so invoices/order items remain in the store
  // while the deleted account is no longer linked to them. Customer messages
  // use ON DELETE CASCADE and are removed with the account.
  const [{ count: orderCount, error: orderCountError }, { count: messageCount, error: messageCountError }] =
    await Promise.all([
      admin.from("orders").select("id", { count: "exact", head: true }).eq("customer_id", customerId),
      admin.from("customer_messages").select("id", { count: "exact", head: true }).eq("customer_id", customerId),
    ]);
  if (orderCountError || messageCountError) {
    return reply(500, { error: "تعذر التحقق من سجلات العميل قبل الحذف." });
  }

  const { error: deleteError } = await admin.auth.admin.deleteUser(customerId);
  if (deleteError) {
    return reply(409, { error: "تعذر حذف الحساب. قد تكون هناك ملفات تخزين مملوكة للعميل؛ راجع سجلات التخزين أولاً." });
  }

  return reply(200, {
    deleted: true,
    customer_name: customer.display_name || "العميل",
    preserved_orders: orderCount ?? 0,
    deleted_messages: messageCount ?? 0,
  });
}));
