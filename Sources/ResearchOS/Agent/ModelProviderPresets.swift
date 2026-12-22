import Foundation

/// A service preset owns only transport protocol and endpoint defaults.
/// Model IDs intentionally have no provider-specific default: users enter the
/// identifier shown in their own console, and fetching a list never replaces
/// an ID they have already typed.
enum ModelServicePreset: String, CaseIterable, Identifiable {
    case aetherisCloud
    case mimoOpenAI
    case mimoAnthropic
    case deepSeekOpenAI
    case deepSeekAnthropic
    case qwenOpenAI
    case qwenAnthropic
    case volcengineArk
    case customOpenAI
    case customAnthropic

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .aetherisCloud: "Aetheris 云端 · 内测免费"
        case .mimoOpenAI: "MiMo · OpenAI 兼容"
        case .mimoAnthropic: "MiMo · Anthropic"
        case .deepSeekOpenAI: "DeepSeek · OpenAI 兼容"
        case .deepSeekAnthropic: "DeepSeek · Anthropic"
        case .qwenOpenAI: "通义千问 / 百炼 · OpenAI 兼容"
        case .qwenAnthropic: "通义千问 / 百炼 · Anthropic"
        case .volcengineArk: "火山方舟 · OpenAI 兼容"
        case .customOpenAI: "自定义 · OpenAI 兼容"
        case .customAnthropic: "自定义 · Anthropic"
        }
    }

    var provider: ModelProvider {
        switch self {
        case .aetherisCloud: .aetherisCloud
        case .mimoOpenAI, .deepSeekOpenAI, .qwenOpenAI, .volcengineArk, .customOpenAI:
            .openAICompatible
        case .mimoAnthropic, .deepSeekAnthropic, .qwenAnthropic, .customAnthropic:
            .anthropic
        }
    }

    var defaultBaseURL: String? {
        switch self {
        case .aetherisCloud: ModelProvider.aetherisCloud.defaultBaseURL
        case .mimoOpenAI: "https://api.xiaomimimo.com/v1"
        case .mimoAnthropic: "https://api.xiaomimimo.com/anthropic"
        case .deepSeekOpenAI: "https://api.deepseek.com"
        case .deepSeekAnthropic: "https://api.deepseek.com/anthropic"
        case .qwenOpenAI: "https://dashscope.aliyuncs.com/compatible-mode/v1"
        case .qwenAnthropic: "https://dashscope.aliyuncs.com/apps/anthropic"
        case .volcengineArk: "https://ark.cn-beijing.volces.com/api/v3"
        case .customOpenAI, .customAnthropic: nil
        }
    }

    /// Empty rather than a possibly stale concrete model/version name.
    var defaultModelID: String { "" }

    var modelIDPlaceholder: String {
        switch self {
        case .aetherisCloud: "mimo-v2.6-pro / mimo-v2.6-flash（由云端白名单控制）"
        case .volcengineArk: "填写模型 ID 或接入点 ID"
        case .mimoOpenAI, .mimoAnthropic: "mimo-v2.6-pro 或 mimo-v2.6-flash"
        case .deepSeekOpenAI, .deepSeekAnthropic, .qwenOpenAI, .qwenAnthropic:
            "填写服务商控制台中的模型 ID"
        case .customOpenAI, .customAnthropic:
            "填写该服务支持的模型 ID"
        }
    }

    static func custom(for provider: ModelProvider) -> ModelServicePreset {
        switch provider {
        case .aetherisCloud: .aetherisCloud
        case .openAICompatible: .customOpenAI
        case .anthropic: .customAnthropic
        }
    }

    static func matching(provider: ModelProvider, baseURL: String) -> ModelServicePreset? {
        let normalizedURL = normalize(baseURL)
        return allCases.first { preset in
            guard let defaultBaseURL = preset.defaultBaseURL,
                  preset.provider == provider else { return false }
            return normalize(defaultBaseURL) == normalizedURL
        }
    }

    /// Applies only transport fields. `modelID` is deliberately untouched so
    /// a fetched or manually entered ID survives preset changes.
    func apply(to profile: inout ModelProfile) {
        profile.provider = provider
        profile.baseURL = defaultBaseURL ?? ""
    }

    func apply(to provider: inout ModelProvider, baseURL: inout String) {
        provider = self.provider
        baseURL = defaultBaseURL ?? ""
    }

    private static func normalize(_ value: String) -> String {
        var result = value.trimmingCharacters(in: .whitespacesAndNewlines)
        while result.hasSuffix("/") { result.removeLast() }
        return result
    }
}
