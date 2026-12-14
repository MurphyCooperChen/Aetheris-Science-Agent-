import Foundation

struct PaperNodeDefinition: Equatable, Identifiable {
    let id: String
    let stage: PaperStage
    let title: String
    let inputSummary: String
    let outputSummary: String
    let agentCapabilities: String
    let humanResponsibility: String
    let exitChecks: [String]
    let defaultGate: PaperGateID?
    let researchTypes: Set<PaperResearchType>
    let baseRelevance: PaperNodeRelevance
    let suggestedArtifacts: [ArtifactRole]

    init(
        id: String,
        stage: PaperStage,
        title: String,
        inputSummary: String,
        outputSummary: String,
        agentCapabilities: String,
        humanResponsibility: String,
        exitChecks: [String],
        defaultGate: PaperGateID? = nil,
        researchTypes: Set<PaperResearchType> = Set(PaperResearchType.allCases),
        baseRelevance: PaperNodeRelevance = .included,
        suggestedArtifacts: [ArtifactRole] = []
    ) {
        self.id = id
        self.stage = stage
        self.title = title
        self.inputSummary = inputSummary
        self.outputSummary = outputSummary
        self.agentCapabilities = agentCapabilities
        self.humanResponsibility = humanResponsibility
        self.exitChecks = exitChecks
        self.defaultGate = defaultGate
        self.researchTypes = researchTypes
        self.baseRelevance = baseRelevance
        self.suggestedArtifacts = suggestedArtifacts
    }
}

enum PaperNodeCatalog {
    static let all: [PaperNodeDefinition] = [
        PaperNodeDefinition(
            id: "N01",
            stage: .conception,
            title: "初步灵感/问题捕捉",
            inputSummary: "阅读、反常现象、产业痛点、会议报告与前沿综述。",
            outputSummary: "一句话猜想、来源线索清单和初步重复风险线索。",
            agentCapabilities: "聚合摘要与热点、聚类研究局限、初查重复方向，并保留原始来源线索。",
            humanResponsibility: "判断科学价值与课题组可达性，确认问题值得投入且能够开展。",
            exitChecks: [
                "猜想具体、可检验，明确研究对象、关系或边界。",
                "关键灵感与问题线索可追溯到阅读、观察、产业实践或会议来源。",
                "已记录初步重复风险和下一阶段需要核实的未知项。"
            ],
            suggestedArtifacts: [.other]
        ),
        PaperNodeDefinition(
            id: "N02",
            stage: .conception,
            title: "系统性文献调研",
            inputSummary: "关键词、候选问题、数据库范围、检索时间范围与纳入排除设想。",
            outputSummary: "文献图谱、研究缺口表、里程碑、重复方向清单，以及可复现的检索式与筛选记录。",
            agentCapabilities: "执行或辅助检索与导入、去重、元数据补全，抽取假设、方法和局限并形成综述初稿。",
            humanResponsibility: "识别“表面 gap”与真缺口，核对重要文献、关键结论和检索覆盖范围。",
            exitChecks: [
                "数据库、检索式、日期与筛选过程有记录，检索可复现。",
                "每个研究缺口均有文献证据，并区分已证实结论与待验证判断。",
                "关键文献和重要综述已经人工抽检，遗漏与语言偏差有说明。"
            ],
            suggestedArtifacts: [.bibliography, .other]
        ),
        PaperNodeDefinition(
            id: "N03",
            stage: .conception,
            title: "假说与创新点定位",
            inputSummary: "经核验的缺口表、初步猜想和重要文献对照。",
            outputSummary: "不超过三条创新点、对标表，以及机制、方法、范式或表征等创新类型定位。",
            agentCapabilities: "比较创新强度、适用范围和期刊匹配度，检查创新点与现有文献的重叠。",
            humanResponsibility: "敲定创新定位，区分增量改进与颠覆性贡献，并确认其科学意义。",
            exitChecks: [
                "每条创新点都有对应文献缺口或初步证据。",
                "每条创新点均可验证，并与后续结果计划和验证节点对应。",
                "已明确与最接近已有工作的差异，不把单纯首次应用夸大为范式创新。"
            ],
            suggestedArtifacts: [.other]
        ),
        PaperNodeDefinition(
            id: "N04",
            stage: .conception,
            title: "预可行性与期刊初选",
            inputSummary: "创新点、研究类型、设备与数据条件、周期和经费等资源约束。",
            outputSummary: "候选期刊清单、可行性风险清单，以及资源与周期缺口。",
            agentCapabilities: "抓取并整理期刊范围和作者指南，辅助匹配读者、文章类型与研究主题，列出风险。",
            humanResponsibility: "确认设备、样本、数据、周期、经费和团队可达性，并对科学缺口、创新定位与资源可行作最终判断。",
            exitChecks: [
                "G1：科学缺口、创新定位和资源可行性均有证据及人工批准。",
                "候选期刊的范围、文章类型与来源可核验，未核实的指标不写成精确事实。",
                "主要资源缺口、备选方案和继续或暂停建议已记录。"
            ],
            defaultGate: .g1,
            suggestedArtifacts: [.preflight, .other]
        ),
        PaperNodeDefinition(
            id: "N05",
            stage: .design,
            title: "研究方案设计",
            inputSummary: "已确认的假说、创新点、文献依据和可用研究资源。",
            outputSummary: "技术路线、变量表、对照、表征或测试方案、重复与统计方案，以及版本化研究方案。",
            agentCapabilities: "生成方案草案，检查缺失对照、重复不足、随机化、样本量、统计与可复现性风险。",
            humanResponsibility: "审定科学性、实验安全、设备可达性和统计方法，确认方案能够真正检验假说。",
            exitChecks: [
                "对照、主要终点、关键变量和判定标准明确。",
                "重复、样本量、数据采集、统计分析和偏离处理方案完整。",
                "安全、伦理、设备与数据访问要求已确认，方案版本经人工冻结。"
            ],
            suggestedArtifacts: [.studyPlan]
        ),
        PaperNodeDefinition(
            id: "N06",
            stage: .design,
            title: "预实验/小规模预计算",
            inputSummary: "冻结或候选研究方案、初步实验或试算结果、运行记录。",
            outputSummary: "趋势数据、瓶颈与干扰记录，以及是否支持假说的人工判读和继续、修改或停止建议。",
            agentCapabilities: "整理数据、生成初图、标记异常与运行瓶颈，辅助比较不同参数或试点结果。",
            humanResponsibility: "亲自操作或核验关键过程，判断趋势是否可信，并决定继续、修改方案、修改假说或换方向。",
            exitChecks: [
                "预结果、原始记录和主要干扰因素可追溯，不伪造支持性趋势。",
                "已区分技术故障、随机波动与可能的科学信号。",
                "G2：继续、修改方案、改假说或换方向必须由人工决定；optional 也不得跳过该 gate。"
            ],
            defaultGate: .g2,
            suggestedArtifacts: [.preflight, .figure]
        ),
        PaperNodeDefinition(
            id: "N07",
            stage: .design,
            title: "风险预案设计",
            inputSummary: "预实验或预计算结果、已知失败模式、设备与资源限制。",
            outputSummary: "备选方法、补充验证清单、风险触发条件、负责人和应对路径。",
            agentCapabilities: "结合文献与方案生成备选路线，归纳失败模式并提示补充验证需求。",
            humanResponsibility: "评估备选方法的可行性、成本和科学代价，指定负责人并确认触发条件合理。",
            exitChecks: [
                "主要技术、数据、安全、进度与资源风险均有负责人和应对路径。",
                "每项重大风险都有可观察的触发条件和备选方案。",
                "补充验证清单与研究方案、预算和时间计划一致。"
            ],
            suggestedArtifacts: [.studyPlan, .other]
        ),
        PaperNodeDefinition(
            id: "N08",
            stage: .execution,
            title: "正式实验/模拟/推导采集",
            inputSummary: "冻结方案、经确认的参数或样本、采集计划与环境记录要求。",
            outputSummary: "原始数据、运行日志、仪器参数、原始图像或推导记录，以及完整采集元数据。",
            agentCapabilities: "辅助归档、命名、版本管理、哈希与完整性检查，发现缺文件或元数据异常。",
            humanResponsibility: "完成或监督核心操作，保证数据与推导记录真实，确认采集过程符合方案、安全和伦理要求。",
            exitChecks: [
                "原始数据与采集记录只读留存，后续处理不得覆盖原件。",
                "采集时间、来源、设备或代码版本、参数和操作者可追溯。",
                "数据完整性与样本数量已核对，任何方案偏离均有记录。"
            ],
            suggestedArtifacts: [.rawData]
        ),
        PaperNodeDefinition(
            id: "N09",
            stage: .execution,
            title: "清洗、质控、异常判定",
            inputSummary: "原始数据、预先定义的清洗规则、质控标准和异常候选。",
            outputSummary: "干净数据、可重放的清洗脚本、异常说明、排除记录和质控报告。",
            agentCapabilities: "执行质控、重复校验、格式统一和离群候选标记，记录每一步转换及影响范围。",
            humanResponsibility: "判断异常是误差、污染还是新现象，批准或拒绝排除，并对数据处理决策负责。",
            exitChecks: [
                "每处修改均可通过脚本或操作记录重放，原始值可追溯。",
                "禁止无说明删除异常值，所有排除均有人工批准和理由。",
                "样本流、缺失值、重复项和质控结果与方案一致，偏离有说明。"
            ],
            suggestedArtifacts: [.cleanData]
        ),
        PaperNodeDefinition(
            id: "N10",
            stage: .execution,
            title: "统计、建模、定量提取",
            inputSummary: "干净数据、冻结的统计或分析方案、模型与代码版本。",
            outputSummary: "统计结果、置信区间、效应量、拟合参数、模型、分析代码和可复现报告。",
            agentCapabilities: "执行计算、建模与绘图脚本，生成可复现报告并检查常见统计报告缺项。",
            humanResponsibility: "选择并审定统计方法，避免 p-hacking、选择性报告和对模型结果的过度解释。",
            exitChecks: [
                "方法、多重比较、样本量和终点分析与方案一致，偏离已解释。",
                "效应量、不确定性、样本数和适用条件报告完整。",
                "代码、环境或参数可复现关键结果，失败与不显著结果均如实保留。"
            ],
            suggestedArtifacts: [.analysis]
        ),
        PaperNodeDefinition(
            id: "N11",
            stage: .execution,
            title: "科研图表与表格",
            inputSummary: "结果数据、统计报告、目标期刊图版要求和主张—证据对应关系。",
            outputSummary: "矢量图、正式表格、补充图、流程图和可重放的绘图脚本。",
            agentCapabilities: "生成图表初稿，检查配色、图例、坐标轴、误差棒、单位、样本数和显著性标注。",
            humanResponsibility: "审定科学叙事与视觉表达，确认图表没有误导性缩放、选择性展示或含义改变。",
            exitChecks: [
                "每个数字和面板均可回溯到干净数据、分析结果或明确文献来源。",
                "误差定义、样本数、单位、统计方法和显著性信息完整。",
                "G3：结果与图表足以支撑当前创新主张；不足时补实验、补计算或修改叙事。"
            ],
            defaultGate: .g3,
            suggestedArtifacts: [.figure, .analysis]
        ),
        PaperNodeDefinition(
            id: "N12",
            stage: .storyline,
            title: "Storyline",
            inputSummary: "创新点、全套结果与图表、关键文献和已知研究局限。",
            outputSummary: "“问题→局限→思路→证据→机制→意义/局限”的主线及主要主张—证据映射。",
            agentCapabilities: "对比范文结构、检查逻辑断层、识别超出证据的主张并提供叙事备选。",
            humanResponsibility: "敲定叙事主线、主张边界和结果的科学解释，决定是否需要补证据。",
            exitChecks: [
                "每个主要结论都有结果、图表或文献证据支撑。",
                "创新点、研究问题、结果和讨论之间逻辑连续，没有结论先行。",
                "局限、替代解释和不支持假说的结果在主线中有位置。"
            ],
            suggestedArtifacts: [.storyline]
        ),
        PaperNodeDefinition(
            id: "N13",
            stage: .storyline,
            title: "分章节提纲",
            inputSummary: "已确认的 Storyline、图表清单、证据矩阵和目标期刊结构。",
            outputSummary: "Title、Abstract、Intro、Results、Discussion、Method、Conclusion 与 SI 的段落职责和顺序。",
            agentCapabilities: "生成提纲并检查论证缺项、段落重复、图表未引用和主张缺少对应章节。",
            humanResponsibility: "确认论证顺序、各章详略和核心信息布局，保证提纲服务于科学论证而非模板填充。",
            exitChecks: [
                "章节与图表、主张、证据和引文的映射完整。",
                "每个段落有明确职责，关键结果与局限均安排在合适位置。",
                "Methods、Results、Discussion 与 SI 的内容边界清楚。"
            ],
            suggestedArtifacts: [.storyline]
        ),
        PaperNodeDefinition(
            id: "N14",
            stage: .storyline,
            title: "分章节初稿",
            inputSummary: "章节提纲、结果数据、证据矩阵、文献库和统一术语表。",
            outputSummary: "各章节初稿、补充材料文字和术语一致的稿件版本；推荐按 Methods→Results→Discussion→Intro→Abstract→Title 推进。",
            agentCapabilities: "起草、润色、改写和统一术语，检查章节结构、前后一致性与缺少依据的句子。",
            humanResponsibility: "对科学内容、数据解释、机理表述和结论边界全权负责，逐段确认草稿可信。",
            exitChecks: [
                "不编造机理、数据、引文、样本或实验过程。",
                "每项结论的证据强度与措辞匹配，局限和不确定性明确。",
                "术语、符号、时态和图表引用一致，所有章节均对应已批准提纲。"
            ],
            suggestedArtifacts: [.manuscriptSection]
        ),
        PaperNodeDefinition(
            id: "N15",
            stage: .storyline,
            title: "参考文献整理与格式化",
            inputSummary: "正文引文、文献库、已核验题录和目标期刊引用格式。",
            outputSummary: "BibTeX 或题录库、正文—引文对应表、目标格式稿件及漏引和孤引报告。",
            agentCapabilities: "补全和核对元数据、去重、格式化，检查漏引、孤引、重复条目与正文编号一致性。",
            humanResponsibility: "核对经典与核心文献，确认每条引文真实、阅读范围足够且确实支持对应陈述。",
            exitChecks: [
                "每条引文真实存在，题录信息经可靠来源核验。",
                "每条引文支持其对应陈述，不把相反结论或未阅读文献作为支持。",
                "正文与文献表一一对应，格式符合目标期刊要求。"
            ],
            suggestedArtifacts: [.bibliography]
        ),
        PaperNodeDefinition(
            id: "N16",
            stage: .internalReview,
            title: "全文科学逻辑内审",
            inputSummary: "完整稿件、结果与图表、证据矩阵、引文和研究方案偏离记录。",
            outputSummary: "逻辑缺陷、过度推论、缺失论证和图表问题清单，以及责任人、回复与关闭状态。",
            agentCapabilities: "交叉比对结果、图表和讨论，定位超证据结论、前后矛盾和缺失对照，辅助整理意见。",
            humanResponsibility: "PI 与合作者复核科学逻辑，分派问题并确认回复、修改、关闭或延期理由。",
            exitChecks: [
                "内审问题已逐条分派、回复并关闭，或经人工批准延期且说明理由。",
                "重大过度推论、证据缺口和替代解释均已处理。",
                "G4 所需的内审关闭状态有记录，模型不能代替合作者批准。"
            ],
            suggestedArtifacts: [.internalReview]
        ),
        PaperNodeDefinition(
            id: "N17",
            stage: .internalReview,
            title: "补充实验/计算与 SI",
            inputSummary: "内审缺口清单、审稿或合作者问题、现有数据与可执行资源。",
            outputSummary: "补充数据、补充图表、方法或推导说明、SI 目录及对应稿件修改项。",
            agentCapabilities: "整理缺口与 SI 结构、辅助执行补充计算或资料核查，追踪新增结果和受影响章节。",
            humanResponsibility: "决定并完成必要的补充实验、计算、推导或检索，确认新增结果真实且足以回应问题。",
            exitChecks: [
                "每个重大缺口都有补充结果、合理解释或人工记录的延期处理。",
                "新结果按依赖回流 N08–N11，不绕过原始数据、质控和分析记录。",
                "相关稿件、图表、主张和回复版本被标记失效待复核，SI 与正文引用一致。"
            ],
            suggestedArtifacts: [.other, .figure]
        ),
        PaperNodeDefinition(
            id: "N18",
            stage: .internalReview,
            title: "语言与专业校对",
            inputSummary: "内容已审定的稿件、术语表、目标语言和上一版稿件。",
            outputSummary: "润色稿、改动对照和仍需作者确认的专业表达问题。",
            agentCapabilities: "检查语法、句式、术语、缩写和表达一致性，生成可审阅的语言修改建议。",
            humanResponsibility: "通读并确认润色未改变科学含义、数据、结论或主张强度，处理专业术语分歧。",
            exitChecks: [
                "与上一版存在清晰 diff，可逐项接受或拒绝语言修改。",
                "未借润色更改结论、数据、引文或科学限定条件。",
                "作者已确认专业术语、符号和核心表述。"
            ],
            suggestedArtifacts: [.manuscriptSection]
        ),
        PaperNodeDefinition(
            id: "N19",
            stage: .internalReview,
            title: "期刊格式合规",
            inputSummary: "当前稿件、图表、SI、参考文献、目标期刊指南版本与文章类型。",
            outputSummary: "合规报告、不符项、待人工确认项，以及指南来源、抓取或核验日期和版本。",
            agentCapabilities: "检查字数、图数、文件大小、参考文献、结构、声明和命名等可自动验证规则。",
            humanResponsibility: "修正无法自动验证的项目，确认声明、伦理、数据与作者信息符合实际情况。",
            exitChecks: [
                "规则来自可核验的期刊指南，记录 sourceURL、 retrievedAt 或人工核验日期及版本。",
                "未知、无法访问或不适用的规则显示未知或不适用理由，不显示为通过。",
                "所有阻断性格式不符项已修正，剩余风险由人工确认。"
            ],
            suggestedArtifacts: [.other]
        ),
        PaperNodeDefinition(
            id: "N20",
            stage: .internalReview,
            title: "作者排序、CRediT、投稿确认",
            inputSummary: "作者名单、实际贡献、利益冲突、伦理与数据声明、待投稿版本。",
            outputSummary: "作者排序与 CRediT 贡献表、利益冲突和同意投稿记录，以及签署状态。",
            agentCapabilities: "生成贡献表和提醒、整理确认记录模板，检查必填项是否缺失。",
            humanResponsibility: "作者排序、贡献认定、利益冲突和同意投稿必须由作者本人或用户明确登记并人工确认，不得代签。",
            exitChecks: [
                "G4：内审已关闭，作者、合规、伦理和数据声明均完成人工确认。",
                "作者排序、CRediT 贡献和利益冲突有可追溯确认记录。",
                "所有作者同意投稿的是指定稿件版本，模型成功或草稿生成不等于作者同意。"
            ],
            defaultGate: .g4,
            suggestedArtifacts: [.other]
        ),
        PaperNodeDefinition(
            id: "N21",
            stage: .internalReview,
            title: "预注册/数据与代码归档",
            inputSummary: "研究方案、数据访问要求、代码与分析环境、伦理和知识产权约束。",
            outputSummary: "仓库或归档链接、DOI 或登录信息、数据可用性声明、归档清单和完整性校验。",
            agentCapabilities: "整理归档清单、计算文件哈希、检查完整性并生成数据与代码声明草稿。",
            humanResponsibility: "完成上传、权限设置与伦理审批，确认受限数据的合法访问方式和可公开范围。",
            exitChecks: [
                "归档版本与稿件结果对应，数据、代码、脚本和说明能够支持复现。",
                "受限数据说明合法访问条件，不伪造公开 DOI、仓库或访问权限。",
                "预注册或偏离记录在适用时真实可查，数据可用性声明与实际一致。"
            ],
            suggestedArtifacts: [.other]
        ),
        PaperNodeDefinition(
            id: "N22",
            stage: .submission,
            title: "投稿材料打包",
            inputSummary: "冻结稿件、图表、SI、cover letter、highlights、graphical abstract 和期刊要求。",
            outputSummary: "待投稿包、材料清单、缺项报告和稿件版本哈希。",
            agentCapabilities: "起草投稿信与 highlights、统一文件命名、检查完整性和格式，生成版本清单。",
            humanResponsibility: "审定编辑信和最终材料，并亲自或明确确认执行投稿；外部投稿状态只能由用户确认推进。",
            exitChecks: [
                "投稿包与冻结稿件版本一致，文件哈希和清单完整。",
                "所有必需材料已齐备，未知期刊要求明确标为待核验。",
                "未获用户确认前只能称为“待投稿包”，不得标记为已投稿。"
            ],
            suggestedArtifacts: [.submissionPackage]
        ),
        PaperNodeDefinition(
            id: "N23",
            stage: .submission,
            title: "编辑初审",
            inputSummary: "用户登记或上传的编辑决定、投稿编号、决定日期和补充材料要求。",
            outputSummary: "desk reject、补材料或送外审记录、截止提醒和初步风险复盘。",
            agentCapabilities: "结构化编辑邮件、提取要求和日期、辅助复盘并提醒后续事项。",
            humanResponsibility: "核对编辑来信原文并确认决定，选择拒稿后转投、补材料或继续等待。",
            exitChecks: [
                "编辑决定和日期来自用户提供的可靠外部记录，不推测系统状态。",
                "补材料要求已拆解并关联 N19 或 N22，截止日期经人工确认。",
                "拒稿时保留原投稿记录并建立转投分支，不覆盖历史版本。"
            ],
            suggestedArtifacts: [.other]
        ),
        PaperNodeDefinition(
            id: "N24",
            stage: .submission,
            title: "分配审稿人与外审",
            inputSummary: "审稿人信息、外审轮次、审稿意见原文、收到日期和截止日期。",
            outputSummary: "外审轮次、审稿意见原文归档、分类标签、截止提醒和隐私处理记录。",
            agentCapabilities: "按方法、创新、补实验、表述和文献等类别辅助分类，提醒截止日期并追踪意见条目。",
            humanResponsibility: "核对意见原文和轮次，决定可分享范围；未经许可不得把私密审稿内容上传到未授权服务。",
            exitChecks: [
                "每轮审稿意见均保留完整原文、来源、日期和轮次，不只保存摘要。",
                "意见已逐条拆分并获得稳定标识，无遗漏或合并后丢失。",
                "审稿人身份与外部信息按授权处理，不虚构审稿人或评审结论。"
            ],
            suggestedArtifacts: [.other, .response]
        ),
        PaperNodeDefinition(
            id: "N25",
            stage: .submission,
            title: "意见拆解与返修方案",
            inputSummary: "ReviewComment 原文、稿件与证据现状、可补充实验或计算资源。",
            outputSummary: "逐条 ResponseItem、严重度、回复策略、补实验或解释计划和稿件修改定位建议。",
            agentCapabilities: "分类和评估严重度、起草回复、建议修改位置，并检查意见之间的关联与冲突。",
            humanResponsibility: "决定哪些实验可补、哪些请求无法满足及理由，批准科学让步、反驳或补充分析策略。",
            exitChecks: [
                "每条意见都有负责人、处理方式、计划和目标版本。",
                "无法满足的要求给出科学、伦理或资源理由，不虚假承诺或伪造数据。",
                "必要时回流 N05–N17，并明确受影响的方案、数据、图表和稿件。"
            ],
            suggestedArtifacts: [.response]
        ),
        PaperNodeDefinition(
            id: "N26",
            stage: .submission,
            title: "修改稿与回复信",
            inputSummary: "已批准的返修方案、补充结果、原稿件和逐条 ResponseItem。",
            outputSummary: "修订稿、标记版、response letter、修改位置清单和新版本证据映射。",
            agentCapabilities: "比较版本差异、辅助定位修改处、起草回复并检查回复与稿件、证据和引用的一致性。",
            humanResponsibility: "终审科学修改、回复语气和结论边界，确认每条回应真实反映稿件改动。",
            exitChecks: [
                "每条意见均关联回复、稿件位置和对应证据版本。",
                "标记版与清洁修订稿一致，新增结果已通过相应质控和内审。",
                "回复没有夸大修改或声称未完成的实验、分析和文献核验。"
            ],
            suggestedArtifacts: [.manuscriptSection, .response]
        ),
        PaperNodeDefinition(
            id: "N27",
            stage: .submission,
            title: "多轮返修/小修/拒稿",
            inputSummary: "新一轮编辑或审稿决定、历史轮次、未关闭 ResponseItem 和当前稿件版本。",
            outputSummary: "多轮返修记录、未关闭项清单、最终接受或拒稿决策，以及转投或降档分支。",
            agentCapabilities: "比较跨轮次意见和修改、检查未关闭项、提醒截止日期并整理决策依据。",
            humanResponsibility: "决定继续返修、转投、降档或放弃，并确认本轮意见是否已经充分回应。",
            exitChecks: [
                "G5：本轮所有意见均已关闭，或经人工说明未关闭原因及后续安排。",
                "新决定和外部状态由用户确认，拒稿记录与转投分支完整保留。",
                "历史回复、稿件、证据和审批不被新一轮修改覆盖。"
            ],
            defaultGate: .g5,
            suggestedArtifacts: [.response, .submissionPackage]
        ),
        PaperNodeDefinition(
            id: "N28",
            stage: .publication,
            title: "录用与 Proof 校样",
            inputSummary: "用户确认的录用通知、期刊 Proof、最终稿件、图表、作者与基金信息。",
            outputSummary: "校样、文本与版面差异清单，以及作者、基金、公式、图表和参考文献核对表。",
            agentCapabilities: "辅助比较定稿与 proof 的文本、图表和版式差异，生成待核对项和查询草稿。",
            humanResponsibility: "逐项核对校样并决定最终修改，亲自完成提交校样等人工外部动作。",
            exitChecks: [
                "G6：所有 proof 差异均有接受、修改或询问期刊的处理结果，并经人工确认。",
                "作者、单位、基金、公式、图表、参考文献和致谢逐项核对。",
                "提交校样是人工外部动作，系统不得自行标记已返回或已发表。"
            ],
            defaultGate: .g6,
            suggestedArtifacts: [.proof]
        ),
        PaperNodeDefinition(
            id: "N29",
            stage: .publication,
            title: "在线发表与后续",
            inputSummary: "用户或期刊提供的 DOI、卷期和发表信息，以及引用跟踪需求和后续研究线索。",
            outputSummary: "发表元数据归档、宣传摘要草稿、引用记录与提醒、衍生问题和下一篇构想。",
            agentCapabilities: "归档元数据、起草宣传内容、检索并记录引用，注明引用数据来源与查询时间。",
            humanResponsibility: "确认 DOI、卷期和发表状态，完成项目归档、结题与后续研究方向判断。",
            exitChecks: [
                "DOI 与发表信息来自用户或期刊等可靠来源，不凭空生成。",
                "引用数量和引用数据注明来源及查询时间，不跨平台直接混同。",
                "论文、数据、代码、审批、返修和发表记录已归档，衍生问题进入后续研究清单。"
            ],
            suggestedArtifacts: [.other]
        )
    ]

    static func definition(_ id: String) -> PaperNodeDefinition? {
        all.first { $0.id == id }
    }

    static func nodes(in stage: PaperStage) -> [PaperNodeDefinition] {
        all.filter { $0.stage == stage }
    }

    static func relevance(
        for node: PaperNodeDefinition,
        researchType: PaperResearchType
    ) -> (PaperNodeRelevance, String) {
        switch node.id {
        case "N05":
            return (.included, designReason(for: researchType))
        case "N06":
            return preflightRelevance(for: researchType)
        case "N08":
            return executionRelevance(for: researchType)
        case "N09" where researchType == .review:
            return (.optional, "综述通常没有湿实验仪器数据；若执行系统综述、meta 分析或文献计量，仍须完成文献筛选、去重、质量评价和排除记录。纯叙述综述可将本节点并入 N02，但须由用户确认并保留筛选与排除理由。")
        case "N09" where researchType == .theory:
            return (.optional, "纯理论研究没有数据集时可将数据清洗标为 optional，但符号、推导、数值案例和异常结果的版本与一致性核查不能省略；一旦使用数据，就必须保留质控和排除记录。")
        case "N10" where researchType == .review:
            return (.optional, "纯叙述综述可以没有统计建模；若开展 meta 分析、效应量合并或文献计量，则必须保留统计方案、异质性、偏倚与可复现代码，不得因 optional 删除实际执行的定量分析。")
        case "N10" where researchType == .theory:
            return (.optional, "纯理论研究可以没有传统统计建模，但定理或命题核验、数值案例、误差与边界分析仍需保留；若使用统计或拟合，则按方案执行并报告不确定性。")
        default:
            return (node.baseRelevance, defaultReason(for: node, researchType: researchType))
        }
    }

    private static func designReason(for researchType: PaperResearchType) -> String {
        switch researchType {
        case .experiment:
            return "实验研究必须明确假说、变量、对照、样本与重复、表征或测试、统计方案、安全和设备可达性；N05 的方案审定与冻结不可删除。"
        case .computation:
            return "计算研究必须明确数据与代码版本、基线、参数、运行环境、评价指标、验证与测试、随机种子和可复现方案；N05 的科学性与验证责任不可删除。"
        case .simulation:
            return "仿真研究必须明确模型与假设、参数空间、边界条件、情景设置、重复次数、数值稳定性、验证与确认方法；N05 的方案审定不可删除。"
        case .theory:
            return "理论研究必须明确基本假设、公理或定义、推导路线、定理或命题、符号约定、边界与反例，以及数值或案例验证计划；N05 的证明与验证责任不可删除。"
        case .review:
            return "综述研究必须明确研究问题、检索范围、纳入排除、筛选与质量评价、数据提取、综合方法和偏倚控制；N05 是综述方案与可复现性的必要环节。"
        }
    }

    private static func preflightRelevance(
        for researchType: PaperResearchType
    ) -> (PaperNodeRelevance, String) {
        switch researchType {
        case .experiment:
            return (.included, "以小规模预实验检验设备、样本、操作流程、干扰因素和趋势；G2 必须由人工决定继续、修改方案、改假说或换方向。")
        case .computation:
            return (.included, "以小规模试算验证数据管线、代码、资源估算和指标合理性；这是预计算而非湿实验，G2 仍必须由人工决定继续或调整。")
        case .simulation:
            return (.included, "以小规模仿真检查模型实现、参数、数值稳定性和计算成本；G2 仍必须由人工依据试点结果决定继续、修改或转向。")
        case .theory:
            return (.optional, "纯理论研究可将湿预实验标为 optional，但必须以关键推导试跑、反例检查、数值案例或同行专家核验替代预验证；G2 仍要求人工决定继续、修改假说或转向，不能因 optional 跳过 gate。")
        case .review:
            return (.optional, "纯综述可将湿预实验标为 optional，并用试点检索、提取表试填和证据可行性检查替代；若不执行需记录理由，G2 仍要求人工确认证据缺口与继续、调整或转向的决定。")
        }
    }

    private static func executionRelevance(
        for researchType: PaperResearchType
    ) -> (PaperNodeRelevance, String) {
        switch researchType {
        case .review:
            return (.notApplicable, "纯综述不产生湿实验或原始仪器采集数据，可将 N08 标为不适用，但须由用户确认并记录理由；检索、筛选和提取的原始记录仍在 N02/N09 留存。若综述包含原创实验或原始数据，则不得标为不适用。")
        case .theory:
            return (.included, "理论研究的正式采集改写为推导、证明、反例、符号计算和数值案例记录；无需虚构仪器数据，但推导版本、关键来源和核验过程必须可追溯，核心证明由人工负责。")
        case .computation:
            return (.included, "计算研究的正式采集是输入数据快照、代码版本、运行日志、参数、随机种子和输出结果；不要求湿实验，但原始计算环境与结果必须只读留存并可重放。")
        case .simulation:
            return (.included, "仿真研究的正式采集是模型版本、边界条件、参数配置、运行日志、随机种子和原始输出；不要求湿实验，但仿真过程与结果必须可追溯、可复现。")
        case .experiment:
            return (.included, "实验研究必须留存原始数据、仪器参数、图像和采集元数据；核心操作与数据真实性由人工负责，原始记录不得被清洗或覆盖。")
        }
    }

    private static func defaultReason(
        for node: PaperNodeDefinition,
        researchType: PaperResearchType
    ) -> String {
        "\(researchType.title)仍需在对应阶段完成“\(node.title)”：\(node.humanResponsibility) 产物形式可按领域调整，但该节点的出口检查、证据追溯和人工责任不删除。"
    }
}
