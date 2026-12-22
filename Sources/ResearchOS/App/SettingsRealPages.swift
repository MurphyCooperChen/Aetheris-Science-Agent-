import SwiftUI
import AppKit

// MARK: - Profile

struct SettingsProfilePage: View {
    let account: AccountPresentation
    let cloudAccount: CloudSessionCoordinator
    let stats: SettingsUsageStats
    let onLogout: () -> Void
    let onOpenAccount: () -> Void

    @State private var showingLogout = false

    var body: some View {
        SettingsScrollPage(section: .profile, subtitle: "真实账户、研究任务和模型使用记录；本地模式不会显示虚构套餐或积分。") {
            HStack(alignment: .top, spacing: 18) {
                ZStack {
                    RoundedRectangle(cornerRadius: 19)
                        .fill(CodexTheme.selected)
                    Image(systemName: account.mode == .cloud ? "person.crop.circle.fill" : "atom")
                        .font(.system(size: 35, weight: .light))
                        .foregroundStyle(CodexTheme.accent)
                }
                .frame(width: 76, height: 76)
                VStack(alignment: .leading, spacing: 6) {
                    Text(account.displayName)
                        .font(.system(size: 21, weight: .semibold))
                    Text(account.detail)
                        .font(.system(size: 11))
                        .foregroundStyle(CodexTheme.secondary)
                    Text(account.plan)
                        .font(.system(size: 10))
                        .foregroundStyle(CodexTheme.green)
                        .padding(.horizontal, 8)
                        .frame(height: 21)
                        .background(CodexTheme.green.opacity(0.1), in: Capsule())
                }
                Spacer()
                HStack(spacing: 8) {
                    SettingsUnavailableButton(title: "编辑", reason: "云端资料编辑当前不可用。")
                    SettingsUnavailableButton(title: "分享", reason: "公开资料分享当前不可用。")
                    SettingsUnavailableButton(title: "成就墙", reason: "Aetheris 成就系统当前不可用。")
                }
            }
            .padding(.bottom, 4)

            SettingsGroupCard("本机使用统计 · 本地估算，不是云端积分") {
                HStack(spacing: 0) {
                    SettingsStatCard(value: "\(stats.missionCount)", title: "研究任务")
                    SettingsStatCard(value: "\(stats.runCount)", title: "运行记录")
                    SettingsStatCard(value: "\(stats.modelCalls)", title: "模型调用")
                    SettingsStatCard(value: "\(stats.artifactCount)", title: "登记产物")
                }
                .padding(.vertical, 4)
            }

            SettingsGroupCard("账户与订阅") {
                SettingsRow(
                    icon: "creditcard", title: "当前计划",
                    detail: account.mode == .local
                        ? "当前为本地内测使用，无需登录、付费或购买套餐。"
                        : "仅显示真实云端会话；当前账户接口未提供套餐信息，因此不推断 Pro 或付费状态。"
                ) {
                    Text(account.plan)
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(CodexTheme.secondary)
                }
                if account.showsCredits, let credits = account.credits {
                    SettingsRow(icon: "sparkles", title: "云端积分", detail: "来自当前 /v1/auth/me 返回的真实余额。") {
                        Text("\(credits)")
                            .font(.system(size: 14, weight: .semibold, design: .rounded))
                    }
                } else {
                    SettingsRow(icon: "sparkles", title: "云端积分", detail: "本地模式或余额未知，不显示虚构积分；云端登录并成功恢复会话后才显示数值。") {
                        Text("无数据")
                            .font(.system(size: 10.5))
                            .foregroundStyle(CodexTheme.tertiary)
                    }
                }
                if let error = cloudAccount.lastError {
                    SettingsRow(icon: "exclamationmark.triangle", title: "账户恢复状态", detail: error) {
                        Button("重试") { Task { await cloudAccount.restore() } }
                            .controlSize(.small)
                    }
                }
                if account.canLogout {
                    SettingsRow(
                        icon: "rectangle.portrait.and.arrow.right",
                        title: "退出登录",
                        detail: "清除本机云端会话凭证；本地任务、研究文件和设置不会被删除。",
                        showsDivider: false
                    ) {
                        Button("退出登录", role: .destructive) { showingLogout = true }
                            .controlSize(.small)
                    }
                } else {
                    SettingsRow(
                        icon: "rectangle.portrait.and.arrow.right",
                        title: "退出登录",
                        detail: "当前是本地模式，没有云端会话可退出。",
                        availability: .unavailable,
                        reason: "未登录云端账户。",
                        showsDivider: false
                    ) { SettingsUnavailableButton(title: "退出登录", reason: "未登录云端账户。") }
                }
            }

            if account.mode == .local {
                SettingsGroupCard("云端账户（可选）") {
                    SettingsRow(icon: "cloud", title: "登录、注册与云端余额", detail: "云端账户为可选能力；不登录也可使用本地工作区和已配置模型。", showsDivider: false) {
                        Button("展开账户登录") { onOpenAccount() }
                            .controlSize(.small)
                    }
                }
            }
        }
        .confirmationDialog("退出云端账户？", isPresented: $showingLogout, titleVisibility: .visible) {
            Button("退出登录", role: .destructive, action: onLogout)
            Button("取消", role: .cancel) {}
        } message: {
            Text("只清除这台 Mac 上的登录凭证。研究任务、会话、产物和工作区设置都会保留。")
        }
    }
}

struct SettingsUsageStats: Equatable {
    var missionCount = 0
    var runCount = 0
    var modelCalls = 0
    var artifactCount = 0
}

// MARK: - General

@MainActor
enum SettingsGeneralActions {
    static func setShowAgentActivity(_ value: Bool, store: WorkspaceStore) {
        store.settings.showAgentActivity = value
        store.save()
    }
}

struct SettingsGeneralPage: View {
    @Environment(WorkspaceStore.self) private var store
    @Environment(\.settingsFocusFeatureID) private var focusFeatureID

    var body: some View {
        generalContent
    }

    private var generalContent: some View {
        @Bindable var store = store
        return SettingsScrollPage(section: .general, subtitle: "只启用会改变真实行为的选项；其余能力明确标注当前不支持。") {
            SettingsGroupCard("任务与工具") {
                unavailable("general.sendWhileRunning", icon: "paperplane", title: "运行中发送方式", detail: "设置 Agent 执行期间的新输入默认排队或立即插话。", reason: "运行中消息排队/插话当前不支持。")
                unavailable("general.slash", icon: "slash.circle", title: "Slash 命令展示方式", detail: "选择 / 菜单显示最近使用、分类或全部能力。", reason: "Slash 命令目录与展示偏好当前不支持。")
                unavailable("general.autoSkip", icon: "questionmark.circle", title: "问答面板静默跳过", detail: "无人回答时按倒计时自动跳过问答；当前不会自动作出任务决策。", reason: "问答自动跳过当前不支持。")
                row("general.artifactOpen", icon: "doc.text", title: "产物文件默认打开方式", detail: "应用内优先在右侧任务文件区或预览窗口打开；系统默认 App 仍可从每张卡片单独选择。") {
                    Picker("", selection: $store.settings.artifactOpenLocation) {
                        ForEach(ArtifactOpenLocation.allCases) { location in
                            Text(location.title).tag(location)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 168)
                    .controlSize(.small)
                }
                row("general.suggestedPrompts", icon: "text.bubble", title: "提示建议", detail: "仅显示基于当前任务的真实后续操作建议；没有建议时不生成示例。") {
                    SettingsSwitch(isOn: $store.settings.showSuggestedPrompts, accessibilityName: "提示建议")
                }
                row("general.activity", icon: "list.bullet.indent", title: "显示执行过程", detail: "在助手回复中展示真实模型阶段、工具调用、参数、结果与错误。") {
                    SettingsSwitch(
                        isOn: Binding(
                            get: { store.settings.showAgentActivity },
                            set: { newValue in
                                SettingsGeneralActions.setShowAgentActivity(newValue, store: store)
                            }
                        ),
                        accessibilityName: "显示执行过程"
                    )
                    .accessibilityIdentifier("settings-show-agent-activity")
                }
                row("general.reasoning", icon: "brain", title: "显示推理摘要", detail: "仅当提供商实际返回推理内容时显示；关闭只影响界面，不删除已保存内容。") {
                    SettingsSwitch(isOn: $store.settings.showReasoning, accessibilityName: "显示推理摘要")
                }
                row("general.toolDetails", icon: "chevron.left.forwardslash.chevron.right", title: "默认展开工具详情", detail: "控制执行过程中的参数与原始结果默认是否展开。") {
                    SettingsSwitch(isOn: $store.settings.expandToolDetails, accessibilityName: "默认展开工具详情")
                }
                unavailable("general.thinking", icon: "sparkles", title: "思考状态", detail: "动画、自定义思考文案与目标轮数当前不支持；运行阶段来自真实运行时状态。", reason: "自定义思考状态当前不支持。")
                unavailable("general.goalRounds", icon: "target", title: "目标驱动执行", detail: "设置新目标的最大执行轮数；当前普通对话和 Mission 不读取此值。", reason: "目标驱动轮数当前不支持。")
                unavailable("general.homeGame", icon: "gamecontroller", title: "首页小游戏", detail: "Aetheris 不提供首页游戏。", reason: "首页小游戏当前不可用。")
                unavailable("general.skillEvolution", icon: "sparkle.magnifyingglass", title: "Skill 自进化建议", detail: "完成任务后分析可复用经验并建议 Skill；当前没有该后端。", reason: "Skill 自进化建议当前不支持。", showsDivider: false)
            }

            SettingsGroupCard("通知") {
                unavailable("general.notifyCompletion", icon: "bell", title: "轮次完成通知", detail: "Agent 完成一轮后通过系统通知提醒。", reason: "系统轮次完成通知当前不支持。")
                unavailable("general.notifyApproval", icon: "checkmark.shield", title: "权限请求通知", detail: "需要授权时显示系统通知；当前仅在应用内“需要我”和待批准区域显示。", reason: "系统权限通知当前不支持。")
                unavailable("general.notifyQuestion", icon: "questionmark.circle", title: "等待回答通知", detail: "任务等待回答时显示系统通知。", reason: "系统等待回答通知当前不支持。")
                row("general.systemSettings", icon: "gear", title: "系统通知设置", detail: "打开 macOS 的 Aetheris 通知设置；实际授权状态由系统管理。", showsDivider: false) {
                    Button("打开系统设置") { SettingsDiagnostics.openNotificationSettings() }
                        .controlSize(.small)
                }
            }

            SettingsGroupCard("隐私") {
                unavailable("general.dataSharing", icon: "hand.raised", title: "数据共享", detail: "不会把研究内容用于产品改进；当前没有遥测或内容共享通道。", reason: "数据共享配置当前不支持，当前不发送此类共享数据。", showsDivider: false)
            }

            SettingsGroupCard("托盘与菜单栏") {
                unavailable("general.menuBarIcon", icon: "menubar.rectangle", title: "显示菜单栏图标", detail: "在 macOS 菜单栏提供任务入口与退出操作。", reason: "菜单栏状态项当前不支持。", showsDivider: false)
            }
        }
    }

    private func row<Accessory: View>(
        _ id: String, icon: String, title: String, detail: String,
        showsDivider: Bool = true, @ViewBuilder accessory: () -> Accessory
    ) -> some View {
        SettingsRow(icon: icon, title: title, detail: detail, showsDivider: showsDivider, accessory: accessory)
            .id(id)
    }

    private func unavailable(_ id: String, icon: String, title: String, detail: String, reason: String, showsDivider: Bool = true) -> some View {
        SettingsRow(icon: icon, title: title, detail: detail, availability: .unavailable, reason: reason, showsDivider: showsDivider) {
            SettingsUnavailableToggle(reason: reason)
        }
        .id(id)
    }
}

// MARK: - Needs me

struct SettingsNeedsMePage: View {
    @Environment(WorkspaceStore.self) private var store
    let summary: NeedsMeSummary
    let cacheText: String
    let onRefresh: () -> Void
    let onClearDismissed: () -> Void
    let onOpenItem: (NeedsMeItem) -> Void
    let onOpenApprovals: () -> Void
    @State private var showingClearConfirmation = false

    var body: some View {
        needsMeContent
            .confirmationDialog("清理已中断提示？", isPresented: $showingClearConfirmation, titleVisibility: .visible) {
                Button("只清除忽略标记", role: .destructive, action: onClearDismissed)
                Button("取消", role: .cancel) {}
            } message: {
                Text("只清除“已忽略的中断运行”提示标记。运行历史、会话正文、研究产物和 Mission 文件都不会被删除。")
            }
    }

    private var needsMeContent: some View {
        @Bindable var store = store
        return SettingsScrollPage(section: .needsMe, subtitle: "仅显示应用内真实待办；关闭分类只过滤列表，不删除运行记录或影响任务执行。") {
            SettingsGroupCard("需要我") {
                SettingsRow(icon: "bell.badge", title: "开启需要我", detail: "在应用内汇总待批准、失败、中断与等待决策的任务。") {
                    Toggle("", isOn: $store.settings.needsMeEnabled).labelsHidden().toggleStyle(.switch).controlSize(.small)
                }
                SettingsRow(icon: "app.badge", title: "显示应用图标角标", detail: "在 Dock 图标上显示需要处理的数量。", availability: .unavailable, reason: "Dock 角标当前不支持；应用内计数仍真实可见。") {
                    SettingsUnavailableToggle(reason: "Dock 角标当前不支持。")
                }
                SettingsRow(icon: "checklist", title: "我的任务", detail: "待审批、失败、中断和等待决策的运行与 Mission；“审批”分类由下方开关过滤。") {
                    HStack(spacing: 8) {
                        Button("待批准列表") { onOpenApprovals() }.controlSize(.small)
                        Toggle("审批", isOn: $store.settings.needsMeShowApprovals).controlSize(.small)
                    }
                }
                SettingsRow(icon: "bell.and.waves.left.and.right", title: "我的通知", detail: "扩展管理、讨论、成员和 Issue 等协作通知不存在。", availability: .unavailable, reason: "协作通知服务当前不支持。") {
                    SettingsUnavailableToggle(reason: "协作通知服务当前不支持。")
                }
                SettingsRow(icon: "exclamationmark.octagon", title: "失败与中断运行", detail: "分别过滤失败运行和 App 重启后标记的中断运行。") {
                    HStack(spacing: 8) {
                        Toggle("失败", isOn: $store.settings.needsMeShowFailedRuns).controlSize(.small)
                        Toggle("中断", isOn: $store.settings.needsMeShowInterruptedRuns).controlSize(.small)
                    }
                }
                SettingsRow(icon: "hourglass", title: "等待决策的 Mission", detail: "显示状态为 waiting 的真实任务及暂停原因。", showsDivider: false) {
                    Toggle("", isOn: $store.settings.needsMeShowWaitingMissions).labelsHidden().toggleStyle(.switch).controlSize(.small)
                }
            }

            SettingsGroupCard("当前待处理 · \(summary.items.count)") {
                if !store.settings.needsMeEnabled {
                    SettingsEmptyState(symbol: "bell.slash", title: "需要我已关闭", detail: "重新开启后才显示派生待办；底层运行记录仍然保留。")
                } else if summary.items.isEmpty {
                    SettingsEmptyState(symbol: "checkmark.circle", title: "当前没有需要处理的事项", detail: "没有未解决审批、失败、中断或等待决策的 Mission。这里不会生成示例通知。")
                } else {
                    ForEach(Array(summary.items.prefix(30).enumerated()), id: \.element.id) { index, item in
                        Button { onOpenItem(item) } label: {
                            HStack(alignment: .top, spacing: 11) {
                                Image(systemName: symbol(for: item.kind))
                                    .foregroundStyle(color(for: item.kind))
                                    .frame(width: 20)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(item.title).font(.system(size: 11.5, weight: .medium)).foregroundStyle(CodexTheme.text)
                                    Text(item.detail).font(.system(size: 10)).foregroundStyle(CodexTheme.secondary).lineLimit(3)
                                    if let date = item.date {
                                        Text(date.formatted(date: .abbreviated, time: .shortened))
                                            .font(.system(size: 9)).foregroundStyle(CodexTheme.tertiary)
                                    }
                                }
                                Spacer()
                                Image(systemName: "chevron.right").font(.system(size: 9)).foregroundStyle(CodexTheme.tertiary)
                            }
                            .padding(.horizontal, 14).padding(.vertical, 11)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        if index < min(30, summary.items.count) - 1 {
                            Divider().overlay(CodexTheme.border).padding(.leading, 45)
                        }
                    }
                }
            }

            SettingsGroupCard("本地历史记录") {
                SettingsRow(icon: "internaldrive", title: "本地历史缓存", detail: cacheText) {
                    Button("刷新统计", action: onRefresh).controlSize(.small)
                }
                SettingsRow(icon: "trash", title: "清理已中断提示", detail: "只清除“已忽略的中断运行”提示标记，不删除运行记录、会话、研究产物或 Mission 文件。", showsDivider: false) {
                    Button("清理提示标记", role: .destructive) { showingClearConfirmation = true }.controlSize(.small)
                }
            }
        }
    }

    private func symbol(for kind: NeedsMeItem.Kind) -> String {
        switch kind {
        case .approval: "checkmark.shield"
        case .failedRun: "xmark.octagon"
        case .interruptedRun: "bolt.horizontal.circle"
        case .waitingMission: "hourglass"
        }
    }

    private func color(for kind: NeedsMeItem.Kind) -> Color {
        switch kind {
        case .approval, .waitingMission: CodexTheme.orange
        case .failedRun: .red
        case .interruptedRun: CodexTheme.secondary
        }
    }
}

// MARK: - Modes

struct SettingsModesPage: View {
    @Environment(WorkspaceStore.self) private var store
    @AppStorage("AetherisApprovalMode") private var approvalMode = "automatic"
    @AppStorage("AetherisComposerMode") private var composerMode = "chat"

    var body: some View {
        @Bindable var store = store
        SettingsScrollPage(section: .modes, subtitle: "科研工作与答疑共用真实工作区；不存在的编程环境、SSH 和 Worktree 不会伪装成可用。") {
            SettingsGroupCard("科研工作") {
                SettingsRow(icon: "book", title: "默认研究领域", detail: "作为新项目的说明文本，不限制检索、数据分析或跨学科工具。") {
                    TextField("例如：材料 + 计算", text: $store.settings.researchField)
                        .textFieldStyle(.roundedBorder).frame(width: 190).controlSize(.small)
                }
                SettingsRow(icon: "checkmark.shield", title: "研究写入与固定分析审批", detail: "手动审批在笔记写入等操作前确认；自动审批仅覆盖既有固定研究操作。") {
                    Picker("", selection: $approvalMode) {
                        Text("逐次手动审批").tag("manual")
                        Text("固定研究操作自动批准").tag("automatic")
                    }
                    .labelsHidden().frame(width: 190).controlSize(.small)
                }
                SettingsRow(icon: "text.cursor", title: "输入区模式", detail: "科研模式保留研究交付配置；答疑模式使用普通对话。", showsDivider: false) {
                    Picker("", selection: $composerMode) {
                        Text("科研工作").tag("research")
                        Text("答疑对话").tag("chat")
                    }
                    .labelsHidden().frame(width: 150).controlSize(.small)
                }
            }
            SettingsGroupCard("答疑与通用") {
                SettingsRow(icon: "paintpalette", title: "绑定主题", detail: "按编程/通用或科研/答疑模式绑定不同主题。", availability: .unavailable, reason: "按模式独立绑定主题当前不支持。") {
                    SettingsUnavailablePicker(title: "跟随外观", reason: "按模式绑定主题当前不支持。")
                }
                SettingsRow(icon: "location", title: "运行位置入口", detail: "Local、Worktree、SSH 和云端运行位置。", availability: .unavailable, reason: "远程与 Worktree 运行位置当前不支持；当前只使用本机工作区。") {
                    SettingsUnavailableToggle(reason: "运行位置入口当前不支持。")
                }
                SettingsRow(icon: "tag", title: "输入区运行环境标签", detail: "显示本地、Worktree、SSH 和 Git 分支标签。", availability: .unavailable, reason: "没有 Git/SSH/Worktree 环境数据。") {
                    SettingsUnavailableToggle(reason: "运行环境标签当前不支持。")
                }
                SettingsRow(icon: "checkmark.shield", title: "变更审阅与任务环境", detail: "当前没有 Git 变更审阅；真实审批、路径限制和固定脚本边界位于“执行与安全”。", showsDivider: false) {
                    Button("查看执行安全") { openSettings(.execution) }.controlSize(.small)
                }
            }
        }
    }

    private func openSettings(_ section: AetherisSettingsSection) {
        NotificationCenter.default.post(name: .labCrewShowSettings, object: section)
    }
}

// MARK: - Monitoring

struct SettingsMonitoringPage: View {
    var body: some View {
        SettingsScrollPage(section: .monitoring, subtitle: "当前固定右侧工作区展示真实任务数据；没有对应运行记录的子智能体、MCP 或演示不会显示伪造状态。") {
            SettingsGroupCard("展示方式") {
                SettingsRow(icon: "sidebar.right", title: "任务监控形式", detail: "固定在任务右侧；摘要、文件、浏览器、侧边对话、代码变更和终端是六个主入口。") {
                    Text("固定右侧").font(.system(size: 10.5)).foregroundStyle(CodexTheme.secondary)
                }
                SettingsRow(icon: "sidebar.right", title: "固定模式默认展示", detail: "进入任务时自动展开或收起右侧监控。", availability: .unavailable, reason: "自动展开偏好当前不支持；可手动打开右侧工作区。", showsDivider: false) {
                    SettingsUnavailablePicker(title: "默认展示", reason: "默认展开偏好当前不支持。")
                }
            }
            SettingsGroupCard("进度与上下文") {
                read("text.quote", "任务回顾", "摘要展示真实状态、暂停原因与最近事件，不生成虚构回顾。")
                read("target", "任务目标", "目标取自当前 Mission 的研究问题。")
                read("list.bullet.tree", "计划", "计划取自 Mission.tasks 或真实工作流任务图；未规划时显示空态。", showsDivider: false)
            }
            SettingsGroupCard("执行活动") {
                read("person.2", "子智能体", "仅旧团队会话或真实运行记录存在时显示；没有多层委派调度器。")
                read("terminal", "后台进程", "固定科研脚本执行时显示真实状态；没有通用后台命令管理器。")
                read("message", "侧边聊天", "任务存在 sideConversationID 时显示真实侧边会话。")
                read("puzzlepiece", "Skill 与 MCP", "Skill 来自 Mission.skillUsage；MCP 运行时未接入，不显示伪造 MCP 数量。", showsDivider: false)
            }
            SettingsGroupCard("结果与来源") {
                read("doc.on.doc", "产出", "来自 Mission 登记产物与实际任务文件；完整文件列表在任务“文件 / 产物”中。")
                read("globe", "网页查阅", "显示任务浏览器实际打开的本地页面和经批准的网页。")
                read("link", "来源", "来自论文、检索记录与证据矩阵。")
                read("books.vertical", "知识", "显示当前上下文实际读取的资料；不存在独立代码知识库索引。", showsDivider: false)
            }
            SettingsGroupCard("辅助入口") {
                read("brain.head.profile", "记忆更新", "任务可更新真实 PROJECT_MEMORY.md；在“记忆”页查看文件。")
                SettingsRow(icon: "play.rectangle", title: "演示画面", detail: "固定模式中的远程演示或屏幕画面。", availability: .unavailable, reason: "演示画面采集当前不支持。", showsDivider: false) {
                    SettingsUnavailableToggle(reason: "演示画面当前不支持。")
                }
            }
        }
    }

    private func read(_ icon: String, _ title: String, _ detail: String, showsDivider: Bool = true) -> some View {
        SettingsRow(icon: icon, title: title, detail: detail, showsDivider: showsDivider) {
            Text("真实数据").font(.system(size: 9.5)).foregroundStyle(CodexTheme.tertiary)
        }
    }
}

// MARK: - Memory

struct SettingsMemoryPage: View {
    let files: [SettingsMemoryFile]
    let onRefresh: () -> Void
    let onReveal: (SettingsMemoryFile) -> Void
    let onDelete: (SettingsMemoryFile) -> Void
    @State private var pendingDelete: SettingsMemoryFile?

    var body: some View {
        SettingsScrollPage(section: .memory, subtitle: "项目记忆来自各 Mission 的真实 PROJECT_MEMORY.md；不存在跨项目全局记忆后端。") {
            SettingsGroupCard("记忆行为") {
                SettingsRow(icon: "globe", title: "全局记忆", detail: "跨所有项目读取和更新个人偏好、习惯与长期上下文。", availability: .unavailable, reason: "全局记忆后端当前不支持；模型上下文包不是长期全局记忆。") {
                    SettingsUnavailableToggle(reason: "全局记忆当前不支持。")
                }
                SettingsRow(icon: "folder.badge.gearshape", title: "项目记忆", detail: "任务执行时自动更新当前 Mission 的项目记忆；此处只读文件元数据，不把它描述为全局记忆。", showsDivider: false) {
                    Text("真实文件").font(.system(size: 10)).foregroundStyle(CodexTheme.green)
                }
            }
            SettingsGroupCard("项目记忆 · \(files.count) 个文件") {
                HStack {
                    Text("扫描当前工作区 Missions/ 下的 PROJECT_MEMORY.md")
                        .font(.system(size: 10)).foregroundStyle(CodexTheme.secondary)
                    Spacer()
                    Button("刷新", action: onRefresh).controlSize(.small)
                }
                .padding(.horizontal, 14).padding(.vertical, 10)
                if files.isEmpty {
                    SettingsEmptyState(symbol: "doc.text.magnifyingglass", title: "暂无项目记忆文件", detail: "执行任务并生成 PROJECT_MEMORY.md 后会显示在这里；不会创建示例记忆。")
                } else {
                    ForEach(Array(files.enumerated()), id: \.element.id) { index, file in
                        SettingsRow(
                            icon: "doc.text",
                            title: file.missionName,
                            detail: "\(file.path)\n\(file.fileCountDescription) · 更新于 \(file.modifiedAt.formatted(date: .abbreviated, time: .shortened))",
                            showsDivider: index < files.count - 1
                        ) {
                            HStack(spacing: 7) {
                                Button("Finder") { onReveal(file) }.controlSize(.small)
                                Button("删除", role: .destructive) { pendingDelete = file }.controlSize(.small)
                            }
                        }
                    }
                }
            }
        }
        .confirmationDialog(
            "删除此项目记忆文件？",
            isPresented: Binding(get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } }),
            titleVisibility: .visible
        ) {
            Button("只删除 PROJECT_MEMORY.md", role: .destructive) {
                if let pendingDelete { onDelete(pendingDelete) }
                pendingDelete = nil
            }
            Button("取消", role: .cancel) { pendingDelete = nil }
        } message: {
            Text("仅删除所选任务的记忆 Markdown，不删除研究报告、证据、数据集或其他任务文件。此操作不可撤销。")
        }
    }
}

struct SettingsMemoryFile: Identifiable, Equatable {
    let id: String
    let missionID: UUID
    let missionName: String
    let url: URL
    let modifiedAt: Date
    let fileCountDescription: String

    var path: String { url.path }
}

// MARK: - Data import

struct SettingsDataImportPage: View {
    @Environment(WorkspaceStore.self) private var store
    let projectID: UUID?
    let onImport: (SettingsImportKind) -> Void

    var body: some View {
        SettingsScrollPage(section: .dataImport, subtitle: "PDF 与 CSV/TSV 走现有真实资料导入；Office 文件目前只可预览，不宣称已进入模型索引。") {
            SettingsGroupCard("导入资料") {
                SettingsRow(icon: "doc.richtext", title: "导入 PDF 文献", detail: "复制到 Papers/、读取既有元数据并加入真实文献库；项目归属使用当前选择。") {
                    Button("选择 PDF") { onImport(.pdf) }.controlSize(.small)
                }
                SettingsRow(icon: "tablecells", title: "导入 CSV / TSV 数据集", detail: "复制到 Datasets/，读取表头、行数和有限预览，可用于固定数据分析。") {
                    Button("选择表格") { onImport(.dataset) }.controlSize(.small)
                }
                SettingsRow(icon: "folder", title: "项目归属", detail: projectName, showsDivider: false) {
                    Text(projectID == nil ? "未归类" : "当前项目")
                        .font(.system(size: 10.5)).foregroundStyle(CodexTheme.secondary)
                }
            }
            SettingsGroupCard("格式边界") {
                SettingsRow(icon: "doc", title: "DOCX / XLSX / PPTX", detail: "可在任务文件中使用 macOS QuickLook 本地预览；不会进入 PDF/CSV 文献或数据集索引，也不代表模型已读取正文。", availability: .unavailable, reason: "Office 正文抽取、检索与引用当前不支持。") {
                    SettingsUnavailableButton(title: "导入索引", reason: "Office 正文抽取与索引当前不支持；可在任务文件中预览。")
                }
                SettingsRow(icon: "square.and.arrow.down", title: "其他格式", detail: "Markdown、文本、JSON、源代码与图片可在任务文件中预览，但不会自动加入文献/数据集库。", availability: .unavailable, reason: "该格式的资料索引与模型读取链路当前不支持。", showsDivider: false) {
                    SettingsUnavailableButton(title: "导入索引", reason: "该格式当前不支持资料索引。")
                }
            }
            SettingsGroupCard("最近导入") {
                let papers = store.papers.sorted { $0.addedAt > $1.addedAt }.prefix(5)
                let datasets = store.datasets.sorted { $0.addedAt > $1.addedAt }.prefix(5)
                if papers.isEmpty && datasets.isEmpty {
                    SettingsEmptyState(symbol: "tray", title: "暂无导入记录", detail: "导入后按真实 addedAt 显示最近论文与数据集，不生成示例条目。")
                } else {
                    ForEach(Array(papers)) { paper in
                        SettingsRow(icon: "doc.richtext", title: paper.title, detail: "PDF · \(paper.addedAt.formatted(date: .abbreviated, time: .shortened))", showsDivider: true) { EmptyView() }
                    }
                    ForEach(Array(datasets)) { dataset in
                        SettingsRow(icon: "tablecells", title: dataset.name, detail: "CSV/TSV · \(dataset.rowCount) 行 · \(dataset.addedAt.formatted(date: .abbreviated, time: .shortened))", showsDivider: false) { EmptyView() }
                    }
                }
            }
        }
    }

    private var projectName: String {
        guard let projectID, let project = store.projects.first(where: { $0.id == projectID }) else {
            return "导入的资料不分配到项目，之后仍可在资料管理中查看。"
        }
        return "新导入的资料归属“\(project.name)”。"
    }
}

enum SettingsImportKind { case pdf, dataset }

// MARK: - Network

struct SettingsNetworkPage: View {
    @Environment(WorkspaceStore.self) private var store
    let baseURL: URL
    let profiles: [SettingsGatewaySummary]
    let diagnosis: SettingsDiagnosisState
    let onDiagnose: () -> Void
    var legacyItems: [LegacyConnectionDataItem] = []
    var onCleanLegacy: () -> Void = {}
    var devices: [CloudDeviceRecord] = []
    var onRevokeDevice: (CloudDeviceRecord) -> Void = { _ in }
    var onLogoutAllDevices: () -> Void = {}
    var onDeleteAccount: () -> Void = {}
    var cloudAccountSignedIn = false
    var modelProfileCount = 0
    var onRemoveAllAPIKeys: () -> Void = {}
    var onClearAudit: () -> Void = {}

    var body: some View {
        @Bindable var store = store
        return SettingsScrollPage(section: .network, subtitle: "在请求发出前控制模型数据去向；这里不显示任何令牌或 API Key。") {
            SettingsGroupCard("模型数据路由") {
                SettingsRow(icon: "point.3.connected.trianglepath.dotted", title: "允许的路由", detail: store.settings.modelRoutingPolicy.detail) {
                    Picker("", selection: $store.settings.modelRoutingPolicy) {
                        ForEach(ModelRoutingPolicy.allCases) { policy in
                            Text(policy.title).tag(policy)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 190)
                    .controlSize(.small)
                }
                SettingsRow(icon: "checkmark.shield", title: "首次连接新服务商前确认", detail: "已有模型配置视为已建立信任；开启后，origin 变化或新增服务首次发送上下文前需要确认。") {
                    Toggle("", isOn: $store.settings.requiresNewOriginConfirmation)
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .controlSize(.small)
                }
                SettingsRow(icon: "lock.doc", title: "云端正文策略", detail: "Aetheris Worker 不持久化对话、文件或代码正文；TLS 保护传输，但中继在内存中读取请求，并非端到端加密。上游服务商可能按其自身政策处理数据。", showsDivider: false) {
                    Text("零正文留存").font(.system(size: 9.5)).foregroundStyle(CodexTheme.green)
                }
            }
            SettingsGroupCard("服务连接检测") {
                SettingsRow(icon: "cloud", title: "Cloudflare 模型中继", detail: baseURL.absoluteString) {
                    SettingsCopyButton(text: baseURL.absoluteString)
                }
                ForEach(profiles) { profile in
                    SettingsRow(icon: "server.rack", title: profile.name, detail: profile.endpoint, showsDivider: true) {
                        Text(profile.isEnabled ? "已启用" : "已停用")
                            .font(.system(size: 9.5))
                            .foregroundStyle(profile.isEnabled ? CodexTheme.green : CodexTheme.tertiary)
                    }
                }
                SettingsRow(icon: "stethoscope", title: "运行诊断", detail: diagnosis.detail, showsDivider: false) {
                    Button("诊断 /v1/health", action: onDiagnose)
                        .controlSize(.small)
                        .disabled(diagnosis.isRunning)
                }
            }
            SettingsGroupCard("代理方式") {
                SettingsRow(icon: "network", title: "跟随系统", detail: "URLSession 使用 macOS 系统代理配置；此处不声称存在独立代理。") {
                    Text("系统默认").font(.system(size: 10.5)).foregroundStyle(CodexTheme.secondary)
                }
                SettingsRow(icon: "slider.horizontal.3", title: "自定义代理", detail: "手动配置 HTTP/SOCKS 代理、认证或绕过规则。", availability: .unavailable, reason: "自定义代理配置当前不支持。") {
                    SettingsUnavailablePicker(title: "未接入", reason: "自定义代理当前不支持。")
                }
                SettingsRow(icon: "square.and.arrow.down", title: "保存配置", detail: "保存独立网络与代理设置。", availability: .unavailable, reason: "没有可保存的自定义网络配置。", showsDivider: false) {
                    SettingsUnavailableButton(title: "保存", reason: "自定义网络配置当前不支持。")
                }
            }
            if !devices.isEmpty {
                SettingsGroupCard("账户设备") {
                    ForEach(devices) { device in
                        SettingsRow(
                            icon: device.current == true ? "laptopcomputer" : "display",
                            title: (device.name?.isEmpty == false ? device.name! : "未知设备") + (device.current == true ? " · 当前设备" : ""),
                            detail: "\(device.platform ?? "macOS") · 最近使用 \(device.lastUsedAt ?? "未知")"
                        ) {
                            if device.current != true {
                                Button("吊销", role: .destructive) { onRevokeDevice(device) }
                                    .controlSize(.small)
                            }
                        }
                    }
                    SettingsRow(icon: "rectangle.portrait.and.arrow.right", title: "退出所有设备", detail: "吊销该账户的全部设备、访问与刷新会话；包括当前设备。", showsDivider: false) {
                        Button("全部退出", role: .destructive, action: onLogoutAllDevices).controlSize(.small)
                    }
                }
            }
            SettingsGroupCard("本机凭据与记录") {
                SettingsRow(icon: "key", title: "清除所有模型 API Key", detail: "删除 \(modelProfileCount) 个模型配置在 Keychain 中的密钥；模型名称、Base URL 和本地对话保留。", showsDivider: true) {
                    Button("清除 Key", role: .destructive, action: onRemoveAllAPIKeys)
                        .controlSize(.small)
                        .disabled(modelProfileCount == 0)
                }
                SettingsRow(icon: "list.bullet", title: "清除本地审计记录", detail: "仅清除当前 Agent 工作区的审计事件，不删除任务、对话、文献或运行历史。", showsDivider: false) {
                    Button("清除记录", role: .destructive, action: onClearAudit).controlSize(.small)
                }
            }
            if cloudAccountSignedIn {
                SettingsGroupCard("账户数据") {
                    SettingsRow(icon: "trash", title: "删除云端账户", detail: "需再次验证密码。删除后认证、设备和会话不可用；积分与流水按账户删除流程处理。", showsDivider: false) {
                        Button("删除账户…", role: .destructive, action: onDeleteAccount).controlSize(.small)
                    }
                }
            }
            if !legacyItems.isEmpty {
                SettingsGroupCard("旧远程连接数据") {
                    ForEach(legacyItems) { item in
                        SettingsRow(icon: "trash", title: item.directoryName, detail: item.summary) {
                            Button("清理…", role: .destructive, action: onCleanLegacy)
                                .controlSize(.small)
                        }
                    }
                    Text("只删除旧 Node 控制平面的 control-plane 目录，不删除工作区、模型 Key、云端会话或更新包。删除前会再次确认。")
                        .font(.system(size: 9.5))
                        .foregroundStyle(CodexTheme.tertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }
}

struct SettingsGatewaySummary: Identifiable, Equatable {
    let id: UUID
    let name: String
    let endpoint: String
    let isEnabled: Bool
}

enum SettingsDiagnosisState: Equatable {
    case idle
    case running
    case success(String)
    case failure(String)

    var detail: String {
        switch self {
        case .idle: "未运行诊断。点击后才会请求真实 Cloudflare 中继 /v1/health。"
        case .running: "正在请求健康检查…"
        case .success(let message): message
        case .failure(let message): "诊断失败：\(message)"
        }
    }

    var isRunning: Bool { self == .running }
}
