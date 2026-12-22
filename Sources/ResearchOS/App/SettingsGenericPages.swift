import SwiftUI
import AppKit

/// Renders the complete reference information architecture for pages whose
/// backends are not part of R5. Specialized pages own their real controls.
struct SettingsGenericCatalogPage: View {
    let section: AetherisSettingsSection
    @Environment(\.settingsCatalogMetrics) private var metrics

    var body: some View {
        if let descriptor = SettingsCatalog.page(section) {
            SettingsScrollPage(section: section, subtitle: descriptor.subtitle) {
                if section == .hooks {
                    SettingsGroupCard("配置概览") {
                        SettingsRow(
                            icon: "anchor",
                            title: "已配置的 Hooks：\(metrics["hooks.count"] ?? "0")",
                            detail: "仅统计当前工作区 hooks.json 与 .aetheris/hooks.json 中可解析的处理器；时间线事件不是用户 Hooks。",
                            showsDivider: false
                        ) {
                            Text("只读").font(.system(size: 10)).foregroundStyle(CodexTheme.secondary)
                        }
                    }
                }
                ForEach(descriptor.groups) { group in
                    SettingsGroupCard(group.title) {
                        ForEach(Array(group.features.enumerated()), id: \.element.id) { index, feature in
                            GenericFeatureRow(
                                feature: feature,
                                metric: metrics[feature.id],
                                showsDivider: index < group.features.count - 1
                            )
                            .id(feature.id)
                        }
                    }
                }
                Text("参考基线：附录 A · \(descriptor.reference)")
                    .font(.system(size: 9.5))
                    .foregroundStyle(CodexTheme.tertiary)
            }
        } else {
            SettingsEmptyState(symbol: "questionmark", title: "页面未注册", detail: "请返回设置目录并选择其他页面。")
        }
    }
}

private struct GenericFeatureRow: View {
    let feature: SettingsFeature
    let metric: String?
    let showsDivider: Bool

    var body: some View {
        SettingsRow(feature: feature, showsDivider: showsDivider) {
            if let metric {
                SettingsReadOnlyValue(text: metric)
            } else {
                accessory
            }
        }
    }

    @ViewBuilder
    private var accessory: some View {
        if feature.availability == .unavailable {
            switch feature.control {
            case .toggle:
                SettingsUnavailableToggle(reason: feature.reason ?? "该功能当前不支持。")
            case .button:
                SettingsUnavailableButton(title: "当前不可用", reason: feature.reason ?? "该功能当前不支持。")
            case .picker:
                Picker("", selection: .constant("未接入")) {
                    Text("未接入").tag("未接入")
                }
                .labelsHidden()
                .frame(width: 120)
                .controlSize(.small)
                .disabled(true)
                .help(feature.reason ?? "该功能当前不支持。")
            case .textField:
                TextField(feature.title, text: .constant(""))
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 190)
                    .controlSize(.small)
                    .disabled(true)
                    .help(feature.reason ?? "该功能当前不支持。")
            case .textEditor:
                TextEditor(text: .constant(""))
                    .font(.system(size: 10))
                    .frame(width: 230, height: 72)
                    .disabled(true)
                    .help(feature.reason ?? "该功能当前不支持。")
            case .status, .none:
                Text("未接入")
                    .font(.system(size: 9.5))
                    .foregroundStyle(CodexTheme.tertiary)
            }
        } else if feature.availability == .actionable {
            switch feature.control {
            case .button:
                // Specialized pages replace actionable catalog rows. This is a
                // safe fallback rather than a button with an empty action.
                Text("请使用专用页面操作")
                    .font(.system(size: 9.5))
                    .foregroundStyle(CodexTheme.tertiary)
            default:
                EmptyView()
            }
        } else {
            EmptyView()
        }
    }
}

// MARK: - Appearance (fully migrated real controls)

struct SettingsAppearancePage: View {
    @Environment(WorkspaceStore.self) private var store

    var body: some View {
        @Bindable var store = store
        SettingsScrollPage(section: .appearance, subtitle: "主题、密度、字号与减少动态立即应用并保存在当前工作区。") {
            SettingsGroupCard("主题") {
                SettingsRow(icon: "globe", title: "语言", detail: "当前仅提供简体中文界面。") {
                    Text("简体中文").font(.system(size: 10.5)).foregroundStyle(CodexTheme.secondary)
                }
                SettingsRow(icon: "circle.lefthalf.filled", title: "明暗模式", detail: "跟随系统、深色或浅色；设置窗口与主工作台共用同一主题。") {
                    Picker("", selection: $store.settings.appearance) {
                        ForEach(AppearanceMode.allCases) { Text($0.rawValue).tag($0) }
                    }
                    .labelsHidden().pickerStyle(.segmented).frame(width: 210).controlSize(.small)
                }
                SettingsRow(icon: "circle.righthalf.filled", title: "对比度", detail: "调整自定义主题中的次级文字与分隔线；范围 0.8–1.2。", showsDivider: false) {
                    Text(String(format: "%.2f", store.settings.customTheme.contrast))
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(CodexTheme.secondary)
                }
            }
            SettingsGroupCard("阅读与动效") {
                SettingsRow(icon: "rectangle.compress.vertical", title: "界面密度", detail: "舒适或紧凑，影响侧栏行高与信息密度。") {
                    Picker("", selection: $store.settings.density) {
                        ForEach(InterfaceDensity.allCases) { Text($0.rawValue).tag($0) }
                    }
                    .labelsHidden().pickerStyle(.segmented).frame(width: 170).controlSize(.small)
                }
                SettingsRow(icon: "textformat.size", title: "正文字号", detail: "10–16 pt；旧工作区中的越界值会自动夹取到安全范围。") {
                    HStack(spacing: 9) {
                        Slider(value: $store.settings.fontSize, in: 10...16, step: 0.5).frame(width: 145)
                        Text("\(store.settings.fontSize, specifier: "%.1f") pt")
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(CodexTheme.secondary).frame(width: 48)
                    }
                }
                SettingsRow(icon: "tortoise", title: "减少动态效果", detail: "关闭非必要悬停与过渡动画。") {
                    Toggle("", isOn: $store.settings.reducedMotion).labelsHidden().toggleStyle(.switch).controlSize(.small)
                }
                SettingsRow(icon: "macwindow", title: "旧版桌面研究网格", detail: "仅影响保留的旧版桌面 Shell，不改变当前 Aetheris 工作台。") {
                    Toggle("", isOn: $store.settings.showsDesktopGrid).labelsHidden().toggleStyle(.switch).controlSize(.small)
                }
                SettingsRow(icon: "square.grid.2x2", title: "旧版桌面信息组件", detail: "仅影响兼容保留的桌面组件。", showsDivider: false) {
                    Toggle("", isOn: $store.settings.showsDesktopWidgets).labelsHidden().toggleStyle(.switch).controlSize(.small)
                }
            }
            SettingsGroupCard("自定义主题") {
                ThemeStudioView(settings: $store.settings)
                    .padding(.horizontal, 14).padding(.bottom, 14)
            }
        }
    }
}

// MARK: - Research

struct SettingsResearchPage: View {
    @Environment(WorkspaceStore.self) private var store
    @State private var selectedProjectID: UUID?

    var body: some View {
        @Bindable var store = store
        SettingsScrollPage(section: .research, subtitle: "用自由文本描述研究领域，不限制跨学科工具。") {
            SettingsGroupCard("默认研究领域") {
                SettingsRow(icon: "book", title: "研究方向", detail: "仅作为新项目说明与上下文，不限制检索、数据、代码与交付能力。", showsDivider: false) {
                    TextField("例如：交叉学科 / 材料 + 计算", text: $store.settings.researchField)
                        .textFieldStyle(.roundedBorder).frame(width: 230).controlSize(.small)
                }
            }
            SettingsGroupCard("应用到当前项目") {
                SettingsRow(icon: "folder", title: "选择项目", detail: "把默认研究方向写入所选真实项目，不修改论文或研究结论。") {
                    Picker("", selection: $selectedProjectID) {
                        Text("未选择").tag(UUID?.none)
                        ForEach(store.projects) { Text($0.name).tag(Optional($0.id)) }
                    }
                    .labelsHidden().frame(width: 190).controlSize(.small)
                    .onAppear { if selectedProjectID == nil { selectedProjectID = store.projects.first?.id } }
                }
                SettingsRow(icon: "square.and.pencil", title: "同步方向", detail: selectedProjectName, showsDivider: false) {
                    Button("写入当前项目") {
                        if let selectedProjectID { store.setResearchField(store.settings.researchField, forProjectID: selectedProjectID) }
                    }
                    .controlSize(.small).disabled(selectedProjectID == nil)
                }
            }
            SettingsGroupCard("学科能力边界") {
                SettingsRow(icon: "flask", title: "化学研究", detail: "RDKit 分子描述符可用于固定分析；完整反应、合成与文献工具当前不支持。") { Text("基础可用") }
                SettingsRow(icon: "function", title: "数学研究", detail: "公式识别、符号计算与证明节点当前不支持。", availability: .unavailable, reason: "数学专用工具当前不支持。") {
                    SettingsUnavailableButton(title: "未接入", reason: "公式识别与符号计算当前不支持。")
                }
                SettingsRow(icon: "atom", title: "物理 / 通用理工科", detail: "支持论文、数据集、笔记与 DAG 分析流程。") { Text("基础可用") }
                SettingsRow(icon: "books.vertical", title: "文科研究", detail: "可使用通用 PDF、文本与证据整理；没有专门的定性分析或引文风格后端。", showsDivider: false) { Text("通用能力") }
            }
        }
    }

    private var selectedProjectName: String {
        guard let selectedProjectID, let project = store.projects.first(where: { $0.id == selectedProjectID }) else {
            return "先选择一个项目。"
        }
        return "将“\(store.settings.researchField)”写入“\(project.name)”。"
    }
}

// MARK: - Workspace

struct SettingsWorkspacePage: View {
    @Environment(WorkspaceStore.self) private var store
    @Environment(WorkspaceManager.self) private var workspaceManager
    let onSwitch: (URL) -> Void

    var body: some View {
        @Bindable var store = store
        SettingsScrollPage(section: .workspace, subtitle: "资料、会话、工作流、Mission 与产物保存在当前工作区。") {
            SettingsGroupCard("当前文件夹") {
                SettingsRow(icon: "folder", title: "工作区名称", detail: "保存在当前 workspace.json。") {
                    TextField("工作区名称", text: $store.settings.workspaceName)
                        .textFieldStyle(.roundedBorder).frame(width: 190).controlSize(.small)
                }
                SettingsRow(icon: "externaldrive", title: "存储位置", detail: store.supportDirectory.path) {
                    SettingsCopyButton(text: store.supportDirectory.path, title: "复制路径")
                }
                SettingsRow(icon: "finder", title: "在 Finder 中显示", detail: "打开当前真实支持目录。") {
                    Button("Finder") { workspaceManager.revealInFinder() }.controlSize(.small)
                }
                SettingsRow(icon: "arrow.triangle.2.circlepath", title: "切换工作区", detail: "切换前确认保存；正在执行的任务会被取消。新工作区使用独立资料与会话，不复制当前文件。", showsDivider: false) {
                    Button("选择并切换…") { chooseWorkspace() }.controlSize(.small)
                }
            }
            SettingsGroupCard("目录结构") {
                workspacePath("Papers", "论文 PDF 副本")
                workspacePath("Datasets", "CSV / TSV 数据副本")
                workspacePath("Runs", "Agent 运行历史")
                workspacePath("Missions", "任务目录、记忆与产物")
                workspacePath("Artifacts", "工作流节点产物")
                workspacePath("Exports", "导出文件")
                workspacePath(".labcrew", "迁移与工作区身份元数据", showsDivider: false)
            }
            if !workspaceManager.recent.isEmpty {
                SettingsGroupCard("最近工作区") {
                    ForEach(Array(workspaceManager.recent.prefix(8).enumerated()), id: \.element.id) { index, item in
                        SettingsRow(icon: "clock", title: item.name, detail: item.url.path, showsDivider: index < min(8, workspaceManager.recent.count) - 1) {
                            if item.url == store.supportDirectory {
                                Text("当前").font(.system(size: 10)).foregroundStyle(CodexTheme.green)
                            } else {
                                Button("切换") { onSwitch(item.url) }.controlSize(.small)
                            }
                        }
                    }
                }
            }
            if workspaceManager.legacyDataExists {
                SettingsEmptyState(symbol: "clock.arrow.circlepath", title: "检测到旧版数据", detail: "可在欢迎页选择迁移；迁移只复制，不删除旧文件。")
            }
        }
    }

    private func workspacePath(_ name: String, _ detail: String, showsDivider: Bool = true) -> some View {
        SettingsRow(icon: "folder", title: name, detail: detail, showsDivider: showsDivider) { EmptyView() }
    }

    private func chooseWorkspace() {
        if let url = workspaceManager.chooseWorkspaceURL() { onSwitch(url) }
    }
}

// MARK: - Execution & runtime

struct SettingsExecutionPage: View {
    @Environment(WorkspaceStore.self) private var store
    @Environment(AgentStore.self) private var agentStore
    let runtime: AgentRuntime?
    let cloudAccount: CloudSessionCoordinator
    @State private var snapshots: [AgentWriteSnapshot] = []
    @State private var showingRestoreConfirmation: AgentWriteSnapshot?
    @State private var showingDefaultRulesConfirmation = false
    @State private var trustNotice: String?
    @State private var showingTrustNotice = false
    @State private var macOSPermissionCheck = 0

    var body: some View {
        @Bindable var store = store
        SettingsScrollPage(section: .execution, subtitle: "统一管理 Agent 授权、临时信任、文件快照、macOS 权限与云端连接；未验证的状态不会显示为正常。") {
            SettingsGroupCard("信任与连接中心") {
                SettingsRow(icon: "sparkles", title: "Agent 授权模式", detail: AgentTrustMode.smart.detail) {
                    Picker("授权模式", selection: $store.settings.agentPermissions.trustMode) {
                        ForEach(AgentTrustMode.allCases) { mode in
                            Text(mode.title).tag(mode)
                        }
                    }
                    .labelsHidden().frame(width: 112).controlSize(.small)
                    .onChange(of: store.settings.agentPermissions.trustMode) { _, _ in store.save() }
                }
                SettingsRow(icon: "folder.badge.person.crop", title: "当前工作区", detail: store.settings.workspaceName) {
                    Text("仅当前目录").font(.system(size: 9.5)).foregroundStyle(CodexTheme.secondary)
                }
                SettingsRow(
                    icon: "clock.badge.checkmark",
                    title: "本任务临时授权",
                    detail: runtime == nil
                        ? "独立窗口未连接主运行时；请从主窗口打开信任中心。"
                        : (runtime?.taskPermissionsPaused == true
                            ? "已暂停；所有临时授权已清空，恢复后也需重新批准。"
                            : "\(runtime?.activeTaskPermissionGrantCount ?? 0) 条生效中；仅保存在内存，取消任务或重启后失效。")
                ) {
                    HStack(spacing: 7) {
                        if runtime?.taskPermissionsPaused == true {
                            Button("恢复") { runtime?.resumeTaskPermissions(); refreshSnapshots() }
                                .controlSize(.small)
                        }
                        Button("暂停并清空") {
                            runtime?.pauseAllTaskPermissions()
                            refreshSnapshots()
                        }
                        .controlSize(.small)
                        .disabled(runtime == nil || runtime?.taskPermissionsPaused == true)
                    }
                }
                SettingsRow(icon: "checkmark.shield", title: "待处理审批", detail: "需要你核对的工具与浏览器操作；危险操作只能逐次确认。") {
                    Text("\(runtime?.pendingApprovals.count ?? 0) 项")
                        .font(.system(size: 10.5)).foregroundStyle((runtime?.pendingApprovals.isEmpty ?? true) ? CodexTheme.secondary : CodexTheme.orange)
                }
                SettingsRow(icon: "externaldrive.badge.timemachine", title: "自动写入快照", detail: "单文件最多 2 MB；每工作区保留最近 50 份且总计不超过 50 MB。恢复前校验文件哈希，外部改动不会被覆盖。", showsDivider: false) {
                    Button("刷新") { refreshSnapshots() }.controlSize(.small)
                }
                ForEach(runtime?.taskPermissionGrantDetails ?? []) { grant in
                    HStack(spacing: 8) {
                        Image(systemName: grant.capability.icon).frame(width: 16)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("\(grant.capability.title) · \(grant.targetTitle)")
                                .font(.system(size: 9, design: .monospaced)).lineLimit(1)
                            Text("会话 \(grant.conversationID.uuidString.prefix(8)) · 仅内存")
                                .font(.system(size: 8)).foregroundStyle(CodexTheme.tertiary)
                        }
                        Spacer()
                        Button("撤销") { runtime?.revokeTaskPermission(grant) }
                            .controlSize(.small)
                    }
                }
                if snapshots.isEmpty {
                    Text("尚无自动修改快照。普通文本覆盖只有在快照成功后才会自动执行。")
                        .font(.system(size: 9)).foregroundStyle(CodexTheme.tertiary)
                } else {
                    ForEach(snapshots.prefix(8)) { snapshot in
                        HStack(spacing: 8) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(snapshot.relativePath).font(.system(size: 9, design: .monospaced)).lineLimit(1)
                                Text("\(snapshot.createdAt.formatted(date: .abbreviated, time: .standard)) · \(snapshot.byteCount) bytes")
                                    .font(.system(size: 8)).foregroundStyle(CodexTheme.tertiary)
                            }
                            Spacer()
                            Button("恢复") { showingRestoreConfirmation = snapshot }
                                .controlSize(.small)
                        }
                    }
                    if snapshots.count > 8 {
                        Text("显示最近 8 份，共 \(snapshots.count) 份；旧快照会按限制自动清理。")
                            .font(.system(size: 8.5)).foregroundStyle(CodexTheme.tertiary)
                    }
                }
            }
            SettingsGroupCard("macOS 权限 · 只读诊断") {
                Text("这里不会主动发起授权请求。辅助功能与屏幕录制显示系统查询结果；自动化、完全磁盘访问和文件访问没有统一可靠的只读状态时会标为未知。")
                    .font(.system(size: 9)).foregroundStyle(CodexTheme.secondary).fixedSize(horizontal: false, vertical: true)
                trustPermissionRow(
                    icon: "accessibility", title: "辅助功能",
                    status: AXIsProcessTrusted() ? .granted : .notGranted,
                    pane: "Accessibility"
                )
                trustPermissionRow(
                    icon: "rectangle.inset.filled.on.rectangle", title: "屏幕录制",
                    status: CGPreflightScreenCaptureAccess() ? .granted : .notGranted,
                    pane: "ScreenCapture"
                )
                trustPermissionRow(
                    icon: "app.connected.to.app.below.fill", title: "自动化 / Apple Events",
                    status: .unknown, pane: "Automation"
                )
                trustPermissionRow(
                    icon: "externaldrive.badge.lock", title: "完全磁盘与文件访问",
                    status: .unknown, pane: "FullDiskAccess"
                )
                SettingsRow(icon: "bell", title: "通知", detail: "打开 macOS 通知设置；应用内待处理审批仍显示在“需要我”。", showsDivider: false) {
                    Button("通知设置") { SettingsDiagnostics.openNotificationSettings() }
                        .controlSize(.small)
                }
                Button("重新检测") { macOSPermissionCheck += 1 }.controlSize(.small)
                    .id(macOSPermissionCheck)
            }
            SettingsGroupCard("云端与模型连接") {
                SettingsRow(icon: "cloud", title: "Aetheris 账户 / Cloudflare 中继", detail: cloudConnectionDetail) {
                    Text(cloudConnectionStatus).font(.system(size: 9.5)).foregroundStyle(cloudConnectionColor)
                }
                SettingsRow(icon: "cpu", title: "模型配置与密钥", detail: "\(agentStore.snapshot.profiles.count) 个已保存模型配置。此处不批量读取 Keychain，也不把未测试的网络连接标为有效。") {
                    Button("管理模型") { NotificationCenter.default.post(name: .labCrewShowSettings, object: AetherisSettingsSection.models) }
                        .controlSize(.small)
                }
                SettingsRow(icon: "point.3.connected.trianglepath.dotted", title: "GitHub / Cloudflare 账户授权", detail: "当前应用没有已连接的 GitHub 或独立 Cloudflare 账户授权；不会把本机 gh/cloudflared 登录状态推断为应用授权。") {
                    Text("未配置").font(.system(size: 9.5)).foregroundStyle(CodexTheme.tertiary)
                }
                SettingsRow(icon: "globe", title: "浏览器站点", detail: "站点授权按域名保存在上方规则中；登录、验证码和密码框始终由你手动处理。", showsDivider: false) {
                    Text("按域名").font(.system(size: 9.5)).foregroundStyle(CodexTheme.secondary)
                }
            }
            SettingsGroupCard("Agent 高级规则 · 能力 × 作用域 × 授权") {
                HStack {
                    Text("持久规则与默认模式")
                        .font(.system(size: 10, weight: .semibold))
                    Spacer()
                    Button("恢复默认规则") { showingDefaultRulesConfirmation = true }
                        .controlSize(.small)
                }
                Text("作用于普通 Agent 对话；Mission/Workflow 沿用各自既有审批。拒绝规则和硬性保护最优先；同一位置最长子目录规则优先，同一路径 deny 优先。智能模式仅自动执行普通读取、新文件/单文件小补丁（先快照）、窄范围元数据命令和被动页面观察。删除、移动、批量修改、工作区外引用、敏感文件、任意脚本/安装/联网、交互提交和外发数据仍需确认。网络“工作区”表示内置研究服务（Crossref / 知网），网站“指定域名”不会扩大为全部网站。")
                    .font(.system(size: 9.5))
                    .foregroundStyle(CodexTheme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                ForEach(AgentCapability.allCases) { capability in
                    AgentPermissionRow(
                        capability: capability,
                        rules: $store.settings.agentPermissions.rules
                    ) {
                        store.save()
                    }
                }
                if !store.settings.agentPermissions.auditEvents.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("最近授权事件").font(.system(size: 10, weight: .semibold))
                        ForEach(store.settings.agentPermissions.auditEvents.suffix(6).reversed()) { event in
                            Text("\(event.at.formatted(date: .omitted, time: .standard)) · \(event.capability.title) · \(event.decision.title) · \(event.reason)")
                                .font(.system(size: 8.5))
                                .foregroundStyle(CodexTheme.tertiary)
                                .lineLimit(2)
                        }
                        Text("共保留 \(store.settings.agentPermissions.auditEvents.count) 条本地授权审计（最多 1,000 条）。")
                            .font(.system(size: 8.5)).foregroundStyle(CodexTheme.tertiary)
                    }
                    .padding(.top, 5)
                }
            }
            SettingsGroupCard("当前安全边界") {
                boundary("note.text", "研究笔记审批", "按当前审批模式在写入前显示草稿、目标项目与一次性批准。")
                boundary("chart.bar", "固定科研分析", "CSV 统计与 RDKit 分子描述符按操作批准；原始数据不被修改。")
                boundary("folder.badge.lock", "工作区路径限制", "资料读取和任务目录校验拒绝绝对路径替换、.. 逃逸与越界符号链接。")
                boundary("key", "API Key 存储", "模型密钥仅保存于 macOS Keychain，不写入工作区 JSON。")
                boundary("network", "模型网络请求", "只发送到已配置服务商；远程 HTTP 默认拒绝，loopback 可用于本地服务。", showsDivider: false)
            }
            SettingsGroupCard("当前不可用或未验证") {
                unavailable("terminal", "终端 / Shell", "不执行模型生成的任意命令，也不提供交互式终端。", "任意 Shell 当前不可用。")
                unavailable("shippingbox", "自定义 Python / 依赖安装", "不能运行任意脚本或 pip/conda 安装；MATLAB 适配器也未接入。", "自定义依赖当前不可用。")
                boundary("books.vertical", "文献联网检索", "Crossref 只检索公开题录；查询外发前按设置批准，不自动下载 PDF。")
                unavailable("puzzlepiece", "MCP / 第三方插件", "没有完整 MCP 运行时与插件安装。", "MCP 与第三方插件当前不可用。")
                boundary("exclamationmark.triangle", "操作系统级沙箱", "固定脚本仍是本机进程而非强隔离；可访问当前用户有权读取的文件，逐次批准不等于完整文件系统或网络隔离。", showsDivider: false)
            }
        }
        .onAppear { refreshSnapshots() }
        .confirmationDialog(
            "恢复这份写入前快照？",
            isPresented: Binding(
                get: { showingRestoreConfirmation != nil },
                set: { if !$0 { showingRestoreConfirmation = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("恢复原文", role: .destructive) {
                guard let snapshot = showingRestoreConfirmation else { return }
                do {
                    try runtime?.restoreWriteSnapshot(snapshot)
                    trustNotice = "已恢复 \(snapshot.relativePath) 的写入前内容。"
                } catch {
                    trustNotice = error.localizedDescription
                }
                showingRestoreConfirmation = nil
                refreshSnapshots()
                showingTrustNotice = true
            }
            Button("取消", role: .cancel) { showingRestoreConfirmation = nil }
        } message: {
            Text("只会在当前文件仍匹配该次自动修改后的哈希时恢复；若文件又被其他操作修改，将拒绝覆盖。")
        }
        .confirmationDialog(
            "恢复默认权限规则？",
            isPresented: $showingDefaultRulesConfirmation,
            titleVisibility: .visible
        ) {
            Button("恢复默认", role: .destructive) {
                store.settings.agentPermissions.rules = AgentPermissionSettings.defaultRules
                store.settings.agentPermissions.trustMode = AgentPermissionSettings.defaultTrustMode
                store.save()
                trustNotice = "已恢复默认规则与逐次确认模式；审计、快照和当前临时授权未删除。"
                showingTrustNotice = true
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("这会移除当前工作区的持久允许/拒绝规则及指定网站例外。任务临时授权和写入快照不受影响。")
        }
        .alert("信任中心", isPresented: $showingTrustNotice) {
            Button("知道了", role: .cancel) {}
        } message: {
            Text(trustNotice ?? "")
        }
    }

    private func refreshSnapshots() {
        snapshots = runtime?.writeSnapshots() ?? []
    }

    private var cloudConnectionStatus: String {
        switch cloudAccount.state {
        case .signedIn: "已登录"
        case .restoring: "检测中"
        case .signedOut: "未登录"
        case .unavailable: "暂时无法验证"
        case .needsReauthentication: "需重新登录"
        }
    }

    private var cloudConnectionDetail: String {
        switch cloudAccount.state {
        case .signedIn:
            return "\(cloudAccount.user?.email ?? "云端会话有效")；访问令牌到期前会尝试静默刷新，网络或 5xx 错误不会清除登录态。"
        case .restoring:
            return "正在恢复会话；不会把暂时无法连接当作退出登录。"
        case .signedOut:
            return "本地模型可独立使用；需要云端中继时再登录，不强制授权。"
        case .unavailable(let message):
            return "登录态已保留，但当前无法完成验证：\(message)"
        case .needsReauthentication(let message):
            return "云端明确要求重新认证：\(message)"
        }
    }

    private var cloudConnectionColor: Color {
        switch cloudAccount.state {
        case .signedIn: CodexTheme.green
        case .restoring, .unavailable: CodexTheme.orange
        case .needsReauthentication: .red
        case .signedOut: CodexTheme.tertiary
        }
    }

    @MainActor
    private enum TrustPermissionStatus {
        case granted, notGranted, unknown
        var title: String {
            switch self {
            case .granted: "已授权"
            case .notGranted: "未授权"
            case .unknown: "未知"
            }
        }
        var color: Color {
            switch self {
            case .granted: CodexTheme.green
            case .notGranted: CodexTheme.orange
            case .unknown: CodexTheme.tertiary
            }
        }
    }

    private func trustPermissionRow(
        icon: String,
        title: String,
        status: TrustPermissionStatus,
        pane: String,
        showsDivider: Bool = true
    ) -> some View {
        SettingsRow(
            icon: icon,
            title: title,
            detail: status == .unknown
                ? "系统没有提供统一的只读状态；请在系统设置中核对。"
                : "状态来自当前系统查询；修改后可重新检测。",
            showsDivider: showsDivider
        ) {
            HStack(spacing: 7) {
                Text(status.title).font(.system(size: 9.5)).foregroundStyle(status.color)
                Button("系统设置") { SettingsDiagnostics.openPrivacySettings(pane) }
                    .controlSize(.small)
            }
        }
    }

    private func boundary(_ icon: String, _ title: String, _ detail: String, showsDivider: Bool = true) -> some View {
        SettingsRow(icon: icon, title: title, detail: detail, showsDivider: showsDivider) {
            Text("真实边界").font(.system(size: 9.5)).foregroundStyle(CodexTheme.green)
        }
    }

    private func unavailable(_ icon: String, _ title: String, _ detail: String, _ reason: String) -> some View {
        SettingsRow(icon: icon, title: title, detail: detail, availability: .unavailable, reason: reason) {
            Text("未开放").font(.system(size: 9.5)).foregroundStyle(CodexTheme.tertiary)
        }
    }
}

private struct AgentPermissionRow: View {
    @Environment(WorkspaceStore.self) private var store
    let capability: AgentCapability
    @Binding var rules: [AgentPermissionRule]
    let onChange: () -> Void
    @State private var newSubdirectory = ""

    private var capabilityRules: [AgentPermissionRule] {
        let result = rules.filter { $0.capability == capability }
        return result.isEmpty ? [AgentPermissionRule(capability: capability, decision: .ask)] : result
    }

    private var supportsSubdirectory: Bool {
        capability == .readFile || capability == .writeFile || capability == .executeCommand
    }

    private var supportsGlobalSites: Bool {
        capability == .browser || capability == .networkOutbound
    }

    private var hasGlobalSites: Bool {
        rules.contains { $0.capability == capability && $0.scope == .global }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 9) {
                Image(systemName: capability.icon).frame(width: 17).foregroundStyle(CodexTheme.secondary)
                VStack(alignment: .leading, spacing: 2) {
                    Text(capability.title).font(.system(size: 10.5, weight: .medium))
                    Text(detail).font(.system(size: 8.5)).foregroundStyle(CodexTheme.tertiary)
                }
                Spacer()
                if capability == .mcp {
                    Text("运行时当前不支持").font(.system(size: 8.5)).foregroundStyle(CodexTheme.tertiary)
                }
            }
            ForEach(capabilityRules) { rule in
                HStack(spacing: 8) {
                    Text(scopeTitle(rule))
                        .font(.system(size: 9))
                        .foregroundStyle(CodexTheme.secondary)
                        .frame(maxWidth: 280, alignment: .leading)
                    Spacer()
                    Picker("授权", selection: decisionBinding(for: rule)) {
                        ForEach(AgentPermissionDecision.allCases) { decision in
                            Text(decision.title).tag(decision)
                        }
                    }
                    .labelsHidden().frame(width: 92).controlSize(.small)
                    .accessibilityIdentifier(rule.scope == .workspace ? "permission.decision.\(capability.rawValue)" : "permission.decision.\(capability.rawValue).\(rule.scope.rawValue)")
                    if rule.scope == .subdirectory || (rule.scope == .global && !rule.path.isEmpty) {
                        Button("删除例外") { remove(rule) }
                            .buttonStyle(.plain)
                            .font(.system(size: 8.5))
                            .foregroundStyle(CodexTheme.tertiary)
                    }
                }
            }
            HStack(spacing: 8) {
                if supportsSubdirectory {
                    TextField("添加子目录例外，例如 outputs", text: $newSubdirectory)
                        .textFieldStyle(.roundedBorder).controlSize(.small)
                        .frame(maxWidth: 260)
                        .onSubmit(addSubdirectory)
                    Button("添加子目录规则", action: addSubdirectory)
                        .controlSize(.small)
                        .disabled(!isValidSubdirectory)
                    if AgentPermissionEngine.normalizeRelativePath(newSubdirectory) == "__invalid__" {
                        Text("路径无效：不能以 / 开头或包含 ..").font(.system(size: 8.5)).foregroundStyle(.red)
                    }
                }
                if supportsGlobalSites && !hasGlobalSites {
                    Button("添加全部网站规则") {
                        update(capability: capability, scope: .global, path: "", decision: .ask)
                    }
                    .controlSize(.small)
                }
            }
        }
        .padding(.vertical, 4)
    }

    private var isValidSubdirectory: Bool {
        let normalized = AgentPermissionEngine.normalizeRelativePath(newSubdirectory)
        return !normalized.isEmpty && normalized != "__invalid__"
    }

    private var detail: String {
        switch capability {
        case .writeFile: "默认每次审批；覆盖、补丁、删除和外发前已存在文件需二次确认。"
        case .executeCommand: "仅白名单 argv、断网、限时；子目录是真实执行目录，每次仍需批准。"
        case .mcp: "默认禁止；运行时接入后所有外部工具仍强制审批，当前不会发起 MCP 调用。"
        case .networkOutbound: "Crossref 属于内置研究服务；查询文本外发需二次确认。"
        case .browser: "知网属于内置研究服务；其他网站可添加全部公开网站规则，密码框始终禁止。"
        case .readFile: "只读访问；内部密钥与受保护路径仍不可读取，设为确认时会暂停等待批准。"
        }
    }

    private func scopeTitle(_ rule: AgentPermissionRule) -> String {
        switch rule.scope {
        case .workspace:
            return supportsGlobalSites ? "内置研究服务（Crossref / 知网）" : "当前工作区默认"
        case .subdirectory:
            return "子目录 · \(rule.path)"
        case .global:
            return rule.path.isEmpty
                ? "全部公开网站（仍拦截私网/元数据地址）"
                : "指定域名 · \(rule.path)（含子域名）"
        }
    }

    private func decisionBinding(for rule: AgentPermissionRule) -> Binding<AgentPermissionDecision> {
        Binding(
            get: {
                rules.first(where: { $0.id == rule.id })?.decision ?? rule.decision
            },
            set: { newValue in
                update(capability: rule.capability, scope: rule.scope, path: rule.path, decision: newValue)
            }
        )
    }

    private func addSubdirectory() {
        guard isValidSubdirectory else { return }
        update(capability: capability, scope: .subdirectory, path: newSubdirectory, decision: .ask)
        newSubdirectory = ""
    }

    private func remove(_ rule: AgentPermissionRule) {
        rules.removeAll { $0.id == rule.id }
        onChange()
    }

    private func update(
        capability: AgentCapability,
        scope: AgentPermissionScope,
        path: String,
        decision: AgentPermissionDecision
    ) {
        var settings = store.settings.agentPermissions
        settings.rules = rules
        AgentPermissionEngine.updateRule(
            capability: capability, scope: scope, path: path,
            decision: decision, settings: &settings
        )
        rules = settings.rules
        onChange()
    }
}

struct SettingsRuntimePage: View {
    let runtime: PythonRuntime?
    let isDetecting: Bool
    let onDetect: () -> Void

    var body: some View {
        SettingsScrollPage(section: .runtime, subtitle: "Python 与 RDKit 使用真实检测结果；LaTeX 和幻灯片能力沿用现有导出链路。") {
            SettingsGroupCard("代码执行环境") {
                SettingsRow(icon: "terminal", title: runtime?.headline ?? (isDetecting ? "正在检测 Python…" : "尚未检测"), detail: runtime?.detectionMessage ?? "检测 python3 与 RDKit；不会安装依赖。") {
                    Button("重新检测", action: onDetect).controlSize(.small).disabled(isDetecting)
                }
                SettingsRow(icon: "doc.text", title: "固定分析脚本", detail: "仅运行随 Aetheris 打包的 CSV 统计与分子描述符脚本；子进程使用最小环境，不继承 API Key 或登录令牌。", showsDivider: false) {
                    Text("已接入").font(.system(size: 9.5)).foregroundStyle(CodexTheme.green)
                }
            }
            SettingsGroupCard("报告与演示") {
                SettingsRow(icon: "doc.richtext", title: "LaTeX / XeLaTeX", detail: "PDF 报告使用 XeLaTeX + xeCJK；不可用时保留 .tex 并明确标记 PDF 未编译，不伪造成功。") { EmptyView() }
                SettingsRow(icon: "rectangle.on.rectangle", title: "PowerPoint / Keynote", detail: "PPTX 使用 python-pptx；Keynote 导出仅在安装 Keynote 的 Mac 上可用。", showsDivider: false) { EmptyView() }
            }
        }
        .onAppear(perform: onDetect)
    }
}

struct SettingsBrowserPage: View {
    var body: some View {
        SettingsScrollPage(section: .browser, subtitle: "右侧浏览器用于任务生成的本地网站与经批准的网页。") {
            SettingsGroupCard("任务浏览器") {
                SettingsRow(icon: "globe", title: "打开任务浏览器", detail: "在任务右侧工作区选择“浏览器”主入口；这里不创建与任务无关的示例网页。") {
                    Button("关闭设置并返回任务") {
                        NotificationCenter.default.post(name: .labCrewCloseSettings, object: nil)
                    }.controlSize(.small)
                }
                SettingsRow(icon: "folder.badge.lock", title: "本地资源边界", detail: "仅加载任务允许目录中的本地资源；远程脚本和越界导航受现有 URL 策略限制。") { EmptyView() }
                SettingsRow(icon: "safari", title: "系统浏览器登录", detail: "需要登录或验证码的站点由你在系统浏览器中完成；应用不保存浏览凭据。", showsDivider: false) { EmptyView() }
            }
        }
    }
}

// MARK: - Shortcuts & about

struct SettingsShortcutsPage: View {
    var body: some View {
        SettingsScrollPage(section: .shortcuts, subtitle: "应用菜单、对话和节点画布的真实快捷键；当前不支持自定义按键。") {
            SettingsGroupCard("通用") {
                shortcut("打开设置", "⌘ ,")
                shortcut("新建研究任务", "⌘ N")
                shortcut("打开 PDF / CSV / TSV", "⌘ O")
                shortcut("保存全部工作区数据", "⌘ S")
                shortcut("发送对话消息", "⌘ ↩")
                shortcut("关闭窗口 / 弹窗", "⌘ W / Esc", showsDivider: false)
            }
            SettingsGroupCard("节点画布") {
                shortcut("删除选中节点", "Delete")
                shortcut("平移画布", "按住空格拖动")
                shortcut("缩放", "触控板捏合 / 滚轮")
                shortcut("添加节点", "右键空白 / 拖入预设", showsDivider: false)
            }
            SettingsGroupCard("自定义") {
                SettingsRow(icon: "record.circle", title: "录制新快捷键", detail: "当前快捷键由应用菜单和画布固定实现。", availability: .unavailable, reason: "自定义快捷键录制当前不支持。") {
                    SettingsUnavailableButton(title: "录制", reason: "快捷键重绑定当前不支持。")
                }
                SettingsRow(icon: "arrow.counterclockwise", title: "恢复默认", detail: "没有已修改的自定义按键。", availability: .unavailable, reason: "快捷键重绑定当前不支持。", showsDivider: false) {
                    SettingsUnavailableButton(title: "恢复", reason: "没有自定义按键可恢复。")
                }
            }
        }
    }

    private func shortcut(_ title: String, _ keys: String, showsDivider: Bool = true) -> some View {
        SettingsRow(icon: "keyboard", title: title, detail: "", showsDivider: showsDivider) {
            Text(keys)
                .font(.system(size: 10, design: .monospaced))
                .foregroundStyle(CodexTheme.secondary)
                .padding(.horizontal, 7).frame(height: 23)
                .background(CodexTheme.input, in: RoundedRectangle(cornerRadius: 5))
                .overlay { RoundedRectangle(cornerRadius: 5).stroke(CodexTheme.border) }
        }
    }
}

struct SettingsAboutPage: View {
    @Bindable var updateManager: AppUpdateManager

    var body: some View {
        SettingsScrollPage(section: .about, subtitle: "Aetheris 科研 Agent 工作台 · 本地研究资料与可核验执行记录。") {
            SettingsGroupCard("版本") {
                SettingsRow(icon: "atom", title: "Aetheris", detail: "版本 \(updateManager.currentVersion) · 本地工作区版") {
                    SettingsCopyButton(text: updateManager.currentVersion, title: "复制版本")
                }
                SettingsRow(icon: "checkmark.seal", title: "更新通道", detail: AppUpdateManager.isReleasePaused ? "内测期暂停公开发布，不启用公开自动更新。" : "正式通道保留 SHA-256 与签名校验。") {
                    Text(AppUpdateManager.isReleasePaused ? "内测" : "正式").font(.system(size: 10)).foregroundStyle(CodexTheme.secondary)
                }
                SettingsRow(icon: "arrow.triangle.2.circlepath", title: "自动检查", detail: "正式发布后可自动检查；当前发布暂停时禁用。") {
                    Toggle("", isOn: $updateManager.automaticallyChecks)
                        .labelsHidden().toggleStyle(.switch).controlSize(.small)
                        .disabled(AppUpdateManager.isReleasePaused)
                        .help(AppUpdateManager.isReleasePaused ? "内测期暂停公开发布，正式发布后开放自动检查。" : "")
                }
                SettingsRow(icon: "arrow.down.circle", title: "检查更新", detail: updateStatus, showsDivider: false) {
                    if AppUpdateManager.isReleasePaused {
                        Text("更新已暂停")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(CodexTheme.tertiary)
                            .help("当前渠道不检查、不下载、不提示公开更新。")
                    } else {
                        Button("检查更新") { Task { await updateManager.checkForUpdates() } }
                            .controlSize(.small)
                            .disabled(updateManager.state == .checking)
                    }
                }
            }
            SettingsGroupCard("高级更新设置") {
                SettingsRow(icon: "link", title: "更新清单地址", detail: "feed 必须指向有效清单；下载包会进行 SHA-256 与签名校验。", showsDivider: false) {
                    TextField("", text: $updateManager.feedURLString)
                        .textFieldStyle(.roundedBorder).frame(width: 260).controlSize(.small)
                        .disabled(AppUpdateManager.isReleasePaused)
                        .help(AppUpdateManager.isReleasePaused ? "内测期暂停公开更新，feed 地址不可编辑。" : "更新清单地址")
                }
                if let last = updateManager.lastSuccessfulCheck {
                    SettingsRow(icon: "clock", title: "上次成功检查", detail: last.formatted(date: .abbreviated, time: .shortened)) { EmptyView() }
                }
                if case .available(let manifest) = updateManager.state {
                    SettingsRow(icon: "shippingbox", title: "发现 \(manifest.version)", detail: manifest.notes ?? "新版本已通过清单读取。") {
                        Button("下载并校验") { Task { await updateManager.downloadAndVerify(manifest) } }.controlSize(.small)
                    }
                }
                if case .forced(let manifest) = updateManager.state {
                    SettingsRow(icon: "exclamationmark.shield.fill", title: "需要更新到 \(manifest.version)", detail: "当前 build 低于此版本要求的最低兼容版本。请下载、校验并安装更新后继续；工作区资料不会被替换。") {
                        Button("下载必需更新") { Task { await updateManager.downloadAndVerify(manifest) } }
                            .controlSize(.small)
                    }
                }
                if case .ready(let archive, let manifest) = updateManager.state {
                    SettingsRow(icon: "checkmark.seal.fill", title: "\(manifest.version) 已校验", detail: "安装会退出并重新打开 App，不替换工作区数据。", showsDivider: false) {
                        Button("安装并重启") {
                            do { try updateManager.installAndRestart(archiveURL: archive) }
                            catch { updateManager.state = .failed(error.localizedDescription) }
                        }.controlSize(.small)
                    }
                }
            }
            Text("SwiftUI · AppKit · PDFKit · Cloudflare 模型中继")
                .font(.system(size: 9.5)).foregroundStyle(CodexTheme.tertiary)
                .frame(maxWidth: .infinity)
        }
    }

    private var updateStatus: String {
        switch updateManager.state {
        case .idle:
            AppUpdateManager.isReleasePaused
                ? "当前为内测构建，尚未公开发布，也不会提示下载更新。"
                : "安装包必须通过 SHA-256 与 Aetheris 签名校验。"
        case .checking: "正在检查…"
        case .available(let manifest): "发现新版本 \(manifest.version)（build \(manifest.build)）。"
        case .forced(let manifest): "当前版本已低于最低兼容 build；必须更新到 \(manifest.version) 才能继续。"
        case .downloading(let progress): "正在下载 \(Int(progress * 100))%"
        case .ready(_, let manifest): "版本 \(manifest.version) 已下载并通过校验。"
        case .upToDate: "当前已是更新清单中的最新版本。"
        case .failed(let message): message
        }
    }
}
