import SwiftUI

struct ResourceNameRequest: Identifiable {
    enum Kind: String {
        case task = "研究任务"
        case conversation = "对话"
        case workflow = "工作流"
    }

    let id = UUID()
    let kind: Kind
    var name: String = ""
    var projectID: UUID?
    var field: String = "通用理工科"
    var onCommit: (String, UUID?, String) -> Void
}

struct ResourceNameSheet: View {
    let request: ResourceNameRequest
    let projects: [ResearchProject]
    let onCreate: (ResourceNameRequest) -> Void
    let onCancel: () -> Void

    @State private var name: String
    @State private var projectID: UUID?
    @State private var field: String
    @FocusState private var nameFieldFocused: Bool

    init(request: ResourceNameRequest, projects: [ResearchProject], onCreate: @escaping (ResourceNameRequest) -> Void, onCancel: @escaping () -> Void) {
        self.request = request
        self.projects = projects
        self.onCreate = onCreate
        self.onCancel = onCancel
        _name = State(initialValue: request.name)
        _projectID = State(initialValue: request.projectID)
        _field = State(initialValue: request.field)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 17) {
            Text("新建\(request.kind.rawValue)")
                .font(.system(size: 16, weight: .semibold))
            Text("先命名，再开始。之后仍可通过行右侧的 ··· 菜单重命名或转移。")
                .font(.system(size: 11))
                .foregroundStyle(CodexTheme.secondary)

            VStack(alignment: .leading, spacing: 7) {
                CodexSectionLabel(text: "名称")
                TextField("例如：钙钛矿文献比较 / 周三实验复盘", text: $name)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12.5))
                    .padding(10)
                    .background(CodexTheme.input, in: RoundedRectangle(cornerRadius: 7))
                    .overlay { RoundedRectangle(cornerRadius: 7).stroke(CodexTheme.border) }
                    .onSubmit(create)
                    .focused($nameFieldFocused)
            }

            VStack(alignment: .leading, spacing: 7) {
                CodexSectionLabel(text: "所属项目")
                Picker("所属项目", selection: $projectID) {
                    if request.kind == .task {
                        Text(projects.isEmpty ? "将创建同名研究项目" : "自动选择当前项目").tag(UUID?.none)
                    } else {
                        Text("未归类").tag(UUID?.none)
                    }
                    ForEach(projects) { project in
                        Text(project.name).tag(Optional(project.id))
                    }
                }
                .labelsHidden()
            }

            VStack(alignment: .leading, spacing: 7) {
                CodexSectionLabel(text: "研究领域（可选，支持交叉学科）")
                TextField("例如：材料科学 + 机器学习", text: $field)
                    .textFieldStyle(.roundedBorder)
            }

            HStack {
                Spacer()
                Button("取消", action: onCancel)
                    .keyboardShortcut(.cancelAction)
                Button("创建", action: create)
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(trimmedName.isEmpty)
            }
        }
        .padding(22)
        .frame(width: 450)
        .background(CodexTheme.background)
        .onAppear { nameFieldFocused = true }
    }

    private var trimmedName: String {
        name.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func create() {
        guard !trimmedName.isEmpty else { return }
        var updated = request
        updated.name = trimmedName
        updated.projectID = projectID
        updated.field = field
        onCreate(updated)
    }
}

struct RenameResourceSheet: View {
    let title: String
    let initialName: String
    let onSave: (String) -> Void
    let onCancel: () -> Void

    @State private var name: String

    init(title: String, initialName: String, onSave: @escaping (String) -> Void, onCancel: @escaping () -> Void) {
        self.title = title
        self.initialName = initialName
        self.onSave = onSave
        self.onCancel = onCancel
        _name = State(initialValue: initialName)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(title).font(.system(size: 15, weight: .semibold))
            TextField("名称", text: $name)
                .textFieldStyle(.plain)
                .font(.system(size: 12))
                .padding(9)
                .background(CodexTheme.input, in: RoundedRectangle(cornerRadius: 6))
                .overlay { RoundedRectangle(cornerRadius: 6).stroke(CodexTheme.border) }
                .onSubmit(save)
            HStack {
                Spacer()
                Button("取消", action: onCancel).keyboardShortcut(.cancelAction)
                Button("保存", action: save)
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 390)
        .background(CodexTheme.background)
    }

    private func save() {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        onSave(trimmed)
    }
}

struct MoveResourceSheet: View {
    let title: String
    let projects: [ResearchProject]
    let currentProjectID: UUID?
    let onMove: (UUID?) -> Void
    let onCancel: () -> Void

    @State private var projectID: UUID?

    init(title: String, projects: [ResearchProject], currentProjectID: UUID?, onMove: @escaping (UUID?) -> Void, onCancel: @escaping () -> Void) {
        self.title = title
        self.projects = projects
        self.currentProjectID = currentProjectID
        self.onMove = onMove
        self.onCancel = onCancel
        _projectID = State(initialValue: currentProjectID)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("转移\(title)").font(.system(size: 15, weight: .semibold))
            Text("只改变归属，不复制项目资料或运行产物。")
                .font(.system(size: 10.5))
                .foregroundStyle(CodexTheme.secondary)
            Picker("所属项目", selection: $projectID) {
                Text("未归类").tag(UUID?.none)
                ForEach(projects) { project in
                    Text(project.name).tag(Optional(project.id))
                }
            }
            .labelsHidden()
            HStack {
                Spacer()
                Button("取消", action: onCancel).keyboardShortcut(.cancelAction)
                Button("转移") { onMove(projectID) }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 390)
        .background(CodexTheme.background)
    }
}
