import test from "node:test";
import assert from "node:assert/strict";
import worker, { PUBLIC_LISTING_SQL } from "./worker.mjs";

function request(path, options = {}) {
  return new Request("https://classifieds-api.example" + path, options);
}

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
