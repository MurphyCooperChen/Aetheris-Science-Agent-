import test, { beforeEach } from "node:test";
import assert from "node:assert/strict";
import worker from "../src/index.js";
import { MemoryIdentityRepository } from "../src/identity-repository.js";
import { clearRateLimits } from "../src/rate-limit.js";
import { sha256Hex } from "../src/security.js";

const ADMIN_TOKEN = "test-admin-token-not-a-real-secret";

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

async function readStream(stream) {
  if (!stream) return new Uint8Array();
  const reader = stream.getReader();
  const chunks = [];
  let total = 0;
  while (true) {
    const { done, value } = await reader.read();
    if (done) break;
    chunks.push(value);
    total += value.byteLength;
  }
  const result = new Uint8Array(total);
  let offset = 0;
  for (const chunk of chunks) {
    result.set(chunk, offset);
    offset += chunk.byteLength;
  }
  return result;
}

class MemoryR2 {
  constructor() { this.objects = new Map(); }
  async put(key, body) {
    const bytes = body instanceof Uint8Array ? body : await readStream(body);
    const etag = `"etag-${this.objects.size + 1}"`;
    this.objects.set(key, { key, bytes, size: bytes.byteLength, httpEtag: etag, etag });
    return { key, size: bytes.byteLength, httpEtag: etag };
  }
  async get(key) {
    const object = this.objects.get(key);
    if (!object) return null;
    return {
      size: object.size,
      httpEtag: object.httpEtag,
      etag: object.etag,
      uploaded: new Date().toISOString(),
      body: new Response(object.bytes).body,
      async json() { return JSON.parse(new TextDecoder().decode(object.bytes)); },
    };
  }
}

function makeEnv() {
  return {
    AETHERIS_KV: new MemoryKV(),
    AETHERIS_RELEASES: new MemoryR2(),
    IDENTITY_REPOSITORY: new MemoryIdentityRepository(),
    ADMIN_TOKEN,
    PBKDF2_ITERATIONS: "1000",
    AETHERIS_PASSWORD_PEPPER: "test-only-password-pepper-not-production",
    AETHERIS_FINGERPRINT_PEPPER: "test-only-fingerprint-pepper-not-production",
    LEGACY_SESSIONS_ENABLED: "true",
    RELAY_MODE: "beta",
  };
}

function makeRequest(path, { method = "GET", token, admin, rawBody, headers = {} } = {}) {
  const finalHeaders = new Headers(headers);
  if (token) finalHeaders.set("authorization", `Bearer ${token}`);
  if (admin) finalHeaders.set("authorization", `Bearer ${ADMIN_TOKEN}`);
  if (rawBody !== undefined) finalHeaders.set("content-type", "application/json");
  finalHeaders.set("CF-Connecting-IP", "203.0.113.70");
  return new Request(`https://api.aetheris.test${path}`, {
    method, headers: finalHeaders, body: rawBody,
  });
}

async function call(env, path, options = {}) {
  const response = await worker.fetch(makeRequest(path, options), env, { waitUntil() {} });
  const contentType = response.headers.get("content-type") || "";
  const body = contentType.includes("json") ? await response.json() : null;
  return {
    status: response.status,
    headers: response.headers,
    body,
    text: body ? null : await response.text(),
  };
}

async function seedSession(repository) {
  const now = Date.now();
  const account = await repository.createAccount({
    id: "account-updates",
    email: "updates@example.com",
    display_name: "Updates",
    password_verifier: "{}",
    password_upgrade_required: 0,
    created_at: now,
    updated_at: now,
  });
  const device = await repository.createDevice({
    id: "device-updates",
    account_id: account.id,
    public_key: "updates-test-public-key",
    name: "Mac",
    platform: "macOS",
    status: "active",
    created_at: now,
    last_used_at: now,
  });
  const session = await repository.createSession({
    id: "session-updates",
    account_id: account.id,
    device_id: device.id,
    status: "active",
    absolute_expires_at: now + 24 * 60 * 60 * 1000,
    created_at: now,
    last_used_at: now,
  });
  const token = `at_${"u".repeat(43)}`;
  await repository.createAccessToken({
    token_hash: await sha256Hex(token),
    session_id: session.id,
    account_id: account.id,
    device_id: device.id,
    expires_at: now + 60 * 60 * 1000,
    created_at: now,
  });
  return { token, account, device };
}

function manifest(version, build, file = `Aetheris-${version}.zip`) {
  return {
    version,
    build,
    minimumOS: "14.0",
    notes: `release ${version}`,
    file,
    sha256: "a".repeat(64),
    signature: "c2lnbmF0dXJl",
    size: 1024,
    publishedAt: "2026-12-15T00:00:00Z",
    keyID: "release-v1",
  };
}

async function putManifest(env, channel, value) {
  await env.AETHERIS_RELEASES.put(
    `updates/${channel}/manifest.json`,
    new TextEncoder().encode(JSON.stringify(value)),
  );
}

beforeEach(() => {
  clearRateLimits();
});

test("authenticated update check rejects anonymous callers and records a D1 audit", async () => {
  const env = makeEnv();
  const { token } = await seedSession(env.IDENTITY_REPOSITORY);
  await putManifest(env, "stable", manifest("1.2.0", "12"));

  const anonymous = await call(env, "/v2/updates/check?channel=stable&currentVersion=1.1.0&build=11");
  assert.equal(anonymous.status, 401);

  const result = await call(
    env,
    "/v2/updates/check?channel=stable&currentVersion=1.1.0&build=11",
    { token },
  );
  assert.equal(result.status, 200);
  assert.equal(result.body.channel, "stable");
  assert.equal(result.body.updateAvailable, true);
  assert.equal(result.body.latestVersion, "1.2.0");
  assert.equal(result.body.latestBuild, "12");
  assert.equal(result.body.manifest.signature, "c2lnbmF0dXJl");
  assert.equal(result.body.manifest.sha256, "a".repeat(64));
  assert.equal(
    result.body.download.path,
    "/v2/updates/download/stable/Aetheris-1.2.0.zip",
  );

  const checks = env.IDENTITY_REPOSITORY.rows("update_checks");
  assert.equal(checks.length, 1);
  assert.equal(checks[0].account_id, "account-updates");
  assert.equal(checks[0].device_id, "device-updates");
  assert.equal(checks[0].channel, "stable");
  assert.equal(checks[0].current_version, "1.1.0");
  assert.equal(checks[0].latest_version, "1.2.0");
  assert.equal(checks[0].update_available, 1);

  const latest = await call(
    env,
    "/v2/updates/check?channel=stable&currentVersion=1.2.0&build=12",
    { token },
  );
  assert.equal(latest.status, 200);
  assert.equal(latest.body.updateAvailable, false);
  assert.equal(latest.body.manifest, null);
  assert.equal(latest.body.download, null);
});

test("stable and beta channels stay isolated and same-version build bumps are offered", async () => {
  const env = makeEnv();
  const { token } = await seedSession(env.IDENTITY_REPOSITORY);
  await putManifest(env, "stable", manifest("1.2.0", "12"));
  await putManifest(env, "beta", manifest("2.0.0", "20"));

  const beta = await call(
    env,
    "/v2/updates/check?channel=beta&currentVersion=1.9.0&build=19",
    { token },
  );
  assert.equal(beta.status, 200);
  assert.equal(beta.body.latestVersion, "2.0.0");
  assert.equal(beta.body.updateAvailable, true);

  const stable = await call(
    env,
    "/v2/updates/check?channel=stable&currentVersion=1.9.0&build=19",
    { token },
  );
  assert.equal(stable.body.latestVersion, "1.2.0");
  assert.equal(stable.body.updateAvailable, false);

  const buildOnly = await call(
    env,
    "/v2/updates/check?channel=stable&currentVersion=1.2.0&build=11",
    { token },
  );
  assert.equal(buildOnly.body.updateAvailable, true);

  const downgrade = await call(
    env,
    "/v2/updates/check?channel=stable&currentVersion=1.2.0&build=13",
    { token },
  );
  assert.equal(downgrade.body.updateAvailable, false);

  const invalid = await call(
    env,
    "/v2/updates/check?channel=nightly&currentVersion=1.0.0",
    { token },
  );
  assert.equal(invalid.status, 400);
  assert.equal(invalid.body.error.code, "invalid_channel");
});

test("authenticated download requires a session and only serves channel zips", async () => {
  const env = makeEnv();
  const { token } = await seedSession(env.IDENTITY_REPOSITORY);
  await env.AETHERIS_RELEASES.put(
    "updates/stable/Aetheris-1.2.0.zip",
    new TextEncoder().encode("signed zip bytes"),
  );

  const anonymous = await call(env, "/v2/updates/download/stable/Aetheris-1.2.0.zip");
  assert.equal(anonymous.status, 401);

  const result = await call(
    env,
    "/v2/updates/download/stable/Aetheris-1.2.0.zip",
    { token },
  );
  assert.equal(result.status, 200);
  assert.equal(result.headers.get("content-type"), "application/zip");
  assert.equal(result.headers.get("cache-control"), "private, no-store");
  assert.equal(result.text, "signed zip bytes");

  const traversal = await call(
    env,
    "/v2/updates/download/stable/..%2Fsecret.zip",
    { token },
  );
  assert.equal(traversal.status, 400);

  const json = await call(
    env,
    "/v2/updates/download/stable/manifest.json",
    { token },
  );
  assert.equal(json.status, 400);

  const missing = await call(
    env,
    "/v2/updates/download/beta/Aetheris-9.9.9.zip",
    { token },
  );
  assert.equal(missing.status, 404);

  const publicDownload = await call(env, "/updates/Aetheris-1.2.0.zip");
  assert.equal(publicDownload.status, 404);

  await env.AETHERIS_RELEASES.put(
    "updates/Aetheris-0.9.0.zip",
    new TextEncoder().encode("legacy zip"),
  );
  const legacy = await call(env, "/v2/updates/download/stable/Aetheris-0.9.0.zip", { token });
  assert.equal(legacy.status, 200);
  assert.equal(legacy.text, "legacy zip");
});

test("admin channel publish records KV state and D1 release metadata", async () => {
  const env = makeEnv();
  const { token } = await seedSession(env.IDENTITY_REPOSITORY);
  const body = JSON.stringify(manifest("2.0.0", "20"));

  const published = await call(env, "/v1/admin/updates/beta/manifest.json", {
    method: "PUT", admin: true, rawBody: body,
  });
  assert.equal(published.status, 201);
  assert.equal(published.body.key, "updates/beta/manifest.json");
  assert.equal(published.body.channel, "beta");
  assert.equal(published.body.version, "2.0.0");

  const state = JSON.parse(await env.AETHERIS_KV.get("update:channel:beta"));
  assert.equal(state.version, "2.0.0");
  assert.equal(state.build, "20");
  assert.equal(state.manifestKey, "updates/beta/manifest.json");

  const releases = env.IDENTITY_REPOSITORY.rows("update_releases");
  assert.equal(releases.length, 1);
  assert.equal(releases[0].channel, "beta");
  assert.equal(releases[0].sha256, "a".repeat(64));

  const checked = await call(
    env,
    "/v2/updates/check?channel=beta&currentVersion=1.0.0&build=9",
    { token },
  );
  assert.equal(checked.status, 200);
  assert.equal(checked.body.updateAvailable, true);
  assert.equal(checked.body.manifest.build, "20");

  const invalid = await call(env, "/v1/admin/updates/beta/manifest.json", {
    method: "PUT",
    admin: true,
    rawBody: JSON.stringify({ version: "2.1.0", file: "Aetheris-2.1.0.zip" }),
  });
  assert.equal(invalid.status, 400);
  assert.equal(invalid.body.error.code, "invalid_update_manifest");

  const traversal = await call(env, "/v1/admin/updates/beta/..%2Fmanifest.json", {
    method: "PUT", admin: true, rawBody: body,
  });
  assert.equal(traversal.status, 400);
});
