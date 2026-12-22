import SwiftUI

enum ModelConnectionState: Equatable {
    case idle
    case testing
    case success
    case failed(String)

    var message: String? {
        switch self {
        case .idle: nil
        case .testing: "正在发送最小真实请求…"
        case .success: "连接成功：服务返回了有效的最小完成响应。"
        case .failed(let message): message
        }
    }
}

struct ModelSettingsView: View {
    @Environment(AgentStore.self) private var agentStore
    @Environment(\.dismiss) private var dismiss

    @State private var preset: ModelServicePreset = .mimoOpenAI
    @State private var provider: ModelProvider = .openAICompatible
    @State private var name = ""
    @State private var baseURL = ""
    @State private var modelID = ""
    @State private var apiKey = ""
    @State private var capabilities: Set<ModelCapability> = []
    @State private var inputCostText = ""
    @State private var outputCostText = ""
    @State private var routerEnabled = true
    @State private var editingProfile: ModelProfile?
    @State private var showingDeleteConfirmation = false

    @State private var saveStatus: String?
    @State private var saveError: String?
    @State private var hasSavedAPIKey = false
    @State private var keyStatusError: String?
    @State private var showingRemoveKeyConfirmation = false
    @State private var pendingOriginChange: ModelCredentialOriginChange?
    @State private var connection: ModelConnectionState = .idle
    @State private var authErrorEntry: ModelAuthErrorStore.Entry?
    @State private var isLoadingModels = false
    @State private var availableModelIDs: [String] = []
    @State private var modelListStatus: String?
    @State private var modelListError: String?
    @State private var configurationRevision = 0
    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("模型服务")
                    .font(.title2.weight(.semibold))
                Spacer()
                Button("完成") {
                    dismiss()
                }
                    .keyboardShortcut(.defaultAction)
            }
            .padding(20)

            Divider()

            directSettings
        }
    }

    private var directSettings: some View {
        HSplitView {
                VStack(alignment: .leading, spacing: 0) {
                    List(selection: Binding(get: { editingProfile?.id }, set: { select(id: $0) })) {
                        Section("已配置") {
                            ForEach(agentStore.snapshot.profiles) { profile in
                                HStack(spacing: 8) {
                                    Image(systemName: agentStore.snapshot.selectedProfileID == profile.id ? "checkmark.circle.fill" : "circle")
                                        .foregroundStyle(agentStore.snapshot.selectedProfileID == profile.id ? Color.accentColor : Color.secondary)
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(profile.name)
                                        Text("\(profile.provider.displayName) · \(profile.modelID.isEmpty ? "未填写模型 ID" : profile.modelID)")
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                    }
                                }
                                .tag(profile.id)
                            }
                        }
                    }
                    .frame(minWidth: 220)

                    Button {
                        editingProfile = nil
                        preset = .mimoOpenAI
                        resetDefaults()
                    } label: {
                        Label("添加模型服务", systemImage: "plus")
                    }
                    .buttonStyle(.plain)
                    .padding(12)
                }

                Form {
                    Section(editingProfile == nil ? "新增服务" : "编辑服务") {
                        TextField("显示名称", text: draftBinding($name), prompt: Text("例如：我的 MiMo"))
                        Picker("服务预设", selection: presetSelection) {
                            ForEach(ModelServicePreset.allCases) { item in
                                Text(item.displayName).tag(item)
                            }
                        }
                        Text("传输协议：\(provider.displayName)。选择预设只填写协议与 Base URL，不会覆盖模型 ID。")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        TextField("Base URL", text: draftBinding($baseURL, clearModelList: true), prompt: Text("https://api.example.com/v1"))
                            .font(.callout.monospaced())
                        if let endpointError {
                            Text(endpointError)
                                .font(.caption2)
                                .foregroundStyle(.orange)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        HStack(alignment: .firstTextBaseline) {
                            TextField(
                                "模型 ID",
                                text: draftBinding($modelID),
                                prompt: Text(preset.modelIDPlaceholder)
                            )
                            .font(.callout.monospaced())

                            Button {
                                Task { await fetchModels() }
                            } label: {
                                if isLoadingModels {
                                    ProgressView()
                                        .controlSize(.small)
                                } else {
                                    Text("拉取列表")
                                }
                            }
                            .disabled(!canUseNetworkActions)
                            .help("请求该服务的 /models；不支持时可继续手动填写")
                        }
                        if !availableModelIDs.isEmpty {
                            Picker("从列表选择", selection: draftBinding($modelID)) {
                                if modelID.isEmpty {
                                    Text("请选择模型").tag("")
                                } else if !availableModelIDs.contains(modelID) {
                                    Text("保留手填：\(modelID)").tag(modelID)
                                }
                                ForEach(availableModelIDs, id: \.self) { id in
                                    Text(id).tag(id)
                                }
                            }
                        }
                        if let modelListStatus {
                            Text(modelListStatus)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        if let modelListError {
                            Text(modelListError)
                                .font(.caption2)
                                .foregroundStyle(.orange)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        if provider == .aetherisCloud {
                            Label("默认经 Cloudflare 官方中继调用；匿名试用无需 API Key。登录账户后自动使用账户会话，自填密钥不是必需项。", systemImage: "cloud.fill")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        } else {
                            SecureField("API Key", text: draftBinding($apiKey), prompt: Text(apiKeyFieldPrompt))
                        }
                        HStack(alignment: .top, spacing: 8) {
                            Image(systemName: keyStatusError == nil ? (hasSavedAPIKey ? "key.fill" : "key") : "exclamationmark.triangle.fill")
                                .font(.caption)
                                .foregroundStyle(keyStatusError == nil ? (hasSavedAPIKey ? Color.green : Color.secondary) : Color.orange)
                                .padding(.top, 1)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(keyStatusText)
                                    .font(.caption)
                                    .foregroundStyle(keyStatusError == nil ? Color.secondary : Color.orange)
                                    .fixedSize(horizontal: false, vertical: true)
                                Text(provider == .aetherisCloud
                                     ? "账户令牌由独立加密会话存储管理；自填的上游 Key 如存在，仍只写入 macOS Keychain，不进入会话 JSON、日志或模型上下文。"
                                     : "密钥只写入 macOS Keychain，不进入会话 JSON、日志或模型上下文。界面不会回显已保存的密钥。")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                                if let originChange = originChangeWarning {
                            Text("Origin 已更改：\(originChange.previous) → \(originChange.current)。旧 Key 已锁定，不会发送到新地址。请输入新 Key；若明确信任新地址，可在保存时确认沿用旧 Key。")
                                .font(.caption2)
                                .foregroundStyle(.orange)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        if hasSavedAPIKey, apiKey.isEmpty {
                                    Button("移除已保存密钥", role: .destructive) {
                                        showingRemoveKeyConfirmation = true
                                    }
                                    .font(.caption)
                                    .buttonStyle(.plain)
                                }
                            }
                        }
                        .padding(9)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.secondary.opacity(0.07), in: RoundedRectangle(cornerRadius: 6))

                        VStack(alignment: .leading, spacing: 7) {
                            Text("模型池路由能力").font(.caption).fontWeight(.semibold)
                            LazyVGrid(columns: [GridItem(.adaptive(minimum: 105), alignment: .leading)], spacing: 6) {
                                ForEach(ModelCapability.allCases) { capability in
                                    Toggle(capability.displayName, isOn: Binding(
                                        get: { capabilities.contains(capability) },
                                        set: { on in
                                            if on { capabilities.insert(capability) } else { capabilities.remove(capability) }
                                        }
                                    ))
                                    .toggleStyle(.checkbox)
                                    .font(.caption2)
                                }
                            }
                            HStack {
                                TextField("输入 $/百万 token", text: $inputCostText)
                                TextField("输出 $/百万 token", text: $outputCostText)
                                Toggle("参与 Mission 路由", isOn: $routerEnabled)
                                    .font(.caption2)
                            }
                            Text("成本仅用于任务预算护栏与模型选择；留空表示成本未知，只统计调用次数与字符量。")
                                .font(.caption2).foregroundStyle(.secondary)
                        }
                        .padding(9)
                        .background(Color.secondary.opacity(0.05), in: RoundedRectangle(cornerRadius: 6))
                    }

                    if let saveStatus {
                        Label(saveStatus, systemImage: "checkmark.circle")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    if let saveError {
                        Text(saveError)
                            .font(.caption)
                            .foregroundStyle(.red)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if let message = connection.message {
                        Label {
                            Text(message)
                                .fixedSize(horizontal: false, vertical: true)
                        } icon: {
                            Image(systemName: connection.isSuccess ? "checkmark.circle" : connection.isFailure ? "exclamationmark.triangle" : "network")
                        }
                        .font(.caption)
                        .foregroundStyle(connection.isFailure ? Color.red : Color.secondary)
                    }
                    if connection.isSuccess, hasUnsavedChanges {
                        Label("测试通过的配置尚未保存；请点击「保存」后才会用于对话与工作流。", systemImage: "exclamationmark.circle")
                            .font(.caption)
                            .foregroundStyle(.orange)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if let entry = authErrorEntry {
                        VStack(alignment: .leading, spacing: 4) {
                            Label {
                                Text("最近一次对话请求被拒绝（HTTP \(entry.statusCode)）：\(entry.profileName)。\n\(entry.message)\n若 API Key 已失效，请更新 Key 后点击「测试连接」，成功后此提示自动清除。")
                                    .fixedSize(horizontal: false, vertical: true)
                            } icon: {
                                Image(systemName: "key.slash")
                            }
                            .font(.caption)
                            .foregroundStyle(.orange)
                            Button("清除提示") {
                                ModelAuthErrorStore.clear()
                                authErrorEntry = nil
                            }
                            .font(.caption)
                        }
                    }

                    HStack {
                        if editingProfile != nil {
                            Button("删除", role: .destructive) { showingDeleteConfirmation = true }
                        }
                        Button {
                            Task { await testConnection() }
                        } label: {
                            if connection == .testing {
                                ProgressView()
                                    .controlSize(.small)
                            } else {
                                Text("测试连接")
                            }
                        }
                        .disabled(!canUseNetworkActions)
                        .help("发送最小真实请求；不会自动保存配置")
                        Spacer()
                        Button(editingProfile == nil ? "添加" : "保存") { save() }
                            .buttonStyle(.borderedProminent)
                            .disabled(!canSave)
                    }
                }
                .formStyle(.grouped)
                .frame(minWidth: 440)
        }
        .frame(width: 820, height: 600)
        .onAppear {
            authErrorEntry = ModelAuthErrorStore.read()
            if let profile = agentStore.selectedProfile {
                beginEditing(profile)
            } else {
                resetDefaults()
            }
        }
        .confirmationDialog("移除这个模型服务的 API Key？", isPresented: $showingRemoveKeyConfirmation) {
            Button("仅移除钥匙串中的密钥", role: .destructive) { removeSavedAPIKey() }
            Button("取消", role: .cancel) {}
        } message: {
            Text("模型名称、Base URL 和模型 ID 会保留；下一次请求前需要重新提供密钥。")
        }
        .confirmationDialog(
            "确认将已保存的 Key 用于新的连接 origin？",
            isPresented: Binding(
                get: { pendingOriginChange != nil },
                set: { if !$0 { pendingOriginChange = nil } }
            )
        ) {
            Button("明确信任新 origin 并沿用旧 Key") {
                save(confirmOriginChange: true)
            }
            Button("取消", role: .cancel) { pendingOriginChange = nil }
        } message: {
            if let change = pendingOriginChange {
                Text("旧：\(change.previous)\n新：\(change.current)\n只有确认后，旧 Key 才会发送到新的协议、主机或端口。建议改为输入专门用于该服务的新 Key。")
            }
        }
        .confirmationDialog("删除这个模型服务？", isPresented: $showingDeleteConfirmation) {
            Button("删除配置与钥匙串密钥", role: .destructive) {
                if let editingProfile {
                    agentStore.deleteProfile(editingProfile)
                    self.editingProfile = nil
                    preset = .mimoOpenAI
                    resetDefaults()
                }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("已有会话不会被删除，但之后需要选择其他模型服务。")
        }
    }

    private func draftBinding(_ value: Binding<String>, clearModelList: Bool = false) -> Binding<String> {
        Binding(
            get: { value.wrappedValue },
            set: { newValue in
                guard newValue != value.wrappedValue else { return }
                value.wrappedValue = newValue
                configurationRevision &+= 1
                connection = .idle
                isLoadingModels = false
                saveStatus = nil
                if clearModelList {
                    availableModelIDs = []
                    modelListStatus = nil
                    modelListError = nil
                }
            }
        )
    }

    private var presetSelection: Binding<ModelServicePreset> {
        Binding(
            get: { preset },
            set: { newValue in
                preset = newValue
                if name.isEmpty || name == ModelServicePreset.matching(provider: provider, baseURL: baseURL)?.displayName {
                    name = newValue.displayName
                }
                newValue.apply(to: &provider, baseURL: &baseURL)
                clearTransientFeedback()
            }
        )
    }

    private var endpointError: String? {
        guard !baseURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        do {
            _ = try ModelEndpointPolicy.validate(baseURL: baseURL)
            return nil
        } catch {
            return ModelErrorSanitizer.displayMessage(for: error, secrets: [apiKey])
        }
    }

    private var hasValidBaseURL: Bool {
        !baseURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && endpointError == nil
    }

    private var originChangeWarning: ModelCredentialOriginChange? {
        guard editingProfile != nil,
              hasValidBaseURL,
              apiKey.isEmpty,
              hasSavedAPIKey else { return nil }
        return try? agentStore.credentialOriginChange(for: candidateProfile())
    }

    private var canSave: Bool {
        !name.trimmingCharacters(in: .whitespaces).isEmpty && hasValidBaseURL
    }

    private var apiKeyFieldPrompt: String {
        if !apiKey.isEmpty {
            return "输入新密钥以替换当前内容"
        }
        if hasSavedAPIKey {
            return "已保存；留空继续使用，输入新值可替换"
        }
        return editingProfile == nil ? "保存在本机 Keychain" : "此服务尚未保存密钥"
    }

    private var keyStatusText: String {
        if provider == .aetherisCloud {
            return "云端中继优先使用账户会话；未登录时使用匿名试用。此处不要求填写上游 API Key。"
        }
        if let keyStatusError { return "无法确认钥匙串状态：\(keyStatusError)" }
        if !apiKey.isEmpty { return "已输入新密钥；点击「保存」后写入 Keychain。" }
        if hasSavedAPIKey { return "已保存密钥，可直接测试连接；界面不会显示密钥内容。" }
        return "尚未保存 API Key。本地兼容服务如不要求密钥，可留空。"
    }

    /// Whether the form differs from the persisted profile — a successful
    /// connection test without saving must not look like the config is live.
    private var hasUnsavedChanges: Bool {
        guard let editing = editingProfile else { return canSave || !apiKey.isEmpty }
        let current = candidateProfile()
        return current.name != editing.name
            || current.provider != editing.provider
            || current.baseURL != editing.baseURL
            || current.modelID != editing.modelID
            || !apiKey.isEmpty
    }

    private var canUseNetworkActions: Bool {
        hasValidBaseURL && connection != .testing && !isLoadingModels
    }

    private func resetDefaults() {
        provider = preset.provider
        name = preset.displayName
        baseURL = preset.defaultBaseURL ?? ""
        modelID = ""
        apiKey = ""
        capabilities = [.planning, .reasoning, .research, .coding, .statistics, .writing]
        inputCostText = ""
        outputCostText = ""
        routerEnabled = true
        editingProfile = nil
        refreshKeyStatus()
        clearTransientFeedback()
        saveStatus = nil
        saveError = nil
    }

    private func clearTransientFeedback() {
        configurationRevision &+= 1
        connection = .idle
        isLoadingModels = false
        availableModelIDs = []
        modelListStatus = nil
        modelListError = nil
        saveStatus = nil
        saveError = nil
    }

    private func select(id: UUID?) {
        guard let id, let profile = agentStore.snapshot.profiles.first(where: { $0.id == id }) else { return }
        agentStore.snapshot.selectedProfileID = id
        do {
            try agentStore.saveProfiles()
        } catch {
            saveError = ModelErrorSanitizer.displayMessage(for: error)
        }
        beginEditing(profile)
    }

    private func beginEditing(_ profile: ModelProfile) {
        editingProfile = profile
        preset = ModelServicePreset.matching(provider: profile.provider, baseURL: profile.baseURL)
            ?? .custom(for: profile.provider)
        provider = profile.provider
        name = profile.name
        baseURL = profile.baseURL
        modelID = profile.modelID
        capabilities = Set(profile.capabilities)
        inputCostText = profile.inputCostPerMillion.map { String($0) } ?? ""
        outputCostText = profile.outputCostPerMillion.map { String($0) } ?? ""
        routerEnabled = profile.isEnabled
        apiKey = ""
        refreshKeyStatus()
        clearTransientFeedback()
    }

    private func refreshKeyStatus() {
        guard let profile = editingProfile else {
            hasSavedAPIKey = false
            keyStatusError = nil
            return
        }
        do {
            hasSavedAPIKey = try agentStore.hasAPIKey(for: profile)
            keyStatusError = nil
        } catch {
            hasSavedAPIKey = false
            keyStatusError = ModelErrorSanitizer.displayMessage(for: error)
        }
    }

    private func removeSavedAPIKey() {
        guard let profile = editingProfile else { return }
        do {
            try agentStore.removeAPIKey(for: profile)
            apiKey = ""
            refreshKeyStatus()
            connection = .idle
            saveStatus = "已从 Keychain 移除密钥；模型配置仍然保留。"
        } catch {
            saveError = "移除密钥失败：\(ModelErrorSanitizer.displayMessage(for: error))"
        }
    }

    private func save(confirmOriginChange: Bool = false) {
        configurationRevision &+= 1
        saveError = nil
        saveStatus = nil
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedURL = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedModel = modelID.trimmingCharacters(in: .whitespacesAndNewlines)

        do {
            _ = try ModelEndpointPolicy.validate(baseURL: trimmedURL)
            let inputCost = Double(inputCostText.trimmingCharacters(in: .whitespaces))
            let outputCost = Double(outputCostText.trimmingCharacters(in: .whitespaces))
            let savedProfile: ModelProfile
            if let editingProfile {
                var updated = editingProfile
                updated.name = trimmedName
                updated.provider = provider
                updated.baseURL = trimmedURL
                updated.modelID = trimmedModel
                updated.capabilities = Array(capabilities)
                updated.inputCostPerMillion = inputCost
                updated.outputCostPerMillion = outputCost
                updated.isEnabled = routerEnabled
                if !confirmOriginChange,
                   apiKey.isEmpty,
                   try agentStore.hasAPIKey(for: editingProfile),
                   let change = try agentStore.credentialOriginChange(for: updated) {
                    pendingOriginChange = change
                    return
                }
                try agentStore.updateProfile(
                    updated,
                    apiKey: apiKey.isEmpty ? nil : apiKey,
                    confirmOriginChange: confirmOriginChange
                )
                savedProfile = agentStore.snapshot.profiles.first(where: { $0.id == updated.id }) ?? updated
            } else {
                var profile = ModelProfile(
                    name: trimmedName,
                    provider: provider,
                    baseURL: trimmedURL,
                    modelID: trimmedModel
                )
                profile.capabilities = Array(capabilities)
                profile.inputCostPerMillion = inputCost
                profile.outputCostPerMillion = outputCost
                profile.isEnabled = routerEnabled
                try agentStore.addProfile(profile, apiKey: apiKey)
                savedProfile = agentStore.snapshot.profiles.first(where: { $0.id == profile.id }) ?? profile
            }
            pendingOriginChange = nil
            editingProfile = savedProfile
            provider = savedProfile.provider
            baseURL = savedProfile.baseURL
            modelID = savedProfile.modelID
            apiKey = ""
            refreshKeyStatus()
            saveStatus = hasSavedAPIKey
                ? "配置与密钥已保存到本机；尚未进行连接测试。"
                : "配置已保存；此服务尚未保存 API Key，可直接测试无密钥连接或补充密钥。"
            connection = .idle
        } catch {
            let detail = ModelErrorSanitizer.displayMessage(for: error, secrets: [apiKey])
            saveError = "保存未确认：\(detail)"
        }
    }

    private func candidateProfile() -> ModelProfile {
        var profile = editingProfile ?? ModelProfile(
            name: name,
            provider: provider,
            baseURL: baseURL,
            modelID: modelID
        )
        profile.name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        profile.provider = provider
        profile.baseURL = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        profile.modelID = modelID.trimmingCharacters(in: .whitespacesAndNewlines)
        return profile
    }

    private func resolvedAPIKey(for profile: ModelProfile) async throws -> String {
        if profile.provider == .aetherisCloud {
            _ = try ConnectionPolicy.validateCloudModelBaseURL(profile.baseURL)
            // 匿名试用不需要登录；有账户会话时携带，没有则返回空令牌。
            return (try? await CloudSessionCoordinator.shared.validAccessToken()) ?? ""
        }
        if !apiKey.isEmpty { return apiKey }
        guard editingProfile != nil else { return "" }
        if let change = originChangeWarning {
            throw AgentStoreError.credentialOriginChanged(
                previous: change.previous,
                current: change.current
            )
        }
        return try agentStore.apiKey(for: profile)
    }

    private func testConnection() async {
        let profile = candidateProfile()
        let enteredKey = apiKey
        let revision = configurationRevision
        connection = .testing
        saveError = nil
        var usedKey = enteredKey
        do {
            let storedKey = try await resolvedAPIKey(for: profile)
            usedKey = storedKey
            try await ModelConnectionTester.testConnection(profile: profile, apiKey: storedKey)
            guard revision == configurationRevision else { return }
            connection = .success
            ModelAuthErrorStore.clear()
            authErrorEntry = nil
        } catch {
            guard revision == configurationRevision else { return }
            connection = .failed(ModelErrorSanitizer.displayMessage(
                for: error,
                secrets: [usedKey].compactMap { $0.isEmpty ? nil : $0 }
            ))
        }
    }

    private func fetchModels() async {
        let profile = candidateProfile()
        let enteredKey = apiKey
        let revision = configurationRevision
        isLoadingModels = true
        modelListError = nil
        modelListStatus = nil
        var usedKey = enteredKey
        defer {
            if revision == configurationRevision { isLoadingModels = false }
        }

        do {
            let storedKey = try await resolvedAPIKey(for: profile)
            usedKey = storedKey
            let ids = try await ModelConnectionTester.fetchModelIDs(profile: profile, apiKey: storedKey)
            guard revision == configurationRevision else { return }
            availableModelIDs = ids
            modelListStatus = "找到 \(ids.count) 个模型；可从列表选择，也可继续保留手填 ID。"
            isLoadingModels = false
        } catch {
            guard revision == configurationRevision else { return }
            // A missing /models endpoint is not a connection-test result and
            // must never erase a manually entered model ID.
            modelListError = ModelErrorSanitizer.displayMessage(
                for: error,
                secrets: [usedKey].compactMap { $0.isEmpty ? nil : $0 }
            )
            isLoadingModels = false
        }
    }
}

private extension ModelConnectionState {
    var isSuccess: Bool {
        if case .success = self { return true }
        return false
    }

    var isFailure: Bool {
        if case .failed = self { return true }
        return false
    }
}
