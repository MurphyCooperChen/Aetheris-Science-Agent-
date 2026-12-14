import SwiftUI

struct SettingsApp: View {
    @Environment(WorkspaceStore.self) private var store
    @State private var showingResetConfirmation = false

    var body: some View {
        TabView {
            general
                .tabItem { Label("通用", systemImage: "gearshape") }
            privacy
                .tabItem { Label("数据与隐私", systemImage: "lock.shield") }
            about
                .tabItem { Label("关于", systemImage: "info.circle") }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var general: some View {
        @Bindable var store = store
        return Form {
            Section("工作区") {
                TextField("名称", text: $store.settings.workspaceName)
                Picker("外观", selection: $store.settings.appearance) {
                    ForEach(AppearanceMode.allCases) { mode in
                        Text(mode.rawValue).tag(mode)
                    }
                }
                Toggle("显示桌面研究网格", isOn: $store.settings.showsDesktopGrid)
                Toggle("显示桌面信息组件", isOn: $store.settings.showsDesktopWidgets)
                Toggle("减少动态效果", isOn: $store.settings.reducedMotion)
            }
            Section("说明") {
                Text("外观设置会立即应用。桌面窗口的位置仅在当前运行期间保留。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .onChange(of: store.settings) { _, _ in store.save() }
    }

    private var privacy: some View {
        Form {
            Section("本地数据") {
                LabeledContent("存储位置") {
                    Text(store.supportDirectory.path)
                        .font(.caption.monospaced())
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .frame(maxWidth: 330)
                }
                Button("在访达中打开数据目录") {
                    store.revealDataDirectory()
                }
                Text("项目、笔记、题录、CSV 副本和导入的 PDF 均保存在这里。应用不会上传这些内容。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Section("重置") {
                Button("恢复示例工作区", role: .destructive) {
                    showingResetConfirmation = true
                }
                Text("这会删除你创建的项目、文献、数据集及已导入的附件。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .confirmationDialog(
            "重置整个工作区？",
            isPresented: $showingResetConfirmation,
            titleVisibility: .visible
        ) {
            Button("删除并恢复示例", role: .destructive) {
                do {
                    try store.resetWorkspace()
                } catch {
                    store.report(error)
                }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("此操作无法撤销。建议先在访达中备份整个 Aetheris 工作区。")
        }
    }

    private var about: some View {
        VStack(spacing: 18) {
            Image(systemName: "atom")
                .font(.system(size: 56, weight: .light))
                .foregroundStyle(Color.accentColor)
            Text("LabCrew")
                .font(.largeTitle.weight(.semibold))
            Text("科研工作台 · 0.3.0")
                .foregroundStyle(.secondary)
            Text("一个运行在 macOS 中的桌面式科研工作空间。\n从课题、文献和数据开始，逐步构建可复现的研究流程。")
                .multilineTextAlignment(.center)
                .font(.callout)
                .foregroundStyle(.secondary)
            Spacer()
            Text("SwiftUI · AppKit · PDFKit · Charts")
                .font(.caption2)
                .foregroundStyle(.tertiary)
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
