import Foundation
import UniformTypeIdentifiers
import Darwin

@MainActor
final class WorkflowValueStore {
    let directory: URL

    private let fileManager: FileManager
    private let directoryFD: Int32
    var writeGate: WorkspaceWriteGate?

    init(directory: URL, fileManager: FileManager = .default, writeGate: WorkspaceWriteGate? = nil) {
        self.fileManager = fileManager
        self.writeGate = writeGate
        self.directory = directory.standardizedFileURL
        directoryFD = open(directory.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
    }

    deinit {
        if directoryFD >= 0 { close(directoryFD) }
    }

    /// Saves UTF-8 text inside the run directory and returns a portable file reference.
    func saveText(_ text: String, title: String, ext: String) throws -> WorkflowFileRef {
        try saveData(Data(text.utf8), title: title, ext: ext)
    }

    /// Saves raw bytes (PDF, images, HTML…) inside the run directory.
    func saveData(_ data: Data, title: String, ext: String) throws -> WorkflowFileRef {
        if writeGate?.isActive == false {
            throw WorkflowValueStoreError.pathEscapesRunDirectory
        }
        let root = try prepareDirectory()
        let fileExtension = try safeExtension(ext)
        let baseName = try safeBaseName(title, fileExtension: fileExtension)
        let fileName = try availableFileName(baseName: baseName, extension: fileExtension, in: root)
        let destination = root.appendingPathComponent(fileName, isDirectory: false)

        guard destination.deletingLastPathComponent().standardizedFileURL == root else {
            throw WorkflowValueStoreError.pathEscapesRunDirectory
        }

        try writeAtomicallyViaFD(data, fileName: fileName)
        let uti = UTType(filenameExtension: fileExtension)?.identifier
        return WorkflowFileRef(
            relativePath: fileName,
            fileName: fileName,
            byteCount: data.count,
            uniformTypeIdentifier: uti
        )
    }

    private func prepareDirectory() throws -> URL {
        guard directoryFD >= 0 else { throw WorkflowValueStoreError.pathEscapesRunDirectory }
        var info = stat()
        guard fstat(directoryFD, &info) == 0, (info.st_mode & S_IFMT) == S_IFDIR else {
            throw WorkflowValueStoreError.pathEscapesRunDirectory
        }
        return directory
    }

    private func writeAtomicallyViaFD(_ data: Data, fileName: String) throws {
        guard !fileName.contains("/") && fileName != "." && fileName != ".." else {
            throw WorkflowValueStoreError.invalidFileName(fileName)
        }
        let flags = O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW
        let fd = openat(directoryFD, fileName, flags, 0o644)
        guard fd >= 0 else { throw WorkflowValueStoreError.pathEscapesRunDirectory }
        var storageError: Error?
        data.withUnsafeBytes { buffer in
            guard let base = buffer.baseAddress else { return }
            var remaining = buffer.count
            var offset = 0
            while remaining > 0 {
                let written = Darwin.write(fd, base.advanced(by: offset), remaining)
                if written <= 0 {
                    storageError = WorkflowValueStoreError.pathEscapesRunDirectory
                    break
                }
                remaining -= written
                offset += written
            }
        }
        close(fd)
        if let storageError {
            unlinkat(directoryFD, fileName, 0)
            throw storageError
        }
    }

    private func safeBaseName(_ title: String, fileExtension: String) throws -> String {
        if title.contains("/") || title.contains("\\") {
            throw WorkflowValueStoreError.invalidFileName(title)
        }

        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmedTitle != "." && trimmedTitle != ".." else {
            throw WorkflowValueStoreError.invalidFileName(title)
        }

        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: " -_."))
        var scalars: [UnicodeScalar] = []
        for scalar in trimmedTitle.unicodeScalars {
            if CharacterSet.controlCharacters.contains(scalar) {
                scalars.append("_")
            } else if allowed.contains(scalar) {
                scalars.append(scalar)
            } else {
                scalars.append("_")
            }
        }

        var base = String(String.UnicodeScalarView(scalars))
            .trimmingCharacters(in: CharacterSet(charactersIn: " ."))
        if base.count > 120 {
            base = String(base.prefix(120)).trimmingCharacters(in: CharacterSet(charactersIn: " ."))
        }
        if base.isEmpty {
            base = "report"
        }

        let suffix = ".\(fileExtension)"
        if base.lowercased().hasSuffix(suffix.lowercased()), base.count > suffix.count {
            base.removeLast(suffix.count)
        }
        return base
    }

    private func safeExtension(_ ext: String) throws -> String {
        var value = ext.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        while value.hasPrefix(".") {
            value.removeFirst()
        }
        guard !value.isEmpty,
              value.count <= 12,
              value.allSatisfy({ $0.isLetter || $0.isNumber }) else {
            throw WorkflowValueStoreError.invalidFileName(ext)
        }
        return value
    }

    private func availableFileName(baseName: String, extension: String, in root: URL) throws -> String {
        let first = "\(baseName).\(`extension`)"
        if !pathExists(first, in: root) {
            return first
        }

        for index in 2...999 {
            let candidate = "\(baseName)-\(index).\(`extension`)"
            if !pathExists(candidate, in: root) {
                return candidate
            }
        }

        let candidate = "\(baseName)-\(UUID().uuidString).\(`extension`)"
        guard !pathExists(candidate, in: root) else {
            throw WorkflowValueStoreError.invalidFileName(baseName)
        }
        return candidate
    }

    private func pathExists(_ fileName: String, in root: URL) -> Bool {
        guard !fileName.contains("/") else { return true }
        return faccessat(directoryFD, fileName, F_OK, 0) == 0 || errno == ELOOP
    }
}

enum WorkflowValueStoreError: LocalizedError {
    case invalidFileName(String)
    case pathEscapesRunDirectory

    var errorDescription: String? {
        switch self {
        case .invalidFileName(let name):
            "文件名包含不允许的路径或字符：\(name)"
        case .pathEscapesRunDirectory:
            "产物路径超出了本次运行目录"
        }
    }
}
