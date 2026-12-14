import { HttpError } from "./http.js";

const encoder = new TextEncoder();
const passwordIterator = 100_000;

export function bytesToBase64(bytes) {
  let binary = "";
  for (const byte of bytes) binary += String.fromCharCode(byte);
  return btoa(binary);
}

export function base64ToBytes(value) {
  const binary = atob(value);
  return Uint8Array.from(binary, (char) => char.charCodeAt(0));
}

export function bytesToBase64URL(bytes) {
  return bytesToBase64(bytes).replaceAll("+", "-").replaceAll("/", "_").replaceAll("=", "");
}

export function base64URLToBytes(value, expectedLength = null) {
  if (typeof value !== "string" || !/^[A-Za-z0-9_-]+$/.test(value) || value.length % 4 === 1) {
    throw new Error("invalid_base64url");
  }
  const padded = value.replaceAll("-", "+").replaceAll("_", "/") +
    "=".repeat((4 - value.length % 4) % 4);
  let bytes;
  try {
    bytes = base64ToBytes(padded);
  } catch {
    throw new Error("invalid_base64url");
  }
  if (expectedLength !== null && bytes.length !== expectedLength) {
    throw new Error("invalid_key_length");
  }
  if (bytesToBase64URL(bytes) !== value) throw new Error("non_canonical_base64url");
  return bytes;
}

function hexDigest(digest) {
  return [...new Uint8Array(digest)].map((byte) => byte.toString(16).padStart(2, "0")).join("");
}

export async function sha256Hex(value) {
  return hexDigest(await crypto.subtle.digest("SHA-256", encoder.encode(value)));
}

export async function sha256BytesHex(value) {
  return hexDigest(await crypto.subtle.digest("SHA-256", value));
}

export function randomToken(bytes = 32, prefix = "") {
  const value = crypto.getRandomValues(new Uint8Array(bytes));
  return `${prefix}${[...value].map((byte) => byte.toString(16).padStart(2, "0")).join("")}`;
}

export async function derivePasswordHash(password, salt, iterations) {
  const key = await crypto.subtle.importKey(
    "raw",
    encoder.encode(password),
    "PBKDF2",
    false,
    ["deriveBits"],
  );
  const bits = await crypto.subtle.deriveBits(
    { name: "PBKDF2", hash: "SHA-256", salt, iterations },
    key,
    256,
  );
  return new Uint8Array(bits);
}

export function passwordPepperKey(config) {
  if (!config?.passwordPepper) return null;
  return crypto.subtle.importKey(
    "raw",
    encoder.encode(config.passwordPepper),
    { name: "HMAC", hash: "SHA-256" },
    false,
    ["sign"],
  );
}

async function pepperHash(passwordHash, pepper) {
  if (!pepper) throw new Error("password_pepper_required");
  const key = await passwordPepperKey({ passwordPepper: pepper });
  const signature = await crypto.subtle.sign("HMAC", key, passwordHash);
  return new Uint8Array(signature);
}

export async function hashPassword(password, iterations, options = {}) {
  const salt = crypto.getRandomValues(new Uint8Array(16));
  const derived = await derivePasswordHash(password, salt, iterations);
  const record = {
    algorithm: "pbkdf2-sha256",
    iterations,
    salt: bytesToBase64(salt),
    hash: bytesToBase64(derived),
    version: 1,
  };
  if (options.pepper !== undefined || options.pepperKeyID !== undefined) {
    if (!options.pepper) throw new HttpError(503, "password_pepper_not_configured", "账户安全配置尚未完成。");
    record.verifier = "hmac-sha256(pepper,pbkdf2-sha256)";
    record.pepperKeyID = options.pepperKeyID || "v1";
    record.hash = bytesToBase64(await pepperHash(derived, options.pepper));
  }
  return record;
}

function constantTimeEqual(actual, expected) {
  let difference = actual.length ^ expected.length;
  for (let i = 0; i < Math.max(actual.length, expected.length); i++) {
    difference |= (actual[i] || 0) ^ (expected[i] || 0);
  }
  return difference === 0 && expected.length > 0;
}

export async function verifyPassword(password, record, iterations, options = {}) {
  const salt = record?.salt
    ? base64ToBytes(record.salt)
    : new Uint8Array(16);
  const expected = record?.hash ? base64ToBytes(record.hash) : new Uint8Array(32);
  const actual = await derivePasswordHash(password, salt, record?.iterations || iterations || passwordIterator);
  if (record?.verifier === "hmac-sha256(pepper,pbkdf2-sha256)") {
    if (!options.pepper || record.pepperKeyID !== options.pepperKeyID) return false;
    return constantTimeEqual(await pepperHash(actual, options.pepper), expected);
  }
  return constantTimeEqual(actual, expected);
}

export function passwordNeedsUpgrade(record) {
  return record?.verifier !== "hmac-sha256(pepper,pbkdf2-sha256)" ||
    record?.algorithm !== "pbkdf2-sha256";
}

async function derivedMetadataKey(pepper, context) {
  const base = await crypto.subtle.importKey(
    "raw", encoder.encode(pepper), { name: "HMAC", hash: "SHA-256" }, false, ["sign"],
  );
  const derived = await crypto.subtle.sign(
    "HMAC", base, encoder.encode(`aetheris:metadata-key-derivation:v1\0${context}`),
  );
  return crypto.subtle.importKey(
    "raw", derived, { name: "HMAC", hash: "SHA-256" }, false, ["sign"],
  );
}

async function keyedMetadataHex(value, config, context) {
  if (!config?.fingerprintPepper) {
    throw new HttpError(503, "fingerprint_pepper_not_configured", "请求指纹安全配置尚未完成。");
  }
  const key = await derivedMetadataKey(config.fingerprintPepper, context);
  const digest = await crypto.subtle.sign(
    "HMAC", key, encoder.encode(typeof value === "string" ? value : JSON.stringify(value)),
  );
  return hexDigest(digest);
}

export async function fingerprintPayload(payload, config) {
  return keyedMetadataHex(payload, config, "request-fingerprint");
}

export async function fingerprintIP(ip, config) {
  return keyedMetadataHex(ip, config, "ip-address");
}

export function normalizeEmail(value) {
  if (typeof value !== "string") {
    throw new HttpError(400, "invalid_email", "请输入有效邮箱。");
  }
  const email = value.trim().normalize("NFKC").toLowerCase();
  if (email.length > 254 || email.length < 3 || /\s/.test(email)) {
    throw new HttpError(400, "invalid_email", "请输入有效邮箱。");
  }
  const parts = email.split("@");
  if (parts.length !== 2 || !parts[0] || parts[0].length > 64) {
    throw new HttpError(400, "invalid_email", "请输入有效邮箱。");
  }
  const domain = parts[1];
  if (domain.length > 253 || !domain.includes(".")) {
    throw new HttpError(400, "invalid_email", "请输入有效邮箱。");
  }
  const labels = domain.split(".");
  if (labels.some((label) => !/^[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?$/.test(label))) {
    throw new HttpError(400, "invalid_email", "请输入有效邮箱。");
  }
  return email;
}

export function passwordCharacterLength(value) {
  return [...value].length;
}

export function validatePassword(value, { legacy = false } = {}) {
  const minimum = legacy ? 10 : 15;
  if (typeof value !== "string" || passwordCharacterLength(value) < minimum ||
      passwordCharacterLength(value) > 1024) {
    throw new HttpError(400, "invalid_password", `密码长度必须为 ${minimum}–1024 个字符。`);
  }
  return value;
}

export function validateLegacyLoginPassword(value) {
  if (typeof value !== "string" || passwordCharacterLength(value) < 1 ||
      passwordCharacterLength(value) > 1024) {
    throw new HttpError(401, "invalid_credentials", "邮箱或密码错误。");
  }
  return value;
}

export function validateDisplayName(value) {
  if (value === undefined || value === null) return "";
  if (typeof value !== "string") {
    throw new HttpError(400, "invalid_display_name", "显示名称无效。");
  }
  const displayName = value.trim().normalize("NFKC");
  if (displayName.length > 80) {
    throw new HttpError(400, "invalid_display_name", "显示名称最多 80 个字符。");
  }
  return displayName;
}

export function validateIdempotencyKey(value, field = "idempotencyKey") {
  if (typeof value !== "string") {
    throw new HttpError(400, "invalid_idempotency_key", `${field} 无效。`);
  }
  const key = value.trim();
  if (key.length < 1 || key.length > 128 || !/^[A-Za-z0-9._:-]+$/.test(key)) {
    throw new HttpError(400, "invalid_idempotency_key", `${field} 需为 1–128 位字母、数字或 ._:-。`);
  }
  return key;
}

export function publicUser(user) {
  return {
    id: user.id,
    email: user.email,
    displayName: user.displayName || "",
    credits: user.credits,
    createdAt: user.createdAt,
  };
}
