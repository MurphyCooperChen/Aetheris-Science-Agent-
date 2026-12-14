import Foundation

struct WorkflowNodeCategoryGroup: Identifiable {
    let id: String
    let title: String
    let definitions: [WorkflowNodeDefinition]
}

struct WorkflowNodeDefinition {
    var kind: String
    var title: String
    var category: String
    var symbol: String
    var inputs: [WorkflowPort]
    var outputs: [WorkflowPort]
    var defaultParameters: [String: WorkflowParameterValue]
    var isAvailable: Bool
    var availabilityNote: String?

    init(
        kind: String,
        title: String,
        category: String,
        symbol: String,
        inputs: [WorkflowPort] = [],
        outputs: [WorkflowPort] = [],
        defaultParameters: [String: WorkflowParameterValue] = [:],
        isAvailable: Bool = true,
        availabilityNote: String? = nil
    ) {
        self.kind = kind
        self.title = title
        self.category = category
        self.symbol = symbol
        self.inputs = inputs
        self.outputs = outputs
        self.defaultParameters = defaultParameters
        self.isAvailable = isAvailable
        self.availabilityNote = availabilityNote
    }

    func makeNode(x: Double, y: Double, title: String? = nil) -> WorkflowNode {
        var parameters = defaultParameters
        parameters[WorkflowNodePolicy.timeoutSeconds] = .int(WorkflowNodePolicy.defaultTimeout)
        parameters[WorkflowNodePolicy.retryCount] = .int(WorkflowNodePolicy.defaultRetryCount)
        parameters[WorkflowNodePolicy.failurePolicy] = .string(WorkflowNodePolicy.failureContinue)
        return WorkflowNode(
            kind: kind,
            title: title ?? self.title,
            x: x,
            y: y,
            parameters: parameters,
            inputs: inputs,
            outputs: outputs
        )
    }
}

@MainActor
final class WorkflowNodeRegistry {
    static let shared = WorkflowNodeRegistry()

    private(set) var definitions: [WorkflowNodeDefinition] = []
    private var executors: [String: any WorkflowNodeExecutor] = [:]

    init() {
        registerCoreDefinitions()
    }

    func register(_ definition: WorkflowNodeDefinition, executor: (any WorkflowNodeExecutor)? = nil) {
        if let index = definitions.firstIndex(where: { $0.kind == definition.kind }) {
            definitions[index] = definition
        } else {
            definitions.append(definition)
        }
        if let executor {
            executors[definition.kind] = executor
        }
    }

    func definition(for kind: String) -> WorkflowNodeDefinition? {
        definitions.first { $0.kind == kind }
    }

    func executor(for kind: String) -> (any WorkflowNodeExecutor)? {
        executors[kind]
    }

    private func registerCoreDefinitions() {
        register(WorkflowNodeDefinition(
            kind: "project_input", title: "项目输入", category: "输入", symbol: "folder",
            outputs: [
                .output("papers", "论文", .paperRefs),
                .output("datasets", "数据集", .datasetRefs),
                .output("project", "项目信息", .json)
            ]
        ))
        register(WorkflowNodeDefinition(
            kind: "text_input", title: "文本输入", category: "输入", symbol: "text.alignleft",
            outputs: [
                .output("text", "文本", .markdown)
            ],
            defaultParameters: ["text": .string("")]
        ))
        register(WorkflowNodeDefinition(
            kind: "read_papers", title: "读取 PDF", category: "科研读取", symbol: "doc.richtext",
            inputs: [.input("papers", "论文集合", .paperRefs)],
            outputs: [
                .output("text", "论文文本", .text),
                .output("citations", "页码引用", .citations)
            ],
            defaultParameters: ["max_pages": .int(8)]
        ))
        register(WorkflowNodeDefinition(
            kind: "read_dataset", title: "检查数据集", category: "科研读取", symbol: "tablecells",
            inputs: [.input("dataset", "数据集", .datasetRefs)],
            outputs: [
                .output("table", "数据摘要", .table),
                .output("quality", "质量报告", .markdown)
            ]
        ))
        register(WorkflowNodeDefinition(
            kind: "agent_analysis", title: "Agent 分析", category: "智能", symbol: "sparkles",
            inputs: [
                .input("paper_refs", "论文集合", .paperRefs, required: false, multiple: true),
                .input("citations", "页码引用", .citations, required: false, multiple: true),
                .input("dataset_refs", "数据集", .datasetRefs, required: false, multiple: true),
                .input("tables", "数据表格", .table, required: false, multiple: true),
                .input("documents", "文档与文本", .markdown, required: false, multiple: true),
                .input("instruction", "任务说明", .text, required: false)
            ],
            outputs: [
                .output("report", "分析报告", .markdown),
                .output("citations", "引用", .citations)
            ],
            defaultParameters: [
                "instruction": .string("比较方法、数据与局限；保留真实页码引用。"),
                "model_profile_id": .string("")
            ]
        ))
        register(WorkflowNodeDefinition(
            kind: "checkpoint", title: "人工检查点", category: "控制", symbol: "hand.raised",
            inputs: [
                .input("context", "上游资料", .any, required: false, multiple: true),
                .input("when", "仅当上游执行", .control, required: false)
            ],
            outputs: [
                .output("guidance", "指导文本", .markdown),
                .output("materials", "资料引用", .json),
                .output("continue", "继续", .control)
            ],
            defaultParameters: [
                "prompt": .string("请核对上游结果，补充必要资料或填写下一步指导。"),
                "allowed_materials": .stringArray(WorkflowCheckpointMaterialKind.allCases.map(\.rawValue))
            ]
        ))
        register(WorkflowNodeDefinition(
            kind: "condition", title: "条件分支", category: "控制", symbol: "arrow.triangle.branch",
            inputs: [
                .input("value", "判断值", .any),
                .input("when", "仅当上游执行", .control, required: false)
            ],
            outputs: [
                .output("true", "满足条件", .control),
                .output("false", "不满足", .control),
                .output("branch", "分支标识", .text)
            ],
            defaultParameters: [
                "operator": .string("notEmpty"),
                "expected": .string("")
            ]
        ))
        register(WorkflowNodeDefinition(
            kind: "report_output", title: "报告产物", category: "输出", symbol: "doc.text",
            inputs: [
                .input("report", "报告", .markdown),
                .input("citations", "引用", .citations, required: false, multiple: true),
                .input("tables", "表格", .table, required: false, multiple: true),
                .input("attachments", "附件", .fileRefs, required: false, multiple: true),
                .input("when", "仅当上游执行", .control, required: false)
            ],
            outputs: [
                .output("file", "交付文件", .fileRefs),
                .output("manifest", "交付清单", .json)
            ],
            defaultParameters: [
                "title": .string("研究报告"),
                "delivery_type": .string(WorkflowDeliveryType.researchReport.rawValue),
                "requirements": .string("")
            ]
        ))
        register(WorkflowNodeDefinition(
            kind: "note_approval", title: "写入研究笔记", category: "输出", symbol: "checkmark.shield",
            inputs: [.input("note", "笔记草稿", .markdown), .input("when", "仅当上游执行", .control, required: false)],
            outputs: [.output("artifact", "已保存产物", .json)],
            defaultParameters: ["title": .string("工作流研究笔记")]
        ))

        register(WorkflowNodeDefinition(
            kind: "dataset_analysis", title: "统计数据集", category: "计算", symbol: "chart.histogram",
            inputs: [.input("dataset", "数据集", .datasetRefs, required: false)],
            outputs: [
                .output("report", "统计报告", .markdown),
                .output("table", "关键指标", .table),
                .output("json", "完整结果", .json),
                .output("files", "结果文件", .fileRefs),
            ],
            defaultParameters: ["dataset_id": .string("")]
        ))
        register(WorkflowNodeDefinition(
            kind: "chemistry_descriptors", title: "分子描述符", category: "化学", symbol: "hexagon",
            inputs: [.input("smiles", "SMILES 文本", .text, required: false)],
            outputs: [
                .output("report", "描述符报告", .markdown),
                .output("json", "描述符 JSON", .json),
                .output("files", "结果文件", .fileRefs),
            ],
            defaultParameters: ["smiles": .string("CCO")]
        ))

        register(WorkflowNodeDefinition(
            kind: "literature_search", title: "Crossref 检索", category: "检索", symbol: "globe",
            inputs: [
                .input("query", "查询词", .text, required: false),
                .input("documents", "上游研究问题", .markdown, required: false, multiple: true)
            ],
            outputs: [
                .output("papers", "文献题录", .json),
                .output("report", "题录列表", .markdown),
                .output("files", "检索结果", .fileRefs),
            ],
            defaultParameters: ["query": .string(""), "max_results": .int(8)]
        ))

        let upcoming: [(String, String, String, String, WorkflowValueKind)] = [
            ("python", "自定义 Python", "计算", "terminal", .fileRefs),
            ("chemistry", "高级化学工具", "化学", "hexagon", .json),
            ("search", "高级联网检索", "检索", "globe", .paperRefs),
            ("database", "PubChem 数据库", "检索", "database", .json)
        ]
        for item in upcoming {
            register(WorkflowNodeDefinition(
                kind: item.0,
                title: item.1,
                category: item.2,
                symbol: item.3,
                outputs: [.output("result", "结果", item.4)],
                isAvailable: false,
                availabilityNote: "第二阶段：独立执行环境、依赖安装和权限确认完成后开放。"
            ))
        }
    }
}
