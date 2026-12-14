import { loadConfig } from "./config.js";
import {
  HttpError,
  errorResponse,
  healthResponse,
  json,
} from "./http.js";
import { checkRateLimit, rateLimitRoute } from "./rate-limit.js";
import { login, logout, me, register } from "./routes-auth.js";
import { balance, checkout, grant, ledger } from "./routes-credits.js";
import {
  createInviteV2,
  deleteAccountV2,
  deviceExchangeV2,
  listDevicesV2,
  loginV2,
  logoutAllV2,
  logoutV2,
  meV2,
  refreshV2,
  registerV2,
  revokeDeviceV2,
} from "./routes-v2-auth.js";
import { relayChat } from "./relay.js";
import { publicModelCatalog } from "./models.js";
import {
  checkUpdateV2,
  downloadUpdateV2,
  getUpdate,
  putUpdate,
  updateInfo,
} from "./updates.js";

const ROUTE_METHODS = new Map([
  ["/v1/auth/register", ["POST"]],
  ["/v1/auth/login", ["POST"]],
  ["/v1/auth/me", ["GET"]],
  ["/v1/auth/logout", ["POST"]],
  ["/v1/credits/balance", ["GET"]],
  ["/v1/credits/ledger", ["GET"]],
  ["/v1/admin/credits/grant", ["POST"]],
  ["/v1/admin/invites", ["POST"]],
  ["/v2/auth/register", ["POST"]],
  ["/v2/auth/login", ["POST"]],
  ["/v2/auth/refresh", ["POST"]],
  ["/v2/auth/device-exchange", ["POST"]],
  ["/v2/auth/me", ["GET"]],
  ["/v2/auth/logout", ["POST"]],
  ["/v2/auth/logout-all", ["POST"]],
  ["/v2/devices", ["GET"]],
  ["/v2/account", ["DELETE"]],
  ["/v1/billing/checkout", ["POST"]],
  ["/v1/relay/chat/completions", ["POST"]],
  ["/v1/models", ["GET"]],
  ["/v1/update/info", ["GET"]],
  ["/v2/updates/check", ["GET"]],
  ["/v1/health", ["GET"]],
]);

function corsOrigin(request, config) {
  const origin = request.headers.get("Origin");
  if (!origin) return null;
  if (!config.appOrigin) {
    throw new HttpError(403, "cors_origin_denied", "不允许浏览器跨域请求。");
  }
  if (config.appOrigin === "*") return "*";
  if (origin !== config.appOrigin) {
    throw new HttpError(403, "cors_origin_denied", "不允许该来源的浏览器跨域请求。");
  }
  return config.appOrigin;
}

function optionsResponse(request, config) {
  const requestOrigin = request.headers.get("Origin");
  if (!requestOrigin) return new Response(null, { status: 204 });
  const allowed = corsOrigin(request, config);
  if (!allowed) {
    return json({
      error: { code: "cors_origin_denied", message: "不允许该来源的浏览器跨域请求。" },
    }, 403, null);
  }
  return new Response(null, {
    status: 204,
    headers: {
      "Access-Control-Allow-Origin": allowed,
      "Vary": "Origin",
      "Access-Control-Allow-Methods": "GET, POST, PUT, DELETE, OPTIONS",
      "Access-Control-Allow-Headers": "Authorization, Content-Type, Idempotency-Key, X-Request-Id, X-Aetheris-Device, X-Aetheris-Timestamp, X-Aetheris-Nonce, X-Aetheris-Signature",
      "Access-Control-Max-Age": "600",
      "X-Content-Type-Options": "nosniff",
      "Cache-Control": "no-store",
    },
  });
}

async function dispatch(request, env, config, url, origin, ctx) {
  const { pathname } = url;
  const method = request.method;

  if (pathname.startsWith("/v1/admin/updates/")) {
    if (method !== "PUT") {
      const error = new HttpError(405, "method_not_allowed", "不支持该请求方法。");
      error.allow = "PUT";
      throw error;
    }
    return json((await putUpdate(request, env, pathname)).body, 201, origin);
  }
  if (pathname.startsWith("/v2/updates/download/")) {
    if (method !== "GET") {
      throw new HttpError(405, "method_not_allowed", "不支持该请求方法。");
    }
    return downloadUpdateV2(request, env, config, pathname);
  }
  if (pathname.startsWith("/updates/")) {
    if (method !== "GET") {
      throw new HttpError(405, "method_not_allowed", "不支持该请求方法。");
    }
    return getUpdate(request, env, pathname, origin);
  }

  const deviceRevokeMatch = /^\/v2\/devices\/([^/]+)\/revoke$/.exec(pathname);
  if (deviceRevokeMatch && method !== "POST") {
    const error = new HttpError(405, "method_not_allowed", "不支持该请求方法。");
    error.allow = "POST";
    throw error;
  }

  const allowed = ROUTE_METHODS.get(pathname);
  if (allowed) {
    if (!allowed.includes(method)) {
      const error = new HttpError(405, "method_not_allowed", "不支持该请求方法。");
      error.allow = allowed.join(", ");
      throw error;
    }
  }

  switch (pathname) {
    case "/v1/health": {
      if (url.searchParams.get("deep") !== "1") return healthResponse(env, origin);
      const result = { ok: true, mode: config.mode, kv: false, crypto: false };
      try {
        await env.AETHERIS_KV.get("health:probe");
        result.kv = true;
        const key = await crypto.subtle.importKey("raw", new TextEncoder().encode("probe"), "PBKDF2", false, ["deriveBits"]);
        await crypto.subtle.deriveBits({ name: "PBKDF2", hash: "SHA-256", salt: new Uint8Array(16), iterations: 1000 }, key, 256);
        result.crypto = true;
        return json(result, 200, origin);
      } catch (error) {
        result.ok = false;
        result.stage = result.kv ? "crypto" : "kv";
        result.message = String(error?.message || error).slice(0, 180);
        return json(result, 500, origin);
      }
    }
    case "/v1/auth/register": {
      const result = await register(request, env, config);
      return json(result.body, result.status, origin);
    }
    case "/v1/auth/login": {
      const result = await login(request, env, config);
      return json(result.body, result.status, origin);
    }
    case "/v1/auth/me": {
      const result = await me(request, env, config);
      return json(result.body, result.status, origin);
    }
    case "/v1/auth/logout": {
      const result = await logout(request, env, config);
      return json(result.body, result.status, origin);
    }
    case "/v2/auth/register": {
      const result = await registerV2(request, env, config);
      return json(result.body, result.status, origin);
    }
    case "/v2/auth/login": {
      const result = await loginV2(request, env, config);
      return json(result.body, result.status, origin);
    }
    case "/v2/auth/refresh": {
      const result = await refreshV2(request, env, config, url);
      return json(result.body, result.status, origin);
    }
    case "/v2/auth/device-exchange": {
      const result = await deviceExchangeV2(request, env, config);
      return json(result.body, result.status, origin);
    }
    case "/v2/auth/me": {
      const result = await meV2(request, env, config);
      return json(result.body, result.status, origin);
    }
    case "/v2/auth/logout": {
      const result = await logoutV2(request, env, config, url);
      return json(result.body, result.status, origin);
    }
    case "/v2/auth/logout-all": {
      const result = await logoutAllV2(request, env, config, url);
      return json(result.body, result.status, origin);
    }
    case "/v2/devices": {
      const result = await listDevicesV2(request, env, config);
      return json(result.body, result.status, origin);
    }
    case "/v2/account": {
      const result = await deleteAccountV2(request, env, config, url);
      return json(result.body, result.status, origin);
    }
    case "/v1/credits/balance": {
      const result = await balance(request, env, config);
      return json(result.body, result.status, origin);
    }
    case "/v1/credits/ledger": {
      const result = await ledger(request, env, config);
      return json(result.body, result.status, origin);
    }
    case "/v1/admin/credits/grant": {
      const result = await grant(request, env);
      return json(result.body, result.status, origin);
    }
    case "/v1/admin/invites": {
      const result = await createInviteV2(request, env, config);
      return json(result.body, result.status, origin);
    }
    case "/v1/billing/checkout":
      return checkout();
    case "/v1/relay/chat/completions":
      return relayChat(request, env, config, origin, ctx);
    case "/v1/models":
      return json(publicModelCatalog(env, config), 200, origin, {
        "Cache-Control": "no-store",
      });
    case "/v1/update/info": {
      const result = await updateInfo(request, env, url);
      return json(result.body, result.status, origin);
    }
    case "/v2/updates/check": {
      const result = await checkUpdateV2(request, env, config, url);
      return json(result.body, result.status, origin);
    }
    default:
      if (deviceRevokeMatch && pathname.startsWith("/v2/devices/")) {
        const result = await revokeDeviceV2(request, env, config, url, deviceRevokeMatch[1]);
        return json(result.body, result.status, origin);
      }
      throw new HttpError(404, "not_found", "接口不存在。");
  }
}

export default {
  async fetch(request, env = {}, ctx = {}) {
    let config;
    let origin = null;
    let url;
    try {
      config = loadConfig(env);
      origin = corsOrigin(request, config);
      url = new URL(request.url);
      if (request.method === "OPTIONS") return optionsResponse(request, config);
      const route = rateLimitRoute(url.pathname, request.method);
      const rate = checkRateLimit(request, route);
      const response = await dispatch(request, env, config, url, origin, ctx);
      if (response && rate.remaining !== undefined) {
        response.headers.set("X-RateLimit-Limit", String(rate.limit));
        response.headers.set("X-RateLimit-Remaining", String(rate.remaining));
      }
      return response;
    } catch (error) {
      const response = errorResponse(error, origin);
      if (error?.retryAfter) response.headers.set("Retry-After", String(error.retryAfter));
      if (error?.allow) response.headers.set("Allow", error.allow);
      return response;
    }
  },
};
