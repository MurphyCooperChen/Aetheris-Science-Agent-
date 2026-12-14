# Aetheris Agent 能力与 Codex / Trae 对标：代码级审计

> 审计对象：`MurphyCooperChen/Aetheris-Science-Agent-`，分支 `trae/agent-34cfef872b81460a`，基线提交 `2207098`（2026-12-14 22:35，仓库为单提交交接快照）。
> 审计方式：**只读静态审计**。Linux 环境无法编译 SwiftUI/AppKit 应用，未执行 `swift build` / `swift test`；测试规模以源码 `func test` 计数为 466 项，与 `开发.md` 记录一致。
> 结论口径：`已具备` = 端到端可用且有护栏；`部分具备` = 有真实实现但存在能力缺口或入口不可达；`缺失` = 无运行时代码。

---

## 0. 三问速答

| 问题 | 结论 | 一句话理由 |
|---|---|---|
| 普通对话与工作模式是否具备完整的 Codex / Trae 功能？ | **否（部分具备）** | 对话/流式/工具/审批/沙箱内核真实可用，但 MCP、Git/Worktree、Hooks、多 Agent 入口、上下文压缩、代码呈现等“工作台级”能力缺失或未接线。 |
| 浏览器操控是否已经做？ | **部分具备** | 有 WKWebView + 固定脚本的快照/点击/输入/滚动/题录提取，但**只在 Mission 面板挂载时可用**，普通对话调用必然 `noWebView`；且无截图、多标签、下载、任意 JS。 |
| 画布能否让 Agent 理解、编排并接受人类注入？ | **部分具备（双向都只通了一半）** | 人类可把节点输出“引用到对话”、可把聊天文本落成 `text_input` 节点；Mission 的 LLM 计划会自动生成画布图；但 Agent **没有读写画布的工具有**，无法自动读图结构、也无法把自己的计划写回普通画布；画布注释（annotation）完全不进入执行。 |

**阻断性结论**：不存在“应用无法启动/数据必然损坏”级缺陷；但存在 **1 项能力级阻断**（普通对话浏览器工具暴露却无 WebView 宿主）、**1 项长期运行阻断**（无上下文压缩，长会话必然触发上游上下文溢出）、**1 项产品级死代码**（Agent 团体 UI 与 `sendTeam` 未接线）。详见第 5 节。

---

## 1. 审计范围与仓库事实

- macOS 14+、SwiftPM 单可执行 target，零第三方依赖：[Package.swift](file:///workspace/Aetheris-Science-Agent-5d30tzak/Package.swift#L1-L20)
- 应用版本 0.7.0 build 11，dev 渠道：[Info.plist](file:///workspace/Aetheris-Science-Agent-5d30tzak/Resources/Info.plist#L21-L34)
- 入口只有 `CodexWorkspaceView`，`AgentWorkspaceView` 为遗留未用：[ResearchOSApp.swift](file:///workspace/Aetheris-Science-Agent-5d30tzak/Sources/ResearchOS/App/ResearchOSApp.swift#L20-L30)
- 四类主模式：对话 / 画布 / 并排 / 运行记录：[CodexWorkspaceView.swift](file:///workspace/Aetheris-Science-Agent-5d30tzak/Sources/ResearchOS/App/CodexWorkspaceView.swift#L4-L11)
- 仓库自述的“未开放”清单共 **86 条 `soon(...)`**、**131 条 `read(...)`**：[SettingsCatalog.swift](file:///workspace/Aetheris-Science-Agent-5d30tzak/Sources/ResearchOS/App/SettingsCatalog.swift)
- 仓库自述“AGENTS.md、自动上下文压缩、回合级检查点仍属后续批次”：[Aetheris-说明书.md](file:///workspace/Aetheris-Science-Agent-5d30tzak/Aetheris-说明书.md#L154)
- 仓库自述“普通对话逐工具循环尚未切换为自动并行”：[Aetheris-说明书.md](file:///workspace/Aetheris-Science-Agent-5d30tzak/Aetheris-说明书.md#L141)、[开发.md](file:///workspace/Aetheris-Science-Agent-5d30tzak/开发.md#L406-L409)

---

## 2. 能力矩阵（15 维）

| # | 维度 | 判断 | 关键证据（文件:行） | 与 Codex / Trae 的差距 |
|---|---|---|---|---|
| 1 | 对话与流式输出 | **部分具备** | SSE 逐 token 回写：`streamTurn` + `onText` [AgentRuntime.swift](file:///workspace/Aetheris-Science-Agent-5d30tzak/Sources/ResearchOS/Agent/AgentRuntime.swift#L614-L620)；OpenAI 兼容流解析 [ModelClients.swift](file:///workspace/Aetheris-Science-Agent-5d30tzak/Sources/ResearchOS/Agent/ModelClients.swift#L460-L501)；取消/保留半截输出 [AgentRuntime.swift](file:///workspace/Aetheris-Science-Agent-5d30tzak/Sources/ResearchOS/Agent/AgentRuntime.swift#L1983-L1995)；断点恢复 [InterruptedTurnRecovery.swift](file:///workspace/Aetheris-Science-Agent-5d30tzak/Sources/ResearchOS/Agent/InterruptedTurnRecovery.swift#L8-L40) | 正文只做 **inline-only Markdown**，无标题/列表/代码块/表格/语法高亮：[CitationText.swift](file:///workspace/Aetheris-Science-Agent-5d30tzak/Sources/ResearchOS/Agent/CitationText.swift#L89-L92)；diff 仅等宽纯文本 [CodexConversationColumn.swift](file:///workspace/Aetheris-Science-Agent-5d30tzak/Sources/ResearchOS/App/CodexConversationColumn.swift#L1187-L1193)；无图片输入、无 `@文件`、无自定义斜杠命令（仅 `/research` 触发 Mission）[MissionModels.swift](file:///workspace/Aetheris-Science-Agent-5d30tzak/Sources/ResearchOS/Mission/MissionModels.swift#L184) |
| 2 | 工具调用与并行 | **部分具备** | 23 个工具（7 研究 + 9 工作区 + 6 浏览器 + 笔记）：[ResearchTools.swift](file:///workspace/Aetheris-Science-Agent-5d30tzak/Sources/ResearchOS/Agent/ResearchTools.swift#L27-L71)、[ResearchTools.swift](file:///workspace/Aetheris-Science-Agent-5d30tzak/Sources/ResearchOS/Agent/ResearchTools.swift#L372-L419)、[BrowserAgentTools.swift](file:///workspace/Aetheris-Science-Agent-5d30tzak/Sources/ResearchOS/Browser/BrowserAgentTools.swift#L4-L11)；工具调用循环 **[串行 for]** [AgentRuntime.swift](file:///workspace/Aetheris-Science-Agent-5d30tzak/Sources/ResearchOS/Agent/AgentRuntime.swift#L670-L948)；DAG 并行调度器只被测试引用 [AgentDAGScheduler.swift](file:///workspace/Aetheris-Science-Agent-5d30tzak/Sources/ResearchOS/Agent/AgentDAGScheduler.swift#L50-L104) | ⚠️ Codex/Trae 在多工具回合是否并发执行，公开资料未逐条说明；但**本仓库普通对话确定无并行**，并行只存在于 Mission/Workflow 节点层 [WorkflowExecution.swift](file:///workspace/Aetheris-Science-Agent-5d30tzak/Sources/ResearchOS/Workflow/WorkflowExecution.swift#L686-L707) |
| 3 | 文件读写与编辑护栏 | **已具备（有少量缺口）** | 工作区相对路径 + 拒绝绝对路径/`..` [AgentWorkspaceTools.swift](file:///workspace/Aetheris-Science-Agent-5d30tzak/Sources/ResearchOS/Agent/AgentWorkspaceTools.swift#L351-L370)；符号链接逃逸校验 [同文件](file:///workspace/Aetheris-Science-Agent-5d30tzak/Sources/ResearchOS/Agent/AgentWorkspaceTools.swift#L372-L391)；内部 Store 文件/目录保留 [同文件](file:///workspace/Aetheris-Science-Agent-5d30tzak/Sources/ResearchOS/Agent/AgentWorkspaceTools.swift#L133-L139)；写前重算 SHA-256 防覆盖 [同文件](file:///workspace/Aetheris-Science-Agent-5d30tzak/Sources/ResearchOS/Agent/AgentWorkspaceTools.swift#L300-L319)；`@@` 精确补丁（拒绝模糊匹配）[同文件](file:///workspace/Aetheris-Science-Agent-5d30tzak/Sources/ResearchOS/Agent/AgentWorkspaceTools.swift#L471-L512) | 无“回滚已批准变更”按钮、无目录重命名/移动工具、无整文件撤销栈；与 Codex 的 `apply_patch` + 会话级 undo 相比少一层可逆性 |
| 4 | 命令执行沙箱 | **部分具备** | argv 白名单、无 shell 字符串 [AgentCommandRunner.swift](file:///workspace/Aetheris-Science-Agent-5d30tzak/Sources/ResearchOS/Agent/AgentCommandRunner.swift#L11-L17)、[同文件](file:///workspace/Aetheris-Science-Agent-5d30tzak/Sources/ResearchOS/Agent/AgentCommandRunner.swift#L27-L44)；git 只读子命令白名单 [同文件](file:///workspace/Aetheris-Science-Agent-5d30tzak/Sources/ResearchOS/Agent/AgentCommandRunner.swift#L45-L50)；`find` 禁 `-exec/-delete` [同文件](file:///workspace/Aetheris-Science-Agent-5d30tzak/Sources/ResearchOS/Agent/AgentCommandRunner.swift#L51-L65)；`sandbox-exec` + 断网 + 1–120s + 输出截断 + 进程组 kill [同文件](file:///workspace/Aetheris-Science-Agent-5d30tzak/Sources/ResearchOS/Agent/AgentCommandRunner.swift#L85-L193)；运行时强制 `networkAllowed: false` [AgentRuntime.swift](file:///workspace/Aetheris-Science-Agent-5d30tzak/Sources/ResearchOS/Agent/AgentRuntime.swift#L1615-L1623)；sandbox profile 默认 deny [MissionSandboxProfile.swift](file:///workspace/Aetheris-Science-Agent-5d30tzak/Sources/ResearchOS/Mission/MissionSandboxProfile.swift#L50-L101) | 沙箱授予 `(allow process*)`，白名单内的 `python3` 可再 `exec` 任意 `/bin/*`，**argv 白名单可被脚本内层绕过**（OS 沙箱仍限制文件/网络）；无交互式 PTY、无管道/环境变量；仓库自认“不是完整文件系统隔离”[开发.md](file:///workspace/Aetheris-Science-Agent-5d30tzak/开发.md#L409) |
| 5 | 权限审批 | **已具备** | 6 能力 × 工作区/子目录/全局 × allow/ask/deny [AgentPermissionPolicy.swift](file:///workspace/Aetheris-Science-Agent-5d30tzak/Sources/ResearchOS/Agent/AgentPermissionPolicy.swift#L5-L66)；最长前缀 + 同层 deny 优先 [同文件](file:///workspace/Aetheris-Science-Agent-5d30tzak/Sources/ResearchOS/Agent/AgentPermissionPolicy.swift#L207-L252)；写/命令/MCP 强制人工门 [同文件](file:///workspace/Aetheris-Science-Agent-5d30tzak/Sources/ResearchOS/Agent/AgentPermissionPolicy.swift#L193-L205)；严格 approvalID/toolCallID 双匹配 [AgentRuntime.swift](file:///workspace/Aetheris-Science-Agent-5d30tzak/Sources/ResearchOS/Agent/AgentRuntime.swift#L419-L463)；1000 条脱敏审计 [AgentPermissionPolicy.swift](file:///workspace/Aetheris-Science-Agent-5d30tzak/Sources/ResearchOS/Agent/AgentPermissionPolicy.swift#L254-L274) | 只有 `manual` / `automatic` 两档，**无 Codex 式 full-access/never**；且矩阵**只作用于普通对话**，Mission/Workflow 走另一套审批（两套语义）；浏览器导航/点击/输入/提交逐动作审批（`snapshot/scroll/extract` 属被动观察，默认可不打断 [AgentPermissionPolicy.swift](file:///workspace/Aetheris-Science-Agent-5d30tzak/Sources/ResearchOS/Agent/AgentPermissionPolicy.swift#L241-L247)） |
| 6 | 上下文压缩（“刚落地”） | **部分具备＝预算裁剪，不是压缩** | 预算随思考档位 12k–96k 字符 [AgentModels.swift](file:///workspace/Aetheris-Science-Agent-5d30tzak/Sources/ResearchOS/Agent/AgentModels.swift#L68-L88)；画布引用按共享预算裁剪并聚合“未注入”清单 [AgentContextPacket.swift](file:///workspace/Aetheris-Science-Agent-5d30tzak/Sources/ResearchOS/Agent/AgentContextPacket.swift#L171-L213)；截断标记 [同文件](file:///workspace/Aetheris-Science-Agent-5d30tzak/Sources/ResearchOS/Agent/AgentContextPacket.swift#L252-L259)；工具结果 24k 截断 [ResearchTools.swift](file:///workspace/Aetheris-Science-Agent-5d30tzak/Sources/ResearchOS/Agent/ResearchTools.swift#L368-L369)；资源预算（模型/工具/字符/墙钟）[AgentPlan.swift](file:///workspace/Aetheris-Science-Agent-5d30tzak/Sources/ResearchOS/Agent/AgentPlan.swift#L73-L88) | **没有对话摘要素/滑窗/工具结果淘汰**：每轮把 `conversation.messages` 全量重发 [AgentRuntime.swift](file:///workspace/Aetheris-Science-Agent-5d30tzak/Sources/ResearchOS/Agent/AgentRuntime.swift#L601-L605)；全仓无 `compaction`/摘要式压缩实现（仅 `PROJECT_MEMORY.md` 作接力）；超 720k 字符预算直接抛 `contextCharacters` 终止 [AgentPlan.swift](file:///workspace/Aetheris-Science-Agent-5d30tzak/Sources/ResearchOS/Agent/AgentPlan.swift#L255-L266)。Codex/Trae 会在接近窗口时自动压缩或裁剪历史，本仓库不会 |
| 7 | 记忆分层 | **部分具备** | 项目接力记忆 `PROJECT_MEMORY.md` 随 Mission 更新 [MissionMemory.swift](file:///workspace/Aetheris-Science-Agent-5d30tzak/Sources/ResearchOS/Mission/MissionMemory.swift#L5-L35)；Paper 记忆 [PaperMemory]；仅科研模式注入 [CodexWorkspaceView.swift](file:///workspace/Aetheris-Science-Agent-5d30tzak/Sources/ResearchOS/App/CodexWorkspaceView.swift#L1397-L1417)；上下文包块 `mission.project-memory` [AgentContextPacket.swift](file:///workspace/Aetheris-Science-Agent-5d30tzak/Sources/ResearchOS/Agent/AgentContextPacket.swift#L162-L169) | 无跨项目/用户级长期记忆（设置页自认“没有跨项目全局记忆后端”）[SettingsCatalog.swift](file:///workspace/Aetheris-Science-Agent-5d30tzak/Sources/ResearchOS/App/SettingsCatalog.swift#L419-L427)；无向量/语义检索、无记忆写入冲突合并；答疑模式默认不注入记忆 |
| 8 | 子代理与多 Agent | **部分具备（入口不可达）** | 团体模型 + @成员解析 + 召集人规划最多 4 步 [AgentTeam.swift](file:///workspace/Aetheris-Science-Agent-5d30tzak/Sources/ResearchOS/Agent/AgentTeam.swift#L99-L160)、[AgentRuntime.swift](file:///workspace/Aetheris-Science-Agent-5d30tzak/Sources/ResearchOS/Agent/AgentRuntime.swift#L963-L1064)；Mission 节点级并行 [WorkflowExecution.swift](file:///workspace/Aetheris-Science-Agent-5d30tzak/Sources/ResearchOS/Workflow/WorkflowExecution.swift#L686-L707) | `sendTeam` 无任何调用点，`AgentTeamManagerView` 只定义未挂载（`showingTeams` 传入但从未用于 sheet）[CodexWorkspaceView.swift](file:///workspace/Aetheris-Science-Agent-5d30tzak/Sources/ResearchOS/App/CodexWorkspaceView.swift#L1595-L1612)；无隔离子代理会话、无“委托/收回”工具；设置页把 `agents.create/teams.create` 标为未开放 [SettingsCatalog.swift](file:///workspace/Aetheris-Science-Agent-5d30tzak/Sources/ResearchOS/App/SettingsCatalog.swift#L461-L475) |
| 9 | 任务规划与 DAG | **部分具备** | 对话计划 ≤8 步、依赖/环校验、可编辑卡片、状态回写 [AgentPlan.swift](file:///workspace/Aetheris-Science-Agent-5d30tzak/Sources/ResearchOS/Agent/AgentPlan.swift#L90-L105)、[AgentRuntime.swift](file:///workspace/Aetheris-Science-Agent-5d30tzak/Sources/ResearchOS/Agent/AgentRuntime.swift#L1822-L1850)；`update_plan` 工具 [ResearchTools.swift](file:///workspace/Aetheris-Science-Agent-5d30tzak/Sources/ResearchOS/Agent/ResearchTools.swift#L113-L117)；Mission 由 LLM 产出 DAG JSON（≤14 任务）[MissionPlanner.swift](file:///workspace/Aetheris-Science-Agent-5d30tzak/Sources/ResearchOS/Mission/MissionPlanner.swift#L65-L77) | `AgentDAGScheduler` 未被 Runtime 使用（仅 `AgentDAGSchedulerTests`），因此对话层“计划”仍是**描述性清单 + 串行工具**，不是调度；无 Codex 的计划-执行分离/只读计划模式 |
| 10 | 画布与 Agent 双向交互 | **部分具备** | 见第 4 节专项 | 见第 4 节专项 |
| 11 | 浏览器操控 | **部分具备** | 见第 3 节专项 | 见第 3 节专项 |
| 12 | MCP 与插件 | **缺失** | 仅权限枚举占位 `case mcp` [AgentPermissionPolicy.swift](file:///workspace/Aetheris-Science-Agent-5d30tzak/Sources/ResearchOS/Agent/AgentPermissionPolicy.swift#L5-L11)，默认 deny [同文件](file:///workspace/Aetheris-Science-Agent-5d30tzak/Sources/ResearchOS/Agent/AgentPermissionPolicy.swift#L119-L130) | 设置页直说“没有完整 MCP 运行时与插件安装”[SettingsCatalog.swift](file:///workspace/Aetheris-Science-Agent-5d30tzak/Sources/ResearchOS/App/SettingsCatalog.swift#L673-L690)、[SettingsGenericPages.swift](file:///workspace/Aetheris-Science-Agent-5d30tzak/Sources/ResearchOS/App/SettingsGenericPages.swift#L326-L334)；无 JSON-RPC 客户端、无 stdio/SSE 传输、无工具发现、无 OAuth |
| 13 | Git / Worktree | **缺失** | 仅 `exec_command` 内 `git status/diff/log/show/rev-parse/ls-files` 只读 [AgentCommandRunner.swift](file:///workspace/Aetheris-Science-Agent-5d30tzak/Sources/ResearchOS/Agent/AgentCommandRunner.swift#L45-L50) | 无仓库感知、无分支/提交/推送、无 Worktree、无变更面板（“代码变更”面板读 Mission 产物而非 Git）[MissionWorkspacePanel.swift](file:///workspace/Aetheris-Science-Agent-5d30tzak/Sources/ResearchOS/App/MissionWorkspacePanel.swift#L6-L27)；设置页“当前没有 Git 集成”“没有 Worktree 管理后端”[SettingsCatalog.swift](file:///workspace/Aetheris-Science-Agent-5d30tzak/Sources/ResearchOS/App/SettingsCatalog.swift#L548-L566) |
| 14 | Hooks | **缺失（只读计数）** | 仅扫描 `hooks.json` / `.aetheris/hooks.json` 统计处理器数量 [LabCrewSettingsView.swift](file:///workspace/Aetheris-Science-Agent-5d30tzak/Sources/ResearchOS/App/LabCrewSettingsView.swift#L739-L768)；UI 明确“不会运行任何外部命令”[SettingsCatalog.swift](file:///workspace/Aetheris-Science-Agent-5d30tzak/Sources/ResearchOS/App/SettingsCatalog.swift#L479-L492) | 无 SessionStart/UserPromptSubmit/PostToolUse/Stop/PreCompact 事件分发，无超时/输出回注/失败策略 |
| 15 | 登录与更新 | **已具备（发布链路未验证）** | 邮箱注册/登录、设备密钥、单飞刷新、登出全部、吊销设备 [CloudSessionCoordinator.swift](file:///workspace/Aetheris-Science-Agent-5d30tzak/Sources/ResearchOS/Services/CloudSessionCoordinator.swift#L128-L330)；会话 AES-GCM 密封 + Keychain 主密钥 + 文件身份校验 [CloudSessionStore.swift](file:///workspace/Aetheris-Science-Agent-5d30tzak/Sources/ResearchOS/Services/CloudSessionStore.swift#L221-L395)；Worker 路由 `/v2/auth/*`、`/v1/credits/*`、`/v1/relay/chat/completions` [index.js](file:///workspace/Aetheris-Science-Agent-5d30tzak/Cloudflare/src/index.js#L124-L218)；更新清单 Ed25519 验签 + SHA-256 + 解压白名单 + 原子替换 [AppUpdateManager.swift](file:///workspace/Aetheris-Science-Agent-5d30tzak/Sources/ResearchOS/Services/AppUpdateManager.swift#L71-L122)、[同文件](file:///workspace/Aetheris-Science-Agent-5d30tzak/Sources/ResearchOS/Services/AppUpdateManager.swift#L435-L660) | 公开 key 硬编码在 Info.plist [Info.plist](file:///workspace/Aetheris-Science-Agent-5d30tzak/Resources/Info.plist#L35-L41)；feed 指向 `aetheris-updates.pages.dev`，Worker 只提供 admin 上传接口 [updates.js](file:///workspace/Aetheris-Science-Agent-5d30tzak/Cloudflare/src/updates.js#L63-L117)；ad-hoc 签名、未公证 [build.sh](file:///workspace/Aetheris-Science-Agent-5d30tzak/build.sh#L51-L54)；仓库自认“未部署云端或更新站”[开发.md](file:///workspace/Aetheris-Science-Agent-5d30tzak/开发.md#L409) |

---

## 2.5 普通对话 vs 科研工作模式：两种模式的真实边界

| 能力 | 普通对话（答疑） | 科研工作模式 / Mission | 证据 |
|---|---|---|---|
| 首条消息直接发送、自动建会话 | 有 | 有 | [CodexWorkspaceView.swift](file:///workspace/Aetheris-Science-Agent-5d30tzak/Sources/ResearchOS/App/CodexWorkspaceView.swift#L1328-L1376) |
| 工具循环 / 审批 / 文件 / 命令 | 有（9 个工作区工具） | 有（节点执行器另一套） | [ResearchTools.swift](file:///workspace/Aetheris-Science-Agent-5d30tzak/Sources/ResearchOS/Agent/ResearchTools.swift#L372-L419) |
| 计划 | `update_plan` ≤8 步 + 聊天计划卡（串行） | LLM 生成 DAG（≤14）→ 工作流，并行执行 | [AgentPlan.swift](file:///workspace/Aetheris-Science-Agent-5d30tzak/Sources/ResearchOS/Agent/AgentPlan.swift#L90-L105)、[MissionPlanner.swift](file:///workspace/Aetheris-Science-Agent-5d30tzak/Sources/ResearchOS/Mission/MissionPlanner.swift#L65-L77) |
| 右侧六栏（摘要/文件/浏览器/侧聊/变更/终端） | **无**（无 Mission 就不构造面板） | 有 | [MissionWorkspacePanel.swift](file:///workspace/Aetheris-Science-Agent-5d30tzak/Sources/ResearchOS/App/MissionWorkspacePanel.swift#L6-L27)、[CodexWorkspaceView.swift](file:///workspace/Aetheris-Science-Agent-5d30tzak/Sources/ResearchOS/App/CodexWorkspaceView.swift#L403-L427) |
| 浏览器工具 | **不可用**（无 WebView 宿主） | 可用（WKWebView + 审批） | 见第 3 节 |
| 画布 | 只能手工搭，Agent 看不到图 | Mission 自动成图，人类可改 | 见第 4 节 |
| 项目记忆注入 | 默认不注入 | 注入 `PROJECT_MEMORY.md` | [CodexWorkspaceView.swift](file:///workspace/Aetheris-Science-Agent-5d30tzak/Sources/ResearchOS/App/CodexWorkspaceView.swift#L1397-L1417) |
| 交付物（报告/PPT/LaTeX/网站） | 只能 propose 笔记 | 完整导出链路 | [MissionExporter.swift](file:///workspace/Aetheris-Science-Agent-5d30tzak/Sources/ResearchOS/Mission/MissionExporter.swift#L50-L60) |

**结论**：两种模式是**两套能力栈**，不是同一 Agent 的两种视图。普通对话像“精简版 Codex 会话”，科研工作模式像“带 DAG 与交付物的科研流水线”；两者都没有达到 Codex/Trae 的完整工作台。

---

## 3. 专项一：浏览器操控（是否已经做）

### 3.1 已实现的部分（真实代码，不是占位）

- **WebKit 宿主**：`WKWebView` + 导航代理 + KVO 状态同步 [MissionBrowserController.swift](file:///workspace/Aetheris-Science-Agent-5d30tzak/Sources/ResearchOS/Browser/MissionBrowserController.swift#L158-L197)
- **六个受控工具**：`browser_navigate / snapshot / click / type / scroll / extract_references` [BrowserAgentTools.swift](file:///workspace/Aetheris-Science-Agent-5d30tzak/Sources/ResearchOS/Browser/BrowserAgentTools.swift#L3-L55)
- **固定脚本 + 元素编号 + 代际校验**：模型只能给数字 `ref`，不能提供 JS/CSS 选择器；页面变化后旧编号失效 [MissionBrowserController.swift](file:///workspace/Aetheris-Science-Agent-5d30tzak/Sources/ResearchOS/Browser/MissionBrowserController.swift#L264-L333)、[同文件](file:///workspace/Aetheris-Science-Agent-5d30tzak/Sources/ResearchOS/Browser/MissionBrowserController.swift#L611-L629)
- **密码框拒绝输入**：`inspectElement` 检出 `isPassword` 直接抛错 [BrowserAgentTools.swift](file:///workspace/Aetheris-Science-Agent-5d30tzak/Sources/ResearchOS/Browser/BrowserAgentTools.swift#L121-L127)、[AgentRuntime.swift](file:///workspace/Aetheris-Science-Agent-5d30tzak/Sources/ResearchOS/Agent/AgentRuntime.swift#L1161-L1166)
- **导航安全策略**：`file://` 只能落在任务目录、私网/元数据地址拦截、WKContentRuleList 子资源防护 [MissionBrowserController.swift](file:///workspace/Aetheris-Science-Agent-5d30tzak/Sources/ResearchOS/Browser/MissionBrowserController.swift#L433-L449)
- **审批**：导航/点击/输入/提交逐次人工批准，快照/滚动/提取可被策略放行为“被动观察” [AgentRuntime.swift](file:///workspace/Aetheris-Science-Agent-5d30tzak/Sources/ResearchOS/Agent/AgentRuntime.swift#L1068-L1183)、[AgentPermissionPolicy.swift](file:///workspace/Aetheris-Science-Agent-5d30tzak/Sources/ResearchOS/Agent/AgentPermissionPolicy.swift#L241-L247)

### 3.2 阻断性限制

1. **普通对话根本挂不上 WebView**。`browser_*` 无条件进入工具列表 [AgentRuntime.swift](file:///workspace/Aetheris-Science-Agent-5d30tzak/Sources/ResearchOS/Agent/AgentRuntime.swift#L176-L178)，系统提示也始终附加浏览器规则 [同文件](file:///workspace/Aetheris-Science-Agent-5d30tzak/Sources/ResearchOS/Agent/AgentRuntime.swift#L555-L558)，但唯一的 `MissionWebView` 只存在于 `MissionWorkspacePanel` [MissionWorkspacePanel.swift](file:///workspace/Aetheris-Science-Agent-5d30tzak/Sources/ResearchOS/App/MissionWorkspacePanel.swift#L207-L212)、[同文件](file:///workspace/Aetheris-Science-Agent-5d30tzak/Sources/ResearchOS/App/MissionWorkspacePanel.swift#L505-L510)，而该面板仅在 `currentMission != nil && missionPanelExpanded` 时构造 [CodexWorkspaceView.swift](file:///workspace/Aetheris-Science-Agent-5d30tzak/Sources/ResearchOS/App/CodexWorkspaceView.swift#L403-L427)。普通会话调用时 `waitForWebView` 等 3 秒后抛 `noWebView` [MissionBrowserController.swift](file:///workspace/Aetheris-Science-Agent-5d30tzak/Sources/ResearchOS/Browser/MissionBrowserController.swift#L556-L566)。→ **模型被授了权却拿不到宿主，属于能力级阻断**。
2. **仅 Mission 会话有任务目录**：`browserTaskDirectory` 必须在 `missions.json` 里找到 `conversationID` 匹配 [AgentRuntime.swift](file:///workspace/Aetheris-Science-Agent-5d30tzak/Sources/ResearchOS/Agent/AgentRuntime.swift#L1293-L1308)，普通对话连本地 `web/index.html` 都无法打开。
3. **能力面窄**：无截图、无多标签、无下载管理、无 iframe/Shadow DOM 穿透（快照仅遍历主文档 `querySelectorAll`，上限 50 个元素）[MissionBrowserController.swift](file:///workspace/Aetheris-Science-Agent-5d30tzak/Sources/ResearchOS/Browser/MissionBrowserController.swift#L857-L895)、无任意 JS 执行、无后台无头运行。⚠️ Codex/Trae 浏览器侧是否具备截图/控制台/多步自动化，公开资料随版本变化，此处只作方向性对照。
4. **登录/CAPTCHA 明确交给人**：这是产品决策，不是缺陷，但意味着无法完成需要登录的端到端检索。

**判定**：`部分具备`。技术上“做了”，产品上“只在科研任务里做得通”，与“完整 Codex/Trae 浏览器操控”不等价。

---

## 4. 专项二：画布（Workflow canvas）与 Agent 双向交互

### 4.1 Agent 是否读取画布？——**只读一个“手动挑选的端口切片”**

- 人类在节点输出端口点“引用到对话”，生成 `CanvasContextReference` [WorkflowCanvasView.swift](file:///workspace/Aetheris-Science-Agent-5d30tzak/Sources/ResearchOS/Workflow/WorkflowCanvasView.swift#L2338-L2342)、[同文件](file:///workspace/Aetheris-Science-Agent-5d30tzak/Sources/ResearchOS/Workflow/WorkflowCanvasView.swift#L2497-L2510)
- 引用进入 `AgentContext` 并在 `AgentContextBuilder` 中按预算注入 [CodexWorkspaceView.swift](file:///workspace/Aetheris-Science-Agent-5d30tzak/Sources/ResearchOS/App/CodexWorkspaceView.swift#L1409-L1417)、[AgentContextPacket.swift](file:///workspace/Aetheris-Science-Agent-5d30tzak/Sources/ResearchOS/Agent/AgentContextPacket.swift#L177-L213)
- 但**没有任何工具**能让 Agent 拉取“整张图的节点/边/参数/注释”。工具清单里不存在画布类工具 [ResearchTools.swift](file:///workspace/Aetheris-Science-Agent-5d30tzak/Sources/ResearchOS/Agent/ResearchTools.swift#L27-L71)、[同文件](file:///workspace/Aetheris-Science-Agent-5d30tzak/Sources/ResearchOS/Agent/ResearchTools.swift#L372-L419)

**判定**：`部分具备`——只能理解被人类显式挑中的产物切片，不能理解图结构本身。

### 4.2 计划能否写回画布？——**只有 Mission 自动生成，普通对话不能**

- Mission：LLM 规划 JSON → `MissionGraphBuilder` → 工作流 → 打开即画布 [MissionPlanner.swift](file:///workspace/Aetheris-Science-Agent-5d30tzak/Sources/ResearchOS/Mission/MissionPlanner.swift#L444-L489)、[CodexWorkspaceView.swift](file:///workspace/Aetheris-Science-Agent-5d30tzak/Sources/ResearchOS/App/CodexWorkspaceView.swift#L957-L967)。这是仓库里最接近“Agent 编排画布”的链路。
- 普通对话：`update_plan` 只写会话里的 `conversation.plan`（聊天计划卡）[ResearchTools.swift](file:///workspace/Aetheris-Science-Agent-5d30tzak/Sources/ResearchOS/Agent/ResearchTools.swift#L113-L117)、[AgentRuntime.swift](file:///workspace/Aetheris-Science-Agent-5d30tzak/Sources/ResearchOS/Agent/AgentRuntime.swift#L785-L787)，而画布文档里**没有** `AgentPlan` 字段，也没有转换器。
- 反向“聊天→画布”只有人类按钮：把聊天正文塞成 `text_input` 节点 [CodexWorkspaceView.swift](file:///workspace/Aetheris-Science-Agent-5d30tzak/Sources/ResearchOS/App/CodexWorkspaceView.swift#L1081-L1105)。

**判定**：`部分具备`（Mission 单向自动，普通对话缺失）。

### 4.3 人类在画布注入思路，Agent 能否理解并执行？——**结构化注入可以，自由注释不行**

- **可以**：`checkpoint` 人工检查点 → “指导文本”输出 → 连到下游 `agent_analysis` 的 `instruction` 端口 → `resolvedInstruction` 读取后进入提示词 [WorkflowNodeRegistry.swift](file:///workspace/Aetheris-Science-Agent-5d30tzak/Sources/ResearchOS/Workflow/WorkflowNodeRegistry.swift#L141-L156)、[ResearchNodes.swift](file:///workspace/Aetheris-Science-Agent-5d30tzak/Sources/ResearchOS/Workflow/ResearchNodes.swift#L449-L461)、[WorkflowCheckpoint.swift](file:///workspace/Aetheris-Science-Agent-5d30tzak/Sources/ResearchOS/Workflow/WorkflowCheckpoint.swift#L150-L175)
- **可以**：`text_input` 节点把人类文字作为 `documents` 输入。
- **不行**：画布 `annotation` 只是视觉文本，数据结构里存在、执行器完全不读 [WorkflowCanvasViewModel.swift](file:///workspace/Aetheris-Science-Agent-5d30tzak/Sources/ResearchOS/Workflow/WorkflowCanvasViewModel.swift#L550-L572)、[WorkflowCanvasView.swift](file:///workspace/Aetheris-Science-Agent-5d30tzak/Sources/ResearchOS/Workflow/WorkflowCanvasView.swift#L1029-L1040)。人类写的“这里改用 t 检验”这类自由批注**不会进入任何模型上下文**。
- **画布里的 Agent 节点能力很弱**：`agent_analysis` 是**单次文本分析**，`tools: []`，只有提示词命中“浏览器/知网”等关键词才额外获得浏览器工具 [ResearchNodes.swift](file:///workspace/Aetheris-Science-Agent-5d30tzak/Sources/ResearchOS/Workflow/ResearchNodes.swift#L239-L291)。画布节点无法读写文件、跑命令、检索 Crossref。
- **并排模式不共享画布上下文**：`CodexSplitWorkflowView` 的发送按钮直接调 `onSend`，没有把当前选中节点/画布引用带入 [WorkflowSupportViews.swift](file:///workspace/Aetheris-Science-Agent-5d30tzak/Sources/ResearchOS/Workflow/WorkflowSupportViews.swift#L35-L80)。

**判定**：`部分具备`。人类“注入思路”只有两条窄通道（checkpoint 的 instruction 端口、text_input 节点）；Agent “理解画布”只能看人工挑选的端口；“Agent 自己编排画布”只在 Mission 创建时发生一次。

---

## 5. 阻断性缺陷判定

| 级别 | 缺陷 | 证据 | 影响 | 是否阻断交付 |
|---|---|---|---|---|
| **P0（能力级）** | 普通对话暴露 `browser_*` 但无 WebView 宿主，必然 `noWebView` | 工具无条件注入 [AgentRuntime.swift](file:///workspace/Aetheris-Science-Agent-5d30tzak/Sources/ResearchOS/Agent/AgentRuntime.swift#L176-L178)；面板仅 Mission 挂载 [CodexWorkspaceView.swift](file:///workspace/Aetheris-Science-Agent-5d30tzak/Sources/ResearchOS/App/CodexWorkspaceView.swift#L403-L427)；等待超时抛错 [MissionBrowserController.swift](file:///workspace/Aetheris-Science-Agent-5d30tzak/Sources/ResearchOS/Browser/MissionBrowserController.swift#L556-L566) | 用户会被引导“让 Agent 查网页”，导航/点击经人工批准后仍以 `noWebView` 失败；对外宣称的浏览器能力在最常用模式不可用 | **是（对“浏览器操控已做”的主张）** |
| **P1（长会话）** | 无上下文压缩/滑窗，整段历史每轮重发 | [AgentRuntime.swift](file:///workspace/Aetheris-Science-Agent-5d30tzak/Sources/ResearchOS/Agent/AgentRuntime.swift#L601-L605) | 长对话/多工具回合会撞上游 context window，返回 4xx 后本轮失败；只能新建会话 | 否，但会周期性打断真实工作 |
| **P1（死功能）** | Agent 团体（多 Agent）UI 与 `sendTeam` 未接线 | `sendTeam` 无调用点 [AgentRuntime.swift](file:///workspace/Aetheris-Science-Agent-5d30tzak/Sources/ResearchOS/Agent/AgentRuntime.swift#L204-L227)；`showingTeams` 只传递不使用 [CodexWorkspaceView.swift](file:///workspace/Aetheris-Science-Agent-5d30tzak/Sources/ResearchOS/App/CodexWorkspaceView.swift#L1595-L1612) | 代码与测试存在，用户不可达；设置页也标注“新团队编排入口暂不开放” | 否（但属“宣称/实现不一致”） |
| **P1（护栏一致性）** | `exec_command` 的 argv 白名单可被白名单内的 `python3` 用内层 `exec` 绕过（如 `python3 -c 'os.system("/bin/sh -c …")'`） | 白名单含 `python3` [AgentCommandRunner.swift](file:///workspace/Aetheris-Science-Agent-5d30tzak/Sources/ResearchOS/Agent/AgentCommandRunner.swift#L11-L17)；沙箱 `(allow process*)` + 运行时目录可读 [MissionSandboxProfile.swift](file:///workspace/Aetheris-Science-Agent-5d30tzak/Sources/ResearchOS/Mission/MissionSandboxProfile.swift#L86-L99) | “不允许任意 shell”的承诺只在工具参数层成立；OS 沙箱仍限制目录与网络，故非沙箱逃逸，但白名单语义被弱化（仓库亦自认此缺口 [开发.md](file:///workspace/Aetheris-Science-Agent-5d30tzak/开发.md#L409)） | 否（文档不得宣称强隔离） |
| **P2** | 画布注释不进入执行；Agent 无画布工具；画布 Agent 节点无工具 | 见 4.3 | “画布编排 + 人类注入”体验与宣传有落差 | 否 |
| **P2** | 聊天正文仅 inline Markdown；diff 为纯文本 | [CitationText.swift](file:///workspace/Aetheris-Science-Agent-5d30tzak/Sources/ResearchOS/Agent/CitationText.swift#L89-L92)、[CodexConversationColumn.swift](file:///workspace/Aetheris-Science-Agent-5d30tzak/Sources/ResearchOS/App/CodexConversationColumn.swift#L1187-L1193) | 代码/表格/长 diff 可读性弱于 Codex/Trae | 否 |
| **P2（提示词漂移）** | 两套系统提示词并存，且**实际生效的那套**与工具集矛盾：写“单次任务最多 8 个工具步骤”“不执行任意 Shell/Python 代码”，而运行时预算是最多 120 次工具、且 `exec_command` 明确可用 | 生效提示词 [AgentContextPacket.swift](file:///workspace/Aetheris-Science-Agent-5d30tzak/Sources/ResearchOS/Agent/AgentContextPacket.swift#L261-L282)（运行时优先使用 `contextPacket.systemPrompt` [AgentRuntime.swift](file:///workspace/Aetheris-Science-Agent-5d30tzak/Sources/ResearchOS/Agent/AgentRuntime.swift#L555-L558)）；另一套 [AgentRuntime.swift](file:///workspace/Aetheris-Science-Agent-5d30tzak/Sources/ResearchOS/Agent/AgentRuntime.swift#L2001-L2023) | 模型会自我限步、或拒绝调用本该可用的命令工具，表现为“能力有但不用” | 否 |

**结论**：不存在“打开即崩/数据损坏”的阻断；但“浏览器已做”和“多 Agent 已做”这两个对外主张在当前代码状态下**不成立**，属于能力级阻断/死代码。

---

## 6. Top 10 差距（按对“Codex/Trae 同级体验”的影响排序）

| # | 差距 | 现状证据 | 建议方向（仅架构建议，未改码） |
|---|---|---|---|
| 1 | 普通对话无浏览器宿主 | [AgentRuntime.swift#L176-L178](file:///workspace/Aetheris-Science-Agent-5d30tzak/Sources/ResearchOS/Agent/AgentRuntime.swift#L176-L178)、[CodexWorkspaceView.swift#L403-L427](file:///workspace/Aetheris-Science-Agent-5d30tzak/Sources/ResearchOS/App/CodexWorkspaceView.swift#L403-L427) | 把 WebView 挂到工作区级容器（隐藏/抽屉均可），或在无宿主时不注入 `browser_*` 并提示先建任务 |
| 2 | 无上下文压缩 | [AgentRuntime.swift#L601-L605](file:///workspace/Aetheris-Science-Agent-5d30tzak/Sources/ResearchOS/Agent/AgentRuntime.swift#L601-L605) | 增加“最近 N 轮 + 摘要 + 工具结果淘汰”的 compactor，写入可审计的 `context.compacted` 事件 |
| 3 | 工具串行、DAG 调度器闲置 | [AgentRuntime.swift#L670-L948](file:///workspace/Aetheris-Science-Agent-5d30tzak/Sources/ResearchOS/Agent/AgentRuntime.swift#L670-L948)、[AgentDAGScheduler.swift](file:///workspace/Aetheris-Science-Agent-5d30tzak/Sources/ResearchOS/Agent/AgentDAGScheduler.swift) | 只读/无审批工具按 `AgentDAGScheduler` 并发，写/命令保持并发度 1 |
| 4 | Agent 无法读写画布 | 工具清单无画布工具 [ResearchTools.swift#L372-L419](file:///workspace/Aetheris-Science-Agent-5d30tzak/Sources/ResearchOS/Agent/ResearchTools.swift#L372-L419) | 增加只读 `workflow_describe` 与提案式 `workflow_propose`（生成 diff，人工批准后落图） |
| 5 | 画布 Agent 节点不能调用工具 | `tools: []` [ResearchNodes.swift#L283-L289](file:///workspace/Aetheris-Science-Agent-5d30tzak/Sources/ResearchOS/Workflow/ResearchNodes.swift#L283-L289) | 复用 `ResearchToolRegistry` + 权限矩阵，节点级预算 |
| 6 | 多 Agent 入口不可达 | [AgentRuntime.swift#L204-L227](file:///workspace/Aetheris-Science-Agent-5d30tzak/Sources/ResearchOS/Agent/AgentRuntime.swift#L204-L227)、[CodexWorkspaceView.swift#L1595-L1612](file:///workspace/Aetheris-Science-Agent-5d30tzak/Sources/ResearchOS/App/CodexWorkspaceView.swift#L1595-L1612) | 接通 `AgentTeamManagerView` sheet 与 `sendTeam`，或删除死代码避免误导 |
| 7 | MCP / 插件全缺 | [SettingsCatalog.swift#L673-L690](file:///workspace/Aetheris-Science-Agent-5d30tzak/Sources/ResearchOS/App/SettingsCatalog.swift#L673-L690) | 先做 stdio MCP 客户端 + 工具/资源发现 + 强制审批，再做市场 |
| 8 | Git / Worktree / Hooks 全缺 | [SettingsCatalog.swift#L548-L566](file:///workspace/Aetheris-Science-Agent-5d30tzak/Sources/ResearchOS/App/SettingsCatalog.swift#L548-L566)、[SettingsCatalog.swift#L479-L492](file:///workspace/Aetheris-Science-Agent-5d30tzak/Sources/ResearchOS/App/SettingsCatalog.swift#L479-L492) | 代码工作台的三块地基；建议先做只读 Git 状态/差异面板，再做 worktree 隔离运行 |
| 9 | 缺少工作台习惯件：AGENTS.md、@文件、斜杠命令、图片输入 | 全仓无 `AGENTS` 命中；[CodexConversationColumn.swift#L1000-L1066](file:///workspace/Aetheris-Science-Agent-5d30tzak/Sources/ResearchOS/App/CodexConversationColumn.swift#L1000-L1066) | 优先 AGENTS.md 注入 + `@` 路径补全，成本低、收益高 |
| 10 | 呈现与审批粒度：无代码高亮、浏览器交互逐动作审批 | [CitationText.swift#L89-L92](file:///workspace/Aetheris-Science-Agent-5d30tzak/Sources/ResearchOS/Agent/CitationText.swift#L89-L92)、[AgentRuntime.swift#L1179-L1238](file:///workspace/Aetheris-Science-Agent-5d30tzak/Sources/ResearchOS/Agent/AgentRuntime.swift#L1179-L1238) | 代码块/表格渲染；浏览器“同一域名连续操作”批量授权 |

---

## 7. 与 Codex / Trae 对照的依据与不确定性

**对照基线（公开资料，2026-12 视角；具体版本能力会变化，标注 ⚠️ 的为不确定项）**

| 能力 | Codex（OpenAI） | Trae（ByteDance） | 本仓库 |
|---|---|---|---|
| 项目规则文件 | `AGENTS.md` 分层加载（公开文档明确） | `.trae/rules` 项目/用户规则（公开资料） | 无 |
| 沙箱/审批 | read-only / workspace-write / danger-full-access + 多档审批策略（公开文档明确） | IDE 内置终端 + 命令确认（公开资料） | OS 沙箱 + 两档审批 |
| MCP | 支持 MCP server（公开文档明确） | MCP 市场/导入（公开资料） | 无 |
| 代码补丁 | `apply_patch` 结构化补丁 | IDE 原生 diff/多文件编辑 | 有 `@@` 补丁 + 审批 diff，但无编辑器 |
| 浏览器 | ⚠️ 云端任务/浏览器能力随版本变化，公开细节有限 | SOLO 模式浏览器自动化、网页预览（公开资料较明确） | 有 WKWebView 受控工具，仅 Mission |
| 多 Agent/并行 | ⚠️ 支持并行云任务与会话，具体子代理模型未完全公开 | ⚠️ SOLO 内多步骤自主执行，子代理细节未完全公开 | 团队内核 + Mission 并行，入口不可达 |
| 画布/可视化编排 | ⚠️ 无公开“画布编排”能力（以会话/任务为主） | ⚠️ 有设计/网页预览，未见公开的“Agent 可读写节点画布” | 有节点画布，但 Agent 读写受限 |
| 上下文压缩 | ⚠️ 有上下文压缩/裁剪机制（公开资料提及，细节随版本变化） | ⚠️ 有长上下文管理（公开资料提及） | 仅预算裁剪，无压缩 |
| Git/Worktree | 有 worktree 运行隔离（公开文档明确） | IDE 原生 Git | 仅只读 git 命令 |

**不确定性声明**
- Codex 的“并行工具调用/子代理”具体实现未在公开文档中完整定义，本文只把它作为“能力方向”对照，不作为逐条功能判定依据。
- Trae 的 SOLO/浏览器自动化细节随版本快速变化，本文只对照“存在浏览器自动化与 MCP 市场”这一层。
- 本审计**未运行应用**，所有“UI 入口是否可达”均为静态调用图判断；若存在运行时反射/动态菜单注入（本仓库未发现），结论需复核。

---

## 8. 结论

1. **不是“完整 Codex/Trae”**：普通对话具备“对话 + 工具 + 审批 + 沙箱 + 计划卡 + 运行记录”的可用内核，工作模式（Mission/Workflow）具备真正的并行 DAG 与交付物链路；但工作台级能力（MCP、Git/Worktree、Hooks、插件、全局记忆、上下文压缩、多 Agent 入口）缺失或不可达。
2. **浏览器“做了但不完整”**：受控 WKWebView 协议设计克制、安全边界清楚，但只在 Mission 面板内工作，普通对话调用必然失败；能力面（截图/多标签/下载/自动化深度）⚠️ 亦窄于公开资料所述的 Codex/Trae 浏览器自动化。
3. **画布“可编排但不双向”**：人类可以手工搭图、跑图、在 checkpoint 注入指导；Mission 计划能自动成图；但 Agent 不能读图结构、不能写回普通画布、注释不参与执行——距离“Agent 理解并编排画布”还差一个画布工具层与一个计划→图的转换层。
4. **无启动级阻断，但有 1 项能力级阻断（普通对话浏览器）+ 1 项长会话阻断（无压缩）+ 1 项死功能（多 Agent 入口）**。这三项是下一阶段最值得先修的架构债。

---

### 附：本次审计的关键文件索引

- Agent 运行时：[AgentRuntime.swift](file:///workspace/Aetheris-Science-Agent-5d30tzak/Sources/ResearchOS/Agent/AgentRuntime.swift)
- 上下文包：[AgentContextPacket.swift](file:///workspace/Aetheris-Science-Agent-5d30tzak/Sources/ResearchOS/Agent/AgentContextPacket.swift)
- 计划与预算：[AgentPlan.swift](file:///workspace/Aetheris-Science-Agent-5d30tzak/Sources/ResearchOS/Agent/AgentPlan.swift)
- DAG 调度（未接线）：[AgentDAGScheduler.swift](file:///workspace/Aetheris-Science-Agent-5d30tzak/Sources/ResearchOS/Agent/AgentDAGScheduler.swift)
- 权限矩阵：[AgentPermissionPolicy.swift](file:///workspace/Aetheris-Science-Agent-5d30tzak/Sources/ResearchOS/Agent/AgentPermissionPolicy.swift)
- 文件工具与补丁：[AgentWorkspaceTools.swift](file:///workspace/Aetheris-Science-Agent-5d30tzak/Sources/ResearchOS/Agent/AgentWorkspaceTools.swift)
- 命令沙箱：[AgentCommandRunner.swift](file:///workspace/Aetheris-Science-Agent-5d30tzak/Sources/ResearchOS/Agent/AgentCommandRunner.swift)、[MissionSandboxProfile.swift](file:///workspace/Aetheris-Science-Agent-5d30tzak/Sources/ResearchOS/Mission/MissionSandboxProfile.swift)
- 浏览器：[BrowserAgentTools.swift](file:///workspace/Aetheris-Science-Agent-5d30tzak/Sources/ResearchOS/Browser/BrowserAgentTools.swift)、[MissionBrowserController.swift](file:///workspace/Aetheris-Science-Agent-5d30tzak/Sources/ResearchOS/Browser/MissionBrowserController.swift)
- 画布：[WorkflowCanvasView.swift](file:///workspace/Aetheris-Science-Agent-5d30tzak/Sources/ResearchOS/Workflow/WorkflowCanvasView.swift)、[WorkflowCanvasViewModel.swift](file:///workspace/Aetheris-Science-Agent-5d30tzak/Sources/ResearchOS/Workflow/WorkflowCanvasViewModel.swift)、[WorkflowExecution.swift](file:///workspace/Aetheris-Science-Agent-5d30tzak/Sources/ResearchOS/Workflow/WorkflowExecution.swift)、[ResearchNodes.swift](file:///workspace/Aetheris-Science-Agent-5d30tzak/Sources/ResearchOS/Workflow/ResearchNodes.swift)
- 能力边界自述：[SettingsCatalog.swift](file:///workspace/Aetheris-Science-Agent-5d30tzak/Sources/ResearchOS/App/SettingsCatalog.swift)
- 登录：[CloudSessionCoordinator.swift](file:///workspace/Aetheris-Science-Agent-5d30tzak/Sources/ResearchOS/Services/CloudSessionCoordinator.swift)、[CloudSessionStore.swift](file:///workspace/Aetheris-Science-Agent-5d30tzak/Sources/ResearchOS/Services/CloudSessionStore.swift)
- 更新：[AppUpdateManager.swift](file:///workspace/Aetheris-Science-Agent-5d30tzak/Sources/ResearchOS/Services/AppUpdateManager.swift)、[Cloudflare/src/updates.js](file:///workspace/Aetheris-Science-Agent-5d30tzak/Cloudflare/src/updates.js)
