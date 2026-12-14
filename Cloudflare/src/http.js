import { SERVICE_VERSION } from "./config.js";

export class HttpError extends Error {
  constructor(status, code, message, details) {
    super(message);
    this.status = status;
    this.code = code;
    this.details = details;
  }
}

const BASE_HEADERS = {
  "X-Content-Type-Options": "nosniff",
  "X-Frame-Options": "DENY",
  "Referrer-Policy": "no-referrer",
  "Content-Security-Policy": "default-src 'none'; frame-ancestors 'none'",
  "Strict-Transport-Security": "max-age=31536000",
  "Permissions-Policy": "camera=(), microphone=(), geolocation=()",
  "Cross-Origin-Resource-Policy": "same-origin",
  "Cache-Control": "no-store",
};

export function securityHeaders(origin) {
  const headers = { ...BASE_HEADERS };
  if (origin) {
    headers["Access-Control-Allow-Origin"] = origin;
    headers["Vary"] = "Origin";
  }
  return headers;
}

export function json(data, status = 200, origin = null, extraHeaders = {}) {
  return new Response(JSON.stringify(data), {
    status,
    headers: {
      ...securityHeaders(origin),
      ...extraHeaders,
      "Content-Type": "application/json; charset=utf-8",
    },
  });
}

export function errorResponse(error, origin = null) {
  if (error instanceof HttpError) {
    const body = { error: { code: error.code, message: error.message } };
    if (error.details !== undefined) body.error.details = error.details;
    return json(body, error.status, origin);
  }
  return json({
    error: {
      code: "internal_error",
      message: "服务暂时不可用，请稍后重试。",
    },
  }, 500, origin);
}

export function assertMethod(request, allowed) {
  if (!allowed.includes(request.method)) {
    const allow = allowed.join(", ");
    throw new HttpError(405, "method_not_allowed", "不支持该请求方法。", undefined);
  }
}

export async function readBodyBytes(request, limit) {
  const declared = Number(request.headers.get("content-length") || 0);
  if (declared > limit) throw new HttpError(413, "body_too_large", "请求体超过大小限制。");
  if (!request.body) {
    const bytes = new Uint8Array(await request.arrayBuffer());
    if (bytes.byteLength > limit) {
      throw new HttpError(413, "body_too_large", "请求体超过大小限制。");
    }
    return bytes;
  }

  const reader = request.body.getReader();
  const chunks = [];
  let total = 0;
  try {
    while (true) {
      const { done, value } = await reader.read();
      if (done) break;
      total += value.byteLength;
      if (total > limit) {
        await reader.cancel().catch(() => {});
        throw new HttpError(413, "body_too_large", "请求体超过大小限制。");
      }
      chunks.push(value);
    }
  } finally {
    reader.releaseLock();
  }
  const bytes = new Uint8Array(total);
  let offset = 0;
  for (const chunk of chunks) {
    bytes.set(chunk, offset);
    offset += chunk.byteLength;
  }
  return bytes;
}

export function decodeBodyBytes(bytes) {
  try {
    return new TextDecoder("utf-8", { fatal: true }).decode(bytes);
  } catch {
    throw new HttpError(400, "invalid_encoding", "请求体必须使用 UTF-8 编码。");
  }
}

export async function readBody(request, limit) {
  return decodeBodyBytes(await readBodyBytes(request, limit));
}

export function parseJsonBytes(bytes) {
  const text = decodeBodyBytes(bytes);
  if (!text.trim()) throw new HttpError(400, "invalid_json", "请求体必须是 JSON 对象。");
  let value;
  try {
    value = JSON.parse(text);
  } catch {
    throw new HttpError(400, "invalid_json", "JSON 格式无效。");
  }
  if (!value || Array.isArray(value) || typeof value !== "object") {
    throw new HttpError(400, "invalid_json", "请求体必须是 JSON 对象。");
  }
  return value;
}

export function assertJsonContentType(request) {
  const contentType = request.headers.get("content-type") || "";
  if (!contentType.toLowerCase().startsWith("application/json")) {
    throw new HttpError(415, "unsupported_media_type", "请使用 application/json。");
  }
}

export async function readJson(request, limit = 64 * 1024) {
  assertJsonContentType(request);
  return parseJsonBytes(await readBodyBytes(request, limit));
}

function bearer(request, pattern) {
  const match = pattern.exec(request.headers.get("authorization") || "");
  if (!match) throw new HttpError(401, "unauthorized", "请提供有效的 Bearer 凭证。");
  return match[1];
}

export function requireBearer(request) {
  return bearer(request, /^Bearer ([A-Za-z0-9_-]{20,256})$/);
}

export function requireAdmin(request, env) {
  if (!env.ADMIN_TOKEN) throw new HttpError(503, "admin_not_configured", "管理接口尚未配置。");
  const token = bearer(request, /^Bearer ([^\s]{1,4096})$/);
  const encoder = new TextEncoder();
  const actual = encoder.encode(token);
  const expected = encoder.encode(env.ADMIN_TOKEN);
  let difference = actual.length ^ expected.length;
  const length = Math.max(actual.length, expected.length);
  for (let i = 0; i < length; i++) {
    difference |= (actual[i] || 0) ^ (expected[i] || 0);
  }
  if (difference !== 0) throw new HttpError(403, "forbidden", "管理员凭证无效。");
}

export function healthResponse(_env, origin = null) {
  return json({
    ok: true,
    service: "aetheris-cloud",
    version: SERVICE_VERSION,
  }, 200, origin);
}
