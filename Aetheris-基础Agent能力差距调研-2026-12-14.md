# Aetheris 基础 Agent 能力差距调研（对照 Codex / Trae / 豆包）

- 调研日期：2026-12-14
- 调研范围：普通工作体验（数据处理、分析、报告生成、科研答疑、解题、实验流程设计）及其底层机能（工具调用、终端与文件读写、多步任务与计划、上下文与记忆、权限审批、产物预览、多模态输入、中断恢复）
- 本轮约束：**只读调研，未修改任何业务代码、未提交、未部署**
- 报告文件位置：项目根目录（不在 `ResearchOS/` 仓库内），避免与并行 UI / 安全 / 功能三个会话的改动冲突

---

## 0. 结论先行：本次采用的工程根目录

**最终采用路径：`/Users/cooper/📃文件库/🛠 项目/blender工程/ResearchOS`**

关于「ResearchOS 是旧版本、Aetheris 另有源码」这一前提，我做了独立核实，结论是：**该目录名是历史遗留命名，但它承载的就是当前 Aetheris 的唯一源码，不存在第二套 Aetheris 工程。** 证据如下（A 级，代码/构建产物可证实）：

| 证据 | 内容 |
|---|---|
| `Package.swift` | 全项目区唯一 SwiftPM 清单，product `ResearchOS`，target 路径 `Sources/ResearchOS`（[Package.swift](file:///Users/cooper/📃文件库/🛠%20项目/blender工程/ResearchOS/Package.swift) L4-L20） |
| `build.sh` | 把同一二进制装进 `dist/Aetheris.app` 与 `dist/Aetheris Dev.app`，并写入 `CFBundleIdentifier=local.aetheris.desktop`、`CFBundleDisplayName=Aetheris`、更新通道 `aetheris-updates.pages.dev`（[build.sh](file:///Users/cooper/📃文件库/🛠%20项目/blender工程/ResearchOS/build.sh) L7-L21、L29-L37） |
| 已构建产物 | `dist/Aetheris.app/Contents/MacOS/ResearchOS`；该 bundle 的 `Info.plist`：`CFBundleName=Aetheris`、`CFBundleShortVersionString=0.7.0`、`CFBundleVersion=11`、`CFBundleExecutable=ResearchOS` |
| 文档 | 仓库内主文档标题即「Aetheris 开发总纲」（[开发.md](file:///Users/cooper/📃文件库/🛠%20项目/blender工程/ResearchOS/开发.md) L1），版本说明为 Aetheris 0.7.0（[Aetheris-说明书.md](file:///Users/cooper/📃文件库/🛠%20项目/blender工程/ResearchOS/Aetheris-说明书.md) L3） |
| 全机检索 | `~` 下（排除 Library/node_modules/.build）只有本目录含 Swift 工程与近 7 天变动的 `.swift` 文件；不存在第二个 `*aetheris*` 源码目录（只有 Application Support 数据目录与 HTTPStorages 缓存） |

因此：`ResearchOS` = 可执行名 / 旧产品名；`Aetheris` = 当前产品名与 App 名。**下文所有「现状」结论均基于该目录源码。** 如果你手上还有另一份更新的 Aetheris 代码库（例如未同步到这台机器），请指出路径，我可以按同一方法重跑；在此之前，不使用任何其他目录顶替。

---

## 1. 方法与置信度约定

- **A 级（代码可证实）**：给出仓库内 `文件:行号`，结论可直接由代码读出。
- **B 级（官方文档可证实）**：只引用官方开发者文档或官方产品页，附链接。
- **C 级（推断/未公开）**：基于公开资料的合理推断，或对方未公开说明。**凡 C 级均显式标注「未公开、不推断实现」**，不给概率式结论。

对照原则：只写对方官方公开资料说明过的能力；对方未公开的内部实现（尤其是豆包的上下文管理、审批、回滚机制）不猜测。

---

## 2. Aetheris 现状基线（严格区分实现程度）

### 2.1 能力矩阵

| # | 能力 | 状态 | 主要证据 |
|---|---|---|---|
| 1 | 对话主循环：流式输出、工具循环、停止、重试（分叉）、分享 | 已实现 | [AgentRuntime.swift](file:///Users/cooper/📃文件库/🛠%20项目/blender工程/ResearchOS/Sources/ResearchOS/Agent/AgentRuntime.swift) L546-L842；重试分叉按钮 [CodexConversationColumn.swift](file:///Users/cooper/📃文件库/🛠%20项目/blender工程/ResearchOS/Sources/ResearchOS/App/CodexConversationColumn.swift) L772 |
| 2 | Agent 工具集：8 个科研工具 + 6 个浏览器工具 | 已实现但面很窄 | [ResearchTools.swift](file:///Users/cooper/📃文件库/🛠%20项目/blender工程/ResearchOS/Sources/ResearchOS/Agent/ResearchTools.swift) L19-L61；工具合并 [AgentRuntime.swift](file:///Users/cooper/📃文件库/🛠%20项目/blender工程/ResearchOS/Sources/ResearchOS/Agent/AgentRuntime.swift) L174-L176 |
| 3 | 资料读取：PDF 分页抽取（无 OCR）、CSV 描述统计 | 已实现 | ResearchTools L129-L230 |
| 4 | **通用文件读写/编辑（read/write/patch/list/grep）** | **完全缺失** | 工具表无此类工具（同 #2）；系统规则明示「不修改项目原始资料」[AgentContextPacket.swift](file:///Users/cooper/📃文件库/🛠%20项目/blender工程/ResearchOS/Sources/ResearchOS/Agent/AgentContextPacket.swift) L274 |
| 5 | **Agent 侧命令执行 / 终端工具** | **完全缺失**（仅 Mission 内 Python 节点） | 设置页自述 [LabCrewSettingsView.swift](file:///Users/cooper/📃文件库/🛠%20项目/blender工程/ResearchOS/Sources/ResearchOS/App/LabCrewSettingsView.swift) L592-L593；`python` 节点 `isAvailable:false` [WorkflowNodeRegistry.swift](file:///Users/cooper/📃文件库/🛠%20项目/blender工程/ResearchOS/Sources/ResearchOS/Workflow/WorkflowNodeRegistry.swift) L235-L251 |
| 6 | 人工终端面板（单条命令、非 PTY、用户全权限） | 已实现（受限形态） | [MissionWorkspacePanel.swift](file:///Users/cooper/📃文件库/🛠%20项目/blender工程/ResearchOS/Sources/ResearchOS/App/MissionWorkspacePanel.swift) L289-L358 |
| 7 | 代码沙箱（sandbox-exec，断网、仅写 Mission 目录） | 已实现但仅一条路径 | [MissionCodeRunner.swift](file:///Users/cooper/📃文件库/🛠%20项目/blender工程/ResearchOS/Sources/ResearchOS/Mission/MissionCodeRunner.swift) L90-L98、L209-L231；调度 [MissionNodes.swift](file:///Users/cooper/📃文件库/🛠%20项目/blender工程/ResearchOS/Sources/ResearchOS/Mission/MissionNodes.swift) L120-L153 |
| 8 | 对话内计划 / 待办清单 | **缺失** | 无 plan/todo 工具；设置页自述「尚无独立规划/子任务调度器」LabCrewSettingsView L597 |
| 9 | 子代理 / 并行 / 团队 | **半成品（无 UI 接入）** | 运行时存在 `sendTeam`/`runTeamLoop`（AgentRuntime L202-L225、L849-L947），但仓库内无 UI 实例化（仅 AgentStore/AgentTeam 内部引用） |
| 10 | 上下文组装与可视化 | 已实现 | AgentContextPacket 全文；上下文条状图见说明书 L70 |
| 11 | **上下文压缩 / 摘要** | **缺失** | 每轮全量回传历史 [AgentRuntime.swift](file:///Users/cooper/📃文件库/🛠%20项目/blender工程/ResearchOS/Sources/ResearchOS/Agent/AgentRuntime.swift) L598 |
| 12 | 项目记忆 `PROJECT_MEMORY.md` | 已实现（自动生成 + 手工段保留） | AgentContextPacket L162-L169；说明书 L72-L81 |
| 13 | **用户可编程规则文件（AGENTS.md / rules）** | **缺失** | 无规则文件发现逻辑；规则是硬编码 system prompt（AgentContextPacket L261-L283） |
| 14 | 权限审批 | 半成品（manual/automatic 两档） | AgentRuntime L59-L60、L1043、L1342、L1383；UI 两档 [CodexConversationColumn.swift](file:///Users/cooper/📃文件库/🛠%20项目/blender工程/ResearchOS/Sources/ResearchOS/App/CodexConversationColumn.swift) L561-L566 |
| 15 | 产物导出：Markdown / HTML / TeX（PDF 视环境）/ PPTX（需 python-pptx）/ Keynote（需本机） | 已实现（有外部依赖） | [MissionExporter.swift](file:///Users/cooper/📃文件库/🛠%20项目/blender工程/ResearchOS/Sources/ResearchOS/Mission/MissionExporter.swift) L100-L140；说明书 L101 |
| 16 | 产物预览 | 弱：任务文件仅「打开 / 在 Finder 显示」 | MissionWorkspacePanel L641-L700；独立 Finder 应用有 QuickLook [FinderQuickLook.swift](file:///Users/cooper/📃文件库/🛠%20项目/blender工程/ResearchOS/Sources/ResearchOS/Apps/FinderQuickLook.swift) L5 |
| 17 | **多模态输入（图片/截图）** | **完全缺失** | `ModelCapability.vision` 仅为标签 [AgentModels.swift](file:///Users/cooper/📃文件库/🛠%20项目/blender工程/ResearchOS/Sources/ResearchOS/Agent/AgentModels.swift) L131-L145；模型请求无 `image_url` 等图像载荷（ModelClients 全文） |
| 18 | 中断恢复 | 半成品（丢弃半轮，裁剪到上一条 user） | [InterruptedTurnRecovery.swift](file:///Users/cooper/📃文件库/🛠%20项目/blender工程/ResearchOS/Sources/ResearchOS/Agent/InterruptedTurnRecovery.swift) L9-L16 |
| 19 | 工作流检查点（补材料/继续/停止） | 已实现 | [WorkflowExecution.swift](file:///Users/cooper/📃文件库/🛠%20项目/blender工程/ResearchOS/Sources/ResearchOS/Workflow/WorkflowExecution.swift) L51、L522-L570、L329（重跑失败节点） |
| 20 | **MCP / 插件 / 技能扩展** | **只有 UI 入口** | 侧栏「插件」只弹边界说明 [CodexSidebar.swift](file:///Users/cooper/📃文件库/🛠%20项目/blender工程/ResearchOS/Sources/ResearchOS/App/CodexSidebar.swift) L73-L79；设置页「未开放」LabCrewSettingsView L595 |
| 21 | **定时 / 自动化** | **只有 UI 入口** | 侧栏「自动化 · 即将开放」CodexSidebar L81-L91 |
| 22 | **Git / worktree / 代码审阅** | **完全缺失** | 全仓库仅一处「勿提交 git」提示（ModelSettingsView L440），无 git 集成 |
| 23 | 文献检索 | 已实现但仅 Crossref 题录 | [LiteratureSearchClient.swift](file:///Users/cooper/📃文件库/🛠%20项目/blender工程/ResearchOS/Sources/ResearchOS/Services/LiteratureSearchClient.swift) L62-L80 |
| 24 | 数据分析 | 已实现但为固定脚本（仅 CSV/TSV 描述统计 + 一张图；RDKit 描述符） | [analyze_dataset.py](file:///Users/cooper/📃文件库/🛠%20项目/blender工程/ResearchOS/ExecutionScripts/analyze_dataset.py) L1-L10；数据导入仅 CSV/TSV [WorkspaceStore.swift](file:///Users/cooper/📃文件库/🛠%20项目/blender工程/ResearchOS/Sources/ResearchOS/Services/WorkspaceStore.swift) L414-L450 |
| 25 | 浏览器自动化（快照/点击/输入/滚动/抽取题录） | 已实现（受控、需审批） | [BrowserAgentTools.swift](file:///Users/cooper/📃文件库/🛠%20项目/blender工程/ResearchOS/Sources/ResearchOS/Browser/BrowserAgentTools.swift)；执行 AgentRuntime L951-L1033 |
| 26 | 多模型（OpenAI 兼容 / Anthropic / 云端中继 / 本地网关） | 已实现 | [ModelClients.swift](file:///Users/cooper/📃文件库/🛠%20项目/blender工程/ResearchOS/Sources/ResearchOS/Agent/ModelClients.swift)；[LocalServerProcess.swift](file:///Users/cooper/📃文件库/🛠%20项目/blender工程/ResearchOS/Sources/ResearchOS/Services/LocalServerProcess.swift) |
| 27 | 快捷键 / 命令面板 | 极少（⌘, ⌘↵ Esc 等） | 全仓库 `keyboardShortcut` 仅十余处，无命令面板、无文件跳转 |

### 2.2 直接可读出的三条硬边界

1. **Agent 没有「文件」和「命令」两类基础工具**，因此当前所有任务最终都收敛为「读项目资料 → 模型输出文本 → 追加到项目笔记」。
2. **单轮工具步数是硬上限**：`maxToolSteps` 6–24（默认 8，Ultra 24），到达上限只插一条系统消息要求拆分任务（AgentModels L79-L88；AgentRuntime L584、L840）。系统提示同时写死「单次任务最多 8 个工具步骤」（AgentContextPacket L272）。
3. **审批只有两档**：`manual` 与「非 manual」；非 manual 会同时自动放行浏览器操作、研究执行与笔记写入（AgentRuntime L1043、L1342、L1383），没有按工具/按路径/按命令的细粒度授权。

---

## 3. 三方官方能力基线（只引用官方资料）

### 3.1 OpenAI Codex

| 能力 | 官方说明 | 来源 |
|---|---|---|
| 文件读写 + 命令执行 + 沙箱 | 「OS 级沙箱，默认无网络、写权限限定在工作区」；`sandbox_mode=workspace-write/read-only` | [Agent approvals & security](https://developers.openai.com/codex/agent-approvals-security) |
| 审批策略可配置 | `approval_policy`（untrusted / on-request / never / granular）；granular 可分别控制 sandbox / rules / MCP / request_permissions / skill | 同上；[Local config](https://developers.openai.com/codex/local-config) |
| 网络访问可与审批分离 | `sandbox_workspace_write.network_access`、`network_proxy` 域名 allow/deny、DNS rebinding 防护、本地回环默认禁止 | Agent approvals & security |
| 自动审批复审 | `approvals_reviewer="auto_review"`：审批请求先经复审代理判定风险，失败即拒绝（fail closed） | 同上 |
| 项目规则文件 | `AGENTS.md` / `AGENTS.override.md`，全局+项目+nested 目录分层合并，默认上限 32 KiB | [Custom instructions with AGENTS.md](https://developers.openai.com/codex/guides/agents-md) |
| 文件引用 / 模型切换 / 推理强度 | 输入框 `@` 模糊搜索工作区文件；模型切换器；low/medium/high 推理强度 | [IDE features](https://developers.openai.com/codex/ide/features) |
| 审批模式（用户可见） | Chat（只聊/先规划）、Agent（默认，工作区内自动改并跑）、Agent (Full Access) | 同上 |
| 图片输入 / 图片生成 | 拖拽或粘贴图片；CLI `-i` / `--image`；内置图片生成 `$imagegen` | IDE features；[CLI features](https://developers.openai.com/codex/cli/features) |
| 第一方联网搜索 | 内置 `web_search` 工具，默认走缓存索引，可切 live / disabled | IDE features；CLI features |
| 会话恢复 | `codex resume`（保留 transcript、plan history、approvals），含 `codex exec resume` | CLI features |
| 分支/回溯 | 空白输入框连按 Esc 逐轮回溯并从该点 fork | CLI features |
| 子代理 | Subagents，可控并行（`[agents]` 配置） | CLI features |
| 代码审阅 | `/review`：对 base branch / 未提交 / 指定 commit 做专项审阅 | CLI features |
| MCP / 插件 / 技能 | config.toml 配置 stdio 或 streaming HTTP MCP；`codex mcp` 管理；技能脚本审批（skill_approval） | CLI features；Agent approvals & security |
| 云端后台任务 | Codex cloud 独立容器、可并行、产出 PR；setup 阶段可联网、agent 阶段默认离线 | [Codex web](https://developers.openai.com/codex/cloud/) |

### 3.2 Trae

| 能力 | 官方说明 | 来源 |
|---|---|---|
| 内置工具面 | 阅读、**文件系统（增删改查）**、**终端（运行命令并取状态/结果）**、联网搜索、**预览** | [创建并管理自定义智能体](https://docs.trae.ai/ide/agent) |
| 先计划后执行 | Agent 先「分析需求 > 生成 PRD 与技术方案 > 生成代码 > 预览成果」，用户确认后推进；会梳理待办、确认改动范围、检查运行结果 | [内置智能体：Agent](https://docs.trae.ai/ide/built-in-agent) |
| 子智能体 | 主 Agent 可调用子智能体，子智能体有独立上下文；内置 Search 子智能体 | 同上 |
| MCP | stdio / SSE / Streamable HTTP 三种传输；`tools/list`（分页）、`tools/call`、结构化结果、日志 | [模型上下文协议](https://docs.trae.ai/ide/model-context-protocol) |
| 规则体系 | 全局规则 + 项目规则 `.trae/rules/`；生效方式：始终 / 指定文件 globs / 智能 / `@Rule` 手动；支持嵌套目录、可导入 AGENTS.md / CLAUDE.md；有「规则与记忆」设置 | [规则](https://docs.trae.ai/ide/rules) |

### 3.3 豆包（豆包电脑版 / 豆包工作）

| 能力 | 官方说明 | 来源 |
|---|---|---|
| 办公全链交付 | 「写文档、做表格、画 PPT、生成图片、制作视频、搭网页、建系统」 | [下载豆包电脑版](https://www.doubao.com/download/desktop) |
| 操作电脑与浏览器 | 「可操作虚拟桌面…实时查看操作过程，需要时也可以随时暂停或接管」 | 同上 |
| 精准编辑既有产物 | 「选定文档、PPT、网页或应用中的具体想修改的位置，精准编辑」 | 同上 |
| 自主规划执行 | 「内置自主规划执行的 Agent 智能体，自动统筹多类任务」 | 同上 |
| 企业上下文 | 「接入飞书…查会议结论、总结群聊、制定方案、生成周报」；「全链路 Agent 防护与治理」 | 同上 |
| 问答侧功能面 | 数据分析、AI PPT、图像生成、网页摘要、语音通话、记录会议、共享应用或屏幕、翻译、解题答疑 | [豆包官网](https://www.doubao.com/) |
| 模型侧工具能力 | 函数调用、并行工具调用（`parallel_tool_calls`）、图片理解 | [Function Calling](https://www.volcengine.com/docs/82379/1262342)；[豆包大模型 1.8](https://www.volcengine.com/docs/82379/2123228) |

> 豆包的上下文管理、审批粒度、回滚/恢复、记忆机制**未在官方公开资料中说明**，下文凡涉及均标 C 级且不作推断。

---

## 4. 差距清单（按优先级）

优先级定义：
- **P0**：直接决定「是不是一个可用通用 Agent」，不补则数据处理/分析/报告/解题只能停留在「说」，不能落到「做」。
- **P1**：能跑通但在真实长任务里明显掉档的体验差距。
- **P2**：中长期能力与架构扩展性差距（生态、协作、自动化）。

工作量级别（粗略档位，只表示量级，不含时间估算）：**S** 单点改动；**M** 跨 2–4 个模块；**L** 需要新子系统 + 审批/沙箱/UI 联动；**XL** 需要新运行时与迁移设计。

---

### P0-1 缺「文件读写与编辑」这一整类基础工具

- **现状与证据（A 级）**：Agent 可用工具只有 8 个科研工具（`list_project_resources`、`read_project_notes`、`read_paper`、`read_dataset_summary`、`analyze_dataset`、`chemistry_descriptors`、`search_literature`、`propose_research_note`）与 6 个浏览器工具（[ResearchTools.swift](file:///Users/cooper/📃文件库/🛠%20项目/blender工程/ResearchOS/Sources/ResearchOS/Agent/ResearchTools.swift) L19-L61；合并见 [AgentRuntime.swift](file:///Users/cooper/📃文件库/🛠%20项目/blender工程/ResearchOS/Sources/ResearchOS/Agent/AgentRuntime.swift) L174-L176）。其中唯一「写」的路径是 `propose_research_note`，且只能**追加**到项目笔记（AgentRuntime L745-L797）；系统规则明确「不修改项目原始资料」（[AgentContextPacket.swift](file:///Users/cooper/📃文件库/🛠%20项目/blender工程/ResearchOS/Sources/ResearchOS/Agent/AgentContextPacket.swift) L274）。工作区只允许导入 PDF（[WorkspaceStore.swift](file:///Users/cooper/📃文件库/🛠%20项目/blender工程/ResearchOS/Sources/ResearchOS/Services/WorkspaceStore.swift) L256）与 CSV/TSV（同文件 L414-L450）。
- **对方能力与出处（B 级）**：Trae「文件系统：对文件进行增删改查」、含「阅读」与「终端」工具（[docs.trae.ai/ide/agent](https://docs.trae.ai/ide/agent)）；Codex 自身定位即「can read, edit, and run code」，IDE 内可直接预览/应用 diff（[Codex web](https://developers.openai.com/codex/cloud/)、[IDE features](https://developers.openai.com/codex/ide/features)）；豆包工作「选定文档、PPT、网页或应用中的具体想修改的位置，精准编辑」（[下载豆包电脑版](https://www.doubao.com/download/desktop)）。
- **差距类型**：**完全缺失**（且属架构限制：工具集合是静态数组，`execute` 为硬编码 switch，见 ResearchTools L64-L80）。
- **实际影响**：用户让它「把这份 CSV 清洗后存成新文件」「改我这份报告的第 3 节」「修一下这个脚本」，Agent 只能输出文字或追加笔记，不能落盘、不能改既有文件、不能生成可继续迭代的工程文件。这直接压住了「数据处理、报告生成、解题验证」三类主场景。
- **补齐方向**：新增 `read_file` / `list_dir` / `glob` / `grep` / `write_file` / `apply_patch` 六个工具；复用已有 `WorkspaceWriteGate` 与路径校验（WorkspaceStore L110-L160 已有 `resolveResource`、`openResourceDirectory` 反符号链接逻辑）；写入必须走审批并展示 diff；对二进制与超大文件只给元数据 + 定位。注意 `ResearchToolResult` 目前只有文本与引用，需要扩展成可携带「文件变更集」的结果类型，否则 UI 无法做 diff 审阅。
- **工作量**：**L**（工具 + 结果类型 + 写门 + 审批 + diff UI + 测试）。
- **把握程度**：现状 A 级确定；对方能力 B 级确定。「必须补才能算通用 Agent」是判断，不是事实。

---

### P0-2 缺「命令执行」，且现有沙箱只覆盖 Python 节点一条路径

- **现状与证据（A 级）**：主对话无 shell/exec 工具；工作流里的 `python` 节点被显式标为不可用（[WorkflowNodeRegistry.swift](file:///Users/cooper/📃文件库/🛠%20项目/blender工程/ResearchOS/Sources/ResearchOS/Workflow/WorkflowNodeRegistry.swift) L235-L251）。唯一真实执行在 Mission 代码节点：`sandbox-exec` + 固定 Python 解释器 + 断网 + 仅可写 Mission 目录（[MissionCodeRunner.swift](file:///Users/cooper/📃文件库/🛠%20项目/blender工程/ResearchOS/Sources/ResearchOS/Mission/MissionCodeRunner.swift) L34-L37、L90-L98、L209-L231），且必须先由用户在创建任务时授权「执行代码」（[MissionNodes.swift](file:///Users/cooper/📃文件库/🛠%20项目/blender工程/ResearchOS/Sources/ResearchOS/Mission/MissionNodes.swift) L90-L92）。右侧「终端」是**人工**单条命令输入框，`/bin/zsh -lc` 以当前用户权限在任务目录执行，非交互式 PTY、无沙箱（[MissionWorkspacePanel.swift](file:///Users/cooper/📃文件库/🛠%20项目/blender工程/ResearchOS/Sources/ResearchOS/App/MissionWorkspacePanel.swift) L326-L358）。设置页也自述「终端 / Shell 未开放」「自定义 Python / 依赖安装未开放」「操作系统级沙箱未验证」（[LabCrewSettingsView.swift](file:///Users/cooper/📃文件库/🛠%20项目/blender工程/ResearchOS/Sources/ResearchOS/App/LabCrewSettingsView.swift) L592-L596）。
- **对方能力与出处（B 级）**：Trae 内置工具「终端：在终端运行命令，并获取命令的运行状态和结果」（[docs.trae.ai/ide/agent](https://docs.trae.ai/ide/agent)）；Codex 以 OS 沙箱执行模型生成的命令，默认断网、写权限限定工作区，并提供 `workspace-write` / `read-only` / `danger-full-access` 与网络域名策略（[Agent approvals & security](https://developers.openai.com/codex/agent-approvals-security)）；豆包电脑版「可操作虚拟桌面…随时暂停或接管」说明其已具备本机操作执行面（[下载豆包电脑版](https://www.doubao.com/download/desktop)）。
- **差距类型**：**完全缺失 + 架构限制**（审批与执行按工具名硬编码：`executionToolKind` 只识别三个名字，见 AgentRuntime L1143-L1150；执行实现绑定 `ResearchAnalysisService` 的固定脚本）。
- **实际影响**：不能跑测试、构建、`pip`/环境诊断、批量文件处理、任意统计脚本；「解题」无法用代码自验；「实验流程设计」只能产出文本方案，不能生成并验证脚本与数据管线。
- **补齐方向**：分两步。第一步做**受限 exec 工具**：固定 cwd 在工作区、命令展示给用户审批（含完整命令行与影响范围）、超时 + 输出截断 + 退出码、默认断网、写权限限定工作区（可直接复用 MissionCodeRunner 的 sandbox profile 生成逻辑，但要参数化可执行文件与允许路径）。第二步再考虑 PTY 交互终端与依赖安装（依赖安装必须有独立审批与可回滚目录）。
- **工作量**：**L–XL**（沙箱策略参数化 + 流式输出 + 审批语义 + 中断/恢复）。
- **把握程度**：现状 A 级确定。对方「终端工具」B 级确定；Codex 沙箱细节 B 级确定。

---

### P0-3 缺 MCP / 插件 / 技能扩展点，工具面只能靠发版扩展

- **现状与证据（A 级）**：侧栏「插件」按钮只弹「MCP 与学科插件将在后续版本开放」边界说明（[CodexSidebar.swift](file:///Users/cooper/📃文件库/🛠%20项目/blender工程/ResearchOS/Sources/ResearchOS/App/CodexSidebar.swift) L73-L79）；设置页「MCP / 第三方插件：未开放」（LabCrewSettingsView L595）；仓库内无 MCP 客户端实现（全仓仅这三处文字提及）。
- **对方能力与出处（B 级）**：Trae 支持 stdio / SSE / Streamable HTTP 三类 MCP，含 `tools/list`（分页）、`tools/call`、结构化内容与日志，且可挂到自定义智能体（[docs.trae.ai/ide/model-context-protocol](https://docs.trae.ai/ide/model-context-protocol)）；Codex 在 `config.toml` 配 stdio 或 streaming HTTP MCP，`codex mcp` 管理，并提供 skill 脚本审批（[CLI features](https://developers.openai.com/codex/cli/features)、[Agent approvals & security](https://developers.openai.com/codex/agent-approvals-security)）。
- **差距类型**：**完全缺失**。
- **实际影响**：任何新工具（数据库、仪器、文献库、内部系统）都要改 Swift 并重新发版；用户无法自带工具；也无法复用社区生态。
- **补齐方向**：先做 stdio MCP 客户端（进程生命周期、工具发现、schema 校验、超时、结果截断），把 `toolDefinitions` 从静态数组改为「内置 + 动态注册」，工具名加命名空间；MCP 工具默认需要审批，并区分「声明了破坏性副作用」的工具强制确认（Codex 正是这么做的）。
- **工作量**：**L**（协议客户端 + 注册表 + 审批 + 失败隔离）。
- **把握程度**：现状 A 级确定；对方 B 级确定。「先 stdio 后 HTTP」是工程建议，不是对方要求。

---

### P0-4 多步任务与计划：对话内无计划对象，步数硬上限，达上限即断

- **现状与证据（A 级）**：主循环为「模型 → 工具 → 模型」的单层循环，无 plan/todo 数据结构，步数上限 `maxToolSteps` 6–24（[AgentModels.swift](file:///Users/cooper/📃文件库/🛠%20项目/blender工程/ResearchOS/Sources/ResearchOS/Agent/AgentModels.swift) L79-L88），默认 8（AgentRuntime L584），到顶只追加一句「已达到单次任务 8 个工具步骤的上限。可以基于当前结果继续追问，或拆分新的任务」（AgentRuntime L840）；系统规则同样写死 8 步（AgentContextPacket L272）。Mission 侧有真正的 DAG 规划与校验（MissionPlanner / WorkflowValidator），但只在「明确研究意图」时才创建，普通工作不进入。设置页自述「自动任务规划器：当前由模型在最多 8 轮内决定回答或调用工具，尚无独立规划/子任务调度器」（LabCrewSettingsView L597）。
- **对方能力与出处（B 级）**：Trae 内置 Agent 先产出「PRD 与技术方案」等计划，**等用户确认后再按步骤推进**，过程中「梳理待办事项、确认改动范围、检查运行结果」（[docs.trae.ai/ide/built-in-agent](https://docs.trae.ai/ide/built-in-agent)）；Codex 交互式 TUI 会「先解释计划，再逐步执行，可内联批准/拒绝每一步」，并有 subagents 并行（[CLI features](https://developers.openai.com/codex/cli/features)）；豆包工作宣传「内置自主规划执行的 Agent 智能体，自动统筹多类任务」（[下载豆包电脑版](https://www.doubao.com/download/desktop)）。
- **差距类型**：**半成品 + 架构限制**（Mission 有规划器，但和主对话是两套；主对话缺计划对象与长任务承载）。
- **实际影响**：一个需要 15+ 步的真实任务（读多个文件 → 清洗 → 统计 → 画图 → 写报告）会在第 8 步被截断，用户得手动接力；计划不可见、不可改、不可暂停续跑；「实验流程设计」无法落成可跟踪的多步清单。
- **补齐方向**：把 Mission 的规划/校验能力抽成对话内可用的「计划对象」（步骤 + 状态 + 依赖），提供可编辑计划卡片；步数上限改为按 token/时间预算而非固定步数；计划中的高风险步骤单独审批；长任务后台化并可在会话间接力。
- **工作量**：**L**（计划对象 + UI + 预算模型 + 与 Mission 复用）。
- **把握程度**：现状 A 级确定；对方「先计划后执行」B 级确定。豆包「自主规划」的具体交互颗粒度未公开，**C 级，不推断**。

---

### P1-5 上下文与记忆：无压缩，长会话必溢出；规则不可编程

- **现状与证据（A 级）**：每轮把会话全部历史消息转成 wire 消息发给模型（[AgentRuntime.swift](file:///Users/cooper/📃文件库/🛠%20项目/blender工程/ResearchOS/Sources/ResearchOS/Agent/AgentRuntime.swift) L598），仓库内不存在对话压缩/摘要逻辑（全仓检索 `compact` / `summariz` / `压缩` 无相关实现）。上下文预算是**按字符**固定区间：12k / 20k / 32k / 48k / 64k / 96k（AgentModels L68-L77），默认 24k（[AgentContextPacket.swift](file:///Users/cooper/📃文件库/🛠%20项目/blender工程/ResearchOS/Sources/ResearchOS/Agent/AgentContextPacket.swift) L115），token 估算按 3 字符/token 粗算（同文件 L41）。记忆只有自动生成的 `PROJECT_MEMORY.md`（同文件 L162-L169），无用户可编辑、可分层生效的规则文件；系统规则是硬编码字符串（同文件 L261-L283）。
- **对方能力与出处（B 级）**：Codex `AGENTS.md` 分层指令链（全局 + 项目根 + 嵌套目录，默认 32 KiB 上限），并可在 session 恢复时保留 transcript / plan / approvals（[AGENTS.md 指南](https://developers.openai.com/codex/guides/agents-md)、[CLI features](https://developers.openai.com/codex/cli/features)）；Trae 规则支持「始终生效 / 指定文件 globs / 智能生效 / `@Rule` 手动」四种生效方式、支持嵌套目录与导入 AGENTS.md，并有独立的「规则与记忆」设置（[docs.trae.ai/ide/rules](https://docs.trae.ai/ide/rules)）。
- **差距类型**：**半成品**（有上下文块可视化与项目记忆，但缺压缩与可编程规则）。
- **实际影响**：长会话到一定程度会撞上下文窗口（模型侧报错或行为漂移）；用户反复交代的偏好无法沉淀；「项目规则/写作规范/单位约定」只能每次手写进提示词。
- **补齐方向**：① 自动摘要（保留最近 N 轮原文 + 结构化摘要 + 关键引用）；② 规则文件发现（工作区根 + 子目录 + 全局），带入可审计的「本轮注入了哪些规则」；③ 预算从字符改为 token，并按模型真实上下文窗口配置（目前 `ModelProfile.contextWindowTokens` 硬编码 64k/128k，AgentModels L168-L177）。
- **工作量**：**M**。
- **把握程度**：现状 A 级确定；对方 B 级确定。

---

### P1-6 权限审批粒度太粗，「自动审批」等于全放行

- **现状与证据（A 级）**：审批模式只有 `manual` 与「非 manual」；非 manual 时浏览器导航/点击/输入自动批准（AgentRuntime L1043-L1053）、数据集分析与分子描述符自动批准（L1342-L1352）、笔记写入自动批准（L1383-L1393）。代码注释自述「full 不提供任意 shell 权限」（L59-L60），说明设计上只有一个粗略开关。UI 只有「手动审批 / 自动审批」两项（[CodexConversationColumn.swift](file:///Users/cooper/📃文件库/🛠%20项目/blender工程/ResearchOS/Sources/ResearchOS/App/CodexConversationColumn.swift) L561-L566）。设置页承认「当前固定脚本仍是本机进程，不是强隔离；可访问当前用户有权读取的文件」（[LabCrewSettingsView.swift](file:///Users/cooper/📃文件库/🛠%20项目/blender工程/ResearchOS/Sources/ResearchOS/App/LabCrewSettingsView.swift) L596）。
- **对方能力与出处（B 级）**：Codex 把「沙箱能力」与「审批时机」拆成两个正交维度（`sandbox_mode` × `approval_policy`），支持 `untrusted`、granular（sandbox / rules / MCP / request_permissions / skill 分别开关）、`auto_review` 复审代理（fail closed）、网络域名 allow/deny、受保护路径（`.git`、`.codex` 等强制只读）（[Agent approvals & security](https://developers.openai.com/codex/agent-approvals-security)）；Trae 在每个自定义智能体上显式勾选可用工具（含终端与文件系统），能力边界由配置决定（[docs.trae.ai/ide/agent](https://docs.trae.ai/ide/agent)）。
- **差距类型**：**半成品**。
- **实际影响**：一旦用户为了省事开「自动审批」，浏览器操作与写笔记也一并放行，敏感项目不敢用；反过来「手动」又让每个小步骤都打断，长任务体验差。企业/合规场景缺可解释的授权矩阵。
- **补齐方向**：引入「能力 × 作用域」矩阵（读文件 / 写文件 / 执行命令 / 联网 / 浏览器 / 外部工具 × 当前工作区 / 指定目录 / 全局），每个格点三态（允许 / 需确认 / 禁止）；危险动作（删除、覆盖、提交、外发数据）始终二次确认；把审批记录接到已有审计（`AgentEventSanitizer`/`agentStore.record`）。
- **工作量**：**M**。
- **把握程度**：现状 A 级确定；Codex 矩阵 B 级确定。

---

### P1-7 中断与恢复：半轮直接丢弃，跨进程无法接力

- **现状与证据（A 级）**：异常退出/切换工作区后，恢复策略是「裁剪回最后一条 user 消息」，把其后的 assistant/tool 消息全部删除（[InterruptedTurnRecovery.swift](file:///Users/cooper/📃文件库/🛠%20项目/blender工程/ResearchOS/Sources/ResearchOS/Agent/InterruptedTurnRecovery.swift) L9-L16）；会话停止时清理未执行操作（AgentRuntime L487-L519、L527-L544）。Mission 侧有 checkpoint，但语义只有「提交材料并继续 / 停止」，另有「重跑失败节点」（[WorkflowExecution.swift](file:///Users/cooper/📃文件库/🛠%20项目/blender工程/ResearchOS/Sources/ResearchOS/Workflow/WorkflowExecution.swift) L51、L329、L522-L570）。说明书也承认「崩溃后已保存的文件、事件和项目记忆保留；流式输出与进程内等待状态不能完全还原」（[Aetheris-说明书.md](file:///Users/cooper/📃文件库/🛠%20项目/blender工程/ResearchOS/Aetheris-说明书.md) L163）。
- **对方能力与出处（B 级）**：Codex `resume` 保留 transcript、plan history、approvals，`codex exec resume` 也可续；云端任务可从本地会话带上上下文继续并回本地完成（[CLI features](https://developers.openai.com/codex/cli/features)、[IDE features](https://developers.openai.com/codex/ide/features)）。
- **差距类型**：**半成品**。
- **影响**：一次 8 步任务在第 7 步被打断，前 6 步工具结果全部丢弃、需重新花 token；长任务无法跨重启/跨设备接力。
- **补齐方向**：在 `AgentRunEvent`/`AgentRunHistory` 已有的逐事件落盘基础上，增加「回合级检查点」（已完成工具调用 + 结果哈希 + 计划进度），恢复时从最后一个安全点继续；恢复前校验文件是否被外部改动。
- **工作量**：**M–L**。
- **把握程度**：现状 A 级确定；对方 B 级确定。

---

### P1-8 产物预览与交付闭环断裂

- **现状与证据（A 级）**：右侧「文件」面板只能 `NSWorkspace.open` 或「在 Finder 中显示」（[MissionWorkspacePanel.swift](file:///Users/cooper/📃文件库/🛠%20项目/blender工程/ResearchOS/Sources/ResearchOS/App/MissionWorkspacePanel.swift) L641-L700）；「代码变更」面板实际只是 `code/` 目录的文件列表，**不是 diff**（同文件 L281-L287）。应用内唯一像预览的是独立 Finder 应用的 QuickLook 浮层（[FinderQuickLook.swift](file:///Users/cooper/📃文件库/🛠%20项目/blender工程/ResearchOS/Sources/ResearchOS/Apps/FinderQuickLook.swift) L5）。导出能力本身不弱：Markdown / HTML / TeX / PDF（需环境）/ PPTX（需 `python-pptx`）/ Keynote（需本机）/ 归档 ZIP（[MissionExporter.swift](file:///Users/cooper/📃文件库/🛠%20项目/blender工程/ResearchOS/Sources/ResearchOS/Mission/MissionExporter.swift) L100-L140；说明书 L101）。
- **对方能力与出处（B 级）**：Trae 内置工具含「预览：在生成可预览的前端结果后提供预览入口」（[docs.trae.ai/ide/agent](https://docs.trae.ai/ide/agent)）；Codex 在编辑器内直接展示 diff 并「应用/预览变更」（[IDE features](https://developers.openai.com/codex/ide/features)）；豆包强调生成文档/表格/PPT/网页/系统这类可直接消费的产物（[下载豆包电脑版](https://www.doubao.com/download/desktop)）。
- **差距类型**：**体验差距**（能力有，但每次都要跳出应用）。
- **实际影响**：报告、图表、CSV、PPT 生成后无法在会话里看，用户要在外部 App 之间来回切换；对话里也没有「产物卡片」，回看历史时找不到文件。
- **补齐方向**：内置 Markdown / CSV 表格 / 图片 / HTML 轻量预览；把导出结果以 artifact 卡片挂回对话消息（现在 artifact 只存在于右侧面板与 `Manifests`）；补 diff 视图（依赖 P0-1 的变更集）。
- **工作量**：**M**。
- **把握程度**：现状 A 级确定；对方 B 级确定。

---

### P1-9 数据分析能力被固定脚本锁死

- **现状与证据（A 级）**：可执行的统计只有 `ExecutionScripts/analyze_dataset.py`——协议写死「`analyze_dataset.py [csv|tsv] [max-rows]`，数据从 stdin 读、JSON 从 stdout 出，不接受任何输入输出路径，也不执行任何代码」，内容为缺失值/数值描述统计/单张图（[analyze_dataset.py](file:///Users/cooper/📃文件库/🛠%20项目/blender工程/ResearchOS/ExecutionScripts/analyze_dataset.py) L1-L10、L74-L130）；另一条是 RDKit 分子描述符。数据集导入只解析 CSV/TSV（[WorkspaceStore.swift](file:///Users/cooper/📃文件库/🛠%20项目/blender工程/ResearchOS/Sources/ResearchOS/Services/WorkspaceStore.swift) L414-L450）。无 Excel、无多表关联、无假设检验/回归/建模/时间序列，模型也不能提交自己的分析脚本。
- **对方能力与出处（B 级）**：豆包电脑版「智能处理 Excel 数据」，官网功能面含「数据分析」（[下载豆包电脑版](https://www.doubao.com/download/desktop)、[豆包官网](https://www.doubao.com/)）；Trae/Codex 走的是「写代码 + 终端执行」的通用路径（[docs.trae.ai/ide/agent](https://docs.trae.ai/ide/agent)；[Agent approvals & security](https://developers.openai.com/codex/agent-approvals-security)）。
- **差距类型**：**架构限制**（能力由固定脚本枚举，而非通用计算）。
- **实际影响**：t 检验、ANOVA、回归、混合模型、生存分析、清洗规则、批量重命名等都要用户自己在外部算完再贴进来；「实验流程设计」「解题」无法用数据自验。
- **补齐方向**：不新增一堆统计工具，而是解决 P0-2（exec）+ 数据分析模板：把 pandas/scipy/statsmodels 常用流程做成可审批的脚本模板，产物登记为标准 artifact 并附方法/参数/版本；Excel 先做只读导入。
- **工作量**：**M**（强依赖 P0-2）。
- **把握程度**：现状 A 级确定；豆包「Excel/数据分析」B 级（官方措辞较笼统，具体统计深度**未公开，C 级不推断**）。

---

### P1-10 多模态输入完全缺失

- **现状与证据（A 级）**：模型能力枚举里虽有 `vision`（[AgentModels.swift](file:///Users/cooper/📃文件库/🛠%20项目/blender工程/ResearchOS/Sources/ResearchOS/Agent/AgentModels.swift) L131-L145），但请求组装全程只有文本：`ModelWireMessage` 只有 `content: String?`（同文件 L379-L387），`ModelClients.swift` 中无 `image_url` / `base64` 图像载荷。输入框的资源选择只有论文与数据集（[CodexConversationColumn.swift](file:///Users/cooper/📃文件库/🛠%20项目/blender工程/ResearchOS/Sources/ResearchOS/App/CodexConversationColumn.swift) L595-L605）。
- **对方能力与出处（B 级）**：Codex 支持把截图/设计稿拖入或粘贴进输入框，CLI `-i screenshot.png`，并支持图片生成（[IDE features](https://developers.openai.com/codex/ide/features)、[CLI features](https://developers.openai.com/codex/cli/features)）；豆包支持「截图提问」「图像生成/理解」「共享应用或屏幕」，官网功能列表含「记录会议」「共享应用或屏幕」（[豆包官网](https://www.doubao.com/)、[豆包隐私政策](https://www.doubao.com/legal/privacy) 中关于屏幕共享截图的说明）；方舟文档确认豆包模型支持「图片理解」（[豆包大模型 1.8](https://www.volcengine.com/docs/82379/2123228)）。
- **差距类型**：**完全缺失**。
- **实际影响**：实验图、仪器截图、论文图表、手写公式、报错截图都无法直接作为输入，用户只能手打描述，科研答疑与解题质量显著受限。
- **补齐方向**：输入框支持粘贴/拖入图片 → 按 provider 组装两种多模态消息（OpenAI `image_url` / Anthropic image block）→ 附件落盘到工作区并在上下文包登记 → 审批与脱敏（图片可能含隐私/未发表数据）。
- **工作量**：**M**。
- **把握程度**：现状 A 级确定；对方 B 级确定。

---

### P2-11 检索面窄：只有 Crossref 题录 + 受控浏览器，没有第一方联网搜索

- **现状与证据（A 级）**：文献检索固定走 Crossref，`User-Agent` 与端点写死，只返回题录、不下载 PDF（[LiteratureSearchClient.swift](file:///Users/cooper/📃文件库/🛠%20项目/blender工程/ResearchOS/Sources/ResearchOS/Services/LiteratureSearchClient.swift) L62-L80；工具描述 ResearchTools L51-L55）。网页访问只能通过任务浏览器工具（导航/快照/点击/输入/滚动/抽取题录），且每次导航或点击都要审批（AgentRuntime L951-L1033）。没有「搜索」工具：模型不能主动检索网页，只能检索 Crossref 或请求用户手动开浏览器。
- **对方能力与出处（B 级）**：Codex 内置第一方 `web_search`（默认缓存索引，可切 live/disabled，并提示 prompt injection 风险）（[IDE features](https://developers.openai.com/codex/ide/features)、[CLI features](https://developers.openai.com/codex/cli/features)）；Trae 内置「联网搜索：搜索和用户任务相关的网页内容」（[docs.trae.ai/ide/agent](https://docs.trae.ai/ide/agent)）；豆包官网功能面含「网页摘要」（[豆包官网](https://www.doubao.com/)）。
- **差距类型**：**体验差距 + 半成品**（能力存在但入口/覆盖面窄）。
- **实际影响**：科研答疑里「这个领域最近有什么新进展」类问题只能靠 Crossref 题录或用户手动搜索；无法覆盖 arXiv/PubMed/中文库/厂商文档/标准页面。
- **补齐方向**：先加「web_search 工具」并强制引用可追溯链接（与现有 Citation 体系打通），再逐步加 arXiv/PubMed/Semantic Scholar；保留「聊天不默认联网」的现状约束。
- **工作量**：**M**。
- **把握程度**：现状 A 级确定；对方 B 级确定。

---

### P2-12 没有 Git / 版本控制 / 代码审阅

- **现状与证据（A 级）**：全仓库无 Git 集成（唯一出现是提示用户「请勿把该目录提交到 git」，ModelSettingsView L440）；无 diff、无 worktree、无提交、无代码审阅流程。稿件/数据的版本语义目前只在 Paper 领域模型里规划（`ArtifactVersion` 等，见 [开发.md](file:///Users/cooper/📃文件库/🛠%20项目/blender工程/ResearchOS/开发.md) L236-L245），尚未落到普通工作流。
- **对方能力与出处（B 级）**：Codex `/review` 支持对 base 分支、未提交变更、指定 commit 做专项审阅，云端任务可产出 PR（[CLI features](https://developers.openai.com/codex/cli/features)、[Codex web](https://developers.openai.com/codex/cloud/)）；Trae 有「源代码管理」面板，并支持为提交信息配置规则（`scene: git_message`）（[docs.trae.ai/ide/rules](https://docs.trae.ai/ide/rules)）。
- **差距类型**：**完全缺失**。
- **实际影响**：改了文件无法一键回滚；无法在提交前自查；团队协作只能靠外部 Git 客户端。
- **补齐方向**：先只读（`status` / `diff` / `log`）并作为上下文注入，再做「提交需审批」「回滚到指定点需二次确认」；数据/稿件版本可复用同一套快照语义。
- **工作量**：**M**（只读）→ **L**（写入与回滚）。
- **把握程度**：现状 A 级确定；对方 B 级确定。

---

### P2-13 没有定时/自动化，也没有云端后台任务

- **现状与证据（A 级）**：侧栏「自动化」按钮显示「即将开放」，点击只弹能力边界说明（[CodexSidebar.swift](file:///Users/cooper/📃文件库/🛠%20项目/blender工程/ResearchOS/Sources/ResearchOS/App/CodexSidebar.swift) L81-L91）。无定时器、无队列、无后台任务调度（Mission 也是前台 `Task` 驱动，切换工作区会中断，AgentRuntime L408-L411）。
- **对方能力与出处（B 级）**：Codex cloud 支持后台并行的云端任务、可从 IDE/CLI 发起并回本地应用结果（[Codex web](https://developers.openai.com/codex/cloud/)、[IDE features](https://developers.openai.com/codex/ide/features)）。Trae/豆包的官方页面对「定时任务」**没有明确说明**（**C 级：不推断**）。
- **差距类型**：**完全缺失**（对 Aetheris 自身；对标方仅 Codex 有明确公开能力）。
- **实际影响**：不能「夜里跑完这批数据」「每周更新一次文献清单」；长任务必须保持应用在前台。
- **补齐方向**：先做「本地队列 + 后台续跑」（与 P1-7 检查点共用机制），再做定时触发与通知。
- **工作量**：**L**。
- **把握程度**：现状 A 级确定；Codex 云任务 B 级确定；Trae/豆包此项**未公开，C 级**。

---

### P2-14 上下文引用语法缺失：没有 `@文件`、`#文档`、规则引用

- **现状与证据（A 级）**：上下文只能通过「资料 N」菜单勾选项目内的论文与数据集（[CodexConversationColumn.swift](file:///Users/cooper/📃文件库/🛠%20项目/blender工程/ResearchOS/Sources/ResearchOS/App/CodexConversationColumn.swift) L595-L605），`AgentContext` 也只承载 `paperIDs` / `datasetIDs` / 画布引用（[ResearchTools.swift](file:///Users/cooper/📃文件库/🛠%20项目/blender工程/ResearchOS/Sources/ResearchOS/Agent/ResearchTools.swift) L277-L289）。输入框没有路径补全、没有 `@` 触发、没有 `@Rule` 等价物。
- **对方能力与出处（B 级）**：Codex 输入框 `@` 打开工作区模糊文件搜索，`@example.tsx` 直接入上下文（[CLI features](https://developers.openai.com/codex/cli/features)、[IDE features](https://developers.openai.com/codex/ide/features)）；Trae 支持 `@Rule` 引用规则、`@智能体` 选择智能体（[docs.trae.ai/ide/rules](https://docs.trae.ai/ide/rules)、[docs.trae.ai/ide/agent](https://docs.trae.ai/ide/agent)）。
- **差距类型**：**完全缺失（交互层）**。
- **实际影响**：要引用某个具体文件/章节/规则，只能让 Agent 用工具去猜或自己贴文本，多一轮往返且不精确。
- **补齐方向**：需求同 P0-1（文件工具）+ P1-5（规则）；交互上补 `@` 文件索引与引用 chip，引用进入上下文包并可在「上下文组成」里看到来源。
- **工作量**：**M**。
- **把握程度**：现状 A 级确定；对方 B 级确定。

---

### P2-15 子代理/团队能力是未接线的半成品

- **现状与证据（A 级）**：`AgentRuntime` 里有完整的团队编排（`sendTeam`、`runTeamLoop`：召集人规划 → 成员依次执行 → 召集人汇总；@ 提及分支），代码量约 100 行（[AgentRuntime.swift](file:///Users/cooper/📃文件库/🛠%20项目/blender工程/ResearchOS/Sources/ResearchOS/Agent/AgentRuntime.swift) L202-L225、L849-L947），`AgentTeamViews.swift` 也有视图；但**仓库内没有任何地方实例化团队视图或调用 `sendTeam`**（检索仅命中 AgentStore 的内部引用），R4 计划本身也写明「移除侧栏 Agent 团体、群聊/@入口与 `sendTeam` 产品调用」（[R4 tasks.md](file:///Users/cooper/📃文件库/🛠%20项目/blender工程/ResearchOS/.trae/specs/2026-12-13-r4-autonomous-research-delivery/tasks.md) Task 1）。
- **对方能力与出处（B 级）**：Codex Subagents 可并行分担任务（[CLI features](https://developers.openai.com/codex/cli/features)）；Trae 主 Agent 可调用子智能体，子智能体拥有独立上下文，内置 Search 子智能体（[docs.trae.ai/ide/built-in-agent](https://docs.trae.ai/ide/built-in-agent)）。
- **差距类型**：**半成品（无 UI 的死代码）+ 架构限制**。
- **实际影响**：长上下文任务无法分治；多视角调研（方法/统计/写作分别审）只能串行塞进同一条对话。
- **补齐方向**：先做决策——若保留，需要独立上下文、结果回传协议、并发上限与成本上限；若不做，应删除死代码避免维护负担（当前 R4 的意图是后者）。
- **工作量**：**M**（接入）或 **S**（清理）。
- **把握程度**：现状 A 级确定（无 UI 调用点可代码证实）；对方 B 级确定。

---

### P2-16 快捷键与命令面板几乎为零

- **现状与证据（A 级）**：全仓库 `keyboardShortcut` 约二十余处，集中在对话框确认/取消、`⌘,` 设置、`⌘↵` 发送、`Esc` 关闭（例如 [ResearchOSApp.swift](file:///Users/cooper/📃文件库/🛠%20项目/blender工程/ResearchOS/Sources/ResearchOS/App/ResearchOSApp.swift) L65、[CodexConversationColumn.swift](file:///Users/cooper/📃文件库/🛠%20项目/blender工程/ResearchOS/Sources/ResearchOS/App/CodexConversationColumn.swift) L652）。没有命令面板（⌘K 类）、没有会话/文件跳转、没有「回到上一条消息编辑」的键盘路径。
- **对方能力与出处（B 级）**：Codex 有 `/` 斜杠命令、`Ctrl+R` 历史搜索、`Esc Esc` 回退编辑并 fork、`Tab` 排队下一条输入、`!` 直接执行 shell（[CLI features](https://developers.openai.com/codex/cli/features)）；Trae 侧没有同等公开清单（**C 级，不推断**）。
- **差距类型**：**体验差距**。
- **实际影响**：重度使用时鼠标依赖重，长会话里改上一句要滚屏。
- **补齐方向**：命令面板 + 会话内消息跳转 + 编辑上一条并分叉（分叉数据结构已存在）。
- **工作量**：**S–M**。
- **把握程度**：现状 A 级确定；Codex 快捷键 B 级确定。

---

## 5. Aetheris 已有的相对优势（避免只列缺口）

这些点在三方公开资料里**没有被强调**，属于 Aetheris 的差异化资产，补齐差距时不应破坏：

1. **可追溯的证据链**：主张—来源—立场—核验状态矩阵（[EvidenceMatrix.swift](file:///Users/cooper/📃文件库/🛠%20项目/blender工程/ResearchOS/Sources/ResearchOS/Mission/EvidenceMatrix.swift)），且工具层拒绝模型伪造来源 ID（ResearchTools L129-L194 的引用只来自真实 PDF 文本）。
2. **审批与执行的强一致性**：审批恢复用 `conversationID + toolCallID + approvalID` 三重校验，避免陈旧卡片重放（AgentRuntime L430-L485）；停止时清理未执行操作（L487-L519）。
3. **工作区写入门与路径防护**：`WorkspaceWriteGate` 挂起后拒绝写入（AgentRuntime L170-L180），资源解析挡 `..`、绝对路径、符号链接逃逸（WorkspaceStore L110-L160）。
4. **密钥与日志脱敏**：Keychain 存 Key（[KeychainStore.swift](file:///Users/cooper/📃文件库/🛠%20项目/blender工程/ResearchOS/Sources/ResearchOS/Services/KeychainStore.swift)）；事件与上下文包统一脱敏（`AgentEventSanitizer`、`AgentContextPacket.redactingSecrets` L86-L111）。
5. **本地执行与成本可控**：本地模型网关（[LocalServerProcess.swift](file:///Users/cooper/📃文件库/🛠%20项目/blender工程/ResearchOS/Sources/ResearchOS/Services/LocalServerProcess.swift)）+ 计费/积分链路，可在不联网云端的情况下跑本地兼容模型。
6. **测试覆盖**：`Tests/ResearchOSTests` 下 32 个测试文件，覆盖审批、上下文包、恢复、沙箱、导出、并发编排等（可用于验证后续补齐不回归）。

---

## 6. 代码无法证实、需要产品决策的开放问题

以下问题**无法**从当前代码或官方资料得到确定答案，列出以免读者误读本报告：

1. **「ResearchOS 旧版」的口径**：本机只存在一套源码（见 §0）。若你指的是「产品改名前的同名发布包」，则 `ResearchOS` 目录 = 当前代码；若你手上有另一份更新的 Aetheris 代码，请给出路径，本报告需重跑。
2. **豆包的内部机制**：上下文压缩、审批粒度、回滚、记忆、定时任务均**无官方公开文档**，本报告一律按 C 级处理，未做任何实现级推断。
3. **Trae 的回退/检查点与定时自动化**：本轮只在其「规则」「智能体」「MCP」官方页确认了工具面与规则面，未找到关于 checkpoint/rollback 与定时任务的官方说明，故未列入对比结论。
4. **R5 设置页与「需要我/任务监控/记忆/归档」等页面**：`spec/tasks` 已写好但状态为 `pending`（[R5 tasks.md](file:///Users/cooper/📃文件库/🛠%20项目/blender工程/ResearchOS/.trae/specs/2026-12-14-r5-conversation-preview-delivery-settings/tasks.md) Task 1–4），属于**未实施规划**，不能算现状能力，也不能算差距结论的既成事实。
5. **Paper 论文生命周期（29 节点）**：仅存在于设计文档与领域模型规划中（开发.md §3、§5），当前代码没有 `PaperStore`/`PaperLifecycleEngine` 实现；本报告不把它计为已实现能力。

---

## 7. 建议补齐顺序（按依赖关系，不按宣传优先级）

1. **第一批（决定产品性质）**：P0-1 文件读写编辑 + P0-2 受限 exec。两者共用「工作区写门 + 审批 + diff」，一起做成本最低；做完后 P1-9 数据分析与 P1-8 预览才有意义。
2. **第二批（决定可用性）**：P1-5 上下文压缩与规则文件 + P0-4 对话内计划对象 + P1-7 检查点恢复。这三项共同解决「长任务跑不完、跑完也接不上」。
3. **第三批（决定安全性）**：P1-6 权限矩阵 + P0-3 MCP（MCP 必须建立在权限矩阵之上，否则外部工具无法安全接入）。
4. **第四批（体验与生态）**：P1-10 多模态、P1-8 预览、P2-11 检索面、P2-12 Git、P2-14 `@` 引用、P2-16 快捷键；P2-13 定时任务最后做（依赖后台续跑）。
5. **P2-15** 建议先做决策（清理或接入），不要长期悬空。

---

## 8. 附录

### 8.1 证据文件索引（均为本轮只读查阅）

- [Package.swift](file:///Users/cooper/📃文件库/🛠%20项目/blender工程/ResearchOS/Package.swift)、[build.sh](file:///Users/cooper/📃文件库/🛠%20项目/blender工程/ResearchOS/build.sh)
- [开发.md](file:///Users/cooper/📃文件库/🛠%20项目/blender工程/ResearchOS/开发.md)、[Aetheris-说明书.md](file:///Users/cooper/📃文件库/🛠%20项目/blender工程/ResearchOS/Aetheris-说明书.md)
- Agent：[AgentRuntime.swift](file:///Users/cooper/📃文件库/🛠%20项目/blender工程/ResearchOS/Sources/ResearchOS/Agent/AgentRuntime.swift)、[AgentModels.swift](file:///Users/cooper/📃文件库/🛠%20项目/blender工程/ResearchOS/Sources/ResearchOS/Agent/AgentModels.swift)、[ResearchTools.swift](file:///Users/cooper/📃文件库/🛠%20项目/blender工程/ResearchOS/Sources/ResearchOS/Agent/ResearchTools.swift)、[AgentContextPacket.swift](file:///Users/cooper/📃文件库/🛠%20项目/blender工程/ResearchOS/Sources/ResearchOS/Agent/AgentContextPacket.swift)、[InterruptedTurnRecovery.swift](file:///Users/cooper/📃文件库/🛠%20项目/blender工程/ResearchOS/Sources/ResearchOS/Agent/InterruptedTurnRecovery.swift)、[ModelClients.swift](file:///Users/cooper/📃文件库/🛠%20项目/blender工程/ResearchOS/Sources/ResearchOS/Agent/ModelClients.swift)
- Mission / Workflow：[MissionCodeRunner.swift](file:///Users/cooper/📃文件库/🛠%20项目/blender工程/ResearchOS/Sources/ResearchOS/Mission/MissionCodeRunner.swift)、[MissionNodes.swift](file:///Users/cooper/📃文件库/🛠%20项目/blender工程/ResearchOS/Sources/ResearchOS/Mission/MissionNodes.swift)、[MissionExporter.swift](file:///Users/cooper/📃文件库/🛠%20项目/blender工程/ResearchOS/Sources/ResearchOS/Mission/MissionExporter.swift)、[WorkflowNodeRegistry.swift](file:///Users/cooper/📃文件库/🛠%20项目/blender工程/ResearchOS/Sources/ResearchOS/Workflow/WorkflowNodeRegistry.swift)、[WorkflowExecution.swift](file:///Users/cooper/📃文件库/🛠%20项目/blender工程/ResearchOS/Sources/ResearchOS/Workflow/WorkflowExecution.swift)、[WorkflowDelivery.swift](file:///Users/cooper/📃文件库/🛠%20项目/blender工程/ResearchOS/Sources/ResearchOS/Workflow/WorkflowDelivery.swift)
- UI：[MissionWorkspacePanel.swift](file:///Users/cooper/📃文件库/🛠%20项目/blender工程/ResearchOS/Sources/ResearchOS/App/MissionWorkspacePanel.swift)、[CodexConversationColumn.swift](file:///Users/cooper/📃文件库/🛠%20项目/blender工程/ResearchOS/Sources/ResearchOS/App/CodexConversationColumn.swift)、[CodexSidebar.swift](file:///Users/cooper/📃文件库/🛠%20项目/blender工程/ResearchOS/Sources/ResearchOS/App/CodexSidebar.swift)、[LabCrewSettingsView.swift](file:///Users/cooper/📃文件库/🛠%20项目/blender工程/ResearchOS/Sources/ResearchOS/App/LabCrewSettingsView.swift)、[FinderQuickLook.swift](file:///Users/cooper/📃文件库/🛠%20项目/blender工程/ResearchOS/Sources/ResearchOS/Apps/FinderQuickLook.swift)
- 服务：[WorkspaceStore.swift](file:///Users/cooper/📃文件库/🛠%20项目/blender工程/ResearchOS/Sources/ResearchOS/Services/WorkspaceStore.swift)、[LiteratureSearchClient.swift](file:///Users/cooper/📃文件库/🛠%20项目/blender工程/ResearchOS/Sources/ResearchOS/Services/LiteratureSearchClient.swift)、[LocalServerProcess.swift](file:///Users/cooper/📃文件库/🛠%20项目/blender工程/ResearchOS/Sources/ResearchOS/Services/LocalServerProcess.swift)、[analyze_dataset.py](file:///Users/cooper/📃文件库/🛠%20项目/blender工程/ResearchOS/ExecutionScripts/analyze_dataset.py)
- 规格（用于区分「规划」与「现状」）：`.trae/specs/` 下 R4、R5 的 `spec.md` / `tasks.md`

### 8.2 官方来源清单

- OpenAI Codex：[Agent approvals & security](https://developers.openai.com/codex/agent-approvals-security)、[Local config](https://developers.openai.com/codex/local-config)、[CLI features](https://developers.openai.com/codex/cli/features)、[IDE features](https://developers.openai.com/codex/ide/features)、[AGENTS.md](https://developers.openai.com/codex/guides/agents-md)、[Codex web](https://developers.openai.com/codex/cloud/)
- Trae：[内置智能体 Agent](https://docs.trae.ai/ide/built-in-agent)、[创建并管理自定义智能体](https://docs.trae.ai/ide/agent)、[模型上下文协议 MCP](https://docs.trae.ai/ide/model-context-protocol)、[规则](https://docs.trae.ai/ide/rules)
- 豆包 / 火山引擎：[下载豆包电脑版](https://www.doubao.com/download/desktop)、[豆包官网](https://www.doubao.com/)、[豆包隐私政策（屏幕共享截图说明）](https://www.doubao.com/legal/privacy)、[Function Calling](https://www.volcengine.com/docs/82379/1262342)、[豆包大模型 1.8](https://www.volcengine.com/docs/82379/2123228)

### 8.3 本轮未做的事

- 未修改 `ResearchOS/` 下任何文件（含并行会话正在编辑的 UI / 安全 / 功能文件）；本报告写在仓库外的项目根目录。
- 未运行本地构建、未发起真实付费模型任务、未部署、未提交。
- 未对豆包做任何未公开实现的推断；未把 R4/R5 规划项当作现状能力。
