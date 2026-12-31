/**
 * MIX ONE Classifieds API — deliberately fail-closed starter.
 *
 * This Worker is not deployed. It is isolated from the storefront Supabase
 * project. Public reads expose only active + approved listings whose complete
 * image set is approved. Writes remain disabled until server-side identity,
 * consent, quarantine storage and a real moderation provider are configured.
 */
import { authenticateClassifiedsRequest } from "./access.mjs";

const JSON_HEADERS = {
  "content-type": "application/json; charset=utf-8",
  "cache-control": "no-store",
  "x-content-type-options": "nosniff",
  "x-frame-options": "DENY",
  "referrer-policy": "no-referrer",
  "permissions-policy": "camera=(), microphone=(), geolocation=()",
};

function json(data, status = 200, extraHeaders = {}) {
  return new Response(JSON.stringify(data), {
    status,
    headers: { ...JSON_HEADERS, ...extraHeaders },
  });
}

function originAllowed(request, env) {
  const origin = request.headers.get("Origin");
  if (!origin) return true;
  return Boolean(env.APP_ORIGIN && origin === env.APP_ORIGIN);
}

function withCors(response, request, env) {
  const origin = request.headers.get("Origin");
  if (!origin || !env.APP_ORIGIN || origin !== env.APP_ORIGIN) return response;
  const headers = new Headers(response.headers);
  headers.set("x-content-type-options", "nosniff");
  headers.set("x-frame-options", "DENY");
  headers.set("referrer-policy", "no-referrer");
  headers.set("permissions-policy", "camera=(), microphone=(), geolocation=()");
  headers.set("access-control-allow-origin", env.APP_ORIGIN);
  headers.set("vary", "Origin");
  headers.set("access-control-allow-methods", "GET, OPTIONS");
  headers.set("access-control-allow-headers", "authorization, content-type");
  return new Response(response.body, { status: response.status, headers });
}

const PUBLIC_LISTING_SQL = `
  SELECT l.id, l.title, l.description, l.category, l.city_code,
         l.price, l.currency, l.created_at
  FROM classified_listings AS l
  WHERE l.listing_status = 'active'
    AND l.moderation_status = 'approved'
    AND EXISTS (
      SELECT 1 FROM classified_moderation_decisions AS d
      WHERE d.listing_id = l.id
        AND d.image_id IS NULL
        AND d.decision = 'approved'
        AND d.content_version = l.content_version
    )
    AND NOT EXISTS (
      SELECT 1 FROM classified_listing_images AS i
      WHERE i.listing_id = l.id AND i.media_status != 'approved'
    )
    AND EXISTS (
      SELECT 1 FROM classified_listing_images AS i
      WHERE i.listing_id = l.id
    )
`;

export default {
  async fetch(request, env) {
    if (!originAllowed(request, env)) return json({ error: "origin_not_allowed" }, 403);
    if (request.method === "OPTIONS") {
      const requestedMethod = request.headers.get("Access-Control-Request-Method");
      const requestedHeaders = (request.headers.get("Access-Control-Request-Headers") || "")
        .split(",").map(value => value.trim().toLowerCase()).filter(Boolean);
      const allowedHeaders = new Set(["authorization", "content-type"]);
      if (requestedMethod?.toUpperCase() !== "GET" ||
          requestedHeaders.some(value => !allowedHeaders.has(value))) {
        return withCors(json({ error: "preflight_not_allowed" }, 403), request, env);
      }
      return withCors(new Response(null, { status: 204 }), request, env);
    }

    const url = new URL(request.url);
    if (url.pathname === "/health" && request.method === "GET") {
      return withCors(json({ ok: true, service: "mix-one-classifieds-api", mode: "isolated-preview" }), request, env);
    }

    if (!url.pathname.startsWith("/api/")) {
      return withCors(json({ error: "not_found" }, 404), request, env);
    }

    // Authenticated identity endpoint is read-only. Identity, role, account
    // status and current policy consent are resolved from trusted server data.
    if (url.pathname === "/api/me" && request.method === "GET") {
      const authorization = await authenticateClassifiedsRequest(request, env);
      if (!authorization.ok) {
        return withCors(json({ error: authorization.error }, authorization.status), request, env);
      }
      return withCors(json({ user: authorization.user }), request, env);
    }

    // No create/update/delete endpoint is enabled until trusted auth, consent,
    // private media quarantine and a validated moderation adapter exist.
    if (request.method !== "GET") {
      return withCors(json({
        error: "publishing_disabled",
        message: "الإضافة والتعديل والنشر متوقفة حتى تفعيل التحقق الخادمي وفحص المحتوى.",
      }, 503), request, env);
    }

    if (!env.CLASSIFIEDS_DB) {
      return withCors(json({ error: "backend_not_configured" }, 503), request, env);
    }

    try {
      if (url.pathname === "/api/listings") {
        const limit = Math.min(Math.max(Number(url.searchParams.get("limit")) || 24, 1), 50);
        const rows = await env.CLASSIFIEDS_DB.prepare(
          PUBLIC_LISTING_SQL + " ORDER BY l.created_at DESC LIMIT ?"
        ).bind(limit).all();
        return withCors(json({ listings: rows.results || [] }), request, env);
      }

      const detailMatch = url.pathname.match(/^\/api\/listings\/([a-f0-9-]{16,64})$/i);
      if (detailMatch) {
        const row = await env.CLASSIFIEDS_DB.prepare(
          PUBLIC_LISTING_SQL + " AND l.id = ? LIMIT 1"
        ).bind(detailMatch[1]).first();
        return withCors(row ? json({ listing: row }) : json({ error: "not_found" }, 404), request, env);
      }

      return withCors(json({ error: "not_found" }, 404), request, env);
    } catch {
      // Database errors and quota exhaustion never fall back to local or public data.
      return withCors(json({ error: "temporarily_unavailable" }, 503), request, env);
    }
  },
};

export { PUBLIC_LISTING_SQL };
