import Foundation

enum AetherisSettingsSection: String, CaseIterable, Identifiable {
    case profile
    case general
    case needsMe
    case modes
    case monitoring
    case shortcuts
    case appearance
    case voice
    case models
    case pet
    case memory
    case dataImport
    case extensions
    case agents
    case teams
    case hooks
    case computerControl
    case cloudEnvironment
    case mobile
    case remoteDevices
    case ssh
    case git
    case worktrees
    case workspaceIndex
    case security
    case archived
    case labs
    case network
    case playground
    case research
    case workspace
    case execution
    case runtime
    case browser
    case about

    static let account = AetherisSettingsSection.profile

    var id: String { rawValue }

    var title: String {
        switch self {
        case .profile: "个人资料"
        case .general: "常规"
        case .needsMe: "需要我"
        case .modes: "模式配置"
        case .monitoring: "任务监控"
        case .shortcuts: "快捷键"
        case .appearance: "外观"
        case .voice: "语音"
        case .models: "模型"
        case .pet: "桌面宠物"
        case .memory: "记忆"
        case .dataImport: "数据导入"
        case .extensions: "扩展管理"
        case .agents: "智能体"
        case .teams: "智能体团队"
        case .hooks: "钩子"
        case .computerControl: "电脑操控"
        case .cloudEnvironment: "云端运行环境"
        case .mobile: "移动端"
        case .remoteDevices: "远程设备"
        case .ssh: "SSH 服务器"
        case .git: "Git"
        case .worktrees: "Worktrees"
        case .workspaceIndex: "工作区索引"
        case .security: "安全"
        case .archived: "已归档"
        case .labs: "实验功能"
        case .network: "隐私与连接"
        case .playground: "QQQ 游乐场"
        case .research: "研究领域"
        case .workspace: "工作区与数据"
        case .execution: "执行与安全"
        case .runtime: "运行环境"
        case .browser: "任务浏览器"
        case .about: "关于与更新"
        }
    }

    var symbol: String {
        switch self {
        case .profile: "person.crop.circle"
        case .general: "gearshape"
        case .needsMe: "bell"
        case .modes: "slider.horizontal.3"
        case .monitoring: "list.bullet.rectangle"
        case .shortcuts: "keyboard"
        case .appearance: "paintbrush"
        case .voice: "waveform"
        case .models: "cpu"
        case .pet: "face.smiling"
        case .memory: "brain.head.profile"
        case .dataImport: "tray.and.arrow.down"
        case .extensions: "puzzlepiece.extension"
        case .agents: "person.2.badge.gearshape"
        case .teams: "person.3"
        case .hooks: "point.3.connected.trianglepath.dotted"
        case .computerControl: "desktopcomputer"
        case .cloudEnvironment: "cloud.square"
        case .mobile: "iphone"
        case .remoteDevices: "display.2"
        case .ssh: "terminal"
        case .git: "point.3.connected.trianglepath.dotted"
        case .worktrees: "arrow.triangle.branch"
        case .workspaceIndex: "internaldrive"
        case .security: "checkmark.shield"
        case .archived: "archivebox"
        case .labs: "flask"
        case .network: "network"
        case .playground: "gamecontroller"
        case .research: "square.grid.2x2"
        case .workspace: "folder"
        case .execution: "hand.raised"
        case .runtime: "terminal"
        case .browser: "globe"
        case .about: "info.circle"
        }
    }

    var group: String {
        switch self {
        case .profile, .general, .needsMe, .modes, .monitoring, .shortcuts, .appearance, .voice,
             .models, .pet, .memory, .dataImport: "个人"
        case .extensions, .agents, .teams, .hooks, .computerControl, .cloudEnvironment: "集成"
        case .mobile, .remoteDevices, .ssh: "连接"
        case .git, .worktrees, .workspaceIndex, .security: "编码"
        case .archived: "归档管理"
        case .labs, .playground: "其他"
        case .research, .workspace, .network: "研究与工作区"
        case .execution, .runtime, .browser: "任务环境"
        case .about: "支持与更新"
        }
    }

    var badge: SettingsPageBadge? {
        switch self {
        case .agents, .teams: .beta
        case .remoteDevices: .new
        default: nil
        }
    }
}

enum SettingsPageBadge: String, Equatable {
    case beta = "Beta"
    case new = "New"
}

enum SettingsAvailability: String, Equatable {
    case actionable
    case readOnly
    case unavailable
}

enum SettingsControlKind: String, Equatable {
    case toggle
    case picker
    case button
    case textField
    case textEditor
    case status
    case none
}

struct SettingsFeature: Identifiable, Equatable {
    let id: String
    let title: String
    let detail: String
    let symbol: String
    var availability: SettingsAvailability
    var reason: String?
    var control: SettingsControlKind
    var keywords: [String]

    init(
        id: String,
        title: String,
        detail: String,
        symbol: String,
        availability: SettingsAvailability = .readOnly,
        reason: String? = nil,
        control: SettingsControlKind = .status,
        keywords: [String] = []
    ) {
        self.id = id
        self.title = title
        self.detail = detail
        self.symbol = symbol
        self.availability = availability
        self.reason = reason
        self.control = control
        self.keywords = keywords
    }
}

struct SettingsFeatureGroup: Identifiable, Equatable {
    let id: String
    let title: String
    let features: [SettingsFeature]
}

struct SettingsPageDescriptor: Identifiable, Equatable {
    let section: AetherisSettingsSection
    let subtitle: String
    let reference: String
    let keywords: [String]
    let groups: [SettingsFeatureGroup]

    var id: String { section.rawValue }
    var title: String { section.title }
}

struct SettingsSearchResult: Identifiable, Equatable {
    let section: AetherisSettingsSection
    let groupTitle: String?
    let featureID: String?
    let title: String
    let detail: String

    var id: String { "\(section.rawValue):\(featureID ?? "page")" }
}

enum SettingsCatalog {
    static let groupOrder = ["个人", "集成", "连接", "编码", "归档管理", "其他", "研究与工作区", "任务环境", "支持与更新"]

    static let pages: [SettingsPageDescriptor] = [
        descriptor(.profile, "真实本地与云端账户状态、任务统计和会话操作。", "00.30.31",
                   ["account", "账户", "头像", "邮箱", "积分", "订阅", "退出登录"], [
            group("profile.identity", "个人资料", [
                read("profile.edit", "编辑资料", "显示名、头像和职位编辑当前不支持；不会保存虚构资料。", "person.crop.circle", availability: .unavailable, reason: "云端资料编辑接口当前不可用。", control: .button),
                read("profile.share", "分享资料", "公开主页与分享链接当前不支持。", "square.and.arrow.up", availability: .unavailable, reason: "没有公开个人主页或分享后端。", control: .button),
                read("profile.achievements", "成就墙", "不展示参考产品的成就数据；Aetheris 暂无成就系统。", "rosette", availability: .unavailable, reason: "成就系统当前不可用。", control: .button)
            ]),
            group("profile.stats", "真实使用统计", [
                read("profile.missions", "研究任务", "来自当前工作区 missions.json 的任务数量。", "square.grid.2x2"),
                read("profile.runs", "运行记录", "来自当前工作区保留的 Agent 运行历史。", "clock.arrow.circlepath"),
                read("profile.calls", "模型调用", "优先累计 Mission 用量；没有 Mission 用量时显示可核实的模型完成事件。", "cpu"),
                read("profile.artifacts", "登记产物", "来自 Mission 已登记的产物，不猜测未登记文件。", "doc.on.doc")
            ]),
            group("profile.account", "账户与订阅", [
                read("profile.plan", "当前计划", "本地使用显示“本地模式 · 内测免费”；云端仅显示真实账户状态，不推断付费套餐。", "creditcard"),
                read("profile.credits", "云端积分", "仅云端用户返回真实数值；本地与未知余额不显示虚构数字。", "sparkles"),
                read("profile.logout", "退出登录", "仅清除本机云端会话凭证，不删除研究任务、文件或设置。", "rectangle.portrait.and.arrow.right", availability: .actionable, control: .button)
            ])
        ]),

        descriptor(.general, "任务与工具、对话显示、通知、隐私和菜单栏偏好。", "00.30.46 / 00.30.56",
                   ["general", "通用", "产物", "思考", "推理", "工具", "提示建议", "通知", "隐私", "代理", "菜单栏"], [
            group("general.tasks", "任务与工具", [
                soon("general.sendWhileRunning", "运行中发送方式", "排队或立即插话需要运行时输入队列支持。", "paperplane", "运行中消息排队/插话当前不支持。", control: .picker),
                soon("general.slash", "Slash 命令展示", "当前没有可配置的 Slash 命令目录与菜单。", "slash.circle", "Slash 命令展示设置当前不支持。", control: .picker),
                soon("general.autoSkip", "问答面板静默跳过", "自动倒计时跳过问答可能改变任务决策，当前未实现。", "questionmark.circle", "问答自动跳过当前不支持。", control: .toggle),
                read("general.artifactOpen", "产物文件默认打开位置", "控制对话产物优先在右侧工作区还是新窗口打开；文件菜单仍可选择其他方式。", "doc.text", availability: .actionable, control: .picker, keywords: ["产物", "产物默认打开位置", "打开位置", "右侧", "新窗口", "artifact"]),
                read("general.suggestedPrompts", "提示建议", "Agent 完成回复后显示可继续追问的建议；不会伪造模型建议。", "text.bubble", availability: .actionable, control: .toggle),
                read("general.activity", "显示执行过程", "在助手回复中展示真实工具调用、状态、参数与结果。", "list.bullet.indent", availability: .actionable, control: .toggle),
                read("general.reasoning", "显示推理摘要", "仅当提供商实际返回 reasoningContent 时显示；关闭不删除已保存内容。", "brain", availability: .actionable, control: .toggle, keywords: ["思考", "推理", "reasoning"]),
                read("general.toolDetails", "默认展开工具详情", "控制执行过程中的参数与结果默认是否展开。", "chevron.left.forwardslash.chevron.right", availability: .actionable, control: .toggle),
                read("general.thinking", "思考状态", "运行中显示运行时报告的真实阶段；没有推理内容时不生成思考文本。", "sparkles"),
                soon("general.goalRounds", "目标驱动执行", "目标最大轮数需要独立目标调度器，当前普通 Agent 与 Mission 均不读取此设置。", "target", "目标驱动轮数当前不支持。", control: .picker),
                soon("general.homeGame", "首页小游戏", "Aetheris 不包含小游戏或随机游戏入口。", "gamecontroller", "首页小游戏当前不可用。", control: .picker),
                soon("general.skillEvolution", "Skill 自进化建议", "没有技能挖掘、建议生成或采纳后端。", "sparkle.magnifyingglass", "Skill 自进化建议当前不支持。", control: .toggle)
            ]),
            group("general.notifications", "通知", [
                soon("general.notifyCompletion", "轮次完成通知", "当前没有系统通知服务；应用内运行记录仍可查看。", "bell", "系统轮次完成通知当前不支持。", control: .picker),
                soon("general.notifyApproval", "权限请求通知", "当前仅有应用内待批准记录。", "checkmark.shield", "系统权限请求通知当前不支持。", control: .toggle),
                soon("general.notifyQuestion", "等待回答通知", "当前没有独立问答通知服务。", "questionmark.circle", "系统等待回答通知当前不支持。", control: .toggle),
                read("general.systemSettings", "系统通知设置", "打开 macOS 中 Aetheris 的通知设置；是否允许由系统与用户决定。", "gear", availability: .actionable, control: .button)
            ]),
            group("general.privacy", "隐私", [
                soon("general.dataSharing", "数据共享", "不会把研究内容用于产品改进；没有可选的数据收集通道。", "hand.raised", "数据共享与遥测开关当前不支持；当前不发送此类共享数据。", control: .picker)
            ]),
            group("general.menuBar", "托盘与菜单栏", [
                soon("general.menuBarIcon", "显示菜单栏图标", "当前没有菜单栏状态项或托盘菜单。", "menubar.rectangle", "菜单栏状态项当前不支持。", control: .toggle)
            ])
        ]),

        descriptor(.needsMe, "从真实审批、失败、中断和等待中的任务派生待处理事项。", "00.31.04",
                   ["需要我", "待办", "审批", "失败", "中断", "角标", "通知", "清理历史"], [
            group("needsMe.overview", "需要我", [
                read("needsMe.enabled", "开启需要我", "关闭后仅过滤本页与应用内计数，不删除运行记录或影响任务执行。", "bell.badge", availability: .actionable, control: .toggle),
                soon("needsMe.badge", "显示应用图标角标", "当前没有向 macOS Dock 写入待处理角标。", "app.badge", "Dock 角标当前不支持；应用内计数仍真实可见。", control: .toggle),
                read("needsMe.tasks", "我的任务", "包含未解决审批、失败、中断和等待决策的运行/任务。", "checklist", availability: .actionable, control: .toggle),
                soon("needsMe.notifications", "我的通知", "扩展、讨论、成员和 Issue 通知服务不存在。", "bell.and.waves.left.and.right", "协作通知当前不支持；本页仅显示应用内任务事项。", control: .toggle)
            ]),
            group("needsMe.history", "本地历史记录", [
                read("needsMe.cache", "运行历史统计", "统计当前保留的 Agent 运行记录及实际 JSON 文件大小，不把会话正文算作缓存。", "internaldrive"),
                read("needsMe.refresh", "刷新统计", "重新读取运行历史文件大小；不会请求网络。", "arrow.clockwise", availability: .actionable, control: .button),
                read("needsMe.clear", "清理已中断提示", "只清除本机“已忽略的中断运行”提示标记；不删除运行历史、会话、研究产物或 Mission 文件。", "trash", availability: .actionable, control: .button)
            ])
        ]),

        descriptor(.modes, "科研工作与答疑模式的研究方向、输入和审批边界。", "00.31.14",
                   ["模式", "科研", "答疑", "编程", "通用", "主题绑定", "运行位置", "审批", "交付"], [
            group("modes.research", "科研工作", [
                read("modes.researchField", "默认研究领域", "作为新项目与研究上下文的真实说明文本，不限制跨学科工具。", "book", availability: .actionable, control: .textField),
                read("modes.approval", "研究写入与固定分析审批", "手动审批会在笔记写入等操作前请求确认；自动审批仅覆盖既有固定研究操作，不开放任意 Shell。", "checkmark.shield", availability: .actionable, control: .picker),
                read("modes.input", "输入区模式", "切换当前输入区的科研/答疑模式；不会改变已有对话内容。", "text.cursor", availability: .actionable, control: .picker)
            ]),
            group("modes.general", "答疑与通用", [
                soon("modes.theme", "绑定模式主题", "科研与答疑共用当前外观和自定义主题，尚无按模式切换主题的独立存储。", "paintpalette", "按模式绑定不同主题当前不支持。", control: .picker),
                soon("modes.runLocation", "运行位置入口", "Local、Worktree、SSH 和云端运行位置均未接入；当前只使用本机工作区。", "location", "远程与 Worktree 运行位置当前不支持。", control: .toggle),
                soon("modes.environmentTags", "输入区环境标签", "没有 Git 分支、Worktree 或 SSH 环境可显示。", "tag", "运行环境标签当前不支持。", control: .toggle),
                read("modes.review", "变更审阅与任务环境", "当前没有 Git 变更审阅；真实审批、路径限制和固定脚本边界见“执行与安全”。", "checkmark.shield")
            ])
        ]),

        descriptor(.monitoring, "右侧任务摘要、执行活动、结果与来源的展示边界。", "00.31.23 / 00.31.33 / 00.31.41",
                   ["任务监控", "回顾", "目标", "计划", "子智能体", "后台进程", "侧边聊天", "MCP", "产物", "网页", "来源", "知识", "记忆"], [
            group("monitoring.presentation", "展示方式", [
                read("monitoring.layout", "任务监控形式", "当前固定在任务右侧工作区；六主入口为摘要、文件、浏览器、侧边对话、代码变更、终端。", "sidebar.right"),
                soon("monitoring.pinnedDefault", "固定模式默认展示", "进入任务时是否自动展开右侧监控尚未形成独立偏好。", "sidebar.right", "自动展开偏好当前不支持；可手动展开右侧工作区。", control: .picker)
            ]),
            group("monitoring.context", "进度与上下文", [
                read("monitoring.review", "任务回顾", "摘要展示 Mission 的真实状态、暂停原因与最近事件，不生成虚构回顾。", "text.quote"),
                read("monitoring.goal", "任务目标", "目标取自 Mission.question。", "target"),
                read("monitoring.plan", "计划", "计划取自 Mission.tasks / 工作流任务图；未规划时显示空态。", "list.bullet.tree")
            ]),
            group("monitoring.activity", "执行活动", [
                read("monitoring.subagents", "子智能体", "仅在旧团队会话或运行记录存在时显示；当前没有多层委派调度器。", "person.2"),
                read("monitoring.processes", "后台进程", "仅显示固定科研脚本的真实执行状态，没有通用后台命令管理器。", "terminal"),
                read("monitoring.sideChat", "侧边聊天", "任务存在 sideConversationID 时显示真实侧边会话。", "message"),
                read("monitoring.skills", "Skill 与 MCP", "显示 Mission.skillUsage 的真实记录；当前没有 MCP 运行时，因此不显示伪造 MCP 数量。", "puzzlepiece")
            ]),
            group("monitoring.results", "结果与来源", [
                read("monitoring.artifacts", "产出", "产物来自 Mission.artifacts 与任务文件，不使用示例数量。", "doc.on.doc"),
                read("monitoring.web", "网页查阅", "任务浏览器保留实际打开的本地页面与经批准的网页。", "globe"),
                read("monitoring.sources", "来源", "来源与引用来自论文、检索和证据记录。", "link"),
                read("monitoring.knowledge", "知识", "显示当前上下文实际读取的资料；不宣称存在独立知识库索引。", "books.vertical")
            ]),
            group("monitoring.assists", "辅助入口", [
                read("monitoring.memory", "记忆更新", "任务执行可更新真实 PROJECT_MEMORY.md；可在“记忆”页查看文件。", "brain.head.profile"),
                soon("monitoring.demo", "演示画面", "没有远程演示或屏幕画面采集后端。", "play.rectangle", "演示画面当前不支持。", control: .toggle)
            ])
        ]),

        descriptor(.shortcuts, "查看应用、对话和画布的真实快捷键。", "侧栏未提供截图",
                   ["快捷键", "按键", "⌘", "keyboard", "shortcut"], [
            group("shortcuts.general", "通用", [
                read("shortcuts.settings", "打开设置", "Command + 逗号。", "gear"),
                read("shortcuts.newTask", "新建研究任务", "Command + N。", "square.and.pencil"),
                read("shortcuts.import", "导入 PDF / CSV / TSV", "Command + O。", "square.and.arrow.down"),
                read("shortcuts.save", "保存全部工作区数据", "Command + S。", "square.and.arrow.down"),
                read("shortcuts.globalSearch", "全局搜索", "Command + F。搜索对话、任务、论文、工作流、产物和文件。", "magnifyingglass"),
                read("shortcuts.send", "发送对话消息", "Command + Return。", "paperplane"),
                read("shortcuts.close", "关闭窗口 / 弹窗", "Command + W / Escape。", "xmark.circle")
            ]),
            group("shortcuts.canvas", "节点画布", [
                read("shortcuts.deleteNode", "删除选中节点", "Delete。", "delete.left"),
                read("shortcuts.pan", "平移画布", "按住空格拖动。", "hand.draw"),
                read("shortcuts.zoom", "缩放画布", "触控板捏合或滚轮。", "magnifyingglass"),
                read("shortcuts.addNode", "添加节点", "右键空白处或拖入底部预设。", "plus.square")
            ]),
            group("shortcuts.custom", "自定义", [
                soon("shortcuts.record", "录制新快捷键", "当前快捷键由应用菜单和画布固定实现，不支持按键重绑定。", "record.circle", "自定义快捷键录制当前不支持。", control: .button),
                soon("shortcuts.reset", "恢复默认", "没有已修改的自定义按键可恢复。", "arrow.counterclockwise", "快捷键重绑定当前不支持。", control: .button)
            ])
        ]),

        descriptor(.appearance, "主题、明暗、密度、字号、对比度和旧版 Shell 兼容选项。", "侧栏未提供截图",
                   ["外观", "主题", "深色", "浅色", "密度", "字号", "减少动态", "对比度", "自定义主题"], [
            group("appearance.theme", "主题", [
                read("appearance.language", "语言", "当前界面仅提供简体中文；其他语言尚未翻译。", "globe", availability: .readOnly),
                read("appearance.mode", "明暗模式", "跟随系统、深色或浅色，立即应用到设置与工作台。", "circle.lefthalf.filled", availability: .actionable, control: .picker),
                read("appearance.contrast", "对比度", "自定义主题对比度会调整次级文字与分隔线。", "circle.righthalf.filled", availability: .actionable, control: .picker),
                read("appearance.custom", "自定义主题", "编辑主题色、背景、侧栏、文字和边框；颜色在本地校验。", "paintpalette", availability: .actionable, control: .none)
            ]),
            group("appearance.layout", "阅读与动效", [
                read("appearance.density", "界面密度", "舒适或紧凑，影响侧栏行高。", "rectangle.compress.vertical", availability: .actionable, control: .picker),
                read("appearance.fontSize", "正文字号", "10–16 pt，超出范围的旧 JSON 会被夹取到安全范围。", "textformat.size", availability: .actionable, control: .none),
                read("appearance.motion", "减少动态效果", "关闭非必要悬停与过渡动画。", "tortoise", availability: .actionable, control: .toggle)
            ])
        ]),

        descriptor(.voice, "语音输入、实时语音与录音纪要的信息架构；本轮不申请麦克风权限。", "00.31.58 / 00.32.06",
                   ["语音", "麦克风", "识别", "声纹", "音色", "录音", "纪要", "voice"], [
            group("voice.general", "通用", [
                soon("voice.inputDevice", "输入设备", "未枚举或选择麦克风，也不会申请麦克风权限。", "mic", "语音输入设备当前不支持。", control: .picker)
            ]),
            group("voice.input", "语音输入", [
                soon("voice.enabled", "语音输入", "语音识别、录音与转写均未实现。", "waveform", "语音识别当前不支持。", control: .toggle),
                soon("voice.polish", "识别润色", "没有转写文本或润色服务。", "text.wand", "识别润色当前不支持。", control: .toggle),
                soon("voice.fingerprint", "声纹识别", "不采集或保存声纹。", "person.wave.2", "声纹识别当前不支持。", control: .toggle),
                soon("voice.autoSend", "自动发送", "没有语音转写与自动发送链路。", "paperplane", "语音自动发送当前不支持。", control: .toggle),
                soon("voice.terms", "常用词纠正", "没有专有名词词库或识别纠错后端。", "textformat.abc", "常用词纠正当前不支持。", control: .textField),
                soon("voice.history", "语音输入记录", "不保存或展示虚构的语音输入历史。", "clock", "语音输入记录当前不支持。", control: .button)
            ]),
            group("voice.realtime", "实时语音", [
                soon("voice.realtimeShortcut", "实时语音快捷键", "没有全局语音快捷键或实时会话。", "keyboard", "实时语音当前不支持。", control: .button),
                soon("voice.voice", "播报音色", "不提供参考产品音色，也不合成语音。", "speaker.wave.2", "语音合成与音色当前不支持。", control: .picker),
                soon("voice.speed", "播报速度", "没有可播放的实时语音。", "gauge.with.dots.needle.50percent", "语音播报速度当前不支持。", control: .picker),
                soon("voice.screenContext", "屏幕上下文", "不会读取屏幕或把屏幕内容发送给语音服务。", "display", "语音屏幕上下文当前不支持。", control: .toggle)
            ]),
            group("voice.recording", "录音纪要", [
                soon("voice.recordingLimit", "录音纪要最长时长", "没有录音、转写或纪要生成功能。", "timer", "录音纪要当前不支持。", control: .picker)
            ])
        ]),

        descriptor(.models, "保留模型池、Cloudflare 免费通道、连接测试、能力和路由设置。", "00.32.14",
                   ["模型", "API Key", "Cloudflare", "连接测试", "路由", "profile", "model"], [
            group("models.profiles", "模型服务", [
                read("models.list", "已配置模型", "显示 AgentStore 中真实保存的模型 profile；不会因为参考截图为空而清空。", "cpu", availability: .actionable, control: .button),
                read("models.add", "添加与编辑模型", "打开现有完整模型设置，可添加、编辑、删除、测试连接和配置能力。", "plus", availability: .actionable, control: .button),
                read("models.gateway", "Cloudflare 免费通道", "内测模型中继与本地直连 profile 均沿用现有配置。", "cloud"),
                read("models.routing", "能力与路由", "按真实 ModelCapability 和 profile 启用状态选择模型。", "point.3.connected.trianglepath.dotted")
            ])
        ]),

        descriptor(.pet, "桌面宠物显示与行为；当前没有宠物资源或渲染器。", "侧栏未提供截图",
                   ["宠物", "桌面宠物", "pet"], [
            group("pet.general", "桌面宠物", [
                soon("pet.show", "显示桌面宠物", "没有宠物资源、窗口或渲染器；左下角菜单中的同名入口也会禁用。", "face.smiling", "桌面宠物当前不可用。", control: .toggle),
                soon("pet.behavior", "宠物行为", "没有可配置的宠物动画或交互。", "wand.and.stars", "宠物行为设置当前不支持。", control: .picker)
            ])
        ]),

        descriptor(.memory, "查看真实 Mission PROJECT_MEMORY.md 与保存位置。", "00.32.22",
                   ["记忆", "PROJECT_MEMORY", "项目记忆", "全局记忆", "memory"], [
            group("memory.behavior", "记忆行为", [
                soon("memory.global", "全局记忆", "没有跨项目全局记忆后端；模型上下文包不等于长期全局记忆。", "globe", "全局记忆当前不支持。", control: .toggle),
                read("memory.project", "项目记忆", "任务执行时可在真实 Mission 目录写入 PROJECT_MEMORY.md；此处只读取文件元数据。", "folder.badge.gearshape")
            ]),
            group("memory.files", "记忆文件", [
                read("memory.scan", "项目记忆文件", "扫描当前工作区 Missions 目录中的 PROJECT_MEMORY.md，显示真实文件数与修改时间。", "doc.text.magnifyingglass", availability: .actionable, control: .button),
                read("memory.open", "在 Finder 中显示", "打开所选记忆文件所在目录，不修改正文。", "folder", availability: .actionable, control: .button),
                read("memory.delete", "删除单个记忆文件", "逐任务二次确认后只删除所选 PROJECT_MEMORY.md，不删除任务其他文件。", "trash", availability: .actionable, control: .button)
            ])
        ]),

        descriptor(.dataImport, "导入 PDF、CSV/TSV 并归属真实项目；查看最近导入。", "侧栏未提供截图",
                   ["数据导入", "导入", "PDF", "CSV", "TSV", "数据集", "文献", "DOCX", "XLSX", "PPTX"], [
            group("dataImport.sources", "导入资料", [
                read("dataImport.pdf", "PDF 文献", "复制到 Papers/，提取既有论文元数据并加入真实文献库。", "doc.richtext", availability: .actionable, control: .button),
                read("dataImport.csv", "CSV / TSV 数据集", "复制到 Datasets/，读取表头、行数和有限预览。", "tablecells", availability: .actionable, control: .button),
                read("dataImport.project", "项目归属", "导入时选择当前项目；未选择时为未归类资料。", "folder", availability: .actionable, control: .picker),
                soon("dataImport.office", "DOCX / XLSX / PPTX 索引", "这些格式目前只能作为任务文件进行本地 QuickLook 预览，不会进入文献/数据集索引，也不代表模型已读取正文。", "doc", "Office 正文抽取与索引当前不支持。", control: .none),
                soon("dataImport.other", "其他格式导入", "仅支持现有 PDF、CSV/TSV 导入链路；Markdown、图片等可从任务文件预览，不自动加入文献库。", "square.and.arrow.down", "该格式当前不支持资料索引。", control: .button)
            ]),
            group("dataImport.recent", "最近导入", [
                read("dataImport.history", "真实最近导入", "按 addedAt 显示当前工作区最近的论文与数据集；空工作区显示空态。", "clock")
            ])
        ]),

        descriptor(.extensions, "插件、指令、技能和连接器；不复制参考产品的市场数量。", "00.32.34",
                   ["扩展", "插件", "指令", "技能", "连接器", "市场", "Word", "Excel", "PPT", "MCP"], [
            group("extensions.manage", "本机扩展", [
                read("extensions.builtin", "内置文档预览", "PDF、CSV/TSV、文本、图片与 macOS QuickLook 是应用内置能力，不是第三方插件。", "doc.viewfinder"),
                soon("extensions.market", "扩展市场", "没有市场目录、安装、更新或支付后端。", "storefront", "扩展市场当前不支持。", control: .button),
                soon("extensions.add", "添加扩展", "第三方插件、指令、Skill 与 MCP 连接器安装当前不可用。", "plus", "扩展安装当前不支持。", control: .button),
                soon("extensions.search", "搜索扩展", "当前没有可搜索的第三方扩展目录。", "magnifyingglass", "扩展市场搜索当前不支持。", control: .textField)
            ]),
            group("extensions.office", "文档预览能力", [
                read("extensions.word", "Word / DOCX", "通过 macOS QuickLook 进行文件预览；不是已安装的 Qoder 插件，也不表示模型可读取正文。", "doc.text"),
                read("extensions.excel", "Excel / XLSX", "通过 macOS QuickLook 预览；不会自动进入 CSV 数据集索引。", "tablecells"),
                read("extensions.ppt", "PowerPoint / PPTX", "通过 macOS QuickLook 预览；不是参考截图中的第三方市场插件。", "rectangle.on.rectangle")
            ])
        ]),

        descriptor(.agents, "当前 Aetheris 主 Agent 与设备列表；不恢复群聊/@产品入口。", "00.32.44",
                   ["智能体", "Agent", "主智能体", "云端设备", "其他设备", "创建"], [
            group("agents.current", "当前设备", [
                read("agents.main", "Aetheris 主 Agent", "显示本地科研对话与 Mission 的真实运行记录状态；不宣称云端在线。", "atom"),
                soon("agents.create", "创建智能体", "没有可复用智能体配置、云端部署或设备同步后端。", "plus", "创建与部署智能体当前不可用。", control: .button),
                soon("agents.cloud", "云端设备", "Cloudflare 只承担模型中继，不是云端 Agent 运行环境。", "cloud", "云端 Agent 设备当前不支持。", control: .none),
                soon("agents.other", "其他设备", "没有远程设备、配对或在线状态服务。", "display.2", "其他设备当前不支持。", control: .none)
            ])
        ]),

        descriptor(.teams, "兼容读取旧团队数据；新团队编排入口暂不开放。", "侧栏入口",
                   ["智能体团队", "Beta", "团队", "成员", "编排"], [
            group("teams.list", "团队", [
                read("teams.legacy", "已保存团队", "显示 AgentStore 中真实存在的旧团队数量与名称；不显示虚构成员在线状态。", "person.3"),
                soon("teams.create", "创建智能体团队", "新的多层团队编排与云端协作当前不可用；旧群聊历史仍可读取。", "plus", "新团队编排当前不支持。", control: .button)
            ])
        ]),

        descriptor(.hooks, "生命周期事件与真实 hooks.json 配置计数；当前不执行外部钩子。", "00.33.03",
                   ["钩子", "Hooks", "SessionStart", "PostToolUse", "Stop", "PreCompact"], [
            group("hooks.configured", "已配置的 Hooks", [
                read("hooks.count", "配置数量", "只统计当前工作区 hooks.json / .aetheris/hooks.json 中可解析的事件处理器；没有文件时为 0。", "anchor"),
                soon("hooks.refresh", "刷新与执行", "可重新读取配置文件，但不会运行任何外部命令。", "arrow.clockwise", "Hooks 运行时与外部命令执行当前不支持。", control: .button),
                soon("hooks.add", "添加 Hook", "没有安全的 Hook 编辑、授权与执行后端。", "plus", "Hooks 编辑与执行当前不支持。", control: .button)
            ]),
            group("hooks.events", "支持的生命周期事件说明", [
                read("hooks.sessionStart", "SessionStart", "新任务开始时；当前仅说明事件名称，不代表已配置或执行。", "play"),
                read("hooks.userPrompt", "UserPromptSubmit", "用户提交提示时。", "text.cursor"),
                read("hooks.postTool", "PostToolUse", "工具执行成功后。", "wrench.and.screwdriver"),
                read("hooks.stop", "Stop", "Agent 结束本轮响应前。", "stop"),
                read("hooks.preCompact", "PreCompact", "上下文压缩前。", "arrow.triangle.2.circlepath"),
                read("hooks.sessionEnd", "SessionEnd", "任务结束时。", "flag")
            ])
        ]),

        descriptor(.computerControl, "任务浏览器与桌面控制边界；不申请辅助功能或屏幕录制权限。", "00.33.20 / 00.33.26",
                   ["电脑操控", "Chrome", "浏览器连接", "应用快照", "锁屏", "录制", "回放", "辅助功能"], [
            group("computer.browser", "浏览器", [
                read("computer.taskBrowser", "Aetheris 任务浏览器", "关闭设置后，在任务右侧工作区选择“浏览器”主入口；网页工具受 URL 与审批策略约束。", "globe", availability: .readOnly, control: .status),
                soon("computer.chrome", "Google Chrome 扩展连接", "没有 Chrome 扩展、原生消息连接或已连接状态。", "safari", "Chrome 扩展当前不支持，当前未连接。", control: .toggle)
            ]),
            group("computer.snapshot", "应用快照", [
                soon("computer.shortcut", "全局快捷键", "没有全局截图、辅助功能文本采集或快捷键监听。", "keyboard", "前台应用快照快捷键当前不支持。", control: .picker)
            ]),
            group("computer.control", "电脑操控", [
                soon("computer.enabled", "启用电脑操控", "不能查看或操作任意桌面应用；不会请求屏幕录制或辅助功能权限。", "desktopcomputer", "桌面应用操控当前不支持。", control: .toggle),
                soon("computer.lockScreen", "锁屏操作", "不能在锁屏后继续操作，也不会请求管理员授权。", "lock", "锁屏控制当前不支持。", control: .toggle)
            ]),
            group("computer.recording", "录制与回放", [
                soon("computer.record", "启用录制与回放", "没有操作录制、回放或转换为 Skill 的能力。", "record.circle", "录制与回放当前不支持。", control: .toggle)
            ])
        ]),

        descriptor(.cloudEnvironment, "云端技能、连接器、记忆与同步；Cloudflare 模型中继不等于云端 Agent。", "00.33.32",
                   ["云端运行环境", "云环境", "同步", "技能", "连接器", "云端记忆"], [
            group("cloud.resources", "云端资源", [
                read("cloud.skills", "技能 0", "没有云端技能目录或已同步资源。", "sparkles"),
                read("cloud.connectors", "连接器 0", "没有云端连接器。", "cable.connector"),
                read("cloud.memory", "记忆", "云端记忆未接入；本地 Mission 记忆可在“记忆”页查看。", "brain"),
                soon("cloud.sync", "从本地同步", "不会上传本地技能、连接器、记忆或研究资料。", "arrow.triangle.2.circlepath", "云端同步 API 当前不支持。", control: .button)
            ])
        ]),

        descriptor(.mobile, "移动端设备与连接入口。", "侧栏入口",
                   ["移动端", "手机", "iOS", "Android", "移动设备"], [
            group("mobile.devices", "设备", [
                soon("mobile.add", "添加移动设备", "没有移动端 App、配对、推送或远程任务 API。", "iphone.badge.plus", "移动端连接当前不可用。", control: .button),
                read("mobile.empty", "暂无已连接设备", "此处不展示示例设备或在线状态。", "iphone")
            ])
        ]),

        descriptor(.remoteDevices, "远程设备列表与配对；不请求本地网络权限。", "侧栏入口 / New",
                   ["远程设备", "Remote", "设备", "配对"], [
            group("remote.devices", "远程设备", [
                soon("remote.add", "连接远程设备", "没有设备发现、配对或远程执行后端。", "display.badge.plus", "远程设备连接当前不可用。", control: .button),
                read("remote.empty", "暂无远程设备", "当前任务只在本机工作区执行。", "display.2")
            ])
        ]),

        descriptor(.ssh, "SSH 服务器与远程执行；不读取或输入 SSH 凭据。", "侧栏入口",
                   ["SSH", "服务器", "远程", "终端", "ssh"], [
            group("ssh.servers", "SSH 服务器", [
                soon("ssh.add", "添加 SSH 服务器", "没有 SSH 连接、主机密钥校验或凭据存储流程。", "terminal", "SSH 服务器连接当前不可用。", control: .button),
                read("ssh.empty", "暂无 SSH 服务器", "不会发起网络连接，也不会读取 ~/.ssh 中的凭据。", "network")
            ])
        ]),

        descriptor(.git, "分支、强制推送与提交说明；当前没有 Git 集成。", "00.34.01",
                   ["Git", "分支", "强制推送", "commit", "提交", "push", "force"], [
            group("git.branch", "分支与推送", [
                soon("git.prefix", "分支前缀", "未接入 Git，不会创建分支或读取仓库配置。", "arrow.triangle.branch", "Git 集成当前不支持。", control: .textField),
                soon("git.forcePush", "始终强制推送", "不会执行 push，也不会默认开启强制推送。", "arrow.up.circle", "Git 推送当前不支持；此开关保持禁用且关闭。", control: .toggle)
            ]),
            group("git.commit", "提交信息", [
                soon("git.instructions", "提交说明指令", "没有 Git 提交生成或执行链路。", "text.append", "Git 提交说明当前不支持。", control: .textEditor)
            ])
        ]),

        descriptor(.worktrees, "Worktree 托管、清理与数量限制；不删除任何真实 Git Worktree。", "00.34.09",
                   ["Worktrees", "Git", "上游更新", "自动删除", "数量限制", "worktree"], [
            group("worktrees.policy", "Worktree 策略", [
                soon("worktrees.upstream", "上游更新", "没有 Git 上游检测、拉取或合并功能。", "arrow.down.circle", "Worktree 上游更新当前不支持。", control: .toggle),
                soon("worktrees.autoDelete", "自动删除旧 Worktree", "不会自动删除任何真实 Worktree。", "trash", "Worktree 清理当前不支持。", control: .toggle),
                soon("worktrees.limit", "数量限制", "没有托管 Worktree 可应用数量限制。", "number", "Worktree 数量策略当前不支持。", control: .picker),
                read("worktrees.list", "托管列表为空", "当前没有 Worktree 管理后端，不扫描或改动仓库。", "arrow.triangle.branch")
            ])
        ]),

        descriptor(.workspaceIndex, "当前工作区资料与代码索引状态；PDF/CSV 资料数量是真实文件记录。", "00.34.15",
                   ["工作区索引", "索引", "代码索引", "忽略文件", "PDF", "CSV", "embedding"], [
            group("workspaceIndex.current", "当前工作区", [
                read("workspaceIndex.path", "工作区位置", "显示当前 WorkspaceStore.supportDirectory。", "folder"),
                read("workspaceIndex.documents", "资料记录", "显示真实论文与数据集条目数；这不等于代码向量索引。", "doc.text"),
                soon("workspaceIndex.enabled", "启用代码索引", "现有上下文读取不等于代码向量索引；没有索引构建与检索服务。", "magnifyingglass.circle", "代码索引当前不支持。", control: .toggle),
                soon("workspaceIndex.update", "手动更新索引", "没有可更新的代码索引。", "arrow.clockwise", "代码索引当前不支持。", control: .button),
                soon("workspaceIndex.auto", "自动索引", "不会在后台扫描或上传代码。", "bolt", "自动代码索引当前不支持。", control: .toggle),
                soon("workspaceIndex.ignore", "忽略文件", "没有索引忽略规则编辑器。", "eye.slash", "索引忽略文件编辑当前不支持。", control: .textEditor)
            ])
        ]),

        descriptor(.security, "真实审批、路径、密钥与网络边界；代码扫描能力未接入。", "00.34.24",
                   ["安全", "静态检查", "轻量扫描", "深度扫描", "审批", "沙箱", "密钥", "网络"], [
            group("security.scans", "代码扫描", [
                soon("security.static", "静态检查", "没有通用代码静态分析服务；固定脚本仍会保存 stdout/stderr。", "checkmark.circle", "通用静态检查当前不支持。", control: .none),
                soon("security.light", "轻量扫描", "不会把“安全”页显示为已完成扫描。", "shield", "轻量代码扫描当前不支持。", control: .none),
                soon("security.deep", "深度扫描", "没有深度漏洞扫描或报告。", "lock.shield", "深度扫描当前不支持。", control: .none)
            ]),
            group("security.real", "当前真实边界", [
                read("security.approval", "研究写入与固定分析审批", "笔记与固定数据分析可按手动/自动模式请求批准。", "checkmark.shield"),
                read("security.paths", "工作区路径限制", "资料读取与任务目录校验拒绝绝对路径替换、目录逃逸和越界符号链接。", "folder.badge.lock"),
                read("security.keys", "API Key 存储", "模型密钥仅存 macOS Keychain，不写入 workspace.json。", "key"),
                read("security.network", "模型与网页网络边界", "模型请求仅发往已配置服务商；远程网页默认受 URL 策略与批准约束。", "network"),
                read("security.sandbox", "操作系统级沙箱限制", "固定脚本是本机子进程而非强隔离沙箱，不应把逐次批准理解为完整文件系统隔离。", "exclamationmark.triangle")
            ])
        ]),

        descriptor(.archived, "归档任务、项目筛选与删除；当前没有归档后端。", "00.34.40",
                   ["已归档", "归档", "删除全部", "archived", "archive"], [
            group("archived.tasks", "任务归档", [
                read("archived.empty", "暂无归档任务", "当前 Mission 没有独立归档状态；此空态不代表已删除任何任务。", "archivebox"),
                soon("archived.search", "搜索归档", "没有归档记录可供搜索。", "magnifyingglass", "归档后端当前不支持。", control: .textField),
                soon("archived.filter", "按项目筛选", "没有归档任务与项目关联筛选。", "line.3.horizontal.decrease.circle", "归档筛选当前不支持。", control: .picker),
                soon("archived.deleteAll", "全部删除", "为避免误删研究产物，归档批量删除未开放；现有任务删除也不会清理研究文件。", "trash", "归档批量删除当前不支持。", control: .button)
            ])
        ]),

        descriptor(.labs, "实验功能仅保留确有实现的工作流、侧边会话与选中追问。", "00.34.47",
                   ["实验功能", "可恢复侧边任务", "多层委派", "速记板", "回复批注", "Workspace Actions", "录音纪要", "语音讨论"], [
            group("labs.available", "当前可用", [
                read("labs.sideChat", "任务侧边对话", "真实任务可创建独立 sideConversationID；不是可恢复的后台子 Agent 委派。", "message"),
                read("labs.selection", "选中文字追问", "可从消息或产物选择文字创建追问锚点；这不是公开回复批注服务。", "text.selection"),
                read("labs.workflows", "固定科研工作流", "可从真实模板创建 DAG 并执行既有节点；不开放任意 shell 命令。", "point.3.connected.trianglepath.dotted")
            ]),
            group("labs.unavailable", "当前不可用", [
                soon("labs.resumableSideTasks", "可恢复侧边任务", "没有独立侧边任务调度与恢复协议。", "clock.arrow.circlepath", "可恢复侧边任务当前不支持。", control: .toggle),
                soon("labs.delegation", "多层委派", "当前没有子智能体创建、层级调度或恢复机制。", "person.3.sequence", "多层委派当前不支持。", control: .toggle),
                soon("labs.scratchpad", "速记板", "没有独立速记板数据模型。", "note.text", "速记板当前不支持。", control: .toggle),
                soon("labs.annotations", "回复批注", "没有消息批注、评论同步或处理状态。", "text.bubble", "回复批注当前不支持；选中追问不是多人批注。", control: .toggle),
                soon("labs.actions", "Workspace Actions", "没有可配置的任意命令 Action；仅提供固定科研工作流。", "bolt.horizontal", "自定义 Workspace Actions 当前不支持。", control: .toggle),
                soon("labs.recording", "录音纪要", "没有录音与转写后端。", "waveform", "录音纪要当前不支持。", control: .toggle),
                soon("labs.voiceDiscussion", "语音讨论", "没有实时语音或多 Agent 语音讨论。", "person.wave.2", "语音讨论当前不支持。", control: .toggle),
                soon("labs.modeSessions", "按模式区分会话", "科研/答疑共用当前会话模型，没有独立的按模式会话存储。", "rectangle.split.3x1", "按模式区分会话当前不支持。", control: .toggle)
            ])
        ]),

        descriptor(.network, "数据路由、外部目标、账户设备、诊断与删除控制。", "00.33.42",
                   ["网络", "隐私", "Cloudflare", "base URL", "代理", "诊断", "设备", "吊销", "删除", "network", "privacy"], [
            group("network.routing", "模型数据路由", [
                read("network.routingPolicy", "允许的路由", "在跟随所选模型、仅直连服务商和仅 Aetheris 云端之间选择；阻止发生在发送前。", "point3.connected.trianglepath.dotted", availability: .actionable, control: .picker),
                read("network.originTrust", "新服务商确认", "首次向新 origin 发送模型上下文前明确确认；已有配置视为已建立的信任。", "checkmark.shield", availability: .actionable, control: .toggle)
            ]),
            group("network.service", "外部连接与诊断", [
                read("network.baseURL", "Cloudflare 模型中继", "显示 AetherisCloudAccount 使用的真实 base URL；不显示会话令牌。", "cloud"),
                read("network.modelProfiles", "已配置模型网关", "列出模型 profile 的 host/baseURL 摘要，不显示 API Key。", "server.rack"),
                read("network.diagnose", "运行诊断", "仅在点击后向真实中继 /v1/health 发起一次 GET；未点击时显示“未运行诊断”。", "stethoscope", availability: .actionable, control: .button)
            ]),
            group("network.proxy", "代理", [
                read("network.systemProxy", "跟随系统", "URLSession 使用 macOS 系统代理配置；此处只读，不声称自定义代理已生效。", "network"),
                soon("network.customProxy", "自定义代理", "没有独立代理配置与连接验证。", "slider.horizontal.3", "自定义代理当前不支持。", control: .picker),
                soon("network.save", "保存代理配置", "没有可保存的自定义网络配置。", "square.and.arrow.down", "自定义代理保存当前不支持。", control: .button)
            ])
        ]),

        descriptor(.playground, "QQQ 游乐场说明与入口；不放置无响应的演示按钮。", "侧栏入口",
                   ["QQQ", "游乐场", "Playground", "游戏"], [
            group("playground.main", "QQQ 游乐场", [
                soon("playground.open", "打开游乐场", "没有 QQQ 游乐场服务、演示内容或账号体系。", "gamecontroller", "QQQ 游乐场当前不可用。", control: .button)
            ])
        ]),

        descriptor(.research, "Aetheris 研究方向、项目同步与学科能力边界。", "Aetheris 保留",
                   ["研究领域", "学科", "项目", "research", "化学", "材料"], [
            group("research.field", "默认研究领域", [
                read("research.default", "研究方向", "仅作为新项目说明文本，不限制工具或跨学科研究。", "book", availability: .actionable, control: .textField)
            ]),
            group("research.project", "应用到当前项目", [
                read("research.apply", "同步到项目", "把默认方向写入所选真实项目。", "folder.badge.gearshape", availability: .actionable, control: .button)
            ])
        ]),

        descriptor(.workspace, "工作区名称、真实目录、最近工作区与资料位置。", "Aetheris 保留",
                   ["工作区", "目录", "最近", "Papers", "Datasets", "Runs", "Missions", "切换"], [
            group("workspace.current", "当前文件夹", [
                read("workspace.name", "工作区名称", "保存在当前 workspace.json。", "folder", availability: .actionable, control: .textField),
                read("workspace.reveal", "在 Finder 中显示", "在 Finder 中打开当前真实支持目录。", "folder", availability: .actionable, control: .button),
                read("workspace.switch", "选择并切换工作区", "切换前确认保存；正在执行的任务会被取消，不会复制当前文件。", "arrow.triangle.2.circlepath", availability: .actionable, control: .button)
            ]),
            group("workspace.recent", "最近工作区", [
                read("workspace.recents", "最近打开", "来自 WorkspaceManager 的真实最近目录；当前目录会明确标记。", "clock")
            ])
        ]),

        descriptor(.execution, "研究笔记、固定脚本、路径、密钥与网络的真实安全边界。", "Aetheris 保留",
                   ["执行", "安全", "权限", "审批", "路径", "Keychain", "MCP", "Shell", "沙箱"], [
            group("execution.boundary", "当前安全边界", [
                read("execution.notes", "研究笔记审批", "每次写入可按当前审批模式请求确认；拒绝或取消不写入。", "note.text"),
                read("execution.analysis", "固定科研分析", "CSV 统计与 RDKit 分子描述符按操作批准，只接受数据参数，不修改原始数据。", "chart.bar"),
                read("execution.paths", "工作区路径限制", "拒绝绝对路径替换、目录逃逸和越界符号链接。", "folder.badge.lock"),
                read("execution.keychain", "API Key 存储", "仅保存于 macOS Keychain，不写入工作区 JSON。", "key"),
                read("execution.network", "模型网络请求", "只发送到已配置服务商；远程 HTTP 默认拒绝，loopback 可用于本地服务。", "network")
            ]),
            group("execution.unavailable", "当前不可用或未验证", [
                soon("execution.shell", "终端 / Shell", "不执行模型生成的任意命令，也不提供交互式终端。", "terminal", "任意 Shell 当前不可用。", control: .none),
                soon("execution.dependencies", "自定义 Python / 依赖安装", "不能运行任意脚本或 pip/conda 安装。", "shippingbox", "自定义依赖当前不可用。", control: .none),
                read("execution.literature", "文献联网检索", "Crossref 只检索公开题录，查询外发前按设置批准，不自动下载 PDF。", "books.vertical"),
                soon("execution.mcp", "MCP / 第三方插件", "没有完整 MCP 运行时与插件安装。", "puzzlepiece", "MCP 与第三方插件当前不可用。", control: .none),
                read("execution.sandbox", "操作系统级沙箱", "固定脚本仍是本机进程，可访问当前用户有权读取的文件；不是强隔离沙箱。", "exclamationmark.triangle")
            ])
        ]),

        descriptor(.runtime, "Python、RDKit、LaTeX、幻灯片与代码执行环境的真实检测状态。", "Aetheris 保留",
                   ["运行环境", "Python", "RDKit", "LaTeX", "XeLaTeX", "PPTX", "Keynote", "检测"], [
            group("runtime.python", "科研执行运行时", [
                read("runtime.detect", "Python 与 RDKit 检测", "调用现有 PythonRuntimeDetector 重新检测本机 python3 与 RDKit。", "terminal", availability: .actionable, control: .button),
                read("runtime.fixedScripts", "固定分析脚本", "只运行随 Aetheris 打包的 CSV 统计与分子描述符脚本；子进程不继承 API Key。", "doc.text")
            ]),
            group("runtime.export", "报告与演示", [
                read("runtime.latex", "LaTeX", "报告导出使用 XeLaTeX + xeCJK；不可用时保留 .tex 并明确标记 PDF 未编译。", "doc.richtext"),
                read("runtime.pptx", "幻灯片", "使用 python-pptx；Keynote 导出仅在安装 Keynote 的 Mac 上可用。", "rectangle.on.rectangle")
            ])
        ]),

        descriptor(.browser, "任务浏览器、本地网站与网页来源的真实边界。", "Aetheris 保留",
                   ["浏览器", "网页", "Chrome", "来源", "URL", "browser"], [
            group("browser.task", "任务浏览器", [
                read("browser.description", "右侧任务浏览器", "查看任务生成的本地网站与经批准的网页；不内置自动登录或绕过验证码。", "globe"),
                read("browser.local", "本地文件访问", "仅加载任务允许目录中的本地资源；远程脚本与越界导航受安全策略限制。", "folder.badge.lock"),
                read("browser.system", "系统浏览器", "需要登录的站点由用户在系统浏览器中完成；设置页不保存浏览凭据。", "safari")
            ])
        ]),

        descriptor(.about, "版本、签名校验、更新通道与高级 feed 设置。", "Aetheris 保留",
                   ["关于", "更新", "版本", "feed", "签名", "内测", "about"], [
            group("about.version", "版本与更新", [
                read("about.current", "当前版本", "来自 Bundle / AppUpdateManager 的真实版本与构建信息。", "info.circle"),
                read("about.update", "检查更新", "内测期发布暂停；正式通道保留 SHA-256 与签名校验。", "arrow.triangle.2.circlepath", availability: .actionable, control: .button),
                read("about.feed", "更新清单地址", "仅在非发布暂停状态可编辑高级 feed。", "link", availability: .actionable, control: .textField)
            ])
        ])
    ]

    static let pagesByID: [String: SettingsPageDescriptor] = {
        Dictionary(uniqueKeysWithValues: pages.map { ($0.section.rawValue, $0) })
    }()

    static func page(_ section: AetherisSettingsSection) -> SettingsPageDescriptor? {
        pagesByID[section.rawValue]
    }

    static func feature(_ id: String) -> SettingsFeature? {
        for page in pages {
            for group in page.groups {
                if let feature = group.features.first(where: { $0.id == id }) { return feature }
            }
        }
        return nil
    }

    static func search(_ query: String) -> [SettingsSearchResult] {
        let tokens = query
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .split(whereSeparator: { $0.isWhitespace })
            .map(String.init)
        guard !tokens.isEmpty else { return [] }

        var results: [SettingsSearchResult] = []
        for page in pages {
            let pageText = searchableText(
                page.title, page.subtitle, page.section.group, page.section.rawValue,
                page.reference, page.keywords.joined(separator: " ")
            )
            if matches(tokens, pageText) {
                results.append(SettingsSearchResult(
                    section: page.section,
                    groupTitle: nil,
                    featureID: nil,
                    title: page.title,
                    detail: page.subtitle
                ))
            }
            for group in page.groups {
                for feature in group.features {
                    let text = searchableText(
                        page.title, group.title, feature.title, feature.detail,
                        feature.id, feature.reason ?? "", feature.keywords.joined(separator: " ")
                    )
                    guard matches(tokens, text) else { continue }
                    results.append(SettingsSearchResult(
                        section: page.section,
                        groupTitle: group.title,
                        featureID: feature.id,
                        title: feature.title,
                        detail: feature.detail
                    ))
                }
            }
        }
        return results
    }

    static func sections(matching query: String) -> [AetherisSettingsSection] {
        var seen = Set<AetherisSettingsSection>()
        return search(query).compactMap { result in
            seen.insert(result.section).inserted ? result.section : nil
        }
    }

    private static func matches(_ tokens: [String], _ text: String) -> Bool {
        tokens.allSatisfy { text.contains($0) }
    }

    private static func searchableText(_ parts: String...) -> String {
        parts.joined(separator: " ").lowercased()
    }

    private static func descriptor(
        _ section: AetherisSettingsSection,
        _ subtitle: String,
        _ reference: String,
        _ keywords: [String],
        _ groups: [SettingsFeatureGroup]
    ) -> SettingsPageDescriptor {
        SettingsPageDescriptor(section: section, subtitle: subtitle, reference: reference, keywords: keywords, groups: groups)
    }

    private static func group(_ id: String, _ title: String, _ features: [SettingsFeature]) -> SettingsFeatureGroup {
        SettingsFeatureGroup(id: id, title: title, features: features)
    }

    private static func read(
        _ id: String,
        _ title: String,
        _ detail: String,
        _ symbol: String,
        availability: SettingsAvailability = .readOnly,
        reason: String? = nil,
        control: SettingsControlKind = .status,
        keywords: [String] = []
    ) -> SettingsFeature {
        SettingsFeature(
            id: id, title: title, detail: detail, symbol: symbol,
            availability: availability, reason: reason, control: control, keywords: keywords
        )
    }

    private static func soon(
        _ id: String,
        _ title: String,
        _ detail: String,
        _ symbol: String,
        _ reason: String,
        control: SettingsControlKind
    ) -> SettingsFeature {
        read(id, title, detail, symbol, availability: .unavailable, reason: reason, control: control)
    }
}

struct AccountPresentation: Equatable {
    enum Mode: String, Equatable {
        case local
        case cloud
    }

    let mode: Mode
    let displayName: String
    let detail: String
    let plan: String
    let credits: Int?
    let showsCredits: Bool
    let canLogout: Bool

    static func make(
        user: CloudUser?,
        localDisplayName: String = "本地研究者",
        credits: Int? = nil,
        creditsKnown: Bool = true
    ) -> AccountPresentation {
        if let user {
            let name = user.displayName?.trimmingCharacters(in: .whitespacesAndNewlines)
            let effectiveName = name?.isEmpty == false ? name! : user.email
            let effectiveCredits = creditsKnown ? (credits ?? user.credits) : nil
            return AccountPresentation(
                mode: .cloud,
                displayName: effectiveName,
                detail: user.email,
                plan: "Aetheris 云端账户",
                credits: effectiveCredits,
                showsCredits: effectiveCredits != nil,
                canLogout: true
            )
        }
        let localName = localDisplayName.trimmingCharacters(in: .whitespacesAndNewlines)
        return AccountPresentation(
            mode: .local,
            displayName: localName.isEmpty ? "本地研究者" : localName,
            detail: "数据保存在这台 Mac",
            plan: "本地模式 · 内测免费",
            credits: nil,
            showsCredits: false,
            canLogout: false
        )
    }
}

struct NeedsMeItem: Identifiable, Equatable {
    enum Kind: String, Equatable {
        case approval
        case failedRun
        case interruptedRun
        case waitingMission
    }

    let id: String
    let kind: Kind
    let title: String
    let detail: String
    let date: Date?
    let conversationID: UUID?
}

struct NeedsMeSummary: Equatable {
    var items: [NeedsMeItem]
    var approvalCount: Int
    var failedCount: Int
    var interruptedCount: Int
    var waitingMissionCount: Int

    static let empty = NeedsMeSummary(
        items: [], approvalCount: 0, failedCount: 0, interruptedCount: 0, waitingMissionCount: 0
    )
}

enum NeedsMeBuilder {
    static func build(
        runs: [AgentRunRecord],
        missions: [ResearchMission],
        settings: WorkspaceSettings
    ) -> NeedsMeSummary {
        guard settings.needsMeEnabled else { return .empty }
        var items: [NeedsMeItem] = []
        var approvals = 0
        var failures = 0
        var interruptions = 0
        var waiting = 0

        if settings.needsMeShowApprovals {
            for run in runs {
                let events = run.sortedEvents
                var resolved = Set<String>()
                var required: [String: AgentRunEvent] = [:]
                for event in events {
                    if event.kind == AgentRunEvent.Kind.approvalResolved,
                       let toolCallID = event.toolCallID {
                        resolved.insert(toolCallID)
                    }
                    guard event.kind == AgentRunEvent.Kind.approvalRequired else { continue }
                    let callID = event.toolCallID ?? event.id.uuidString
                    required[callID] = event
                }
                for (callID, event) in required where !resolved.contains(callID) {
                    approvals += 1
                    items.append(NeedsMeItem(
                        id: "approval:\(run.id.uuidString):\(callID)",
                        kind: .approval,
                        title: event.title.isEmpty ? "等待批准" : event.title,
                        detail: event.detail.isEmpty ? "有一项研究操作等待你确认。" : event.detail,
                        date: event.date,
                        conversationID: run.conversationID
                    ))
                }
            }
        }

        if settings.needsMeShowFailedRuns {
            for run in runs where run.status == .failed {
                failures += 1
                items.append(NeedsMeItem(
                    id: "failed:\(run.id.uuidString)",
                    kind: .failedRun,
                    title: "运行失败",
                    detail: run.errorSummary?.isEmpty == false ? run.errorSummary! : "查看运行记录中的错误与已保存结果。",
                    date: run.finishedAt ?? run.startedAt,
                    conversationID: run.conversationID
                ))
            }
        }

        if settings.needsMeShowInterruptedRuns {
            for run in runs where run.status == .interrupted {
                interruptions += 1
                items.append(NeedsMeItem(
                    id: "interrupted:\(run.id.uuidString)",
                    kind: .interruptedRun,
                    title: "运行已中断",
                    detail: run.errorSummary?.isEmpty == false ? run.errorSummary! : "App 退出或重启导致运行中断；可检查已保存结果。",
                    date: run.finishedAt ?? run.startedAt,
                    conversationID: run.conversationID
                ))
            }
        }

        if settings.needsMeShowWaitingMissions {
            for mission in missions where mission.status == .waiting {
                waiting += 1
                items.append(NeedsMeItem(
                    id: "mission:\(mission.id.uuidString)",
                    kind: .waitingMission,
                    title: mission.pauseReason?.displayName ?? "任务等待决策",
                    detail: mission.pauseMessage?.isEmpty == false ? mission.pauseMessage! : mission.question,
                    date: mission.updatedAt,
                    conversationID: mission.conversationID
                ))
            }
        }

        items.sort { ($0.date ?? .distantPast) > ($1.date ?? .distantPast) }
        return NeedsMeSummary(
            items: items,
            approvalCount: approvals,
            failedCount: failures,
            interruptedCount: interruptions,
            waitingMissionCount: waiting
        )
    }
}
