import SwiftUI

struct LaunchpadView: View {
    @Environment(WindowManager.self) private var windows
    @State private var query = ""
    @FocusState private var searchFocused: Bool

    private var apps: [AppID] {
        guard !query.isEmpty else { return AppID.allCases }
        return AppID.allCases.filter {
            $0.displayName.localizedCaseInsensitiveContains(query) ||
            $0.subtitle.localizedCaseInsensitiveContains(query)
        }
    }

    var body: some View {
        ZStack {
            Rectangle()
                .fill(.ultraThinMaterial)
                .ignoresSafeArea()
                .onTapGesture { dismiss() }

            VStack(spacing: 36) {
                HStack {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(.secondary)
                    TextField("搜索应用", text: $query)
                        .textFieldStyle(.plain)
                        .frame(width: 240)
                        .focused($searchFocused)
                        .onSubmit {
                            if let app = apps.first { open(app) }
                        }
                    Button {
                        dismiss()
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .keyboardShortcut(.escape, modifiers: [])
                    .accessibilityLabel("关闭启动台")
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 9)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
                .padding(.top, 72)

                LazyVGrid(columns: [GridItem(.adaptive(minimum: 132), spacing: 32)], spacing: 32) {
                    ForEach(apps) { app in
                        Button {
                            open(app)
                        } label: {
                            VStack(spacing: 10) {
                                AppIcon(app: app, size: 76)
                                Text(app.displayName)
                                    .font(.callout)
                                    .lineLimit(1)
                            }
                            .frame(width: 124)
                            .padding(.vertical, 8)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .frame(maxWidth: 900)
                .padding(.horizontal, 48)

                if apps.isEmpty {
                    Text("没有找到应用")
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }
        }
        .onAppear {
            query = ""
            searchFocused = true
        }
    }

    private func open(_ app: AppID) {
        windows.open(app)
        dismiss()
    }

    private func dismiss() {
        withAnimation(.spring(response: 0.25, dampingFraction: 0.9)) {
            windows.isLaunchpadVisible = false
        }
    }
}

struct SpotlightSearchView: View {
    @Environment(WorkspaceStore.self) private var store
    @Environment(WindowManager.self) private var windows
    @State private var query = ""
    @State private var selection = 0
    @FocusState private var searchFocused: Bool

    private struct Result: Identifiable {
        let id = UUID()
        let symbol: String
        let tint: Color
        let title: String
        let subtitle: String
        let action: () -> Void
    }

    private var results: [Result] {
        var items: [Result] = []
        let appResults = AppID.allCases.filter {
            query.isEmpty || $0.displayName.localizedCaseInsensitiveContains(query) ||
            $0.subtitle.localizedCaseInsensitiveContains(query)
        }
        items += appResults.prefix(query.isEmpty ? 5 : 3).map { app in
            Result(symbol: app.symbol, tint: app.tint, title: app.displayName, subtitle: app.subtitle) {
                windows.open(app)
            }
        }
        guard !query.isEmpty else { return items }

        items += store.projects.filter {
            $0.name.localizedCaseInsensitiveContains(query) || $0.summary.localizedCaseInsensitiveContains(query)
        }.prefix(3).map { project in
            Result(symbol: "folder.fill", tint: AppID.projects.tint, title: project.name, subtitle: "研究项目") {
                windows.openProject(id: project.id)
            }
        }
        items += store.papers.filter {
            $0.title.localizedCaseInsensitiveContains(query) || $0.authors.localizedCaseInsensitiveContains(query) ||
            $0.doi.localizedCaseInsensitiveContains(query)
        }.prefix(3).map { paper in
            Result(symbol: "doc.text.fill", tint: AppID.library.tint, title: paper.title,
                   subtitle: paper.authors.isEmpty ? "文献" : paper.authors) {
                windows.openPaper(id: paper.id)
            }
        }
        items += store.datasets.filter {
            $0.name.localizedCaseInsensitiveContains(query) || $0.headers.joined().localizedCaseInsensitiveContains(query)
        }.prefix(3).map { dataset in
            Result(symbol: "tablecells.fill", tint: AppID.data.tint, title: dataset.name,
                   subtitle: "\(dataset.rowCount) 行 · \(dataset.headers.count) 列") {
                windows.openDataset(id: dataset.id)
            }
        }
        return items
    }

    var body: some View {
        ZStack(alignment: .top) {
            Color.black.opacity(0.12)
                .ignoresSafeArea()
                .onTapGesture { close() }

            VStack(spacing: 0) {
                HStack(spacing: 12) {
                    Image(systemName: "magnifyingglass")
                        .font(.title2)
                        .foregroundStyle(.secondary)
                    TextField("Spotlight 搜索", text: $query)
                        .textFieldStyle(.plain)
                        .font(.title3)
                        .focused($searchFocused)
                        .onSubmit { runSelection() }
                    if !query.isEmpty {
                        Button { query = "" } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundStyle(.tertiary)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("清除搜索")
                    }
                }
                .padding(16)

                if !results.isEmpty {
                    Divider()
                    ScrollView {
                        VStack(spacing: 2) {
                            ForEach(Array(results.enumerated()), id: \.element.id) { index, result in
                                Button {
                                    result.action()
                                    close()
                                } label: {
                                    HStack(spacing: 12) {
                                        Image(systemName: result.symbol)
                                            .font(.title3)
                                            .foregroundStyle(result.tint)
                                            .frame(width: 28)
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(result.title)
                                                .font(.callout)
                                                .lineLimit(1)
                                            Text(result.subtitle)
                                                .font(.caption2)
                                                .foregroundStyle(.secondary)
                                                .lineLimit(1)
                                        }
                                        Spacer()
                                        if index == selection {
                                            Image(systemName: "return")
                                                .font(.caption2)
                                                .foregroundStyle(.secondary)
                                        }
                                    }
                                    .padding(.horizontal, 14)
                                    .padding(.vertical, 9)
                                    .background(index == selection ? Color.accentColor.opacity(0.18) : Color.clear,
                                                in: RoundedRectangle(cornerRadius: 7))
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(8)
                    }
                    .frame(maxHeight: 380)
                } else {
                    Divider()
                    Text("没有找到“\(query)”")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity)
                        .padding(28)
                }
            }
            .frame(width: 620)
            .background(.thickMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .stroke(.white.opacity(0.18))
            }
            .shadow(color: .black.opacity(0.35), radius: 36, y: 18)
            .padding(.top, 110)
            .onAppear {
                query = ""
                selection = 0
                searchFocused = true
            }
            .onChange(of: query) { _, _ in selection = 0 }
            .onKeyPress(.downArrow) {
                selection = min(selection + 1, max(0, results.count - 1))
                return .handled
            }
            .onKeyPress(.upArrow) {
                selection = max(0, selection - 1)
                return .handled
            }
            .onKeyPress(.escape) {
                close()
                return .handled
            }
        }
    }

    private func runSelection() {
        guard results.indices.contains(selection) else { return }
        let action = results[selection].action
        action()
        close()
    }

    private func close() {
        windows.isSearchVisible = false
    }
}
