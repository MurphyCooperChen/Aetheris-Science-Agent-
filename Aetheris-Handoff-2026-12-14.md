# Aetheris 团队接力 Handoff（2026-12-14）

> 用途：把当前四条工作线的真实进度、未完成项、阻塞点和文件边界交给下一个团队 Agent，避免重复实现、跨会话覆盖和把「文档计划」误当成「已实现」。
>
> 证据口径：本文以仓库内代码、`.trae/specs/` 的 spec/tasks、`开发.md`、`Aetheris-说明书.md` 和测试文件为证据。最近一轮实际产出时间集中在 2026-12-14 02:00–14:02。**部分 `tasks.md` 的 `Status` 没有回填，与代码现状不一致时，以代码、`开发.md` 和测试文件为准，并在文中明确标注「文档状态滞后」。**
>
> 未做的事：本文只新增本文件，未改任何业务代码、未提交、未部署、未执行生产迁移。

---

## 0. 总览

| 线 | 会话 | 一句话状态 | 当前卡点 |
|---|---|---|---|
| function | Aetheris DEV I function（`6b139e16764c26b32df2d043`） | Paper/29 节点/版本与审稿模型已落地并跑通全量测试；论文主工作区与后期节点仍在推进 | 论文端到端人工走查与冻结夹具未闭环；P0-4 并行调度未接入普通对话；MCP 等 P1-6 人工验收 |
| security | Aetheris DEV security（`6b1ecff638d30266de4c6eef`） | 现状审计与统一安全底座方向已定，客户端/Cloudflare 安全代码大量落地 | 生产 D1 迁移、Secret、部署、关闭旧会话兼容需用户单独批准；tasks.md 状态未回填 |
| UI | Aetheris DEV II UI（`6b1ec8f538d30266de4c6d5b`） | 设置页复刻、思考/工具时间线、产物按轮次归属、Office/多格式预览均已实现并有测试 | 全量回归与真机走查被并行会话阻断；Task 12 未重新执行 |
| Agent 层设计 | 调研 + 计划（跨会话） | 差距调研结论稳定；升级清单已拟好但执行被撤销 | 等用户决定是否按清单推进，以及先做哪一批 |

---

## 1. function 线

会话：Aetheris DEV I function（`6b139e16764c26b32df2d043`）。主文档是 [开发.md](file:///Users/cooper/📃文件库/🛠%20项目/blender工程/ResearchOS/开发.md)，最新进度在 §12（[L404-L411](file:///Users/cooper/📃文件库/🛠%20项目/blender工程/ResearchOS/开发.md#L404-L411)）。

### 1.1 已完成

- **Paper 领域模型**：`ResearchPaper`、阶段记录、G1–G6 门与检查项、`ArtifactVersion`、Manuscript/Revision/Section、Submission/ReviewRound/ReviewComment/ResponseItem、JournalProfile 等基础类型已实现，并对旧 JSON 做容错解码与安全默认值。
- **N01–N29 固定目录**：七阶段、29 个唯一节点 ID 全部存在；包含输入、产物、Agent 能力、人工责任、出口校验、研究类型裁剪与 G1–G6 映射。
- **PaperStore 与生命周期**：原子保存、损坏隔离、论文选择、工作区隔离；纯状态迁移、阶段准入、外部投稿状态只能由用户确认事件推进。
- **版本与回流**：Artifact 父版本、SHA-256、冻结标记、依赖图失效传播（原始数据 → 清洗 → 统计 → 图表 → 主张），`retryExecution / reviseArtifact / reopenStage / redirect / abandon` 语义已落地。
- **学术闭环**：引文审计（虚构 DOI、孤引、漏引、矛盾证据）、G4/G6 结构化阻断、DOI 格式校验、拒稿转投分支、Paper 接力记忆。
- **投稿包**：真实文件复制 + 逐文件 SHA-256/字节数 manifest + 冻结 Artifact；拒绝空列表、未知 Submission、重复目录、同名文件、保留 manifest 名称，并清理失败半成品。
- **测试与构建**：Paper 全组 47 项测试通过；最终全量 `swift test --disable-sandbox` 为 **466 项、0 失败、8 项显式 skip**，`FULL_EXIT=0`；完整 `swift build --disable-sandbox` 通过（日志名见 `开发.md` §12）。
- **Agent 第一批能力**：P0-1 通用读写/搜索/精确补丁/diff 审批、P0-2 受限 argv exec、P0-4 对话内 Plan 第一切片、P1-6 权限矩阵均已落地，并有对应测试与设置页实测记录。

### 1.2 进行中 / 未完成

| 事项 | 状态 | 还差什么 |
|---|---|---|
| Task 5 Paper 主工作区骨架 | `in_progress` | 阶段/待办/候选产物/检查项/阻塞原因的主操作闭环仍需完整人工走查 |
| Task 6 N01–N04 选题与 G1 | `in_progress` | G1 的人工批准、退回、转向在真实点击路径上未完整验收 |
| Task 8 N08–N11 原始数据到图表 | `in_progress` | 图表回溯数据/代码版本、缺样本数/误差定义/单位的完整阻断用例 |
| Task 9 N12–N15 故事线与稿件版本 | `in_progress` | Claim → 证据 → 图表 → 章节段落的直接跳转尚未闭环 |
| Task 10 N16–N21 内审/投稿包 | `in_progress` | 冻结后再次润色/补实验的连续夹具、真实 NSOpenPanel 人工走查 |
| Task 12 N22–N27 审稿与返修 | `in_progress` | 真实拒稿 → 转投的连续 UI Saga 未走查 |
| Task 13 N28–N29 Proof/DOI/期刊知识库 | `in_progress` | 期刊规则自动抓取与完整知识库更新未实现 |
| Task 7 N05–N07 方案与 G2 | `pending` | G2 预实验/人工判断/改假说的端到端夹具 |
| Task 11 Mission 双向集成与 Paper 上下文 | `pending` | Mission 候选产物桥接已存在，但普通答疑不注入 Paper 全量上下文的验收未完成 |
| Task 14 通用体验回归与性能 | `pending` | 首条发送、会话切换、审批、报告生成、停止恢复的完整回归 |
| Task 15 端到端验收 | `pending` | 一条从 G1 到 Proof 的完整夹具、旧档兼容、说明书更新、独立 Review |

其他具体缺口（来自 `开发.md` §12）：

- 真实 build 11 旧工作区夹具尚未建立，未证明旧会话/Mission 数量完全不变。
- 冻结投稿包「两次运行字节不变」的端到端哈希夹具待补；G2 完整回归待补。
- Claim 原生对话框在辅助功能树中重复打开，测试时全部 Esc 取消，**Claim/期刊/投稿包/转投的完整人工点击走查仍未闭环**。
- P0-4 的 `AgentDAGScheduler` 只是可复用调度内核，**普通对话逐工具循环尚未切换为自动并行**，不能宣称 Plan 已全面并行执行。
- P0-2 的命令子目录只是启动目录授权，不是 argv 数据流限制；参数中的绝对路径/越界读取风险仍需继续收紧，不能宣称完整文件系统隔离。

### 1.3 卡在哪、等谁决定

- **等用户/产品决定**：是先补 P0-4 调度内核并接入普通对话，还是接受当前顺序版 Plan 后进入 P1。该问题在 `开发.md` L406 明确记录为「按用户要求暂停，等待确认」；后续虽补了调度器，但「是否切换主循环」仍无决定。
- **等用户验收**：MCP 必须等 P1-6 权限矩阵人工验收后再议；当前 MCP 不编码、不启动新 Agent 能力（`开发.md` L409）。
- **等用户决定范围**：Task 15 需要冻结工作区才能跑完整端到端验收；并行会话仍在改 Paper/UI/安全文件时，结果不可信。
- **等人工点击**：Claim 对话框、期刊登记、投稿包、拒稿转投需要一次完整的 GUI 走查，不能只用单元测试替代。

### 1.4 关键文件路径

- 总纲与进度：[开发.md](file:///Users/cooper/📃文件库/🛠%20项目/blender工程/ResearchOS/开发.md)
- 规格与任务：[spec.md](file:///Users/cooper/📃文件库/🛠%20项目/blender工程/ResearchOS/.trae/specs/2026-12-14-sci-paper-lifecycle/spec.md)、[tasks.md](file:///Users/cooper/📃文件库/🛠%20项目/blender工程/ResearchOS/.trae/specs/2026-12-14-sci-paper-lifecycle/tasks.md)
- 领域模型：[PaperModels.swift](file:///Users/cooper/📃文件库/🛠%20项目/blender工程/ResearchOS/Sources/ResearchOS/Paper/PaperModels.swift)、[PaperScholarlyModels.swift](file:///Users/cooper/📃文件库/🛠%20项目/blender工程/ResearchOS/Sources/ResearchOS/Paper/PaperScholarlyModels.swift)
- 29 节点目录：[PaperNodeCatalog.swift](file:///Users/cooper/📃文件库/🛠%20项目/blender工程/ResearchOS/Sources/ResearchOS/Paper/PaperNodeCatalog.swift)
- 持久化/状态机/回流：[PaperStore.swift](file:///Users/cooper/📃文件库/🛠%20项目/blender工程/ResearchOS/Sources/ResearchOS/Paper/PaperStore.swift)、[PaperLifecycleEngine.swift](file:///Users/cooper/📃文件库/🛠%20项目/blender工程/ResearchOS/Sources/ResearchOS/Paper/PaperLifecycleEngine.swift)、[PaperArtifactGraph.swift](file:///Users/cooper/📃文件库/🛠%20项目/blender工程/ResearchOS/Sources/ResearchOS/Paper/PaperArtifactGraph.swift)
- 学术/投稿/完成引擎：[PaperScholarlyEngine.swift](file:///Users/cooper/📃文件库/🛠%20项目/blender工程/ResearchOS/Sources/ResearchOS/Paper/PaperScholarlyEngine.swift)、[PaperCompletionEngine.swift](file:///Users/cooper/📃文件库/🛠%20项目/blender工程/ResearchOS/Sources/ResearchOS/Paper/PaperCompletionEngine.swift)、[PaperMissionBridge.swift](file:///Users/cooper/📃文件库/🛠%20项目/blender工程/ResearchOS/Sources/ResearchOS/Paper/PaperMissionBridge.swift)
- 主界面：[PaperWorkspaceView.swift](file:///Users/cooper/📃文件库/🛠%20项目/blender工程/ResearchOS/Sources/ResearchOS/Paper/PaperWorkspaceView.swift)
- 测试：`Tests/ResearchOSTests/Paper*Tests.swift`（NodeCatalog/Store/Lifecycle/ArtifactGraph/ScholarlyEngine/CompletionEngine/Memory）

---

## 2. security 线

会话：Aetheris DEV security（`6b1ecff638d30266de4c6eef`）。方向与审计结论在 [security spec.md](file:///Users/cooper/📃文件库/🛠%20项目/blender工程/ResearchOS/.trae/specs/2026-12-14-security-foundation/spec.md)，执行计划在 [tasks.md](file:///Users/cooper/📃文件库/🛠%20项目/blender工程/ResearchOS/.trae/specs/2026-12-14-security-foundation/tasks.md)。

### 2.1 已完成

**现状审计结论（spec §Background，已逐条落到代码依据）**

- 模型 API Key 已在 Keychain；云端会话 `account-session` 仍是明文长期 Bearer token，权限 `0600`。
- Cloudflare 已有 PBKDF2-SHA256、会话 token 的 SHA-256 哈希、30 天 KV 会话、登录限流、安全响应头、请求体限制和上游错误正文丢弃。
- 旧本地 Node 控制平面有 owner 密码哈希、一次性配对码、来源/Host 校验、AES-GCM 模型密钥；但路由器是 HTTP 反向代理，局域网 HTTP 会暴露密码和会话。
- `RELAY_MODE=trial` 允许匿名模型调用，仅依赖每个 isolate 的 IP 固定窗口限流。
- Python 沙箱已有 `sandbox-exec`、最小环境变量、超时、输出限制和代码 SHA-256；但 `(allow file-read*)` 过宽。
- 更新已有 Ed25519 签名、SHA-256、大小和相对路径校验；缺 key ID、构建号防回滚和完整 ZIP 安全检查。

**方向与用户决策**

- 采用统一安全底座、分阶段实施，优先个人/小范围内测。
- `account-session` 文件保留，但只存 AES-GCM 密文；主密钥/设备私钥放 Keychain。
- 云端模型调用免费但必须登录，关闭匿名 trial，beta relay 零正文留存。
- 删除整套远程 Node 控制平面、路由器/Wi-Fi 发现、局域网配对/中继；历史磁盘数据不擅自删除。
- 刷新令牌严格一次性，检测重用；本期不做自助找回和 MFA。

**已落地的实现（代码可证）**

- 远程控制平面删除：仓库已无 `Server/`、`LocalControlPlaneClient`、`LocalServerProcess`，无 `192.168.31.1:8788` 引用。
- 连接与脱敏：[ConnectionPolicy.swift](file:///Users/cooper/📃文件库/🛠%20项目/blender工程/ResearchOS/Sources/ResearchOS/Services/ConnectionPolicy.swift) 统一 origin/HTTPS/loopback/重定向/凭据剥离；脱敏覆盖秘密字段、Authorization、Cookie、日志注入。
- 凭据保险库与会话密文：[CredentialVault.swift](file:///Users/cooper/📃文件库/🛠%20项目/blender工程/ResearchOS/Sources/ResearchOS/Services/CredentialVault.swift)、[CloudSessionStore.swift](file:///Users/cooper/📃文件库/🛠%20项目/blender工程/ResearchOS/Sources/ResearchOS/Services/CloudSessionStore.swift)；AES-GCM 版本化信封、key ID、AAD、符号链接/权限/大小校验、失败保留旧明文。
- 设备身份与共享会话：[CloudDeviceIdentity.swift](file:///Users/cooper/📃文件库/🛠%20项目/blender工程/ResearchOS/Sources/ResearchOS/Services/CloudDeviceIdentity.swift)、[CloudDeviceIdentityStore.swift](file:///Users/cooper/📃文件库/🛠%20项目/blender工程/ResearchOS/Sources/ResearchOS/Services/CloudDeviceIdentityStore.swift)、[CloudSessionCoordinator.swift](file:///Users/cooper/📃文件库/🛠%20项目/blender工程/ResearchOS/Sources/ResearchOS/Services/CloudSessionCoordinator.swift)；P-256 签名、single-flight 刷新、网络错误不清登录。
- 云端身份与迁移：`Cloudflare/migrations/0001_identity.sql`、`0002_legacy_exchange_and_password_verification.sql`；`device-auth.js`、`identity-repository.js`、`identity-migration.js`、`routes-v2-auth.js`；D1 事务、刷新轮换、重用检测、设备吊销、旧 KV 一次性兑换。
- beta relay 与零正文：`RELAY_MODE=beta`、有效期校验、模型白名单、限流；README 明确不持久化正文，仅保留最小元数据。
- 更新安全：[AppUpdateManager.swift](file:///Users/cooper/📃文件库/🛠%20项目/blender工程/ResearchOS/Sources/ResearchOS/Services/AppUpdateManager.swift) 已支持 key ID、v2 签名 payload、build 防回滚、feed 锁定、ZIP 中央目录安全检查、跨 origin 重定向剥离凭据。
- 浏览器/沙箱边界：[BrowserURLPolicy.swift](file:///Users/cooper/📃文件库/🛠%20项目/blender工程/ResearchOS/Sources/ResearchOS/Browser/BrowserURLPolicy.swift) 阻止 loopback/私网/链路本地/云元数据；[MissionSandboxProfile.swift](file:///Users/cooper/📃文件库/🛠%20项目/blender工程/ResearchOS/Sources/ResearchOS/Mission/MissionSandboxProfile.swift) 收紧 `file-read*`。
- 旧数据清理：[LegacyConnectionDataCleaner.swift](file:///Users/cooper/📃文件库/🛠%20项目/blender工程/ResearchOS/Sources/ResearchOS/Services/LegacyConnectionDataCleaner.swift) 只预览/删除允许的旧控制平面目录，拒绝越界符号链接。
- 测试：`ConnectionPolicyTests`、`CloudSessionStoreTests`、`CloudDeviceIdentityTests`、`LegacyConnectionDataCleanerTests`、`PrivacyRoutingPolicyTests`、`UpdateArchiveSecurityTests`、`AppUpdateManagerTests` 均已存在；Cloudflare 侧有 `identity-v2.test.js`、`d1-sqlite.test.js`、`identity-migration.test.js` 等。

### 2.2 进行中 / 未完成

- **文档状态严重滞后**：`tasks.md` 的 Task 1–12 仍全部写 `pending`，且没有 Completion Evidence；但上述代码和测试已落地。接手时不能按 tasks.md 判断进度。
- **Task 12 全量验证未完成**：Swift/Cloudflare/D1/更新/浏览器/沙箱全量测试、Release Dev 构建、秘密扫描、新登录/重启恢复/并发刷新/吊销/旧会话迁移/账户删除的人工验收尚未汇总。
- **Task 9 隐私与连接设置未完全闭环**：设置里已有“隐私与连接”页和真实路由策略，但设备列表/单设备吊销/退出全部/账户删除/诊断导出预览的完整 UI 走查未完成。
- **生产侧未动**：未部署 Cloudflare、未写生产 Secret、未对生产 D1 执行迁移、未关闭 `LEGACY_SESSIONS_ENABLED`（当前默认 `true`）。
- **残留风险未书面收口**：Cloudflare PBKDF2 上限 100,000 次的强度、DNS rebinding/WebKit 重定向/sandbox-exec 残余风险，需要在验收报告中明确，而不是宣称已完全解决。

### 2.3 卡在哪、等谁决定

**当前停在需要用户单独批准的生产动作上**（spec NFR-8、Cloudflare README §部署）：

1. 是否批准对目标 D1 顺序应用 `0001_identity.sql`、`0002_legacy_exchange_and_password_verification.sql`。
2. 是否批准写入生产 Secret：`ADMIN_TOKEN`、`UPSTREAM_API_KEY`、`AETHERIS_PASSWORD_PEPPER`、`AETHERIS_FINGERPRINT_PEPPER`。
3. 是否批准 `npx wrangler deploy`。
4. 是否批准把 `LEGACY_SESSIONS_ENABLED` 从 `true` 关闭、完成旧会话收口。
5. 是否接受 beta 阶段 PBKDF2 100,000 次的残余风险，作为公开注册前必须重评的门槛。

在这些决定之前，安全线只能做本地验证和 dry-run，不能把生产迁移/部署算作已完成。另一个需要产品确认的问题是：是否认可当前“Task 9 只完成设置页与路由策略、不做 MFA/自助找回”的范围。

### 2.4 关键文件路径

- 规格/计划：[spec.md](file:///Users/cooper/📃文件库/🛠%20项目/blender工程/ResearchOS/.trae/specs/2026-12-14-security-foundation/spec.md)、[tasks.md](file:///Users/cooper/📃文件库/🛠%20项目/blender工程/ResearchOS/.trae/specs/2026-12-14-security-foundation/tasks.md)
- 客户端安全：[ConnectionPolicy.swift](file:///Users/cooper/📃文件库/🛠%20项目/blender工程/ResearchOS/Sources/ResearchOS/Services/ConnectionPolicy.swift)、[CredentialVault.swift](file:///Users/cooper/📃文件库/🛠%20项目/blender工程/ResearchOS/Sources/ResearchOS/Services/CredentialVault.swift)、[CloudSessionStore.swift](file:///Users/cooper/📃文件库/🛠%20项目/blender工程/ResearchOS/Sources/ResearchOS/Services/CloudSessionStore.swift)、[CloudSessionCoordinator.swift](file:///Users/cooper/📃文件库/🛠%20项目/blender工程/ResearchOS/Sources/ResearchOS/Services/CloudSessionCoordinator.swift)、[AetherisCloudAccount.swift](file:///Users/cooper/📃文件库/🛠%20项目/blender工程/ResearchOS/Sources/ResearchOS/Services/AetherisCloudAccount.swift)
- 浏览器/沙箱/更新：[BrowserURLPolicy.swift](file:///Users/cooper/📃文件库/🛠%20项目/blender工程/ResearchOS/Sources/ResearchOS/Browser/BrowserURLPolicy.swift)、[MissionSandboxProfile.swift](file:///Users/cooper/📃文件库/🛠%20项目/blender工程/ResearchOS/Sources/ResearchOS/Mission/MissionSandboxProfile.swift)、[AppUpdateManager.swift](file:///Users/cooper/📃文件库/🛠%20项目/blender工程/ResearchOS/Sources/ResearchOS/Services/AppUpdateManager.swift)
- Cloudflare：[README.md](file:///Users/cooper/📃文件库/🛠%20项目/blender工程/ResearchOS/Cloudflare/README.md)、[wrangler.jsonc](file:///Users/cooper/📃文件库/🛠%20项目/blender工程/ResearchOS/Cloudflare/wrangler.jsonc)、[routes-v2-auth.js](file:///Users/cooper/📃文件库/🛠%20项目/blender工程/ResearchOS/Cloudflare/src/routes-v2-auth.js)、[identity-migration.js](file:///Users/cooper/📃文件库/🛠%20项目/blender工程/ResearchOS/Cloudflare/src/identity-migration.js)、[0001_identity.sql](file:///Users/cooper/📃文件库/🛠%20项目/blender工程/ResearchOS/Cloudflare/migrations/0001_identity.sql)

---

## 3. UI 线

会话：Aetheris DEV II UI（`6b1ec8f538d30266de4c6d5b`）。规格在 [R5 spec.md](file:///Users/cooper/📃文件库/🛠%20项目/blender工程/ResearchOS/.trae/specs/2026-12-14-r5-conversation-preview-delivery-settings/spec.md)，计划在 [R5 tasks.md](file:///Users/cooper/📃文件库/🛠%20项目/blender工程/ResearchOS/.trae/specs/2026-12-14-r5-conversation-preview-delivery-settings/tasks.md)。

### 3.1 已完成

- **设置页复刻规格**：已按 26 张 Qoder 截图建立完整信息架构，共 35 个设置页/分组（个人、集成、连接、编码、归档、其他、Aetheris 保留项），含分组侧栏、搜索、Beta/New 标记、页标题 + 副标题 + 分组卡片 + 行图标/说明/控件的视觉结构。真实可操作、只读、`即将开放` 三态明确区分；未接后端的开关禁用并解释原因。
- **设置搜索与持久化**：搜索匹配页面标题、分组、说明和关键词，无结果有空态；新增偏好走 `WorkspaceSettings` 容错解码，重启恢复。
- **思考/工具消息展示**：新增 `AgentActivityModels` + `AgentActivityView`，按助手轮次聚合工具调用、参数摘要、结果、失败/拒绝/等待批准状态；只在提供商真实返回 `reasoningContent` 时显示思考，无内容不伪造；主对话与侧边对话复用，运行中显示真实阶段而不是固定动画文案。
- **产物按对话轮次归属**：`MissionArtifact` 增加 `conversationID`、`sourceMessageID`、`isPrimary`、`category`，旧数据安全解码；`turnID` 由助手消息前的最后一条用户消息推导；对话末尾显示“本轮产物”卡片，支持预览/外部打开/Finder/复制路径，主交付优先，审计文件默认折叠，超过 12 个也保留完整集合。
- **Office 与多格式预览**：新增统一 `DocumentPreviewView`，支持 PDFKit 连续滚动/缩放、CSV/TSV 前 100 行结构化表格、Markdown/TXT/JSON/代码/日志、图片、受限本地 HTML，以及 DOCX/XLSX/PPTX/RTF/iWork 的 QuickLook 预览；Office 明确提示“仅文件预览，不代表已提取正文或可引用页码”。路径逃逸、绝对路径、符号链接替换、超大文件、已删除文件均有失败态测试。
- **任务文件与右侧产物架构**：六主入口保留；“文件”页支持“产物 / 全部文件”切换、递归目录、刷新、搜索/类型筛选、应用内预览、Finder 显示、复制路径；产物按报告/证据/幻灯片/图表/代码/审计分类。
- **报告排版**：R5 Task 11 已完成：真实阿司匹林材料重新导出，XeLaTeX 两遍生成 A4 10 页 PDF，无 overfull hbox、缺字、未定义引用；视觉评分 4/5；产物在 `.build/task11-aspirin/`。
- **测试**：`AgentActivityTests`、`DocumentPreviewTests`、`MissionArtifactTurnTests`、`MissionFileBrowserTests`、`R5InterfaceSnapshotTests` 已存在，覆盖时序配对、无推理不伪造、轮次归属、分类/去重/路径安全、七类预览路由、CSV 截断、HTML CSP、Office 免责声明、快照生成。

### 3.2 进行中 / 未完成

- **Task 12 仍是 `blocked`**：全量 `swift test`、`./build.sh release`、真机走查、明暗主题/1100×700 小窗/旧数据兼容复核、AC-14 视觉评分都未完成。原阻塞原因是并行 Agent/Qoder 任务持续改 Paper/云端会话/浏览器安全/沙箱文件，2026-12-14 03:00–03:20 期间 XCTest 目标反复被 `PaperStoreTests`、`PaperModels`、`MissionCodeRunner`/`MissionSandboxProfile` 的中间状态阻断。
- **Task 11 的正式 XCTest 部分未补**：`MissionExporterTests` 当时因全量测试编译被并行模块错误阻断，分支用临时无 XCTest host 执行等价断言；TR-11.1 的“正式 XCTest”仍需 Task 12 补证，不能记为全绿。
- **R5 文档状态滞后**：Task 1–10 仍写 `pending`，但代码和测试已大面积落地；Task 11 `completed`、Task 12 `blocked` 是准确的。
- **逐页走查未全部完成**：语音、SSH、电脑操控、云端环境、Git、Worktrees、工作区索引、安全扫描、已归档、实验功能等页面按要求只做“可见但禁用/即将开放”，尚未逐页验证禁用原因和视觉一致性。
- **Office 正文抽取明确不在本轮范围**：当前只承诺本地预览；DOCX/XLSX/PPTX 正文抽取、检索、页码引用若需要，必须另立需求。

### 3.3 卡在哪、等谁决定

- **等用户通知“并行任务结束、允许冻结工作区”**：这是 Task 12 的明确 Unblock Condition。冻结后才能重新跑完整构建、本轮测试、全量 `swift test`、快照与 Release 验证。
- **等用户确认验收口径**：是否接受“设置页完整信息架构 + 视觉复刻，但不实现语音/SSH/电脑操控等新后端”；是否接受 Office 只做预览不做正文抽取。
- **等一次真机 GUI 走查**：当前机器辅助功能树可能只暴露菜单栏，Task 12 要求用 SwiftUI 视图快照 + 本地文件断言 + `screencapture` 组合补证，不能把合成点击当唯一证据。

### 3.4 关键文件路径

- 规格/计划：[R5 spec.md](file:///Users/cooper/📃文件库/🛠%20项目/blender工程/ResearchOS/.trae/specs/2026-12-14-r5-conversation-preview-delivery-settings/spec.md)、[R5 tasks.md](file:///Users/cooper/📃文件库/🛠%20项目/blender工程/ResearchOS/.trae/specs/2026-12-14-r5-conversation-preview-delivery-settings/tasks.md)
- 设置 IA 与页面：[SettingsCatalog.swift](file:///Users/cooper/📃文件库/🛠%20项目/blender工程/ResearchOS/Sources/ResearchOS/App/SettingsCatalog.swift)、[SettingsRealPages.swift](file:///Users/cooper/📃文件库/🛠%20项目/blender工程/ResearchOS/Sources/ResearchOS/App/SettingsRealPages.swift)、[SettingsGenericPages.swift](file:///Users/cooper/📃文件库/🛠%20项目/blender工程/ResearchOS/Sources/ResearchOS/App/SettingsGenericPages.swift)、[SettingsReferencePages.swift](file:///Users/cooper/📃文件库/🛠%20项目/blender工程/ResearchOS/Sources/ResearchOS/App/SettingsReferencePages.swift)、[LabCrewSettingsView.swift](file:///Users/cooper/📃文件库/🛠%20项目/blender工程/ResearchOS/Sources/ResearchOS/App/LabCrewSettingsView.swift)
- 对话过程：[AgentActivityModels.swift](file:///Users/cooper/📃文件库/🛠%20项目/blender工程/ResearchOS/Sources/ResearchOS/Agent/AgentActivityModels.swift)、[AgentActivityView.swift](file:///Users/cooper/📃文件库/🛠%20项目/blender工程/ResearchOS/Sources/ResearchOS/App/AgentActivityView.swift)、[CodexConversationColumn.swift](file:///Users/cooper/📃文件库/🛠%20项目/blender工程/ResearchOS/Sources/ResearchOS/App/CodexConversationColumn.swift)、[MissionWorkspacePanel.swift](file:///Users/cooper/📃文件库/🛠%20项目/blender工程/ResearchOS/Sources/ResearchOS/App/MissionWorkspacePanel.swift)
- 产物与预览：[MissionModels.swift](file:///Users/cooper/📃文件库/🛠%20项目/blender工程/ResearchOS/Sources/ResearchOS/Mission/MissionModels.swift)、[MissionArtifactCards.swift](file:///Users/cooper/📃文件库/🛠%20项目/blender工程/ResearchOS/Sources/ResearchOS/App/MissionArtifactCards.swift)、[DocumentPreviewView.swift](file:///Users/cooper/📃文件库/🛠%20项目/blender工程/ResearchOS/Sources/ResearchOS/App/DocumentPreviewView.swift)、[MissionFileBrowserView.swift](file:///Users/cooper/📃文件库/🛠%20项目/blender工程/ResearchOS/Sources/ResearchOS/App/MissionFileBrowserView.swift)
- 测试：`AgentActivityTests.swift`、`DocumentPreviewTests.swift`、`MissionArtifactTurnTests.swift`、`MissionFileBrowserTests.swift`、`R5InterfaceSnapshotTests.swift`

---

## 4. Agent 层设计与差距

调研报告：[Aetheris-基础Agent能力差距调研-2026-12-14.md](file:///Users/cooper/📃文件库/🛠%20项目/blender工程/Aetheris-基础Agent能力差距调研-2026-12-14.md)。另有流程重设计 v2：[Aetheris-Agent任务流程重设计-2026-12-14.md](file:///Users/cooper/📃文件库/🛠%20项目/blender工程/Aetheris-Agent任务流程重设计-2026-12-14.md)。

### 4.1 P0 / P1 核心结论

**三条硬边界**（调研 §2.2，A 级代码可证）：

1. Agent 没有“文件”和“命令”两类基础工具，任务容易收敛为“读资料 → 模型输出文本 → 追加笔记”。
2. 单轮工具步数是硬上限：`maxToolSteps` 6–24（默认 8），到顶只插一条系统消息要求拆分任务。
3. 审批只有 `manual` 与“非 manual”两档；非 manual 会同时放行浏览器操作、研究执行与笔记写入。

**P0（决定是不是可用通用 Agent）**

- **P0-1 文件读写与编辑整类缺失**：只有 8 个科研工具 + 6 个浏览器工具，唯一写入是追加项目笔记；不能落盘、改既有文件、生成可迭代工程文件。
- **P0-2 命令执行缺失，沙箱只有 Python 节点一条路径**：主对话无 shell/exec；Mission 代码节点有 `sandbox-exec`，但人工终端不是沙箱；不能跑测试、构建、批量处理。
- **P0-3 缺 MCP/插件/技能扩展点**：新工具必须改 Swift 发版，无法自带工具或复用生态。
- **P0-4 对话内无计划对象、步数硬上限**：15+ 步真实任务会在第 8 步截断，计划不可见/不可改/不可续跑。

**P1（真实长任务里明显掉档）**

- **P1-5 上下文无压缩、规则不可编程**：每轮全量回传历史，长会话必溢出；规则是硬编码 system prompt。
- **P1-6 权限审批粒度过粗**：“自动审批”等于全放行，缺能力 × 作用域矩阵。
- **P1-7 中断恢复半成品**：半轮直接丢弃，跨进程无法接力。
- **P1-8 产物预览与交付闭环断裂**：右侧只能外部打开，代码变更不是 diff，对话里没有产物卡片。
- **P1-9 数据分析被固定脚本锁死**：只有 CSV/TSV 描述统计 + RDKit，不能提交自己的分析脚本。
- **P1-10 多模态输入完全缺失**：`vision` 只是标签，请求组装无图像载荷。

**建议顺序**（调研 §7）：P0-1 + P0-2 同批 → P1-5 + P0-4 + P1-7 → P1-6 + P0-3 → P1-10/P1-8/P2 系列 → P2-13 最后。P2-15 先做“清理或接入”的决策。

### 4.2 待执行计划（已撤销执行，仅标题级）

> 该清单已拟好，但本轮按用户指示撤销执行；以下只保留标题与优先级，不展开实现细节。
>
> 注意：function 线此前已经落地了 P0-1、P0-2、P0-4 第一切片和 P1-6 的代码与测试（见 §1）。接手时先核对已有能力，避免把“已存在”当成“待从零实现”；清单中未被 function 线覆盖的部分才是新增工作量。UI 线也已在展示层覆盖 P1-8 的预览与对话内产物卡片，但 diff/变更集仍取决于 P0-1。

- **P0-1 文件工具**（文件读写/搜索/精确补丁）
- **P0-2 受限 exec**（受限命令执行）
- **P0-3 MCP 底座**（MCP / 插件 / 技能扩展点）
- **P0-4 对话内 Plan**（计划对象与多步任务）
- **P1-5 上下文**（压缩、规则文件、预算）
- **P1-6 权限矩阵**（能力 × 作用域 × 三态）
- **P1-7 检查点**（中断恢复与跨进程接力）
- **P1-8 产物闭环**（预览、diff、对话内产物卡片）
- **P1-9 数据分析**（通用计算与模板）
- **P1-10 多模态**（图片/截图输入）
- **P2-11 检索面**（第一方联网搜索）
- **P2-12 Git / 版本控制 / 代码审阅**
- **P2-13 定时 / 自动化 / 云端后台任务**
- **P2-14 上下文引用语法**（`@文件`、`#文档`、规则引用）
- **P2-15 子代理 / 团队**
- **P2-16 快捷键与命令面板**

### 4.3 关键文件路径

- 调研与设计：[Aetheris-基础Agent能力差距调研-2026-12-14.md](file:///Users/cooper/📃文件库/🛠%20项目/blender工程/Aetheris-基础Agent能力差距调研-2026-12-14.md)、[Aetheris-Agent任务流程重设计-2026-12-14.md](file:///Users/cooper/📃文件库/🛠%20项目/blender工程/Aetheris-Agent任务流程重设计-2026-12-14.md)
- 已落地切片：[AgentWorkspaceTools.swift](file:///Users/cooper/📃文件库/🛠%20项目/blender工程/ResearchOS/Sources/ResearchOS/Agent/AgentWorkspaceTools.swift)、[AgentCommandRunner.swift](file:///Users/cooper/📃文件库/🛠%20项目/blender工程/ResearchOS/Sources/ResearchOS/Agent/AgentCommandRunner.swift)、[AgentPlan.swift](file:///Users/cooper/📃文件库/🛠%20项目/blender工程/ResearchOS/Sources/ResearchOS/Agent/AgentPlan.swift)、[AgentDAGScheduler.swift](file:///Users/cooper/📃文件库/🛠%20项目/blender工程/ResearchOS/Sources/ResearchOS/Agent/AgentDAGScheduler.swift)、[AgentPermissionPolicy.swift](file:///Users/cooper/📃文件库/🛠%20项目/blender工程/ResearchOS/Sources/ResearchOS/Agent/AgentPermissionPolicy.swift)
- 主循环与工具表：[AgentRuntime.swift](file:///Users/cooper/📃文件库/🛠%20项目/blender工程/ResearchOS/Sources/ResearchOS/Agent/AgentRuntime.swift)、[AgentModels.swift](file:///Users/cooper/📃文件库/🛠%20项目/blender工程/ResearchOS/Sources/ResearchOS/Agent/AgentModels.swift)、[ResearchTools.swift](file:///Users/cooper/📃文件库/🛠%20项目/blender工程/ResearchOS/Sources/ResearchOS/Agent/ResearchTools.swift)、[AgentContextPacket.swift](file:///Users/cooper/📃文件库/🛠%20项目/blender工程/ResearchOS/Sources/ResearchOS/Agent/AgentContextPacket.swift)
- 测试：`AgentWorkspaceToolsTests.swift`、`AgentPlanTests.swift`、`AgentDAGSchedulerTests.swift`、`AgentPermissionPolicyTests.swift`

---

## 5. 接力须知

### 5.1 依赖顺序（不要打乱）

1. **P0-1 / P0-2 先行**：文件工具和受限 exec 共用“工作区写门 + 审批 + diff”；P1-9 数据分析、P1-8 预览、P2-14 引用都建立在它们之上。
2. **P0-3 等 P1-6**：MCP 必须建立在权限矩阵之上，否则外部工具无法安全接入；`开发.md` L409 已明确 MCP 等 P1-6 人工验收。
3. **P1-8 依赖 P0-1 的变更集**：没有文件写入/补丁产生的 changeset，diff 审阅和产物闭环无法成立。
4. **P0-4 / P1-7 可并行但共享状态模型**：计划对象与检查点都要落盘，先定 schema 再分头写，避免两套状态。
5. **P1-5 先于 P0-4 的完整并行化**：上下文压缩和预算模型不定，长任务并行只会更快撞窗口。
6. **P2-13 最后**：定时/后台任务依赖 P1-7 的续跑机制。

### 5.2 并行会话的文件冲突风险

当前工作区**不是 Git 仓库**，无法用 `git diff` 合并或回滚；多个会话同时改同一文件时，后写会直接覆盖。高风险热点：

| 热点文件 | 冲突来源 | 建议 |
|---|---|---|
| `AgentRuntime.swift` | function（工具循环/P0/P1-6）、security（审批门）、UI（运行状态） | 一次只允许一条线改；改前备份，改后立刻跑 `AgentRuntimeTests` |
| `AgentModels.swift` | function（Plan/工具）、UI（活动展示） | 结构化字段变更先对齐，避免各自加字段 |
| `ResearchModels.swift` / `MissionModels.swift` | function（Paper/Artifact）、UI（轮次归属/分类） | `MissionArtifact` 字段是交叉点，先合并 schema 再改逻辑 |
| `CodexConversationColumn.swift` | UI 主改；function 可能改审批/消息操作 | UI 线优先；其他人只做只读核对 |
| `MissionWorkspacePanel.swift` | UI（预览/文件树/侧边对话）、function（终端） | 先确认六主入口不变，再改内部 |
| `SettingsCatalog.swift` / `SettingsRealPages.swift` / `SettingsGenericPages.swift` | UI（复刻）、security（隐私与连接/安全页） | security 只加真实状态卡，不重排 UI 结构 |
| `MissionSandboxProfile.swift` / `MissionCodeRunner.swift` | security（Task 10 收紧）、function（P0-2 exec） | 沙箱 profile 只允许 security 定策略，function 复用不复制 |
| `Paper/*` | function 主改；UI 可能改 `PaperWorkspaceView` | 领域模型只由 function 动，UI 只读 |
| `Cloudflare/src/*` / `migrations/*` | security 主改 | 其他人不要改；本地测试用 `npm test`，不部署 |
| `开发.md` / `Aetheris-说明书.md` | 三条线都可能追加 | 指定单一写手；合并时保留他人段落，不整文件覆盖 |
| `Package.swift` / `build.sh` | 任意线新增文件时 | 新增源文件后先构建，避免 Package 目标漏项 |

另外两个现实风险：

- **状态漂移**：`security/tasks.md`、`R5 tasks.md` 的 `Status` 落后于代码；不要按状态字段安排工作，先读代码和测试。
- **说明书过期**：`Aetheris-说明书.md` L14 仍写“云端 trial 通道无需登录”，与 security 线的 beta 强制登录方向冲突；交接后需要统一口径。

### 5.3 接手第一步该先看哪些文件

按顺序读，不要一上来改代码：

1. [开发.md](file:///Users/cooper/📃文件库/🛠%20项目/blender工程/ResearchOS/开发.md) §12（L404-L411）——最近的实际产出、测试数字和已知边界。
2. [Aetheris-基础Agent能力差距调研-2026-12-14.md](file:///Users/cooper/📃文件库/🛠%20项目/blender工程/Aetheris-基础Agent能力差距调研-2026-12-14.md) §2、§4、§7——现状基线、P0/P1 结论、建议顺序。
3. 三份 tasks/spec：
   - [sci-paper tasks.md](file:///Users/cooper/📃文件库/🛠%20项目/blender工程/ResearchOS/.trae/specs/2026-12-14-sci-paper-lifecycle/tasks.md)
   - [security spec.md](file:///Users/cooper/📃文件库/🛠%20项目/blender工程/ResearchOS/.trae/specs/2026-12-14-security-foundation/spec.md)（尤其是“已确认的代码现状”和“已确认的用户决策”）
   - [R5 tasks.md](file:///Users/cooper/📃文件库/🛠%20项目/blender工程/ResearchOS/.trae/specs/2026-12-14-r5-conversation-preview-delivery-settings/tasks.md) 的 Task 11/12
4. 代码入口：
   - 论文：[PaperNodeCatalog.swift](file:///Users/cooper/📃文件库/🛠%20项目/blender工程/ResearchOS/Sources/ResearchOS/Paper/PaperNodeCatalog.swift) → [PaperModels.swift](file:///Users/cooper/📃文件库/🛠%20项目/blender工程/ResearchOS/Sources/ResearchOS/Paper/PaperModels.swift) → [PaperStore.swift](file:///Users/cooper/📃文件库/🛠%20项目/blender工程/ResearchOS/Sources/ResearchOS/Paper/PaperStore.swift) → [PaperLifecycleEngine.swift](file:///Users/cooper/📃文件库/🛠%20项目/blender工程/ResearchOS/Sources/ResearchOS/Paper/PaperLifecycleEngine.swift)
   - Agent：[AgentPermissionPolicy.swift](file:///Users/cooper/📃文件库/🛠%20项目/blender工程/ResearchOS/Sources/ResearchOS/Agent/AgentPermissionPolicy.swift) → [AgentWorkspaceTools.swift](file:///Users/cooper/📃文件库/🛠%20项目/blender工程/ResearchOS/Sources/ResearchOS/Agent/AgentWorkspaceTools.swift) → [AgentCommandRunner.swift](file:///Users/cooper/📃文件库/🛠%20项目/blender工程/ResearchOS/Sources/ResearchOS/Agent/AgentCommandRunner.swift) → [AgentPlan.swift](file:///Users/cooper/📃文件库/🛠%20项目/blender工程/ResearchOS/Sources/ResearchOS/Agent/AgentPlan.swift) → [AgentRuntime.swift](file:///Users/cooper/📃文件库/🛠%20项目/blender工程/ResearchOS/Sources/ResearchOS/Agent/AgentRuntime.swift)
   - UI：[SettingsCatalog.swift](file:///Users/cooper/📃文件库/🛠%20项目/blender工程/ResearchOS/Sources/ResearchOS/App/SettingsCatalog.swift) → [AgentActivityModels.swift](file:///Users/cooper/📃文件库/🛠%20项目/blender工程/ResearchOS/Sources/ResearchOS/Agent/AgentActivityModels.swift) → [DocumentPreviewView.swift](file:///Users/cooper/📃文件库/🛠%20项目/blender工程/ResearchOS/Sources/ResearchOS/App/DocumentPreviewView.swift) → [MissionArtifactCards.swift](file:///Users/cooper/📃文件库/🛠%20项目/blender工程/ResearchOS/Sources/ResearchOS/App/MissionArtifactCards.swift)
   - 安全：[security spec.md](file:///Users/cooper/📃文件库/🛠%20项目/blender工程/ResearchOS/.trae/specs/2026-12-14-security-foundation/spec.md) → [ConnectionPolicy.swift](file:///Users/cooper/📃文件库/🛠%20项目/blender工程/ResearchOS/Sources/ResearchOS/Services/ConnectionPolicy.swift) → [CloudSessionStore.swift](file:///Users/cooper/📃文件库/🛠%20项目/blender工程/ResearchOS/Sources/ResearchOS/Services/CloudSessionStore.swift) → [Cloudflare/README.md](file:///Users/cooper/📃文件库/🛠%20项目/blender工程/ResearchOS/Cloudflare/README.md)
5. 开工前的操作纪律：
   - 先备份要改的文件；工作区无 Git，不能依赖回滚。
   - 跑 `swift test --disable-sandbox`（或至少相关测试目标）确认基线；Cloudflare 侧在 `ResearchOS/Cloudflare` 下 `npm test`。
   - 一次只让一条线改同一热点文件；跨线改动先在本文件或会话里对齐。
   - 不部署、不写生产 Secret、不删除历史数据、不发布更新包；这些都需要用户单独批准。
