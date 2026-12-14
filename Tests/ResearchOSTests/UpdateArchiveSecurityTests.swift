import XCTest
import CryptoKit
@testable import ResearchOS

@MainActor
final class UpdateArchiveSecurityTests: XCTestCase {
    func testAcceptsValidStoredAppArchive() throws {
        let data = try ZipTestBuilder.archive(entries: [
            ZipTestEntry(name: "Aetheris.app/"),
            ZipTestEntry(name: "Aetheris.app/Contents/"),
            ZipTestEntry(name: "Aetheris.app/Contents/Info.plist", data: Data("<plist/>".utf8)),
            ZipTestEntry(name: "Aetheris.app/Contents/MacOS/ResearchOS", data: Data("binary".utf8)),
        ])
        XCTAssertNoThrow(try UpdateArchiveSecurityValidator.validate(data: data))
    }

    func testAcceptsRealZipAppArchiveIncludingDeflate() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("valid-app-zip-\(UUID().uuidString)", isDirectory: true)
        let app = directory.appendingPathComponent("Aetheris.app", isDirectory: true)
        let executable = app.appendingPathComponent("Contents/MacOS/ResearchOS")
        try FileManager.default.createDirectory(at: executable.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("binary".utf8).write(to: executable)
        try Data("<plist version=\"1.0\"/>".utf8).write(to: app.appendingPathComponent("Contents/Info.plist"))
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.path)

        let archive = directory.appendingPathComponent("Aetheris.zip")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
        process.currentDirectoryURL = directory
        process.arguments = ["-q", "-r", "-y", archive.path, "Aetheris.app"]
        try process.run()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0)
        XCTAssertNoThrow(try UpdateArchiveSecurityValidator.validate(url: archive))
    }

    func testRejectsMaliciousPaths() throws {
        let names = [
            "../outside",
            "Aetheris.app/../../outside",
            "/tmp/outside",
            "C:outside",
            "Aetheris.app\\Contents\\MacOS\\ResearchOS",
            "Aetheris.app//Info.plist",
            "Aetheris.app/./Info.plist",
            ".",
            "..",
            "",
        ]
        for name in names {
            let data = try ZipTestBuilder.archive(entries: [ZipTestEntry(name: name, data: Data("x".utf8))])
            XCTAssertThrowsError(
                try UpdateArchiveSecurityValidator.validate(data: data),
                "path should be rejected: \(name.debugDescription)"
            )
        }
    }

    func testRejectsDuplicateAndNormalizedConflictPaths() throws {
        let entries = [
            ZipTestEntry(name: "Aetheris.app/Contents/Info.plist", data: Data("a".utf8)),
            ZipTestEntry(name: "Aetheris.app/Contents/Info.plist", data: Data("b".utf8)),
        ]
        let data = try ZipTestBuilder.archive(entries: entries)
        XCTAssertThrowsError(try UpdateArchiveSecurityValidator.validate(data: data))
    }

    func testRejectsSymlinkAndSpecialUnixModes() throws {
        let modes: [UInt32] = [0o120777, 0o010644, 0o020644, 0o060644]
        for mode in modes {
            let entry = ZipTestEntry(
                name: "Aetheris.app/Contents/MacOS/ResearchOS",
                data: Data("target".utf8),
                externalAttributes: mode << 16
            )
            let data = try ZipTestBuilder.archive(entries: [entry])
            XCTAssertThrowsError(try UpdateArchiveSecurityValidator.validate(data: data), "mode \(octal: mode)")
        }
    }

    func testRejectsEncryptionUnsupportedCompressionAndZIP64() throws {
        let encrypted = ZipTestEntry(name: "Aetheris.app/Info.plist", flags: 0x0001)
        XCTAssertThrowsError(try validateSingle(encrypted))

        let strongEncryption = ZipTestEntry(name: "Aetheris.app/Info.plist", flags: 0x0040)
        XCTAssertThrowsError(try validateSingle(strongEncryption))

        let unsupportedMethod = ZipTestEntry(name: "Aetheris.app/Info.plist", method: 99)
        XCTAssertThrowsError(try validateSingle(unsupportedMethod))

        let zip64Extra = ZipTestEntry(
            name: "Aetheris.app/Info.plist",
            centralExtra: Data([0x01, 0x00, 0x00, 0x00])
        )
        XCTAssertThrowsError(try validateSingle(zip64Extra))

        let zip64Sized = ZipTestEntry(
            name: "Aetheris.app/Info.plist",
            method: 8,
            compressedSizeOverride: UInt32.max,
            uncompressedSizeOverride: UInt32.max
        )
        XCTAssertThrowsError(try validateSingle(zip64Sized))
    }

    func testRejectsEmptyTruncatedAndTooManyEntries() throws {
        let empty = try ZipTestBuilder.archive(entries: [])
        XCTAssertThrowsError(try UpdateArchiveSecurityValidator.validate(data: empty))

        let valid = try ZipTestBuilder.archive(entries: [
            ZipTestEntry(name: "Aetheris.app/Info.plist", data: Data("x".utf8))
        ])
        XCTAssertThrowsError(try UpdateArchiveSecurityValidator.validate(data: valid.dropLast(4)))

        let entries = [
            ZipTestEntry(name: "Aetheris.app/one", data: Data("1".utf8)),
            ZipTestEntry(name: "Aetheris.app/two", data: Data("2".utf8)),
        ]
        let two = try ZipTestBuilder.archive(entries: entries)
        let limits = UpdateArchiveSecurityValidator.Limits(maxEntries: 1)
        XCTAssertThrowsError(try UpdateArchiveSecurityValidator.validate(data: two, limits: limits))
    }

    func testRejectsSingleAndTotalUncompressedLimitsWithoutAllocating() throws {
        let oversizedFile = ZipTestEntry(
            name: "Aetheris.app/huge",
            method: 8,
            uncompressedSizeOverride: 2 * 1024 * 1024 * 1024 + 1
        )
        let singleData = try ZipTestBuilder.archive(entries: [oversizedFile])
        XCTAssertThrowsError(try UpdateArchiveSecurityValidator.validate(data: singleData))

        let entries = [
            ZipTestEntry(name: "Aetheris.app/huge1", method: 8, uncompressedSizeOverride: 1_500_000_000),
            ZipTestEntry(name: "Aetheris.app/huge2", method: 8, uncompressedSizeOverride: 1_500_000_000),
        ]
        let totalData = try ZipTestBuilder.archive(entries: entries)
        XCTAssertThrowsError(try UpdateArchiveSecurityValidator.validate(data: totalData))

        let small = [
            ZipTestEntry(name: "Aetheris.app/a", method: 8, uncompressedSizeOverride: 8),
            ZipTestEntry(name: "Aetheris.app/b", method: 8, uncompressedSizeOverride: 8),
        ]
        let smallData = try ZipTestBuilder.archive(entries: small)
        let smallLimits = UpdateArchiveSecurityValidator.Limits(
            maxEntries: 10,
            maxUncompressedFileBytes: 8,
            maxUncompressedTotalBytes: 15,
            maxArchiveBytes: 100_000
        )
        XCTAssertThrowsError(try UpdateArchiveSecurityValidator.validate(data: smallData, limits: smallLimits))
    }

    func testInstallRejectsMaliciousArchiveBeforeCreatingStaging() async throws {
        let signingKey = Curve25519.Signing.PrivateKey()
        let bundle = try makeBundle()
        let manager = AppUpdateManager(
            signer: try AppReleaseSigner(publicKeyData: signingKey.publicKey.rawRepresentation),
            bundle: bundle,
            defaults: UserDefaults(suiteName: "zip.install.\(UUID().uuidString)")!,
            releasePaused: false,
            configuration: AppUpdateConfiguration(allowsCustomFeed: true)
        )

        let maliciousData = try ZipTestBuilder.archive(entries: [
            ZipTestEntry(name: "../escape", data: Data("bad".utf8))
        ])
        let archive = FileManager.default.temporaryDirectory
            .appendingPathComponent("malicious-\(UUID().uuidString).zip")
        try maliciousData.write(to: archive)

        let manifest = AppReleaseManifest(
            keyID: "release-v1",
            version: "2.0.0",
            build: "4",
            minimumOS: "14.0",
            notes: nil,
            file: "Aetheris.zip",
            sha256: sha256(maliciousData),
            signature: "",
            size: maliciousData.count,
            publishedAt: nil
        )
        let signature = try signingKey.signature(
            for: AppUpdateManager.v2SignaturePayload(manifest, keyID: "release-v1")
        ).base64EncodedString()
        let signed = AppReleaseManifest(
            keyID: manifest.keyID, version: manifest.version, build: manifest.build,
            minimumOS: manifest.minimumOS, notes: manifest.notes, file: manifest.file,
            sha256: manifest.sha256, signature: signature, size: manifest.size,
            publishedAt: nil
        )
        manager.state = .ready(archive, signed)

        let before = try stagingDirectories()
        XCTAssertThrowsError(try manager.installAndRestart(archiveURL: archive))
        let after = try stagingDirectories()
        XCTAssertEqual(before, after, "validation must fail before staging is created")
        try? FileManager.default.removeItem(at: archive)
    }

    private func validateSingle(_ entry: ZipTestEntry) throws {
        let data = try ZipTestBuilder.archive(entries: [entry])
        try UpdateArchiveSecurityValidator.validate(data: data)
    }

    private func stagingDirectories() throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: FileManager.default.temporaryDirectory.path)
            .filter { $0.hasPrefix("Aetheris-update-") }
            .sorted()
    }

    private func makeBundle() throws -> Bundle {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("zip-bundle-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let values: [String: Any] = [
            "CFBundleShortVersionString": "1.0.0",
            "CFBundleVersion": "3",
            "CFBundleIdentifier": "local.aetheris.desktop.dev",
        ]
        let plist = directory.appendingPathComponent("Info.plist")
        try PropertyListSerialization.data(fromPropertyList: values, format: .xml, options: 0).write(to: plist)
        return try XCTUnwrap(Bundle(url: directory))
    }

    private func sha256(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}

private struct ZipTestEntry {
    var name: String
    var data: Data
    var flags: UInt16
    var method: UInt16
    var externalAttributes: UInt32?
    var compressedSizeOverride: UInt32?
    var uncompressedSizeOverride: UInt32?
    var centralExtra: Data

    init(
        name: String,
        data: Data = Data(),
        flags: UInt16 = 0x0800,
        method: UInt16 = 0,
        externalAttributes: UInt32? = nil,
        compressedSizeOverride: UInt32? = nil,
        uncompressedSizeOverride: UInt32? = nil,
        centralExtra: Data = Data()
    ) {
        self.name = name
        self.data = data
        self.flags = flags
        self.method = method
        self.externalAttributes = externalAttributes
        self.compressedSizeOverride = compressedSizeOverride
        self.uncompressedSizeOverride = uncompressedSizeOverride
        self.centralExtra = centralExtra
    }
}

private enum ZipTestBuilder {
    static func archive(entries: [ZipTestEntry]) throws -> Data {
        var locals = Data()
        var central = Data()
        var records: [(offset: Int, entry: ZipTestEntry, nameData: Data)] = []

        for entry in entries {
            let nameData = Data(entry.name.utf8)
            let offset = locals.count
            let crc = crc32(entry.data)
            let compressedSize = entry.compressedSizeOverride ?? UInt32(entry.data.count)
            let uncompressedSize = entry.uncompressedSizeOverride ?? UInt32(entry.data.count)
            let attributes = entry.externalAttributes ?? defaultAttributes(name: entry.name)

            locals.appendLE(UInt32(0x0403_4b50))
            locals.appendLE(UInt16(20))
            locals.appendLE(entry.flags)
            locals.appendLE(entry.method)
            locals.appendLE(UInt16(0))
            locals.appendLE(UInt16(0))
            locals.appendLE(crc)
            locals.appendLE(compressedSize)
            locals.appendLE(uncompressedSize)
            locals.appendLE(UInt16(nameData.count))
            locals.appendLE(UInt16(0))
            locals.append(nameData)
            locals.append(entry.data)

            records.append((offset, entry, nameData))
            central.appendLE(UInt32(0x0201_4b50))
            central.appendLE(UInt16((3 << 8) | 20))
            central.appendLE(UInt16(20))
            central.appendLE(entry.flags)
            central.appendLE(entry.method)
            central.appendLE(UInt16(0))
            central.appendLE(UInt16(0))
            central.appendLE(crc)
            central.appendLE(compressedSize)
            central.appendLE(uncompressedSize)
            central.appendLE(UInt16(nameData.count))
            central.appendLE(UInt16(entry.centralExtra.count))
            central.appendLE(UInt16(0)) // file comment length
            central.appendLE(UInt16(0)) // disk number start
            central.appendLE(UInt16(0)) // internal attributes
            central.appendLE(attributes)
            central.appendLE(UInt32(offset))
            central.append(nameData)
            central.append(entry.centralExtra)
        }

        let centralOffset = locals.count
        let centralSize = central.count
        var eocd = Data()
        eocd.appendLE(UInt32(0x0605_4b50))
        eocd.appendLE(UInt16(0))
        eocd.appendLE(UInt16(0))
        eocd.appendLE(UInt16(entries.count))
        eocd.appendLE(UInt16(entries.count))
        eocd.appendLE(UInt32(centralSize))
        eocd.appendLE(UInt32(centralOffset))
        eocd.appendLE(UInt16(0))
        return locals + central + eocd
    }

    private static func defaultAttributes(name: String) -> UInt32 {
        let mode: UInt32 = name.hasSuffix("/") ? 0o040755 : 0o100644
        return mode << 16
    }

    private static func crc32(_ data: Data) -> UInt32 {
        var crc: UInt32 = 0xffff_ffff
        for byte in data {
            crc ^= UInt32(byte)
            for _ in 0..<8 {
                crc = (crc >> 1) ^ ((crc & 1) == 1 ? 0xedb8_8320 : 0)
            }
        }
        return ~crc
    }
}

private extension Data {
    mutating func appendLE<T: FixedWidthInteger>(_ value: T) {
        var little = value.littleEndian
        Swift.withUnsafeBytes(of: &little) { append(contentsOf: $0) }
    }
}

private extension DefaultStringInterpolation {
    mutating func appendInterpolation(octal value: UInt32) {
        appendInterpolation(String(value, radix: 8))
    }
}
