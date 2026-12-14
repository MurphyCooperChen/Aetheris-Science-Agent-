import { HttpError } from "./http.js";

// Per-isolate, best-effort fixed windows. Cloudflare may run many isolates and
// this state is neither shared nor durable; it is abuse damping, not a quota.
const buckets = new Map();
const WINDOW_MS = 60_000;
const MAX_BUCKETS = 10_000;

const LIMITS = {
  auth_register: 10,
  auth_login: 20,
  auth_refresh: 30,
  auth_device_write: 30,
  auth_session: 60,
  credits_read: 60,
  credits_grant: 30,
  relay: 60,
  invite_admin: 30,
  model_catalog: 120,
  updates_admin: 30,
  updates_public: 180,
  update_info: 120,
  update_check: 120,
  update_download: 60,
  health: 120,
  billing: 20,
};

export function rateLimitRoute(pathname, method) {
  if (pathname === "/v1/auth/register" || pathname === "/v2/auth/register") return "auth_register";
  if (pathname === "/v1/auth/login" || pathname === "/v2/auth/login") return "auth_login";
  if (pathname === "/v2/auth/refresh") return "auth_refresh";
  if (["/v2/auth/logout", "/v2/auth/logout-all", "/v2/account"].includes(pathname) ||
      /^\/v2\/devices\/[^/]+\/revoke$/.test(pathname)) return "auth_device_write";
  if (["/v1/auth/me", "/v1/auth/logout", "/v2/devices"].includes(pathname)) return "auth_session";
  if (pathname.startsWith("/v1/credits/")) return "credits_read";
  if (pathname === "/v1/admin/credits/grant") return "credits_grant";
  if (pathname === "/v1/admin/invites") return "invite_admin";
  if (pathname === "/v1/relay/chat/completions") return "relay";
  if (pathname === "/v1/models") return "model_catalog";
  if (pathname.startsWith("/v1/admin/updates/")) return "updates_admin";
  if (pathname === "/v1/update/info") return "update_info";
  if (pathname === "/v2/updates/check") return "update_check";
  if (pathname.startsWith("/v2/updates/download/")) return "update_download";
  if (pathname.startsWith("/updates/")) return "updates_public";
  if (pathname === "/v1/health") return "health";
  if (pathname === "/v1/billing/checkout") return "billing";
  return "default";
}

function consumeBucket(key, limit, now) {
  const window = Math.floor(now / WINDOW_MS);
  const bucketKey = `${key}:${window}`;
  const count = (buckets.get(bucketKey) || 0) + 1;
  buckets.set(bucketKey, count);
  if (buckets.size > MAX_BUCKETS) {
    for (const [oldKey] of buckets) {
      if (!oldKey.endsWith(`:${window}`)) buckets.delete(oldKey);
      if (buckets.size <= MAX_BUCKETS / 2) break;
    }
  }
  if (count > limit) {
    const retryAfter = Math.max(1, Math.ceil(((window + 1) * WINDOW_MS - now) / 1000));
    const error = new HttpError(429, "rate_limited", "请求过于频繁，请稍后重试。");
    error.retryAfter = retryAfter;
    throw error;
  }
  return { limit, remaining: Math.max(0, limit - count) };
}

export function checkRateLimit(request, route, now = Date.now()) {
  const limit = LIMITS[route] || 120;
  const ip = request.headers.get("CF-Connecting-IP") || "unknown";
  return consumeBucket(`ip:${ip}:${route}`, limit, now);
}

/** Callers must supply IDs resolved from a verified session, never the
 * unauthenticated X-Aetheris-Device header. */
export function checkIdentityRateLimit(route, { accountId = null, deviceId = null } = {}, now = Date.now()) {
  const limit = LIMITS[route] || 120;
  let result = { limit, remaining: limit };
  if (accountId) result = consumeBucket(`account:${accountId}:${route}`, limit, now);
  if (deviceId) result = consumeBucket(`device:${deviceId}:${route}`, limit, now);
  return result;
}

export function clearRateLimits() {
  buckets.clear();
}
