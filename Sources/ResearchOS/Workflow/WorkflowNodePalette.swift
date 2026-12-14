import SwiftUI

@MainActor
enum WorkflowNodePaletteLayout {
    static let commonKinds = [
        "project_input",
        "read_papers",
        "read_dataset",
        "agent_analysis",
        "condition",
        "report_output",
        "note_approval"
    ]

    static func categoryGroups(from definitions: [WorkflowNodeDefinition], query: String) -> [WorkflowNodeCategoryGroup] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let filtered: [WorkflowNodeDefinition]
        if trimmed.isEmpty {
            filtered = definitions.filter(\.isAvailable)
        } else {
            filtered = definitions.filter { definition in
                guard definition.isAvailable else { return false }
                return definition.title.localizedCaseInsensitiveContains(trimmed)
                    || definition.category.localizedCaseInsensitiveContains(trimmed)
                    || definition.kind.localizedCaseInsensitiveContains(trimmed)
                    || definition.inputs.contains { $0.name.localizedCaseInsensitiveContains(trimmed) }
                    || definition.outputs.contains { $0.name.localizedCaseInsensitiveContains(trimmed) }
            }
        }
        let order = ["输入", "科研读取", "智能", "计算", "控制", "检索", "化学", "输出"]
        return Dictionary(grouping: filtered, by: \.category)
            .map { WorkflowNodeCategoryGroup(id: $0.key, title: $0.key, definitions: $0.value) }
            .sorted { lhs, rhs in
                let lhsIndex = order.firstIndex(of: lhs.title) ?? order.count
                let rhsIndex = order.firstIndex(of: rhs.title) ?? order.count
                return lhsIndex == rhsIndex ? lhs.title < rhs.title : lhsIndex < rhsIndex
            }
    }
}

struct WorkflowNodeQuickAddMenu: View {
    let definitions: [WorkflowNodeDefinition]
    let onAdd: (WorkflowNodeDefinition) -> Void

    @State private var query = ""
    @FocusState private var searchFocused: Bool

    private var groups: [WorkflowNodeCategoryGroup] {
        WorkflowNodePaletteLayout.categoryGroups(from: definitions, query: query)
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(CodexTheme.tertiary)
                TextField("搜索节点、分类或端口", text: $query)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12))
                    .focused($searchFocused)
                if !query.isEmpty {
                    Button { query = "" } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 10))
                            .foregroundStyle(CodexTheme.tertiary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("清除搜索")
                }
            }
            .padding(.horizontal, 12)
            .frame(height: 42)

            Divider().overlay(CodexTheme.border)

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    if groups.isEmpty {
                        Text("没有匹配的可用节点")
                            .font(.system(size: 11))
                            .foregroundStyle(CodexTheme.tertiary)
                            .frame(maxWidth: .infinity, alignment: .center)
                            .padding(.vertical, 30)
                    }
                    ForEach(groups) { group in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(group.title)
                                .font(.system(size: 9, weight: .semibold))
                                .foregroundStyle(CodexTheme.tertiary)
                                .padding(.horizontal, 10)
                            ForEach(group.definitions, id: \.kind) { definition in
                                Button {
                                    onAdd(definition)
                                } label: {
                                    HStack(spacing: 9) {
                                        Image(systemName: definition.symbol)
                                            .font(.system(size: 10.5))
                                            .frame(width: 18)
                                            .foregroundStyle(CodexTheme.secondary)
                                        Text(definition.title)
                                            .font(.system(size: 11))
                                            .foregroundStyle(CodexTheme.text)
                                        Spacer(minLength: 8)
                                        Text(portSummary(definition))
                                            .font(.system(size: 8.5))
                                            .foregroundStyle(CodexTheme.tertiary)
                                        Image(systemName: "plus")
                                            .font(.system(size: 8, weight: .semibold))
                                            .foregroundStyle(CodexTheme.tertiary)
                                    }
                                    .padding(.horizontal, 10)
                                    .frame(height: 31)
                                    .contentShape(Rectangle())
                                    .background(CodexTheme.hover, in: RoundedRectangle(cornerRadius: 5))
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel("添加\(definition.title)")
                            }
                        }
                    }
                }
                .padding(10)
            }
            .frame(height: 330)
        }
        .frame(width: 310)
        .background(CodexTheme.raised)
        .onAppear { searchFocused = true }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("添加节点")
    }

    private func portSummary(_ definition: WorkflowNodeDefinition) -> String {
        let inputs = definition.inputs.count
        let outputs = definition.outputs.count
        return "\(inputs) 入 · \(outputs) 出"
    }
}

struct WorkflowNodeTray: View {
    let definitions: [WorkflowNodeDefinition]
    let onAdd: (WorkflowNodeDefinition) -> Void

    var body: some View {
        ViewThatFits(in: .horizontal) {
            tray(showDragHint: true)
            tray(showDragHint: false)
        }
        .padding(.horizontal, 12)
        .frame(height: 53)
        .background(CodexTheme.inspector.opacity(0.98))
        .overlay(alignment: .top) { Divider().overlay(CodexTheme.border) }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("常用节点托盘")
    }

    private func tray(showDragHint: Bool) -> some View {
        HStack(spacing: 8) {
            HStack(spacing: 5) {
                Image(systemName: "square.grid.2x2")
                    .font(.system(size: 9))
                Text("常用节点")
                    .font(.system(size: 9.5, weight: .medium))
                    .lineLimit(1)
                    .fixedSize()
            }
            .foregroundStyle(CodexTheme.tertiary)
            .padding(.trailing, 3)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(definitions, id: \.kind) { definition in
                        card(definition)
                    }
                }
                .padding(.horizontal, 1)
            }
            .frame(maxWidth: .infinity)

            if showDragHint {
                Text("拖到画布定位")
                    .font(.system(size: 8.5))
                    .foregroundStyle(CodexTheme.tertiary)
                    .lineLimit(1)
                    .fixedSize()
                    .padding(.leading, 4)
            }
        }
    }

    private func card(_ definition: WorkflowNodeDefinition) -> some View {
        Button { onAdd(definition) } label: {
            HStack(spacing: 6) {
                Image(systemName: definition.symbol)
                    .font(.system(size: 10))
                    .frame(width: 14)
                Text(definition.title)
                    .font(.system(size: 10, weight: .medium))
                    .lineLimit(1)
                Image(systemName: "plus")
                    .font(.system(size: 7.5, weight: .semibold))
                    .foregroundStyle(CodexTheme.tertiary)
            }
            .foregroundStyle(CodexTheme.secondary)
            .padding(.horizontal, 9)
            .frame(height: 31)
            .contentShape(RoundedRectangle(cornerRadius: 6))
            .background(CodexTheme.hover, in: RoundedRectangle(cornerRadius: 6))
            .overlay { RoundedRectangle(cornerRadius: 6).stroke(CodexTheme.border) }
        }
        .buttonStyle(.plain)
        .accessibilityLabel("添加\(definition.title)")
        .help("点击添加到画布中央，或拖到指定位置")
        .draggable(definition.kind) {
            HStack(spacing: 6) {
                Image(systemName: definition.symbol)
                Text(definition.title)
            }
            .font(.system(size: 10, weight: .medium))
            .foregroundStyle(CodexTheme.text)
            .padding(.horizontal, 10)
            .frame(height: 32)
            .background(CodexTheme.raised, in: RoundedRectangle(cornerRadius: 7))
            .overlay { RoundedRectangle(cornerRadius: 7).stroke(CodexTheme.strongBorder) }
        }
    }
}
