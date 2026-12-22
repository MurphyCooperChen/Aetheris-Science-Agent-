import Foundation
import SwiftUI

enum ProjectStatus: String, Codable, CaseIterable, Identifiable {
    case active = "进行中"
    case paused = "已暂停"
    case completed = "已完成"

    var id: String { rawValue }
    var symbol: String {
        switch self {
        case .active: "bolt.fill"
        case .paused: "pause.fill"
        case .completed: "checkmark.circle.fill"
        }
    }
}

struct ResearchTask: Identifiable, Codable, Equatable {
    var id = UUID()
    var title: String
    var isDone = false
}

struct ResearchProject: Identifiable, Codable, Equatable {
    var id = UUID()
    var name: String
    var field: String
    var summary: String
    var status: ProjectStatus = .active
    var tasks: [ResearchTask] = []
    var notes: String = ""
    var createdAt = Date()
    var updatedAt = Date()

    var completion: Double {
        guard !tasks.isEmpty else { return 0 }
        return Double(tasks.filter(\.isDone).count) / Double(tasks.count)
    }
}

enum ReadingStatus: String, Codable, CaseIterable, Identifiable {
    case unread = "未读"
    case reading = "在读"
    case read = "已读"

    var id: String { rawValue }
    var symbol: String {
        switch self {
        case .unread: "circle"
        case .reading: "bookmark.fill"
        case .read: "checkmark.circle.fill"
        }
    }
}

struct Paper: Identifiable, Codable, Equatable {
    var id = UUID()
    var title: String
    var authors: String
    var year: String
    var venue: String
    var doi: String
    var tags: [String]
    var status: ReadingStatus
    var notes: String
    var fileName: String?
    var projectID: UUID?
    var addedAt = Date()
}

struct ResearchDataset: Identifiable, Codable, Equatable {
    var id = UUID()
    var name: String
    var fileName: String
    var headers: [String]
    var rowCount: Int
    var preview: [[String]]
    var projectID: UUID?
    var addedAt = Date()
}

enum AppearanceMode: String, Codable, CaseIterable, Identifiable {
    case system = "跟随系统"
    case dark = "深色"
    case light = "浅色"

    var id: String { rawValue }

    var colorScheme: ColorScheme? {
        switch self {
        case .system: nil
        case .dark: .dark
        case .light: .light
        }
    }
}

enum ResearchField: String, Codable, CaseIterable, Identifiable {
    case chemistry = "化学"
    case mathematics = "数学"
    case physics = "物理"
    case generalSTEM = "通用理工科"

    var id: String { rawValue }
}

enum InterfaceDensity: String, Codable, CaseIterable, Identifiable {
    case compact = "紧凑"
    case comfortable = "舒适"

    var id: String { rawValue }
}

struct ThemePalette: Codable, Equatable {
    var background: String
    var sidebar: String
    var inspector: String
    var raised: String
    var input: String
    var text: String
    var secondaryText: String
    var border: String

    static let graphiteDark = ThemePalette(
        background: "#1A1919", sidebar: "#242525", inspector: "#1D1C1B",
        raised: "#262524", input: "#272626", text: "#ECE9E5",
        secondaryText: "#A8A39E", border: "#FFFFFF16"
    )
    static let graphiteLight = ThemePalette(
        background: "#F6F5F2", sidebar: "#E9E8E4", inspector: "#F9F8F5",
        raised: "#ECEAE5", input: "#FDFCF9", text: "#201F1D",
        secondaryText: "#5C5852", border: "#00000018"
    )
}

struct CustomTheme: Codable, Equatable {
    var presetID: String = "graphite"
    var accent: String = "#8E9AA8"
    var contrast: Double = 1.0
    var dark: ThemePalette = .graphiteDark
    var light: ThemePalette = .graphiteLight

    static let `default` = CustomTheme()

    var hasValidColors: Bool {
        let validAccent = Color(hex: accent) != nil
        let validPalettes = [dark, light].allSatisfy { palette in
            [
                palette.background, palette.sidebar, palette.inspector, palette.raised,
                palette.input, palette.text, palette.secondaryText, palette.border
            ].allSatisfy { Color(hex: $0) != nil }
        }
        return validAccent && validPalettes
    }

    var presetName: String {
        switch presetID {
        case "paper": "纸张"
        case "ocean": "雾蓝"
        case "forest": "苔绿"
        case "sunset": "陶橙"
        case "contrast": "高对比"
        case "vscode-dark": "VS Code Dark+"
        case "custom": "自定义"
        default: "石墨"
        }
    }

    static let presets: [CustomTheme] = [
        .default,
        CustomTheme(
            presetID: "vscode-dark", accent: "#4FC1FF",
            dark: ThemePalette(
                background: "#1E1E1E", sidebar: "#252526", inspector: "#252526",
                raised: "#2D2D30", input: "#3C3C3C", text: "#F5F5F5",
                secondaryText: "#C5C5C5", border: "#FFFFFF26"
            ),
            light: ThemePalette(
                background: "#FFFFFF", sidebar: "#F3F3F3", inspector: "#F8F8F8",
                raised: "#EEEEEE", input: "#FFFFFF", text: "#1F1F1F",
                secondaryText: "#525252", border: "#00000020"
            )
        ),
        CustomTheme(
            presetID: "paper", accent: "#A47C52",
            dark: ThemePalette(
                background: "#1C1A17", sidebar: "#26231F", inspector: "#201D19",
                raised: "#2B2722", input: "#29251F", text: "#F2ECE2",
                secondaryText: "#B5AA9B", border: "#FFFFFF17"
            ),
            light: ThemePalette(
                background: "#FAF9F6", sidebar: "#F0EDE6", inspector: "#FCFBF8",
                raised: "#F2EFE8", input: "#FFFFFF", text: "#24211C",
                secondaryText: "#625B51", border: "#00000014"
            )
        ),
        CustomTheme(
            presetID: "ocean", accent: "#78A6C8",
            dark: ThemePalette(
                background: "#101A20", sidebar: "#18252D", inspector: "#131F26",
                raised: "#1D2C35", input: "#18262E", text: "#E8F0F3",
                secondaryText: "#9FB2BC", border: "#FFFFFF18"
            ),
            light: ThemePalette(
                background: "#F2F7F9", sidebar: "#E4EDF1", inspector: "#F7FAFB",
                raised: "#E9F0F3", input: "#FFFFFF", text: "#18252C",
                secondaryText: "#526772", border: "#102A3A18"
            )
        ),
        CustomTheme(
            presetID: "forest", accent: "#7FA985",
            dark: ThemePalette(
                background: "#151B16", sidebar: "#1E271F", inspector: "#19211A",
                raised: "#243027", input: "#202A22", text: "#EBF1E9",
                secondaryText: "#A4B3A3", border: "#FFFFFF16"
            ),
            light: ThemePalette(
                background: "#F5F8F3", sidebar: "#E8EFE5", inspector: "#F9FBF7",
                raised: "#ECF2E9", input: "#FFFFFF", text: "#1D281F",
                secondaryText: "#56665A", border: "#17331D16"
            )
        ),
        CustomTheme(
            presetID: "sunset", accent: "#D09A68",
            dark: ThemePalette(
                background: "#1D1715", sidebar: "#29211D", inspector: "#221B18",
                raised: "#312722", input: "#2C231F", text: "#F3ECE7",
                secondaryText: "#B6A49A", border: "#FFFFFF17"
            ),
            light: ThemePalette(
                background: "#FAF6F3", sidebar: "#F0E7E1", inspector: "#FCF9F7",
                raised: "#F3ECE7", input: "#FFFFFF", text: "#2A201C",
                secondaryText: "#6B584E", border: "#3B211516"
            )
        ),
        CustomTheme(
            presetID: "contrast", accent: "#8AB4F8", contrast: 1.16,
            dark: ThemePalette(
                background: "#090909", sidebar: "#141414", inspector: "#0D0D0D",
                raised: "#1B1B1B", input: "#161616", text: "#FFFFFF",
                secondaryText: "#D0D0D0", border: "#FFFFFF30"
            ),
            light: ThemePalette(
                background: "#FFFFFF", sidebar: "#ECECEC", inspector: "#FAFAFA",
                raised: "#F0F0F0", input: "#FFFFFF", text: "#000000",
                secondaryText: "#383838", border: "#00000030"
            )
        ),
    ]
}

enum ArtifactOpenLocation: String, Codable, CaseIterable, Identifiable {
    case rightSide = "right_side"
    case newWindow = "new_window"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .rightSide: "应用内预览"
        case .newWindow: "系统默认 App"
        }
    }
}

enum ModelRoutingPolicy: String, Codable, CaseIterable, Identifiable {
    case selectedProvider = "selected_provider"
    case directOnly = "direct_only"
    case cloudOnly = "cloud_only"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .selectedProvider: "跟随所选模型"
        case .directOnly: "仅本机与直连服务商"
        case .cloudOnly: "仅 Aetheris 云端"
        }
    }

    var detail: String {
        switch self {
        case .selectedProvider: "使用你在输入框或任务中选择的模型；请求只发往该服务商。"
        case .directOnly: "阻止 Aetheris 云端中继；允许 loopback 和你直接配置的模型服务商。"
        case .cloudOnly: "阻止自定义直连模型；仅允许经过 Aetheris 云端的模型请求。"
        }
    }

    func allows(_ profile: ModelProfile) -> Bool {
        switch self {
        case .selectedProvider: true
        case .directOnly: profile.provider != .aetherisCloud
        case .cloudOnly: profile.provider == .aetherisCloud
        }
    }
}

struct WorkspaceSettings: Codable, Equatable {
    var appearance: AppearanceMode = .system
    var showsDesktopGrid = false
    var showsDesktopWidgets = false
    var reducedMotion = false
    var workspaceName = "科研工作区"
    var interfaceVersion = 3
    var researchField: String = "交叉学科"
    var density: InterfaceDensity = .comfortable
    var accentName: String = "石墨"
    var fontSize: Double = 12
    var customTheme: CustomTheme = .default

    // R5 conversation / delivery presentation preferences. These affect only
    // presentation and never delete persisted messages, reasoning or run logs.
    var showAgentActivity = true
    var showReasoning = true
    var expandToolDetails = false
    var artifactOpenLocation: ArtifactOpenLocation = .rightSide
    var showSuggestedPrompts = true
    var modelRoutingPolicy: ModelRoutingPolicy = .selectedProvider
    var requiresNewOriginConfirmation = true
    // 未显式选择时保持逐次确认；智能托管必须由用户在设置中主动开启。
    var agentPermissions = AgentPermissionSettings()
    /// 通用对话路由到新循环（Codex 架构移植，FR-11）。默认开；
    /// 关闭后回落旧 AgentRuntime 循环（后备开关，同一时间仅一套循环活跃）。
    /// 团队/计划等专用路径不走此开关（仍由旧循环执行）。
    var useCodexLoop = true

    // “需要我”列表的本地过滤偏好；审批记录不会因过滤或关闭而被删除。
    var needsMeEnabled = true
    var needsMeShowApprovals = true
    var needsMeShowFailedRuns = true
    var needsMeShowInterruptedRuns = true
    var needsMeShowWaitingMissions = true

    init() {}

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        appearance = (try? container.decodeIfPresent(AppearanceMode.self, forKey: .appearance)) ?? .system
        showsDesktopGrid = try container.decodeIfPresent(Bool.self, forKey: .showsDesktopGrid) ?? false
        showsDesktopWidgets = try container.decodeIfPresent(Bool.self, forKey: .showsDesktopWidgets) ?? false
        reducedMotion = try container.decodeIfPresent(Bool.self, forKey: .reducedMotion) ?? false
        workspaceName = try container.decodeIfPresent(String.self, forKey: .workspaceName) ?? "科研工作区"
        interfaceVersion = try container.decodeIfPresent(Int.self, forKey: .interfaceVersion) ?? 1
        if let text = try? container.decodeIfPresent(String.self, forKey: .researchField) {
            researchField = text
        } else if let legacy = try? container.decodeIfPresent(ResearchField.self, forKey: .researchField) {
            researchField = legacy.rawValue
        } else {
            researchField = "交叉学科"
        }
        density = (try? container.decodeIfPresent(InterfaceDensity.self, forKey: .density)) ?? .comfortable
        accentName = try container.decodeIfPresent(String.self, forKey: .accentName) ?? "石墨"
        fontSize = try container.decodeIfPresent(Double.self, forKey: .fontSize) ?? 12
        if let decodedTheme = try? container.decode(CustomTheme.self, forKey: .customTheme),
           decodedTheme.hasValidColors {
            customTheme = decodedTheme
        } else {
            customTheme = Self.legacyTheme(accentName: accentName)
        }
        customTheme.contrast = min(1.2, max(0.8, customTheme.contrast))
        fontSize = min(16, max(10, fontSize))

        showAgentActivity = try container.decodeIfPresent(Bool.self, forKey: .showAgentActivity) ?? true
        showReasoning = try container.decodeIfPresent(Bool.self, forKey: .showReasoning) ?? true
        expandToolDetails = try container.decodeIfPresent(Bool.self, forKey: .expandToolDetails) ?? false
        artifactOpenLocation = (try? container.decodeIfPresent(ArtifactOpenLocation.self, forKey: .artifactOpenLocation)) ?? .rightSide
        showSuggestedPrompts = try container.decodeIfPresent(Bool.self, forKey: .showSuggestedPrompts) ?? true
        modelRoutingPolicy = (try? container.decodeIfPresent(ModelRoutingPolicy.self, forKey: .modelRoutingPolicy)) ?? .selectedProvider
        requiresNewOriginConfirmation = try container.decodeIfPresent(Bool.self, forKey: .requiresNewOriginConfirmation) ?? true
        agentPermissions = (try? container.decodeIfPresent(AgentPermissionSettings.self, forKey: .agentPermissions)) ?? AgentPermissionSettings()
        useCodexLoop = try container.decodeIfPresent(Bool.self, forKey: .useCodexLoop) ?? true
        needsMeEnabled = try container.decodeIfPresent(Bool.self, forKey: .needsMeEnabled) ?? true
        needsMeShowApprovals = try container.decodeIfPresent(Bool.self, forKey: .needsMeShowApprovals) ?? true
        needsMeShowFailedRuns = try container.decodeIfPresent(Bool.self, forKey: .needsMeShowFailedRuns) ?? true
        needsMeShowInterruptedRuns = try container.decodeIfPresent(Bool.self, forKey: .needsMeShowInterruptedRuns) ?? true
        needsMeShowWaitingMissions = try container.decodeIfPresent(Bool.self, forKey: .needsMeShowWaitingMissions) ?? true
    }

    private static func legacyTheme(accentName: String) -> CustomTheme {
        var theme = CustomTheme.default
        theme.presetID = accentName == "石墨" ? "graphite" : accentName
        switch accentName {
        case "雾蓝": theme.accent = "#7F9DB9"
        case "苔绿": theme.accent = "#78A884"
        case "陶橙": theme.accent = "#D39A66"
        case "暮紫": theme.accent = "#A58ABD"
        default: theme.accent = "#8E9AA8"
        }
        return theme
    }
}

struct WorkspaceSnapshot: Codable {
    var version = 1
    var projects: [ResearchProject] = []
    var papers: [Paper] = []
    var datasets: [ResearchDataset] = []
    var settings = WorkspaceSettings()
}

struct DataTable: Equatable {
    var headers: [String]
    var rows: [[String]]

    var numericColumns: [NumericColumnSummary] {
        headers.enumerated().compactMap { index, header in
            let values = rows.compactMap { row -> Double? in
                guard index < row.count else { return nil }
                guard let value = Double(row[index].trimmingCharacters(in: .whitespaces)),
                      value.isFinite else { return nil }
                return value
            }
            guard !values.isEmpty else { return nil }
            return NumericColumnSummary(
                id: index,
                name: header,
                count: values.count,
                mean: values.reduce(0, +) / Double(values.count),
                minimum: values.min() ?? 0,
                maximum: values.max() ?? 0
            )
        }
    }
}

struct NumericColumnSummary: Identifiable, Equatable {
    var id: Int
    var name: String
    var count: Int
    var mean: Double
    var minimum: Double
    var maximum: Double
}
