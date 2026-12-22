import { HttpError } from "./http.js";
import { upstreamChatCompletionsUrl } from "./config.js";

// Only public, non-secret model metadata belongs here. Provider credentials
// are read from Worker/Pages secrets at request time.
export const MODEL_CATALOG = Object.freeze([
  {
    id: "mimo-v2.6-flash",
    displayName: "MiMo V2.6 Flash",
    provider: "mimo",
    reasoning: "none",
    reasoningLevels: [],
    contextLabel: "快速研究与日常任务",
  },
  {
    id: "mimo-v2.6-pro",
    displayName: "MiMo V2.6 Pro",
    provider: "mimo",
    reasoning: "none",
    reasoningLevels: [],
    contextLabel: "复杂推理、长程 Agent 与科研任务",
  },
  {
    id: "deepseek-flash",
    displayName: "DeepSeek Flash",
    provider: "deepseek",
    reasoning: "deepseek",
    reasoningLevels: ["off", "high", "max"],
    contextLabel: "快速响应，支持思考模式",
  },
  {
    id: "deepseek-v4-pro",
    displayName: "DeepSeek V4 Pro",
    provider: "deepseek",
    reasoning: "deepseek",
    reasoningLevels: ["off", "high", "max"],
    contextLabel: "复杂推理与 Agent 任务",
  },
]);

const PROVIDER_CONFIG = Object.freeze({
  mimo: {
    baseUrlEnv: "UPSTREAM_BASE_URL",
    apiKeyEnv: "UPSTREAM_API_KEY",
  },
  deepseek: {
    baseUrlEnv: "DEEPSEEK_BASE_URL",
    apiKeyEnv: "DEEPSEEK_API_KEY",
    defaultBaseUrl: "https://api.deepseek.com/v1",
  },
});

export function modelEntry(model) {
  return MODEL_CATALOG.find((entry) => entry.id === model) || null;
}

export function isModelAllowed(model, config) {
  return !config.allowedModels.length || config.allowedModels.includes(model);
}

export function resolveUpstream(model, env, config) {
  if (!isModelAllowed(model, config)) {
    throw new HttpError(403, "model_not_allowed", "该模型不在允许列表中。");
  }
  const entry = modelEntry(model);
  // Preserve compatibility for custom/test models through the original
  // single-upstream configuration.
  const provider = entry?.provider || "mimo";
  const providerConfig = PROVIDER_CONFIG[provider] || PROVIDER_CONFIG.mimo;
  const baseURL = env[providerConfig.baseUrlEnv] || providerConfig.defaultBaseUrl || "";
  const apiKey = env[providerConfig.apiKeyEnv] || "";
  if (!baseURL || !apiKey) {
    throw new HttpError(503, "relay_not_configured", "该模型通道尚未配置。");
  }
  try {
    return {
      url: upstreamChatCompletionsUrl(baseURL),
      apiKey,
      entry,
    };
  } catch {
    throw new HttpError(503, "relay_not_configured", "模型中转地址配置无效。");
  }
}

export function publicModelCatalog(env, config) {
  const data = MODEL_CATALOG
    .filter((entry) => isModelAllowed(entry.id, config))
    .filter((entry) => {
      const provider = PROVIDER_CONFIG[entry.provider];
      return Boolean(env[provider.apiKeyEnv]);
    })
    .map((entry) => ({
      id: entry.id,
      object: "model",
      display_name: entry.displayName,
      provider: entry.provider,
      reasoning: entry.reasoning,
      reasoning_levels: entry.reasoningLevels,
      context_label: entry.contextLabel,
    }));
  return { object: "list", data };
}

export function validateReasoningPayload(payload) {
  const entry = modelEntry(payload.model);
  const hasThinking = Object.prototype.hasOwnProperty.call(payload, "thinking");
  const hasEffort = Object.prototype.hasOwnProperty.call(payload, "reasoning_effort");
  if (!entry || entry.reasoning !== "deepseek") {
    return;
  }
  if (hasThinking) {
    if (!payload.thinking || typeof payload.thinking !== "object" || Array.isArray(payload.thinking) ||
        !["enabled", "disabled"].includes(payload.thinking.type)) {
      throw new HttpError(400, "invalid_thinking", "thinking.type 必须为 enabled 或 disabled。");
    }
  }
  if (hasEffort && !["high", "max"].includes(payload.reasoning_effort)) {
    throw new HttpError(400, "invalid_reasoning_effort", "当前模型仅支持 high 或 max 思考强度。");
  }
}
