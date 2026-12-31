import test from "node:test";
import assert from "node:assert/strict";
import { authorizeVerifiedIdentity } from "./access.mjs";

function envFor({ profile = {
  user_id: "user-1",
  display_name: "Buyer",
  role: "buyer",
  status: "active",
}, consents = [
  { policy_type: "privacy", policy_version: "p3" },
  { policy_type: "terms", policy_version: "t5" },
], fail = false } = {}) {
  return {
    PRIVACY_POLICY_VERSION: "p3",
    TERMS_POLICY_VERSION: "t5",
    CLASSIFIEDS_DB: {
      prepare(sql) {
        return {
          bind() {
            return {
              async first() {
                if (fail) throw new Error("db unavailable");
                if (sql.includes("FROM classified_profiles")) return profile;
                if (sql.includes("FROM classified_admins")) return null;
                throw new Error("unexpected first query");
              },
              async all() {
                if (fail) throw new Error("db unavailable");
                assert.match(sql, /FROM classified_consents/);
                return { results: consents };
              },
            };
          },
        };
      },
    },
  };
}

const identity = { userId: "user-1", issuer: "verified-issuer", audience: "classifieds" };

test("authorizes active account only with both current policy consents", async () => {
  const result = await authorizeVerifiedIdentity(identity, envFor());
  assert.equal(result.ok, true);
  assert.deepEqual(result.user, {
    userId: "user-1",
    displayName: "Buyer",
    role: "buyer",
    status: "active",
    isAdmin: false,
  });
});

test("does not accept missing or outdated policy consent", async () => {
  const result = await authorizeVerifiedIdentity(identity, envFor({
    consents: [{ policy_type: "privacy", policy_version: "p2" }],
  }));
  assert.deepEqual(result, {
    ok: false,
    status: 403,
    error: "current_policy_consent_required",
  });
});

test("rejects blocked or closed accounts", async () => {
  for (const status of ["blocked", "closed"]) {
    const result = await authorizeVerifiedIdentity(identity, envFor({
      profile: { user_id: "user-1", display_name: "Buyer", role: "buyer", status },
    }));
    assert.equal(result.ok, false);
    assert.equal(result.error, "account_not_active");
  }
});

test("rejects unknown accounts and invalid database roles", async () => {
  const missing = await authorizeVerifiedIdentity(identity, envFor({ profile: null }));
  assert.equal(missing.error, "account_not_registered");
  const invalidRole = await authorizeVerifiedIdentity(identity, envFor({
    profile: { user_id: "user-1", display_name: "User", role: "admin", status: "active" },
  }));
  assert.equal(invalidRole.error, "account_role_invalid");
});

test("fails closed when database or policy configuration is unavailable", async () => {
  const noDb = await authorizeVerifiedIdentity(identity, {});
  assert.equal(noDb.status, 503);
  const noPolicy = await authorizeVerifiedIdentity(identity, {
    CLASSIFIEDS_DB: envFor().CLASSIFIEDS_DB,
  });
  assert.equal(noPolicy.error, "policy_versions_not_configured");
  const dbError = await authorizeVerifiedIdentity(identity, envFor({ fail: true }));
  assert.equal(dbError.error, "authorization_backend_unavailable");
});

test("administrator permission comes only from the trusted allowlist", async () => {
  const env = envFor();
  const originalPrepare = env.CLASSIFIEDS_DB.prepare;
  env.CLASSIFIEDS_DB.prepare = sql => {
    if (sql.includes("FROM classified_admins")) {
      return { bind(userId) {
        assert.equal(userId, "user-1");
        return { async first() { return { user_id: "user-1" }; } };
      } };
    }
    return originalPrepare(sql);
  };
  const result = await authorizeVerifiedIdentity(identity, env);
  assert.equal(result.ok, true);
  assert.equal(result.user.isAdmin, true);
});

test("administrator allowlist requires an active row and exact authenticated user", async () => {
  const env = envFor();
  const originalPrepare = env.CLASSIFIEDS_DB.prepare;
  let adminQuerySeen = false;
  env.CLASSIFIEDS_DB.prepare = sql => {
    if (sql.includes("FROM classified_admins")) {
      adminQuerySeen = true;
      assert.match(sql, /user_id = \? AND active = 1/);
      return { bind(userId) {
        assert.equal(userId, identity.userId);
        return { async first() { return null; } };
      } };
    }
    return originalPrepare(sql);
  };
  const result = await authorizeVerifiedIdentity(identity, env);
  assert.equal(adminQuerySeen, true);
  assert.equal(result.ok, true);
  assert.equal(result.user.isAdmin, false);
});
