import test from "node:test";
import assert from "node:assert/strict";
import { webcrypto } from "node:crypto";
import { verifyBearerToken } from "./auth.mjs";

const encoder = new TextEncoder();
const now = 1_800_000_000;

function b64url(bytes) {
  return Buffer.from(bytes).toString("base64url");
}

function jsonPart(value) {
  return b64url(encoder.encode(JSON.stringify(value)));
}

async function fixture(overrides = {}, headerOverrides = {}) {
  const pair = await webcrypto.subtle.generateKey({
    name: "RSASSA-PKCS1-v1_5",
    modulusLength: 2048,
    publicExponent: new Uint8Array([1, 0, 1]),
    hash: "SHA-256",
  }, true, ["sign", "verify"]);
  const spki = await webcrypto.subtle.exportKey("spki", pair.publicKey);
  const pemBody = Buffer.from(spki).toString("base64").match(/.{1,64}/g).join("\n");
  const pem = "-----BEGIN PUBLIC KEY-----\n" + pemBody + "\n-----END PUBLIC KEY-----";
  const header = { alg: "RS256", typ: "JWT", ...headerOverrides };
  const claims = {
    iss: "https://identity.example",
    aud: "mix-one-classifieds",
    sub: "user-123",
    iat: now - 10,
    exp: now + 300,
    ...overrides,
  };
  const input = jsonPart(header) + "." + jsonPart(claims);
  const signature = await webcrypto.subtle.sign(
    "RSASSA-PKCS1-v1_5", pair.privateKey, encoder.encode(input),
  );
  const token = input + "." + b64url(signature);
  return {
    token,
    env: {
      AUTH_PUBLIC_KEY_PEM: pem,
      AUTH_ISSUER: "https://identity.example",
      AUTH_AUDIENCE: "mix-one-classifieds",
    },
  };
}

async function verify(token, env) {
  return verifyBearerToken(new Request("https://api.example/private", {
    headers: { Authorization: "Bearer " + token },
  }), env, now);
}

test("accepts a valid RS256 token and returns only verified identity", async () => {
  const f = await fixture({ role: "admin" });
  assert.deepEqual(await verify(f.token, f.env), {
    userId: "user-123",
    issuer: "https://identity.example",
    audience: "mix-one-classifieds",
  });
});

test("rejects missing auth configuration, malformed and oversized bearer tokens", async () => {
  const f = await fixture();
  assert.equal(await verify(f.token, {}), null);
  assert.equal(await verify("not.a.valid.token", f.env), null);
  assert.equal(await verify("a".repeat(8193), f.env), null);
});

test("rejects wrong issuer, audience, expired and not-yet-valid tokens", async () => {
  for (const claims of [
    { iss: "https://attacker.example" },
    { aud: "other-api" },
    { exp: now },
    { nbf: now + 1 },
  ]) {
    const f = await fixture(claims);
    assert.equal(await verify(f.token, f.env), null);
  }
});

test("rejects unsupported algorithms and critical token extensions", async () => {
  const badAlg = await fixture({}, { alg: "none" });
  const critical = await fixture({}, { crit: ["exp"] });
  assert.equal(await verify(badAlg.token, badAlg.env), null);
  assert.equal(await verify(critical.token, critical.env), null);
});

test("rejects tampered signatures and missing subject", async () => {
  const f = await fixture();
  const pieces = f.token.split(".");
  pieces[1] = jsonPart({ iss: "https://identity.example", aud: "mix-one-classifieds", exp: now + 300 });
  assert.equal(await verify(pieces.join("."), f.env), null);
  const noSub = await fixture({ sub: "" });
  assert.equal(await verify(noSub.token, noSub.env), null);
});

test("rejects a missing bearer header", async () => {
  const f = await fixture();
  const request = new Request("https://api.example/private");
  assert.equal(await verifyBearerToken(request, f.env, now), null);
});
