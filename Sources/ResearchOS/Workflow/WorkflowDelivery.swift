import Foundation

enum WorkflowDeliveryType: String, Codable, CaseIterable, Identifiable {
    case researchReport = "research_report"
    case experimentReport = "experiment_report"
    case resultPackage = "result_package"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .researchReport: "研究报告"
        case .experimentReport: "实验报告"
        case .resultPackage: "结果包"
        }
    }

    init(from decoder: Decoder) throws {
        let value = try decoder.singleValueContainer().decode(String.self)
        self = Self(rawValue: value) ?? .researchReport
    }
}

struct WorkflowDeliveryManifest: Codable, Equatable {
    var schemaVersion = 1
    var deliveryID: UUID
    var type: WorkflowDeliveryType
    var title: String
    var generatedAt: Date
    var projectID: UUID?
    var workflowID: UUID
    var workflowRunID: UUID
    var nodeID: UUID
    var sourceRunIDs: [UUID]
    var mainFile: String
    var attachments: [WorkflowDeliveryAttachment]
    var citationCount: Int
    var status: String
    var requirements: String?
}

struct WorkflowDeliveryAttachment: Codable, Equatable {
    var fileName: String
    var relativePath: String
    var byteCount: Int
    var uniformTypeIdentifier: String?
    var sourceNodeID: UUID?
    var sourcePortID: String?
}

struct WorkflowDeliveryResult: Codable, Equatable {
    var deliveryID: UUID
    var manifest: WorkflowDeliveryManifest
    var files: [WorkflowFileRef]
}

enum WorkflowDeliveryBuilder {
    static func requirements(from node: WorkflowNode) -> String {
        node.parameters["requirements"]?.stringValue?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }

    static func renderMarkdown(
        report: String,
        title: String,
        type: WorkflowDeliveryType,
        requirements: String,
        citations: [Citation],
        tables: [WorkflowTable],
        attachments: [WorkflowFileRef]
    ) -> String {
        var sections: [String] = ["# \(title)", "", "> 交付类型：\(type.displayName)", ""]
        if !requirements.isEmpty {
            sections.append(contentsOf: ["## 要求与章节说明", "", requirements, ""])
        }
        sections.append(contentsOf: ["## 正文", "", report, ""])
        if !tables.isEmpty {
            sections.append("## 表格")
            for (index, table) in tables.enumerated() {
                sections.append("")
                if tables.count > 1 { sections.append("### 表格 \(index + 1)") }
                sections.append(table.headers.joined(separator: " | "))
                sections.append(table.headers.map { _ in "---" }.joined(separator: " | "))
                sections.append(contentsOf: table.rows.prefix(100).map { row in
                    table.headers.indices.map { column in
                        column < row.count ? row[column].replacingOccurrences(of: "|", with: "\\|") : ""
                    }.joined(separator: " | ")
                })
                if table.truncated || table.totalRowCount > table.rows.count {
                    sections.append("> 仅包含预览行；共 \(table.totalRowCount) 行，完整数据见上游节点或附件。")
                }
            }
            sections.append("")
        }
        if !citations.isEmpty {
            sections.append(contentsOf: ["## 引用来源", ""])
            for citation in citations {
                let locator = citation.locator.isEmpty ? "位置未记录" : citation.locator
                sections.append("- \(citation.title) · \(locator)")
            }
            sections.append("")
        }
        if !attachments.isEmpty {
            sections.append(contentsOf: ["## 附件", ""])
            for file in attachments {
                sections.append("- `\(file.fileName)` · \(file.byteCount) bytes")
            }
            sections.append("")
        }
        return sections.joined(separator: "\n")
    }
}
