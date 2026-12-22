import Foundation
import CryptoKit

@MainActor
enum MissionNodes {
    static func register(on registry: WorkflowNodeRegistry) {
        registry.register(
            WorkflowNodeDefinition(
                kind: "mission_code", title: "研究代码/图表", category: "自主研究", symbol: "terminal",
                inputs: [.input("documents", "上游资料", .markdown, required: false, multiple: true)],
                outputs: [
                    .output("report", "执行结论", .markdown),
                    .output("json", "结构化结果", .json),
                    .output("files", "代码与图表", .fileRefs)
                ],
                defaultParameters: ["instruction": .string("")]
            ),
            executor: MissionCodeExecutor()
        )
        registry.register(
            WorkflowNodeDefinition(
                kind: "mission_evidence", title: "证据矩阵", category: "自主研究", symbol: "checkmark.shield",
                inputs: [.input("documents", "检索与阅读结果", .markdown, required: false, multiple: true)],
                outputs: [
                    .output("report", "证据矩阵", .markdown),
                    .output("json", "证据 JSON", .json),
                    .output("files", "证据文件", .fileRefs)
                ],
                defaultParameters: ["instruction": .string("")]
            ),
            executor: MissionEvidenceExecutor()
        )
        registry.register(
            WorkflowNodeDefinition(
                kind: "mission_archive", title: "打包代码与结果", category: "自主研究", symbol: "zip",
                inputs: [.input("files", "代码与结果", .fileRefs, required: false, multiple: true)],
                outputs: [
                    .output("report", "归档说明", .markdown),
                    .output("files", "ZIP 归档", .fileRefs)
                ],
                defaultParameters: [:]
            ),
            executor: MissionArchiveExecutor()
        )
        registry.register(
            WorkflowNodeDefinition(
                kind: "mission_manifest", title: "汇总交付清单", category: "自主研究", symbol: "list.bullet.rectangle",
                inputs: [
                    .input("documents", "执行说明", .markdown, required: false, multiple: true),
                    .input("evidence", "证据矩阵", .markdown, required: false, multiple: true),
                    .input("files", "交付文件", .fileRefs, required: false, multiple: true)
                ],
                outputs: [
                    .output("report", "交付说明", .markdown),
                    .output("files", "清单文件", .fileRefs),
                    .output("json", "manifest", .json)
                ],
                defaultParameters: ["title": .string("汇总交付清单")]
            ),
            executor: MissionManifestExecutor()
        )
        registry.register(
            WorkflowNodeDefinition(
                kind: "mission_export", title: "完整交付", category: "自主研究", symbol: "shippingbox",
                inputs: [
                    .input("documents", "研究正文", .markdown, required: false, multiple: true),
                    .input("evidence", "证据矩阵", .markdown, required: false, multiple: true),
                    .input("files", "图表与结果", .fileRefs, required: false, multiple: true)
                ],
                outputs: [
                    .output("report", "交付说明", .markdown),
                    .output("files", "交付文件", .fileRefs),
                    .output("json", "manifest", .json)
                ],
                defaultParameters: ["title": .string("研究报告")]
            ),
            executor: MissionExportExecutor()
        )
    }
}

// MARK: - 代码执行

@MainActor
private struct MissionCodeExecutor: WorkflowNodeExecutor {
    func execute(node: WorkflowNode, context: WorkflowExecutionContext) async throws -> [String: WorkflowValue] {
        guard let directory = context.missionDirectory else {
            throw WorkflowExecutionError.invalidParameter("缺少 Mission 任务目录")
        }
        guard context.missionCodeExecutionAllowed else {
            throw MissionError.unauthorized("本次任务未授权执行生成代码；请在创建任务时开启“执行代码”")
        }
        let allowNetwork = context.missionNetworkForCode
        let instruction = node.parameters["instruction"]?.stringValue ?? ""
        let upstream = ResearchNodeInputs.all(context.inputs).values
            .compactMap { $0.payload.textContent }
            .joined(separator: "\n\n")
        let client = try await context.missionClientProvider?(node) ?? { throw WorkflowExecutionError.noModel }()
        let system = """
        你是跨学科研究代码执行器。只输出一个 Python 代码块，不要解释。
        代码将在无网络、仅可写当前 Mission 目录的沙箱中运行。
        输入资料与上游结论如下，不得假设不存在的文件或数据：
        \(upstream.prefix(12_000))

        要求：
        1. 从 data/ 或 input/ 读取真实数据；若没有数据，不要伪造分析。
        2. 图表写入 figures/（PNG，dpi>=150），指标写入 results.json。
        3. 使用常见库（标准库、pandas、numpy、matplotlib）；不要联网、不要读取环境密钥。
        4. print 关键结果。
        """
        let turn = try await client.streamTurn(systemPrompt: system, messages: [
            ModelWireMessage(role: "user", content: instruction)
        ], tools: [], onText: { _ in })
        let code = extractPython(turn.text)
        guard !code.isEmpty else { throw MissionError.executionFailed("模型未生成可执行 Python") }

        var lastStderr = ""
        var currentCode = code
        var result: MissionCodeResult?
        for attempt in 0..<3 {
            try Task.checkCancellation()
            let request = MissionCodeRequest(
                missionDirectory: directory, taskID: node.id,
                code: currentCode,
                suggestedName: "task-\(node.id.uuidString.prefix(8))\(attempt == 0 ? "" : "-fix\(attempt)").py",
                timeout: 180, allowNetwork: allowNetwork
            )
            let run = try await MissionCodeRunner.run(request)
            result = run
            context.log(node.id, "代码执行第 \(attempt + 1) 次：exit \(run.exitCode)，产物 \(run.producedRelativePaths.count) 个")
            if run.succeeded { break }
            lastStderr = String(run.stderr.suffix(4_000))
            if attempt < 2 {
                let repair = try await client.streamTurn(systemPrompt: """
                你是 Python 研究代码修复器。只输出修正后的完整 Python 代码块，不要解释。
                保持输出文件路径不变；不得虚构数据，不得读取环境密钥或访问未授权网络。
                """, messages: [ModelWireMessage(role: "user", content: """
                任务：\(instruction)

                上次代码：
                ```python
                \(currentCode.prefix(18_000))
                ```

                stderr：
                \(lastStderr)
                """)], tools: [], onText: { _ in })
                let repaired = extractPython(repair.text)
                if !repaired.isEmpty {
                    currentCode = repaired
                }
            }
        }
        guard let final = result else { throw MissionError.executionFailed("代码未运行") }
        if !final.succeeded {
            throw MissionError.executionFailed("代码连续失败，已保留现场。最后错误：\(lastStderr.suffix(800))")
        }
        let files = final.producedRelativePaths.map { path in
            let url = directory.appendingPathComponent(path)
            return WorkflowFileRef(
                relativePath: path, fileName: url.lastPathComponent,
                byteCount: (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            )
        }
        let report = "代码执行成功（exit \(final.exitCode)）。\n\n输出：\n\(final.stdout.prefix(6_000))"
        return [
            "report": WorkflowValue(payload: .markdown(report)),
            "json": WorkflowValue(payload: .json(final.environment["PYTHON_VERSION"] ?? "{}")),
            "files": WorkflowValue(payload: .fileRefs(files))
        ]
    }

    private func extractPython(_ text: String) -> String {
        if let start = text.range(of: "```python"),
           let end = text.range(of: "```", range: start.upperBound..<text.endIndex) {
            return String(text[start.upperBound..<end.lowerBound])
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if text.contains("```") {
            let parts = text.components(separatedBy: "```")
            if parts.count >= 3 {
                var code = parts[1]
                if code.hasPrefix("py\n") { code.removeFirst(3) }
                return code.trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

enum MissionCodeDataArchiver {
    static func archive(directory: URL) throws -> WorkflowFileRef {
        let fileManager = FileManager.default
        let codeDirectory = directory.appendingPathComponent("code", isDirectory: true)
        try fileManager.createDirectory(at: codeDirectory, withIntermediateDirectories: true)
        let destination = codeDirectory.appendingPathComponent("code-and-results.zip")
        try? fileManager.removeItem(at: destination)

        // 只打包真实存在的目录；没有 data/models/logs 不应让整个交付失败。
        var inputs = ["code", "data", "figures", "models", "logs"].filter { relative in
            var isDirectory: ObjCBool = false
            return fileManager.fileExists(
                atPath: directory.appendingPathComponent(relative).path,
                isDirectory: &isDirectory
            ) && isDirectory.boolValue
        }
        for rootFile in ["evidence.json", "manifest.json", "timeline.jsonl"] where fileManager.fileExists(atPath: directory.appendingPathComponent(rootFile).path) {
            inputs.append(rootFile)
        }
        guard !inputs.isEmpty else {
            throw MissionError.exportFailed("没有可归档的代码或结果")
        }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
        process.currentDirectoryURL = directory
        process.arguments = ["-q", "-r", destination.path] + inputs + ["-x", "code/code-and-results.zip"]
        do {
            try process.run()
        } catch {
            throw MissionError.exportFailed("无法启动归档工具：\(error.localizedDescription)")
        }
        process.waitUntilExit()
        guard process.terminationStatus == 0,
              fileManager.fileExists(atPath: destination.path) else {
            throw MissionError.exportFailed("代码与结果归档失败（zip 退出码 \(process.terminationStatus)）")
        }
        let size = try destination.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        return WorkflowFileRef(relativePath: "code/code-and-results.zip", fileName: destination.lastPathComponent, byteCount: size)
    }
}

// MARK: - 证据综合

@MainActor
private struct MissionEvidenceExecutor: WorkflowNodeExecutor {
    func execute(node: WorkflowNode, context: WorkflowExecutionContext) async throws -> [String: WorkflowValue] {
        let upstream = ResearchNodeInputs.all(context.inputs).values
            .compactMap { $0.payload.textContent }
            .joined(separator: "\n\n")
        let instruction = node.parameters["instruction"]?.stringValue ?? "基于上游检索结果生成证据矩阵"
        let client = try await context.missionClientProvider?(node) ?? { throw WorkflowExecutionError.noModel }()
        let system = """
        你是证据核验器。只输出 JSON：
        {"items":[{"claim":"...","sourceIDs":["DOI 或来源ID"],"stance":"support|against|neutral","detail":"..."}]}
        sourceIDs 只能使用上游资料中真实出现的 DOI/标题；至少两个独立来源才可有多个 sourceIDs。
        没有来源的主张不要编造 ID。无法判断时 stance=neutral，并在 detail 写明待核实。
        """
        let turn = try await client.streamTurn(systemPrompt: system, messages: [
            ModelWireMessage(role: "user", content: "\(instruction)\n\n上游资料：\n\(upstream.prefix(30_000))")
        ], tools: [], onText: { _ in })

        let sources = extractSources(from: upstream)
        let matrix = EvidenceMatrixBuilder.parse(turn.text, fallbackSources: sources)
        if let directory = context.missionDirectory {
            let data = try JSONEncoder.labCrewISO8601.encode(matrix)
            try data.write(to: directory.appendingPathComponent("evidence.json"), options: .atomic)
        }
        let markdown = matrix.markdown()
        var files: [WorkflowFileRef] = []
        if let directory = context.missionDirectory {
            let url = directory.appendingPathComponent("evidence.json")
            let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            files.append(WorkflowFileRef(relativePath: "evidence.json", fileName: "evidence.json", byteCount: size))
        }
        return [
            "report": WorkflowValue(payload: .markdown(markdown)),
            "json": WorkflowValue(payload: .json(String(data: try JSONEncoder().encode(matrix), encoding: .utf8) ?? "{}")),
            "files": WorkflowValue(payload: .fileRefs(files))
        ]
    }

    private func extractSources(from text: String) -> [EvidenceSource] {
        // 上游题录中的 DOI 是最可靠的可追溯 ID；标题作为无 DOI 时的来源。
        let doiPattern = #"10\.[0-9]{4,9}/[-._;()/:A-Za-z0-9]+"#
        let regex = try? NSRegularExpression(pattern: doiPattern)
        let range = NSRange(text.startIndex..., in: text)
        let matches = regex?.matches(in: text, range: range) ?? []
        var seen = Set<String>()
        var sources: [EvidenceSource] = []
        for match in matches.prefix(40) {
            guard let r = Range(match.range, in: text) else { continue }
            let doi = String(text[r]).trimmingCharacters(in: CharacterSet(charactersIn: ".,;)"))
            if seen.insert(doi.lowercased()).inserted {
                sources.append(EvidenceSource(id: doi.lowercased(), title: doi, doi: doi, url: "https://doi.org/\(doi)", locator: nil, kind: "crossref"))
            }
        }
        return sources
    }
}

// MARK: - 代码与结果归档

@MainActor
private struct MissionArchiveExecutor: WorkflowNodeExecutor {
    func execute(node: WorkflowNode, context: WorkflowExecutionContext) async throws -> [String: WorkflowValue] {
        guard let directory = context.missionDirectory else {
            throw WorkflowExecutionError.invalidParameter("缺少 Mission 任务目录")
        }
        let archive = try MissionCodeDataArchiver.archive(directory: directory)
        return [
            "report": WorkflowValue(payload: .markdown("代码、数据、图表与证据已归档：\(archive.relativePath)")),
            "files": WorkflowValue(payload: .fileRefs([archive]))
        ]
    }
}

// MARK: - 交付清单汇总

@MainActor
private struct MissionManifestExecutor: WorkflowNodeExecutor {
    func execute(node: WorkflowNode, context: WorkflowExecutionContext) async throws -> [String: WorkflowValue] {
        guard let directory = context.missionDirectory else {
            throw WorkflowExecutionError.invalidParameter("缺少 Mission 任务目录")
        }
        let fileValues = context.inputs.values.flatMap { $0.values }
        let refs = fileValues.compactMap { value -> [WorkflowFileRef]? in
            if case .fileRefs(let refs) = value.payload { return refs }
            return nil
        }.flatMap { $0 }
        let uniqueRefs = Dictionary(grouping: refs, by: \.relativePath).compactMap { _, values in values.first }
            .sorted { $0.relativePath < $1.relativePath }
        let results = uniqueRefs.map { ref in
            MissionExportResult(relativePath: ref.relativePath, kind: URL(fileURLWithPath: ref.fileName).pathExtension, detail: ref.fileName)
        }
        let manifest = try MissionManifestWriter.write(
            directory: directory, missionID: nil, taskID: node.id, exportResults: results
        )
        let lines = uniqueRefs.map { "- \($0.relativePath)" }.joined(separator: "\n")
        return [
            "report": WorkflowValue(payload: .markdown("交付文件 \(uniqueRefs.count) 个：\n\(lines)")),
            "files": WorkflowValue(payload: .fileRefs([])),
            "json": WorkflowValue(payload: .json(manifest))
        ]
    }
}

// MARK: - 完整交付

@MainActor
private struct MissionExportExecutor: WorkflowNodeExecutor {
    func execute(node: WorkflowNode, context: WorkflowExecutionContext) async throws -> [String: WorkflowValue] {
        guard let directory = context.missionDirectory else {
            throw WorkflowExecutionError.invalidParameter("缺少 Mission 任务目录")
        }
        let inputs = context.inputs
        let documents = inputs.values.flatMap { $0.values }.compactMap { $0.payload.textContent }.joined(separator: "\n\n")
        let evidence = documents
        let title = node.parameters["title"]?.stringValue ?? "研究报告"
        let content = MissionExportContent(
            title: title,
            abstract: "",
            markdownBody: documents,
            evidenceMarkdown: evidence,
            referencesMarkdown: "",
            figureRelativePaths: collectFigures(directory: directory),
            keyMetrics: []
        )
        let selected = Set((node.parameters["deliverables"]?.stringArrayValue ?? []).compactMap(MissionDeliverable.init(rawValue:)))
        let formats: Set<String>?
        if let exportKinds = node.parameters["export_kinds"]?.stringArrayValue {
            formats = Set(exportKinds)
        } else {
            formats = selected.isEmpty ? nil : MissionDeliverableSelection(items: selected).exportKinds
        }
        let results = try await MissionExporter.exportAll(content, missionDirectory: directory, formats: formats)
        let manifest = try MissionManifestWriter.write(directory: directory, missionID: nil, taskID: node.id, exportResults: results)
        let refs = results.filter { !$0.relativePath.isEmpty }.map { result in
            let url = directory.appendingPathComponent(result.relativePath)
            return WorkflowFileRef(
                relativePath: result.relativePath, fileName: url.lastPathComponent,
                byteCount: (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            )
        }
        let summary = results.map { "\($0.kind): \($0.relativePath.isEmpty ? $0.detail : $0.relativePath)" }
            .joined(separator: "\n")
        return [
            "report": WorkflowValue(payload: .markdown("交付完成：\n\(summary)")),
            "files": WorkflowValue(payload: .fileRefs(refs)),
            "json": WorkflowValue(payload: .json(manifest))
        ]
    }

    private func collectFigures(directory: URL) -> [String] {
        let figures = directory.appendingPathComponent("figures", isDirectory: true)
        let names = (try? FileManager.default.contentsOfDirectory(atPath: figures.path)) ?? []
        return names.filter { $0.hasSuffix(".png") || $0.hasSuffix(".svg") || $0.hasSuffix(".jpg") }
            .sorted().prefix(20).map { "figures/\($0)" }
    }
}

enum MissionManifestWriter {
    static func write(directory: URL, missionID: UUID?, taskID: UUID, exportResults: [MissionExportResult]) throws -> String {
        let fileManager = FileManager.default
        var entries: [[String: Any]] = []
        let enumerator = fileManager.enumerator(at: directory, includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey])
        while let url = enumerator?.nextObject() as? URL {
            guard !url.hasDirectoryPath else { continue }
            let relative = url.path.replacingOccurrences(of: directory.path + "/", with: "")
            if relative == "manifest.json" || relative.hasPrefix("logs/") { continue }
            let data = try Data(contentsOf: url)
            entries.append([
                "path": relative,
                "size": data.count,
                "sha256": SHA256Hex.hash(data)
            ])
        }
        let manifest: [String: Any] = [
            "schema": "aetheris.mission.v1",
            "missionID": missionID?.uuidString ?? NSNull(),
            "generatedAt": ISO8601DateFormatter().string(from: Date()),
            "taskID": taskID.uuidString,
            "files": entries.sorted { ($0["path"] as? String ?? "") < ($1["path"] as? String ?? "") },
            "exports": exportResults.map { ["kind": $0.kind, "path": $0.relativePath, "detail": $0.detail] }
        ]
        let data = try JSONSerialization.data(withJSONObject: manifest, options: [.prettyPrinted, .sortedKeys])
        try data.write(to: directory.appendingPathComponent("manifest.json"), options: .atomic)
        return String(data: data, encoding: .utf8) ?? "{}"
    }
}

enum SHA256Hex {
    static func hash(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}
