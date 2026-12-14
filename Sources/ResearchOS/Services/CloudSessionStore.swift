import Foundation
import CryptoKit
import Darwin
import Security

struct CloudSessionCredentials: Codable, Equatable {
    var accessToken: String?
    var refreshToken: String?
    var deviceID: String?
    var accessExpiresAt: Date?
    var refreshExpiresAt: Date?
    var absoluteExpiresAt: Date?
    /// Existing `/v1` bearer token, retained only while it awaits one-time
    /// device exchange. It is never stored in Keychain or UserDefaults.
    var legacyToken: String?

    init(
        accessToken: String? = nil,
        refreshToken: String? = nil,
        deviceID: String? = nil,
        accessExpiresAt: Date? = nil,
        refreshExpiresAt: Date? = nil,
        absoluteExpiresAt: Date? = nil,
        legacyToken: String? = nil
    ) {
        self.accessToken = accessToken
        self.refreshToken = refreshToken
        self.deviceID = deviceID
        self.accessExpiresAt = accessExpiresAt
        self.refreshExpiresAt = refreshExpiresAt
        self.absoluteExpiresAt = absoluteExpiresAt
        self.legacyToken = legacyToken
    }

    var compatibilityAccessToken: String? {
        accessToken ?? legacyToken
    }

    func validate() throws {
        try validateSecret(accessToken)
        try validateSecret(refreshToken)
        try validateSecret(legacyToken)
        if let deviceID {
            guard !deviceID.isEmpty, deviceID.count <= 512,
                  deviceID.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) }) else {
                throw CloudSessionStoreError.invalidCredentials
            }
        }
    }

    private func validateSecret(_ value: String?) throws {
        guard let value else { return }
        guard !value.isEmpty, value.count <= 8_192,
              value.utf8.count <= 16_384,
              value.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) }) else {
            throw CloudSessionStoreError.invalidCredentials
        }
    }
}

enum CloudSessionStoreError: LocalizedError, Equatable {
    case directoryUnsafe
    case pathMissing
    case notRegularFile
    case wrongOwner
    case hardLinkedFile
    case fileTooLarge
    case invalidCredentials
    case legacyPlaintextPresent
    case invalidEnvelope
    case unsupportedFormat
    case unknownVersion
    case unknownKeyID
    case invalidKey
    case masterKeyUnavailable
    case decryptionFailed
    case encodingFailed
    case randomSourceFailed
    case readFailed
    case writeFailed
    case replaceFailed
    case pathChanged
    case deletionFailed

    var errorDescription: String? {
        switch self {
        case .directoryUnsafe:
            "会话目录不是当前用户拥有的安全目录，已停止读写。"
        case .pathMissing:
            "会话文件不存在。"
        case .notRegularFile:
            "会话路径是符号链接或非普通文件，已拒绝访问。"
        case .wrongOwner:
            "会话文件或目录的所有者异常，已拒绝访问。"
        case .hardLinkedFile:
            "会话文件存在额外硬链接，已拒绝访问。"
        case .fileTooLarge:
            "会话文件超过 16 KB 安全上限，或密文编码后过大。"
        case .invalidCredentials:
            "会话字段为空、过长或包含控制字符，未写入磁盘。"
        case .legacyPlaintextPresent:
            "检测到旧明文会话；必须先完成加密迁移，不能作为密文直接解码。"
        case .invalidEnvelope:
            "会话密文信封无效，已停止读取。"
        case .unsupportedFormat:
            "会话文件格式不受支持。"
        case .unknownVersion:
            "会话文件版本较新或未知，请升级应用后重试。"
        case .unknownKeyID:
            "会话主密钥 ID 不受当前版本支持。"
        case .invalidKey:
            "会话主密钥长度或格式无效。"
        case .masterKeyUnavailable:
            "已有加密会话，但 Keychain 中没有对应主密钥；为避免覆盖旧凭证，已停止写入。"
        case .decryptionFailed:
            "会话密文认证失败或主密钥不匹配，未回退到明文。"
        case .encodingFailed:
            "会话数据编码失败。"
        case .randomSourceFailed:
            "安全随机数生成失败，已停止写入。"
        case .readFailed:
            "无法安全读取会话文件。"
        case .writeFailed:
            "无法安全写入临时会话文件；旧会话未被替换。"
        case .replaceFailed:
            "无法原子替换会话文件；旧会话仍保留。"
        case .pathChanged:
            "会话目标在写入期间发生变化，已中止替换并保留原文件。"
        case .deletionFailed:
            "部分本地会话凭据未能删除，请检查文件和 Keychain 状态后重试。"
        }
    }
}

protocol CloudSessionRandomProviding {
    func randomData(count: Int) throws -> Data
}

struct SystemCloudSessionRandom: CloudSessionRandomProviding {
    func randomData(count: Int) throws -> Data {
        guard count > 0 else { return Data() }
        var data = Data(count: count)
        let status = data.withUnsafeMutableBytes { buffer -> OSStatus in
            guard let base = buffer.baseAddress else { return errSecParam }
            return SecRandomCopyBytes(kSecRandomDefault, count, base)
        }
        guard status == errSecSuccess else { throw CloudSessionStoreError.randomSourceFailed }
        return data
    }
}

protocol CloudSessionTimeProviding {
    var currentDate: Date { get }
}

struct SystemCloudSessionClock: CloudSessionTimeProviding {
    var currentDate: Date { Date() }
}

@MainActor
final class CloudSessionStore {
    nonisolated static let format = "aetheris.account-session"
    nonisolated static let currentVersion = 1
    nonisolated static let currentKeyID = "session-master-key-v1"
    nonisolated static let purpose = "account-session-credentials-v1"
    nonisolated static let maximumFileSize = 16 * 1_024
    nonisolated static let masterKeyLength = 32
    nonisolated static let nonceLength = 12

    struct Envelope: Codable, Equatable {
        var format: String
        var version: Int
        var keyID: String
        var nonce: String
        var ciphertext: String
        var tag: String
    }

    private struct FileIdentity: Equatable {
        let device: dev_t
        let inode: ino_t
    }

    private struct InspectedFile {
        let identity: FileIdentity?
        let data: Data?
        let envelope: Envelope?
    }

    private let directoryURL: URL
    private let fileURL: URL
    private let fileManager: FileManager
    private let keychain: any CredentialVault
    private let random: any CloudSessionRandomProviding
    private let clock: any CloudSessionTimeProviding
    private let beforeReplace: (() throws -> Void)?

    init(
        directoryURL: URL? = nil,
        keychain: (any CredentialVault)? = nil,
        random: any CloudSessionRandomProviding = SystemCloudSessionRandom(),
        clock: any CloudSessionTimeProviding = SystemCloudSessionClock(),
        fileManager: FileManager = .default,
        beforeReplace: (() throws -> Void)? = nil
    ) {
        let support = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let dataDirectory = Bundle.main.object(forInfoDictionaryKey: "AetherisDataDirectory") as? String ?? "Aetheris"
        let resolvedDirectory = directoryURL ?? support.appendingPathComponent(dataDirectory, isDirectory: true)
        self.directoryURL = resolvedDirectory
        self.fileURL = resolvedDirectory.appendingPathComponent("account-session", isDirectory: false)
        self.keychain = keychain ?? KeychainStore.shared
        self.random = random
        self.clock = clock
        self.fileManager = fileManager
        self.beforeReplace = beforeReplace
    }

    var sessionFileURL: URL { fileURL }
    var currentTime: Date { clock.currentDate }

    func isAbsoluteExpired(_ credentials: CloudSessionCredentials) -> Bool {
        guard let expiresAt = credentials.absoluteExpiresAt else { return false }
        return expiresAt <= clock.currentDate
    }

    /// Returns nil when no session exists. A legacy plaintext file throws
    /// `.legacyPlaintextPresent` instead of being accepted as an encrypted one.
    func read() throws -> CloudSessionCredentials? {
        guard try prepareDirectory(create: false) else { return nil }
        let inspected = try inspectFile(createDirectory: false)
        guard inspected.data != nil else { return nil }
        guard let envelope = inspected.envelope else {
            throw CloudSessionStoreError.legacyPlaintextPresent
        }
        return try decrypt(envelope)
    }

    /// Migrates only the legacy raw token representation. The old file remains
    /// untouched unless encryption, Keychain storage, and the complete atomic
    /// replacement succeed. Atomic rename removes plaintext only at commit.
    @discardableResult
    func migrateLegacyIfNeeded() throws -> CloudSessionCredentials? {
        guard try prepareDirectory(create: true) else { return nil }
        let inspected = try inspectFile(createDirectory: true)
        guard let data = inspected.data else { return nil }
        if let envelope = inspected.envelope {
            return try decrypt(envelope)
        }
        guard !Self.looksLikeEnvelopeJSON(data) else {
            throw CloudSessionStoreError.invalidEnvelope
        }
        guard let rawToken = String(data: data, encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines),
              !rawToken.isEmpty else {
            throw CloudSessionStoreError.invalidCredentials
        }
        let credentials = CloudSessionCredentials(legacyToken: rawToken)
        try credentials.validate()
        try save(credentials, allowReplacingLegacyPlaintext: true)
        return credentials
    }

    /// `allowReplacingLegacyPlaintext` is intentionally explicit. Ordinary
    /// login/refresh saves must not silently destroy the only v1 token before
    /// the caller has completed any required server-side migration.
    func save(
        _ credentials: CloudSessionCredentials,
        allowReplacingLegacyPlaintext: Bool = false
    ) throws {
        try credentials.validate()
        try prepareDirectory(create: true)
        let existing = try inspectFile(createDirectory: true)
        if existing.envelope == nil, let data = existing.data {
            guard !Self.looksLikeEnvelopeJSON(data),
                  String(data: data, encoding: .utf8)?
                .trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false else {
                throw CloudSessionStoreError.invalidEnvelope
            }
            guard allowReplacingLegacyPlaintext else {
                throw CloudSessionStoreError.legacyPlaintextPresent
            }
        }

        let key: SymmetricKey
        if let oldEnvelope = existing.envelope {
            key = try readMasterKey()
            // Never replace a tampered/undecryptable existing credential with
            // a new plaintext payload under the same file name.
            _ = try Self.open(
                oldEnvelope,
                key: key,
                expectedKeyID: oldEnvelope.keyID,
                aad: Self.additionalData(keyID: oldEnvelope.keyID)
            )
        } else if let oldKeyData = try keychain.readSecret(.cloudSessionMasterKey) {
            key = try validatedMasterKey(oldKeyData)
        } else {
            let generated = try random.randomData(count: Self.masterKeyLength)
            key = try validatedMasterKey(generated)
            try keychain.saveSecret(generated, for: .cloudSessionMasterKey)
        }

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let plaintext = try encoder.encode(credentials)
        let nonceData = try random.randomData(count: Self.nonceLength)
        let envelope = try Self.seal(
            plaintext,
            key: key,
            keyID: Self.currentKeyID,
            nonceData: nonceData,
            aad: Self.additionalData(keyID: Self.currentKeyID)
        )
        let envelopeEncoder = JSONEncoder()
        envelopeEncoder.outputFormatting = [.sortedKeys]
        let envelopeData = try envelopeEncoder.encode(envelope)
        guard envelopeData.count <= Self.maximumFileSize else {
            throw CloudSessionStoreError.fileTooLarge
        }

        // Verify the exact bytes before touching the old file.
        let opened = try Self.open(
            envelope,
            key: key,
            expectedKeyID: Self.currentKeyID,
            aad: Self.additionalData(keyID: Self.currentKeyID)
        )
        guard opened == plaintext else { throw CloudSessionStoreError.encodingFailed }

        let temporaryURL = directoryURL.appendingPathComponent(
            ".account-session.tmp-\(UUID().uuidString)",
            isDirectory: false
        )
        try writeTemporaryFile(envelopeData, to: temporaryURL)
        var didReplace = false
        defer {
            if !didReplace { try? fileManager.removeItem(at: temporaryURL) }
        }

        try beforeReplace?()
        try validateTargetIdentity(existing.identity, expectedData: existing.data)
        let directoryFD = Darwin.open(
            directoryURL.path,
            O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC
        )
        guard directoryFD >= 0 else { throw CloudSessionStoreError.replaceFailed }
        defer { close(directoryFD) }
        var directoryInfo = stat()
        guard fstat(directoryFD, &directoryInfo) == 0,
              (directoryInfo.st_mode & S_IFMT) == S_IFDIR,
              directoryInfo.st_uid == geteuid() else {
            throw CloudSessionStoreError.replaceFailed
        }
        guard renameat(
            directoryFD,
            temporaryURL.lastPathComponent,
            directoryFD,
            "account-session"
        ) == 0 else {
            throw CloudSessionStoreError.replaceFailed
        }
        didReplace = true
        try? excludeFromBackup(fileURL)
        if fsync(directoryFD) != 0 {
            // The rename already committed; reporting failure here would make
            // the caller believe the old credential still exists.
        }
    }

    /// Deletes ciphertext and independently stored identity secrets. If one
    /// deletion fails, all others are still attempted and an aggregate-safe
    /// generic error is returned.
    func delete(includingDevicePrivateKey: Bool = true) throws {
        var firstError: Error?
        var sessionFileDeleted = false
        do {
            if try prepareDirectory(create: false) {
                try deleteSessionFile()
            }
            sessionFileDeleted = true
        } catch {
            firstError = error
        }
        // If ciphertext deletion failed, retain the master key: deleting it
        // would make the still-present and potentially recoverable file useless.
        if sessionFileDeleted {
            do { try keychain.deleteSecret(.cloudSessionMasterKey) } catch { firstError = firstError ?? error }
            if includingDevicePrivateKey {
                do { try keychain.deleteSecret(.deviceSigningPrivateKey) } catch { firstError = firstError ?? error }
            }
        }
        if firstError != nil { throw CloudSessionStoreError.deletionFailed }
    }

    // MARK: Envelope/AAD (internal to allow negative AAD tests)

    nonisolated static func additionalData(keyID: String) -> Data {
        let value = "\(format)\n\(currentVersion)\n\(keyID)\n\(purpose)"
        return Data(value.utf8)
    }

    nonisolated static func seal(
        _ plaintext: Data,
        key: SymmetricKey,
        keyID: String = currentKeyID,
        aad: Data
    ) throws -> Envelope {
        let nonceData = Data((0..<nonceLength).map { _ in UInt8.random(in: 0...255) })
        return try seal(plaintext, key: key, keyID: keyID, nonceData: nonceData, aad: aad)
    }

    nonisolated static func seal(
        _ plaintext: Data,
        key: SymmetricKey,
        keyID: String = currentKeyID,
        nonceData: Data,
        aad: Data
    ) throws -> Envelope {
        guard nonceData.count == nonceLength else { throw CloudSessionStoreError.randomSourceFailed }
        let nonce: AES.GCM.Nonce
        do { nonce = try AES.GCM.Nonce(data: nonceData) } catch {
            throw CloudSessionStoreError.randomSourceFailed
        }
        do {
            let box = try AES.GCM.seal(plaintext, using: key, nonce: nonce, authenticating: aad)
            return Envelope(
                format: format,
                version: currentVersion,
                keyID: keyID,
                nonce: nonceData.base64EncodedString(),
                ciphertext: box.ciphertext.base64EncodedString(),
                tag: box.tag.base64EncodedString()
            )
        } catch {
            throw CloudSessionStoreError.encodingFailed
        }
    }

    // MARK: Directory and file validation

    @discardableResult
    private func prepareDirectory(create: Bool) throws -> Bool {
        var statResult = stat()
        if lstat(directoryURL.path, &statResult) != 0 {
            guard errno == ENOENT else { throw CloudSessionStoreError.directoryUnsafe }
            guard create else { return false }
            var created = false
            do {
                try fileManager.createDirectory(at: directoryURL, withIntermediateDirectories: true)
                created = true
            } catch {
                throw CloudSessionStoreError.directoryUnsafe
            }
            if created {
                try fileManager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directoryURL.path)
            }
        }

        var info = stat()
        guard lstat(directoryURL.path, &info) == 0 else { throw CloudSessionStoreError.directoryUnsafe }
        guard (info.st_mode & S_IFMT) == S_IFDIR else { throw CloudSessionStoreError.directoryUnsafe }
        guard info.st_uid == geteuid() else { throw CloudSessionStoreError.wrongOwner }

        let fd = Darwin.open(
            directoryURL.path,
            O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC
        )
        guard fd >= 0 else { throw CloudSessionStoreError.directoryUnsafe }
        defer { close(fd) }
        var openedInfo = stat()
        guard fstat(fd, &openedInfo) == 0,
              (openedInfo.st_mode & S_IFMT) == S_IFDIR,
              openedInfo.st_uid == geteuid() else {
            throw CloudSessionStoreError.directoryUnsafe
        }
        if openedInfo.st_mode & 0o777 != 0o700 {
            guard fchmod(fd, 0o700) == 0 else {
                throw CloudSessionStoreError.directoryUnsafe
            }
        }
        try? excludeFromBackup(directoryURL)
        return true
    }

    private func inspectFile(createDirectory: Bool) throws -> InspectedFile {
        var info = stat()
        if lstat(fileURL.path, &info) != 0 {
            guard errno == ENOENT else { throw CloudSessionStoreError.readFailed }
            return InspectedFile(identity: nil, data: nil, envelope: nil)
        }
        let identity = try validateRegularFileStat(&info)
        let data = try readOpenedFile(expectedIdentity: identity)
        let envelope = Self.envelopeIfPresent(in: data)
        if let envelope {
            _ = try validateEnvelopeMetadata(envelope)
        } else if Self.looksLikeEnvelopeJSON(data) {
            // A damaged/unknown envelope must never be silently reclassified as
            // a legacy token and overwritten.
            throw CloudSessionStoreError.invalidEnvelope
        }
        return InspectedFile(identity: identity, data: data, envelope: envelope)
    }

    private func validateRegularFileStat(_ info: inout stat) throws -> FileIdentity {
        let type = info.st_mode & S_IFMT
        guard type == S_IFREG else { throw CloudSessionStoreError.notRegularFile }
        guard info.st_uid == geteuid() else { throw CloudSessionStoreError.wrongOwner }
        guard info.st_nlink == 1 else { throw CloudSessionStoreError.hardLinkedFile }
        if info.st_size > Self.maximumFileSize { throw CloudSessionStoreError.fileTooLarge }
        return FileIdentity(device: info.st_dev, inode: info.st_ino)
    }

    private func readOpenedFile(expectedIdentity: FileIdentity) throws -> Data {
        let fd = Darwin.open(fileURL.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { throw CloudSessionStoreError.readFailed }
        defer { close(fd) }

        var info = stat()
        guard fstat(fd, &info) == 0 else { throw CloudSessionStoreError.readFailed }
        let identity = FileIdentity(device: info.st_dev, inode: info.st_ino)
        guard identity == expectedIdentity else { throw CloudSessionStoreError.pathChanged }
        guard (info.st_mode & S_IFMT) == S_IFREG, info.st_uid == geteuid(), info.st_nlink == 1 else {
            throw CloudSessionStoreError.notRegularFile
        }
        guard info.st_size <= Self.maximumFileSize else { throw CloudSessionStoreError.fileTooLarge }
        if info.st_mode & 0o777 != 0o600 {
            guard fchmod(fd, 0o600) == 0 else { throw CloudSessionStoreError.invalidCredentials }
        }

        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4_096)
        while true {
            let count = Darwin.read(fd, &buffer, buffer.count)
            if count > 0 {
                data.append(buffer, count: count)
                guard data.count <= Self.maximumFileSize else {
                    throw CloudSessionStoreError.fileTooLarge
                }
            } else if count == 0 {
                break
            } else if errno == EINTR {
                continue
            } else {
                throw CloudSessionStoreError.readFailed
            }
        }
        return data
    }

    private func validateTargetIdentity(_ expected: FileIdentity?, expectedData: Data?) throws {
        var info = stat()
        if lstat(fileURL.path, &info) == 0 {
            let actual = try validateRegularFileStat(&info)
            guard let expected, actual == expected else { throw CloudSessionStoreError.pathChanged }
            // Catch content changes made after the initial authentication read.
            let currentData = try readOpenedFile(expectedIdentity: actual)
            guard currentData == expectedData else { throw CloudSessionStoreError.pathChanged }
        } else {
            guard errno == ENOENT else { throw CloudSessionStoreError.readFailed }
            guard expected == nil else { throw CloudSessionStoreError.pathChanged }
        }
    }

    private func deleteSessionFile() throws {
        var info = stat()
        guard lstat(fileURL.path, &info) == 0 else {
            if errno == ENOENT { return }
            throw CloudSessionStoreError.deletionFailed
        }
        guard (info.st_mode & S_IFMT) == S_IFREG, info.st_uid == geteuid() else {
            throw CloudSessionStoreError.notRegularFile
        }
        guard unlink(fileURL.path) == 0 || errno == ENOENT else {
            throw CloudSessionStoreError.deletionFailed
        }
    }

    // MARK: Cryptographic envelope

    private func readMasterKey() throws -> SymmetricKey {
        guard let data = try keychain.readSecret(.cloudSessionMasterKey) else {
            throw CloudSessionStoreError.masterKeyUnavailable
        }
        return try validatedMasterKey(data)
    }

    private func validatedMasterKey(_ data: Data) throws -> SymmetricKey {
        guard data.count == Self.masterKeyLength else { throw CloudSessionStoreError.invalidKey }
        return SymmetricKey(data: data)
    }

    private func decrypt(_ envelope: Envelope) throws -> CloudSessionCredentials {
        let metadata = try validateEnvelopeMetadata(envelope)
        let key = try readMasterKey()
        let plaintext = try Self.open(
            envelope,
            key: key,
            expectedKeyID: metadata,
            aad: Self.additionalData(keyID: metadata)
        )
        let decoder = JSONDecoder()
        do {
            let credentials = try decoder.decode(CloudSessionCredentials.self, from: plaintext)
            try credentials.validate()
            return credentials
        } catch let error as CloudSessionStoreError {
            throw error
        } catch {
            throw CloudSessionStoreError.invalidCredentials
        }
    }

    @discardableResult
    private func validateEnvelopeMetadata(_ envelope: Envelope) throws -> String {
        guard envelope.format == Self.format else { throw CloudSessionStoreError.unsupportedFormat }
        guard envelope.version == Self.currentVersion else { throw CloudSessionStoreError.unknownVersion }
        guard envelope.keyID == Self.currentKeyID else { throw CloudSessionStoreError.unknownKeyID }
        return envelope.keyID
    }

    private func decodeEnvelope(from data: Data) throws -> Envelope {
        let decoder = JSONDecoder()
        guard let envelope = try? decoder.decode(Envelope.self, from: data) else {
            throw CloudSessionStoreError.invalidEnvelope
        }
        return envelope
    }

    private static func envelopeIfPresent(in data: Data) -> Envelope? {
        guard looksLikeEnvelopeJSON(data) else { return nil }
        return try? JSONDecoder().decode(Envelope.self, from: data)
    }

    private static func looksLikeEnvelopeJSON(_ data: Data) -> Bool {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return false
        }
        let keys = Set(object.keys)
        if keys.contains("format") || keys.contains("ciphertext") || keys.contains("nonce") || keys.contains("tag") {
            return true
        }
        // Truncated/corrupt JSON is still an attempted envelope. Do not let a
        // parser failure reclassify it as a legacy token and overwrite it.
        guard let text = String(data: data, encoding: .utf8) else { return false }
        return text.contains(Self.format) || text.contains("\"ciphertext\"") ||
            text.contains("\"keyID\"") || text.contains("\"nonce\"")
    }

    nonisolated static func open(
        _ envelope: Envelope,
        key: SymmetricKey,
        expectedKeyID: String = currentKeyID,
        aad: Data
    ) throws -> Data {
        guard envelope.format == format else { throw CloudSessionStoreError.unsupportedFormat }
        guard envelope.version == currentVersion else { throw CloudSessionStoreError.unknownVersion }
        guard envelope.keyID == expectedKeyID else { throw CloudSessionStoreError.unknownKeyID }
        guard let nonceData = Data(base64Encoded: envelope.nonce),
              let ciphertext = Data(base64Encoded: envelope.ciphertext),
              let tag = Data(base64Encoded: envelope.tag),
              nonceData.count == nonceLength,
              !ciphertext.isEmpty,
              tag.count == 16 else {
            throw CloudSessionStoreError.invalidEnvelope
        }
        do {
            let nonce = try AES.GCM.Nonce(data: nonceData)
            let box = try AES.GCM.SealedBox(nonce: nonce, ciphertext: ciphertext, tag: tag)
            return try AES.GCM.open(box, using: key, authenticating: aad)
        } catch {
            throw CloudSessionStoreError.decryptionFailed
        }
    }

    // MARK: Safe temporary file

    private func writeTemporaryFile(_ data: Data, to url: URL) throws {
        let flags = O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC
        let fd = Darwin.open(url.path, flags, 0o600)
        guard fd >= 0 else { throw CloudSessionStoreError.writeFailed }
        var shouldClose = true
        defer { if shouldClose { close(fd) } }

        guard fchmod(fd, 0o600) == 0 else { throw CloudSessionStoreError.writeFailed }
        var written = 0
        try data.withUnsafeBytes { buffer in
            guard let base = buffer.baseAddress else { return }
            while written < data.count {
                let result = Darwin.write(fd, base.advanced(by: written), data.count - written)
                if result > 0 {
                    written += result
                } else if result < 0, errno == EINTR {
                    continue
                } else {
                    throw CloudSessionStoreError.writeFailed
                }
            }
        }
        guard written == data.count, fsync(fd) == 0 else {
            throw CloudSessionStoreError.writeFailed
        }
        close(fd)
        shouldClose = false
        try? excludeFromBackup(url)
    }

    private func excludeFromBackup(_ url: URL) throws {
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var mutableURL = url
        try mutableURL.setResourceValues(values)
    }

    private func fsyncDirectoryBestEffort() {
        let fd = Darwin.open(directoryURL.path, O_RDONLY)
        guard fd >= 0 else { return }
        if fsync(fd) != 0 {
            // The rename already committed. Throwing here would incorrectly
            // tell the caller that the old credential survived.
        }
        close(fd)
    }
}
