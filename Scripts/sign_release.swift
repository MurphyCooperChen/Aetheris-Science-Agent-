import Foundation
import CryptoKit

struct Arguments {
    var archive = ""
    var version = ""
    var build = ""
    var file = ""
    var notes = ""
    var output = ""
    var keyPath = NSHomeDirectory() + "/Library/Application Support/LabCrew/signing/release-private-key.bin"
}

func value(_ name: String, in arguments: [String]) -> String? {
    guard let index = arguments.firstIndex(of: name), index + 1 < arguments.count else { return nil }
    return arguments[index + 1]
}

let arguments = CommandLine.arguments
var options = Arguments()
let minimumSupportedBuild = value("--minimum-supported-build", in: arguments)
options.archive = value("--archive", in: arguments) ?? ""
options.version = value("--version", in: arguments) ?? ""
options.build = value("--build", in: arguments) ?? ""
options.file = value("--file", in: arguments) ?? ""
options.notes = value("--notes", in: arguments) ?? ""
options.output = value("--output", in: arguments) ?? ""
options.keyPath = value("--private-key", in: arguments) ?? options.keyPath

guard !options.archive.isEmpty, !options.version.isEmpty, !options.build.isEmpty,
      !options.file.isEmpty, !options.output.isEmpty else {
    fputs("Missing required arguments\n", stderr)
    exit(2)
}
guard options.build.allSatisfy({ $0.isNumber && $0.isASCII }),
      options.build.contains(where: { $0 != "0" }) else {
    fputs("build must be a positive integer\n", stderr)
    exit(2)
}
func normalizedBuildNumber(_ value: String) -> String {
    let normalized = value.drop(while: { $0 == "0" })
    return normalized.isEmpty ? "0" : String(normalized)
}
if let floor = minimumSupportedBuild {
    let normalizedFloor = normalizedBuildNumber(floor)
    let normalizedBuild = normalizedBuildNumber(options.build)
    let floorFits = normalizedFloor.count < normalizedBuild.count
        || (normalizedFloor.count == normalizedBuild.count && normalizedFloor <= normalizedBuild)
    guard floor.allSatisfy({ $0.isNumber && $0.isASCII }),
          normalizedFloor != "0",
          floorFits else {
        fputs("minimum-supported-build must be a positive integer no greater than build\n", stderr)
        exit(2)
    }
}

let archiveURL = URL(fileURLWithPath: options.archive)
let archive = try Data(contentsOf: archiveURL, options: [.mappedIfSafe])
guard archive.count <= 300 * 1024 * 1024 else {
    fputs("archive exceeds 300MB\n", stderr)
    exit(2)
}
let digest = SHA256.hash(data: archive).map { String(format: "%02x", $0) }.joined()
let key = try Curve25519.Signing.PrivateKey(rawRepresentation: Data(contentsOf: URL(fileURLWithPath: options.keyPath)))
let keyID = "release-v1"
var payloadParts = [
    "AetherisReleaseV2", keyID, options.version, options.build, options.file, digest, String(archive.count),
]
if let minimumSupportedBuild { payloadParts.append(minimumSupportedBuild) }
let payload = payloadParts.joined(separator: "\n")
let signature = try key.signature(for: Data(payload.utf8)).base64EncodedString()
let formatter = ISO8601DateFormatter()
let manifest: [String: Any] = [
    "keyID": keyID,
    "version": options.version,
    "build": options.build,
    "minimumOS": "14.0",
    "notes": options.notes,
    "file": options.file,
    "sha256": digest,
    "signature": signature,
    "size": archive.count,
    "publishedAt": formatter.string(from: Date()),
]
if let minimumSupportedBuild {
    manifest["minimumSupportedBuild"] = minimumSupportedBuild
}
let data = try JSONSerialization.data(withJSONObject: manifest, options: [.prettyPrinted, .sortedKeys])
try data.write(to: URL(fileURLWithPath: options.output))
print("SHA256=\(digest)")
print("SIZE=\(archive.count)")
print("MANIFEST=\(options.output)")
