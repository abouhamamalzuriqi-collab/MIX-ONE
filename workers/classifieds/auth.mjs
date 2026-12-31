/**
 * Provider-agnostic RS256 bearer verification for the isolated classifieds API.
 * Wired through access.mjs to read-only identity and report routes; no real
 * issuer, audience, public key, or deployment secrets are configured yet.
 * Never trust role claims here; load account status and role from the server DB.
 */

function decodeBase64Url(value) {
  if (typeof value !== "string" || !/^[A-Za-z0-9_-]+$/.test(value)) {
    throw new Error("invalid_token_encoding");
  }
  const base64 = value.replace(/-/g, "+").replace(/_/g, "/")
    .padEnd(Math.ceil(value.length / 4) * 4, "=");
  const binary = atob(base64);
  return Uint8Array.from(binary, (char) => char.charCodeAt(0));
}

function decodeJsonPart(value) {
  const bytes = decodeBase64Url(value);
  return JSON.parse(new TextDecoder().decode(bytes));
}

function pemToSpki(pem) {
  if (typeof pem !== "string") throw new Error("auth_key_not_configured");
  const body = pem
    .replace(/-----BEGIN PUBLIC KEY-----/g, "")
    .replace(/-----END PUBLIC KEY-----/g, "")
    .replace(/\s+/g, "");
  if (!body || !/^[A-Za-z0-9+/=]+$/.test(body)) {
    throw new Error("invalid_auth_key");
  }
  const binary = atob(body);
  return Uint8Array.from(binary, (char) => char.charCodeAt(0));
}

function audienceMatches(aud, expected) {
  return typeof aud === "string"
    ? aud === expected
    : Array.isArray(aud) && aud.includes(expected);
}

/**
 * Returns a minimal verified identity or null.
 * env.AUTH_PUBLIC_KEY_PEM must be an RSA SPKI public key;
 * AUTH_ISSUER and AUTH_AUDIENCE must be exact configured values.
 */
export async function verifyBearerToken(request, env, nowSeconds = Math.floor(Date.now() / 1000)) {
  try {
    const authorization = request.headers.get("Authorization") || "";
    const match = authorization.match(/^Bearer ([A-Za-z0-9_.-]+)$/);
    if (!match) return null;

    if (!env.AUTH_PUBLIC_KEY_PEM || !env.AUTH_ISSUER || !env.AUTH_AUDIENCE) return null;

    // Bound untrusted header input before base64/JSON parsing or crypto work.
    if (match[1].length > 8192) return null;
    const parts = match[1].split(".");
    if (parts.length !== 3 || parts.some((part) => !part || part.length > 4096)) return null;
    const [encodedHeader, encodedPayload, encodedSignature] = parts;
    const header = decodeJsonPart(encodedHeader);
    const claims = decodeJsonPart(encodedPayload);

    // Explicit algorithm allow-list; reject key-selection and critical extensions.
    if (!header || header.alg !== "RS256" || header.crit !== undefined || header.jku || header.x5u) {
      return null;
    }
    if (!claims || typeof claims !== "object") return null;
    if (claims.iss !== env.AUTH_ISSUER || !audienceMatches(claims.aud, env.AUTH_AUDIENCE)) return null;
    if (typeof claims.sub !== "string" || !claims.sub.trim() || claims.sub.length > 256) return null;
    if (!Number.isFinite(claims.exp) || claims.exp <= nowSeconds) return null;
    if (claims.nbf !== undefined && (!Number.isFinite(claims.nbf) || claims.nbf > nowSeconds)) return null;
    if (claims.iat !== undefined && (!Number.isFinite(claims.iat) || claims.iat > nowSeconds + 60)) return null;

    const key = await crypto.subtle.importKey(
      "spki",
      pemToSpki(env.AUTH_PUBLIC_KEY_PEM),
      { name: "RSASSA-PKCS1-v1_5", hash: "SHA-256" },
      false,
      ["verify"],
    );
    const signed = new TextEncoder().encode(encodedHeader + "." + encodedPayload);
    const valid = await crypto.subtle.verify(
      "RSASSA-PKCS1-v1_5",
      key,
      decodeBase64Url(encodedSignature),
      signed,
    );
    if (!valid) return null;

    // Do not return or trust client-provided role/permissions.
    return Object.freeze({ userId: claims.sub, issuer: claims.iss, audience: claims.aud });
  } catch {
    return null;
  }
}
