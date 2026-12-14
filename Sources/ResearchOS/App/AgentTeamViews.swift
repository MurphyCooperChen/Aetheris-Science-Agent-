import SwiftUI

/// 团体列表 + 编辑器。以 sheet 呈现，所有修改立即写入 AgentStore。
struct AgentTeamManagerView: View {
    @Environment(AgentStore.self) private var agentStore
    @Environment(\.dismiss) private var dismiss

    let projectID: UUID?
    var onStartChat: (AgentTeam, AgentConversation) -> Void

    @State private var editingTeam: AgentTeam?
    @State private var showingNewTeam = false

    var body: some View {
        HStack(spacing: 0) {
            sidebar
                .frame(width: 230)
            Divider()
            detail
        }
        .frame(width: 760, height: 520)
        .background(CodexTheme.background)
        .sheet(isPresented: $showingNewTeam) {
            AgentTeamEditorView(team: nil) { created in
                editingTeam = created
            }
        }
        .sheet(item: $editingTeam) { team in
            AgentTeamEditorView(team: team) { updated in
                editingTeam = updated
            }
        }
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Agent 团体")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(CodexTheme.text)
                .padding(16)
            Button {
                showingNewTeam = true
            } label: {
                Label("新建团体", systemImage: "plus")
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .padding(.horizontal, 14)

            ScrollView {
                LazyVStack(spacing: 3) {
                    ForEach(agentStore.snapshot.teams) { team in
                        Button {
                            editingTeam = nil
                            DispatchQueue.main.async { editingTeam = team }
                        } label: {
                            HStack(spacing: 8) {
                                Image(systemName: "person.3.fill")
                                    .font(.system(size: 11))
                                    .foregroundStyle(CodexTheme.accent)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(team.name).lineLimit(1)
                                    Text("\(team.members.count) 位成员")
                                        .font(.system(size: 9))
                                        .foregroundStyle(CodexTheme.tertiary)
                                }
                                Spacer()
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 7)
                            .background(
                                editingTeam?.id == team.id ? CodexTheme.selected : Color.clear,
                                in: RoundedRectangle(cornerRadius: 7)
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(10)
            }
            Spacer()
            Button("完成") { dismiss() }
                .keyboardShortcut(.defaultAction)
                .padding(14)
        }
        .background(CodexTheme.sidebar)
    }

    @ViewBuilder
    private var detail: some View {
        if let team = agentStore.snapshot.teams.first(where: { $0.id == editingTeam?.id }) ?? agentStore.snapshot.teams.first {
            AgentTeamDetailView(team: team, projectID: projectID, onStartChat: onStartChat)
        } else {
            VStack(spacing: 12) {
                Image(systemName: "person.3.sequence")
                    .font(.system(size: 40))
                    .foregroundStyle(CodexTheme.tertiary)
                Text("还没有团体")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(CodexTheme.secondary)
                Text("创建一个由召集人与文献、数据、撰稿角色组成的调研小组。")
                    .font(.system(size: 11))
                    .foregroundStyle(CodexTheme.tertiary)
                Button("用预设创建") {
                    let team = AgentTeamPresets.makeDefault()
                    if let created = agentStore.createTeam(name: team.name, summary: team.summary, members: team.members) {
                        editingTeam = created
                    }
                }
                .buttonStyle(.borderedProminent)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(30)
        }
    }
}

private struct AgentTeamDetailView: View {
    @Environment(AgentStore.self) private var agentStore
    let team: AgentTeam
    let projectID: UUID?
    var onStartChat: (AgentTeam, AgentConversation) -> Void

    @State private var confirmingDelete = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(team.name)
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(CodexTheme.text)
                    Text(team.summary.isEmpty ? "群聊式分工协作" : team.summary)
                        .font(.system(size: 11))
                        .foregroundStyle(CodexTheme.secondary)
                }
                Spacer()
                Button("开始群聊") {
                    if let conversation = agentStore.createTeamConversation(team: team, projectID: projectID) {
                        onStartChat(team, conversation)
                    }
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                Button("删除") { confirmingDelete = true }
                    .controlSize(.small)
            }
            .padding(20)

            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(team.members) { member in
                        HStack(alignment: .top, spacing: 11) {
                            Image(systemName: member.isConvenor ? "crown.fill" : "person.fill")
                                .font(.system(size: 11))
                                .foregroundStyle(member.isConvenor ? CodexTheme.orange : CodexTheme.accent)
                                .frame(width: 26, height: 26)
                                .background(CodexTheme.subtleFill, in: RoundedRectangle(cornerRadius: 7))
                            VStack(alignment: .leading, spacing: 4) {
                                HStack(spacing: 6) {
                                    Text(member.name)
                                        .font(.system(size: 12, weight: .semibold))
                                    Text(member.isConvenor ? "召集人" : "成员")
                                        .font(.system(size: 8.5))
                                        .foregroundStyle(CodexTheme.tertiary)
                                }
                                Text(member.rolePrompt)
                                    .font(.system(size: 10.5))
                                    .foregroundStyle(CodexTheme.secondary)
                                    .lineSpacing(3)
                            }
                            Spacer(minLength: 0)
                        }
                        .padding(12)
                        .background(CodexTheme.subtleFill.opacity(0.6), in: RoundedRectangle(cornerRadius: 9))
                    }
                }
                .padding(20)
            }
            Text("在群聊中 @成员名 可只让该成员回答；不 @ 时由召集人规划，最多分派 4 步并汇总。成员共用当前选中的模型。")
                .font(.system(size: 9.5))
                .foregroundStyle(CodexTheme.tertiary)
                .padding(.horizontal, 20)
                .padding(.bottom, 14)
        }
        .confirmationDialog("删除团体？历史群聊会保留", isPresented: $confirmingDelete) {
            Button("删除团体", role: .destructive) { agentStore.deleteTeam(id: team.id) }
            Button("取消", role: .cancel) {}
        }
    }
}

private struct AgentTeamEditorView: View {
    @Environment(AgentStore.self) private var agentStore
    @Environment(\.dismiss) private var dismiss

    let team: AgentTeam?
    var onSaved: (AgentTeam) -> Void

    @State private var name = ""
    @State private var summary = ""
    @State private var members: [AgentTeamMember] = []

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(team == nil ? "新建 Agent 团体" : "编辑团体")
                .font(.system(size: 14, weight: .semibold))
            Form {
                TextField("团体名称", text: $name)
                TextField("简介", text: $summary)
            }
            .formStyle(.grouped)
            .frame(height: 110)

            Text("成员与角色说明")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(CodexTheme.secondary)

            ScrollView {
                VStack(spacing: 10) {
                    ForEach($members) { $member in
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                TextField("成员名称", text: $member.name)
                                    .frame(width: 180)
                                if member.isConvenor {
                                    Text("召集人").font(.system(size: 9)).foregroundStyle(CodexTheme.orange)
                                }
                                Spacer()
                                if !member.isConvenor {
                                    Button("移除") {
                                        members.removeAll { $0.id == member.id }
                                    }
                                    .buttonStyle(.plain)
                                    .font(.system(size: 9.5))
                                    .foregroundStyle(CodexTheme.tertiary)
                                }
                            }
                            TextEditor(text: $member.rolePrompt)
                                .font(.system(size: 10.5))
                                .frame(height: 58)
                                .overlay { RoundedRectangle(cornerRadius: 6).stroke(CodexTheme.border) }
                        }
                        .padding(10)
                        .background(CodexTheme.subtleFill.opacity(0.6), in: RoundedRectangle(cornerRadius: 8))
                    }
                }
            }

            HStack {
                Menu("添加预设成员") {
                    ForEach(AgentTeamPresets.memberPresets()) { preset in
                        Button(preset.name) {
                            guard !members.contains(where: { $0.name == preset.name }) else { return }
                            members.append(preset)
                        }
                    }
                }
                .controlSize(.small)
                Button("添加空白成员") {
                    members.append(AgentTeamMember(name: "新成员", rolePrompt: "你是团队中的专业成员，请按分工完成任务。"))
                }
                .controlSize(.small)
                Spacer()
                Button("取消") { dismiss() }
                Button("保存") { save() }
                    .buttonStyle(.borderedProminent)
                    .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty || members.isEmpty)
            }
        }
        .padding(20)
        .frame(width: 560, height: 600)
        .onAppear {
            if let team {
                name = team.name
                summary = team.summary
                members = team.members
            } else {
                let preset = AgentTeamPresets.makeDefault()
                name = preset.name
                summary = preset.summary
                members = preset.members
            }
        }
    }

    private func save() {
        var normalized = members
        if let index = normalized.firstIndex(where: \.isConvenor) {
            let convenor = normalized.remove(at: index)
            normalized.insert(convenor, at: 0)
        } else if !normalized.isEmpty {
            normalized[0].isConvenor = true
        }
        if let team {
            var updated = team
            updated.name = name
            updated.summary = summary
            updated.members = normalized
            agentStore.updateTeam(updated)
            onSaved(updated)
        } else if let created = agentStore.createTeam(name: name, summary: summary, members: normalized) {
            onSaved(created)
        }
        dismiss()
    }
}
