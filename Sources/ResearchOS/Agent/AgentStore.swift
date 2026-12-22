import Foundation
import Observation
import CryptoKit

enum AgentStoreError: LocalizedError, Equatable {
    case persistence(String)
    case credentialOriginChanged(previous: String, current: String)
    case credentialOriginUntrusted

    var errorDescription: String? {
        switch self {
        case .persistence(let message): message
        case .credentialOriginChanged(let previous, let current):
            "模型服务的连接 origin 已从 \(previous) 改为 \(current)。旧 Key 不会自动发送到新地址；请重新输入 Key，或明确确认信任新 origin 并允许使用已保存的 Key。"
        case .credentialOriginUntrusted:
            "当前 Base URL 与保存 Key 时确认的 origin 不一致，已阻止读取旧 Key。请恢复原地址、重新输入 Key，或在保存时明确确认新的信任关系。"
        }
    }
}

struct ModelCredentialOriginChange: Equatable {
    let previous: String
    let current: String
}

@MainActor
@Observable
final class AgentStore {
    var snapshot = AgentStateSnapshot()
    var lastError: String?

    private let fileURL: URL
    private let fileManager = FileManager.default
    var writeGate: WorkspaceWriteGate?
    private let paths: WorkspacePaths?
    private let keychain: any AgentKeychainStoring
    /// Plaintext exists only in memory after an explicit Keychain read. The
    /// key includes the validated origin so changing providers cannot reuse
    /// a secret for a different endpoint.
    private var apiKeyCache: [UUID: (origin: String, value: String)] = [:]
    private var apiKeyPresenceCache: [UUID: (origin: String, present: Bool)] = [:]

    init(
        storageDirectory: URL? = nil,
        keychain: (any AgentKeychainStoring)? = nil
    ) {
        self.keychain = keychain ?? KeychainStore.shared
        let dataDirectory = Bundle.main.object(forInfoDictionaryKey: "AetherisDataDirectory") as? String ?? "ResearchOS"
        let support = storageDirectory ?? fileManager.urls(
            for: .applicationSupportDirectory,
            in: .userDomainMask
        )[0].appendingPathComponent(dataDirectory, isDirectory: true)
        paths = try? WorkspacePaths(root: support)
        fileURL = support.appendingPathComponent("agent-workspace.json")
        load()
    }

    var selectedProfile: ModelProfile? {
        snapshot.profiles.first { $0.id == snapshot.selectedProfileID }
    }

    var selectedConversation: AgentConversation? {
        get {
            guard let id = snapshot.selectedConversationID else { return nil }
            return snapshot.conversations.first { $0.id == id }
        }
        set {
            guard let newValue,
                  let index = snapshot.conversations.firstIndex(where: { $0.id == newValue.id }) else { return }
            snapshot.conversations[index] = newValue
            save()
        }
    }

    func load() {
        guard let paths, (try? paths.validateRootIdentity()) != nil else {
            lastError = "无法确认工作区根目录身份，会话未加载"
            return
        }
        guard fileManager.fileExists(atPath: fileURL.path) else {
            if let profile = snapshot.profiles.first {
                snapshot.selectedProfileID = profile.id
            }
            return
        }
        do {
            let data = try Data(contentsOf: fileURL)
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            snapshot = try decoder.decode(AgentStateSnapshot.self, from: data)
        } catch {
            lastError = "无法读取 Agent 会话：\(error.localizedDescription)"
            quarantineCorruptSnapshot()
        }
    }

    private func quarantineCorruptSnapshot() {
        guard fileManager.fileExists(atPath: fileURL.path) else { return }
        let formatter = ISO8601DateFormatter()
        let target = fileURL.deletingLastPathComponent()
            .appendingPathComponent("agent-workspace-corrupt-\(formatter.string(from: Date())).json")
        try? fileManager.moveItem(at: fileURL, to: target)
    }

    func save() {
        do {
            try writeSnapshot()
        } catch {
            lastError = "无法保存 Agent 会话：\(error.localizedDescription)"
        }
    }

    /// Profile editing needs a real persistence result before the UI can say
    /// “saved”. Other high-frequency snapshot updates retain the existing
    /// non-throwing save behavior.
    func saveProfiles() throws {
        do {
            try writeSnapshot()
            lastError = nil
        } catch {
            let message = "无法保存模型配置：\(error.localizedDescription)"
            lastError = message
            throw AgentStoreError.persistence(message)
        }
    }

    private func writeSnapshot() throws {
        if writeGate?.isActive == false {
            throw AgentStoreError.persistence("当前工作区已切换，旧会话不再写入")
        }
        guard let paths else {
            throw AgentStoreError.persistence("无法确认工作区根目录身份，已停止写入")
        }
        do {
            try paths.validateRootIdentity()
        } catch WorkspaceStoreError.inactive {
            throw AgentStoreError.persistence(WorkspaceStoreError.inactive.localizedDescription)
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(snapshot)
        try data.write(to: fileURL, options: .atomic)
    }

    @discardableResult
    func createConversation(projectID: UUID?, title: String = "新的研究对话") -> AgentConversation? {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let conversation = AgentConversation(title: trimmed, projectID: projectID)
        snapshot.conversations.insert(conversation, at: 0)
        snapshot.selectedConversationID = conversation.id
        save()
        return conversation
    }

    // MARK: - Agent 团体

    func team(id: UUID?) -> AgentTeam? {
        guard let id else { return nil }
        return snapshot.teams.first { $0.id == id }
    }

    @discardableResult
    func createTeam(name: String, summary: String = "", members: [AgentTeamMember]) -> AgentTeam? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !members.isEmpty else { return nil }
        var normalized = members
        if !normalized.contains(where: \.isConvenor) {
            normalized[0].isConvenor = true
        }
        let team = AgentTeam(name: trimmed, summary: summary, members: normalized)
        snapshot.teams.insert(team, at: 0)
        snapshot.selectedTeamID = team.id
        save()
        return team
    }

    func updateTeam(_ team: AgentTeam) {
        guard let index = snapshot.teams.firstIndex(where: { $0.id == team.id }) else { return }
        var updated = team
        updated.updatedAt = Date()
        snapshot.teams[index] = updated
        save()
    }

    /// 删除团体但保留群聊记录：会话保留 teamName 与人名字段，仅解除 teamID 关联。
    func deleteTeam(id: UUID) {
        snapshot.teams.removeAll { $0.id == id }
        if snapshot.selectedTeamID == id { snapshot.selectedTeamID = nil }
        for index in snapshot.conversations.indices where snapshot.conversations[index].teamID == id {
            snapshot.conversations[index].teamID = nil
            snapshot.conversations[index].updatedAt = Date()
        }
        save()
    }

    @discardableResult
    func createTeamConversation(team: AgentTeam, projectID: UUID?) -> AgentConversation? {
        let title = "团体 · \(team.name)"
        let conversation = AgentConversation(
            title: title,
            projectID: projectID,
            teamID: team.id,
            teamName: team.name
        )
        snapshot.conversations.insert(conversation, at: 0)
        snapshot.selectedConversationID = conversation.id
        snapshot.selectedTeamID = team.id
        save()
        return conversation
    }

    func update(_ conversation: AgentConversation) {
        guard let index = snapshot.conversations.firstIndex(where: { $0.id == conversation.id }) else { return }
        var updated = conversation
        updated.updatedAt = Date()
        snapshot.conversations[index] = updated
        save()
    }

    /// Persists plan/canvas mappings before reporting a batch as complete.
    /// The in-memory conversation is restored if the atomic snapshot write fails.
    func updateOrThrow(_ conversation: AgentConversation) throws {
        guard let index = snapshot.conversations.firstIndex(where: { $0.id == conversation.id }) else {
            throw AgentStoreError.persistence("要更新的会话不存在")
        }
        var updated = conversation
        updated.updatedAt = Date()
        let previous = snapshot.conversations[index]
        snapshot.conversations[index] = updated
        do {
            try writeSnapshot()
            lastError = nil
        } catch {
            snapshot.conversations[index] = previous
            let message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            lastError = "无法保存 Agent 会话：\(message)"
            throw AgentStoreError.persistence(message)
        }
    }

    func renameConversation(id: UUID, title: String) {
        guard let index = snapshot.conversations.firstIndex(where: { $0.id == id }) else { return }
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        snapshot.conversations[index].title = trimmed
        snapshot.conversations[index].updatedAt = Date()
        save()
    }

    func moveConversation(id: UUID, projectID: UUID?) {
        guard let index = snapshot.conversations.firstIndex(where: { $0.id == id }) else { return }
        snapshot.conversations[index].projectID = projectID
        snapshot.conversations[index].updatedAt = Date()
        save()
    }

    @discardableResult
    func duplicateConversation(id: UUID) -> AgentConversation? {
        guard let source = snapshot.conversations.first(where: { $0.id == id }) else { return nil }
        var copy = source
        copy.id = UUID()
        copy.title = "\(source.title) 副本"
        copy.createdAt = Date()
        copy.updatedAt = Date()
        copy.messages = source.messages.map { message in
            var message = message
            message.id = UUID()
            return message
        }
        snapshot.conversations.insert(copy, at: 0)
        snapshot.selectedConversationID = copy.id
        save()
        return copy
    }

    /// Creates a branch containing everything up to and including the user
    /// prompt of the turn that owns `messageID`. The assistant reply, tool
    /// calls and all later turns are dropped so the branch can regenerate
    /// that turn from the same prompt. The source conversation is untouched.
    @discardableResult
    func forkConversation(id: UUID, atMessageID messageID: UUID) -> AgentConversation? {
        guard let source = snapshot.conversations.first(where: { $0.id == id }),
              let selectedIndex = source.messages.firstIndex(where: { $0.id == messageID }) else { return nil }
        var turnStart: Int?
        for index in stride(from: selectedIndex, through: 0, by: -1)
        where source.messages[index].role == .user {
            turnStart = index
            break
        }
        guard let turnStart else { return nil }

        var copy = source
        copy.id = UUID()
        copy.title = "\(source.title) · 分支"
        copy.createdAt = Date()
        copy.updatedAt = Date()
        copy.messages = source.messages[0...turnStart].map { message in
            var message = message
            message.id = UUID()
            return message
        }
        // Citations are not linked to individual messages, so carrying them
        // over from discarded turns would mislead the evidence inspector.
        copy.citations = []
        snapshot.conversations.insert(copy, at: 0)
        snapshot.selectedConversationID = copy.id
        save()
        return copy
    }

    func deleteConversation(id: UUID) {
        snapshot.conversations.removeAll { $0.id == id }
        if snapshot.selectedConversationID == id {
            snapshot.selectedConversationID = snapshot.conversations.first?.id
        }
        save()
    }

    @discardableResult
    func detachConversations(from projectID: UUID) throws -> [UUID: UUID?] {
        let previous = snapshot.conversations
        var changed = false
        for index in snapshot.conversations.indices where snapshot.conversations[index].projectID == projectID {
            snapshot.conversations[index].projectID = nil
            snapshot.conversations[index].updatedAt = Date()
            changed = true
        }
        guard changed else { return [:] }
        do {
            try saveProfiles()
            return Dictionary(uniqueKeysWithValues: previous.filter { $0.projectID == projectID }.map { ($0.id, $0.projectID) })
        } catch {
            snapshot.conversations = previous
            throw error
        }
    }

    func restoreConversationProjectIDs(_ values: [UUID: UUID?]) throws {
        guard !values.isEmpty else { return }
        for index in snapshot.conversations.indices {
            if let value = values[snapshot.conversations[index].id] {
                snapshot.conversations[index].projectID = value
            }
        }
        try saveProfiles()
    }

    func selectProfile(_ profileID: UUID) {
        guard snapshot.profiles.contains(where: { $0.id == profileID }) else { return }
        snapshot.selectedProfileID = profileID
        try? saveProfiles()
    }

    /// 内测默认通道：Cloudflare 免费中继，不需要本地上游 API Key 或登录。
    @discardableResult
    func ensureCloudTrialProfile() -> ModelProfile {
        if let existing = snapshot.profiles.first(where: { $0.provider == .aetherisCloud }) {
            return existing
        }
        let id = UUID(uuidString: "A7E4E3F1-0000-4000-8000-000000000001")!
        var profile = ModelProfile(
            id: id,
            name: "Aetheris 云端免费试用",
            provider: .aetherisCloud,
            baseURL: ModelProvider.aetherisCloud.defaultBaseURL,
            modelID: "mimo-v2.6-flash"
        )
        profile.capabilities = [.planning, .reasoning, .research, .coding, .statistics, .writing]
        profile.isEnabled = true
        snapshot.profiles.insert(profile, at: 0)
        if snapshot.selectedProfileID == nil { snapshot.selectedProfileID = profile.id }
        try? saveProfiles()
        return profile
    }

    func updateReasoningEffort(_ effort: ReasoningEffort, for profile: ModelProfile) {
        guard let index = snapshot.profiles.firstIndex(where: { $0.id == profile.id }) else { return }
        snapshot.profiles[index].reasoningEffort = effort
        try? saveProfiles()
    }

    /// 将云端目录合并为稳定的独立 profile；不删除用户的本地模型或 API Key。
    func syncCloudModels(_ descriptors: [CloudModelDescriptor]) {
        var changed = false
        for descriptor in descriptors {
            let seed = "aetheris-cloud:\(descriptor.id)"
            let hex = SHA256.hash(data: Data(seed.utf8)).map { String(format: "%02x", $0) }.joined()
            let formattedUUID = "\(hex.prefix(8))-\(hex.dropFirst(8).prefix(4))-\(hex.dropFirst(12).prefix(4))-\(hex.dropFirst(16).prefix(4))-\(hex.dropFirst(20).prefix(12))"
            let uuid = UUID(uuidString: formattedUUID) ?? UUID()
            var profile = ModelProfile(
                id: uuid,
                name: descriptor.displayName,
                provider: .aetherisCloud,
                baseURL: ModelProvider.aetherisCloud.defaultBaseURL,
                modelID: descriptor.id
            )
            profile.displayName = descriptor.displayName
            profile.reasoningKind = descriptor.reasoning
            profile.reasoningEffort = descriptor.reasoning == .deepseek ? .high : nil
            profile.capabilities = [.planning, .reasoning, .research, .coding, .statistics, .writing]
            profile.isEnabled = true
            if let index = snapshot.profiles.firstIndex(where: {
                $0.provider == .aetherisCloud && $0.modelID == descriptor.id
            }) {
                var existing = snapshot.profiles[index]
                existing.displayName = descriptor.displayName
                existing.reasoningKind = descriptor.reasoning
                if existing.reasoningEffort == nil && descriptor.reasoning == .deepseek {
                    existing.reasoningEffort = .high
                }
                existing.isEnabled = true
                snapshot.profiles[index] = existing
                changed = true
            } else {
                snapshot.profiles.append(profile)
                changed = true
            }
        }
        if snapshot.selectedProfileID == nil {
            snapshot.selectedProfileID = snapshot.profiles.first(where: { $0.provider == .aetherisCloud })?.id
            changed = true
        }
        if changed { try? saveProfiles() }
    }

    func addProfile(_ profile: ModelProfile, apiKey: String) throws {
        let validated = try ModelEndpointPolicy.validate(baseURL: profile.baseURL)
        let newOrigin = try ConnectionPolicy.origin(from: validated).description
        let oldKey = try keychain.read(for: profile.id)
        try keychain.save(apiKey, for: profile.id)
        var trustedProfile = profile
        trustedProfile.credentialOrigin = newOrigin
        let oldProfiles = snapshot.profiles
        let oldSelection = snapshot.selectedProfileID
        snapshot.profiles.insert(trustedProfile, at: 0)
        snapshot.selectedProfileID = profile.id
        do {
            try saveProfiles()
        } catch {
            snapshot.profiles = oldProfiles
            snapshot.selectedProfileID = oldSelection
            try? restoreKeychain(oldKey, for: profile.id)
            throw error
        }
    }

    /// `apiKey == nil` means the field was left blank. If the origin changed,
    /// `confirmOriginChange` must be explicit; merely editing the URL is not
    /// consent to send the old secret to a different scheme/host/port.
    func updateProfile(
        _ profile: ModelProfile,
        apiKey: String?,
        confirmOriginChange: Bool = false
    ) throws {
        let validated = try ModelEndpointPolicy.validate(baseURL: profile.baseURL)
        let newOrigin = try ConnectionPolicy.origin(from: validated).description
        guard let index = snapshot.profiles.firstIndex(where: { $0.id == profile.id }) else { return }
        let oldProfile = snapshot.profiles[index]
        let oldValidated = try ModelEndpointPolicy.validate(baseURL: oldProfile.baseURL)
        let previousOrigin = try trustedOrigin(for: oldProfile, validatedURL: oldValidated)
        let originChanged = previousOrigin != newOrigin

        let suppliedKey = apiKey?.isEmpty == false ? apiKey : nil
        // Metadata presence is enough to decide whether an origin change
        // needs explicit confirmation. Do not decrypt the old secret just to
        // rename a model or save an unrelated setting.
        let hasExistingKey = try keychain.hasSecret(for: profile.id)
        if originChanged, suppliedKey == nil, hasExistingKey, !confirmOriginChange {
            throw AgentStoreError.credentialOriginChanged(previous: previousOrigin, current: newOrigin)
        }
        if profile.provider == .aetherisCloud {
            _ = try ConnectionPolicy.validateCloudModelBaseURL(profile.baseURL)
        }

        if let suppliedKey {
            let oldKey = try keychain.read(for: profile.id)
            try keychain.save(suppliedKey, for: profile.id)
            apiKeyCache[profile.id] = (newOrigin, suppliedKey)
            apiKeyPresenceCache[profile.id] = (newOrigin, true)
            var trustedProfile = profile
            trustedProfile.credentialOrigin = newOrigin
            snapshot.profiles[index] = trustedProfile
            do {
                try saveProfiles()
            } catch {
                snapshot.profiles[index] = oldProfile
                try? restoreKeychain(oldKey, for: profile.id)
                invalidateAPIKeyCache(for: profile.id)
                throw error
            }
        } else {
            // Blank field means "keep the existing Keychain item untouched".
            // In particular, do not read+write it back on every settings save.
            var trustedProfile = profile
            trustedProfile.credentialOrigin = newOrigin
            snapshot.profiles[index] = trustedProfile
            if let cached = apiKeyCache[profile.id], cached.origin != newOrigin {
                invalidateAPIKeyCache(for: profile.id)
            } else if let cached = apiKeyPresenceCache[profile.id], cached.origin != newOrigin {
                invalidateAPIKeyCache(for: profile.id)
            }
            do {
                try saveProfiles()
            } catch {
                snapshot.profiles[index] = oldProfile
                throw error
            }
        }
    }

    func credentialOriginChange(for profile: ModelProfile) throws -> ModelCredentialOriginChange? {
        guard let index = snapshot.profiles.firstIndex(where: { $0.id == profile.id }) else { return nil }
        let oldProfile = snapshot.profiles[index]
        let oldURL = try ModelEndpointPolicy.validate(baseURL: oldProfile.baseURL)
        let previous = try trustedOrigin(for: oldProfile, validatedURL: oldURL)
        let newURL = try ModelEndpointPolicy.validate(baseURL: profile.baseURL)
        let current = try ConnectionPolicy.origin(from: newURL).description
        guard previous != current else { return nil }
        return ModelCredentialOriginChange(previous: previous, current: current)
    }

    private func restoreKeychain(_ oldKey: String?, for profileID: UUID) throws {
        if let oldKey {
            try keychain.save(oldKey, for: profileID)
        } else {
            try keychain.delete(for: profileID)
        }
    }

    func deleteProfile(_ profile: ModelProfile) {
        guard writeGate?.isActive != false else { return }
        try? keychain.delete(for: profile.id)
        invalidateAPIKeyCache(for: profile.id)
        snapshot.profiles.removeAll { $0.id == profile.id }
        if snapshot.selectedProfileID == profile.id {
            snapshot.selectedProfileID = snapshot.profiles.first?.id
        }
        save()
    }

    func apiKey(for profile: ModelProfile) throws -> String {
        let validated = try ModelEndpointPolicy.validate(baseURL: profile.baseURL)
        let currentOrigin = try ConnectionPolicy.origin(from: validated).description
        guard let index = snapshot.profiles.firstIndex(where: { $0.id == profile.id }) else {
            throw AgentStoreError.credentialOriginUntrusted
        }
        let savedProfile = snapshot.profiles[index]
        let savedURL = try ModelEndpointPolicy.validate(baseURL: savedProfile.baseURL)
        let trustedOrigin = try trustedOrigin(for: savedProfile, validatedURL: savedURL)
        guard trustedOrigin == currentOrigin else {
            // Do not keep a previously read secret usable after an origin or
            // profile mutation invalidates it.
            invalidateAPIKeyCache(for: profile.id)
            throw AgentStoreError.credentialOriginUntrusted
        }
        if let cached = apiKeyCache[profile.id], cached.origin == currentOrigin {
            return cached.value
        }
        let storedKey = try keychain.read(for: profile.id) ?? ""
        apiKeyCache[profile.id] = (currentOrigin, storedKey)
        apiKeyPresenceCache[profile.id] = (currentOrigin, !storedKey.isEmpty)
        return storedKey
    }

    /// Presence check without exposing the secret to SwiftUI state. A changed
    /// origin reports false so the UI prompts for re-entry rather than
    /// displaying the old key as usable.
    func hasAPIKey(for profile: ModelProfile) throws -> Bool {
        // Validate origin metadata first, without reading secret bytes. A
        // changed/untrusted endpoint must not show the old key as usable.
        let validated = try ModelEndpointPolicy.validate(baseURL: profile.baseURL)
        let currentOrigin = try ConnectionPolicy.origin(from: validated).description
        guard let index = snapshot.profiles.firstIndex(where: { $0.id == profile.id }) else { return false }
        let savedProfile = snapshot.profiles[index]
        let savedURL = try ModelEndpointPolicy.validate(baseURL: savedProfile.baseURL)
        let trustedOrigin = try trustedOrigin(for: savedProfile, validatedURL: savedURL)
        guard trustedOrigin == currentOrigin else { return false }
        if let cached = apiKeyCache[profile.id], cached.origin == currentOrigin {
            return !cached.value.isEmpty
        }
        if let cached = apiKeyPresenceCache[profile.id], cached.origin == currentOrigin {
            return cached.present
        }
        let present = try keychain.hasSecret(for: profile.id)
        apiKeyPresenceCache[profile.id] = (currentOrigin, present)
        return present
    }

    func removeAPIKey(for profile: ModelProfile) throws {
        try keychain.delete(for: profile.id)
        invalidateAPIKeyCache(for: profile.id)
        guard let index = snapshot.profiles.firstIndex(where: { $0.id == profile.id }) else { return }
        snapshot.profiles[index].credentialOrigin = nil
        try saveProfiles()
    }

    func removeAllAPIKeys() throws {
        var firstError: Error?
        for profile in snapshot.profiles {
            do { try removeAPIKey(for: profile) } catch { firstError = firstError ?? error }
        }
        if let firstError { throw firstError }
    }

    func clearAuditEvents() {
        snapshot.audit.removeAll()
        save()
    }

    private func invalidateAPIKeyCache(for profileID: UUID) {
        apiKeyCache.removeValue(forKey: profileID)
        apiKeyPresenceCache.removeValue(forKey: profileID)
    }

    private func trustedOrigin(for profile: ModelProfile, validatedURL: URL) throws -> String {
        if let stored = profile.credentialOrigin {
            return stored
        }
        // Backward compatibility for pre-origin-binding profiles: their
        // currently persisted URL is the user-established legacy trust.
        return try ConnectionPolicy.origin(from: validatedURL).description
    }

    func record(_ action: String, detail: String, approved: Bool? = nil) {
        snapshot.audit.insert(AuditEvent(action: action, detail: detail, approved: approved), at: 0)
        if snapshot.audit.count > 500 {
            snapshot.audit = Array(snapshot.audit.prefix(500))
        }
        save()
    }

    func addArtifact(_ artifact: AgentArtifact) {
        snapshot.artifacts.insert(artifact, at: 0)
        save()
    }
}
