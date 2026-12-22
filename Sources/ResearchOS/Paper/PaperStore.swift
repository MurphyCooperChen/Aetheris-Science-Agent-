import Foundation
import Observation

@MainActor
@Observable
final class PaperStore {
    private(set) var snapshot = PaperSnapshot()
    var lastError: String?

    let fileURL: URL
    let directoryRoot: URL
    private let fileManager = FileManager.default
    private let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }()
    private let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()

    var writeGate: WorkspaceWriteGate?

    init(storageDirectory: URL) {
        fileURL = storageDirectory.appendingPathComponent("papers.json")
        directoryRoot = storageDirectory.appendingPathComponent("Papers", isDirectory: true)
        try? fileManager.createDirectory(at: directoryRoot, withIntermediateDirectories: true)
        load()
    }

    var papers: [ResearchPaper] { snapshot.papers }
    var selectedPaperID: UUID? { snapshot.selectedPaperID }

    var selectedPaper: ResearchPaper? {
        guard let id = snapshot.selectedPaperID else { return nil }
        return paper(id: id)
    }

    func paper(id: UUID?) -> ResearchPaper? {
        guard let id else { return nil }
        return snapshot.papers.first { $0.id == id }
    }

    @discardableResult
    func create(title: String, researchType: PaperResearchType, field: String = "") -> ResearchPaper? {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            lastError = "论文标题不能为空"
            return nil
        }
        var paper = ResearchPaper(title: trimmed, researchType: researchType, field: field)
        PaperTemplatePlanner.initialize(&paper)
        snapshot.papers.insert(paper, at: 0)
        snapshot.selectedPaperID = paper.id
        do {
            try directory(for: paper)
            try writeMemory(for: paper)
            try save()
            lastError = nil
            return paper
        } catch {
            snapshot.papers.removeAll { $0.id == paper.id }
            snapshot.selectedPaperID = nil
            lastError = error.localizedDescription
            return nil
        }
    }

    func select(id: UUID?) {
        snapshot.selectedPaperID = id
        try? save()
    }

    func upsert(_ paper: ResearchPaper) {
        var value = paper
        value.updatedAt = Date()
        if let index = snapshot.papers.firstIndex(where: { $0.id == paper.id }) {
            let existing = snapshot.papers[index]
            if existing.isReadOnlyPublished && !value.isReadOnlyPublished {
                lastError = PaperLifecycleError.publishedPaperFrozen.localizedDescription
                return
            }
            if existing.isReadOnlyPublished {
                // Publication finalization happens before the first frozen
                // save; all later aggregate writes are rejected here.
                lastError = PaperLifecycleError.publishedPaperFrozen.localizedDescription
                return
            }
            snapshot.papers[index] = value
        } else {
            snapshot.papers.insert(value, at: 0)
        }
        if snapshot.selectedPaperID == nil {
            snapshot.selectedPaperID = value.id
        }
        do {
            try writeMemory(for: value)
            try save()
            lastError = nil
        } catch {
            lastError = error.localizedDescription
        }
    }

    private func writeMemory(for paper: ResearchPaper) throws {
        let directory = try directory(for: paper)
        let url = directory.appendingPathComponent(PaperMemory.fileName)
        try Data(PaperMemory.render(paper).utf8).write(to: url, options: .atomic)
    }

    func delete(id: UUID) {
        if let paper = paper(id: id), paper.isReadOnlyPublished {
            lastError = PaperLifecycleError.publishedPaperFrozen.localizedDescription
            return
        }
        snapshot.papers.removeAll { $0.id == id }
        if snapshot.selectedPaperID == id {
            snapshot.selectedPaperID = snapshot.papers.first?.id
        }
        try? save()
    }

    @discardableResult
    func attachMission(_ missionID: UUID, to paperID: UUID) -> ResearchPaper? {
        guard var paper = paper(id: paperID) else { return nil }
        if !paper.missionIDs.contains(missionID) { paper.missionIDs.append(missionID) }
        paper.activeMissionID = missionID
        upsert(paper)
        return self.paper(id: paperID)
    }

    func record(_ event: PaperAuditEvent, to paperID: UUID) {
        guard var paper = paper(id: paperID) else { return }
        paper.auditEvents.append(event)
        if paper.auditEvents.count > 4_000 {
            paper.auditEvents.removeFirst(paper.auditEvents.count - 4_000)
        }
        upsert(paper)
    }

    func directory(for paper: ResearchPaper) throws -> URL {
        let root = directoryRoot.standardizedFileURL
        let directory = root.appendingPathComponent(paper.id.uuidString, isDirectory: true).standardizedFileURL
        guard directory.path.hasPrefix(root.path + "/") else {
            throw PaperStoreError.invalidDirectory
        }
        for name in ["manuscript", "data", "figures", "evidence", "reviews", "submission", "proof", "exports"] {
            try fileManager.createDirectory(
                at: directory.appendingPathComponent(name, isDirectory: true),
                withIntermediateDirectories: true
            )
        }
        return directory
    }

    func save() throws {
        if writeGate?.isActive == false {
            throw PaperStoreError.workspaceInactive
        }
        do {
            let data = try encoder.encode(snapshot)
            try data.write(to: fileURL, options: .atomic)
        } catch {
            throw PaperStoreError.persistence(error.localizedDescription)
        }
    }

    private func load() {
        guard fileManager.fileExists(atPath: fileURL.path) else { return }
        do {
            let data = try Data(contentsOf: fileURL)
            let decoded = try decoder.decode(PaperSnapshot.self, from: data)
            snapshot = decoded
            for index in snapshot.papers.indices {
                PaperTemplatePlanner.initialize(&snapshot.papers[index])
            }
            if let selected = snapshot.selectedPaperID,
               !snapshot.papers.contains(where: { $0.id == selected }) {
                snapshot.selectedPaperID = snapshot.papers.first?.id
            }
        } catch {
            lastError = "无法读取论文数据：\(error.localizedDescription)"
            quarantineCorruptSnapshot()
        }
    }

    private func quarantineCorruptSnapshot() {
        let formatter = ISO8601DateFormatter()
        let target = fileURL.deletingLastPathComponent()
            .appendingPathComponent("papers-corrupt-\(formatter.string(from: Date())).json")
        try? fileManager.moveItem(at: fileURL, to: target)
    }
}

enum PaperStoreError: LocalizedError {
    case invalidDirectory, workspaceInactive, persistence(String)

    var errorDescription: String? {
        switch self {
        case .invalidDirectory: "论文目录无效，已停止写入。"
        case .workspaceInactive: "当前工作区已切换，旧论文数据不再写入。"
        case .persistence(let message): "无法保存论文数据：\(message)"
        }
    }
}
