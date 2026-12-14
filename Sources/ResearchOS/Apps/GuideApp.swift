import SwiftUI

private enum GuideChapter: String, CaseIterable, Identifiable {
    case gettingStarted = "快速入门"
    case desktop = "桌面与程序坞"
    case windows = "窗口与菜单"
    case keyboard = "键盘快捷键"
    case apps = "内置应用"
    case files = "文件与隐私"
    case design = "UI 设计准则"
    case parity = "逐项对照表"
    case differences = "与 macOS 的边界"

    var id: String { rawValue }
    var symbol: String {
        switch self {
        case .gettingStarted: "flag"
        case .desktop: "menubar.rectangle"
        case .windows: "macwindow"
        case .keyboard: "keyboard"
        case .apps: "square.grid.2x2"
        case .files: "folder.badge.person.crop"
        case .design: "paintbrush"
        case .parity: "checklist"
        case .differences: "info.circle"
        }
    }
}

private struct ShortcutItem: Identifiable {
    let id = UUID()
    let keys: String
    let action: String
    let scope: String
}

private struct DesignTokenRow: Identifiable {
    let id = UUID()
    let name: String
    let value: String
    let usage: String
}

struct GuideApp: View {
    @Environment(WindowManager.self) private var windows
    @Environment(WorkspaceStore.self) private var store
    @State private var chapter: GuideChapter = .gettingStarted
    @State private var searchText = ""

    private let shortcuts: [ShortcutItem] = [
        ShortcutItem(keys: "⌘ K", action: "打开聚焦式搜索，查找应用、项目、文献和数据", scope: "LabCrew"),
        ShortcutItem(keys: "⌘ 空格", action: "macOS 聚焦搜索；由系统接管，应用不占用", scope: "macOS"),
        ShortcutItem(keys: "⌘ ⌥ 空格", action: "从访达进行聚焦搜索；由系统接管", scope: "macOS"),
        ShortcutItem(keys: "⌘ ⌥ Space", action: "打开 Aetheris 启动台", scope: "LabCrew"),
        ShortcutItem(keys: "⌘ N", action: "新建研究项目", scope: "项目"),
        ShortcutItem(keys: "⌘ O", action: "打开并导入 PDF、CSV 或 TSV", scope: "文件"),
        ShortcutItem(keys: "⌘ S", action: "立即保存工作区；普通编辑也会自动保存", scope: "全局"),
        ShortcutItem(keys: "⌘ W", action: "关闭最前方的 Aetheris 内部窗口", scope: "窗口"),
        ShortcutItem(keys: "⌥ ⌘ W", action: "关闭全部 Aetheris 内部窗口；不会删除研究数据", scope: "窗口"),
        ShortcutItem(keys: "⌘ M", action: "最小化最前方的内部窗口到 Dock", scope: "窗口"),
        ShortcutItem(keys: "⌥ ⌘ M", action: "最小化全部内部窗口", scope: "窗口"),
        ShortcutItem(keys: "⌃ ⌘ F", action: "切换 macOS 原生全屏幕", scope: "窗口"),
        ShortcutItem(keys: "⌃ ↑", action: "真实 macOS 调度中心；由系统接管", scope: "macOS"),
        ShortcutItem(keys: "⌃ ⌥ ↑", action: "Aetheris 窗口概览与桌面空间", scope: "窗口"),
        ShortcutItem(keys: "⌘ `", action: "切换到下一个内部窗口", scope: "窗口"),
        ShortcutItem(keys: "⌘ Tab", action: "在 macOS 应用之间切换；由系统接管", scope: "macOS"),
        ShortcutItem(keys: "⌘ H", action: "隐藏当前 macOS 应用；由系统应用菜单提供", scope: "macOS"),
        ShortcutItem(keys: "⌥ ⌘ H", action: "隐藏其他 macOS 应用；由系统提供", scope: "macOS"),
        ShortcutItem(keys: "⌘ Q", action: "退出 Aetheris；本地数据已自动保存", scope: "应用"),
        ShortcutItem(keys: "⌘ ,", action: "打开系统设置", scope: "设置"),
        ShortcutItem(keys: "⌘ 1", action: "打开访达", scope: "应用"),
        ShortcutItem(keys: "⌘ 2", action: "打开研究总览", scope: "应用"),
        ShortcutItem(keys: "⌘ 3", action: "打开科研项目", scope: "应用"),
        ShortcutItem(keys: "⌘ 4", action: "打开文献库", scope: "应用"),
        ShortcutItem(keys: "⌘ 5", action: "打开数据台", scope: "应用"),
        ShortcutItem(keys: "⌘ 6", action: "打开使用手册", scope: "应用"),
        ShortcutItem(keys: "⌘ 7", action: "打开系统设置", scope: "应用"),
        ShortcutItem(keys: "⇧ ⌘ ?", action: "打开 Aetheris 使用手册", scope: "帮助"),
        ShortcutItem(keys: "⌥ ⌘ 1…7", action: "切换到编号对应的已打开内部窗口", scope: "窗口"),
        ShortcutItem(keys: "⌘ Z", action: "撤销文本编辑等系统操作", scope: "编辑"),
        ShortcutItem(keys: "⇧ ⌘ Z", action: "重做", scope: "编辑"),
        ShortcutItem(keys: "⌘ X / C / V", action: "剪切、拷贝、粘贴", scope: "编辑"),
        ShortcutItem(keys: "⌘ A", action: "全选当前文本或列表内容", scope: "编辑"),
        ShortcutItem(keys: "⌘ F", action: "查找当前内容；当前版本请使用各应用搜索框，统一 ⌘F 聚焦尚未接入", scope: "暂未统一"),
        ShortcutItem(keys: "⌘ P", action: "打印；当前版本尚未接入打印流程", scope: "暂未实现"),
        ShortcutItem(keys: "Space", action: "访达快速查看是 macOS 系统能力；内部文件的快速预览尚未实现", scope: "暂未实现"),
        ShortcutItem(keys: "⇧ ⌘ 3 / 4 / 5", action: "macOS 截屏、区域截屏与录屏", scope: "macOS"),
        ShortcutItem(keys: "⌃ ⌘ Q", action: "锁定 Mac；不会退出 Aetheris", scope: "macOS")
    ]

    private let tokens: [DesignTokenRow] = [
        DesignTokenRow(name: "字体", value: "SF Pro / 系统文本样式", usage: "标题、正文、标签与数字；不引入 Web 字体"),
        DesignTokenRow(name: "图标", value: "SF Symbols", usage: "统一线性与填充符号；仅访达保留类似 Finder 的蓝色识别图形"),
        DesignTokenRow(name: "主色", value: "macOS Accent Color", usage: "选中状态、主要按钮、进度和焦点"),
        DesignTokenRow(name: "窗口", value: "Google 之外的系统材质 / .bar、.regularMaterial", usage: "标题栏、边栏、Dock 与弹出层"),
        DesignTokenRow(name: "背景", value: "系统桌面壁纸 + 柔和遮罩", usage: "默认不显示工程网格和大面积渐变光晕"),
        DesignTokenRow(name: "间距", value: "8 pt 基础网格，4 pt 半档", usage: "常用 8、12、16、24；控件遵循系统默认高度"),
        DesignTokenRow(name: "圆角", value: "控件 6–8 pt；窗口 10–14 pt", usage: "遵循系统控件与窗口层级，不统一使用大圆角卡片"),
        DesignTokenRow(name: "侧栏", value: "NavigationSplitView + List", usage: "访达、项目、文献和数据的 Source List 导航"),
        DesignTokenRow(name: "反馈", value: "Spring 动画，短时长", usage: "最小化、启动台和窗口聚焦；尊重“减少动态效果”"),
        DesignTokenRow(name: "可访问性", value: "Label、Hint、键盘焦点、动态字体", usage: "图标按钮必须有名称，不仅依赖颜色表达状态")
    ]

    private var filteredShortcuts: [ShortcutItem] {
        guard !searchText.isEmpty else { return shortcuts }
        return shortcuts.filter {
            $0.keys.localizedCaseInsensitiveContains(searchText) ||
            $0.action.localizedCaseInsensitiveContains(searchText) ||
            $0.scope.localizedCaseInsensitiveContains(searchText)
        }
    }

    var body: some View {
        NavigationSplitView {
            List(selection: $chapter) {
                Section("Aetheris 帮助") {
                    ForEach(GuideChapter.allCases) { item in
                        Label(item.rawValue, systemImage: item.symbol)
                            .tag(item)
                    }
                }
                Section("版本") {
                    Label("0.2.0 · macOS 14+", systemImage: "checkmark.seal")
                        .foregroundStyle(.secondary)
                }
            }
            .navigationSplitViewColumnWidth(min: 200, ideal: 220, max: 280)
        } detail: {
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    chapterHeader
                    Divider()
                    chapterContent
                }
                .padding(28)
                .frame(maxWidth: 760, alignment: .leading)
            }
            .background(Color(nsColor: .textBackgroundColor))
        }
        .searchable(text: $searchText, placement: .toolbar, prompt: "搜索快捷键或帮助主题")
        .onChange(of: searchText) { _, newValue in
            if !newValue.isEmpty { chapter = .keyboard }
        }
        .onAppear {
            if let anchor = windows.guideAnchor, anchor == "shortcuts" {
                chapter = .keyboard
                windows.guideAnchor = nil
            }
        }
        .onChange(of: windows.guideAnchor) { _, anchor in
            if anchor == "shortcuts" {
                chapter = .keyboard
                windows.guideAnchor = nil
            }
        }
    }

    private var chapterHeader: some View {
        HStack(spacing: 16) {
            Image(systemName: chapter.symbol)
                .font(.system(size: 34, weight: .regular))
                .foregroundStyle(Color.accentColor)
                .frame(width: 48, height: 48)
            VStack(alignment: .leading, spacing: 4) {
                Text(chapter.rawValue)
                    .font(.largeTitle.weight(.semibold))
                Text("Aetheris 使用手册")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder
    private var chapterContent: some View {
        switch chapter {
        case .gettingStarted: gettingStarted
        case .desktop: desktopChapter
        case .windows: windowsChapter
        case .keyboard: keyboardChapter
        case .apps: appsChapter
        case .files: filesChapter
        case .design: designChapter
        case .parity: parityChapter
        case .differences: differencesChapter
        }
    }

    private func helpSection(_ title: String, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title)
                .font(.headline)
            content()
        }
    }

    private func bullet(_ title: String, _ detail: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "checkmark.circle.fill")
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.top, 3)
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.callout.weight(.medium))
                Text(detail)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var gettingStarted: some View {
        VStack(alignment: .leading, spacing: 20) {
            Text("Aetheris 是运行在 macOS 中的桌面式科研工作空间。它不是虚拟机，也不替代 macOS；它在一个应用内部提供访达式导航、窗口、Dock 和科研应用。")
                .font(.callout)
                .lineSpacing(5)
            helpSection("建议的开始顺序") {
                bullet("1. 建立课题", "打开“科研项目”，创建项目并添加研究问题、任务和笔记。")
                bullet("2. 收集文献", "把 PDF 导入“文献库”，补充作者、年份、DOI、标签和阅读笔记。")
                bullet("3. 检查数据", "将 CSV 或 TSV 导入“数据台”，查看字段、描述统计和数值趋势。")
                bullet("4. 从访达回到上下文", "访达集中显示项目、文献和数据；双击结果可进入对应应用。")
                bullet("5. 随时找到内容", "按 ⌘K 搜索，或用 ⌘Tab 切换到其他 macOS 应用。")
            }
            Button("查看全部键盘快捷键") { chapter = .keyboard }
                .buttonStyle(.borderedProminent)
        }
    }

    private var desktopChapter: some View {
        VStack(alignment: .leading, spacing: 20) {
            helpSection("屏幕顶部") {
                bullet("macOS 系统菜单栏", "最上方仍是真实 macOS 菜单，包括苹果菜单、Aetheris、文件、编辑、显示、窗口和帮助。右侧的 Wi‑Fi、电池、时间等由 macOS 管理。")
                bullet("Aetheris 显示菜单", "提供搜索、启动台、应用编号和全屏幕命令。")
            }
            helpSection("桌面") {
                bullet("壁纸", "默认读取当前 Mac 的桌面壁纸，让工作空间与系统外观一致。")
                bullet("桌面图标", "左侧是常用应用入口；可在系统设置中关闭额外的桌面组件和网格。")
            }
            helpSection("程序坞") {
                bullet("打开与切换", "点按图标打开或聚焦应用；最小化的窗口会收进 Dock，点按对应图标恢复。")
                bullet("运行指示", "图标下方的小点表示该内部应用已有打开的窗口。")
                bullet("启动台", "Dock 右侧的九宫格图标显示全部内置应用。")
                bullet("系统 Dock", "屏幕最底部或侧边的 macOS Dock 仍由系统控制；Aetheris 的 Dock 位于应用窗口内部。")
            }
        }
    }

    private var windowsChapter: some View {
        VStack(alignment: .leading, spacing: 20) {
            helpSection("交通灯按钮") {
                bullet("红色：关闭", "关闭内部窗口；项目、笔记和已导入文件不会被删除。")
                bullet("黄色：最小化", "窗口收到 Aetheris 的 Dock 中；再次点按应用图标恢复。")
                bullet("绿色：缩放", "在当前工作区内放大或还原窗口。⌃⌘F 则使用 macOS 原生全屏幕。")
            }
            helpSection("移动与调整大小") {
                bullet("拖动标题栏", "移动内部窗口。双击标题栏也可缩放。")
                bullet("拖動右下角", "调整窗口大小。项目、文献和数据窗口使用系统分栏结构。")
                bullet("聚焦与层级", "点按窗口任意位置将其带到最前；“窗口”菜单可直接选择已打开窗口。")
            }
            helpSection("标准编辑操作") {
                Text("在文本框、笔记或搜索框中，可继续使用 macOS 的方向键、⌘A、⌘C、⌘V、⌘X、⌘Z 和 ⇧⌘Z。它们由系统文本控件处理。")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var keyboardChapter: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("菜单中显示的符号：⌘ Command、⌥ Option、⌃ Control、⇧ Shift。标为“macOS”的快捷键不会被 Aetheris 截获。")
                .font(.callout)
                .foregroundStyle(.secondary)
            VStack(spacing: 0) {
                HStack {
                    Text("快捷键").frame(width: 170, alignment: .leading)
                    Text("操作").frame(maxWidth: .infinity, alignment: .leading)
                    Text("范围").frame(width: 100, alignment: .trailing)
                }
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .padding(10)
                .background(.bar)
                Divider()
                ForEach(filteredShortcuts) { shortcut in
                    HStack(alignment: .top, spacing: 12) {
                        Text(shortcut.keys)
                            .font(.caption.monospaced())
                            .frame(width: 170, alignment: .leading)
                        Text(shortcut.action)
                            .font(.caption)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Text(shortcut.scope)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .frame(width: 100, alignment: .trailing)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    Divider().opacity(0.5)
                }
            }
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8))
            .overlay {
                RoundedRectangle(cornerRadius: 8).stroke(.separator.opacity(0.5))
            }
        }
    }

    private var appsChapter: some View {
        VStack(alignment: .leading, spacing: 18) {
            ForEach(AppID.allCases) { app in
                HStack(alignment: .top, spacing: 14) {
                    AppIcon(app: app, size: 38)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(app.displayName)
                            .font(.headline)
                        Text(app.subtitle)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Text("⌘\(AppID.allCases.firstIndex(of: app).map { $0 + 1 } ?? 0)")
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                }
            }
            Text("后续科研能力会继续加入这个统一应用框架，而不是绕开桌面另做独立网页。")
                .font(.callout)
                .foregroundStyle(.secondary)
        }
    }

    private var filesChapter: some View {
        VStack(alignment: .leading, spacing: 20) {
            helpSection("自动保存") {
                Text("项目修改、任务状态、题录、标签、阅读笔记和关联关系会写入本地工作区。⌘S 可立即保存；应用退出前也会保留已提交的修改。")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            helpSection("文件位置") {
                Text("工作区是你首次启动时选择的文件夹。Papers 保存 PDF 副本，Datasets 保存 CSV/TSV 副本，Runs/Artifacts 保存运行记录与产物，workspace.json 保存题录、项目和设置。应用级最近列表位于 ~/Library/Application Support/Aetheris/。")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                Button("在访达中打开当前工作区") {
                    NSWorkspace.shared.open(store.supportDirectory)
                }
                .buttonStyle(.bordered)
            }
            helpSection("隐私边界") {
                bullet("本地优先", "当前版本没有账号、云同步、论文检索服务或数据分析上传。")
                bullet("复制而非引用", "导入后，原位置的 PDF 或 CSV 被移动、删除，通常不影响已导入副本。")
                bullet("删除需确认", "删除文献会同时删除其 PDF 副本；删除数据集会删除本地数据副本。项目删除不会删除这些文件。")
                bullet("开源许可", "客户端与 Cloudflare Worker 源码以 Apache-2.0 开源（github.com/MurphyCooperChen/Aetheris-Science-Agent-）；Apple 系统框架不随仓库分发；没有遥测；项目名与 Logo 不在许可证授权范围内。")
            }
        }
    }

    private var designChapter: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("界面以 Apple Human Interface Guidelines 和当前 macOS 系统语言为基准。优先使用原生控件，而不是用 CSS 或自绘控件模仿另一套操作系统。")
                .font(.callout)
                .lineSpacing(5)
            VStack(spacing: 0) {
                ForEach(tokens) { token in
                    VStack(alignment: .leading, spacing: 5) {
                        HStack {
                            Text(token.name).font(.callout.weight(.semibold))
                            Spacer()
                            Text(token.value).font(.caption).foregroundStyle(.secondary)
                        }
                        Text(token.usage)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 10)
                    Divider().opacity(0.5)
                }
            }
            Link("阅读 Apple Human Interface Guidelines（macOS）",
                 destination: URL(string: "https://developer.apple.com/design/human-interface-guidelines/macos")!)
                .font(.callout)
            Link("Mac 键盘快捷键官方说明",
                 destination: URL(string: "https://support.apple.com/zh-cn/102650")!)
                .font(.callout)
        }
    }

    private var parityChapter: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("参照当前 Mac 的 macOS 27.3 Beta 外观与交互。状态说明：已模拟＝可在 Aetheris 内操作；系统接管＝仍由真实 macOS 处理；未实现＝当前版本没有对应能力。")
                .font(.callout)
                .foregroundStyle(.secondary)
            let rows: [(String, String, String)] = [
                ("屏幕顶部系统菜单", "系统接管", "苹果菜单、真实应用菜单、Wi‑Fi/电池/时间由 macOS 管理"),
                ("Aetheris 桌面菜单", "已模拟", "文件、编辑、显示、窗口、帮助与内部窗口命令"),
                ("控制中心", "界面模拟", "Wi‑Fi、蓝牙、隔空投送、专注模式、亮度和音量为本地状态，不修改系统"),
                ("通知中心与日历", "已模拟", "显示示例通知、日期时间；可清除、点击跳转；不读取真实系统通知"),
                ("调度中心", "已模拟", "窗口概览、最小化标识、空间选择和添加空间；不控制真实 Spaces"),
                ("程序坞", "已模拟", "打开、聚焦、最小化恢复、运行指示和右键菜单；不是系统 Dock"),
                ("启动台", "已模拟", "应用搜索与打开；尚未实现多页文件夹和拖拽排序"),
                ("聚焦搜索", "已模拟", "⌘K 搜索应用、项目、文献和数据；⌘空格仍是系统聚焦"),
                ("访达", "部分模拟", "分类、搜索、图标/列表/分栏/画廊及内部快速查看；不是完整文件系统管理器"),
                ("窗口交通灯", "已模拟", "关闭、最小化、缩放、拖动、右下角调整大小；不是真实 NSWindow"),
                ("全屏", "系统接管", "⌃⌘F 操作承载 Aetheris 的真实 macOS 窗口"),
                ("辅助功能", "持续完善", "已有基础标签，完整键盘焦点链、VoiceOver 和动态字体仍需逐项验收"),
                ("连拍快照、接力、通用控制", "未实现", "依赖系统私有服务和硬件能力，不属于当前模拟范围"),
                ("运行真实 Mac 应用", "未实现", "内部窗口只能运行 Aetheris 自带应用")
            ]
            ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                HStack(alignment: .top, spacing: 12) {
                    Text(row.0)
                        .font(.callout.weight(.medium))
                        .frame(width: 160, alignment: .leading)
                    Text(row.1)
                        .font(.caption2.weight(.semibold))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(Color.accentColor.opacity(0.12), in: Capsule())
                        .frame(width: 76)
                    Text(row.2)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(.vertical, 6)
                Divider().opacity(0.4)
            }
        }
    }

    private var differencesChapter: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("为避免把“像 macOS”误认为“就是 macOS”，以下边界需要明确：")
                .font(.callout)
            bullet("运行层级", "Aetheris 是普通 macOS 应用；内部窗口不是真正的 NSWindow，因此不会出现在 macOS 的调度中心或系统窗口列表中。")
            bullet("应用切换", "⌘Tab 切换 macOS 应用；⌘` 在 Aetheris 内部窗口间切换。")
            bullet("系统菜单", "屏幕最上方的苹果菜单、系统状态和其他 macOS 菜单仍属于真实系统。Aetheris 只定义自己的应用菜单。")
            bullet("文件关联", "尚未注册为系统默认 PDF、CSV 或项目编辑器；可通过应用内导入，或使用 ⌘O。")
            bullet("聚焦与 Siri", "⌘空格 和系统聚焦不会搜索 Aetheris 内部数据库；⌘K 只搜索本应用内容。")
            bullet("辅助功能与自动化", "内部自绘窗口的 VoiceOver、完整键盘焦点链和辅助功能检查仍需继续完善。")
            bullet("图标", "当前图标使用 SF Symbols 与系统材质，属于应用内的统一视觉；尚未制作经过 Apple Icon Composer 验证的正式 macOS App Icon。")
        }
    }
}
