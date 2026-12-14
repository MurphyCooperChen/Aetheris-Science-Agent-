import Foundation

struct EvidenceSource: Codable, Equatable {
    var id: String
    var title: String
    var doi: String?
    var url: String?
    var locator: String?
    var kind: String
}

struct EvidenceItem: Codable, Equatable {
    var claim: String
    var sourceIDs: [String]
    var stance: String // support / against / neutral
    var status: String // cross_supported / single_source / unverified
    var detail: String
}

struct EvidenceMatrix: Codable, Equatable {
    var sources: [EvidenceSource] = []
    var items: [EvidenceItem] = []
    var generatedAt = Date()

    init(sources: [EvidenceSource] = [], items: [EvidenceItem] = []) {
        self.sources = sources
        self.items = items
    }

    var verifiedReferences: [EvidenceSource] {
        let used = Set(items.flatMap { $0.sourceIDs })
        return sources.filter { used.contains($0.id) }
    }

    var pendingCount: Int {
        items.filter { $0.status == "unverified" || $0.status == "single_source" }.count
    }

    func markdown() -> String {
        var lines = ["## 主张—证据矩阵", "", "| 主张 | 来源 | 立场 | 核验状态 | 说明 |", "| --- | --- | --- | --- | --- |"]
        let sourceTitle: (String) -> String = { id in
            sources.first { $0.id == id }?.title ?? id
        }
        for item in items {
            let refs = item.sourceIDs.map { sourceTitle($0) }.joined(separator: "；")
            lines.append("| \(Self.escape(item.claim)) | \(Self.escape(refs)) | \(item.stance) | \(item.status) | \(Self.escape(item.detail)) |")
        }
        if items.isEmpty { lines.append("| 暂无结构化主张 | — | — | unverified | 本轮未产生可核验证据 |") }
        lines.append(contentsOf: ["", "## 参考文献（仅已核验来源）", ""])
        for source in verifiedReferences {
            let doi = source.doi.map { " DOI: \($0)" } ?? ""
            let locator = source.locator.map { "（\($0)）" } ?? ""
            lines.append("- \(source.title)\(locator).\(doi)")
        }
        return lines.joined(separator: "\n")
    }

    static func escape(_ text: String) -> String {
        text.replacingOccurrences(of: "|", with: "\\|")
            .replacingOccurrences(of: "\n", with: " ")
    }
}

enum EvidenceMatrixBuilder {
    /// 从模型输出的 evidence JSON 构建；无法解析时把全文降级为单一待核实主张。
    static func parse(_ text: String, fallbackSources: [EvidenceSource]) -> EvidenceMatrix {
        var matrix = EvidenceMatrix(sources: fallbackSources)
        guard let json = extractJSON(text),
              let data = json.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let rawItems = object["items"] as? [[String: Any]] else {
            return matrix
        }
        let knownIDs = Set(fallbackSources.map(\.id))
        for raw in rawItems {
            let claim = (raw["claim"] as? String) ?? ""
            guard !claim.isEmpty else { continue }
            let ids = ((raw["sourceIDs"] as? [String]) ?? (raw["sources"] as? [String]) ?? [])
                .filter { knownIDs.contains($0) }
            let stance = (raw["stance"] as? String) ?? "neutral"
            let detail = (raw["detail"] as? String) ?? ""
            let uniqueSources = Set(ids)
            let status: String
            if ids.isEmpty { status = "unverified" }
            else if uniqueSources.count >= 2 { status = "cross_supported" }
            else { status = "single_source" }
            matrix.items.append(EvidenceItem(
                claim: claim, sourceIDs: ids, stance: stance, status: status, detail: detail
            ))
        }
        return matrix
    }

    static func sources(from references: [LiteratureReference], query: String) -> [EvidenceSource] {
        references.enumerated().map { index, ref in
            let doi = ref.doi.trimmingCharacters(in: .whitespacesAndNewlines)
            let url = ref.url.trimmingCharacters(in: .whitespacesAndNewlines)
            return EvidenceSource(
                id: doi.lowercased().isEmpty ? "crossref-\(index)-\(ref.title.hashValue)" : doi.lowercased(),
                title: ref.title,
                doi: doi.isEmpty ? nil : doi,
                url: url.isEmpty ? nil : url,
                locator: nil,
                kind: "crossref:\(query)"
            )
        }
    }

    static func merge(_ lhs: EvidenceMatrix, _ rhs: EvidenceMatrix) -> EvidenceMatrix {
        var result = lhs
        for source in rhs.sources where !result.sources.contains(where: { $0.id == source.id }) {
            result.sources.append(source)
        }
        let existingClaims = Set(result.items.map { $0.claim })
        for item in rhs.items where !existingClaims.contains(item.claim) {
            result.items.append(item)
        }
        return result
    }

    private static func extractJSON(_ text: String) -> String? {
        if let fenced = text.range(of: "```json"),
           let end = text.range(of: "```", range: fenced.upperBound..<text.endIndex) {
            return String(text[fenced.upperBound..<end.lowerBound])
        }
        guard let first = text.firstIndex(of: "{"), let last = text.lastIndex(of: "}") else { return nil }
        return String(text[first...last])
    }
}
