import { DEVICE_AUTH_TIMESTAMP_WINDOW_SECONDS } from "./config.js";
import { HttpError } from "./http.js";
import {
  base64URLToBytes,
  bytesToBase64URL,
  sha256BytesHex,
} from "./security.js";

const VERSION = "AETHERIS-DEVICE-AUTH-V1";

export function normalizeDeviceID(value) {
  if (typeof value !== "string") return null;
  const id = value.trim().toLowerCase();
  if (id.length > 128 || /[\u0000-\u001f\u007f]/.test(id)) return null;
  return id;
}

export function validateDevicePublicKey(value) {
  let key;
  try {
    key = base64URLToBytes(value, 65);
  } catch {
    throw new HttpError(400, "invalid_device_public_key", "设备公钥必须为 base64url 编码的 65 字节 P-256 公钥。");
  }
  if (key[0] !== 4) {
    throw new HttpError(400, "invalid_device_public_key", "设备公钥必须为未压缩 P-256 点。");
  }
  return value;
}

export function validateDeviceMetadata(value, field, max = 120) {
  if (value === undefined || value === null) return "";
  if (typeof value !== "string") {
    throw new HttpError(400, "invalid_device_metadata", "设备名称或平台无效。");
  }
  const normalized = value.trim().normalize("NFKC");
  if (normalized.length > max || /[\u0000-\u001f\u007f]/.test(normalized)) {
    throw new HttpError(400, "invalid_device_metadata", "设备名称或平台过长或包含控制字符。");
  }
  return normalized;
}

export function canonicalDeviceRequest({
  deviceID, method, pathname, timestamp, nonce, bodyHash,
}) {
  return [
    VERSION,
    deviceID,
    method.toUpperCase(),
    pathname,
    "",
    String(timestamp),
    nonce,
    bodyHash,
  ].join("\n");
}

async function importPublicKey(publicKey) {
  const raw = base64URLToBytes(publicKey, 65);
  return crypto.subtle.importKey(
    "raw",
    raw,
    { name: "ECDSA", namedCurve: "P-256" },
    false,
    ["verify"],
  );
}

export async function verifyDeviceSignature({
  request,
  url,
  rawBody,
  device,
  repository,
  now = Date.now(),
  consumeNonce = true,
}) {
  if ([...url.searchParams.keys()].length > 0) {
    throw new HttpError(400, "query_not_allowed", "该接口不接受 query string。");
  }
  const headerDevice = normalizeDeviceID(request.headers.get("x-aetheris-device"));
  const timestampRaw = request.headers.get("x-aetheris-timestamp") || "";
  const nonce = request.headers.get("x-aetheris-nonce") || "";
  const signatureRaw = request.headers.get("x-aetheris-signature") || "";
  if (!headerDevice || headerDevice !== device.id) {
    throw new HttpError(401, "device_signature_invalid", "设备签名无效。");
  }
  if (!/^-?\d{1,12}$/.test(timestampRaw)) {
    throw new HttpError(401, "device_timestamp_invalid", "设备时间戳无效。");
  }
  const timestamp = Number(timestampRaw);
  const nowSeconds = Math.floor(now / 1000);
  if (!Number.isSafeInteger(timestamp) ||
      Math.abs(nowSeconds - timestamp) > DEVICE_AUTH_TIMESTAMP_WINDOW_SECONDS) {
    throw new HttpError(401, "device_timestamp_expired", "设备请求时间戳已过期，请校准时钟。");
  }
  if (!/^[A-Za-z0-9._:-]{16,128}$/.test(nonce)) {
    throw new HttpError(401, "device_nonce_invalid", "设备随机数无效。");
  }

  let signature;
  try {
    signature = base64URLToBytes(signatureRaw, 64);
  } catch {
    throw new HttpError(401, "device_signature_invalid", "设备签名无效。");
  }
  const bodyHash = await sha256BytesHex(rawBody || new Uint8Array());
  const canonical = canonicalDeviceRequest({
    deviceID: device.id,
    method: request.method,
    pathname: url.pathname,
    timestamp,
    nonce,
    bodyHash,
  });
  let valid = false;
  try {
    const key = await importPublicKey(device.public_key);
    valid = await crypto.subtle.verify(
      { name: "ECDSA", hash: "SHA-256" },
      key,
      signature,
      new TextEncoder().encode(canonical),
    );
  } catch {
    valid = false;
  }
  if (!valid) {
    throw new HttpError(401, "device_signature_invalid", "设备签名无效。");
  }

  if (consumeNonce) {
    const accepted = await repository.consumeNonce(
      device.id,
      nonce,
      (timestamp + DEVICE_AUTH_TIMESTAMP_WINDOW_SECONDS) * 1000,
      now,
    );
    if (!accepted) {
      throw new HttpError(401, "device_nonce_replayed", "设备请求随机数已使用。");
    }
  }
  return { timestamp, nonce, canonical };
}

export async function signDeviceRequestForTest({
  privateKey,
  deviceID,
  method,
  pathname,
  rawBody = new Uint8Array(),
  timestamp = Math.floor(Date.now() / 1000),
  nonce = crypto.randomUUID().replaceAll("-", "") + crypto.randomUUID().replaceAll("-", ""),
}) {
  const bodyHash = await sha256BytesHex(rawBody);
  const canonical = canonicalDeviceRequest({
    deviceID, method, pathname, timestamp, nonce, bodyHash,
  });
  const signature = new Uint8Array(await crypto.subtle.sign(
    { name: "ECDSA", hash: "SHA-256" },
    privateKey,
    new TextEncoder().encode(canonical),
  ));
  return {
    headers: {
      "X-Aetheris-Device": deviceID,
      "X-Aetheris-Timestamp": String(timestamp),
      "X-Aetheris-Nonce": nonce,
      "X-Aetheris-Signature": bytesToBase64URL(signature),
    },
    canonical,
  };
}
