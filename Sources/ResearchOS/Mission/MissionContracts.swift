import Foundation

// MARK: - 代码执行契约

struct MissionCodeRequest {
    var missionDirectory: URL
    var taskID: UUID
    var code: String
    var suggestedName: String
    var timeout: TimeInterval
    var allowNetwork: Bool
}

struct MissionCodeResult: Equatable {
    var exitCode: Int32
    var stdout: String
    var stderr: String
    var startedAt: Date
    var finishedAt: Date
    var codeSHA256: String
    var logRelativePath: String
    var producedRelativePaths: [String]
    var environment: [String: String]
    var succeeded: Bool { exitCode == 0 }
}

// MARK: - 交付导出契约

struct MissionExportContent {
    var title: String
    var abstract: String
    /// 已含方法/结果/讨论/限制的完整 Markdown（不含证据表与参考文献也可，导出器会追加）。
    var markdownBody: String
    var evidenceMarkdown: String
    var referencesMarkdown: String
    /// 相对 Mission 目录的图片路径，例如 figures/figure-1.png。
    var figureRelativePaths: [String]
    /// 关键指标，用于幻灯片。
    var keyMetrics: [(String, String)]
}

struct MissionExportResult: Equatable {
    var relativePath: String
    var kind: String
    var detail: String
}

enum MissionExportError: LocalizedError {
    case failed(String)
    var errorDescription: String? {
        switch self { case .failed(let m): m }
    }
}
