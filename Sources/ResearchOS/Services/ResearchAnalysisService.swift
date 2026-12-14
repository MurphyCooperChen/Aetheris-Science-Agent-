import Foundation
import CryptoKit

struct DatasetAnalysisResult: Codable, Equatable {
    let ok: Bool
    let rowCount: Int
    let columnCount: Int
    let truncated: Bool
    let markdown: String?
    let json: String?
    let jsonRelativePath: String?
    let markdownRelativePath: String?
    let chartRelativePath: String?
    let summary: String
}

struct MolecularDescriptorResult: Codable, Equatable {
    let ok: Bool
    let rdkitVersion: String
    let canonicalSMILES: String
    let formula: String
    let molecularWeight: Double
    let exactMass: Double
    let logP: Double
    let tpsa: Double
    let hydrogenBondDonors: Int
    let hydrogenBondAcceptors: Int
    let rotatableBonds: Int
    let ringCount: Int
    let heavyAtomCount: Int
    let formalCharge: Int

    var markdownSummary: String {
        """
        **\(formula)** · RDKit \(rdkitVersion)
        - 规范化 SMILES：`\(canonicalSMILES)`
        - 分子量：\(String(format: "%.3f", molecularWeight))；精确质量：\(String(format: "%.5f", exactMass))
        - LogP：\(String(format: "%.3f", logP))；TPSA：\(String(format: "%.2f", tpsa))
        - HBD/HBA：\(hydrogenBondDonors)/\(hydrogenBondAcceptors)；可旋转键：\(rotatableBonds)；环：\(ringCount)
        """
    }
}

struct PreparedResearchExecution {
    let record: ResearchExecutionRecord
    let operation: ResearchScriptOperation
    let arguments: [String]
    let inputData: Data?
    let inputSHA256: String?
}

@MainActor
final class ResearchAnalysisService {
    private let workspaceStore: WorkspaceStore
    private let executionStore: ResearchExecutionStore
    private let runner: any ResearchExecutionOperations
    private let agentStore: AgentStore?

    init(
        workspaceStore: WorkspaceStore,
        executionStore: ResearchExecutionStore,
        agentStore: AgentStore? = nil,
        runner: (any ResearchExecutionOperations)? = nil
    ) {
        self.workspaceStore = workspaceStore
        self.executionStore = executionStore
        self.agentStore = agentStore
        self.runner = runner ?? ResearchExecutionService()
    }

    func prepareDatasetAnalysis(
        datasetID: UUID,
        context: AgentContext,
        conversationID: UUID? = nil,
        workflowID: UUID? = nil,
        nodeID: UUID? = nil,
        attemptID: String? = nil
    ) async throws -> PreparedResearchExecution {
        guard let dataset = workspaceStore.datasets.first(where: { $0.id == datasetID }) else {
            throw ResearchToolError.invalidArguments("找不到指定数据集")
        }
        if !context.datasetIDs.isEmpty {
            guard context.datasetIDs.contains(datasetID) else {
                throw ResearchToolError.notAuthorized("该数据集不在本次会话选择的上下文中")
            }
        } else if let projectID = context.projectID ?? workspaceStore.projects.first?.id {
            guard dataset.projectID == projectID else {
                throw ResearchToolError.notAuthorized("该数据集不属于当前研究项目")
            }
        } else {
            throw ResearchToolError.notAuthorized("请先选择研究项目或数据集")
        }
        // Resolve once for authorization/path validation, then snapshot the
        // bytes through O_NOFOLLOW descriptors. Approval cannot be redirected
        // by replacing the file or Datasets directory while the card is open.
        _ = try workspaceStore.paths.resolveResource(dataset.fileName, in: workspaceStore.paths.datasets)
        let inputData = try workspaceStore.paths.readResourceData(
            dataset.fileName, in: workspaceStore.paths.datasets, maxBytes: 64_000_000
        )
        let inputHash = Self.sha256(of: inputData)
        let runtime = await runner.detectRuntime()
        let scriptHash = try? runner.scriptSHA256(for: .csvAnalysis)
        let record = try executionStore.create(
            operation: .csvAnalysis,
            title: "分析数据集 · \(dataset.name)",
            inputSummary: "\(dataset.name) · \(dataset.rowCount) 行 · SHA-256 \(inputHash.prefix(12))",
            inputReference: dataset.fileName,
            conversationID: conversationID,
            workflowID: workflowID,
            nodeID: nodeID,
            attemptID: attemptID,
            scriptSHA256: scriptHash,
            runtimeVersion: runtime.headline
        )
        let fileExtension = (dataset.fileName as NSString).pathExtension.lowercased()
        return PreparedResearchExecution(
            record: record,
            operation: .csvAnalysis,
            arguments: [fileExtension == "tsv" || fileExtension == "tab" ? "tsv" : "csv"],
            inputData: inputData,
            inputSHA256: inputHash
        )
    }

    func prepareChemistry(
        smiles: String,
        conversationID: UUID? = nil,
        workflowID: UUID? = nil,
        nodeID: UUID? = nil,
        attemptID: String? = nil
    ) async throws -> PreparedResearchExecution {
        let normalized = smiles.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalized.isEmpty, normalized.count <= 4_096 else {
            throw ResearchToolError.invalidArguments("SMILES 不能为空且不得超过 4096 字符")
        }
        let runtime = await runner.detectRuntime()
        guard runtime.pythonAvailable else {
            throw ResearchExecutionError.pythonUnavailable(runtime.detectionMessage ?? "Python 不可用")
        }
        guard runtime.rdkitAvailable else {
            throw ResearchExecutionError.pythonUnavailable("未检测到 RDKit；分子描述符操作未启动。")
        }
        let scriptHash = try? runner.scriptSHA256(for: .chemistryDescriptors)
        let record = try executionStore.create(
            operation: .chemistryDescriptors,
            inputSummary: normalized,
            conversationID: conversationID,
            workflowID: workflowID,
            nodeID: nodeID,
            attemptID: attemptID,
            scriptSHA256: scriptHash,
            runtimeVersion: runtime.headline
        )
        return PreparedResearchExecution(
            record: record,
            operation: .chemistryDescriptors,
            arguments: [],
            inputData: Data(normalized.utf8),
            inputSHA256: nil
        )
    }

    func run(_ prepared: PreparedResearchExecution, timeout: TimeInterval = 60) async throws -> ResearchProcessResult {
        guard try executionStore.markRunning(id: prepared.record.id) else {
            throw CancellationError()
        }
        agentStore?.record("research_execution_started", detail: "\(prepared.operation.rawValue) \(prepared.record.id)")
        let result: ResearchProcessResult
        do {
            result = try await runner.runFixed(
                operation: prepared.operation,
                arguments: prepared.arguments,
                workingDirectory: nil,
                timeout: timeout,
                outputLimit: prepared.operation == .csvAnalysis ? 14_000_000 : 128_000,
                standardInput: prepared.inputData
            )
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            let message = ModelErrorSanitizer.displayMessage(for: error)
            let failed = ResearchProcessResult(
                status: .failed, exitCode: nil, standardOutput: "", standardError: message,
                outputTruncated: false, duration: Date().timeIntervalSince(prepared.record.requestedAt)
            )
            try? executionStore.finish(id: prepared.record.id, result: failed, errorMessage: message)
            agentStore?.record("research_execution_failed", detail: "\(prepared.operation.rawValue) start-failed \(prepared.record.id)")
            throw error
        }
        guard executionStore.record(id: prepared.record.id)?.status == .running else {
            // A node/workflow cancellation won the race. Do not collect or
            // register output from the late process callback.
            throw CancellationError()
        }
        let artifacts: [String]
        do {
            artifacts = result.status == .succeeded
                ? try persistSuccessfulOutputs(result: result, prepared: prepared)
                : []
        } catch {
            let message = ModelErrorSanitizer.displayMessage(for: error)
            let failed = ResearchProcessResult(
                status: .failed, exitCode: result.exitCode, standardOutput: "",
                standardError: message, outputTruncated: result.outputTruncated,
                duration: result.duration
            )
            try? executionStore.finish(id: prepared.record.id, result: failed, errorMessage: message)
            throw error
        }
        try executionStore.finish(id: prepared.record.id, result: result, artifacts: artifacts)
        agentStore?.record(
            result.status == .succeeded ? "research_execution_completed" : "research_execution_failed",
            detail: "\(prepared.operation.rawValue) \(result.status.rawValue) \(prepared.record.id)"
        )
        return result
    }

    func deny(_ prepared: PreparedResearchExecution, reason: String) throws {
        try executionStore.deny(id: prepared.record.id, reason: reason)
        agentStore?.record("research_execution_denied", detail: "\(prepared.operation.rawValue) \(prepared.record.id)")
    }

    func datasetAnalysisResult(
        from process: ResearchProcessResult,
        prepared: PreparedResearchExecution
    ) throws -> DatasetAnalysisResult {
        guard process.status == .succeeded else {
            throw ResearchExecutionError.startFailed(process.combinedLog.prefix(1_000).description)
        }
        let response = try Self.decodeDatasetResponse(from: process)
        let jsonData = try JSONSerialization.data(withJSONObject: response.analysis, options: [.prettyPrinted, .sortedKeys])
        let json = String(decoding: jsonData, as: UTF8.self)
        let jsonRelative = "Artifacts/Executions/\(prepared.record.id.uuidString)/dataset-analysis.json"
        let markdownRelative = "Artifacts/Executions/\(prepared.record.id.uuidString)/dataset-analysis.md"
        let chartRelative = response.chartPNG == nil
            ? nil
            : "Artifacts/Executions/\(prepared.record.id.uuidString)/numeric-distributions.png"
        return DatasetAnalysisResult(
            ok: true,
            rowCount: response.rowCount,
            columnCount: response.columnCount,
            truncated: response.truncated,
            markdown: response.markdown,
            json: json,
            jsonRelativePath: jsonRelative,
            markdownRelativePath: markdownRelative,
            chartRelativePath: chartRelative,
            summary: response.markdown
        )
    }

    func molecularResult(from process: ResearchProcessResult) throws -> MolecularDescriptorResult {
        guard process.status == .succeeded else {
            throw ResearchExecutionError.startFailed(process.combinedLog.prefix(1_000).description)
        }
        guard let data = process.standardOutput.data(using: .utf8) else {
            throw ResearchExecutionError.invalidConfiguration("RDKit 输出不是 UTF-8")
        }
        do {
            return try JSONDecoder().decode(MolecularDescriptorResult.self, from: data)
        } catch {
            throw ResearchExecutionError.invalidConfiguration("RDKit 结果无法解码：\(error.localizedDescription)")
        }
    }

    private struct DatasetScriptResponse {
        let rowCount: Int
        let columnCount: Int
        let truncated: Bool
        let analysis: [String: Any]
        let markdown: String
        let chartPNG: Data?
    }

    private static func decodeDatasetResponse(from process: ResearchProcessResult) throws -> DatasetScriptResponse {
        guard let data = process.standardOutput.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let ok = object["ok"] as? Bool, ok,
              let rowCount = object["rowCount"] as? Int,
              let columnCount = object["columnCount"] as? Int,
              let truncated = object["truncated"] as? Bool,
              let analysis = object["analysis"] as? [String: Any],
              let markdown = object["markdown"] as? String else {
            throw ResearchExecutionError.invalidConfiguration("数据集分析结果缺少必要字段")
        }
        var chart: Data?
        if let encoded = object["chartPNG"] as? String {
            guard encoded.count < 12_000_000,
                  let decoded = Data(base64Encoded: encoded),
                  decoded.starts(with: [0x89, 0x50, 0x4E, 0x47]) else {
                throw ResearchExecutionError.invalidConfiguration("图表数据无效")
            }
            chart = decoded
        }
        return DatasetScriptResponse(
            rowCount: rowCount, columnCount: columnCount, truncated: truncated,
            analysis: analysis, markdown: markdown, chartPNG: chart
        )
    }

    private func persistSuccessfulOutputs(
        result: ResearchProcessResult,
        prepared: PreparedResearchExecution
    ) throws -> [String] {
        let directoryFD = try executionStore.openDirectory(for: prepared.record.id)
        defer { close(directoryFD) }
        switch prepared.operation {
        case .csvAnalysis:
            let response = try Self.decodeDatasetResponse(from: result)
            let json = try JSONSerialization.data(withJSONObject: response.analysis, options: [.prettyPrinted, .sortedKeys])
            var paths = [
                try executionStore.writeArtifact(
                    named: "dataset-analysis.json", data: json,
                    directoryFD: directoryFD, executionID: prepared.record.id
                ),
                try executionStore.writeArtifact(
                    named: "dataset-analysis.md", data: Data(response.markdown.utf8),
                    directoryFD: directoryFD, executionID: prepared.record.id
                ),
            ]
            if let chart = response.chartPNG {
                paths.append(try executionStore.writeArtifact(
                    named: "numeric-distributions.png", data: chart,
                    directoryFD: directoryFD, executionID: prepared.record.id
                ))
            }
            return paths
        case .chemistryDescriptors:
            guard let data = result.standardOutput.data(using: .utf8),
                  (try? JSONDecoder().decode(MolecularDescriptorResult.self, from: data)) != nil else {
                throw ResearchExecutionError.invalidConfiguration("RDKit 结果无法保存")
            }
            return [try executionStore.writeArtifact(
                named: "molecular-descriptors.json", data: data,
                directoryFD: directoryFD, executionID: prepared.record.id
            )]
        }
    }

    private static func sha256(of data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}
