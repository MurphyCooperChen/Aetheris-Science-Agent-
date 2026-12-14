import SwiftUI

struct HomeApp: View {
    @Environment(WorkspaceStore.self) private var store
    @Environment(WindowManager.self) private var windows

    private var greeting: String {
        let hour = Calendar.current.component(.hour, from: Date())
        switch hour {
        case 5..<11: return "早上好"
        case 11..<14: return "中午好"
        case 14..<18: return "下午好"
        default: return "晚上好"
        }
    }

    private var pendingTasks: [(project: ResearchProject, task: ResearchTask)] {
        store.projects.flatMap { project in
            project.tasks.filter { !$0.isDone }.prefix(3).map { (project, $0) }
        }.prefix(5).map { $0 }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                header
                stats
                HStack(alignment: .top, spacing: 16) {
                    projectFocus
                    todayList
                }
                recentResources
            }
            .padding(24)
        }
        .background(Color(nsColor: .textBackgroundColor).opacity(0.36))
    }

    private var header: some View {
        HStack(alignment: .center) {
            VStack(alignment: .leading, spacing: 6) {
                Text("\(greeting)，欢迎回到 \(store.settings.workspaceName)")
                    .font(.system(size: 26, weight: .semibold, design: .rounded))
                Text(Date.now, format: .dateTime.year().month(.wide).day().weekday(.wide))
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button {
                windows.open(.projects)
            } label: {
                Label("继续研究", systemImage: "arrow.up.right")
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
        }
    }

    private var stats: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 12)], spacing: 12) {
            StatTile(
                title: "进行中的课题",
                value: "\(store.projects.filter { $0.status == .active }.count)",
                symbol: "folder.fill",
                tint: AppID.projects.tint
            )
            StatTile(
                title: "待完成任务",
                value: "\(store.projects.reduce(0) { total, project in total + project.tasks.filter { !$0.isDone }.count })",
                symbol: "checklist",
                tint: .orange
            )
            StatTile(
                title: "文献",
                value: "\(store.papers.count)",
                symbol: "books.vertical.fill",
                tint: AppID.library.tint
            )
            StatTile(
                title: "数据集",
                value: "\(store.datasets.count)",
                symbol: "tablecells.fill",
                tint: AppID.data.tint
            )
        }
    }

    private var projectFocus: some View {
        VStack(alignment: .leading, spacing: 14) {
            SectionHeading(title: "课题进展", detail: "\(store.projects.count) 个项目")
            if store.projects.isEmpty {
                Text("还没有研究项目")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 140)
            } else {
                ForEach(store.projects.prefix(4)) { project in
                    Button {
                        windows.openProject(id: project.id)
                    } label: {
                        VStack(alignment: .leading, spacing: 10) {
                            HStack {
                                Circle()
                                    .fill(project.status == .active ? AppID.projects.tint : .secondary)
                                    .frame(width: 7, height: 7)
                                Text(project.name)
                                    .font(.headline)
                                    .lineLimit(1)
                                Spacer()
                                Text(project.status.rawValue)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                Image(systemName: "chevron.right")
                                    .font(.caption2)
                                    .foregroundStyle(.tertiary)
                            }
                            ProgressView(value: project.completion)
                                .tint(AppID.projects.tint)
                            HStack {
                                Text(project.field.isEmpty ? "未填写方向" : project.field)
                                Spacer()
                                Text("\(Int(project.completion * 100))%")
                            }
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        }
                        .padding(14)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .frame(maxWidth: .infinity)
    }

    private var todayList: some View {
        VStack(alignment: .leading, spacing: 14) {
            SectionHeading(title: "待办任务", detail: "前 5 项")
            if pendingTasks.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "checkmark.circle")
                        .font(.title2)
                        .foregroundStyle(.secondary)
                    Text("当前没有待办任务")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, minHeight: 160)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
            } else {
                ForEach(Array(pendingTasks.enumerated()), id: \.offset) { _, item in
                    Button {
                        windows.openProject(id: item.project.id)
                    } label: {
                        HStack(alignment: .top, spacing: 10) {
                            Image(systemName: "circle")
                                .foregroundStyle(.secondary)
                            VStack(alignment: .leading, spacing: 4) {
                                Text(item.task.title)
                                    .font(.callout)
                                    .lineLimit(2)
                                Text(item.project.name)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                            Spacer()
                        }
                        .padding(12)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
                    }
                    .buttonStyle(.plain)
                }
            }
            Button {
                windows.open(.projects)
            } label: {
                Label("管理项目与任务", systemImage: "arrow.right")
                    .font(.caption)
            }
            .buttonStyle(.link)
        }
        .frame(width: 280)
    }

    private var recentResources: some View {
        VStack(alignment: .leading, spacing: 14) {
            SectionHeading(title: "最近加入", detail: "文献与数据")
            HStack(spacing: 12) {
                if let paper = store.papers.first {
                    Button {
                        windows.openPaper(id: paper.id)
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: "doc.text.fill")
                                .font(.title3)
                                .foregroundStyle(AppID.library.tint)
                            VStack(alignment: .leading, spacing: 4) {
                                Text(paper.title)
                                    .font(.callout.weight(.medium))
                                    .lineLimit(1)
                                Text("最近导入的文献")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                        }
                        .padding(14)
                        .frame(maxWidth: .infinity)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
                    }
                    .buttonStyle(.plain)
                }
                if let dataset = store.datasets.first {
                    Button {
                        windows.openDataset(id: dataset.id)
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: "tablecells.fill")
                                .font(.title3)
                                .foregroundStyle(AppID.data.tint)
                            VStack(alignment: .leading, spacing: 4) {
                                Text(dataset.name)
                                    .font(.callout.weight(.medium))
                                    .lineLimit(1)
                                Text("\(dataset.rowCount) 行 · \(dataset.headers.count) 列")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                        }
                        .padding(14)
                        .frame(maxWidth: .infinity)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
                    }
                    .buttonStyle(.plain)
                }
                if store.papers.isEmpty && store.datasets.isEmpty {
                    Text("导入第一篇 PDF 或第一份 CSV 后，会在这里快速继续。")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity)
                        .padding(20)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
                }
            }
        }
    }
}
