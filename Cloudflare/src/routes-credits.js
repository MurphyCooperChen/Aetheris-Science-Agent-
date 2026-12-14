import { MAX_JSON_BODY_BYTES } from "./config.js";
import { HttpError, readJson, requireAdmin, requireBearer } from "./http.js";
import {
  getUserById,
  grantCreditsIdempotent,
  listLedger,
} from "./store.js";
import {
  normalizeEmail,
  validateIdempotencyKey,
} from "./security.js";
import { authenticateAccessOrLegacy } from "./routes-v2-auth.js";

async function creditUser(request, env, config) {
  const context = await authenticateAccessOrLegacy(request, env, config);
  if (context.legacy) return context.user;
  const user = await getUserById(env.AETHERIS_KV, context.account.id);
  if (user?.status === "deleted") {
    throw new HttpError(401, "unauthorized", "账户不可用。");
  }
  return user || {
    id: context.account.id,
    email: context.account.email,
    displayName: context.account.display_name || "",
    credits: 0,
    recentLedger: [],
  };
}

export async function balance(request, env, config) {
  const user = await creditUser(request, env, config);
  return {
    status: 200,
    body: { credits: user.credits, currency: "credits" },
  };
}

export async function ledger(request, env, config) {
  const user = await creditUser(request, env, config);
  const entries = await listLedger(env.AETHERIS_KV, user, 50);
  return { status: 200, body: { entries, ledger: entries } };
}

export async function grant(request, env) {
  requireAdmin(request, env);
  const body = await readJson(request, MAX_JSON_BODY_BYTES);
  const email = normalizeEmail(body.email);
  if (!Number.isSafeInteger(body.amount) || body.amount === 0) {
    throw new HttpError(400, "invalid_amount", "amount 必须是非零整数。");
  }
  if (Math.abs(body.amount) > 1_000_000_000) {
    throw new HttpError(400, "invalid_amount", "单次积分变动过大。");
  }
  if (typeof body.reason !== "string" || !body.reason.trim() || body.reason.length > 200) {
    throw new HttpError(400, "invalid_reason", "reason 需为 1–200 个字符。");
  }
  const reason = body.reason.trim();
  const idempotencyKey = validateIdempotencyKey(body.idempotencyKey);
  const fingerprint = await fingerprintGrant({ email, amount: body.amount, reason });
  const result = await grantCreditsIdempotent(env.AETHERIS_KV, {
    email,
    amount: body.amount,
    reason,
    idempotencyKey,
    fingerprint,
  });
  return { status: result.replayed ? 200 : 201, body: result };
}

async function fingerprintGrant(value) {
  const data = new TextEncoder().encode(JSON.stringify(value));
  const digest = await crypto.subtle.digest("SHA-256", data);
  return [...new Uint8Array(digest)].map((b) => b.toString(16).padStart(2, "0")).join("");
}

export function checkout() {
  throw new HttpError(
    501,
    "payments_not_configured",
    "支付购买尚未开通；当前仅支持管理员发放积分。",
  );
}
