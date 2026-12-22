import SwiftUI
import AppKit

struct GlobalSearchView: View {
    let results: [GlobalSearchResult]
    let query: String
    /// A debounced/background scan for the current query is still running.
    var searching = false
    var onQueryChange: (String) -> Void
    var onSelect: (GlobalSearchResult) -> Void
    var onCancel: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass").foregroundStyle(CodexTheme.tertiary)
                TextField("搜索对话、任务、论文、工作流、产物和文件", text: Binding(
                    get: { query }, set: onQueryChange
                ))
                .textFieldStyle(.plain)
                .font(.system(size: 13))
                .onExitCommand(perform: onCancel)
                Button("取消", action: onCancel)
                    .buttonStyle(.plain)
                    .font(.system(size: 10))
            }
            .padding(16)
            .background(CodexTheme.input)

            Divider()
            if query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                empty("输入标题、文件名或对话内容")
            } else if searching && results.isEmpty {
                empty("搜索中…")
            } else if results.isEmpty {
                empty("没有匹配结果；内部配置、密钥和构建目录不参与搜索。")
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(GlobalSearchKind.allCases) { kind in
                            let group = results.filter { $0.kind == kind }
                            if !group.isEmpty {
                                Text(kind.title)
                                    .font(.system(size: 9, weight: .semibold))
                                    .foregroundStyle(CodexTheme.tertiary)
                                    .padding(.horizontal, 16)
                                    .padding(.top, 12)
                                ForEach(group) { result in
                                    Button { onSelect(result) } label: {
                                        HStack(spacing: 10) {
                                            Image(systemName: kind.symbol)
                                                .frame(width: 18)
                                                .foregroundStyle(CodexTheme.secondary)
                                            VStack(alignment: .leading, spacing: 3) {
                                                Text(result.title).font(.system(size: 11, weight: .medium)).lineLimit(1)
                                                Text(result.detail).font(.system(size: 9)).foregroundStyle(CodexTheme.tertiary).lineLimit(2)
                                            }
                                            Spacer()
                                        }
                                        .padding(.horizontal, 16)
                                        .frame(minHeight: 48)
                                        .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }
                    }
                    .padding(.bottom, 16)
                }
            }
        }
        .frame(width: 720, height: 520)
        .background(CodexTheme.background)
    }

    private func empty(_ text: String) -> some View {
        VStack {
            Spacer()
            Text(text).font(.system(size: 11)).foregroundStyle(CodexTheme.tertiary)
            Spacer()
        }
    }
}
