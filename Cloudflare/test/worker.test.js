import test, { beforeEach } from "node:test";
import assert from "node:assert/strict";
import worker from "../src/index.js";
import { loadConfig } from "../src/config.js";
import { clearRateLimits } from "../src/rate-limit.js";
import { getRequestCharge } from "../src/store.js";
import { sha256Hex } from "../src/security.js";

class MemoryKV {
  constructor() {
    this.data = new Map();
  }

  async get(key, type) {
    if (!this.data.has(key)) return null;
    const value = this.data.get(key);
    return type === "json" ? JSON.parse(value) : value;
  }

  async put(key, value) {
    this.data.set(key, String(value));
  }

  async delete(key) {
    this.data.delete(key);
  }

  async list({ prefix = "", limit = 1000 } = {}) {
    const keys = [...this.data.keys()].filter((key) => key.startsWith(prefix)).sort();
    return {
      keys: keys.slice(0, limit).map((name) => ({ name })),
      list_complete: keys.length <= limit,
      cursor: "",
    };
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
  constructor() {
    this.objects = new Map();
  }

  async put(key, body, options = {}) {
    const bytes = body instanceof Uint8Array ? body : await readStream(body);
    const etag = `"etag-${this.objects.size + 1}"`;
    this.objects.set(key, {
      key,
      bytes,
      size: bytes.byteLength,
      httpEtag: etag,
      etag: etag.slice(1, -1),
      uploaded: new Date().toISOString(),
      httpMetadata: options.httpMetadata || {},
    });
    return { key, size: bytes.byteLength, httpEtag: etag };
  }

  async get(key) {
    const object = this.objects.get(key);
    if (!object) return null;
    return {
      size: object.size,
      httpEtag: object.httpEtag,
      etag: object.etag,
      uploaded: object.uploaded,
      body: new Response(object.bytes).body,
      async json() {
        return JSON.parse(new TextDecoder().decode(object.bytes));
      },
    };
  }
}

const ADMIN_TOKEN = "test-admin-token-not-a-real-secret";
const UPSTREAM_KEY = "test-upstream-key-not-a-real-secret";

function makeEnv(overrides = {}) {
  return {
    AETHERIS_KV: new MemoryKV(),
    AETHERIS_RELEASES: new MemoryR2(),
    ADMIN_TOKEN,
    UPSTREAM_BASE_URL: "https://upstream.invalid/v1",
    UPSTREAM_API_KEY: UPSTREAM_KEY,
    DEEPSEEK_BASE_URL: "https://api.deepseek.com/v1",
    DEEPSEEK_API_KEY: "test-deepseek-key-not-a-real-secret",
    ALLOWED_MODELS: "test-model,mimo-v2.6-flash,mimo-v2.6-pro,deepseek-flash,deepseek-v4-pro",
    PBKDF2_ITERATIONS: "1000",
    AETHERIS_PASSWORD_PEPPER: "test-only-password-pepper-not-production",
    AETHERIS_FINGERPRINT_PEPPER: "test-only-fingerprint-pepper-not-production",
    ALLOW_PUBLIC_REGISTRATION: "true",
    ALLOW_ANONYMOUS_TRIAL: "true",
    LEGACY_SESSIONS_ENABLED: "true",
    SIGNUP_CREDITS: "0",
    CREDITS_PER_1K_TOKENS: "1",
    PRICE_MULTIPLIER: "1.25",
    CREDITS_PER_CNY: "100",
    MODEL_PRICING_JSON: "{}",
    RELAY_RESERVE_CREDITS: "10",
    ...overrides,
  };
}

function makeRequest(path, {
  method = "GET",
  body,
  token,
  admin,
  headers = {},
  rawBody,
} = {}) {
  const requestHeaders = new Headers(headers);
  let payload = rawBody;
  if (body !== undefined) {
    payload = JSON.stringify(body);
    requestHeaders.set("content-type", "application/json");
  }
  if (token) requestHeaders.set("authorization", `Bearer ${token}`);
  if (admin) requestHeaders.set("authorization", `Bearer ${ADMIN_TOKEN}`);
  requestHeaders.set("CF-Connecting-IP", "203.0.113.10");
  return new Request(`https://api.aetheris.test${path}`, {
    method,
    headers: requestHeaders,
    body: payload,
  });
}

async function call(env, path, options = {}, ctx = {}) {
  return worker.fetch(makeRequest(path, options), env, ctx);
}

async function json(response) {
  return { status: response.status, headers: response.headers, body: await response.json() };
}

async function register(env, email = "Person@Example.com", password = "correct horse battery") {
  const response = await call(env, "/v1/auth/register", {
    method: "POST",
    body: { email, password, displayName: "Test Person" },
  });
  return { response, ...(await json(response)) };
}

async function grant(env, email, amount = 100, key = "grant-key-0001") {
  return json(await call(env, "/v1/admin/credits/grant", {
    method: "POST",
    admin: true,
    body: { email, amount, reason: "test grant", idempotencyKey: key },
  }));
}

async function fundedUser(env, credits = 100) {
  const registered = await register(env);
  await grant(env, "person@example.com", credits);
  return registered.body;
}

async function relayJson(env, token, requestId, model = "test-model") {
  return call(env, "/v1/relay/chat/completions", {
    method: "POST",
    token,
    headers: { "idempotency-key": requestId },
    body: { model, messages: [{ role: "user", content: "hello" }] },
  });
}

function usageResponse(usage) {
  return new Response(JSON.stringify({
    id: "chatcmpl-pricing-test",
    choices: [{ index: 0, message: { role: "assistant", content: "ok" } }],
    usage,
  }), { status: 200, headers: { "content-type": "application/json" } });
}

beforeEach(() => {
  clearRateLimits();
});

test("production-safe defaults remain in place without test overrides", () => {
  const config = loadConfig({});
  assert.equal(config.pbkdf2Iterations, 100_000);
  assert.equal(config.signupCredits, 0);
  assert.equal(config.creditsPer1k, 1);
  assert.equal(config.priceMultiplier, 1.25);
  assert.equal(config.creditsPerCny, 100);
  assert.deepEqual({ ...config.modelPricing }, {});
  assert.match(config.pricingVersion, /^pricing-v1-[a-f0-9]{8}$/);
  assert.equal(config.relayReserve, 10);
  assert.equal(config.mode, "beta");
  assert.equal(config.allowPublicRegistration, false);
  assert.equal(config.allowAnonymousTrial, false);
  assert.equal(config.legacySessionsEnabled, true);
  assert.equal(config.appOrigin, null);
});

test("model pricing JSON is parsed strictly and versioned with multiplier settings", () => {
  const raw = JSON.stringify({
    "deepseek-flash": { inputCNYPerMillion: 1, outputCNYPerMillion: 2 },
  });
  const config = loadConfig({
    MODEL_PRICING_JSON: raw,
    PRICE_MULTIPLIER: "1.25",
    CREDITS_PER_CNY: "100",
  });
  assert.deepEqual(config.modelPricing["deepseek-flash"], {
    inputCNYPerMillion: 1,
    outputCNYPerMillion: 2,
  });
  const changed = loadConfig({ MODEL_PRICING_JSON: raw, PRICE_MULTIPLIER: "1.5" });
  assert.notEqual(changed.pricingVersion, config.pricingVersion);
  assert.throws(() => loadConfig({ PRICE_MULTIPLIER: "0.09" }), /PRICE_MULTIPLIER/);
  assert.throws(() => loadConfig({ PRICE_MULTIPLIER: "10.1" }), /PRICE_MULTIPLIER/);
  assert.throws(() => loadConfig({ CREDITS_PER_CNY: "0" }), /CREDITS_PER_CNY/);
});

test("invalid model pricing fails closed instead of silently using zero price", () => {
  const invalidConfigs = [
    { MODEL_PRICING_JSON: "{not-json" },
    { MODEL_PRICING_JSON: "[]" },
    { MODEL_PRICING_JSON: JSON.stringify({ "": { inputCNYPerMillion: 1, outputCNYPerMillion: 2 } }) },
    { MODEL_PRICING_JSON: JSON.stringify({ bad: { inputCNYPerMillion: -1, outputCNYPerMillion: 2 } }) },
    { MODEL_PRICING_JSON: JSON.stringify({ bad: { inputCNYPerMillion: "1", outputCNYPerMillion: 2 } }) },
    { MODEL_PRICING_JSON: JSON.stringify({ bad: { inputCNYPerMillion: 1 } }) },
    { MODEL_PRICING_JSON: JSON.stringify({ bad: { inputCNYPerMillion: 1, outputCNYPerMillion: 2, extra: 3 } }) },
    { MODEL_PRICING_JSON: JSON.stringify(Object.fromEntries(
      Array.from({ length: 33 }, (_, index) => [`model-${index}`, {
        inputCNYPerMillion: 1,
        outputCNYPerMillion: 2,
      }]),
    )) },
  ];
  for (const env of invalidConfigs) {
    assert.throws(() => loadConfig(env), /MODEL_PRICING_JSON/, JSON.stringify(env).slice(0, 120));
  }
});

test("health is structured and security headers are present", async () => {
  const response = await call(makeEnv(), "/v1/health");
  const result = await json(response);
  assert.equal(result.status, 200);
  assert.deepEqual(result.body, {
    ok: true,
    service: "aetheris-cloud",
    version: "1.0.0",
  });
  assert.equal(result.headers.get("x-content-type-options"), "nosniff");
  assert.equal(result.headers.get("cache-control"), "no-store");
});

test("register normalizes email, hashes credentials and creates a hashed session", async () => {
  const env = makeEnv();
  const registered = await register(env);
  assert.equal(registered.status, 201);
  assert.equal(registered.body.user.email, "person@example.com");
  assert.equal(registered.body.user.displayName, "Test Person");
  assert.equal(registered.body.user.credits, 0);
  assert.equal(registered.body.user.password, undefined);
  assert.match(registered.body.token, /^[a-f0-9]{64}$/);

  const users = [...env.AETHERIS_KV.data.entries()]
    .filter(([key]) => key.startsWith("user:"))
    .map(([, value]) => JSON.parse(value));
  assert.equal(users.length, 1);
  assert.equal(users[0].password.algorithm, "pbkdf2-sha256");
  assert.equal(users[0].password.iterations, 1000);
  assert.equal(users[0].password.salt.length > 0, true);
  assert.equal(users[0].password.hash.length > 0, true);
  assert.equal(JSON.stringify(users).includes("correct horse battery"), false);

  const tokenHash = await sha256Hex(registered.body.token);
  assert.equal(await env.AETHERIS_KV.get(`session:${tokenHash}`) !== null, true);
  assert.equal([...env.AETHERIS_KV.data.values()].includes(registered.body.token), false);
});

test("wrong password and unknown email use the same generic 401", async () => {
  const env = makeEnv();
  await register(env);
  const wrong = await json(await call(env, "/v1/auth/login", {
    method: "POST",
    body: { email: "person@example.com", password: "definitely wrong password" },
  }));
  const unknown = await json(await call(env, "/v1/auth/login", {
    method: "POST",
    body: { email: "nobody@example.com", password: "definitely wrong password" },
  }));
  assert.equal(wrong.status, 401);
  assert.equal(unknown.status, 401);
  assert.equal(wrong.body.error.code, "invalid_credentials");
  assert.deepEqual(wrong.body, unknown.body);
});

test("duplicate registration returns 409", async () => {
  const env = makeEnv();
  await register(env);
  const duplicate = await json(await call(env, "/v1/auth/register", {
    method: "POST",
    body: { email: " person@example.com ", password: "another good password" },
  }));
  assert.equal(duplicate.status, 409);
  assert.equal(duplicate.body.error.code, "email_exists");
});

test("login, me, balance and logout use the session", async () => {
  const env = makeEnv();
  const registered = await register(env);
  const login = await json(await call(env, "/v1/auth/login", {
    method: "POST",
    body: { email: "PERSON@example.com", password: "correct horse battery" },
  }));
  assert.equal(login.status, 200);
  assert.match(login.body.token, /^[a-f0-9]{64}$/);

  const me = await json(await call(env, "/v1/auth/me", { token: login.body.token }));
  assert.equal(me.status, 200);
  assert.equal(me.body.user.email, "person@example.com");
  assert.equal(me.body.credits, 0);

  const balance = await json(await call(env, "/v1/credits/balance", { token: login.body.token }));
  assert.deepEqual(balance.body, { credits: 0, currency: "credits" });

  const logout = await call(env, "/v1/auth/logout", { method: "POST", token: login.body.token });
  assert.equal(logout.status, 200);
  const afterLogout = await json(await call(env, "/v1/auth/me", { token: login.body.token }));
  assert.equal(afterLogout.status, 401);
  assert.equal(afterLogout.body.error.code, "unauthorized");

  const noToken = await json(await call(env, "/v1/auth/me"));
  assert.equal(noToken.status, 401);
});

test("admin credit grant is idempotent and ledger excludes sensitive fields", async () => {
  const env = makeEnv();
  const registered = await register(env);
  const first = await grant(env, "person@example.com", 25, "grant-key-0001");
  const replay = await grant(env, "person@example.com", 25, "grant-key-0001");
  const conflict = await json(await call(env, "/v1/admin/credits/grant", {
    method: "POST",
    admin: true,
    body: {
      email: "person@example.com",
      amount: 26,
      reason: "different",
      idempotencyKey: "grant-key-0001",
    },
  }));

  assert.equal(first.status, 201);
  assert.equal(first.body.balance, 25);
  assert.equal(first.body.replayed, false);
  assert.equal(replay.status, 200);
  assert.equal(replay.body.balance, 25);
  assert.equal(replay.body.replayed, true);
  assert.equal(conflict.status, 409);
  assert.equal(conflict.body.error.code, "idempotency_conflict");

  const ledger = await json(await call(env, "/v1/credits/ledger", { token: registered.body.token }));
  assert.equal(ledger.status, 200);
  assert.equal(ledger.body.entries.length, 1);
  assert.equal(ledger.body.entries[0].amount, 25);
  assert.equal(ledger.body.entries[0].type, "admin_grant");
  assert.equal(JSON.stringify(ledger.body).includes("password"), false);
  assert.equal(JSON.stringify(ledger.body).includes("tokenHash"), false);
});

test("closed relay rejects zero-credit sessions with 402 before calling upstream", async (t) => {
  const env = makeEnv({ RELAY_MODE: "closed" });
  const registered = await register(env);
  const fetchMock = t.mock.method(globalThis, "fetch", async () => {
    throw new Error("upstream must not be called");
  });
  const response = await json(await call(env, "/v1/relay/chat/completions", {
    method: "POST",
    token: registered.body.token,
    headers: { "idempotency-key": "relay-request-0001" },
    body: { model: "test-model", messages: [{ role: "user", content: "hello" }] },
  }));
  assert.equal(response.status, 402);
  assert.equal(response.body.error.code, "insufficient_credits");
  assert.equal(fetchMock.mock.callCount(), 0);
});

test("trial relay works without login or credits and never writes billing ledger", async (t) => {
  const env = makeEnv({
    RELAY_MODE: "trial",
    MODEL_PRICING_JSON: JSON.stringify({
      "test-model": { inputCNYPerMillion: 1, outputCNYPerMillion: 2 },
    }),
  });
  t.mock.method(globalThis, "fetch", async () => new Response(JSON.stringify({
    id: "chatcmpl-trial",
    choices: [{ index: 0, message: { role: "assistant", content: "free ok" } }],
    usage: { prompt_tokens: 10, completion_tokens: 5, total_tokens: 15 },
  }), { status: 200, headers: { "content-type": "application/json" } }));

  const response = await call(env, "/v1/relay/chat/completions", {
    method: "POST",
    body: { model: "test-model", messages: [{ role: "user", content: "hello" }] },
  });
  assert.equal(response.status, 200);
  assert.equal(response.headers.get("x-aetheris-billing"), "trial-free");
  const text = await response.text();
  assert.match(text, /free ok/);
  const billingKeys = [...env.AETHERIS_KV.data.keys()].filter((key) =>
    key.startsWith("user:") || key.startsWith("ledger:") || key.startsWith("request:"));
  assert.deepEqual(billingKeys, []);
});

test("relay reserves and settles by usage without exposing upstream credentials", async (t) => {
  const env = makeEnv({ RELAY_MODE: "closed", CREDITS_PER_1K_TOKENS: "2", RELAY_RESERVE_CREDITS: "10" });
  const registered = await register(env);
  await grant(env, "person@example.com", 100);
  let upstreamAuthorization = "";
  const fetchMock = t.mock.method(globalThis, "fetch", async (_url, init) => {
    upstreamAuthorization = init.headers.Authorization;
    return new Response(JSON.stringify({
      id: "chatcmpl-test",
      choices: [{ index: 0, message: { role: "assistant", content: "ok" } }],
      usage: { prompt_tokens: 1000, completion_tokens: 500, total_tokens: 1500 },
    }), {
      status: 200,
      headers: {
        "content-type": "application/json",
        "x-upstream-secret": "do-not-forward",
      },
    });
  });

  const response = await call(env, "/v1/relay/chat/completions", {
    method: "POST",
    token: registered.body.token,
    headers: { "idempotency-key": "relay-request-0002" },
    body: {
      model: "test-model",
      requestId: "relay-request-0002",
      messages: [{ role: "user", content: "hello" }],
    },
  });
  const text = await response.text();
  assert.equal(response.status, 200);
  assert.match(text, /chatcmpl-test/);
  assert.equal(text.includes(UPSTREAM_KEY), false);
  assert.equal(response.headers.get("x-upstream-secret"), null);
  assert.equal(response.headers.get("x-request-id"), "relay-request-0002");
  assert.equal(upstreamAuthorization, `Bearer ${UPSTREAM_KEY}`);
  const forwarded = JSON.parse(fetchMock.mock.calls[0].arguments[1].body);
  assert.equal(forwarded.requestId, undefined);

  const me = await json(await call(env, "/v1/auth/me", { token: registered.body.token }));
  // reserve 10, actual ceil(1.5) * 2 = 4, refund 6.
  assert.equal(me.body.credits, 96);
  const ledger = await json(await call(env, "/v1/credits/ledger", { token: registered.body.token }));
  assert.deepEqual(ledger.body.entries.map((entry) => entry.amount), [6, -10, 100]);

  const duplicate = await json(await call(env, "/v1/relay/chat/completions", {
    method: "POST",
    token: registered.body.token,
    headers: { "idempotency-key": "relay-request-0002" },
    body: { model: "test-model", messages: [{ role: "user", content: "hello" }] },
  }));
  assert.equal(duplicate.status, 409);
  assert.equal(fetchMock.mock.callCount(), 1);
});

test("priced model settles input/output tokens with multiplier and preserves audit details", async (t) => {
  const pricing = JSON.stringify({
    "test-model": { inputCNYPerMillion: 1, outputCNYPerMillion: 2 },
  });
  const env = makeEnv({
    RELAY_MODE: "closed",
    MODEL_PRICING_JSON: pricing,
    PRICE_MULTIPLIER: "1.25",
    CREDITS_PER_CNY: "100",
    RELAY_RESERVE_CREDITS: "10",
  });
  const auth = await fundedUser(env, 100);
  const fetchMock = t.mock.method(globalThis, "fetch", async () => usageResponse({
    prompt_tokens: 200_000,
    completion_tokens: 100_000,
    total_tokens: 300_000,
  }));
  const requestId = "relay-itemized-0001";

  const response = await relayJson(env, auth.token, requestId);
  assert.equal(response.status, 200);
  await response.text();

  const me = await json(await call(env, "/v1/auth/me", { token: auth.token }));
  // (0.2 * 1 + 0.1 * 2) CNY * 1.25 * 100 = 50 credits.
  assert.equal(me.body.credits, 50);
  const charge = await getRequestCharge(env.AETHERIS_KV, auth.user.id, requestId);
  assert.equal(charge.status, "complete");
  assert.equal(charge.actualCost, 50);
  assert.equal(charge.inputTokens, 200_000);
  assert.equal(charge.outputTokens, 100_000);
  assert.equal(charge.totalTokens, 300_000);
  assert.equal(charge.pricingSource, "model-itemized");
  assert.equal(charge.estimated, false);
  assert.equal(charge.priceMultiplier, 1.25);
  assert.equal(charge.creditsPerCny, 100);
  assert.equal(charge.model, "test-model");
  assert.match(charge.pricingVersion, /^pricing-v1-/);
  assert.match(charge.settlementReason, /分项结算/);

  const ledger = await json(await call(env, "/v1/credits/ledger", { token: auth.token }));
  assert.deepEqual(ledger.body.entries.map((entry) => entry.amount), [-40, -10, 100]);
  const settlement = ledger.body.entries[0];
  assert.equal(settlement.type, "relay_settlement");
  assert.equal(settlement.estimated, false);
  assert.equal(settlement.billing.actualCost, 50);
  assert.equal(settlement.billing.inputTokens, 200_000);
  assert.equal(settlement.billing.outputTokens, 100_000);
  assert.equal(settlement.billing.pricingVersion, charge.pricingVersion);
  assert.match(settlement.reason, /deepseek|test-model/);

  const duplicate = await relayJson(env, auth.token, requestId);
  assert.equal(duplicate.status, 409);
  assert.equal(fetchMock.mock.callCount(), 1);
  const afterDuplicate = await json(await call(env, "/v1/auth/me", { token: auth.token }));
  assert.equal(afterDuplicate.body.credits, 50);
  const ledgerAfter = await json(await call(env, "/v1/credits/ledger", { token: auth.token }));
  assert.equal(ledgerAfter.body.entries.length, 3);
});

test("priced model applies minimum one credit except explicit zero prices", async (t) => {
  const pricing = JSON.stringify({
    "test-model": { inputCNYPerMillion: 1, outputCNYPerMillion: 2 },
    "zero-model": { inputCNYPerMillion: 0, outputCNYPerMillion: 0 },
  });
  const env = makeEnv({
    RELAY_MODE: "closed",
    ALLOWED_MODELS: "test-model,zero-model",
    MODEL_PRICING_JSON: pricing,
  });
  const auth = await fundedUser(env, 100);
  let upstreamCalls = 0;
  t.mock.method(globalThis, "fetch", async () => {
    upstreamCalls += 1;
    if (upstreamCalls === 1) {
      return usageResponse({ prompt_tokens: 1, completion_tokens: 1, total_tokens: 2 });
    }
    return new Response(JSON.stringify({
      id: "chatcmpl-zero-no-usage",
      choices: [{ index: 0, message: { role: "assistant", content: "free" } }],
    }), { status: 200, headers: { "content-type": "application/json" } });
  });

  const minimumId = "relay-minimum-0001";
  const minimumResponse = await relayJson(env, auth.token, minimumId);
  assert.equal(minimumResponse.status, 200);
  await minimumResponse.text();
  const minimumCharge = await getRequestCharge(env.AETHERIS_KV, auth.user.id, minimumId);
  assert.equal(minimumCharge.actualCost, 1);
  assert.equal(minimumCharge.balance, 99);

  const zeroId = "relay-zero-0001";
  const zeroResponse = await relayJson(env, auth.token, zeroId, "zero-model");
  assert.equal(zeroResponse.status, 200);
  await zeroResponse.text();
  const zeroCharge = await getRequestCharge(env.AETHERIS_KV, auth.user.id, zeroId);
  assert.equal(zeroCharge.actualCost, 0);
  assert.equal(zeroCharge.pricingSource, "model-itemized");
  assert.equal(zeroCharge.balance, 99);
});

test("unconfigured model and incomplete token split fall back to legacy total pricing", async (t) => {
  const env = makeEnv({
    RELAY_MODE: "closed",
    MODEL_PRICING_JSON: JSON.stringify({
      "another-model": { inputCNYPerMillion: 1, outputCNYPerMillion: 2 },
    }),
    CREDITS_PER_1K_TOKENS: "3",
  });
  const auth = await fundedUser(env, 100);
  let nextUsage = { prompt_tokens: 1000, completion_tokens: 1, total_tokens: 1001 };
  t.mock.method(globalThis, "fetch", async () => usageResponse(nextUsage));

  const fallbackId = "relay-unpriced-0001";
  const fallbackResponse = await relayJson(env, auth.token, fallbackId);
  assert.equal(fallbackResponse.status, 200);
  await fallbackResponse.text();
  const fallback = await getRequestCharge(env.AETHERIS_KV, auth.user.id, fallbackId);
  assert.equal(fallback.actualCost, 6); // ceil(1001 / 1000) * 3, not zero.
  assert.equal(fallback.pricingSource, "legacy-total");
  assert.equal(fallback.estimated, false);
  assert.equal(fallback.unitPrices, null);

  const pricedEnv = makeEnv({
    RELAY_MODE: "closed",
    MODEL_PRICING_JSON: JSON.stringify({
      "test-model": { inputCNYPerMillion: 1, outputCNYPerMillion: 2 },
    }),
    CREDITS_PER_1K_TOKENS: "2",
  });
  const pricedAuth = await fundedUser(pricedEnv, 100);
  nextUsage = { total_tokens: 1500 };
  const totalOnlyId = "relay-total-only-0001";
  const totalOnlyResponse = await relayJson(pricedEnv, pricedAuth.token, totalOnlyId);
  assert.equal(totalOnlyResponse.status, 200);
  await totalOnlyResponse.text();
  const totalOnly = await getRequestCharge(pricedEnv.AETHERIS_KV, pricedAuth.user.id, totalOnlyId);
  assert.equal(totalOnly.actualCost, 4); // ceil(1500 / 1000) * 2.
  assert.equal(totalOnly.pricingSource, "legacy-total");
  assert.equal(totalOnly.estimated, true);
  assert.equal(totalOnly.inputTokens, null);
  assert.equal(totalOnly.outputTokens, null);
  assert.match(totalOnly.settlementReason, /total 回退/);

  nextUsage = { prompt_tokens: 123 };
  const partialId = "relay-partial-without-total-0001";
  const partialResponse = await relayJson(pricedEnv, pricedAuth.token, partialId);
  assert.equal(partialResponse.status, 200);
  await partialResponse.text();
  const partial = await getRequestCharge(pricedEnv.AETHERIS_KV, pricedAuth.user.id, partialId);
  assert.equal(partial.actualCost, 10);
  assert.equal(partial.pricingSource, "reserve-estimate");
  assert.equal(partial.estimated, true);
  assert.equal(partial.inputTokens, 123);
  assert.equal(partial.outputTokens, null);
  assert.equal(partial.totalTokens, null);
});

test("failed upstream refunds once and a retry settles once without duplicate charges", async (t) => {
  const env = makeEnv({ RELAY_MODE: "closed", CREDITS_PER_1K_TOKENS: "1" });
  const auth = await fundedUser(env, 40);
  let upstreamCalls = 0;
  const fetchMock = t.mock.method(globalThis, "fetch", async () => {
    upstreamCalls += 1;
    if (upstreamCalls === 1) {
      return new Response("upstream failed", { status: 500 });
    }
    return usageResponse({ prompt_tokens: 1000, completion_tokens: 500, total_tokens: 1500 });
  });
  const requestId = "relay-failure-0001";

  const failed = await json(await relayJson(env, auth.token, requestId));
  assert.equal(failed.status, 502);
  const afterFailure = await json(await call(env, "/v1/auth/me", { token: auth.token }));
  assert.equal(afterFailure.body.credits, 40);
  const failedCharge = await getRequestCharge(env.AETHERIS_KV, auth.user.id, requestId);
  assert.equal(failedCharge.status, "failed");
  assert.equal(failedCharge.refunded, true);

  const retryResponse = await relayJson(env, auth.token, requestId);
  assert.equal(retryResponse.status, 200);
  await retryResponse.text();
  const retryCharge = await getRequestCharge(env.AETHERIS_KV, auth.user.id, requestId);
  assert.equal(retryCharge.status, "complete");
  assert.equal(retryCharge.settled, true);
  assert.equal(retryCharge.refunded, false);
  assert.equal(retryCharge.actualCost, 2);

  const duplicate = await relayJson(env, auth.token, requestId);
  assert.equal(duplicate.status, 409);
  assert.equal(fetchMock.mock.callCount(), 2);
  const me = await json(await call(env, "/v1/auth/me", { token: auth.token }));
  assert.equal(me.body.credits, 38);
  const ledger = await json(await call(env, "/v1/credits/ledger", { token: auth.token }));
  const counts = {};
  for (const entry of ledger.body.entries) counts[entry.type] = (counts[entry.type] || 0) + 1;
  assert.deepEqual(counts, { admin_grant: 1, relay_reserve: 2, relay_refund: 1, relay_settlement: 1 });
  const settlements = ledger.body.entries.filter((entry) => entry.type === "relay_settlement");
  assert.equal(settlements.length, 1);
  assert.equal(settlements[0].amount, 8);
});

test("invalid pricing configuration fails closed for trial relay before upstream", async (t) => {
  const env = makeEnv({ RELAY_MODE: "trial", MODEL_PRICING_JSON: "{broken" });
  const fetchMock = t.mock.method(globalThis, "fetch", async () => {
    throw new Error("upstream must not be called");
  });
  const response = await call(env, "/v1/health");
  assert.equal(response.status, 500);
  const relay = await call(env, "/v1/relay/chat/completions", {
    method: "POST",
    body: { model: "test-model", messages: [{ role: "user", content: "hello" }] },
  });
  assert.equal(relay.status, 500);
  assert.equal(fetchMock.mock.callCount(), 0);
});

test("stream is passed through and missing usage settles as estimated reserve", async (t) => {
  const env = makeEnv({ RELAY_MODE: "closed" });
  const registered = await register(env);
  await grant(env, "person@example.com", 40);
  t.mock.method(globalThis, "fetch", async () => new Response(
    'data: {"choices":[{"delta":{"content":"Hi"}}]}\n\ndata: [DONE]\n\n',
    { status: 200, headers: { "content-type": "text/event-stream" } },
  ));
  const waitTasks = [];
  const ctx = { waitUntil(promise) { waitTasks.push(promise); } };
  const response = await call(env, "/v1/relay/chat/completions", {
    method: "POST",
    token: registered.body.token,
    headers: { "idempotency-key": "relay-stream-0001" },
    body: {
      model: "test-model",
      stream: true,
      messages: [{ role: "user", content: "hello" }],
    },
  }, ctx);
  assert.equal(response.status, 200);
  assert.match(response.headers.get("content-type"), /text\/event-stream/);
  assert.match(await response.text(), /data: \[DONE\]/);
  await Promise.all(waitTasks);

  const me = await json(await call(env, "/v1/auth/me", { token: registered.body.token }));
  assert.equal(me.body.credits, 30);
  const charge = await getRequestCharge(env.AETHERIS_KV, registered.body.user.id, "relay-stream-0001");
  assert.equal(charge.actualCost, 10);
  assert.equal(charge.estimated, true);
  assert.equal(charge.pricingSource, "reserve-estimate");
  assert.equal(charge.model, "test-model");
  const ledger = await json(await call(env, "/v1/credits/ledger", { token: registered.body.token }));
  assert.equal(ledger.body.entries[0].type, "relay_settlement");
  assert.equal(ledger.body.entries[0].amount, 0);
  assert.equal(ledger.body.entries[0].estimated, true);
  assert.equal(ledger.body.entries[1].type, "relay_reserve");
  assert.equal(ledger.body.entries[1].estimated, true);
});

test("public model catalog exposes reasoning capabilities without secrets", async () => {
  const response = await call(makeEnv(), "/v1/models");
  const result = await json(response);
  assert.equal(result.status, 200);
  assert.deepEqual(result.body.data.map((model) => model.id), [
    "mimo-v2.6-flash", "mimo-v2.6-pro", "deepseek-flash", "deepseek-v4-pro",
  ]);
  const mimoPro = result.body.data.find((model) => model.id === "mimo-v2.6-pro");
  assert.equal(mimoPro.display_name, "MiMo V2.6 Pro");
  assert.deepEqual(mimoPro.reasoning_levels, []);
  const deepseek = result.body.data.find((model) => model.id === "deepseek-v4-pro");
  assert.deepEqual(deepseek.reasoning_levels, ["off", "high", "max"]);
  assert.equal(JSON.stringify(result.body).includes("test-deepseek-key"), false);
});

test("mimo pro is allowed and uses the shared upstream", async (t) => {
  const env = makeEnv({ RELAY_MODE: "trial" });
  let requestURL = "";
  let forwarded = null;
  t.mock.method(globalThis, "fetch", async (url, init) => {
    requestURL = String(url);
    forwarded = JSON.parse(init.body);
    return new Response(JSON.stringify({ choices: [{ message: { role: "assistant", content: "ok" } }] }), {
      status: 200,
      headers: { "content-type": "application/json" },
    });
  });
  const response = await call(env, "/v1/relay/chat/completions", {
    method: "POST",
    body: {
      model: "mimo-v2.6-pro",
      messages: [{ role: "user", content: "hello" }],
      thinking: { type: "enabled" },
      reasoning_effort: "high",
    },
  });
  assert.equal(response.status, 200);
  assert.equal(requestURL, "https://upstream.invalid/v1/chat/completions");
  assert.equal(forwarded.model, "mimo-v2.6-pro");
  // Generic passthrough compatibility remains; the Swift client must not add
  // DeepSeek-only effort controls for MiMo.
  assert.equal(forwarded.reasoning_effort, "high");
});

test("deepseek relay selects its own upstream and preserves thinking settings", async (t) => {
  const env = makeEnv({ RELAY_MODE: "trial" });
  let requestURL = "";
  let authorization = "";
  let forwarded = null;
  t.mock.method(globalThis, "fetch", async (url, init) => {
    requestURL = String(url);
    authorization = init.headers.Authorization;
    forwarded = JSON.parse(init.body);
    return new Response(JSON.stringify({ choices: [{ message: { role: "assistant", content: "ok" } }] }), {
      status: 200,
      headers: { "content-type": "application/json" },
    });
  });
  const response = await call(env, "/v1/relay/chat/completions", {
    method: "POST",
    body: {
      model: "deepseek-v4-pro",
      messages: [{ role: "user", content: "hello" }],
      thinking: { type: "enabled" },
      reasoning_effort: "max",
    },
  });
  assert.equal(response.status, 200);
  assert.equal(requestURL, "https://api.deepseek.com/v1/chat/completions");
  assert.equal(authorization, "Bearer test-deepseek-key-not-a-real-secret");
  assert.equal(forwarded.thinking.type, "enabled");
  assert.equal(forwarded.reasoning_effort, "max");
});

test("deepseek rejects unsupported effort and disallowed models before upstream", async (t) => {
  const fetchMock = t.mock.method(globalThis, "fetch", async () => {
    throw new Error("upstream must not be called");
  });
  const invalidEffort = await json(await call(makeEnv({ RELAY_MODE: "trial" }), "/v1/relay/chat/completions", {
    method: "POST",
    body: { model: "deepseek-flash", reasoning_effort: "low", messages: [{ role: "user", content: "hello" }] },
  }));
  assert.equal(invalidEffort.status, 400);
  assert.equal(invalidEffort.body.error.code, "invalid_reasoning_effort");
  const disallowed = await json(await call(makeEnv({ RELAY_MODE: "trial", ALLOWED_MODELS: "mimo-v2.6-flash" }), "/v1/relay/chat/completions", {
    method: "POST",
    body: { model: "deepseek-flash", messages: [{ role: "user", content: "hello" }] },
  }));
  assert.equal(disallowed.status, 403);
  assert.equal(disallowed.body.error.code, "model_not_allowed");
  assert.equal(fetchMock.mock.callCount(), 0);
});

test("admin update upload requires bearer admin and validates filenames", async () => {
  const env = makeEnv();
  const manifest = JSON.stringify({
    version: "1.2.0",
    build: "12",
    file: "Aetheris-1.2.0.zip",
    sha256: "a".repeat(64),
    signature: "original-signature-base64",
  });
  const unauthorized = await json(await call(env, "/v1/admin/updates/manifest.json", {
    method: "PUT",
    body: { version: "1.2.0" },
  }));
  assert.equal(unauthorized.status, 401);

  const forbidden = await json(await call(env, "/v1/admin/updates/manifest.json", {
    method: "PUT",
    token: "some-valid-looking-user-session-token-1234567890",
    rawBody: manifest,
    headers: { "content-type": "application/json" },
  }));
  assert.equal(forbidden.status, 403);

  const invalidName = await json(await call(env, "/v1/admin/updates/LabCrew-1.2.0.zip", {
    method: "PUT",
    admin: true,
    rawBody: "zip",
    headers: { "content-type": "application/zip" },
  }));
  assert.equal(invalidName.status, 400);

  const uploaded = await json(await call(env, "/v1/admin/updates/manifest.json", {
    method: "PUT",
    admin: true,
    rawBody: manifest,
    headers: { "content-type": "application/json" },
  }));
  assert.equal(uploaded.status, 201);
  assert.equal(uploaded.body.key, "updates/manifest.json");
  const stored = env.AETHERIS_RELEASES.objects.get("updates/manifest.json");
  assert.equal(new TextDecoder().decode(stored.bytes), manifest);
});

test("manifest and zip download from R2 with validators and cache headers; update info compares versions", async () => {
  const env = makeEnv();
  const manifestObject = {
    version: "1.2.0",
    build: "12",
    file: "Aetheris-1.2.0.zip",
    sha256: "b".repeat(64),
    signature: "preserve-me",
  };
  await env.AETHERIS_RELEASES.put(
    "updates/manifest.json",
    new TextEncoder().encode(JSON.stringify(manifestObject)),
  );
  await env.AETHERIS_RELEASES.put(
    "updates/Aetheris-1.2.0.zip",
    new TextEncoder().encode("fake zip bytes"),
  );

  const manifestResponse = await call(env, "/updates/manifest.json");
  assert.equal(manifestResponse.status, 200);
  assert.equal(manifestResponse.headers.get("content-type"), "application/json; charset=utf-8");
  assert.equal(manifestResponse.headers.get("content-length"), String(JSON.stringify(manifestObject).length));
  assert.match(manifestResponse.headers.get("cache-control"), /max-age=60/);
  assert.match(manifestResponse.headers.get("etag"), /^"etag-/);
  const manifestText = await manifestResponse.text();
  assert.equal(JSON.parse(manifestText).signature, "preserve-me");
  assert.equal(JSON.parse(manifestText).sha256, "b".repeat(64));

  const zipResponse = await call(env, "/updates/Aetheris-1.2.0.zip");
  assert.equal(zipResponse.status, 200);
  assert.equal(zipResponse.headers.get("content-type"), "application/zip");
  assert.equal(await zipResponse.text(), "fake zip bytes");

  const info = await json(await call(env, "/v1/update/info?currentVersion=1.1.9"));
  assert.equal(info.status, 200);
  assert.equal(info.body.updateAvailable, true);
  assert.equal(info.body.latestVersion, "1.2.0");
  assert.equal(info.body.manifest.signature, "preserve-me");

  const latest = await json(await call(env, "/v1/update/info?currentVersion=1.2.0"));
  assert.equal(latest.body.updateAvailable, false);
  assert.equal(latest.body.manifest, null);

  const missing = await call(env, "/updates/not-allowed.txt");
  assert.equal(missing.status, 400);
});

test("checkout is explicitly unconfigured and CORS denies unapproved browser origins", async () => {
  const env = makeEnv();
  const checkout = await json(await call(env, "/v1/billing/checkout", { method: "POST" }));
  assert.equal(checkout.status, 501);
  assert.equal(checkout.body.error.code, "payments_not_configured");

  const denied = await json(await call(env, "/v1/health", {
    headers: { Origin: "https://evil.example" },
  }));
  assert.equal(denied.status, 403);
  assert.equal(denied.body.error.code, "cors_origin_denied");

  const allowedEnv = makeEnv({ APP_ORIGIN: "https://app.aetheris.test" });
  const allowed = await call(allowedEnv, "/v1/health", {
    headers: { Origin: "https://app.aetheris.test" },
  });
  assert.equal(allowed.status, 200);
  assert.equal(allowed.headers.get("access-control-allow-origin"), "https://app.aetheris.test");
});
