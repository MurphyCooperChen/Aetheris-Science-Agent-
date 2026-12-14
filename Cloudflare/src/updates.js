import { MAX_UPDATE_BODY_BYTES } from "./config.js";
import { HttpError, requireAdmin } from "./http.js";

const MANIFEST_KEY = "updates/manifest.json";
const MAX_VERSION_LENGTH = 40;

function decodePath(value) {
  try {
    return decodeURIComponent(value);
  } catch {
    throw new HttpError(400, "invalid_path", "更新路径无效。");
  }
}

function safeRelativePath(path, { admin = false } = {}) {
  if (!path || path.length > 240 || path.startsWith("/") || path.includes("\\")) return null;
  const parts = path.split("/");
  if (parts.some((part) => !part || part === "." || part === ".." || /[\u0000-\u001f\u007f]/.test(part))) {
    return null;
  }
  const filename = parts[parts.length - 1];
  if (!/\.(?:json|zip)$/i.test(filename)) return null;
  if (admin && parts.length !== 1) return null;
  if (admin && filename !== "manifest.json" && !/^Aetheris-[A-Za-z0-9][A-Za-z0-9._-]{0,180}\.zip$/.test(filename)) {
    return null;
  }
  return path;
}

function contentType(filename) {
  return filename.toLowerCase().endsWith(".json")
    ? "application/json; charset=utf-8"
    : "application/zip";
}

function cacheControl(key) {
  return key === MANIFEST_KEY
    ? "public, max-age=60"
    : "public, max-age=3600";
}

function objectHeaders(object, key, origin = null) {
  const headers = {
    "Content-Type": contentType(key),
    "Content-Length": String(object.size),
    "Cache-Control": cacheControl(key),
    "ETag": object.httpEtag || `"${object.etag}"`,
    "X-Content-Type-Options": "nosniff",
    "X-Frame-Options": "DENY",
    "Referrer-Policy": "no-referrer",
    "Content-Security-Policy": "default-src 'none'; frame-ancestors 'none'",
    "Strict-Transport-Security": "max-age=31536000",
    "Permissions-Policy": "camera=(), microphone=(), geolocation=()",
    "Cross-Origin-Resource-Policy": "cross-origin",
    ...(origin ? { "Access-Control-Allow-Origin": origin, "Vary": "Origin" } : {}),
  };
  if (object.uploaded) {
    headers["Last-Modified"] = new Date(object.uploaded).toUTCString();
  }
  return headers;
}

export async function getUpdate(request, env, pathname, origin = null) {
  let relative;
  if (pathname === "/updates/manifest.json") {
    relative = "manifest.json";
  } else if (pathname.startsWith("/updates/")) {
    relative = safeRelativePath(decodePath(pathname.slice("/updates/".length)));
  }
  if (!relative) throw new HttpError(400, "invalid_update_file", "只允许访问 .json 或 .zip 更新文件。");
  const key = `updates/${relative}`;
  const object = await env.AETHERIS_RELEASES.get(key);
  if (!object) throw new HttpError(404, "update_not_found", "更新文件不存在。");

  const ifNoneMatch = request.headers.get("if-none-match");
  const etag = object.httpEtag || `"${object.etag}"`;
  if (ifNoneMatch && ifNoneMatch.split(",").map((value) => value.trim()).includes(etag)) {
    return new Response(null, {
      status: 304,
      headers: { ...objectHeaders(object, key, origin), "Content-Length": "0" },
    });
  }
  return new Response(object.body, {
    status: 200,
    headers: objectHeaders(object, key, origin),
  });
}

export function compareVersions(left, right) {
  const a = String(left).split(".");
  const b = String(right).split(".");
  const length = Math.max(a.length, b.length);
  for (let i = 0; i < length; i++) {
    const rawA = a[i] ?? "0";
    const rawB = b[i] ?? "0";
    const numericA = /^\d+$/.test(rawA);
    const numericB = /^\d+$/.test(rawB);
    if (numericA && numericB) {
      const numberA = BigInt(rawA);
      const numberB = BigInt(rawB);
      if (numberA !== numberB) return numberA > numberB ? 1 : -1;
    } else if (rawA !== rawB) {
      return rawA > rawB ? 1 : -1;
    }
  }
  return 0;
}

function validateVersion(value, field) {
  if (typeof value !== "string" || !value.trim() || value.length > MAX_VERSION_LENGTH ||
      !/^[0-9A-Za-z][0-9A-Za-z._+-]*$/.test(value.trim())) {
    throw new HttpError(400, "invalid_version", `${field} 无效。`);
  }
  return value.trim();
}

export async function updateInfo(request, env, url) {
  const currentVersion = validateVersion(url.searchParams.get("currentVersion"), "currentVersion");
  const object = await env.AETHERIS_RELEASES.get(MANIFEST_KEY);
  if (!object) {
    return {
      status: 200,
      body: { updateAvailable: false, currentVersion, latestVersion: null, manifest: null },
    };
  }
  let manifest;
  try {
    manifest = await object.json();
  } catch {
    throw new HttpError(502, "invalid_update_manifest", "更新清单暂时无法读取。");
  }
  if (!manifest || typeof manifest !== "object" || Array.isArray(manifest) ||
      typeof manifest.version !== "string") {
    throw new HttpError(502, "invalid_update_manifest", "更新清单格式无效。");
  }
  let latestVersion;
  try {
    latestVersion = validateVersion(manifest.version, "manifest.version");
  } catch {
    throw new HttpError(502, "invalid_update_manifest", "更新清单版本格式无效。");
  }
  const updateAvailable = compareVersions(latestVersion, currentVersion) > 0;
  if (!updateAvailable) {
    return {
      status: 200,
      body: { updateAvailable: false, currentVersion, latestVersion, manifest: null },
    };
  }
  return {
    status: 200,
    body: {
      ...manifest,
      updateAvailable: true,
      currentVersion,
      latestVersion,
      manifest,
    },
  };
}

async function limitStream(body, limit) {
  if (!body) throw new HttpError(400, "empty_body", "上传内容不能为空。");
  const reader = body.getReader();
  let total = 0;
  return new ReadableStream({
    async pull(controller) {
      try {
        const { done, value } = await reader.read();
        if (done) {
          controller.close();
          return;
        }
        total += value.byteLength;
        if (total > limit) {
          await reader.cancel().catch(() => {});
          controller.error(new HttpError(413, "body_too_large", "更新包不得超过 300MB。"));
          return;
        }
        controller.enqueue(value);
      } catch (error) {
        controller.error(error);
      }
    },
    cancel(reason) {
      return reader.cancel(reason);
    },
  });
}

export async function putUpdate(request, env, pathname) {
  requireAdmin(request, env);
  const prefix = "/v1/admin/updates/";
  const filename = safeRelativePath(decodePath(pathname.slice(prefix.length)), { admin: true });
  if (!filename) {
    throw new HttpError(400, "invalid_filename", "仅允许 manifest.json 和 Aetheris-*.zip。");
  }
  const declared = Number(request.headers.get("content-length") || 0);
  if (!Number.isFinite(declared) || declared < 0 || declared > MAX_UPDATE_BODY_BYTES) {
    throw new HttpError(413, "body_too_large", "更新包不得超过 300MB。");
  }
  if (!request.body) throw new HttpError(400, "empty_body", "上传内容不能为空。");
  const key = `updates/${filename}`;
  const body = await limitStream(request.body, MAX_UPDATE_BODY_BYTES);
  let result;
  try {
    result = await env.AETHERIS_RELEASES.put(key, body, {
      httpMetadata: {
        contentType: contentType(filename),
        cacheControl: cacheControl(key),
      },
    });
  } catch (error) {
    if (error instanceof HttpError) throw error;
    throw error;
  }
  return {
    status: 201,
    body: {
      ok: true,
      key,
      size: result?.size ?? null,
      etag: result?.httpEtag || result?.etag || null,
    },
  };
}

export function assertGet(request) {
  assertMethod(request, ["GET"]);
}
