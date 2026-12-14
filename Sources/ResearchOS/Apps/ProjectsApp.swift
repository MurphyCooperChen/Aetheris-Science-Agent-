import SwiftUI

struct ProjectsApp: View {
    @Environment(WorkspaceStore.self) private var store
    @Environment(AgentStore.self) private var agentStore
    @Environment(WorkflowStore.self) private var workflowStore
    @Environment(WindowManager.self) private var windows
    @State private var selection: UUID?
    @State private var searchText = ""
    @State private var showingNewProject = false
    @State private var newTaskTitle = ""
    @State private var showingDeleteConfirmation = false

    private var filteredProjects: [ResearchProject] {
        if searchText.isEmpty { return store.projects }
        return store.projects.filter {
            $0.name.localizedCaseInsensitiveContains(searchText) ||
            $0.field.localizedCaseInsensitiveContains(searchText) ||
            $0.summary.localizedCaseInsensitiveContains(searchText)
        }
    }

    private var selectedProject: ResearchProject? {
        guard let selection else { return nil }
        return store.projects.first { $0.id == selection }
    }

    var body: some View {
        NavigationSplitView {
            List(selection: $selection) {
                Section("课题") {
                    ForEach(filteredProjects) { project in
                        HStack(spacing: 10) {
                            Image(systemName: project.status.symbol)
                                .foregroundStyle(project.status == .active ? AppID.projects.tint : .secondary)
                                .frame(width: 18)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(project.name)
                                    .lineLimit(1)
                                Text(project.field.isEmpty ? "未分类" : project.field)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Text("\(project.tasks.filter(\.isDone).count)/\(project.tasks.count)")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        .tag(project.id)
                        .contextMenu {
                            Button("删除项目", role: .destructive) {
                                self.selection = project.id
                                showingDeleteConfirmation = true
                            }
                        }
                    }
                }
            }
            .navigationSplitViewColumnWidth(min: 230, ideal: 260, max: 320)
            .safeAreaInset(edge: .bottom) {
                Button {
                    showingNewProject = true
                } label: {
                    Label("新建研究项目", systemImage: "plus")
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(.plain)
                .padding(12)
            }
        } detail: {
            if let project = selectedProject {
                projectDetail(project)
            } else {
                ResearchEmptyState(
                    symbol: "folder",
                    title: "选择或创建一个课题",
                    message: "项目会把研究问题、任务、笔记以及相关文献和数据集中在一起。",
                    actionTitle: "新建项目"
                ) { showingNewProject = true }
            }
        }
        .searchable(text: $searchText, placement: .sidebar, prompt: "搜索课题")
        .onAppear {
            if windows.wantsNewProject {
                showingNewProject = true
                windows.wantsNewProject = false
            }
            if let focused = windows.focusProjectID {
                selection = focused
                windows.focusProjectID = nil
            } else if selection == nil {
                selection = store.projects.first?.id
            }
        }
        .onChange(of: windows.wantsNewProject) { _, newValue in
            if newValue {
                showingNewProject = true
                windows.wantsNewProject = false
            }
        }
        .onChange(of: windows.focusProjectID) { _, newValue in
            if let newValue {
                selection = newValue
                windows.focusProjectID = nil
            }
        }
        .onChange(of: store.projects) { _, projects in
            if let selection, !projects.contains(where: { $0.id == selection }) {
                self.selection = projects.first?.id
            }
        }
        .sheet(isPresented: $showingNewProject) {
            NewProjectSheet { id in
                selection = id
            }
        }
        .confirmationDialog(
            "删除这个研究项目？",
            isPresented: $showingDeleteConfirmation,
            titleVisibility: .visible
        ) {
            Button("删除项目", role: .destructive) {
                if let selection { deleteProject(selection) }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("项目中的任务和笔记将被删除；已导入的 PDF 与数据文件不会被删除。")
        }
    }

    private func deleteProject(_ id: UUID) {
        do {
            try WorkspaceProjectActions.deleteProject(
                id: id,
                store: store,
                agentStore: agentStore,
                workflowStore: workflowStore
            )
            if selection == id { selection = nil }
        } catch {
            store.report(error)
        }
    }

    private func projectDetail(_ project: ResearchProject) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 8) {
                        TextField("项目名称", text: binding(for: project).name, axis: .vertical)
                            .font(.system(size: 26, weight: .semibold, design: .rounded))
                            .textFieldStyle(.plain)
                        HStack(spacing: 12) {
                            TextField("研究方向", text: binding(for: project).field)
                                .textFieldStyle(.plain)
                                .font(.callout)
                                .foregroundStyle(.secondary)
                                .frame(maxWidth: 240)
                            Picker("状态", selection: binding(for: project).status) {
                                ForEach(ProjectStatus.allCases) { status in
                                    Label(status.rawValue, systemImage: status.symbol).tag(status)
                                }
                            }
                            .labelsHidden()
                            .fixedSize()
                        }
                    }
                    Spacer()
                    Menu {
                        Button("删除项目", role: .destructive) {
                            showingDeleteConfirmation = true
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                }

                VStack(alignment: .leading, spacing: 8) {
                    Text("研究概述")
                        .font(.headline)
                    TextField("研究问题、目标与范围", text: binding(for: project).summary, axis: .vertical)
                        .textFieldStyle(.plain)
                        .font(.callout)
                        .lineSpacing(5)
                        .padding(12)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
                }

                HStack(alignment: .top, spacing: 20) {
                    tasksSection(project)
                    notesSection(project)
                }

                relatedResources(project)
            }
            .padding(24)
        }
        .background(Color(nsColor: .textBackgroundColor).opacity(0.25))
    }

    private func tasksSection(_ project: ResearchProject) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionHeading(title: "研究任务", detail: "\(Int(project.completion * 100))%")
            ProgressView(value: project.completion)
                .tint(AppID.projects.tint)
            ForEach(project.tasks) { task in
                HStack(spacing: 10) {
                    Button {
                        store.toggleTask(task.id, in: project.id)
                    } label: {
                        Image(systemName: task.isDone ? "checkmark.circle.fill" : "circle")
                            .foregroundStyle(task.isDone ? Color.green : Color.secondary)
                    }
                    .buttonStyle(.plain)
                    Text(task.title)
                        .font(.callout)
                        .strikethrough(task.isDone)
                        .foregroundStyle(task.isDone ? .secondary : .primary)
                    Spacer()
                }
                .padding(.vertical, 3)
            }
            HStack {
                TextField("添加下一步任务", text: $newTaskTitle)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { addTask(project) }
                Button("添加") { addTask(project) }
                    .disabled(newTaskTitle.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .frame(maxWidth: .infinity)
    }

    private func notesSection(_ project: ResearchProject) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionHeading(title: "实验笔记")
            TextEditor(text: binding(for: project).notes)
                .font(.callout)
                .lineSpacing(5)
                .scrollContentBackground(.hidden)
                .padding(10)
                .frame(minHeight: 220)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
        }
        .frame(maxWidth: .infinity)
    }

    private func relatedResources(_ project: ResearchProject) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionHeading(title: "关联资源", detail: "在文献或数据台中可分配到此项目")
            let papers = store.papers.filter { $0.projectID == project.id }
            let datasets = store.datasets.filter { $0.projectID == project.id }
            if papers.isEmpty && datasets.isEmpty {
                Text("暂无关联资源")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
                    .padding(16)
            }
            ForEach(papers) { paper in
                Button { windows.openPaper(id: paper.id) } label: {
                    Label(paper.title, systemImage: "doc.text.fill")
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(.plain)
            }
            ForEach(datasets) { dataset in
                Button { windows.openDataset(id: dataset.id) } label: {
                    Label(dataset.name, systemImage: "tablecells.fill")
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func addTask(_ project: ResearchProject) {
        store.addTask(title: newTaskTitle, to: project.id)
        newTaskTitle = ""
    }

    private func binding(for project: ResearchProject) -> Binding<ResearchProject> {
        Binding {
            store.projects.first { $0.id == project.id } ?? project
        } set: { updated in
            guard let index = store.projects.firstIndex(where: { $0.id == project.id }) else { return }
            var updated = updated
            updated.updatedAt = Date()
            store.projects[index] = updated
            store.save()
        }
    }
}

private struct NewProjectSheet: View {
    @Environment(WorkspaceStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var field = ""
    @State private var summary = ""
    let onCreate: (UUID) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            Text("新建研究项目")
                .font(.title2.weight(.semibold))
            Form {
                TextField("项目名称", text: $name, prompt: Text("例如：多模态材料表征"))
                TextField("研究方向", text: $field, prompt: Text("例如：材料科学"))
                TextField("研究概述", text: $summary, prompt: Text("想回答什么问题？"), axis: .vertical)
                    .lineLimit(3...6)
            }
            .formStyle(.grouped)
            HStack {
                Spacer()
                Button("取消") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("创建") {
                    let id = store.addProject(name: name, field: field, summary: summary)
                    onCreate(id)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
                .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(24)
        .frame(width: 480)
    }
}
