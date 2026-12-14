import { HttpError } from "./http.js";
import { randomToken, sha256Hex } from "./security.js";

const EMAIL_PREFIX = "email:";
const USER_PREFIX = "user:";
const SESSION_PREFIX = "session:";
const IDEMPOTENCY_PREFIX = "idem:";
const REQUEST_PREFIX = "request:";

function nowISO(now = Date.now()) {
  return new Date(now).toISOString();
}

async function getJSON(kv, key) {
  const value = await kv.get(key, "json");
  return value === null ? null : value;
}

async function putJSON(kv, key, value, options = {}) {
  await kv.put(key, JSON.stringify(value), options);
}

export async function findUserByEmail(kv, email) {
  const userId = await kv.get(`${EMAIL_PREFIX}${email}`);
  if (!userId) return null;
  return getJSON(kv, `${USER_PREFIX}${userId}`);
}

export async function getUserById(kv, userId) {
  return getJSON(kv, `${USER_PREFIX}${userId}`);
}

export async function createUser(kv, {
  id = crypto.randomUUID(),
  email,
  displayName,
  passwordRecord,
  signupCredits,
  now = Date.now(),
}) {
  const emailKey = `${EMAIL_PREFIX}${email}`;
  if (await kv.get(emailKey)) {
    throw new HttpError(409, "email_exists", "该邮箱已注册。");
  }
  const user = {
    id,
    email,
    displayName,
    password: passwordRecord,
    credits: signupCredits,
    createdAt: nowISO(now),
    updatedAt: nowISO(now),
    ledgerSequence: 0,
    recentLedger: [],
  };
  // Write the user before the email index: a failed index write leaves an
  // orphan user record but does not permanently block that email address.
  await putJSON(kv, `${USER_PREFIX}${id}`, user);
  await kv.put(emailKey, id);
  return user;
}

export async function updateUser(kv, user) {
  user.updatedAt = nowISO();
  await putJSON(kv, `${USER_PREFIX}${user.id}`, user);
}

export async function createSession(kv, userId, now = Date.now()) {
  const token = randomToken(32);
  const tokenHash = await sha256Hex(token);
  const createdAt = nowISO(now);
  const expiresAt = new Date(now + 30 * 24 * 60 * 60 * 1000).toISOString();
  await putJSON(kv, `${SESSION_PREFIX}${tokenHash}`, {
    userId,
    createdAt,
    expiresAt,
  }, { expirationTtl: 30 * 24 * 60 * 60 });
  return { token, expiresAt };
}

export async function authenticateSession(kv, token) {
  const tokenHash = await sha256Hex(token);
  const session = await getJSON(kv, `${SESSION_PREFIX}${tokenHash}`);
  if (!session) throw new HttpError(401, "unauthorized", "登录已失效，请重新登录。");
  if (Date.parse(session.expiresAt) <= Date.now()) {
    await kv.delete(`${SESSION_PREFIX}${tokenHash}`);
    throw new HttpError(401, "session_expired", "登录已过期，请重新登录。");
  }
  const user = await getUserById(kv, session.userId);
  if (!user) throw new HttpError(401, "unauthorized", "账户不可用。");
  return { user, session, tokenHash };
}

export async function deleteSession(kv, token) {
  const tokenHash = await sha256Hex(token);
  await kv.delete(`${SESSION_PREFIX}${tokenHash}`);
}

export async function appendLedger(kv, user, entry) {
  const sequence = (user.ledgerSequence || 0) + 1;
  user.ledgerSequence = sequence;
  const ledgerEntry = {
    id: crypto.randomUUID(),
    sequence,
    userId: user.id,
    amount: entry.amount,
    balanceAfter: user.credits,
    type: entry.type,
    reason: entry.reason,
    requestId: entry.requestId || null,
    estimated: Boolean(entry.estimated),
    ...(entry.billing ? { billing: entry.billing } : {}),
    createdAt: nowISO(),
  };
  await putJSON(kv, `ledger:${user.id}:${String(sequence).padStart(12, "0")}`, ledgerEntry);
  user.recentLedger = [ledgerEntry, ...(user.recentLedger || [])].slice(0, 50);
  return ledgerEntry;
}

function publicLedgerEntry(entry) {
  return {
    id: entry.id,
    amount: entry.amount,
    balanceAfter: entry.balanceAfter,
    type: entry.type,
    reason: entry.reason,
    requestId: entry.requestId,
    estimated: entry.estimated,
    ...(entry.billing ? { billing: entry.billing } : {}),
    createdAt: entry.createdAt,
  };
}

export async function listLedger(kv, user, limit = 50) {
  if (Array.isArray(user.recentLedger)) {
    return user.recentLedger.slice(0, limit).map(publicLedgerEntry);
  }
  // Compatibility for accounts created before the bounded recent index.
  const prefix = `ledger:${user.id}:`;
  const listed = await kv.list({ prefix, limit: 1000 });
  const keys = listed.keys.map((item) => item.name).sort().reverse().slice(0, limit);
  const entries = await Promise.all(keys.map((key) => getJSON(kv, key)));
  return entries.filter(Boolean).map(publicLedgerEntry);
}

export async function grantCreditsIdempotent(kv, { email, amount, reason, idempotencyKey, fingerprint }) {
  const idemKey = `${IDEMPOTENCY_PREFIX}grant:${idempotencyKey}`;
  const existing = await getJSON(kv, idemKey);
  if (existing) {
    if (existing.fingerprint !== fingerprint) {
      throw new HttpError(409, "idempotency_conflict", "同一幂等键不能用于不同的授予请求。");
    }
    if (existing.state !== "complete" || !existing.result) {
      throw new HttpError(409, "idempotency_in_progress", "该幂等请求正在处理，请稍后重试。");
    }
    return { ...existing.result, replayed: true };
  }

  const user = await findUserByEmail(kv, email);
  if (!user) throw new HttpError(404, "user_not_found", "用户不存在。");
  if (!Number.isSafeInteger(user.credits + amount)) {
    throw new HttpError(400, "invalid_amount", "积分余额超出安全范围。");
  }

  // KV has no cross-key transaction or compare-and-swap. The completed
  // idempotency record makes ordinary retries safe; truly concurrent grants
  // across isolates require a transactional Durable Object.
  const reservation = { fingerprint, state: "processing", createdAt: nowISO() };
  await putJSON(kv, idemKey, reservation, { expirationTtl: 30 * 24 * 60 * 60 });

  user.credits += amount;
  const entry = await appendLedger(kv, user, {
    amount,
    reason,
    type: "admin_grant",
  });
  await updateUser(kv, user);
  const result = {
    granted: amount,
    balance: user.credits,
    credits: user.credits,
    ledgerEntry: entry,
    replayed: false,
  };
  await putJSON(kv, idemKey, {
    fingerprint,
    state: "complete",
    result,
    createdAt: reservation.createdAt,
  }, { expirationTtl: 30 * 24 * 60 * 60 });
  return result;
}

export async function getRequestCharge(kv, userId, requestId) {
  return getJSON(kv, `${REQUEST_PREFIX}${userId}:${requestId}`);
}

export async function saveRequestCharge(kv, userId, requestId, charge) {
  await putJSON(kv, `${REQUEST_PREFIX}${userId}:${requestId}`, charge, {
    expirationTtl: 7 * 24 * 60 * 60,
  });
}
