export const SERVICE_VERSION = "1.0.0";

export const SESSION_TTL_SECONDS = 30 * 24 * 60 * 60;
export const ACCESS_TOKEN_TTL_SECONDS = 15 * 60;
export const REFRESH_IDLE_TTL_SECONDS = 30 * 24 * 60 * 60;
export const SESSION_ABSOLUTE_TTL_SECONDS = 90 * 24 * 60 * 60;
export const DEVICE_AUTH_TIMESTAMP_WINDOW_SECONDS = 300;
export const SECURITY_EVENT_RETENTION_SECONDS = 90 * 24 * 60 * 60;
export const REQUEST_ID_TTL_SECONDS = 7 * 24 * 60 * 60;
export const MAX_JSON_BODY_BYTES = 64 * 1024;
export const MAX_RELAY_BODY_BYTES = 1024 * 1024;
export const MAX_UPDATE_BODY_BYTES = 300 * 1024 * 1024;

function number(env, name, fallback, { min, max, integer = false }) {
  const raw = env[name];
  if (raw === undefined || raw === "") return fallback;
  if (typeof raw !== "number" && typeof raw !== "string") {
    throw new Error(`Invalid numeric configuration: ${name}`);
  }
  const value = typeof raw === "number" ? raw : Number(raw.trim());
  const valid = integer
    ? Number.isSafeInteger(value)
    : Number.isFinite(value);
  if (!valid || value < min || value > max) {
    throw new Error(`Invalid numeric configuration: ${name}`);
  }
  return value;
}

function integer(env, name, fallback, { min, max }) {
  return number(env, name, fallback, { min, max, integer: true });
}

function isPlainObject(value) {
  return value !== null && typeof value === "object" && !Array.isArray(value);
}

function validatePricingModelName(model) {
  return typeof model === "string" && model.length >= 1 && model.length <= 160 &&
    model.trim() === model && !/[\u0000-\u001f\u007f]/.test(model);
}

function loadModelPricing(env) {
  const raw = env.MODEL_PRICING_JSON;
  if (raw === undefined || raw === "") return Object.freeze(Object.create(null));

  let parsed = raw;
  if (typeof raw === "string") {
    try {
      parsed = JSON.parse(raw);
    } catch {
      throw new Error("Invalid MODEL_PRICING_JSON");
    }
  }
  if (!isPlainObject(parsed)) throw new Error("Invalid MODEL_PRICING_JSON");

  const entries = Object.entries(parsed);
  if (entries.length > 32) throw new Error("Invalid MODEL_PRICING_JSON: too many models");
  const pricing = Object.create(null);
  for (const [model, rates] of entries) {
    if (!validatePricingModelName(model) || !isPlainObject(rates)) {
      throw new Error("Invalid MODEL_PRICING_JSON");
    }
    const keys = Object.keys(rates).sort();
    if (keys.length !== 2 || keys[0] !== "inputCNYPerMillion" ||
        keys[1] !== "outputCNYPerMillion") {
      throw new Error(`Invalid MODEL_PRICING_JSON rates for model: ${model}`);
    }
    for (const key of keys) {
      if (typeof rates[key] !== "number" || !Number.isFinite(rates[key]) || rates[key] < 0) {
        throw new Error(`Invalid MODEL_PRICING_JSON rates for model: ${model}`);
      }
    }
    pricing[model] = Object.freeze({
      inputCNYPerMillion: rates.inputCNYPerMillion,
      outputCNYPerMillion: rates.outputCNYPerMillion,
    });
  }
  return Object.freeze(pricing);
}

function pricingVersion(pricing, multiplier, creditsPerCny, creditsPer1k) {
  const canonical = JSON.stringify({
    creditsPer1k,
    creditsPerCny,
    multiplier,
    models: Object.keys(pricing).sort().map((model) => [
      model,
      pricing[model].inputCNYPerMillion,
      pricing[model].outputCNYPerMillion,
    ]),
  });
  // Stable non-cryptographic fingerprint for correlating charge/ledger audit
  // records with the non-secret pricing configuration used at settlement.
  let hash = 2166136261;
  for (let index = 0; index < canonical.length; index += 1) {
    hash ^= canonical.charCodeAt(index);
    hash = Math.imul(hash, 16777619);
  }
  return `pricing-v1-${(hash >>> 0).toString(16).padStart(8, "0")}`;
}

function boolean(env, name, fallback) {
  const raw = env[name];
  if (raw === undefined || raw === "") return fallback;
  if (raw === true || raw === "true" || raw === "1") return true;
  if (raw === false || raw === "false" || raw === "0") return false;
  throw new Error(`Invalid boolean configuration: ${name}`);
}

export function loadConfig(env = {}) {
  const mode = env.RELAY_MODE || "beta";
  if (!["beta", "trial", "closed", "open"].includes(mode)) {
    throw new Error("Invalid RELAY_MODE");
  }
  const allowAnonymousTrial = boolean(env, "ALLOW_ANONYMOUS_TRIAL", false);
  if (mode === "trial" && !allowAnonymousTrial) {
    throw new Error("RELAY_MODE=trial requires ALLOW_ANONYMOUS_TRIAL=true");
  }
  if (mode === "open" && !boolean(env, "ALLOW_OPEN_ADMIN_RELAY", false)) {
    throw new Error("RELAY_MODE=open requires ALLOW_OPEN_ADMIN_RELAY=true");
  }

  const models = typeof env.ALLOWED_MODELS === "string"
    ? env.ALLOWED_MODELS.split(",").map((model) => model.trim()).filter(Boolean)
    : [];

  let appOrigin = typeof env.APP_ORIGIN === "string" ? env.APP_ORIGIN.trim() : "";
  if (appOrigin === "null") appOrigin = "";
  if (appOrigin && appOrigin !== "*") {
    let parsed;
    try {
      parsed = new URL(appOrigin);
    } catch {
      throw new Error("Invalid APP_ORIGIN");
    }
    if (!["https:", "http:"].includes(parsed.protocol) || parsed.pathname !== "/" ||
        parsed.search || parsed.hash || parsed.username || parsed.password) {
      throw new Error("Invalid APP_ORIGIN");
    }
    appOrigin = parsed.origin;
  }

  const creditsPer1k = integer(env, "CREDITS_PER_1K_TOKENS", 1, { min: 1, max: 1_000_000 });
  const priceMultiplier = number(env, "PRICE_MULTIPLIER", 1.25, { min: 0.1, max: 10 });
  const creditsPerCny = number(env, "CREDITS_PER_CNY", 100, { min: 1, max: 100_000 });
  const modelPricing = loadModelPricing(env);

  const passwordPepper = typeof env.AETHERIS_PASSWORD_PEPPER === "string" &&
    env.AETHERIS_PASSWORD_PEPPER.length > 0
    ? env.AETHERIS_PASSWORD_PEPPER
    : null;
  const fingerprintPepper = typeof env.AETHERIS_FINGERPRINT_PEPPER === "string" &&
    env.AETHERIS_FINGERPRINT_PEPPER.length > 0
    ? env.AETHERIS_FINGERPRINT_PEPPER
    : passwordPepper;
  const pepperKeyID = env.AETHERIS_PASSWORD_PEPPER_KEY_ID === undefined ||
      env.AETHERIS_PASSWORD_PEPPER_KEY_ID === ""
    ? "v1"
    : env.AETHERIS_PASSWORD_PEPPER_KEY_ID;
  if (typeof pepperKeyID !== "string" || !/^[A-Za-z0-9._:-]{1,64}$/.test(pepperKeyID)) {
    throw new Error("Invalid AETHERIS_PASSWORD_PEPPER_KEY_ID");
  }

  return {
    mode,
    allowAnonymousTrial,
    allowOpenAdminRelay: boolean(env, "ALLOW_OPEN_ADMIN_RELAY", false),
    allowPublicRegistration: boolean(env, "ALLOW_PUBLIC_REGISTRATION", false),
    legacySessionsEnabled: boolean(env, "LEGACY_SESSIONS_ENABLED", true),
    passwordPepper,
    pepperKeyID,
    fingerprintPepper,
    appOrigin: appOrigin || null,
    allowedModels: [...new Set(models)],
    signupCredits: integer(env, "SIGNUP_CREDITS", 0, { min: 0, max: 1_000_000_000 }),
    creditsPer1k,
    priceMultiplier,
    creditsPerCny,
    modelPricing,
    pricingVersion: pricingVersion(modelPricing, priceMultiplier, creditsPerCny, creditsPer1k),
    relayReserve: integer(env, "RELAY_RESERVE_CREDITS", 10, { min: 1, max: 1_000_000_000 }),
    // Cloudflare WebCrypto currently rejects PBKDF2 above 100,000 iterations.
    pbkdf2Iterations: integer(env, "PBKDF2_ITERATIONS", 100_000, { min: 1, max: 100_000 }),
  };
}

export function upstreamChatCompletionsUrl(baseUrl) {
  if (typeof baseUrl !== "string" || !baseUrl.trim()) {
    throw new Error("UPSTREAM_BASE_URL is not configured");
  }
  const url = new URL(baseUrl.trim());
  if (url.protocol !== "https:" || url.username || url.password || url.search || url.hash) {
    throw new Error("UPSTREAM_BASE_URL must be an HTTPS URL without credentials, query or fragment");
  }
  const path = url.pathname.replace(/\/+$/, "");
  url.pathname = path.endsWith("/chat/completions") ? path : `${path}/chat/completions`;
  return url.toString();
}
