import { MAX_RELAY_BODY_BYTES } from "./config.js";
import { HttpError, readBody, readJson, requireAdmin, requireBearer } from "./http.js";
import {
  appendLedger,
  authenticateSession,
  getRequestCharge,
  getUserById,
  saveRequestCharge,
  updateUser,
} from "./store.js";
import { fingerprintPayload, validateIdempotencyKey } from "./security.js";
import { resolveUpstream, validateReasoningPayload } from "./models.js";
import { authenticateAccessOrLegacy } from "./routes-v2-auth.js";
import { checkIdentityRateLimit } from "./rate-limit.js";

const MAX_UPSTREAM_RESPONSE_BYTES = 16 * 1024 * 1024;

function requestIdFrom(request, payload) {
  const header = request.headers.get("idempotency-key") || request.headers.get("x-request-id");
  const candidate = header || payload.requestId;
  if (candidate !== undefined) return validateIdempotencyKey(candidate, "requestId");
  return `relay_${crypto.randomUUID().replaceAll("-", "")}`;
}

function validatePayload(body) {
  if (typeof body.model !== "string" || !body.model.trim() || body.model.length > 160 ||
      /[\u0000-\u001f\u007f]/.test(body.model)) {
    throw new HttpError(400, "invalid_model", "model 长度必须为 1–160 个可见字符。");
  }
  body.model = body.model.trim();
  if (!Array.isArray(body.messages) || body.messages.length === 0 || body.messages.length > 512) {
    throw new HttpError(400, "invalid_messages", "messages 必须包含 1–512 条消息。");
  }
  if (body.stream !== undefined && typeof body.stream !== "boolean") {
    throw new HttpError(400, "invalid_stream", "stream 必须是布尔值。");
  }
  return body;
}

async function callUpstream(upstream, payload) {
  const { url, apiKey } = upstream;
  let response;
  try {
    response = await fetch(url, {
      method: "POST",
      headers: {
        "Authorization": `Bearer ${apiKey}`,
        "Content-Type": "application/json",
        "Accept": payload.stream ? "text/event-stream" : "application/json",
      },
      body: JSON.stringify(payload),
      redirect: "manual",
    });
  } catch {
    throw new HttpError(502, "upstream_unavailable", "模型服务暂时不可用，请稍后重试。");
  }
  if (!response.ok) {
    // Deliberately discard the upstream body and headers: provider errors can
    // contain request details, credentials or internal endpoint information.
    await response.body?.cancel().catch(() => {});
    throw new HttpError(502, "upstream_rejected", "模型服务未能完成请求，请稍后重试。", {
      upstreamStatus: response.status,
    });
  }
  return response;
}

function validTokenCount(value) {
  return Number.isSafeInteger(value) && value >= 0;
}

function safeCreditCost(cost) {
  return Number.isSafeInteger(cost) && cost >= 0 ? cost : null;
}

function legacyTotalCost(total, config) {
  if (total === 0) return 0;
  return safeCreditCost(Math.max(1, Math.ceil(total / 1000) * config.creditsPer1k));
}

function calculateUsageCost(usage, config, model) {
  const unitPrices = config.modelPricing[model] || null;
  const explicitlyFree = unitPrices &&
    unitPrices.inputCNYPerMillion === 0 && unitPrices.outputCNYPerMillion === 0;
  if (!usage || typeof usage !== "object" || Array.isArray(usage)) {
    if (!explicitlyFree) return null;
    return {
      cost: 0,
      source: "model-itemized",
      estimated: false,
      inputTokens: null,
      outputTokens: null,
      totalTokens: null,
      unitPrices: { ...unitPrices },
    };
  }

  const validPrompt = validTokenCount(usage.prompt_tokens);
  const validCompletion = validTokenCount(usage.completion_tokens);
  const validTotal = validTokenCount(usage.total_tokens);
  if (!validPrompt && !validCompletion && !validTotal && !explicitlyFree) return null;

  const prompt = validPrompt ? usage.prompt_tokens : 0;
  const completion = validCompletion ? usage.completion_tokens : 0;
  if (explicitlyFree) {
    return {
      cost: 0,
      source: "model-itemized",
      estimated: false,
      inputTokens: validPrompt ? prompt : null,
      outputTokens: validCompletion ? completion : null,
      totalTokens: validTotal ? usage.total_tokens : null,
      unitPrices: { ...unitPrices },
    };
  }
  if (!validPrompt && !validCompletion && !validTotal) return null;

  const total = validTotal ? usage.total_tokens : prompt + completion;
  if (!Number.isSafeInteger(total) || total < 0) return null;

  if (unitPrices && !(validPrompt && validCompletion) && !validTotal) {
    // Do not invent a total from a partially reported split for a priced
    // model. Without a reliable legacy total, settlement uses the reserve.
    return null;
  }
  if (unitPrices && validPrompt && validCompletion) {
    const rawCost = (
      prompt / 1_000_000 * unitPrices.inputCNYPerMillion +
      completion / 1_000_000 * unitPrices.outputCNYPerMillion
    ) * config.priceMultiplier * config.creditsPerCny;
    const hasPositiveCost = (prompt > 0 && unitPrices.inputCNYPerMillion > 0) ||
      (completion > 0 && unitPrices.outputCNYPerMillion > 0);
    if (!Number.isFinite(rawCost)) return null;
    // A tiny positive unit price can underflow the floating-point product;
    // it still has a positive non-zero cost and therefore owes the minimum 1.
    const cost = safeCreditCost(hasPositiveCost ? Math.max(1, Math.ceil(rawCost)) : 0);
    if (cost === null) return null;
    return {
      cost,
      source: "model-itemized",
      estimated: false,
      inputTokens: prompt,
      outputTokens: completion,
      totalTokens: validTotal ? usage.total_tokens : (
        Number.isSafeInteger(prompt + completion) ? prompt + completion : null
      ),
      unitPrices: { ...unitPrices },
    };
  }

  const legacyCost = legacyTotalCost(total, config);
  if (legacyCost === null) return null;
  return {
    cost: legacyCost,
    source: "legacy-total",
    // For a priced model, total-only usage cannot support exact input/output
    // pricing. The legacy fallback is intentional and explicitly estimated.
    estimated: Boolean(unitPrices),
    inputTokens: validPrompt ? prompt : null,
    outputTokens: validCompletion ? completion : null,
    totalTokens: total,
    unitPrices: unitPrices ? { ...unitPrices } : null,
  };
}

function billingAudit(config, model, calculated, actualCost, estimated, usage = null) {
  const configuredPrices = config.modelPricing[model] || null;
  return {
    model,
    pricingVersion: config.pricingVersion,
    pricingSource: calculated?.source || "reserve-estimate",
    inputTokens: calculated?.inputTokens ??
      (validTokenCount(usage?.prompt_tokens) ? usage.prompt_tokens : null),
    outputTokens: calculated?.outputTokens ??
      (validTokenCount(usage?.completion_tokens) ? usage.completion_tokens : null),
    totalTokens: calculated?.totalTokens ??
      (validTokenCount(usage?.total_tokens) ? usage.total_tokens : null),
    actualCost,
    priceMultiplier: config.priceMultiplier,
    creditsPerCny: config.creditsPerCny,
    creditsPer1k: config.creditsPer1k,
    unitPrices: calculated?.unitPrices || (configuredPrices ? { ...configuredPrices } : null),
    estimated,
  };
}

function settlementReason(model, calculated, actualCost, estimated) {
  if (!calculated) {
    return `模型调用预估结算：${model}，usage 缺失、不完整或费用超出安全范围，按预扣 ${actualCost} 积分`;
  }
  if (calculated.source === "model-itemized") {
    return `模型调用分项结算：${model}，输入 ${calculated.inputTokens} / 输出 ${calculated.outputTokens} tokens，${actualCost} 积分`;
  }
  return `模型调用 total 回退结算：${model}，total ${calculated.totalTokens} tokens，${actualCost} 积分${estimated ? "（估算分项）" : ""}`;
}

async function changeBalance(kv, userId, delta, entry) {
  const user = await getUserById(kv, userId);
  if (!user) throw new HttpError(401, "unauthorized", "账户不可用。");
  if (!Number.isSafeInteger(user.credits + delta)) {
    throw new HttpError(409, "balance_overflow", "积分余额超出安全范围。");
  }
  user.credits += delta;
  let ledgerEntry = null;
  if (entry) ledgerEntry = await appendLedger(kv, user, entry);
  await updateUser(kv, user);
  return { user, ledgerEntry };
}

async function refundReservation(kv, userId, charge, reason) {
  if (!charge.reserved || charge.refunded) return;
  const refund = await changeBalance(kv, userId, charge.reserved, {
    amount: charge.reserved,
    type: "relay_refund",
    reason: `${reason}：${charge.model || "unknown-model"}`,
    requestId: charge.requestId,
  });
  charge.refunded = true;
  charge.status = "failed";
  charge.refundLedgerId = refund.ledgerEntry?.id || null;
  await saveRequestCharge(kv, userId, charge.requestId, charge);
}

async function settle(kv, userId, charge, config, model, usage, forceEstimated = false) {
  if (charge.settled) return;
  const usageCalculation = calculateUsageCost(usage, config, model);
  const configuredPrices = config.modelPricing[model] || null;
  const explicitZeroPrice = configuredPrices &&
    configuredPrices.inputCNYPerMillion === 0 && configuredPrices.outputCNYPerMillion === 0;
  const calculated = usageCalculation && (!forceEstimated || explicitZeroPrice)
    ? usageCalculation
    : null;
  const actualCost = calculated === null ? charge.reserved : calculated.cost;
  const estimated = calculated ? calculated.estimated : true;
  const reason = settlementReason(model, calculated, actualCost, estimated);
  const billing = billingAudit(config, model, calculated, actualCost, estimated, usage);
  const adjustment = charge.reserved - actualCost;
  // Always append a settlement audit entry, including amount=0 when the
  // reserve exactly matches actual cost. This changes no balance twice.
  const changed = await changeBalance(kv, userId, adjustment, {
    amount: adjustment,
    type: "relay_settlement",
    reason,
    requestId: charge.requestId,
    estimated,
    billing,
  });
  const balance = changed.user.credits;
  charge.settlementLedgerId = changed.ledgerEntry?.id || null;
  charge.settled = true;
  charge.status = "complete";
  charge.actualCost = actualCost;
  charge.balance = balance;
  charge.estimated = estimated;
  charge.settlementReason = reason;
  charge.completedAt = new Date().toISOString();
  Object.assign(charge, billing);
  if (usage && typeof usage === "object") charge.usage = usage;
  await saveRequestCharge(kv, userId, charge.requestId, charge);
}

function responseHeaders(origin, requestId, extra = {}) {
  return {
    "X-Content-Type-Options": "nosniff",
    "X-Frame-Options": "DENY",
    "Referrer-Policy": "no-referrer",
    "Cache-Control": "no-store",
    ...(origin ? { "Access-Control-Allow-Origin": origin, "Vary": "Origin" } : {}),
    ...(requestId ? { "X-Request-Id": requestId } : {}),
    ...extra,
  };
}

function scanSseForUsage(state, chunk) {
  state.pending += state.decoder.decode(chunk, { stream: true });
  const lines = state.pending.split("\n");
  state.pending = lines.pop() || "";
  for (const line of lines) {
    const trimmed = line.trim();
    if (!trimmed.startsWith("data:")) continue;
    const data = trimmed.slice(5).trim();
    if (!data || data === "[DONE]") continue;
    try {
      const event = JSON.parse(data);
      if (event && event.usage && typeof event.usage === "object") state.usage = event.usage;
    } catch {
      // Partial/non-JSON event: the next complete line is still independent.
    }
  }
  // A single malformed/huge event must not grow memory without bound.
  if (state.pending.length > 128 * 1024) state.pending = state.pending.slice(-64 * 1024);
}

function monitoredStream(body, onSettled) {
  const reader = body.getReader();
  const state = { decoder: new TextDecoder(), pending: "", usage: null, finished: false };
  const finish = async (estimated) => {
    if (state.finished) return;
    state.finished = true;
    try {
      await onSettled(state.usage, estimated || !state.usage);
    } catch {
      // The model response has already been produced. Billing state remains
      // resumable from the request record rather than breaking the stream.
    }
  };

  return new ReadableStream({
    async pull(controller) {
      try {
        const { done, value } = await reader.read();
        if (done) {
          if (state.pending.trim()) scanSseForUsage(state, new TextEncoder().encode("\n"));
          controller.close();
          await finish(!state.usage);
          return;
        }
        controller.enqueue(value);
        scanSseForUsage(state, value);
      } catch (error) {
        controller.error(error);
        await finish(true);
      }
    },
    async cancel(reason) {
      await reader.cancel(reason).catch(() => {});
      await finish(true);
    },
  });
}

async function forwardWithoutBilling(request, env, config, origin, requestId = null, mode = "trial-free") {
  const body = await readJson(request, MAX_RELAY_BODY_BYTES);
  const payload = validatePayload(body);
  validateReasoningPayload(payload);
  const upstreamConfig = resolveUpstream(payload.model, env, config);
  delete payload.requestId;
  const upstream = await callUpstream(upstreamConfig, payload);
  const headers = responseHeaders(origin, requestId, {
    "Content-Type": upstream.headers.get("content-type") ||
      (payload.stream ? "text/event-stream" : "application/json; charset=utf-8"),
    ...(payload.stream ? { "X-Accel-Buffering": "no" } : {}),
    "X-Aetheris-Billing": mode,
  });
  return new Response(upstream.body, { status: upstream.status, headers });
}

async function forwardOpenAdmin(request, env, config, origin) {
  requireAdmin(request, env);
  return forwardWithoutBilling(request, env, config, origin);
}

export async function relayChat(request, env, config, origin, ctx) {
  if (config.mode === "open") {
    return forwardOpenAdmin(request, env, config, origin);
  }
  if (config.mode === "trial") {
    if (!config.allowAnonymousTrial) {
      throw new HttpError(403, "anonymous_trial_disabled", "匿名试用未开启。");
    }
    // Explicit opt-in only: no login, balance, reservation or ledger writes.
    return forwardWithoutBilling(request, env, config, origin);
  }

  const auth = await authenticateAccessOrLegacy(request, env, config);
  checkIdentityRateLimit("relay", {
    accountId: auth.account.id,
    deviceId: auth.legacy ? null : auth.device.id,
  });
  if (config.mode === "beta") {
    // Beta is deliberately free and has no KV charge/idempotency records.
    // Authentication above queries D1 for at_ tokens on every request.
    return forwardWithoutBilling(request, env, config, origin, null, "beta-free");
  }

  let authenticatedUser;
  if (auth.legacy) {
    authenticatedUser = auth.user;
  } else {
    authenticatedUser = await getUserById(env.AETHERIS_KV, auth.account.id);
    if (!authenticatedUser || authenticatedUser.status === "deleted") {
      throw new HttpError(401, "unauthorized", "账户不可用。");
    }
  }
  if (!authenticatedUser.credits || authenticatedUser.credits <= 0) {
    throw new HttpError(402, "insufficient_credits", "积分余额不足，请先充值或联系管理员。");
  }
  const body = await readJson(request, MAX_RELAY_BODY_BYTES);
  const payload = validatePayload(body);
  validateReasoningPayload(payload);
  const upstreamConfig = resolveUpstream(payload.model, env, config);
  const requestId = requestIdFrom(request, payload);
  delete payload.requestId;
  const fingerprint = await fingerprintPayload(payload, config);
  const kv = env.AETHERIS_KV;
  const prior = await getRequestCharge(kv, authenticatedUser.id, requestId);
  if (prior && prior.fingerprint !== fingerprint) {
    throw new HttpError(409, "idempotency_conflict", "同一 request id 不能用于不同请求。");
  }
  if (prior && prior.status !== "failed") {
    throw new HttpError(409, "duplicate_request", "该 request id 已处理或正在处理，不会重复计费。");
  }

  const reserved = Math.min(config.relayReserve, authenticatedUser.credits);
  const charge = {
    ...(prior || {}),
    requestId,
    userId: authenticatedUser.id,
    fingerprint,
    model: payload.model,
    pricingVersion: config.pricingVersion,
    priceMultiplier: config.priceMultiplier,
    creditsPerCny: config.creditsPerCny,
    status: "processing",
    reserved,
    reservedAt: new Date().toISOString(),
    refunded: false,
    settled: false,
  };
  for (const field of [
    "actualCost", "balance", "estimated", "usage", "inputTokens", "outputTokens",
    "totalTokens", "pricingSource", "unitPrices", "settlementLedgerId",
    "reservationLedgerId", "refundLedgerId", "completedAt", "settlementReason",
  ]) {
    delete charge[field];
  }
  await saveRequestCharge(kv, authenticatedUser.id, requestId, charge);
  const reservation = await changeBalance(kv, authenticatedUser.id, -reserved, {
    amount: -reserved,
    type: "relay_reserve",
    reason: `模型调用预扣：${payload.model}`,
    requestId,
    estimated: true,
    billing: {
      model: payload.model,
      pricingVersion: config.pricingVersion,
      priceMultiplier: config.priceMultiplier,
      creditsPerCny: config.creditsPerCny,
      creditsPer1k: config.creditsPer1k,
      reserved,
    },
  });
  charge.reservationLedgerId = reservation.ledgerEntry?.id;
  await saveRequestCharge(kv, authenticatedUser.id, requestId, charge);

  let upstream;
  try {
    upstream = await callUpstream(upstreamConfig, payload);
  } catch (error) {
    await refundReservation(kv, authenticatedUser.id, charge, "模型调用失败，退回预扣积分");
    throw error;
  }

  if (payload.stream) {
    const stream = monitoredStream(upstream.body, async (usage, estimated) => {
      const promise = settle(kv, authenticatedUser.id, charge, config, payload.model, usage, estimated);
      if (ctx?.waitUntil) ctx.waitUntil(promise);
      await promise;
    });
    return new Response(stream, {
      status: upstream.status,
      headers: responseHeaders(origin, requestId, {
        "Content-Type": upstream.headers.get("content-type") || "text/event-stream; charset=utf-8",
        "X-Accel-Buffering": "no",
      }),
    });
  }

  let text;
  try {
    // Reuse the bounded read without forwarding provider response headers.
    text = await readBody(upstream, MAX_UPSTREAM_RESPONSE_BYTES);
  } catch {
    await refundReservation(kv, authenticatedUser.id, charge, "模型响应无效，退回预扣积分");
    throw new HttpError(502, "upstream_invalid_response", "模型服务返回了无法读取的响应。");
  }

  let usage = null;
  try {
    const parsed = JSON.parse(text);
    usage = parsed?.usage || null;
  } catch {
    usage = null;
  }
  await settle(kv, authenticatedUser.id, charge, config, payload.model, usage, !usage);
  return new Response(text, {
    status: upstream.status,
    headers: responseHeaders(origin, requestId, {
      "Content-Type": "application/json; charset=utf-8",
    }),
  });
}
