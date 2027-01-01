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


/** Accept application/json (optionally with parameters), not lookalike media types. */
export function isJsonContentType(value) {
  if (typeof value !== "string") return false;
  return value.split(";")[0].trim().toLowerCase() === "application/json";
}

/** Read JSON with a hard streaming byte cap, including when Content-Length is absent. */
export async function readBoundedJson(request, maxBytes = 4096) {
  const declared = request.headers.get("Content-Length");
  if (declared !== null) {
    if (!/^\d+$/.test(declared)) return { ok: false, status: 400, error: "invalid_request" };
    if (Number(declared) > maxBytes) return { ok: false, status: 413, error: "request_too_large" };
  }
  if (!request.body) return { ok: false, status: 400, error: "invalid_json" };
  const reader = request.body.getReader();
  const chunks = [];
  let total = 0;
  try {
    while (true) {
      const { done, value } = await reader.read();
      if (done) break;
      total += value.byteLength;
      if (total > maxBytes) {
        await reader.cancel();
        return { ok: false, status: 413, error: "request_too_large" };
      }
      chunks.push(value);
    }
    const bytes = new Uint8Array(total);
    let offset = 0;
    for (const chunk of chunks) { bytes.set(chunk, offset); offset += chunk.byteLength; }
    const raw = new TextDecoder("utf-8", { fatal: true }).decode(bytes);
    return { ok: true, payload: JSON.parse(raw) };
  } catch {
    return { ok: false, status: 400, error: "invalid_json" };
  } finally {
    try { reader.releaseLock(); } catch {}
  }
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
  const path = new URL(request.url).pathname;
  const writeMethods = path === "/api/reports" ? "GET, POST, OPTIONS" :
    /^\/api\/admin\/reports\/[a-z0-9_-]{16,64}$/i.test(path) ? "GET, PATCH, OPTIONS" : "GET, OPTIONS";
  headers.set("access-control-allow-methods", writeMethods);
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
      WHERE i.listing_id = l.id
        AND (
          i.media_status != 'approved'
          OR NOT EXISTS (
            SELECT 1 FROM classified_moderation_decisions AS image_decision
            WHERE image_decision.listing_id = l.id
              AND image_decision.image_id = i.id
              AND image_decision.decision = 'approved'
              AND image_decision.content_version = l.content_version
          )
        )
    )
    AND EXISTS (
      SELECT 1 FROM classified_listing_images AS i
      WHERE i.listing_id = l.id
    )
`;

export default {
  async fetch(request, env) {
    if (!originAllowed(request, env)) return json({ error: "origin_not_allowed" }, 403);
    const url = new URL(request.url);
    if (request.method === "OPTIONS") {
      const requestedMethod = request.headers.get("Access-Control-Request-Method");
      const method = requestedMethod?.toUpperCase();
      const allowedMethod = method === "GET" ||
        (url.pathname === "/api/reports" && method === "POST") ||
        (/^\/api\/admin\/reports\/[a-z0-9_-]{16,64}$/i.test(url.pathname) && method === "PATCH");
      const requestedHeaders = (request.headers.get("Access-Control-Request-Headers") || "")
        .split(",").map(value => value.trim().toLowerCase()).filter(Boolean);
      const allowedHeaders = new Set(["authorization", "content-type"]);
      if (!allowedMethod || requestedHeaders.some(value => !allowedHeaders.has(value))) {
        return withCors(json({ error: "preflight_not_allowed" }, 403), request, env);
      }
      return withCors(new Response(null, { status: 204 }), request, env);
    }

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

    // Reports are the only authenticated write path currently enabled.
    // They do not publish or modify listings.
    if (url.pathname === "/api/reports" && request.method === "POST") {
      const authorization = await authenticateClassifiedsRequest(request, env);
      if (!authorization.ok) {
        return withCors(json({ error: authorization.error }, authorization.status), request, env);
      }
      if (!env.CLASSIFIEDS_DB) {
        return withCors(json({ error: "backend_not_configured" }, 503), request, env);
      }
      const contentType = request.headers.get("Content-Type") || "";
      if (!isJsonContentType(contentType)) {
        return withCors(json({ error: "invalid_request" }, 400), request, env);
      }
      const parsedBody = await readBoundedJson(request, 4096);
      if (!parsedBody.ok) {
        return withCors(json({ error: parsedBody.error }, parsedBody.status), request, env);
      }
      const payload = parsedBody.payload;
      if (!payload || typeof payload !== "object" || Array.isArray(payload)) {
        return withCors(json({ error: "invalid_report" }, 400), request, env);
      }
      const listingId = typeof payload?.listingId === "string" ? payload.listingId.trim() : "";
      const reasonCode = typeof payload?.reasonCode === "string" ? payload.reasonCode.trim() : "";
      const details = typeof payload?.details === "string" ? payload.details.trim() : "";
      const allowedReasons = new Set([
        "prohibited_item", "fraud_or_scam", "counterfeit", "misleading",
        "inappropriate_content", "wrong_category", "spam", "other",
      ]);
      if (!/^[a-z0-9_-]{16,64}$/i.test(listingId) ||
          !allowedReasons.has(reasonCode) || details.length > 1000 ||
          (payload.details !== undefined && typeof payload.details !== "string")) {
        return withCors(json({ error: "invalid_report" }, 400), request, env);
      }
      try {
        const listing = await env.CLASSIFIEDS_DB.prepare(`
          SELECT l.owner_id FROM classified_listings AS l
          WHERE l.id = ?
            AND l.listing_status = 'active'
            AND l.moderation_status = 'approved'
            AND EXISTS (
              SELECT 1 FROM classified_moderation_decisions AS d
              WHERE d.listing_id = l.id
                AND d.image_id IS NULL
                AND d.decision = 'approved'
                AND d.content_version = l.content_version
            )
            AND EXISTS (
              SELECT 1 FROM classified_listing_images AS i
              WHERE i.listing_id = l.id
            )
            AND NOT EXISTS (
              SELECT 1 FROM classified_listing_images AS i
              WHERE i.listing_id = l.id
                AND (
                  i.media_status != 'approved'
                  OR NOT EXISTS (
                    SELECT 1 FROM classified_moderation_decisions AS d
                    WHERE d.listing_id = l.id
                      AND d.image_id = i.id
                      AND d.decision = 'approved'
                      AND d.content_version = l.content_version
                  )
                )
            )
          LIMIT 1
        `).bind(listingId).first();
        if (!listing) {
          return withCors(json({ error: "listing_not_reportable" }, 404), request, env);
        }
        if (listing.owner_id === authorization.user.userId) {
          return withCors(json({ error: "cannot_report_own_listing" }, 403), request, env);
        }
        const windowStart = Math.floor(Date.now() / 3600000) * 3600;
        const rate = await env.CLASSIFIEDS_DB.prepare(`
          INSERT INTO classified_report_rate_limits (reporter_id, window_start, request_count)
          VALUES (?, ?, 1)
          ON CONFLICT(reporter_id, window_start) DO UPDATE
          SET request_count = request_count + 1
          WHERE request_count < 5
          RETURNING request_count
        `).bind(authorization.user.userId, windowStart).first();
        if (!rate) {
          return withCors(json({ error: "report_rate_limit_exceeded" }, 429), request, env);
        }
        const reportId = crypto.randomUUID();
        await env.CLASSIFIEDS_DB.prepare(`
          INSERT INTO classified_reports
            (id, listing_id, reporter_id, reason_code, details)
          VALUES (?, ?, ?, ?, ?)
        `).bind(reportId, listingId, authorization.user.userId, reasonCode, details || null).run();
        return withCors(json({ report: { id: reportId, status: "open" } }, 201), request, env);
      } catch (error) {
        if (String(error?.message || "").includes("UNIQUE constraint failed")) {
          return withCors(json({ error: "duplicate_active_report" }, 409), request, env);
        }
        return withCors(json({ error: "temporarily_unavailable" }, 503), request, env);
      }
    }

    if (url.pathname === "/api/admin/reports" && request.method === "GET") {
      const authorization = await authenticateClassifiedsRequest(request, env);
      if (!authorization.ok) {
        return withCors(json({ error: authorization.error }, authorization.status), request, env);
      }
      if (!authorization.user.isAdmin) {
        return withCors(json({ error: "admin_required" }, 403), request, env);
      }
      if (!env.CLASSIFIEDS_DB) {
        return withCors(json({ error: "backend_not_configured" }, 503), request, env);
      }
      const status = url.searchParams.get("status") || "open";
      if (!["open", "triaged", "resolved", "dismissed", "all"].includes(status)) {
        return withCors(json({ error: "invalid_status_filter" }, 400), request, env);
      }
      const limit = Math.min(Math.max(Number(url.searchParams.get("limit")) || 30, 1), 100);
      try {
        const statement = status === "all"
          ? `SELECT r.id, r.listing_id, r.reporter_id, r.reason_code, r.details,
                    r.status, r.resolution_reason, r.resolved_by, r.created_at,
                    r.updated_at, l.title AS listing_title, l.city_code
             FROM classified_reports r
             JOIN classified_listings l ON l.id = r.listing_id
             ORDER BY CASE r.status WHEN 'open' THEN 0 WHEN 'triaged' THEN 1 ELSE 2 END,
                      r.created_at DESC LIMIT ?`
          : `SELECT r.id, r.listing_id, r.reporter_id, r.reason_code, r.details,
                    r.status, r.resolution_reason, r.resolved_by, r.created_at,
                    r.updated_at, l.title AS listing_title, l.city_code
             FROM classified_reports r
             JOIN classified_listings l ON l.id = r.listing_id
             WHERE r.status = ?
             ORDER BY r.created_at DESC LIMIT ?`;
        const result = status === "all"
          ? await env.CLASSIFIEDS_DB.prepare(statement).bind(limit).all()
          : await env.CLASSIFIEDS_DB.prepare(statement).bind(status, limit).all();
        return withCors(json({ reports: result.results || [] }), request, env);
      } catch {
        return withCors(json({ error: "temporarily_unavailable" }, 503), request, env);
      }
    }

    const reviewMatch = url.pathname.match(/^\/api\/admin\/reports\/([a-z0-9_-]{16,64})$/i);
    if (reviewMatch && request.method === "PATCH") {
      const authorization = await authenticateClassifiedsRequest(request, env);
      if (!authorization.ok) {
        return withCors(json({ error: authorization.error }, authorization.status), request, env);
      }
      if (!authorization.user.isAdmin) {
        return withCors(json({ error: "admin_required" }, 403), request, env);
      }
      if (!env.CLASSIFIEDS_DB) {
        return withCors(json({ error: "backend_not_configured" }, 503), request, env);
      }
      const contentType = request.headers.get("Content-Type") || "";
      if (!isJsonContentType(contentType)) {
        return withCors(json({ error: "invalid_request" }, 400), request, env);
      }
      const parsedBody = await readBoundedJson(request, 4096);
      if (!parsedBody.ok) {
        return withCors(json({ error: parsedBody.error }, parsedBody.status), request, env);
      }
      const payload = parsedBody.payload;
      if (!payload || typeof payload !== "object" || Array.isArray(payload) ||
          !["triaged", "resolved", "dismissed"].includes(payload.status) ||
          typeof payload.reason !== "string" || payload.reason.trim().length < 3 ||
          payload.reason.trim().length > 1000) {
        return withCors(json({ error: "invalid_review" }, 400), request, env);
      }
      try {
        const reportId = reviewMatch[1];
        const current = await env.CLASSIFIEDS_DB.prepare(
          "SELECT status FROM classified_reports WHERE id = ? LIMIT 1",
        ).bind(reportId).first();
        if (!current) return withCors(json({ error: "report_not_found" }, 404), request, env);
        if (!["open", "triaged"].includes(current.status)) {
          return withCors(json({ error: "report_already_closed" }, 409), request, env);
        }
        const nextStatus = payload.status;
        if (current.status === nextStatus) {
          return withCors(json({ error: "report_status_unchanged" }, 409), request, env);
        }
        const reason = payload.reason.trim();
        const closed = nextStatus === "resolved" || nextStatus === "dismissed";
        const update = await env.CLASSIFIEDS_DB.prepare(`
          UPDATE classified_reports
          SET status = ?, resolved_by = ?, resolution_reason = ?,
              last_reviewed_by = ?, last_review_reason = ?,
              updated_at = strftime('%Y-%m-%dT%H:%M:%fZ','now')
          WHERE id = ? AND status IN ('open','triaged')
        `).bind(nextStatus, closed ? authorization.user.userId : null,
          closed ? reason : null, authorization.user.userId, reason, reportId).run();
        if (update.meta?.changes !== 1) {
          return withCors(json({ error: "report_already_reviewed" }, 409), request, env);
        }
        return withCors(json({ report: { id: reportId, status: nextStatus } }), request, env);
      } catch {
        return withCors(json({ error: "temporarily_unavailable" }, 503), request, env);
      }
    }

    // No create/update/delete listing endpoint is enabled until trusted auth,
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
