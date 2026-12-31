import { verifyBearerToken } from "./auth.mjs";

/**
 * Resolve account permissions and current policy consent from the isolated
 * classifieds database. Never use role or consent claims from the JWT.
 */
export async function authorizeVerifiedIdentity(identity, env) {
  if (!identity?.userId || !env?.CLASSIFIEDS_DB) {
    return { ok: false, status: 503, error: "authorization_backend_unavailable" };
  }
  const privacyVersion = env.PRIVACY_POLICY_VERSION;
  const termsVersion = env.TERMS_POLICY_VERSION;
  if (!privacyVersion || !termsVersion) {
    return { ok: false, status: 503, error: "policy_versions_not_configured" };
  }

  try {
    const profile = await env.CLASSIFIEDS_DB.prepare(
      "SELECT user_id, display_name, role, status FROM classified_profiles WHERE user_id = ? LIMIT 1",
    ).bind(identity.userId).first();

    if (!profile) return { ok: false, status: 403, error: "account_not_registered" };
    if (profile.status !== "active") {
      return { ok: false, status: 403, error: "account_not_active" };
    }
    if (!["buyer", "seller", "both"].includes(profile.role)) {
      return { ok: false, status: 403, error: "account_role_invalid" };
    }

    const consentRows = await env.CLASSIFIEDS_DB.prepare(
      "SELECT policy_type, policy_version FROM classified_consents WHERE user_id = ? AND ((policy_type = 'privacy' AND policy_version = ?) OR (policy_type = 'terms' AND policy_version = ?))",
    ).bind(identity.userId, privacyVersion, termsVersion).all();
    const accepted = new Set((consentRows.results || []).map(
      row => row.policy_type + ":" + row.policy_version,
    ));
    if (!accepted.has("privacy:" + privacyVersion) || !accepted.has("terms:" + termsVersion)) {
      return { ok: false, status: 403, error: "current_policy_consent_required" };
    }

    const adminRow = await env.CLASSIFIEDS_DB.prepare(
      "SELECT user_id FROM classified_admins WHERE user_id = ? AND active = 1 LIMIT 1",
    ).bind(identity.userId).first();

    return {
      ok: true,
      user: Object.freeze({
        userId: profile.user_id,
        displayName: profile.display_name,
        role: profile.role,
        status: profile.status,
        isAdmin: Boolean(adminRow),
      }),
    };
  } catch {
    return { ok: false, status: 503, error: "authorization_backend_unavailable" };
  }
}

/** Verify bearer signature first, then resolve trusted account state in D1. */
export async function authenticateClassifiedsRequest(request, env, nowSeconds) {
  const identity = await verifyBearerToken(request, env, nowSeconds);
  if (!identity) return { ok: false, status: 401, error: "unauthorized" };
  return authorizeVerifiedIdentity(identity, env);
}
