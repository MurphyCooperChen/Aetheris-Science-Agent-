import { MAX_UPDATE_BODY_BYTES } from "./config.js";
import { HttpError, requireAdmin } from "./http.js";
import { repositoryFor } from "./identity-repository.js";
import { authenticateAccessOrLegacy } from "./routes-v2-auth.js";

const MANIFEST_KEY = "updates/manifest.json";
const MAX_VERSION_LENGTH = 40;
const MAX_MANIFEST_BYTES = 1024 * 1024;
const UPDATE_CHANNELS = ["stable", "beta"];
const CHANNEL_STATE_PREFIX = "update:channel:";

function decodePath(value) {
  try {
    return decodeURIComponent(value);
  } catch {
    throw new HttpError(400, "invalid_path", "更新路径无效。");
  }
}

function safeRelativePath(path, { admin = false, download = false } = {}) {
  if (!path || path.length > 240 || path.startsWith("/") || path.includes("\\")) return null;
  const parts = path.split("/");
  if (parts.some((part) => !part || part === "." || part === ".." || /[\u0000-\u001f\u007f]/.test(part))) {
    return null;
  }
  const filename = parts[parts.length - 1];
  if (!/\.(?:json|zip)$/i.test(filename)) return null;
  if (download && !/\.zip$/i.test(filename)) return null;
  if (admin && parts.length !== 1) return null;
  if (admin && filename !== "manifest.json" && !/^Aetheris-[A-Za-z0-9][A-Za-z0-9._-]{0,180}\.zip$/.test(filename)) {
    return null;
  }
  return path;
}

export function parseUpdateChannel(value, { fallback = null } = {}) {
  if (value === undefined || value === null || value === "") {
    if (fallback) return fallback;
    throw new HttpError(400, "invalid_channel", "更新通道仅支持 stable 或 beta。");
  }
  if (typeof value !== "string" || !UPDATE_CHANNELS.includes(value)) {
    throw new HttpError(400, "invalid_channel", "更新通道仅支持 stable 或 beta。");
  }
  return value;
}

function channelManifestKey(channel) {
  return `updates/${channel}/manifest.json`;
}

function channelStateKey(channel) {
  return `${CHANNEL_STATE_PREFIX}${channel}`;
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

/** Build numbers are decimal strings; compare by value, not lexicographically. */
export function compareBuildNumbers(left, right) {
  const normalize = (value) => {
    const trimmed = String(value).replace(/^0+/, "");
    return trimmed === "" ? "0" : trimmed;
  };
  const a = normalize(left);
  const b = normalize(right);
  if (a.length !== b.length) return a.length > b.length ? 1 : -1;
  if (a === b) return 0;
  return a > b ? 1 : -1;
}

function validateVersion(value, field) {
  if (typeof value !== "string" || !value.trim() || value.length > MAX_VERSION_LENGTH ||
      !/^[0-9A-Za-z][0-9A-Za-z._+-]*$/.test(value.trim())) {
    throw new HttpError(400, "invalid_version", `${field} 无效。`);
  }
  return value.trim();
}

function validateBuild(value, field) {
  if (typeof value !== "string" || !/^\d{1,20}$/.test(value) || /^0+$/.test(value)) {
    throw new HttpError(400, "invalid_build", `${field} 无效。`);
  }
  return value;
}

async function loadManifestObject(object) {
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
  try {
    validateVersion(manifest.version, "manifest.version");
  } catch {
    throw new HttpError(502, "invalid_update_manifest", "更新清单版本格式无效。");
  }
  return manifest;
}

function updateAvailableFor(manifest, currentVersion, currentBuild) {
  const versionComparison = compareVersions(manifest.version, currentVersion);
  if (versionComparison < 0) return false;
  if (!currentBuild) return versionComparison > 0;
  // A client that reports a build expects a strictly newer build as well; this
  // prevents re-offering the same binary under a bumped marketing version.
  if (typeof manifest.build !== "string" || !/^\d{1,20}$/.test(manifest.build)) return false;
  return compareBuildNumbers(manifest.build, currentBuild) > 0;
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
  const manifest = await loadManifestObject(object);
  const latestVersion = manifest.version.trim();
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

async function resolveManifestKey(env, channel) {
  try {
    const state = await env.AETHERIS_KV.get(channelStateKey(channel), "json");
    if (state && typeof state.manifestKey === "string" &&
        /^updates\/(?:stable|beta)\/manifest\.json$/.test(state.manifestKey)) {
      return state.manifestKey;
    }
  } catch {
    // KV is an optimization/audit record here; a miss must not break updates.
  }
  return channelManifestKey(channel);
}

async function recordUpdateCheck(env, context, config, fields) {
  if (!env.IDENTITY_REPOSITORY && !env.AETHERIS_DB) return;
  try {
    const repository = context?.repository ?? repositoryFor(env);
    await repository.recordUpdateCheck({
      id: crypto.randomUUID(),
      account_id: context?.account?.id ?? context?.user?.id ?? null,
      device_id: context?.device?.id ?? null,
      channel: fields.channel,
      current_version: fields.currentVersion,
      current_build: fields.currentBuild ?? null,
      latest_version: fields.latestVersion ?? null,
      latest_build: fields.latestBuild ?? null,
      update_available: fields.updateAvailable ? 1 : 0,
      created_at: typeof config?.now === "function" ? config.now() : Date.now(),
    });
  } catch {
    // Update delivery must not fail because the audit write failed.
  }
}

/**
 * Account-authenticated update check. The Worker only selects and forwards the
 * signed manifest; Ed25519 signature, checksum, size and downgrade checks
 * remain mandatory in the client.
 */
export async function checkUpdateV2(request, env, config, url) {
  const context = await authenticateAccessOrLegacy(request, env, config);
  const channel = parseUpdateChannel(url.searchParams.get("channel"), { fallback: "stable" });
  const currentVersion = validateVersion(url.searchParams.get("currentVersion"), "currentVersion");
  const rawBuild = url.searchParams.get("build");
  const currentBuild = rawBuild === null || rawBuild === ""
    ? null
    : validateBuild(rawBuild, "build");

  let object = await env.AETHERIS_RELEASES.get(await resolveManifestKey(env, channel));
  // Legacy root manifests predate channels and are treated as stable only.
  if (!object && channel === "stable") {
    object = await env.AETHERIS_RELEASES.get(MANIFEST_KEY);
  }

  if (!object) {
    await recordUpdateCheck(env, context, config, {
      channel, currentVersion, currentBuild,
      latestVersion: null, latestBuild: null, updateAvailable: false,
    });
    return {
      status: 200,
      body: {
        channel,
        updateAvailable: false,
        currentVersion,
        currentBuild,
        latestVersion: null,
        latestBuild: null,
        manifest: null,
        download: null,
      },
    };
  }

  const manifest = await loadManifestObject(object);
  const latestVersion = manifest.version.trim();
  const latestBuild = typeof manifest.build === "string" ? manifest.build : null;
  const updateAvailable = updateAvailableFor(manifest, currentVersion, currentBuild);
  const file = updateAvailable && typeof manifest.file === "string"
    ? safeRelativePath(manifest.file, { download: true })
    : null;
  const download = file
    ? {
      path: `/v2/updates/download/${channel}/${file}`,
      url: new URL(`/v2/updates/download/${channel}/${file}`, url.origin).toString(),
    }
    : null;

  await recordUpdateCheck(env, context, config, {
    channel, currentVersion, currentBuild,
    latestVersion, latestBuild, updateAvailable,
  });

  return {
    status: 200,
    body: {
      channel,
      updateAvailable,
      currentVersion,
      currentBuild,
      latestVersion,
      latestBuild,
      manifest: updateAvailable ? manifest : null,
      download,
    },
  };
}

/** Account-authenticated download. Files are never publicly cacheable here. */
export async function downloadUpdateV2(request, env, config, pathname) {
  await authenticateAccessOrLegacy(request, env, config);
  const prefix = "/v2/updates/download/";
  const rest = decodePath(pathname.slice(prefix.length));
  const separator = rest.indexOf("/");
  if (separator <= 0) {
    throw new HttpError(400, "invalid_update_file", "更新下载路径无效。");
  }
  const channel = parseUpdateChannel(rest.slice(0, separator));
  const relative = safeRelativePath(rest.slice(separator + 1), { download: true });
  if (!relative) {
    throw new HttpError(400, "invalid_update_file", "只允许下载 .zip 更新文件。");
  }

  let key = `updates/${channel}/${relative}`;
  let object = await env.AETHERIS_RELEASES.get(key);
  if (!object && channel === "stable") {
    key = `updates/${relative}`;
    object = await env.AETHERIS_RELEASES.get(key);
  }
  if (!object) throw new HttpError(404, "update_not_found", "更新文件不存在。");

  return new Response(object.body, {
    status: 200,
    headers: {
      ...objectHeaders(object, key),
      "Cache-Control": "private, no-store",
      "Vary": "Authorization",
    },
  });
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

function parseChannelManifest(bytes) {
  let manifest;
  try {
    manifest = JSON.parse(new TextDecoder("utf-8", { fatal: true }).decode(bytes));
  } catch {
    throw new HttpError(400, "invalid_update_manifest", "更新清单必须是有效 JSON。");
  }
  if (!manifest || typeof manifest !== "object" || Array.isArray(manifest)) {
    throw new HttpError(400, "invalid_update_manifest", "更新清单必须是 JSON 对象。");
  }
  try {
    validateVersion(manifest.version, "manifest.version");
    validateBuild(manifest.build, "manifest.build");
  } catch {
    throw new HttpError(400, "invalid_update_manifest", "更新清单版本或 build 无效。");
  }
  if (typeof manifest.sha256 !== "string" || !/^[0-9a-fA-F]{64}$/.test(manifest.sha256)) {
    throw new HttpError(400, "invalid_update_manifest", "更新清单 sha256 无效。");
  }
  if (typeof manifest.signature !== "string" || !manifest.signature || manifest.signature.length > 8192) {
    throw new HttpError(400, "invalid_update_manifest", "更新清单签名无效。");
  }
  if (!Number.isSafeInteger(manifest.size) || manifest.size <= 0) {
    throw new HttpError(400, "invalid_update_manifest", "更新清单 size 无效。");
  }
  if (!safeRelativePath(manifest.file, { download: true })) {
    throw new HttpError(400, "invalid_update_manifest", "更新清单 file 无效。");
  }
  return manifest;
}

async function recordChannelRelease(env, channel, manifest, manifestKey) {
  const state = {
    channel,
    version: manifest.version,
    build: manifest.build,
    file: manifest.file,
    sha256: manifest.sha256.toLowerCase(),
    size: manifest.size,
    keyID: typeof manifest.keyID === "string" ? manifest.keyID : null,
    publishedAt: typeof manifest.publishedAt === "string" ? manifest.publishedAt : null,
    manifestKey,
    updatedAt: new Date().toISOString(),
  };
  try {
    await env.AETHERIS_KV.put(channelStateKey(channel), JSON.stringify(state));
  } catch {
    // Publishing already succeeded in R2; a KV audit failure is non-fatal.
  }
  if (!env.IDENTITY_REPOSITORY && !env.AETHERIS_DB) return;
  try {
    await repositoryFor(env).recordUpdateRelease({
      channel,
      version: state.version,
      build: state.build,
      file: state.file,
      sha256: state.sha256,
      size: state.size,
      key_id: state.keyID,
      published_at: state.publishedAt,
      manifest_key: manifestKey,
      updated_at: Date.now(),
    });
  } catch {
    // Same as above: never turn a successful upload into a failed request.
  }
}

export async function putUpdate(request, env, pathname) {
  requireAdmin(request, env);
  const prefix = "/v1/admin/updates/";
  const rest = decodePath(pathname.slice(prefix.length));
  const separator = rest.indexOf("/");
  let channel = null;
  let filename;
  if (separator > 0 && UPDATE_CHANNELS.includes(rest.slice(0, separator))) {
    channel = rest.slice(0, separator);
    filename = safeRelativePath(rest.slice(separator + 1), { admin: true });
  } else {
    filename = safeRelativePath(rest, { admin: true });
  }
  if (!filename) {
    throw new HttpError(400, "invalid_filename", "仅允许 manifest.json 和 Aetheris-*.zip。");
  }
  const key = channel ? `updates/${channel}/${filename}` : `updates/${filename}`;

  const declared = Number(request.headers.get("content-length") || 0);
  if (!Number.isFinite(declared) || declared < 0 || declared > MAX_UPDATE_BODY_BYTES) {
    throw new HttpError(413, "body_too_large", "更新包不得超过 300MB。");
  }
  if (!request.body) throw new HttpError(400, "empty_body", "上传内容不能为空。");

  // Channel manifests are small and must be structurally recorded, so buffer
  // only those. ZIP payloads keep the streaming path.
  const isChannelManifest = channel !== null && filename === "manifest.json";
  let body;
  let manifest = null;
  if (isChannelManifest) {
    if (declared > MAX_MANIFEST_BYTES) {
      throw new HttpError(413, "body_too_large", "更新清单不得超过 1MB。");
    }
    const bytes = new Uint8Array(await request.arrayBuffer());
    if (bytes.byteLength === 0) throw new HttpError(400, "empty_body", "上传内容不能为空。");
    if (bytes.byteLength > MAX_MANIFEST_BYTES) {
      throw new HttpError(413, "body_too_large", "更新清单不得超过 1MB。");
    }
    manifest = parseChannelManifest(bytes);
    body = bytes;
  } else {
    body = await limitStream(request.body, MAX_UPDATE_BODY_BYTES);
  }

  const result = await env.AETHERIS_RELEASES.put(key, body, {
    httpMetadata: {
      contentType: contentType(filename),
      cacheControl: channel ? "public, max-age=60" : cacheControl(key),
    },
  });

  if (manifest) {
    await recordChannelRelease(env, channel, manifest, key);
  }

  return {
    status: 201,
    body: {
      ok: true,
      key,
      channel,
      version: manifest?.version ?? null,
      size: result?.size ?? null,
      etag: result?.httpEtag || result?.etag || null,
    },
  };
}

export function assertGet(request) {
  assertMethod(request, ["GET"]);
}

function assertMethod(request, allowed) {
  if (!allowed.includes(request.method)) {
    throw new HttpError(405, "method_not_allowed", "不支持该请求方法。");
  }
}
