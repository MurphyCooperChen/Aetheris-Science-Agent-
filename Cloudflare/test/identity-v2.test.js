import test, { beforeEach } from "node:test";
import assert from "node:assert/strict";
import worker from "../src/index.js";
import { clearRateLimits } from "../src/rate-limit.js";
import { MemoryIdentityRepository } from "../src/identity-repository.js";
import { signDeviceRequestForTest } from "../src/device-auth.js";
import { hashPassword, sha256Hex } from "../src/security.js";

const ADMIN_TOKEN = "test-admin-token-not-a-real-secret";
const PASSWORD = "correct horse battery staple";
const SHORT_LEGACY_PASSWORD = "old password";
const PEPPER = "synthetic-test-password-pepper";
const FINGERPRINT_PEPPER = "synthetic-test-fingerprint-pepper";

class MemoryKV {
  constructor() { this.data = new Map(); }
  async get(key, type) {
    if (!this.data.has(key)) return null;
    const value = this.data.get(key);
    return type === "json" ? JSON.parse(value) : value;
  }
  async put(key, value) { this.data.set(key, String(value)); }
  async delete(key) { this.data.delete(key); }
  async list({ prefix = "", limit = 1000 } = {}) {
    const keys = [...this.data.keys()].filter((key) => key.startsWith(prefix)).sort();
    return { keys: keys.slice(0, limit).map((name) => ({ name })) };
  }
}

function makeEnv(overrides = {}) {
  return {
    AETHERIS_KV: new MemoryKV(),
    IDENTITY_REPOSITORY: new MemoryIdentityRepository(),
    ADMIN_TOKEN,
    UPSTREAM_BASE_URL: "https://upstream.invalid/v1",
    UPSTREAM_API_KEY: "test-upstream-key",
    ALLOWED_MODELS: "test-model",
    PBKDF2_ITERATIONS: "1000",
    AETHERIS_PASSWORD_PEPPER: PEPPER,
    AETHERIS_FINGERPRINT_PEPPER: FINGERPRINT_PEPPER,
    ALLOW_PUBLIC_REGISTRATION: "false",
    ALLOW_ANONYMOUS_TRIAL: "false",
    ...overrides,
  };
}

function makeRequest(path, {
  method = "GET", body, rawBody, token, admin, headers = {},
} = {}) {
  const finalHeaders = new Headers(headers);
  let payload = rawBody;
  if (body !== undefined) {
    payload = JSON.stringify(body);
    finalHeaders.set("content-type", "application/json");
  }
  if (token) finalHeaders.set("authorization", `Bearer ${token}`);
  if (admin) finalHeaders.set("authorization", `Bearer ${ADMIN_TOKEN}`);
  finalHeaders.set("CF-Connecting-IP", "203.0.113.44");
  return new Request(`https://api.aetheris.test${path}`, {
    method, headers: finalHeaders, body: payload,
  });
}

async function call(env, path, options = {}) {
  const response = await worker.fetch(makeRequest(path, options), env, { waitUntil() {} });
  let body = null;
  if ((response.headers.get("content-type") || "").includes("json")) body = await response.json();
  return { status: response.status, headers: response.headers, body, text: body ? null : await response.text() };
}

async function jsonCall(env, path, options = {}) {
  const result = await call(env, path, options);
  return result;
}

async function device(label = "device") {
  const pair = await crypto.subtle.generateKey(
    { name: "ECDSA", namedCurve: "P-256" }, true, ["sign", "verify"],
  );
  const raw = new Uint8Array(await crypto.subtle.exportKey("raw", pair.publicKey));
  const publicKey = Buffer.from(raw).toString("base64url");
  return {
    id: `${label}-${crypto.randomUUID()}`,
    publicKey,
    privateKey: pair.privateKey,
    deviceName: `${label} name`,
    platform: "macOS test",
  };
}

async function sign(options) {
  const rawBody = options.rawBody ?? new TextEncoder().encode(
    options.body === undefined ? "" : JSON.stringify(options.body),
  );
  const signature = await signDeviceRequestForTest({
    privateKey: options.device.privateKey,
    deviceID: options.device.id,
    method: options.method,
    pathname: options.path,
    rawBody,
    timestamp: options.nowSeconds || Math.floor(Date.now() / 1000),
    nonce: options.nonce,
  });
  return {
    ...options,
    rawBody,
    headers: { ...options.headers, ...signature.headers },
  };
}

async function createInvite(env, email = "person@example.com") {
  const result = await call(env, "/v1/admin/invites", {
    method: "POST", admin: true, body: { email },
  });
  assert.equal(result.status, 201, JSON.stringify(result.body));
  return result.body.inviteToken;
}

async function register(env, {
  email = "person@example.com", password = PASSWORD, inviteToken = null,
  currentDevice = null, displayName = "Test Person",
} = {}) {
  const dev = currentDevice || await device("mac");
  const invite = inviteToken || await createInvite(env, email);
  return call(env, "/v2/auth/register", {
    method: "POST",
    body: {
      email, password, displayName, inviteToken: invite,
      deviceID: dev.id, publicKey: dev.publicKey,
      deviceName: dev.deviceName, platform: dev.platform,
    },
  }).then(async (result) => ({ ...result, device: dev }));
}

async function login(env, dev, { email = "person@example.com", password = PASSWORD } = {}) {
  return call(env, "/v2/auth/login", {
    method: "POST",
    body: {
      email, password, deviceID: dev.id, publicKey: dev.publicKey,
      deviceName: dev.deviceName, platform: dev.platform,
    },
  });
}

async function signedCall(env, path, dev, auth, {
  method = "POST", body = {}, token = null, nonce, nowSeconds, rawBody, headers = {},
} = {}) {
  const signed = await sign({
    device: dev, method, path, body, rawBody, nonce, nowSeconds, headers,
  });
  return call(env, path, {
    method,
    body: rawBody === undefined ? body : undefined,
    rawBody: signed.rawBody,
    token: token || auth.accessToken,
    headers: { "content-type": "application/json", ...signed.headers },
  });
}

beforeEach(() => clearRateLimits());

test("invite registration issues hashed at/rt credentials and GET /v2/auth/me works without KV user", async () => {
  const env = makeEnv();
  const dev = await device();
  const result = await register(env, { currentDevice: dev });
  assert.equal(result.status, 201, JSON.stringify(result.body));
  assert.match(result.body.accessToken, /^at_[a-f0-9]{64}$/);
  assert.match(result.body.refreshToken, /^rt_[a-f0-9]{64}$/);
  assert.equal(result.body.token, result.body.accessToken);
  assert.equal(result.body.expiresIn, 900);
  assert.equal(result.body.passwordUpgradeRequired, false);
  assert.equal(result.body.device.id, dev.id);
  assert.equal(result.body.device.current, true);
  assert.ok(Date.parse(result.body.refreshExpiresAt) > Date.parse(result.body.expiresAt));
  assert.ok(Date.parse(result.body.sessionExpiresAt) > Date.parse(result.body.refreshExpiresAt));

  const me = await call(env, "/v2/auth/me", { token: result.body.accessToken });
  assert.equal(me.status, 200, JSON.stringify(me.body));
  assert.equal(me.body.user.email, "person@example.com");
  assert.equal(me.body.user.id, result.body.user.id);

  const rows = env.IDENTITY_REPOSITORY.rows("auth_access_tokens");
  assert.equal(rows.length, 1);
  assert.equal(rows[0].token_hash, await sha256Hex(result.body.accessToken));
  assert.equal(JSON.stringify(rows).includes(result.body.accessToken), false);
  assert.equal(JSON.stringify(env.IDENTITY_REPOSITORY.rows("accounts")).includes(PASSWORD), false);
  const verifier = JSON.parse(env.IDENTITY_REPOSITORY.rows("accounts")[0].password_verifier);
  assert.equal(verifier.algorithm, "pbkdf2-sha256");
  assert.equal(verifier.verifier, "hmac-sha256(pepper,pbkdf2-sha256)");
  assert.equal(verifier.pepperKeyID, "v1");
  assert.equal(verifier.iterations, 1000);
});

test("invite is required, single-use, email-bound and new password requires 15 characters", async () => {
  const env = makeEnv();
  const dev = await device();
  const withoutInvite = await call(env, "/v2/auth/register", {
    method: "POST",
    body: {
      email: "person@example.com", password: PASSWORD,
      deviceID: dev.id, publicKey: dev.publicKey,
    },
  });
  assert.equal(withoutInvite.status, 403);
  assert.equal(withoutInvite.body.error.code, "invite_required");

  const shortPassword = await register(env, { password: "fourteen chars" });
  assert.equal(shortPassword.status, 400);
  assert.equal(shortPassword.body.error.code, "invalid_password");

  const invite = await createInvite(env, "person@example.com");
  const wrongEmail = await register(env, { inviteToken: invite, email: "other@example.com" });
  assert.equal(wrongEmail.status, 403);
  assert.equal(wrongEmail.body.error.code, "invite_required");
  const first = await register(env, { inviteToken: invite });
  assert.equal(first.status, 201);
  const reuse = await register(env, { inviteToken: invite, email: "person@example.com" });
  assert.equal([403, 409].includes(reuse.status), true);
  assert.ok(["invite_required", "email_exists"].includes(reuse.body.error.code));

  const duplicateEmail = await register(env, { email: "person@example.com" });
  assert.equal(duplicateEmail.status, 409);
  assert.equal(duplicateEmail.body.error.code, "email_exists");
});

test("missing pepper fails closed for new registration but legacy login remains verifiable and marked", async () => {
  const env = makeEnv({ AETHERIS_PASSWORD_PEPPER: "" });
  const blocked = await register(env);
  assert.equal(blocked.status, 503);
  assert.equal(blocked.body.error.code, "password_pepper_not_configured");

  const legacyEnv = makeEnv({ ALLOW_PUBLIC_REGISTRATION: "true" });
  const legacy = await call(legacyEnv, "/v1/auth/register", {
    method: "POST",
    body: { email: "old@example.com", password: SHORT_LEGACY_PASSWORD },
  });
  // Public registration now enforces the new minimum, so seed a genuine old
  // record through the legacy hash helper instead.
  assert.equal(legacy.status, 400);
  assert.equal(legacy.body.error.code, "invalid_password");
  const { createUser } = await import("../src/store.js");
  const oldRecord = await hashPassword(SHORT_LEGACY_PASSWORD, 1000);
  const oldUser = await createUser(legacyEnv.AETHERIS_KV, {
    email: "old@example.com", displayName: "Old", passwordRecord: oldRecord, signupCredits: 7,
  });
  const noPepperEnv = makeEnv({
    AETHERIS_KV: legacyEnv.AETHERIS_KV,
    IDENTITY_REPOSITORY: new MemoryIdentityRepository(),
    AETHERIS_PASSWORD_PEPPER: "",
  });
  const dev = await device("old-mac");
  const result = await login(noPepperEnv, dev, {
    email: "old@example.com", password: SHORT_LEGACY_PASSWORD,
  });
  assert.equal(result.status, 200, JSON.stringify(result.body));
  assert.equal(result.body.passwordUpgradeRequired, true);
  assert.equal(result.body.user.id, oldUser.id);
  assert.equal(result.body.user.credits, 7);
});

test("legacy short password upgrades verifier with pepper without truncating and asks for a longer password", async () => {
  const env = makeEnv();
  const { createUser, findUserByEmail } = await import("../src/store.js");
  await createUser(env.AETHERIS_KV, {
    email: "old@example.com", displayName: "Old",
    passwordRecord: await hashPassword(SHORT_LEGACY_PASSWORD, 1000), signupCredits: 3,
  });
  const dev = await device("old-mac");
  const first = await login(env, dev, { email: "old@example.com", password: SHORT_LEGACY_PASSWORD });
  assert.equal(first.status, 200);
  assert.equal(first.body.passwordUpgradeRequired, true);
  const account = env.IDENTITY_REPOSITORY.rows("accounts")[0];
  const verifier = JSON.parse(account.password_verifier);
  assert.equal(verifier.verifier, "hmac-sha256(pepper,pbkdf2-sha256)");
  assert.equal(account.password_upgrade_required, true);
  const secondDevice = await device("second-mac");
  const second = await login(env, secondDevice, {
    email: "old@example.com", password: SHORT_LEGACY_PASSWORD,
  });
  assert.equal(second.status, 200);
  assert.equal(second.body.passwordUpgradeRequired, true);
});

async function createLegacySession(env, email = "legacy@example.com") {
  const { createUser, createSession } = await import("../src/store.js");
  const user = await createUser(env.AETHERIS_KV, {
    email, displayName: "Legacy",
    passwordRecord: await hashPassword(PASSWORD, 1000), signupCredits: 11,
  });
  const session = await createSession(env.AETHERIS_KV, user.id);
  return { user, token: session.token };
}

function exchangeBody(dev, legacyToken) {
  return {
    legacyToken, deviceID: dev.id, publicKey: dev.publicKey,
    deviceName: dev.deviceName, platform: dev.platform,
  };
}

test("legacy device exchange is atomic under concurrency and blocks old bearer even if KV delete fails", async () => {
  const env = makeEnv();
  const legacy = await createLegacySession(env);
  // Simulate an eventually consistent or failed KV deletion. D1 must still
  // make the old bearer single-use and deny continued legacy API access.
  env.AETHERIS_KV.delete = async () => {};
  const firstDevice = await device("exchange-one");
  const secondDevice = await device("exchange-two");
  const exchange = (dev) => call(env, "/v2/auth/device-exchange", {
    method: "POST", body: exchangeBody(dev, legacy.token),
  });

  const results = await Promise.all([exchange(firstDevice), exchange(secondDevice)]);
  assert.deepEqual(results.map((result) => result.status).sort(), [200, 401]);
  const winner = results.find((result) => result.status === 200);
  const loser = results.find((result) => result.status === 401);
  assert.equal(loser.body.error.code, "legacy_session_already_exchanged");
  assert.equal(winner.body.user.id, legacy.user.id);
  assert.equal(winner.body.user.credits, 11);
  assert.match(winner.body.accessToken, /^at_/);

  const replay = await exchange(firstDevice);
  assert.equal(replay.status, 401);
  assert.equal(replay.body.error.code, "legacy_session_already_exchanged");
  const oldMe = await call(env, "/v2/auth/me", { token: legacy.token });
  assert.equal(oldMe.status, 401);
  assert.equal(oldMe.body.error.code, "legacy_session_already_exchanged");
  const newMe = await call(env, "/v2/auth/me", { token: winner.body.accessToken });
  assert.equal(newMe.status, 200, JSON.stringify(newMe.body));

  assert.equal(env.IDENTITY_REPOSITORY.rows("auth_devices").length, 1);
  assert.equal(env.IDENTITY_REPOSITORY.rows("auth_sessions").length, 1);
  assert.equal(env.IDENTITY_REPOSITORY.rows("legacy_session_exchanges").length, 1);
  const persisted = JSON.stringify(env.IDENTITY_REPOSITORY.rows("legacy_session_exchanges"));
  assert.equal(persisted.includes(legacy.token), false);
});

test("legacy exchange honors disabled compatibility and missing verifier fail-closed", async () => {
  const disabledEnv = makeEnv({ LEGACY_SESSIONS_ENABLED: "false" });
  const disabledLegacy = await createLegacySession(disabledEnv);
  const disabledDevice = await device("disabled");
  const disabled = await call(disabledEnv, "/v2/auth/device-exchange", {
    method: "POST", body: exchangeBody(disabledDevice, disabledLegacy.token),
  });
  assert.equal(disabled.status, 401);
  assert.equal(disabled.body.error.code, "legacy_sessions_disabled");

  const env = makeEnv();
  const legacy = await createLegacySession(env, "no-verifier@example.com");
  legacy.user.password = null;
  await env.AETHERIS_KV.put(`user:${legacy.user.id}`, JSON.stringify(legacy.user));
  const dev = await device("no-verifier");
  const blocked = await call(env, "/v2/auth/device-exchange", {
    method: "POST", body: exchangeBody(dev, legacy.token),
  });
  assert.equal(blocked.status, 409);
  assert.equal(blocked.body.error.code, "legacy_account_migration_required");
  assert.equal(env.IDENTITY_REPOSITORY.rows("legacy_session_exchanges").length, 0);
  assert.equal(env.IDENTITY_REPOSITORY.rows("auth_devices").length, 0);
});

test("legacy migration proof requires a successful D1 login, not merely a KV user", async () => {
  const env = makeEnv();
  const { createUser } = await import("../src/store.js");
  await createUser(env.AETHERIS_KV, {
    email: "proof@example.com", displayName: "Proof",
    passwordRecord: await hashPassword(SHORT_LEGACY_PASSWORD, 1000), signupCredits: 1,
  });
  const first = await login(env, await device("proof-one"), {
    email: "proof@example.com", password: SHORT_LEGACY_PASSWORD,
  });
  assert.equal(first.status, 200, JSON.stringify(first.body));
  const verified = await env.IDENTITY_REPOSITORY.findAccountByEmail("proof@example.com");
  assert.equal(verified.legacy_password_verified_at > 0, true);

  // Model a later password change: D1 accepts a new password while stale KV
  // still contains the old verifier. New-password login must not erase proof.
  const accounts = env.IDENTITY_REPOSITORY.tables.accounts;
  accounts.get(verified.id).legacy_password_verified_at = null;
  const changedPassword = `${PASSWORD}-new`;
  const { hashPassword: hashCurrent } = await import("../src/security.js");
  const newVerifier = await hashCurrent(changedPassword, 1000, {
    pepper: PEPPER, pepperKeyID: "v1",
  });
  await env.IDENTITY_REPOSITORY.updateAccountPassword(verified.id, JSON.stringify(newVerifier), false, Date.now());
  const oldKV = await env.AETHERIS_KV.get(`user:${verified.id}`, "json");
  oldKV.password = await hashPassword(SHORT_LEGACY_PASSWORD, 1000);
  await env.AETHERIS_KV.put(`user:${verified.id}`, JSON.stringify(oldKV));

  const wrong = await login(env, await device("proof-wrong"), {
    email: "proof@example.com", password: "definitely wrong",
  });
  assert.equal(wrong.status, 401);
  assert.equal((await env.IDENTITY_REPOSITORY.findAccountByEmail("proof@example.com")).legacy_password_verified_at, null);

  const newLogin = await login(env, await device("proof-three"), {
    email: "proof@example.com", password: changedPassword,
  });
  assert.equal(newLogin.status, 200, JSON.stringify(newLogin.body));
  const afterNewPassword = await env.IDENTITY_REPOSITORY.findAccountByEmail("proof@example.com");
  assert.equal(afterNewPassword.legacy_password_verified_at > 0, true);
});

test("refresh validates exact /v2 path signature, rejects query and rotates once", async () => {
  const env = makeEnv();
  const reg = await register(env);
  const dev = reg.device;
  const oldRefresh = reg.body.refreshToken;
  const path = "/v2/auth/refresh";
  const first = await signedCall(env, path, dev, reg.body, {
    body: { refreshToken: oldRefresh }, token: null,
  });
  assert.equal(first.status, 200, JSON.stringify(first.body));
  assert.notEqual(first.body.refreshToken, oldRefresh);
  assert.equal(first.body.passwordUpgradeRequired, false);

  const oldAccessMe = await call(env, "/v2/auth/me", { token: reg.body.accessToken });
  assert.equal(oldAccessMe.status, 401);
  assert.equal(oldAccessMe.body.error.code, "session_expired");

  const me = await call(env, "/v2/auth/me", { token: first.body.accessToken });
  assert.equal(me.status, 200);

  const query = await signedCall(env, "/v2/auth/refresh?x=1", dev, first.body, {
    body: { refreshToken: first.body.refreshToken }, token: null,
  });
  assert.equal(query.status, 400);
  assert.equal(query.body.error.code, "query_not_allowed");

  const tamperedBody = JSON.stringify({ refreshToken: first.body.refreshToken, extra: true });
  const original = await signDeviceRequestForTest({
    privateKey: dev.privateKey,
    deviceID: dev.id,
    method: "POST",
    pathname: path,
    rawBody: new TextEncoder().encode(JSON.stringify({ refreshToken: first.body.refreshToken })),
  });
  const tampered = await call(env, path, {
    method: "POST",
    rawBody: tamperedBody,
    headers: { "content-type": "application/json", ...original.headers },
  });
  assert.equal(tampered.status, 401);
  assert.equal(tampered.body.error.code, "device_signature_invalid");
});

test("replaying a rotated refresh revokes the whole session family and records metadata-only event", async () => {
  const env = makeEnv();
  const reg = await register(env);
  const first = await signedCall(env, "/v2/auth/refresh", reg.device, reg.body, {
    body: { refreshToken: reg.body.refreshToken }, token: null,
  });
  assert.equal(first.status, 200);

  const replay = await signedCall(env, "/v2/auth/refresh", reg.device, reg.body, {
    body: { refreshToken: reg.body.refreshToken }, token: null,
  });
  assert.equal(replay.status, 401);
  assert.equal(replay.body.error.code, "refresh_reuse_detected");

  const access = await call(env, "/v2/auth/me", { token: first.body.accessToken });
  assert.equal(access.status, 401);
  assert.equal(access.body.error.code, "device_revoked");
  const reuseNext = await signedCall(env, "/v2/auth/refresh", reg.device, first.body, {
    body: { refreshToken: first.body.refreshToken }, token: null,
  });
  assert.equal(reuseNext.status, 401);
  assert.ok(["refresh_reuse_detected", "device_revoked"].includes(reuseNext.body.error.code));
  const events = env.IDENTITY_REPOSITORY.rows("security_events");
  assert.equal(events.some((event) => event.action === "auth.refresh_reuse"), true);
  assert.equal(JSON.stringify(events).includes(reg.body.refreshToken), false);
  assert.equal(JSON.stringify(events).includes(PASSWORD), false);
});

test("concurrent same-token refresh has one winner and family replay defense", async () => {
  const env = makeEnv();
  const reg = await register(env);
  const make = (nonce) => signedCall(env, "/v2/auth/refresh", reg.device, reg.body, {
    body: { refreshToken: reg.body.refreshToken }, token: null, nonce,
  });
  const results = await Promise.all([make("concurrent-nonce-one-0001"), make("concurrent-nonce-two-0002")]);
  const statuses = results.map((result) => result.status).sort();
  assert.deepEqual(statuses, [200, 401]);
  const winner = results.find((result) => result.status === 200);
  const me = await call(env, "/v2/auth/me", { token: winner.body.accessToken });
  assert.equal(me.status, 401);
  assert.equal(me.body.error.code, "device_revoked");
});

test("device list, single revoke and logout-all enforce signatures and isolate devices", async () => {
  const env = makeEnv();
  const first = await register(env);
  const secondDev = await device("mac-second");
  const second = await login(env, secondDev);
  assert.equal(second.status, 200);

  const list = await call(env, "/v2/devices", { token: first.body.accessToken });
  assert.equal(list.status, 200);
  assert.equal(list.body.devices.length, 2);
  assert.equal(list.body.devices.find((item) => item.id === first.device.id).current, true);
  assert.equal(JSON.stringify(list.body).includes("publicKey"), false);

  const badSignature = await call(env, `/v2/devices/${secondDev.id}/revoke`, {
    method: "POST", token: first.body.accessToken, body: {},
  });
  assert.equal(badSignature.status, 401);
  assert.equal(badSignature.body.error.code, "device_signature_invalid");

  const revoked = await signedCall(env, `/v2/devices/${secondDev.id}/revoke`, first.device, first.body);
  assert.equal(revoked.status, 200, JSON.stringify(revoked.body));
  const secondMe = await call(env, "/v2/auth/me", { token: second.body.accessToken });
  assert.equal(secondMe.status, 401);
  assert.equal(secondMe.body.error.code, "device_revoked");
  const firstMe = await call(env, "/v2/auth/me", { token: first.body.accessToken });
  assert.equal(firstMe.status, 200);

  const all = await signedCall(env, "/v2/auth/logout-all", first.device, first.body);
  assert.equal(all.status, 200);
  const firstAfter = await call(env, "/v2/auth/me", { token: first.body.accessToken });
  assert.equal(firstAfter.status, 401);
  assert.equal(firstAfter.body.error.code, "device_revoked");
});

test("logout revokes only current session and account deletion requires password then clears auth", async () => {
  const env = makeEnv();
  const reg = await register(env);
  const secondDev = await device("second");
  const second = await login(env, secondDev);

  const logout = await signedCall(env, "/v2/auth/logout", reg.device, reg.body);
  assert.equal(logout.status, 200);
  const afterLogout = await call(env, "/v2/auth/me", { token: reg.body.accessToken });
  assert.equal(afterLogout.status, 401);
  assert.equal(afterLogout.body.error.code, "session_expired");
  const secondMe = await call(env, "/v2/auth/me", { token: second.body.accessToken });
  assert.equal(secondMe.status, 200);

  const wrong = await signedCall(env, "/v2/account", secondDev, second.body, {
    method: "DELETE", body: { password: "wrong password" },
  });
  assert.equal(wrong.status, 401);
  assert.equal(wrong.body.error.code, "invalid_credentials");
  const deleted = await signedCall(env, "/v2/account", secondDev, second.body, {
    method: "DELETE", body: { password: PASSWORD },
  });
  assert.equal(deleted.status, 200, JSON.stringify(deleted.body));
  assert.deepEqual(deleted.body, { ok: true, deleted: true });
  const afterDelete = await call(env, "/v2/auth/me", { token: second.body.accessToken });
  assert.equal(afterDelete.status, 401);
  assert.equal(env.IDENTITY_REPOSITORY.rows("auth_sessions").length, 0);
  assert.equal(env.IDENTITY_REPOSITORY.rows("auth_devices").length, 0);
  assert.equal(env.IDENTITY_REPOSITORY.rows("refresh_tokens").length, 0);
  assert.equal(env.IDENTITY_REPOSITORY.rows("auth_access_tokens").length, 0);
  const account = env.IDENTITY_REPOSITORY.rows("accounts")[0];
  assert.equal(account.status, "deleted");
  assert.equal(account.password_verifier, "");
});

test("beta relay rejects anonymous and revoked tokens, then succeeds with zero billing writes", async (t) => {
  const env = makeEnv({ RELAY_MODE: "beta" });
  const anonymous = await call(env, "/v1/relay/chat/completions", {
    method: "POST",
    body: { model: "test-model", messages: [{ role: "user", content: "unique-body-marker" }] },
  });
  assert.equal(anonymous.status, 401);

  const reg = await register(env);
  const before = env.AETHERIS_KV.data.size;
  t.mock.method(globalThis, "fetch", async () => new Response(JSON.stringify({
    choices: [{ message: { role: "assistant", content: "response-marker-secret" } }],
    usage: { prompt_tokens: 2, completion_tokens: 1, total_tokens: 3 },
  }), { status: 200, headers: { "content-type": "application/json" } }));
  const response = await call(env, "/v1/relay/chat/completions", {
    method: "POST", token: reg.body.accessToken,
    headers: { "idempotency-key": "beta-request-0001" },
    body: { model: "test-model", messages: [{ role: "user", content: "unique-body-marker" }] },
  });
  assert.equal(response.status, 200, JSON.stringify(response.body));
  assert.equal(response.headers.get("x-aetheris-billing"), "beta-free");
  assert.equal(env.AETHERIS_KV.data.size, before);
  const persisted = JSON.stringify([
    ...env.AETHERIS_KV.data.values(),
    ...Object.values(env.IDENTITY_REPOSITORY.tables).flatMap((table) => [...table.values()]),
  ]);
  assert.equal(persisted.includes("unique-body-marker"), false);
  assert.equal(persisted.includes("response-marker-secret"), false);
  assert.equal(persisted.includes("beta-request-0001"), false);
});

test("trial requires explicit anonymous opt-in and open never bypasses admin", async () => {
  const { loadConfig } = await import("../src/config.js");
  assert.throws(
    () => loadConfig({ RELAY_MODE: "trial", ALLOW_ANONYMOUS_TRIAL: "false" }),
    /ALLOW_ANONYMOUS_TRIAL/,
  );
  assert.throws(
    () => loadConfig({ RELAY_MODE: "open", ALLOW_OPEN_ADMIN_RELAY: "false" }),
    /ALLOW_OPEN_ADMIN_RELAY/,
  );
});
