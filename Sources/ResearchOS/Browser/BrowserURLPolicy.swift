import Foundation
import Darwin

enum BrowserURLPolicy {
    static let defaultHomepage = URL(string: "https://www.cnki.net/")!

    /// Normalizes address-bar input and validates every scheme before WebKit
    /// sees the request. A missing scheme is treated as an HTTPS host name.
    static func normalize(_ input: String, taskDirectory: URL?) throws -> URL {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw BrowserURLPolicyError.empty }
        guard trimmed.rangeOfCharacter(from: .newlines) == nil,
              !trimmed.contains("\0") else {
            throw BrowserURLPolicyError.invalid
        }

        let candidateText: String
        if trimmed.hasPrefix("/") {
            // A literal absolute filesystem path has no URL scheme. Treat it
            // as a file candidate instead of producing https:///tmp/... .
            candidateText = URL(fileURLWithPath: trimmed).absoluteString
        } else if let scheme = URL(string: trimmed)?.scheme?.lowercased() {
            candidateText = trimmed
            guard scheme == "http" || scheme == "https" || scheme == "file" else {
                throw BrowserURLPolicyError.unsupportedScheme(scheme)
            }
        } else {
            candidateText = "https://\(trimmed)"
        }

        guard var components = URLComponents(string: candidateText) else {
            throw BrowserURLPolicyError.invalid
        }
        let scheme = components.scheme?.lowercased() ?? ""
        components.scheme = scheme

        if scheme == "file" {
            guard let taskDirectory else { throw BrowserURLPolicyError.missingTaskDirectory }
            guard let url = components.url, url.isFileURL else {
                throw BrowserURLPolicyError.invalid
            }
            return try validateFileURL(url, taskDirectory: taskDirectory)
        }

        guard scheme == "http" || scheme == "https",
              let host = components.host?.trimmingCharacters(in: .whitespacesAndNewlines),
              !host.isEmpty,
              components.user == nil,
              components.password == nil,
              let url = components.url else {
            throw BrowserURLPolicyError.invalid
        }
        let address = addressClass(forHost: host)
        if address == .invalid {
            throw NavigationNetworkPolicyError.blocked(host: host, category: .invalid)
        }
        return url
    }

    static func validate(_ url: URL, taskDirectory: URL?) throws -> URL {
        if url.isFileURL {
            guard let taskDirectory else { throw BrowserURLPolicyError.missingTaskDirectory }
            return try validateFileURL(url, taskDirectory: taskDirectory)
        }
        return try normalize(url.absoluteString, taskDirectory: taskDirectory)
    }

    static func isFileURL(_ url: URL, within taskDirectory: URL) -> Bool {
        guard let filePath = decodedFilePath(url) else { return false }
        let rootPath = realOrNearestExistingPath(taskDirectory.standardizedFileURL.path)
        let resolvedFile = realOrNearestExistingPath(filePath)
        return isPath(resolvedFile, within: rootPath)
    }

    private static func validateFileURL(_ url: URL, taskDirectory: URL) throws -> URL {
        guard let filePath = decodedFilePath(url),
              isFileURL(url, within: taskDirectory) else {
            throw BrowserURLPolicyError.fileOutsideTaskDirectory
        }
        _ = filePath
        return url.standardizedFileURL
    }

    private static func decodedFilePath(_ url: URL) -> String? {
        guard url.isFileURL,
              isLocalFileHost(url.host),
              url.user == nil,
              url.password == nil,
              let path = url.path.removingPercentEncoding,
              path.hasPrefix("/"),
              !path.contains("\0"),
              !path.split(separator: "/", omittingEmptySubsequences: false).contains("..") else {
            return nil
        }
        return (path as NSString).standardizingPath
    }

    private static func isLocalFileHost(_ host: String?) -> Bool {
        guard let host, !host.isEmpty else { return true }
        return host.lowercased() == "localhost"
    }

    private static func isPath(_ path: String, within root: String) -> Bool {
        let rootPath = root.hasSuffix("/") && root != "/" ? String(root.dropLast()) : root
        if rootPath == "/" { return path.hasPrefix("/") }
        return path == rootPath || path.hasPrefix(rootPath + "/")
    }

    /// realpath resolves all existing symlinks. For a not-yet-created resource,
    /// resolve the nearest existing ancestor and retain only normalized tails.
    private static func realOrNearestExistingPath(_ input: String) -> String {
        let standardized = (input as NSString).standardizingPath
        if let resolved = canonicalPath(standardized) { return resolved }

        var existing = standardized
        var tail: [String] = []
        let fileManager = FileManager.default
        while !existing.isEmpty, existing != "/" {
            if fileManager.fileExists(atPath: existing) {
                if let resolved = canonicalPath(existing) {
                    return tail.reversed().reduce(resolved) { partial, component in
                        (partial as NSString).appendingPathComponent(component)
                    }
                }
                break
            }
            tail.append((existing as NSString).lastPathComponent)
            existing = (existing as NSString).deletingLastPathComponent
        }
        if existing == "/", let resolved = canonicalPath("/") {
            return tail.reversed().reduce(resolved) { partial, component in
                (partial as NSString).appendingPathComponent(component)
            }
        }
        return standardized
    }

    private static func canonicalPath(_ path: String) -> String? {
        guard let resolved = realpath(path, nil) else { return nil }
        defer { free(resolved) }
        return String(cString: resolved)
    }

    // MARK: - Host/IP classification

    static func canonicalHost(_ host: String) -> String {
        var value = host.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if value.hasSuffix(".") { value.removeLast() }
        if value.hasPrefix("["), value.hasSuffix("]") {
            value = String(value.dropFirst().dropLast())
        }
        if let percent = value.firstIndex(of: "%") {
            value = String(value[..<percent])
        }
        return value
    }

    static func addressClass(forHost rawHost: String) -> BrowserAddressCategory {
        let host = canonicalHost(rawHost)
        guard !host.isEmpty else { return .invalid }

        if host == "localhost" || host.hasSuffix(".localhost") { return .loopback }
        if host == "metadata.google.internal" || host == "metadata" ||
            host == "instance-data" || host.hasSuffix(".metadata.google.internal") {
            return .metadata
        }
        if host.hasSuffix(".local") { return .linkLocal }
        if host.hasSuffix(".internal") || host.hasSuffix(".home.arpa") {
            return .privateNetwork
        }

        if let ipv4 = parseIPv4(host) {
            return classifyIPv4(ipv4)
        }
        if host.contains(":") {
            if let ipv6 = parseIPv6(host) {
                return classifyIPv6(ipv6)
            }
            return .invalid
        }
        if isNumericIPv4Attempt(host) { return .invalid }
        return .hostnameWithoutIPLiteral
    }

    static func browserIPInfo(forHost rawHost: String) -> BrowserIPInfo? {
        let host = canonicalHost(rawHost)
        if let ipv4 = parseIPv4(host) {
            return BrowserIPInfo(family: "IPv4", category: classifyIPv4(ipv4), isIPv4Mapped: false)
        }
        guard host.contains(":"), let ipv6 = parseIPv6(host) else { return nil }
        let mapped = isIPv4Mapped(ipv6)
        let category = classifyIPv6(ipv6)
        return BrowserIPInfo(family: "IPv6", category: category, isIPv4Mapped: mapped)
    }

    private static func parseIPv4(_ host: String) -> UInt32? {
        let parts = host.split(separator: ".", omittingEmptySubsequences: false)
        guard (1...4).contains(parts.count) else { return nil }
        var values: [UInt32] = []
        for part in parts {
            guard let value = parseIPv4Component(String(part)) else { return nil }
            values.append(value)
        }
        let count = values.count
        let maxLast: UInt32
        if count == 1 {
            maxLast = UInt32.max
        } else {
            maxLast = (UInt32(1) << (8 * (5 - count))) - 1
        }
        for index in 0..<(count - 1) where values[index] > 255 { return nil }
        guard let last = values.last, last <= maxLast else { return nil }
        var result: UInt32 = 0
        for index in 0..<(count - 1) {
            result |= values[index] << (8 * (3 - index))
        }
        result |= last
        return result
    }

    private static func parseIPv4Component(_ text: String) -> UInt32? {
        guard !text.isEmpty, text.allSatisfy({ $0.isASCII && ($0.isNumber || "abcdefxABCDEF".contains($0)) }) else {
            return nil
        }
        let digits: String
        let radix: UInt32
        if text.lowercased().hasPrefix("0x") {
            digits = String(text.dropFirst(2))
            radix = 16
        } else if text.count > 1, text.hasPrefix("0") {
            digits = String(text.dropFirst())
            radix = 8
        } else {
            digits = text
            radix = 10
        }
        guard !digits.isEmpty else { return nil }
        var value: UInt32 = 0
        for scalar in digits.unicodeScalars {
            guard let digit = hexValue(scalar), digit < radix else { return nil }
            let multiplied = value.multipliedReportingOverflow(by: radix)
            guard !multiplied.overflow else { return nil }
            let added = multiplied.partialValue.addingReportingOverflow(digit)
            guard !added.overflow else { return nil }
            value = added.partialValue
        }
        return value
    }

    private static func hexValue(_ scalar: Unicode.Scalar) -> UInt32? {
        switch scalar.value {
        case 48...57: return scalar.value - 48
        case 65...70: return scalar.value - 55
        case 97...102: return scalar.value - 87
        default: return nil
        }
    }

    private static func isNumericIPv4Attempt(_ host: String) -> Bool {
        guard !host.isEmpty else { return false }
        let labels = host.split(separator: ".", omittingEmptySubsequences: false)
        let last = labels.last.map(String.init) ?? host
        let looksNumeric = last.allSatisfy(\.isNumber)
            || last.lowercased().hasPrefix("0x")
        guard looksNumeric else { return false }
        // A numeric final label in a dotted name is how non-canonical IPv4
        // forms are parsed. If our parser rejects it, fail closed instead of
        // letting the platform reinterpret it as a different DNS/IP target.
        return host.contains(".") || last.allSatisfy(\.isNumber) || last.lowercased().hasPrefix("0x")
    }

    private static func classifyIPv4(_ value: UInt32) -> BrowserAddressCategory {
        let a = UInt8((value >> 24) & 0xff)
        let b = UInt8((value >> 16) & 0xff)
        let c = UInt8((value >> 8) & 0xff)
        let d = UInt8(value & 0xff)

        if value == 0xA9FEA9FE { return .metadata } // 169.254.169.254
        if a == 127 { return .loopback }
        if a == 10 { return .privateNetwork }
        if a == 172 && (16...31).contains(Int(b)) { return .privateNetwork }
        if a == 192 && b == 168 { return .privateNetwork }
        if a == 169 && b == 254 { return .linkLocal }
        if value == 0 { return .unspecified } // 0.0.0.0
        if a == 0 { return .reserved }
        if a == 100 && (64...127).contains(Int(b)) { return .reserved } // CGNAT
        if a == 192 && b == 0 && c == 0 { return .reserved }
        if a == 192 && b == 0 && c == 2 { return .reserved }
        if a == 192 && b == 88 && c == 99 { return .reserved }
        if a == 198 && (b == 18 || b == 19) { return .reserved }
        if a == 198 && b == 51 && c == 100 { return .reserved }
        if a == 203 && b == 0 && c == 113 { return .reserved }
        if a >= 224 { return .reserved } // multicast, experimental, broadcast
        if a == 198 && b == 51 && c == 100 { return .reserved }
        _ = d
        return .publicInternet
    }

    private static func parseIPv6(_ host: String) -> [UInt8]? {
        var bytes = [UInt8](repeating: 0, count: 16)
        let parsed = bytes.withUnsafeMutableBytes { buffer -> Int32 in
            inet_pton(AF_INET6, host, buffer.baseAddress)
        }
        return parsed == 1 ? bytes : nil
    }

    private static func isIPv4Mapped(_ bytes: [UInt8]) -> Bool {
        Array(bytes[0..<10]) == Array(repeating: 0, count: 10)
            && bytes[10] == 0xff && bytes[11] == 0xff
    }

    private static func classifyIPv6(_ bytes: [UInt8]) -> BrowserAddressCategory {
        if isIPv4Mapped(bytes) {
            let value = bytes[12...15].reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
            return classifyIPv4(value)
        }
        if bytes == [UInt8](repeating: 0, count: 15) + [1] { return .loopback }
        if bytes.allSatisfy({ $0 == 0 }) { return .unspecified }
        if (bytes[0] & 0xfe) == 0xfc { return .uniqueLocal }
        if bytes[0] == 0xfe && (bytes[1] & 0xc0) == 0x80 { return .linkLocal }
        if bytes[0] == 0xff { return .reserved }
        if bytes[0] == 0x20 && bytes[1] == 0x01 && bytes[2] == 0x0d && bytes[3] == 0xb8 {
            return .reserved // documentation
        }
        if bytes[0] == 0x20 && bytes[1] == 0x01 && bytes[2] == 0x00 && bytes[3] == 0x02 {
            return .reserved // benchmarking
        }
        if bytes[0] == 0x20 && bytes[1] == 0x01 && bytes[2] == 0x00 &&
            (bytes[3] & 0xf0) == 0x10 {
            return .reserved // ORCHID
        }
        // NAT64 well-known prefix can embed a private IPv4 destination.
        if bytes[0] == 0x00 && bytes[1] == 0x64 && bytes[2] == 0xff &&
            bytes[3] == 0x9b && bytes[4...11].allSatisfy({ $0 == 0 }) {
            let value = bytes[12...15].reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
            return classifyIPv4(value)
        }
        return .publicInternet
    }
}
