import test from "node:test";
import assert from "node:assert/strict";
import { webcrypto } from "node:crypto";
import worker, { PUBLIC_LISTING_SQL, isJsonContentType, readBoundedJson } from "./worker.mjs";


async function signedToken(claimOverrides = {}) {
  const encoder = new TextEncoder();
  const pair = await webcrypto.subtle.generateKey({
    name: "RSASSA-PKCS1-v1_5",
    modulusLength: 2048,
    publicExponent: new Uint8Array([1, 0, 1]),
    hash: "SHA-256",
  }, true, ["sign", "verify"]);
  const spki = await webcrypto.subtle.exportKey("spki", pair.publicKey);
  const pem = "-----BEGIN PUBLIC KEY-----\n" +
    Buffer.from(spki).toString("base64").match(/.{1,64}/g).join("\n") +
    "\n-----END PUBLIC KEY-----";
  const encode = value => Buffer.from(encoder.encode(JSON.stringify(value))).toString("base64url");
  const input = encode({ alg: "RS256", typ: "JWT" }) + "." + encode({
    iss: "https://identity.example",
    aud: "mix-one-classifieds",
    sub: "user-123",
    exp: Math.floor(Date.now() / 1000) + 300,
    role: "admin",
    ...claimOverrides,
  });
  const signature = await webcrypto.subtle.sign(
    "RSASSA-PKCS1-v1_5", pair.privateKey, encoder.encode(input),
  );
  return {
    token: input + "." + Buffer.from(signature).toString("base64url"),
    AUTH_PUBLIC_KEY_PEM: pem,
    AUTH_ISSUER: "https://identity.example",
    AUTH_AUDIENCE: "mix-one-classifieds",
  };
}

function request(path, options = {}) {
  return new Request("https://classifieds-api.example" + path, options);
}


test("JSON content type validation rejects lookalike and ambiguous media types", () => {
  assert.equal(isJsonContentType("application/json"), true);
  assert.equal(isJsonContentType("Application/JSON; charset=utf-8"), true);
  assert.equal(isJsonContentType(" application/json ; charset=UTF-8"), true);
  assert.equal(isJsonContentType("application/jsonp"), false);
  assert.equal(isJsonContentType("application/json-seq"), false);
  assert.equal(isJsonContentType("text/plain"), false);
  assert.equal(isJsonContentType("application/json, text/plain"), false);
  assert.equal(isJsonContentType(null), false);
});

test("health endpoint is available without database bindings", async () => {
  const response = await worker.fetch(request("/health"), {});
  assert.equal(response.status, 200);
  assert.equal((await response.json()).ok, true);
  assert.equal(response.headers.get("x-content-type-options"), "nosniff");
  assert.equal(response.headers.get("x-frame-options"), "DENY");
  assert.equal(response.headers.get("referrer-policy"), "no-referrer");
  assert.equal(response.headers.get("permissions-policy"), "camera=(), microphone=(), geolocation=()");
});

test("allowed preflight responses retain security headers", async () => {
  const response = await worker.fetch(request("/api/listings", { method: "OPTIONS", headers: { Origin: "https://mix-one-yemen.web.app", "Access-Control-Request-Method": "GET" } }), { APP_ORIGIN: "https://mix-one-yemen.web.app" });
  assert.equal(response.status, 204);
  assert.equal(response.headers.get("x-frame-options"), "DENY");
  assert.equal(response.headers.get("referrer-policy"), "no-referrer");
});

test("unknown browser origins are rejected", async () => {
  const response = await worker.fetch(request("/api/listings", {
    headers: { Origin: "https://attacker.example" },
  }), { APP_ORIGIN: "https://mix-one-yemen.web.app" });
  assert.equal(response.status, 403);
});

test("publishing remains disabled even if a database binding exists", async () => {
  const response = await worker.fetch(request("/api/listings", { method: "POST" }), {
    CLASSIFIEDS_DB: {},
  });
  assert.equal(response.status, 503);
  assert.equal((await response.json()).error, "publishing_disabled");
});

test("public reads fail closed when the isolated database is not configured", async () => {
  const response = await worker.fetch(request("/api/listings"), {});
  assert.equal(response.status, 503);
  assert.equal((await response.json()).error, "backend_not_configured");
});

test("public listing query excludes pending, rejected and incomplete image sets", () => {
  assert.match(PUBLIC_LISTING_SQL, /l\.listing_status = 'active'/);
  assert.match(PUBLIC_LISTING_SQL, /l\.moderation_status = 'approved'/);
  assert.match(PUBLIC_LISTING_SQL, /d\.decision = 'approved'/);
  assert.match(PUBLIC_LISTING_SQL, /d\.content_version = l\.content_version/);
  assert.match(PUBLIC_LISTING_SQL, /i\.media_status != 'approved'/);
  assert.match(PUBLIC_LISTING_SQL, /image_decision\.image_id = i\.id/);
  assert.match(PUBLIC_LISTING_SQL, /image_decision\.decision = 'approved'/);
  assert.match(PUBLIC_LISTING_SQL, /image_decision\.content_version = l\.content_version/);
  assert.match(PUBLIC_LISTING_SQL, /NOT EXISTS/);
  assert.match(PUBLIC_LISTING_SQL, /EXISTS/);
});

test("database errors and exhausted quotas return unavailable, never demo content", async () => {
  const db = {
    prepare() {
      return {
        bind() {
          return {
            async all() { throw new Error("quota exceeded"); },
          };
        },
      };
    },
  };
  const response = await worker.fetch(request("/api/listings"), { CLASSIFIEDS_DB: db });
  assert.equal(response.status, 503);
  assert.deepEqual(await response.json(), { error: "temporarily_unavailable" });
});

test("public listing limit is bounded to 50", async () => {
  let boundLimit;
  const db = {
    prepare(sql) {
      assert.match(sql, /ORDER BY l\.created_at DESC LIMIT \?/);
      return {
        bind(limit) {
          boundLimit = limit;
          return { async all() { return { results: [] }; } };
        },
      };
    },
  };
  const response = await worker.fetch(request("/api/listings?limit=9999"), { CLASSIFIEDS_DB: db });
  assert.equal(response.status, 200);
  assert.equal(boundLimit, 50);
});

test("security headers are present on rejected-origin and API error responses", async () => {
  const cases = [
    { path: "/health", headers: { Origin: "https://attacker.example" }, env: { APP_ORIGIN: "https://mix-one-yemen.web.app" }, status: 403 },
    { path: "/missing", headers: {}, env: {}, status: 404 },
    { path: "/api/listings", headers: {}, env: {}, status: 503 },
  ];
  for (const item of cases) {
    const response = await worker.fetch(request(item.path, { headers: item.headers }), item.env);
    assert.equal(response.status, item.status);
    assert.equal(response.headers.get("x-content-type-options"), "nosniff");
    assert.equal(response.headers.get("x-frame-options"), "DENY");
    assert.equal(response.headers.get("referrer-policy"), "no-referrer");
    assert.equal(response.headers.get("permissions-policy"), "camera=(), microphone=(), geolocation=()");
  }
});

test("preflight rejects non-read methods and unapproved request headers", async () => {
  const env = { APP_ORIGIN: "https://mix-one-yemen.web.app" };
  const post = await worker.fetch(request("/api/listings", {
    method: "OPTIONS",
    headers: {
      Origin: env.APP_ORIGIN,
      "Access-Control-Request-Method": "POST",
    },
  }), env);
  assert.equal(post.status, 403);
  assert.equal((await post.json()).error, "preflight_not_allowed");

  const customHeader = await worker.fetch(request("/api/listings", {
    method: "OPTIONS",
    headers: {
      Origin: env.APP_ORIGIN,
      "Access-Control-Request-Method": "GET",
      "Access-Control-Request-Headers": "x-unapproved-header",
    },
  }), env);
  assert.equal(customHeader.status, 403);
  assert.equal((await customHeader.json()).error, "preflight_not_allowed");
});

test("preflight requires an explicit allowed request method", async () => {
  const env = { APP_ORIGIN: "https://mix-one-yemen.web.app" };
  const response = await worker.fetch(request("/api/listings", {
    method: "OPTIONS",
    headers: { Origin: env.APP_ORIGIN },
  }), env);
  assert.equal(response.status, 403);
  assert.equal((await response.json()).error, "preflight_not_allowed");
});

test("account endpoint requires a verified bearer identity", async () => {
  const response = await worker.fetch(request("/api/me", {
    headers: { Origin: "https://mix-one-yemen.web.app" },
  }), {
    APP_ORIGIN: "https://mix-one-yemen.web.app",
    CLASSIFIEDS_DB: {},
  });
  assert.equal(response.status, 401);
  assert.deepEqual(await response.json(), { error: "unauthorized" });
});

test("account endpoint never accepts writes", async () => {
  const response = await worker.fetch(request("/api/me", { method: "POST" }), {});
  assert.equal(response.status, 503);
  assert.equal((await response.json()).error, "publishing_disabled");
});

test("valid signed identity is resolved from trusted profile and consent rows", async () => {
  const auth = await signedToken();
  const db = {
    prepare(sql) {
      if (sql.includes("FROM classified_profiles")) {
        return {
          bind(userId) {
            assert.equal(userId, "user-123");
            return { async first() {
              return { user_id: "user-123", display_name: "مستخدم تجريبي", role: "buyer", status: "active" };
            } };
          },
        };
      }
      if (sql.includes("FROM classified_admins")) {
        return { bind() { return { async first() { return null; } }; } };
      }
      if (sql.includes("FROM classified_consents")) {
        return {
          bind(userId, privacyVersion, termsVersion) {
            assert.equal(userId, "user-123");
            assert.equal(privacyVersion, "privacy-v1");
            assert.equal(termsVersion, "terms-v1");
            return { async all() {
              return { results: [
                { policy_type: "privacy", policy_version: "privacy-v1" },
                { policy_type: "terms", policy_version: "terms-v1" },
              ] };
            } };
          },
        };
      }
      throw new Error("unexpected query");
    },
  };
  const response = await worker.fetch(request("/api/me", {
    headers: { Authorization: "Bearer " + auth.token },
  }), {
    ...auth,
    CLASSIFIEDS_DB: db,
    PRIVACY_POLICY_VERSION: "privacy-v1",
    TERMS_POLICY_VERSION: "terms-v1",
  });
  assert.equal(response.status, 200);
  assert.deepEqual(await response.json(), {
    user: { userId: "user-123", displayName: "مستخدم تجريبي", role: "buyer", status: "active", isAdmin: false },
  });
});

test("account endpoint rejects a verified token without current policy consent", async () => {
  const auth = await signedToken();
  const db = {
    prepare(sql) {
      if (sql.includes("FROM classified_profiles")) {
        return { bind() { return { async first() {
          return { user_id: "user-123", display_name: "مستخدم", role: "seller", status: "active" };
        } }; } };
      }
      return { bind() { return { async all() {
        return { results: [{ policy_type: "privacy", policy_version: "old-version" }] };
      } }; } };
    },
  };
  const response = await worker.fetch(request("/api/me", {
    headers: { Authorization: "Bearer " + auth.token },
  }), {
    ...auth,
    CLASSIFIEDS_DB: db,
    PRIVACY_POLICY_VERSION: "privacy-v1",
    TERMS_POLICY_VERSION: "terms-v1",
  });
  assert.equal(response.status, 403);
  assert.deepEqual(await response.json(), { error: "current_policy_consent_required" });
});

test("report and admin review routes reject JSON lookalike media types", async () => {
  const auth = await signedToken();
  const db = {
    prepare(sql) {
      if (sql.includes("FROM classified_profiles")) return { bind() { return { async first() {
        return { user_id: "user-123", display_name: "مشرف", role: "buyer", status: "active" };
      } }; } };
      if (sql.includes("FROM classified_consents")) return { bind() { return { async all() {
        return { results: [
          { policy_type: "privacy", policy_version: "privacy-v1" },
          { policy_type: "terms", policy_version: "terms-v1" },
        ] };
      } }; } };
      if (sql.includes("FROM classified_admins")) return { bind() { return { async first() {
        return { user_id: "user-123" };
      } }; } };
      throw new Error("content-type guard should run before report database queries");
    },
  };
  const env = {
    ...auth, CLASSIFIEDS_DB: db,
    PRIVACY_POLICY_VERSION: "privacy-v1", TERMS_POLICY_VERSION: "terms-v1",
  };
  const report = await worker.fetch(request("/api/reports", {
    method: "POST",
    headers: { Authorization: "Bearer " + auth.token, "Content-Type": "application/jsonp" },
    body: JSON.stringify({ listingId: "listing-000000000001", reasonCode: "spam" }),
  }), env);
  assert.equal(report.status, 400);
  assert.deepEqual(await report.json(), { error: "invalid_request" });

  const review = await worker.fetch(request("/api/admin/reports/report-000000000001", {
    method: "PATCH",
    headers: { Authorization: "Bearer " + auth.token, "Content-Type": "application/json-seq" },
    body: JSON.stringify({ status: "resolved", reason: "Reviewed and actioned" }),
  }), env);
  assert.equal(review.status, 400);
  assert.deepEqual(await review.json(), { error: "invalid_request" });
});

test("report submission requires verified identity before touching the database", async () => {
  const response = await worker.fetch(request("/api/reports", {
    method: "POST",
    headers: { "Content-Type": "application/json" },
    body: JSON.stringify({
      listingId: "listing-000000000001",
      reasonCode: "spam",
    }),
  }), { CLASSIFIEDS_DB: {} });
  assert.equal(response.status, 401);
  assert.deepEqual(await response.json(), { error: "unauthorized" });
});

test("authenticated report submission validates listing and inserts a private report", async () => {
  const auth = await signedToken();
  let inserted;
  const db = {
    prepare(sql) {
      if (sql.includes("FROM classified_profiles")) return { bind() { return { async first() {
        return { user_id: "user-123", display_name: "مستخدم", role: "buyer", status: "active" };
      } }; } };
      if (sql.includes("FROM classified_consents")) return { bind() { return { async all() {
        return { results: [
          { policy_type: "privacy", policy_version: "privacy-v1" },
          { policy_type: "terms", policy_version: "terms-v1" },
        ] };
      } }; } };
      if (sql.includes("FROM classified_admins")) return { bind() { return { async first() { return null; } }; } };
      if (sql.includes("INSERT INTO classified_report_rate_limits")) {
        return { bind(userId, windowStart) {
          assert.equal(userId, "user-123");
          assert.ok(Number.isInteger(windowStart));
          return { async first() { return { request_count: 1 }; } };
        } };
      }
      if (sql.includes("FROM classified_listings AS l")) {
        return { bind(id) {
          assert.ok(sql.includes("d.image_id IS NULL"));
          assert.ok(sql.includes("i.media_status != 'approved'"));
          assert.ok(sql.includes("d.content_version = l.content_version"));
          assert.equal(id, "listing-000000000001");
          return { async first() { return { owner_id: "seller-456" }; } };
        } };
      }
      if (sql.includes("INSERT INTO classified_reports")) {
        return { bind(...values) {
          inserted = values;
          return { async run() { return { success: true }; } };
        } };
      }
      throw new Error("unexpected query");
    },
  };
  const response = await worker.fetch(request("/api/reports", {
    method: "POST",
    headers: { Authorization: "Bearer " + auth.token, "Content-Type": "application/json" },
    body: JSON.stringify({
      listingId: "listing-000000000001",
      reasonCode: "prohibited_item",
      details: "Suspected prohibited item",
    }),
  }), {
    ...auth,
    CLASSIFIEDS_DB: db,
    PRIVACY_POLICY_VERSION: "privacy-v1",
    TERMS_POLICY_VERSION: "terms-v1",
  });
  assert.equal(response.status, 201);
  const body = await response.json();
  assert.equal(body.report.status, "open");
  assert.equal(inserted[1], "listing-000000000001");
  assert.equal(inserted[2], "user-123");
  assert.equal(inserted[3], "prohibited_item");
  assert.equal(inserted[4], "Suspected prohibited item");
});

test("report submission blocks self-reporting and enforces atomic rate limit", async () => {
  const auth = await signedToken();
  const makeDb = ({ ownerId = "seller-456", rate = { request_count: 1 } } = {}) => ({
    prepare(sql) {
      if (sql.includes("FROM classified_profiles")) return { bind() { return { async first() {
        return { user_id: "user-123", display_name: "مستخدم", role: "buyer", status: "active" };
      } }; } };
      if (sql.includes("FROM classified_consents")) return { bind() { return { async all() {
        return { results: [
          { policy_type: "privacy", policy_version: "privacy-v1" },
          { policy_type: "terms", policy_version: "terms-v1" },
        ] };
      } }; } };
      if (sql.includes("FROM classified_admins")) return { bind() { return { async first() { return null; } }; } };
      if (sql.includes("INSERT INTO classified_report_rate_limits")) {
        return { bind() { return { async first() { return rate; } }; } };
      }
      if (sql.includes("FROM classified_listings AS l")) {
        return { bind() {
          assert.ok(sql.includes("d.image_id IS NULL"));
          assert.ok(sql.includes("i.media_status != 'approved'"));
          assert.ok(sql.includes("d.content_version = l.content_version"));
          return { async first() { return { owner_id: ownerId }; } };
        } };
      }
      throw new Error("unexpected query");
    },
  });
  const requestOptions = {
    method: "POST",
    headers: { Authorization: "Bearer " + auth.token, "Content-Type": "application/json" },
    body: JSON.stringify({
      listingId: "listing-000000000001",
      reasonCode: "spam",
    }),
  };
  const baseEnv = {
    ...auth,
    PRIVACY_POLICY_VERSION: "privacy-v1",
    TERMS_POLICY_VERSION: "terms-v1",
  };
  const own = await worker.fetch(request("/api/reports", requestOptions), {
    ...baseEnv, CLASSIFIEDS_DB: makeDb({ ownerId: "user-123" }),
  });
  assert.equal(own.status, 403);
  assert.equal((await own.json()).error, "cannot_report_own_listing");

  const limited = await worker.fetch(request("/api/reports", requestOptions), {
    ...baseEnv, CLASSIFIEDS_DB: makeDb({ rate: null }),
  });
  assert.equal(limited.status, 429);
  assert.equal((await limited.json()).error, "report_rate_limit_exceeded");
});

test("report preflight permits POST only on the report endpoint", async () => {
  const env = { APP_ORIGIN: "https://mix-one-yemen.web.app" };
  const reports = await worker.fetch(request("/api/reports", {
    method: "OPTIONS",
    headers: { Origin: env.APP_ORIGIN, "Access-Control-Request-Method": "POST",
      "Access-Control-Request-Headers": "authorization, content-type" },
  }), env);
  assert.equal(reports.status, 204);
  assert.match(reports.headers.get("access-control-allow-methods"), /POST/);
});

test("admin report queue rejects ordinary authenticated users", async () => {
  const auth = await signedToken();
  const db = {
    prepare(sql) {
      if (sql.includes("FROM classified_profiles")) return { bind() { return { async first() {
        return { user_id: "user-123", display_name: "مستخدم", role: "buyer", status: "active" };
      } }; } };
      if (sql.includes("FROM classified_consents")) return { bind() { return { async all() {
        return { results: [
          { policy_type: "privacy", policy_version: "privacy-v1" },
          { policy_type: "terms", policy_version: "terms-v1" },
        ] };
      } }; } };
      if (sql.includes("FROM classified_admins")) return { bind() { return { async first() { return null; } }; } };
      throw new Error("unexpected query");
    },
  };
  const response = await worker.fetch(request("/api/admin/reports", {
    headers: { Authorization: "Bearer " + auth.token },
  }), {
    ...auth, CLASSIFIEDS_DB: db,
    PRIVACY_POLICY_VERSION: "privacy-v1", TERMS_POLICY_VERSION: "terms-v1",
  });
  assert.equal(response.status, 403);
  assert.deepEqual(await response.json(), { error: "admin_required" });
});

test("trusted administrator can list reports and apply an audited review decision", async () => {
  const auth = await signedToken();
  const calls = [];
  const db = {
    prepare(sql) {
      if (sql.includes("FROM classified_profiles")) return { bind() { return { async first() {
        return { user_id: "user-123", display_name: "مشرف", role: "buyer", status: "active" };
      } }; } };
      if (sql.includes("FROM classified_consents")) return { bind() { return { async all() {
        return { results: [
          { policy_type: "privacy", policy_version: "privacy-v1" },
          { policy_type: "terms", policy_version: "terms-v1" },
        ] };
      } }; } };
      if (sql.includes("FROM classified_admins")) return { bind(userId) {
        assert.equal(userId, "user-123");
        return { async first() { return { user_id: "user-123" }; } };
      } };
      if (sql.includes("FROM classified_reports r")) return { bind(status, limit) {
        assert.equal(status, "open");
        assert.equal(limit, 30);
        return { async all() { return { results: [{ id: "report-000000000001", status: "open" }] }; } };
      } };
      if (sql.includes("SELECT status FROM classified_reports")) return { bind(id) {
        assert.equal(id, "report-000000000001");
        return { async first() { return { status: "open" }; } };
      } };
      if (sql.includes("UPDATE classified_reports")) return { bind(...args) {
        calls.push({ type: "update", args });
        return { async run() { return { meta: { changes: 1 } }; } };
      } };
      throw new Error("unexpected query: " + sql);
    },
  };
  const env = {
    ...auth, CLASSIFIEDS_DB: db,
    PRIVACY_POLICY_VERSION: "privacy-v1", TERMS_POLICY_VERSION: "terms-v1",
  };
  const headers = { Authorization: "Bearer " + auth.token };
  const list = await worker.fetch(request("/api/admin/reports?status=open", { headers }), env);
  assert.equal(list.status, 200, JSON.stringify(await list.clone().json()));
  assert.equal((await list.json()).reports.length, 1);

  const review = await worker.fetch(request("/api/admin/reports/report-000000000001", {
    method: "PATCH",
    headers: { ...headers, "Content-Type": "application/json" },
    body: JSON.stringify({ status: "resolved", reason: "Reviewed and actioned" }),
  }), env);
  assert.equal(review.status, 200);
  assert.deepEqual(await review.json(), {
    report: { id: "report-000000000001", status: "resolved" },
  });
  assert.equal(calls[0].type, "update");
  assert.equal(calls[0].args[0], "resolved");
  assert.equal(calls[0].args[1], "user-123");
  assert.equal(calls[0].args[2], "Reviewed and actioned");
  assert.equal(calls[0].args[3], "user-123");
  assert.equal(calls[0].args[4], "Reviewed and actioned");
});

test("admin review preflight permits PATCH only on report review paths", async () => {
  const env = { APP_ORIGIN: "https://mix-one-yemen.web.app" };
  const response = await worker.fetch(request("/api/admin/reports/report-000000000001", {
    method: "OPTIONS",
    headers: { Origin: env.APP_ORIGIN, "Access-Control-Request-Method": "PATCH",
      "Access-Control-Request-Headers": "authorization, content-type" },
  }), env);
  assert.equal(response.status, 204);
  assert.match(response.headers.get("access-control-allow-methods"), /PATCH/);
});

test("concurrent admin review receives conflict when conditional update changes no row", async () => {
  const auth = await signedToken();
  const db = {
    prepare(sql) {
      if (sql.includes("FROM classified_profiles")) return { bind() { return { async first() {
        return { user_id: "user-123", display_name: "مشرف", role: "buyer", status: "active" };
      } }; } };
      if (sql.includes("FROM classified_consents")) return { bind() { return { async all() {
        return { results: [
          { policy_type: "privacy", policy_version: "privacy-v1" },
          { policy_type: "terms", policy_version: "terms-v1" },
        ] };
      } }; } };
      if (sql.includes("FROM classified_admins")) return { bind() { return { async first() {
        return { user_id: "user-123" };
      } }; } };
      if (sql.includes("SELECT status FROM classified_reports")) return { bind() { return { async first() {
        return { status: "open" };
      } }; } };
      if (sql.includes("UPDATE classified_reports")) return { bind() { return {
        async run() { return { meta: { changes: 0 } }; },
      }; } };
      throw new Error("unexpected query");
    },
  };
  const response = await worker.fetch(request("/api/admin/reports/report-000000000001", {
    method: "PATCH",
    headers: {
      Authorization: "Bearer " + auth.token,
      "Content-Type": "application/json",
    },
    body: JSON.stringify({ status: "resolved", reason: "Concurrent review" }),
  }), {
    ...auth, CLASSIFIEDS_DB: db,
    PRIVACY_POLICY_VERSION: "privacy-v1", TERMS_POLICY_VERSION: "terms-v1",
  });
  assert.equal(response.status, 409);
  assert.deepEqual(await response.json(), { error: "report_already_reviewed" });
});



test("admin cannot submit a no-op report status transition", async () => {
  const auth = await signedToken();
  const db = {
    prepare(sql) {
      if (sql.includes("FROM classified_profiles")) return { bind() { return { async first() {
        return { user_id: "user-123", display_name: "مشرف", role: "buyer", status: "active" };
      } }; } };
      if (sql.includes("FROM classified_consents")) return { bind() { return { async all() {
        return { results: [
          { policy_type: "privacy", policy_version: "privacy-v1" },
          { policy_type: "terms", policy_version: "terms-v1" },
        ] };
      } }; } };
      if (sql.includes("FROM classified_admins")) return { bind() { return { async first() {
        return { user_id: "user-123" };
      } }; } };
      if (sql.includes("SELECT status FROM classified_reports")) return { bind() { return { async first() {
        return { status: "triaged" };
      } }; } };
      throw new Error("unexpected query: " + sql);
    },
  };
  const response = await worker.fetch(request("/api/admin/reports/report-000000000001", {
    method: "PATCH",
    headers: {
      Authorization: "Bearer " + auth.token,
      "Content-Type": "application/json",
    },
    body: JSON.stringify({ status: "triaged", reason: "Still reviewing" }),
  }), {
    ...auth, CLASSIFIEDS_DB: db,
    PRIVACY_POLICY_VERSION: "privacy-v1", TERMS_POLICY_VERSION: "terms-v1",
  });
  assert.equal(response.status, 409);
  assert.deepEqual(await response.json(), { error: "report_status_unchanged" });
});

test("admin review preflight rejects malformed and nested report paths", async () => {
  const env = { APP_ORIGIN: "https://mix-one-yemen.web.app" };
  for (const path of [
    "/api/admin/reports/",
    "/api/admin/reports/report-000000000001/extra",
    "/api/admin/reports/short",
  ]) {
    const response = await worker.fetch(request(path, {
      method: "OPTIONS",
      headers: { Origin: env.APP_ORIGIN, "Access-Control-Request-Method": "PATCH" },
    }), env);
    assert.equal(response.status, 403, path);
    assert.deepEqual(await response.json(), { error: "preflight_not_allowed" });
  }
});


test("bounded JSON reader rejects oversized streaming bodies without Content-Length", async () => {
  let cancelled = false;
  const body = new ReadableStream({
    start(controller) { controller.enqueue(new TextEncoder().encode("x".repeat(4097))); },
    cancel() { cancelled = true; },
  });
  const req = new Request("https://classifieds-api.example/api/reports", { method: "POST", body, duplex: "half" });
  const result = await readBoundedJson(req, 4096);
  assert.deepEqual(result, { ok: false, status: 413, error: "request_too_large" });
  assert.equal(cancelled, true);
});

test("bounded JSON reader validates UTF-8 and parses valid small JSON", async () => {
  const req = request("/api/reports", { method: "POST", body: JSON.stringify({ ok: true }) });
  assert.deepEqual(await readBoundedJson(req, 4096), { ok: true, payload: { ok: true } });
  const malformed = request("/api/reports", { method: "POST", body: "{" });
  assert.deepEqual(await readBoundedJson(malformed, 4096), { ok: false, status: 400, error: "invalid_json" });
});


test("bounded JSON reader accepts a valid numeric Content-Length", async () => {
  const body = JSON.stringify({ ok: true });
  const req = request("/api/reports", { method: "POST", headers: { "Content-Length": String(new TextEncoder().encode(body).byteLength) }, body });
  assert.deepEqual(await readBoundedJson(req, 4096), { ok: true, payload: { ok: true } });
});

test("bounded JSON reader rejects malformed and oversized declared lengths", async () => {
  const malformed = request("/api/reports", { method: "POST", headers: { "Content-Length": "12x" }, body: "{}" });
  assert.deepEqual(await readBoundedJson(malformed, 4096), { ok: false, status: 400, error: "invalid_request" });
  const oversized = request("/api/reports", { method: "POST", headers: { "Content-Length": "4097" }, body: "{}" });
  assert.deepEqual(await readBoundedJson(oversized, 4096), { ok: false, status: 413, error: "request_too_large" });
});
