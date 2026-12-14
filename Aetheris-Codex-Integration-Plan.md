# Aetheris × openai/codex：基座复用与科研层集成方案

> 交付性质：**架构调研 + 集成方案**，不含任何代码改动。上一份代码级审计见 [Aetheris-Agent-Capability-Audit.md](file:///workspace/Aetheris-Science-Agent-5d30tzak/Aetheris-Agent-Capability-Audit.md)，本文不重复审计过程，只在其结论上做「基座可行性」判断。
> 事实口径：Codex 侧以 openai/codex 仓库文件与 developers.openai.com 官方文档为一手证据（标 `[A]`）；第三方技术文章为二手证据（标 `[B]`，仅用于官方文档未覆盖的细节）；无法证实的标 `⚠️ 未证实`。
> Aetheris 侧证据均给出工作区文件与行号。

---

## 0. 一页结论

| 必答问题 | 结论 |
|---|---|
| Codex 能不能当基座？ | **能，但只能当「Agent 运行时基座」，不能当「桌面产品基座」**。开源的是 CLI（Ratatui 终端 UI）、Rust 核心、app-server、SDK、MCP server；IDE 插件与 Codex Web 明确标注「Not open source」，桌面 App 未出现在开源组件表中 `[A]`。仓库里没有 GUI 源码。 |
| 我们的科研层怎么办？ | 论文 29 节点、画布、湿实验、交付物导出**没有对应物，必须留在 Swift**；Codex 侧只通过 MCP 工具 / 资源、AGENTS.md、Skills 感知科研域。 |
| 最推荐的路径 | **路径 A：把 Codex 作为本地 sidecar（app-server over stdio）嵌入 Aetheris，作为「工作区/代码/长任务」的 Agent 运行时；产品壳、科研域、计费与账号继续自研。** 先做 Phase 0 兼容性闸门，闸门不过则退化为路径 B（只移植运行时模式）。 |
| 最大硬风险 | **模型链路不匹配**：我们的 Cloudflare 中继是 `chat/completions` + 积分计费，Codex 走 Responses 语义（`wire_api`）`[B]⚠️`。这是「能不能接」的第一道门，不是工程细节。 |
| 第二硬风险 | **签名与更新**：sidecar 是独立 Mach-O，当前构建是 ad-hoc 签名、无公证（[build.sh](file:///workspace/Aetheris-Science-Agent-5d30tzak/build.sh#L51-L52)）。引入后必须整体走 Developer ID + notarize，且 Codex 版本只能随 App 版本升级，不能热替换。 |
| 不推荐 | **路径 C（fork Codex 改 GUI）**：开源部分没有 GUI 源码，fork 出来的是 Rust TUI，改造成 SwiftUI 产品等于重写整个 Aetheris 前端。 |

**推荐路径的工作量：L**（分 4 个阶段，Phase 0 有明确的「不通过就停」闸门）。**不建议一次性替换现有 AgentRuntime**，采用双轨运行 + 按会话切换 + 一键回滚。

---

## 1. 核实方法与证据分级

| 等级 | 来源 | 用途 |
|---|---|---|
| `[A]` 一手 | `raw.githubusercontent.com/openai/codex/main/{README.md, LICENSE, NOTICE, codex-rs/Cargo.toml, codex-rs/app-server/README.md, codex-rs/docs/codex_mcp_interface.md}`；`developers.openai.com/codex/{app-server, sdk, mcp, agent-approvals-security, concepts/sandboxing, concepts/subagents, open-source}`；`openai.com/brand`；`apache.org/licenses/LICENSE-2.0` | 架构、协议、能力边界、合规义务 |
| `[B]` 二手 | segmentfault「Codex Harness 全面开源」、codex.danielvaughan.com 系列、dev.to 源码分析 | 官方文档没写的版本号、crate 数量、压缩阈值、`wire_api` 取值 |
| `⚠️ 未证实` | 无法从一手来源确认 | 明确标注，作为 Phase 0 验证项 |

**已核实的关键事实（一手）**

1. 仓库自述是「本地运行的 coding agent」，安装方式为脚本 / npm / brew / GitHub Releases，Apache-2.0 `[A]`。
2. `codex-rs` 是 Cargo workspace，成员包含 `core`、`app-server`、`app-server-protocol`、`app-server-client`、`app-server-daemon`、`exec-server`、`sandboxing` 相关 crate、`linux-sandbox`、`execpolicy`、`hooks`、`skills`、`mcp`（`ext/mcp`、`codex-mcp`）、`memories/read|write`、`agent-roles`、`agent-message-board-client|host`、`agent-graph-store`、`plugin-host`、`code-mode-*`、`model-provider`（`model-provider-info`）等 `[A]`（`codex-rs/Cargo.toml` 的 `members` 列表）。
3. app-server 是官方定义的「把 Codex 嵌入你自己的产品」的接口，JSON-RPC 2.0，`initialize` → `initialized` 握手，Thread / Turn / Item 三原语 `[A]`。
4. 支持的传输：`stdio`（默认，JSONL）、Unix socket、WebSocket（**experimental and unsupported**）、`off` `[A]`。
5. SDK 有 TypeScript（`@openai/codex-sdk`，Node 18+）与 Python（`openai-codex`，3.10+，beta），Python SDK 明确「controls the local Codex app-server over JSON-RPC」`[A]`。
6. Codex 既可以是 MCP **客户端**（`[mcp_servers.*]`，stdio / streamable HTTP、OAuth、工具级审批 `auto|prompt|approve`）`[A]`，也可以是 MCP **服务端**（`codex mcp-server`，暴露 `thread/*`、`turn/*`、审批回调）`[A]`。
7. 沙箱：macOS 用系统 Seatbelt，Linux/WSL2 用 bubblewrap，Windows 有原生沙箱；模式为 `read-only` / `workspace-write` / `danger-full-access`；审批为 `untrusted` / `on-request` / `never`，另有 granular 与 `approvals_reviewer = "auto_review"` `[A]`。
8. 压缩：app-server 暴露 `thread/compact/start`；另有 `thread/memory/read`（线程记忆摘要）`[A]`；自动压缩阈值按模型上下文推导、约 90% `[B]`。
9. 子代理：官方文档明确「Codex can run subagent workflows by spawning specialized agents in parallel」，且**不会自动启动**，必须显式要求 `[A]`。
10. 开源边界：IDE extension 与 Codex Web 明确「Not open source」`[A]`；桌面 App 未出现在开源组件表中 `[A]`。

---

## 2. Codex 基座：实际架构与可复用边界

### 2.1 形态拆解

```
┌──────────────────────────────────────────────────────────────┐
│ 产品层（闭源）  Codex App / IDE Extension / Codex Web        │  ← 不可复用
├──────────────────────────────────────────────────────────────┤
│ 接入层（开源）  CLI(Ratatui) · app-server(JSON-RPC) · SDK    │  ← 可复用
├──────────────────────────────────────────────────────────────┤
│ 引擎层（开源）  core / protocol / tools / prompts / thread    │  ← 可复用（Rust）
│                 history / rollout / compaction / execpolicy   │
├──────────────────────────────────────────────────────────────┤
│ 边界层（开源）  sandboxing / linux-sandbox / bwrap /          │  ← 可复用
│                 windows-sandbox / network-proxy / guardian    │
├──────────────────────────────────────────────────────────────┤
│ 扩展层（开源）  MCP / skills / plugins / hooks / AGENTS.md    │  ← 我们的接入点
└──────────────────────────────────────────────────────────────┘
```

**判断**：Aetheris 要复用的是**接入层 + 引擎层 + 边界层**，产品层本来就是我们自己的 SwiftUI。这与官方定位一致：*"your application owns product context, business rules, and tools; Codex app-server provides the agent loop."* `[B]`（官方博客转述，与 `[A]` 的 app-server 文档定位一致）。

### 2.2 三层接入接口与适配度

| 接口 | 形态 | 适用 | 对 Aetheris 的适配度 |
|---|---|---|---|
| `codex exec` | 一次性非交互任务，跑完退出 | CI、批处理 | 低：无法承载多轮对话与逐动作审批 |
| Codex SDK（TS / Py） | 包一层 app-server，提供 thread/run/stream | 服务端编排、脚本 | 中：TS 需 Node 18+，Py 需 3.10+，都要在 App 里再带一个运行时；且能力是 app-server 的子集 |
| **app-server** | JSON-RPC 2.0，stdio / unix socket / ws | 产品级嵌入 | **高**：事件流、审批回调、会话恢复、压缩、MCP 全在这一层 |

**结论**：若要接，直接接 **app-server（stdio）**，SDK 只作为「以后要做独立后台服务」的备选，不作为首期方案。

### 2.3 app-server 协议要点（做客户端必须实现的最小集）

| 类别 | 方法 | 说明 |
|---|---|---|
| 握手 | `initialize` → `initialized` | 每连接一次；未初始化前所有请求被拒；可声明 `capabilities.experimentalApi` 与 `optOutNotificationMethods` `[A]` |
| 线程 | `thread/start` / `resume` / `fork` / `read` / `list` / `archive` / `delete` / `rollback` | `fork` 复制历史生成新 thread；`rollback` 丢弃最近 N 轮 `[A]` |
| 轮次 | `turn/start` / `turn/steer` / `turn/interrupt` | **`turn/steer` = 运行中追加人类输入**，对应「人类中途注入思路」 `[A]` |
| 流 | `thread/started`、`turn/started` / `turn/completed`、`item/started` / `item/completed`、`item/agentMessage/delta`、工具进度 | 正文增量与工具进度分离 `[A]` |
| 审批 | `item/commandExecution/requestApproval`（`kind: "humanCommand"`，`approvalId`，只接受 `accept` / `decline` / `cancel`）；MCP 接口侧另有 `applyPatchApproval` / `execCommandApproval`（`allow` / `deny`） | **server→client 请求**，超时/无能力客户端 = 拒绝 `[A]` |
| 压缩 | `thread/compact/start`、`thread/memory/read` | 历史压缩与记忆摘要 `[A]` |
| 旁路执行 | `command/exec`（含 stdin/PTY/resize/terminate）、`process/spawn`（experimental，**沙箱外**） | 后者是高危接口，宿主不应开放给模型 `[A]` |
| 其他 | `review/start`、`skills/list`、`plugin/*`、`marketplace/*`、`model/list`、`collaborationMode/list` | 评审、技能、插件市场、模型目录 `[A]` |

**协议风险**：app-server 有大量 `experimental` 方法与被 capability 门控的字段，且官方对 WebSocket 明确「unsupported」。→ 生产必须用 **stdio**，客户端必须做**能力探测 + 版本 pin**，不能假设字段稳定。

### 2.4 工具集与扩展点：**没有「注册宿主原生工具」的 API**

- Codex 自身工具面是 coding 向：shell 执行、`apply_patch`、计划更新、文件搜索、web search、图片查看、MCP 工具、review 等 `[A]/[B]`。
- 宿主能插入能力的**唯一稳定通道**是：
  1. **MCP server**（stdio / streamable HTTP；工具级审批；`instructions` 字段作为服务级指引）`[A]`
  2. **AGENTS.md** 项目规则 `[A]`
  3. **Skills**（`skills/list`、`skills/changed`）与 **Plugins**（`plugin/install`、marketplace）`[A]`
  4. **Hooks**（`hooks` crate，生命周期钩子）`[A]/[B]`
  5. **config.toml**（`model_providers`、`mcp_servers`、`rules`、permissions）`[A]`
- app-server 的 API 列表里**没有** `tools/register` 一类方法 `[A]`（基于官方 API 总览，⚠️ 若未来新增需复核）。

**这对 Aetheris 是决定性约束**：现有 23 个工具（检索、工作区、浏览器、笔记）**不能直接注册进 Codex**，必须重写为一个本地 MCP server；或者放弃工具复用，只复用 Agent 循环。

### 2.5 沙箱与审批：能力更强，但语义是「coding 沙箱」

| 维度 | Codex `[A]` | Aetheris 现状 |
|---|---|---|
| macOS 机制 | Seatbelt（系统原生） | `sandbox-exec` + 自写 profile（[MissionSandboxProfile.swift](file:///workspace/Aetheris-Science-Agent-5d30tzak/Sources/ResearchOS/Mission/MissionSandboxProfile.swift#L50-L101)） |
| 模式 | `read-only` / `workspace-write` / `danger-full-access` | 能力 × 作用域矩阵，6 能力 × 3 作用域（[AgentPermissionPolicy.swift](file:///workspace/Aetheris-Science-Agent-5d30tzak/Sources/ResearchOS/Agent/AgentPermissionPolicy.swift#L5-L66)） |
| 审批档位 | `untrusted` / `on-request` / `never` + granular + auto_review | `manual` / `automatic` 两档 |
| 网络 | 默认关闭；`network_access` + `network_proxy` 域名白名单、DNS rebinding 检查 | 运行时强制 `networkAllowed: false`（[AgentRuntime.swift](file:///workspace/Aetheris-Science-Agent-5d30tzak/Sources/ResearchOS/Agent/AgentRuntime.swift#L1615-L1623)） |
| 保护路径 | `.git` / `.agents` / `.codex` 只读；`writable_roots` 可扩展 | 内部 Store 文件与目录保留（[AgentWorkspaceTools.swift](file:///workspace/Aetheris-Science-Agent-5d30tzak/Sources/ResearchOS/Agent/AgentWorkspaceTools.swift#L133-L139)） |
| 命令策略 | `rules` + `execpolicy` 前缀匹配、exact-path 优先级、`prompt-user` 强制人工检查点 | argv 白名单 + `sandbox-exec` + 超时 + 进程组 kill（[AgentCommandRunner.swift](file:///workspace/Aetheris-Science-Agent-5d30tzak/Sources/ResearchOS/Agent/AgentCommandRunner.swift#L11-L65)） |

**关键安全事实（必须写进设计约束）**：Codex **不沙箱化 stdio MCP server** `[B]`，而 MCP 规范本身也明确 stdio 客户端与服务端共享同一信任域（"the client and a stdio server share one trust domain"）`[A]`（MCP 官方文档）。→ 我们把科研工具做成 MCP server 后，**它运行在 Codex 沙箱之外，以自己的用户权限运行**。因此：

> **科研工具的最小权限必须由 Aetheris 自己的 MCP server 内部实施，不能依赖 Codex 的沙箱或审批。**

这也直接推翻了「接了 Codex 就能自动获得更安全的科研工具执行」这个假设。

### 2.6 记忆与压缩：正好补上我们最大的一条 P1

- 自动压缩：接近上下文上限时用 LLM 生成结构化摘要替换早期历史，原工具输出被永久丢弃 `[B]`；阈值 `model_auto_compact_token_limit` 默认按 `model_context_window` 推导（约 90%）`[B]`。
- 手动/外部触发：`thread/compact/start` `[A]`。
- 线程记忆：`thread/memory/read` 返回摘要，可配置记忆版本 `[A]`；仓库有 `memories/read`、`memories/write`、`ext/memories` crate `[A]`。
- 工具输出上限：`tool_output_token_limit`（限制写入历史的单个工具结果）`[B]`。
- 对比 Aetheris：只有字符预算裁剪（12k–96k 字符，[AgentModels.swift](file:///workspace/Aetheris-Science-Agent-5d30tzak/Sources/ResearchOS/Agent/AgentModels.swift#L68-L88)）+ 超 720k 直接终止（[AgentPlan.swift](file:///workspace/Aetheris-Science-Agent-5d30tzak/Sources/ResearchOS/Agent/AgentPlan.swift#L255-L266)），**没有摘要**。这是审计列出的 P1 长会话阻断。

### 2.7 多代理：比我们「能跑」，但不替我们「会编排」

- Codex 可并行 spawn 子代理，各自独立线程与沙箱，只回传摘要；**只在显式要求时启动**，不自动分解任务 `[A]`。
- 线程原语支持 `thread/fork`、`thread/list` 的 `parentThreadId` 过滤（experimental）`[A]`；仓库有 `agent-roles`、`agent-message-board-*`、`agent-graph-store` crate `[A]`。
- 对照 Aetheris：有 `AgentTeam` 模型与召集人规划（最多 4 步），但 `sendTeam` 无调用点、UI 未挂载（审计 P1 死功能）。
- **判断**：Codex 提供了「子代理运行时」，但**编排策略仍由提示词与宿主决定**。我们的科研分工（文献 / 统计 / 写作 / 审稿）不会自动出现，需要写成 MCP 工具或 agent 配置。

### 2.8 分发与运行时依赖

- Codex 以独立可执行文件分发（macOS arm64 / x86_64 tarball、npm、brew）`[A]`。
- 无运行时托管依赖，发布为单文件可执行；只有 SDK 需要 Node/Python。
- **对 Aetheris 的含义**：sidecar 是「多带一个几十 MB 级二进制 + 沙箱 helper」，不引入 Node/Python 运行时；但引入**双架构产物、逐 Mach-O 签名、公证、更新体积**四件事。

### 2.9 事实清单（可直接写进 ADR）

| # | 事实 | 等级 |
|---|---|---|
| 1 | IDE 插件与 Codex Web 明确不开源；桌面 App 未列入开源组件表（推断其 GUI 不在仓库） | `[A]` |
| 2 | app-server 是官方产品嵌入面，JSON-RPC 2.0 + stdio/unix/ws | `[A]` |
| 3 | Thread/Turn/Item 模型；`turn/steer` 支持运行中注入 | `[A]` |
| 4 | 宿主工具只能通过 MCP / Skills / Plugins / Hooks 注入 | `[A]` |
| 5 | 审批是 server→client 请求，需客户端显式应答 | `[A]` |
| 6 | macOS 沙箱为 Seatbelt，模式/审批三档 | `[A]` |
| 7 | stdio MCP server 不受 Codex 沙箱保护 | `[A]`（MCP 规范）+ `[B]` |
| 8 | 自动压缩存在，阈值约 90% 上下文 | `[B]` |
| 9 | 子代理并行存在，但必须显式触发 | `[A]` |
| 10 | `wire_api` 当前仅支持 `responses` | `[B]⚠️` 必须 Phase 0 验证 |

---

## 3. 差异矩阵（9 维）

> 「可复用边界」列回答的是：这一维我们能从 Codex 拿走什么、必须自己补什么。

| # | 维度 | Codex（核实） | Aetheris 现状（证据） | 可复用边界 | 结论 |
|---|---|---|---|---|---|
| 1 | **UI 与交互** | 开源侧只有 Ratatui TUI；产品级 GUI（App/IDE/Web）闭源 `[A]`；app-server 事件流足以自绘 | SwiftUI 原生，四模式（对话/画布/并排/运行记录）[CodexWorkspaceView.swift](file:///workspace/Aetheris-Science-Agent-5d30tzak/Sources/ResearchOS/App/CodexWorkspaceView.swift#L4-L11)；正文仅 inline Markdown、diff 纯文本（审计 P2） | **0 复用 UI**；只复用事件语义（`item/agentMessage/delta` 等）来驱动现有视图 | 自研 UI 保留，按 Item 类型补渲染器 |
| 2 | **运行时语言与架构** | Rust workspace（~70 crates）`[B]`，进程内 agent loop，SQLite/rollout 持久化 `[A]` | Swift 单 target、零第三方依赖 [Package.swift](file:///workspace/Aetheris-Science-Agent-5d30tzak/Package.swift#L1-L20)；`AgentRuntime` 手写循环（[AgentRuntime.swift](file:///workspace/Aetheris-Science-Agent-5d30tzak/Sources/ResearchOS/Agent/AgentRuntime.swift#L614-L620)） | 可整段复用引擎；**不可以在 Swift 内链接 Rust 引擎**（无稳定 C ABI），只能进程级通信 | 只做进程级 sidecar，不做库级嵌入 |
| 3 | **工具集** | 编码/命令/补丁/搜索/图片/评审；扩展靠 MCP/Skills `[A]` | 23 个工具：7 研究 + 9 工作区 + 6 浏览器 + 笔记（[ResearchTools.swift](file:///workspace/Aetheris-Science-Agent-5d30tzak/Sources/ResearchOS/Agent/ResearchTools.swift#L27-L71)） | Codex 自带命令/补丁/搜索可替换我们的 `exec_command`/`write_file`；科研工具**必须重写为 MCP** | 工具层是**重写**，不是复用 |
| 4 | **MCP** | 客户端 + 服务端双向；stdio/HTTP、OAuth、工具级审批 `[A]` | 完全缺失，设置页标注未开放（[SettingsCatalog.swift](file:///workspace/Aetheris-Science-Agent-5d30tzak/Sources/ResearchOS/App/SettingsCatalog.swift#L673-L690)） | **纯增量**：接 Codex 即获得 MCP 客户端；我们的科研工具顺势成为 MCP server | 这是选 Codex 的最大收益之一 |
| 5 | **沙箱与权限** | Seatbelt/bwrap/Windows；3 沙箱模式 + 3 审批档 + granular + rules + network proxy `[A]` | `sandbox-exec` + argv 白名单 + 6×3 权限矩阵（[AgentPermissionPolicy.swift](file:///workspace/Aetheris-Science-Agent-5d30tzak/Sources/ResearchOS/Agent/AgentPermissionPolicy.swift#L5-L66)、[AgentCommandRunner.swift](file:///workspace/Aetheris-Science-Agent-5d30tzak/Sources/ResearchOS/Agent/AgentCommandRunner.swift#L85-L193)） | 命令沙箱可整体让渡给 Codex；**研究工具的域权限必须留在我们这侧** | 双沙箱并存，需明确边界（见 5.4） |
| 6 | **记忆与压缩** | 自动压缩 + `thread/compact/start` + thread memory 摘要 `[A]/[B]` | 仅字符预算裁剪，无摘要，超限终止（[AgentContextPacket.swift](file:///workspace/Aetheris-Science-Agent-5d30tzak/Sources/ResearchOS/Agent/AgentContextPacket.swift#L171-L213)、[AgentPlan.swift](file:///workspace/Aetheris-Science-Agent-5d30tzak/Sources/ResearchOS/Agent/AgentPlan.swift#L255-L266)）；`PROJECT_MEMORY.md` 为跨任务接力 | 压缩机制可直接复用；我们的分层记忆（PaperMemory / PROJECT_MEMORY）继续做**领域记忆**，通过 MCP 资源暴露 | 收益明确：补齐 P1 长会话阻断 |
| 7 | **多代理** | 并行子代理，显式触发，独立线程/沙箱，回传摘要 `[A]`；有 agent-roles / message-board crate `[A]` | 团体模型 + 召集人规划，但入口不可达（审计 P1 死代码） | 运行时可复用；**科研角色编排需自建**（agent 配置 + 提示词） | 我们补「编排」，Codex 提供「执行」 |
| 8 | **领域层**（论文 29 节点 / 画布 / 湿实验） | **无对应概念**：无画布、无论文生命周期、无湿实验脚本、无交付物导出 | 七阶段（[PaperModels.swift](file:///workspace/Aetheris-Science-Agent-5d30tzak/Sources/ResearchOS/Paper/PaperModels.swift#L178-L203)）、N1–N29 目录（[PaperNodeCatalog.swift](file:///workspace/Aetheris-Science-Agent-5d30tzak/Sources/ResearchOS/Paper/PaperNodeCatalog.swift#L475)）、画布 DAG 并行执行（[WorkflowExecution.swift](file:///workspace/Aetheris-Science-Agent-5d30tzak/Sources/ResearchOS/Workflow/WorkflowExecution.swift#L686-L707)）、导出 MD/HTML/PPTX/LaTeX（[ResearchExport.swift](file:///workspace/Aetheris-Science-Agent-5d30tzak/Sources/ResearchOS/Export/ResearchExport.swift)） | **0 复用，100% 保留**；反向通过 MCP 工具把画布/论文能力暴露给 Codex | 这是 Aetheris 的护城河，不能迁 |
| 9 | **分发方式** | 独立可执行文件 + npm/brew，面向 CLI 场景；没有 macOS `.app` 形态的分发/公证方案 `[A]` | 自建 zip + Ed25519 manifest + SHA-256 + 路径白名单（[AppUpdateManager.swift](file:///workspace/Aetheris-Science-Agent-5d30tzak/Sources/ResearchOS/Services/AppUpdateManager.swift#L413-L443)、[Cloudflare/src/updates.js](file:///workspace/Aetheris-Science-Agent-5d30tzak/Cloudflare/src/updates.js)）；ad-hoc 签名、无公证（[build.sh](file:///workspace/Aetheris-Science-Agent-5d30tzak/build.sh#L51-L52)） | Codex 的发布流水线不可复用；我们需把 Codex 二进制纳入自己的签名/公证/清单 | 分发复杂度上升一档（见 5.6） |

**矩阵读法**：Codex 真正能替我们的是 **2、4、5（命令沙箱部分）、6、7（执行层）**；不能替的是 **1、8**；**3、9 是混合**——工具要重写，分发要加码。

---

## 4. 四条路径对比

> 工作量口径：**S** ≈ 单点改造，**M** ≈ 一个子系统替换，**L** ≈ 跨层重构并影响发布/签名/计费。不含时间估算。

### 路径 A：Codex 作为本地 sidecar（app-server over stdio）

**形态**：Aetheris 进程内起 `codex app-server` 子进程；Swift 侧实现 JSON-RPC 客户端；每个会话映射一个 Thread；研究工具以本地 MCP server 注册进 Codex；画布/论文以 MCP 工具 + 资源暴露。

| 项 | 评估 |
|---|---|
| 复用度 | 高：agent loop、命令沙箱、审批、压缩、MCP、子代理、线程持久化 |
| 工作量 | **L** |
| 主要风险 | ① 模型链路（Responses vs chat/completions）；② 签名/公证/包体；③ app-server 实验性接口漂移；④ 双沙箱语义冲突；⑤ Codex 遥测/账号默认行为 |
| 适用 | 代码/工作区/长任务类会话；需要 MCP、压缩、子代理的场景 |
| 结论 | **推荐**，但必须带 Phase 0 闸门与按会话开关 |

### 路径 A'：通过 SDK 接（TS / Python）

| 项 | 评估 |
|---|---|
| 复用度 | 中：SDK 是 app-server 的封装，能力是子集 |
| 工作量 | M（若另起本地服务）/ L（若塞进 macOS App） |
| 风险 | 需要额外运行时（Node 18+/Python 3.10+），签名与包体更复杂；Python SDK 仍标 beta `[A]` |
| 结论 | **不作为首期**；只在「未来做独立后台编排服务」时考虑 |

### 路径 B：只移植运行时模式（不引入 Codex 进程）

把我们缺的模式在 Swift 里补齐：上下文压缩（摘要 + 工具结果淘汰）、只读工具并行、审批档位扩展、stdio MCP 客户端、worktree 隔离、AGENTS.md、hooks。

| 项 | 评估 |
|---|---|
| 复用度 | 低（只复用设计，不复用代码） |
| 工作量 | **M**（压缩 + MCP 客户端 + 并行是三个独立子系统） |
| 风险 | 沙箱/审批/压缩都要自己维护；与 Codex 的差距会持续存在（它迭代很快）；但**零许可证/商标/签名风险** |
| 结论 | **兜底方案**；也是 Phase 0 闸门失败后的退路 |

### 路径 C：fork Codex 改 GUI

| 项 | 评估 |
|---|---|
| 复用度 | 引擎 100%，但 UI 需从零写 |
| 工作量 | **L**（表面看是改 UI，实际是重做一个 SwiftUI 产品 + 放弃现有 466 项测试基座） |
| 风险 | 开源仓库没有 GUI 源码 `[A]`；fork 后要自己跟上游合并；科研域（路径 8）仍要重写；品牌上更像「Codex 换皮」，商标风险最高 |
| 结论 | **不推荐** |

### 路径 D：维持自研，只补差距

| 项 | 评估 |
|---|---|
| 复用度 | 0 |
| 工作量 | M（按审计 Top10 逐项补） |
| 风险 | 补完仍是「追赶态」；MCP/压缩/子代理三块自研成本被低估；但产品完全可控 |
| 结论 | 与 B 实为同一路线，作为长期基线与回滚目标 |

### 对比总表

| 路径 | 复用引擎 | 复用 UI | 科研域改动 | 工作量 | 合规风险 | 推荐度 |
|---|---|---|---|---|---|---|
| **A sidecar（app-server）** | 高 | 无 | 需 MCP 化 | **L** | 中（Apache 合规易，商标需注意） | ★★★★★ |
| A' SDK | 中 | 无 | 需 MCP 化 | M–L | 中 | ★★ |
| B 移植模式 | 低 | 保留 | 无 | **M** | 无 | ★★★（兜底） |
| C fork 改 GUI | 高 | 无 | 重写 | **L** | **高**（商标/品牌） | ★ |
| D 纯自研 | 0 | 保留 | 无 | M | 无 | ★★★ |

### 推荐：**A 为主、B 为退路、D 为基线、C 出局**

理由（按权重）：

1. **A 正好补在我们最痛的三处**：无压缩（P1）、无 MCP、审批/沙箱档位不足。这三项自研成本远高于「接一个 app-server」。
2. **A 不动护城河**：论文/画布/湿实验/导出全部留在 Swift，不被 Codex 的 coding 语义污染。
3. **A 的失败模式是可控的**：Phase 0 用「模型链路 + 签名 + MCP 桥」三个 spike 判定；不通过就退 B，不会产生不可逆迁移。
4. **C 的前提不成立**：没有 GUI 源码，fork 等于重写前端，还把品牌风险拉满。

---

## 5. 若走 sidecar：落地设计

### 5.1 进程生命周期

```
App 启动
  └─ RuntimeSupervisor（actor，单例）
       ├─ 惰性启动：首个「Codex 模式」会话创建时才 spawn（避免冷启动负担）
       ├─ spawn: codex app-server --listen stdio://
       │    env: CODEX_HOME=<AppSupport>/Aetheris/CodexRuntime
       │         PATH 最小化；不继承用户 shell 配置
       ├─ handshake: initialize(clientInfo{name:"aetheris"}) → initialized
       ├─ 健康：进程存活 + JSON-RPC 心跳（自定义 ping 或 thread/list）
       ├─ 退出：先 turn/interrupt → 等待 turn/completed → stdin EOF → SIGTERM → SIGKILL（进程组）
       └─ 崩溃：指数退避重启（上限 3 次），重启后 thread/resume 恢复
```

要点：

- **不要一个会话一个 app-server**：连接级 `initialize` 一次即可服务多 Thread；多实例会争抢 `CODEX_HOME` 与登录态。
- `--listen stdio://` 是唯一生产选项；WebSocket 官方标注 unsupported `[A]`。
- 关闭 `process/spawn`、`thread/shellCommand` 这类「沙箱外执行」能力的暴露面（`[A]` 明确 `thread/shellCommand` 在沙箱外全权限运行）。
- 休眠/唤醒：macOS 唤醒后校验子进程与连接；失效则重建连接并 `thread/read` 对齐状态。

### 5.2 协议与事件映射（Swift 侧要实现的表）

| app-server 事件 | Aetheris 现有模型 | 处理 |
|---|---|---|
| `item/agentMessage/delta` | `state.streamingText` | 增量追加，沿用现有流式渲染 |
| `item/reasoning/*` | `AgentRunEvent.Kind.reasoning` | 折叠展示，不进入正文 |
| `item/commandExecution/*` | `ToolCallStep` + 命令审批 UI | 复用现有 argv 展示与超时提示 |
| `item/fileChange/*` | 现有 diff 卡片（纯文本） | Phase 2 再接语法高亮 |
| `item/mcpToolCall` | 新工具类型 | 展示为「科研工具」分组，带来源 server 名 |
| `turn/started` 与 `turn/completed` | `agent_turn_started/completed` | 保留现有运行记录事件流 |
| `item/*requestApproval` | 现有审批弹窗 | **必须应答**；无应答 = 拒绝，要给出明确 UI |
| `thread/compact/*` | 新增「上下文已压缩」事件 | 让用户可见，避免「模型怎么忘了」的困惑 |
| `turn/steer` | 画布/对话的「中途注入」 | 直接支撑审计里的「人类注入思路」缺口 |

**双写要求**：Codex 的 rollout 日志与我们现有 `AgentRunEvent` 都保留。前者用于恢复，后者用于审计与用户可见运行记录（现有 `InterruptedTurnRecovery` 的恢复语义可复用，[InterruptedTurnRecovery.swift](file:///workspace/Aetheris-Science-Agent-5d30tzak/Sources/ResearchOS/Agent/InterruptedTurnRecovery.swift#L8-L40)）。

> 事件名口径：上表 `item/*` 为按官方文档描述归类的写法；**精确的 item 子类型与字段必须以 `codex app-server generate-ts` 生成的 schema 为准**（官方文档亦要求按版本生成）`[A]`，客户端不要手写假设。

### 5.3 科研工具如何暴露给 Codex

**唯一正确做法：本地 MCP server（stdio），由 Aetheris 提供可执行入口。**

```
Aetheris.app/Contents/MacOS/Aetheris --mcp-research   ← 同一二进制带子命令，避免多一份签名产物
```

在 `config.toml` 中注册：

```toml
[mcp_servers.aetheris_research]
command = "/Applications/Aetheris.app/Contents/MacOS/Aetheris"
args = ["--mcp-research", "--workspace", "<任务目录>"]
env = { AETHERIS_SESSION = "<会话ID>" }
startup_timeout_sec = 10
tool_timeout_sec = 120
default_tools_approval_mode = "prompt"
```

工具清单建议（按价值排序，一期只做只读）：

| 工具 | 类型 | 说明 | 一期 |
|---|---|---|---|
| `literature_search` / `literature_fetch` | 只读 | Crossref / 题录（复用现有 `LiteratureSearchClient`） | ✅ |
| `workflow_describe` | 只读 | 返回画布节点/边/端口/注释的 JSON 快照 | ✅ |
| `paper_node_read` / `paper_stage_status` | 只读 | 论文 N1–N29 状态与产物 | ✅ |
| `project_memory_read` | 只读 | PROJECT_MEMORY.md / PaperMemory | ✅ |
| `artifact_list` / `artifact_read` | 只读 | 交付物索引与内容 | ✅ |
| `dataset_stats` | 只读 | 现有数据集统计 | ✅ |
| `workflow_propose` | 写（提案） | 生成图 diff，**人工批准后**落盘 | 二期 |
| `paper_node_update` | 写（提案） | 同上 | 二期 |
| `artifact_export` | 写 | MD/HTML/PPTX/LaTeX | 二期 |
| `browser_*` | 受控 | 复用现有 WKWebView 宿主，**由 MCP server 内部审批** | 三期 |

**必须注意**：

1. MCP stdio server 不在 Codex 沙箱内 → 每个工具入口都要重做参数校验、路径越界检查（可复用 [AgentWorkspaceTools.swift](file:///workspace/Aetheris-Science-Agent-5d30tzak/Sources/ResearchOS/Agent/AgentWorkspaceTools.swift#L351-L391) 的路径与符号链接校验逻辑）。
2. 工具返回内容会进入 Codex 上下文 → 必须做长度上限与敏感字段脱敏（复用现有 24k 截断策略，[ResearchTools.swift](file:///workspace/Aetheris-Science-Agent-5d30tzak/Sources/ResearchOS/Agent/ResearchTools.swift#L368-L369)）。
3. `instructions` 字段要写清「这是科研域工具，不是编码工具」，官方建议前 512 字符自包含 `[A]`。
4. 通过 AGENTS.md 把科研规范注入（每个任务目录生成一份），比塞进 system prompt 更稳。

### 5.4 权限与审批映射（有损，必须明说）

| Aetheris 策略 | 映射到 Codex | 损失 | 补偿 |
|---|---|---|---|
| 读工作区 = allow | `sandbox_mode = read-only` 或 `workspace-write`，`approval_policy = never` | 失去「按子目录」粒度 | 用 `writable_roots` 收窄；域内读取由 MCP 工具自己判 |
| 写文件 = ask | `workspace-write` + `on-request` + 文件变更审批请求 | Codex 的补丁审批是「整次变更」，不是「逐文件」 | 复用现有 diff 审批 UI，按 item 展示 |
| 命令 = ask | `workspace-write` + `on-request`（可加 `rules` 前缀） | 我们的 argv 白名单与 Codex 的 rules 不是同一语义 | 命令类交给 Codex 沙箱；高危前缀写成 `rules` 的 prompt-user |
| 网络 = deny | `sandbox_workspace_write.network_access = false`（默认） | 无 | 保持默认，不开 proxy |
| 全局作用域 = deny | 无对应概念（Codex 只有 writable roots） | 语义缺口 | 在 MCP 层拒绝，并在 UI 上明确「Codex 模式不支持全局写入」 |
| 浏览器动作 = ask | 无法映射（Codex 无浏览器） | 完全丢失 | 浏览器仍走我们的 MCP 工具 + 自有审批，不经 Codex |
| 审计日志 | Codex rollout + 我们的 audit | 两套事实源 | 双写，以我们的 audit 为合规口径 |

**结论**：**不要把 Codex 的审批当作我们的权限系统**。正确分层是：

- **外层（Aetheris）**：决定「这次会话允许 Codex 用什么沙箱模式、能用哪些 MCP 工具」——这是硬边界。
- **内层（Codex）**：决定「命令在沙箱里怎么跑、什么时候问人」——这是体验层。
- **域层（MCP server）**：决定「科研工具能不能碰这个项目/这份数据」——这是业务权限。

### 5.5 数据落盘与隐私

| 数据 | 位置 | 说明 |
|---|---|---|
| 现有会话/工作区 | `~/Library/Application Support/Aetheris/{agent-workspace.json, workspace.json}`（[AgentStore.swift](file:///workspace/Aetheris-Science-Agent-5d30tzak/Sources/ResearchOS/Agent/AgentStore.swift#L43-L50)、[WorkspaceStore.swift](file:///workspace/Aetheris-Science-Agent-5d30tzak/Sources/ResearchOS/Services/WorkspaceStore.swift#L71-L89)） | 不变 |
| Codex 运行态 | `.../Aetheris/CodexRuntime/`（`CODEX_HOME` 重定向） | **禁止写 `~/.codex`**，否则与其他 Codex 安装互相污染，且卸载残留 |
| Codex 会话日志（rollout） | `CodexRuntime/sessions/` | **含完整对话与工具输出**，需纳入隐私政策与「清理数据」入口 |
| 任务目录 | 现有 Mission 目录 | 作为 `cwd` 与唯一 `writable_roots` |
| 双写事件 | 现有 `AgentRunEvent` 存储 | 保留，作为用户可见运行记录 |

**隐私要点**：rollout 是明文历史；需要提供「清除 Codex 运行数据」按钮，并在设置页标注与现有 `LegacyConnectionDataCleaner` 同级的清理能力。

### 5.6 签名、公证与更新

当前状态：`codesign --force --deep --sign -`，ad-hoc，无公证（[build.sh](file:///workspace/Aetheris-Science-Agent-5d30tzak/build.sh#L51-L52)）；说明书亦自认「不要作为对外正式分发包」（[Aetheris-说明书.md](file:///workspace/Aetheris-Science-Agent-5d30tzak/Aetheris-说明书.md#L217)）。

引入 sidecar 后的硬要求：

1. **逐 Mach-O 签名**：`Contents/MacOS/Aetheris`、`Contents/Resources/CodexRuntime/codex`（及沙箱 helper，如有）都要单独签名；`--deep` 不能作为发布手段。
2. **Hardened Runtime + 公证**：Developer ID Application 证书 → `notarytool submit` → `stapler staple`。分发形态**不能走 Mac App Store**（App Sandbox 不允许 spawn 任意子进程与 Seatbelt）。
3. **通用二进制**：arm64 + x86_64 两份 Codex 产物，或一份 universal；需在 CI 里校验架构与版本。
4. **不能热更新 Codex**：替换已签名 App 内的二进制会破坏签名。→ **Codex 版本随 App 版本走**；更新仍走现有 Ed25519 manifest + SHA-256（[AppUpdateManager.swift](file:///workspace/Aetheris-Science-Agent-5d30tzak/Sources/ResearchOS/Services/AppUpdateManager.swift#L413-L443)），整包升级。
5. **许可证随包**：`LICENSE`、`NOTICE` 必须进 `Contents/Resources/CodexRuntime/` 与「关于」面板。
6. **验证项 `⚠️`**：Seatbelt（`sandbox-exec`）在 Hardened Runtime + 公证后的行为、以及 Codex 子进程继承签名与权限的情况，必须在真机验证；这是 Phase 0 的 KPI 之一。

### 5.7 崩溃恢复

| 故障 | 处理 |
|---|---|
| app-server 异常退出 | Supervisor 捕获 `terminationHandler` → 退避重启 → `initialize` → `thread/resume(threadId)`；把中断的 turn 标为「已中断」 |
| Turn 卡死 | `turn/interrupt`；超时后重启进程；保留半截输出（复用现有取消语义） |
| 审批请求悬挂 | 客户端断开时 Codex 视为拒绝 `[A]`；重启后按 replay 流程重新展示，UI 需去重 |
| 优雅关闭被拒 | JSON-RPC `-32600` + `reason: "serverShuttingDown"` `[A]`，客户端应停止派发新 turn |
| 孤儿进程 | 启动时扫描 `CodexRuntime/*.pid`，校验归属后 kill；退出时对进程组发信号 |
| 数据不一致 | 以我们的 `agent-workspace.json` 为权威会话索引，`threadId` 仅作外键；对不上则新建 Thread 并提示「上下文已重置」 |

### 5.8 包体与依赖约束

- Codex 是独立可执行文件，**不引入 Node/Python**（只有 SDK 才需要）`[A]`。
- 体积：需要实测；作为发布门禁的一项（例如整包增长阈值）。
- 冷启动：惰性启动 + 预热（首个会话创建时后台 `thread/start`）。
- 兼容性：`codex --version` 与 app-server 能力探测（`experimentalFeature/list`、`model/list`）决定 UI 是否展示相关功能 `[A]`。

---

## 6. 许可证与商标合规

### 6.1 Apache-2.0 义务（我们分发二进制，必然触发）

| 义务 | 说明 | 落地 |
|---|---|---|
| 附许可证副本 | 必须给接收者一份 Apache-2.0 | `Contents/Resources/CodexRuntime/LICENSE` |
| **NOTICE 可读副本** | 仓库确有 `NOTICE`，内容含 *OpenAI Codex / Copyright 2025 OpenAI*，并声明包含 **Ratatui（MIT）** 代码及其版权 | 必须原样复制到包内 + 「关于 → 第三方声明」；**Ratatui 的 MIT 声明不能删** |
| 修改文件标注 | 若我们改 Codex 源码，须在改动文件加显著修改说明 | 尽量**不改**；必须改时保留 patch 集并标注 |
| 专利授权 | Apache-2.0 含专利许可；若发起专利诉讼则终止 | 无需动作，但需知悉 |
| 商标 | §6 明确**不授予商标许可** | 见 6.2 |

### 6.2 商标与品牌

一手依据：OpenAI《Design Guidelines》明确 OpenAI 名称、Logo、ChatGPT/GPT 等为 OpenAI 财产；不得暗示背书、不得比自有品牌更醒目、**不允许在 App 标题中使用模型名**（因为会混淆用户并触发执法机制）`[A]`。

建议命名与文案：

| 场景 | 建议 | 禁止 |
|---|---|---|
| App 名称 | **Aetheris**（保持现有 `Aetheris.app`、`local.aetheris.desktop`） | `Aetheris Codex`、`Codex for Research` |
| 功能命名 | 「Aetheris 工作区 Agent（由 Codex 运行时驱动）」 | 「Codex 模式」作为产品主名 |
| 关于页 | 第三方组件区块列出 *Codex CLI (Apache-2.0, © OpenAI)* 与 NOTICE 全文 | 使用 OpenAI 花瓣 Logo |
| 宣传语 | 「内置开源 Codex 运行时」 | 「OpenAI 官方合作 / 官方版」 |
| Bundle ID / 域名 | 保持 `aetheris.*` | 含 `openai` / `codex` 的标识符 |

**法务建议**：上线前让法务复核「Codex」作为描述性使用（nominative fair use）的边界；不要注册含 Codex 的商标。

### 6.3 其他合规点

- **遥测**：仓库有 `analytics`、`feedback` 等 crate `[A]`，且 app-server 文档提到企业合规日志平台 `[A]`。必须审计并关闭非必要上报，并在隐私政策披露。`⚠️` 具体开关需读源码/实测。
- **账号体系**：Codex 默认走 ChatGPT 登录或 API Key；我们应配置自定义 provider 指向自己的中继，避免用户被迫登录 OpenAI。`⚠️` 需验证 `model_providers` 是否能完全替代内置 provider。
- **数据出境**：若用户选自定义 provider（如 OpenAI 直连），科研数据出境需在 UI 明示；云端中继路径保持现有合规叙事。
- **出口管制/使用政策**：嵌入 Codex 不改变我们自己的使用政策，但需在条款中说明「Agent 运行时由第三方开源组件提供」。

---

## 7. 迁移步骤

> **先接哪一层**：先接 **app-server 的 thread/turn 事件流 + 只读 MCP 工具**（Phase 1），把「对话能跑通、审批能往返、数据能隔离」验证掉；**写文件、跑命令、画布写回一律放到 Phase 2/3**。理由：只读路径不触发权限语义冲突，也不改现有数据 schema，回滚成本最低。

### 阶段总览

| 阶段 | 目标 | 产出 | 退出条件（Gate） |
|---|---|---|---|
| **Phase 0** | 可行性闸门（不写产品代码） | 3 个 spike 报告 | 三项全绿才进入 Phase 1 |
| **Phase 1** | 只读旁路 | 新「工作区 Agent」会话，只读 MCP 工具 | 双轨稳定、可一键关闭 |
| **Phase 2** | 写路径 | 文件写 + 命令 + 审批映射 | 审批往返与 diff 体验达标 |
| **Phase 3** | 科研域 MCP 化 | 画布/论文/导出工具 | 领域能力对等或超过旧引擎 |
| **Phase 4** | 收敛 | 旧 loop 降级为「轻量对话」 | 回滚演练通过 |

### Phase 0：三个 Spike（决定「接不接」）

**S1 模型链路**：用我们 Cloudflare 中继跑通 Codex。

- 验证 `model_providers` + `wire_api` 是否只支持 `responses` `[B]⚠️`；若是，需要在 Worker 增加 **Responses ↔ Chat Completions 适配层**（工具调用、流式增量、usage、reasoning 字段）。
- 验证积分计费在流式与工具调用下仍准确（现有 `getRequestCharge`/`saveRequestCharge`，[relay.js](file:///workspace/Aetheris-Science-Agent-5d30tzak/Cloudflare/src/relay.js#L1-L16)）。
- 验证上下文窗口与 `model_context_window` 配置能让自动压缩正确触发。
- **不过则退路径 B。**

**S2 签名与沙箱**：把 Codex 二进制放进 App bundle，Developer ID 签名 + 公证，真机跑 `workspace-write` + Seatbelt，确认子进程、PTY、`sandbox-exec` 在 Hardened Runtime 下可用。

**S3 MCP 桥**：用 Aetheris 二进制子命令起 MCP server，Codex 能发现并调用 1 个只读工具；验证审批弹窗走通、超时拒绝、错误回传。

### Phase 1：只读旁路（双轨）

- 新增开关：`Agent 引擎 = 内置 / Codex（实验）`，**按会话**选择，默认内置。
- Codex 会话：`sandbox_mode = read-only`、`approval_policy = on-request`、只注册只读 MCP 工具。
- 复用现有 UI：右侧运行记录、工具卡片、审批弹窗；正文改为消费 `item/agentMessage/delta`。
- 数据：`CODEX_HOME` 指向 App 支持目录；threadId 写入会话记录。
- **不做**：不迁移历史会话，不改 `agent-workspace.json` 结构（避免回滚成本）。

### Phase 2：写路径

- 打开 `workspace-write`，`writable_roots` = 当前任务目录。
- 文件变更/命令审批接入现有审批 UI；审批 ID 与 toolCallID 双匹配的现有护栏（[AgentRuntime.swift](file:///workspace/Aetheris-Science-Agent-5d30tzak/Sources/ResearchOS/Agent/AgentRuntime.swift#L419-L463)）继续作为外层校验。
- 引入 `rules` 处理高危命令前缀；网络保持关闭。
- 加入「压缩可见化」事件与「清除 Codex 数据」入口。

### Phase 3：科研域 MCP 化

- 画布：`workflow_describe`（只读）+ `workflow_propose`（提案，人工批准落图）——直接补审计 P2「Agent 无法读写画布」。
- 论文：`paper_node_read/update`，把 29 节点状态作为结构化资源。
- 导出：`artifact_export` 复用现有 [ResearchExport.swift](file:///workspace/Aetheris-Science-Agent-5d30tzak/Sources/ResearchOS/Export/ResearchExport.swift)。
- 浏览器：先维持现状（Mission 面板宿主），不急于并入 Codex。

### Phase 4：收敛与回滚

- 旧 `AgentRuntime` 保留为「轻量对话（无工具/少工具）」模式，或完全下线——由数据决定。
- 回滚开关保留至少一个大版本；提供「导出 Codex 会话为 Aetheris 记录」的迁移工具。

### 回滚方案（必须可执行，不是口号）

| 层级 | 手段 | 恢复时间目标 |
|---|---|---|
| 会话级 | 会话设置切回「内置引擎」，threadId 保留 | 立即 |
| 功能级 | 本地「引擎开关」+ 远端 kill switch（当前无远端配置下发能力，需新增一个只读开关接口或复用更新清单字段） | 分钟级 |
| 数据级 | 不改现有 JSON schema；Codex 数据独立目录，删除即回滚 | 立即 |
| 版本级 | 整包回退上一版（现有 Ed25519 更新链路） | 一次更新周期 |

### 验收标准（可测）

1. **功能对等**：同一科研任务在 Codex 模式下，工具成功率、平均轮次不劣于内置引擎（基线来自现有 466 项测试覆盖的行为）。
2. **压缩生效**：构造 > 300k 字符历史，会话不中断，且用户能看到「已压缩」事件；压缩后仍能回答早期约束。
3. **审批正确**：所有写/命令/MCP 副作用动作都产生审批；拒绝后不产生副作用；审批超时按拒绝处理。
4. **沙箱有效**：越界写、网络访问、`..`/符号链接逃逸全部被阻断（对照现有 [AgentWorkspaceTools.swift](file:///workspace/Aetheris-Science-Agent-5d30tzak/Sources/ResearchOS/Agent/AgentWorkspaceTools.swift#L351-L391) 用例集）。
5. **崩溃恢复**：kill -9 子进程后 10s 内恢复会话，历史不丢、不重复执行已批准命令。
6. **发布合规**：签名校验、公证 staple、NOTICE/LICENSE 齐全；安装包体积增量在阈值内。
7. **可回滚**：远端开关一键关闭，用户无数据损失。

---

## 8. 风险登记与未决问题

| # | 风险 | 概率 | 影响 | 缓解 |
|---|---|---|---|---|
| R1 | Codex 只支持 Responses API，中继需适配 | 高 | 高（决定路径 A 是否成立） | Phase 0 S1；Worker 增加适配层；失败退 B |
| R2 | app-server 实验性接口漂移 | 高 | 中 | 版本 pin + 能力探测 + 契约测试 |
| R3 | MCP server 不受沙箱保护 | 确定 | 高 | 域内权限自实现；工具白名单；参数校验 |
| R4 | 公证后 Seatbelt/子进程行为变化 | 中 | 高 | Phase 0 S2 真机验证；准备 `danger-full-access` 降级提示 |
| R5 | 包体与冷启动变差 | 中 | 中 | 惰性启动、按需分发、体积门禁 |
| R6 | 遥测/合规日志默认开启 | 中 | 高（隐私） | 源码审计 + 配置关闭 + 隐私政策披露 |
| R7 | 品牌误用（Codex 名称/Logo） | 中 | 高（法务） | 命名规范 + 关于页声明 + 法务复核 |
| R8 | 双引擎行为不一致导致支持成本 | 高 | 中 | 明确「实验」标签；埋点对比；文档写清差异 |
| R9 | 科研工具 MCP 化工作量被低估 | 中 | 中 | 一期只做 6 个只读工具；写工具走提案制 |

**未决问题（需要产品/法务/安全共同拍板）**

1. Codex 模式是否对**所有用户**开放，还是仅「高级/团队」套餐？（影响计费与支持）
2. 是否允许用户把 Codex 指向**自己的 API Key**（绕过中继）？若允许，积分体系如何自洽？
3. rollout 日志保留期与「科研数据不留存」承诺是否冲突？
4. 是否接受「Codex 版本随 App 版本」的升级节奏（不能单独热更）？
5. 画布提案（`workflow_propose`）的批准粒度：整图 / 单节点 / 单边？

---

## 9. 附录

### 9.1 Codex 侧证据索引

- 仓库与许可：[README.md](https://github.com/openai/codex/blob/main/README.md)、[LICENSE](https://github.com/openai/codex/blob/main/LICENSE)、[NOTICE](https://github.com/openai/codex/blob/main/NOTICE)
- workspace 成员：[codex-rs/Cargo.toml](https://github.com/openai/codex/blob/main/codex-rs/Cargo.toml)
- app-server 协议总览：[Codex App Server](https://developers.openai.com/codex/app-server)
- app-server 扩展细节（人类检查点、目录创建、线程记忆、搜索、read state、MCP App UI）：[codex-rs/app-server/README.md](https://github.com/openai/codex/blob/main/codex-rs/app-server/README.md)
- MCP 服务端接口（thread/turn、审批回调、兼容方法）：[codex_mcp_interface.md](https://github.com/openai/codex/blob/main/codex-rs/docs/codex_mcp_interface.md)
- MCP 客户端配置：[Model Context Protocol](https://developers.openai.com/codex/mcp)
- SDK：[Codex SDK](https://developers.openai.com/codex/sdk)
- 沙箱：[Sandbox](https://developers.openai.com/codex/concepts/sandboxing)
- 审批与安全：[Agent approvals & security](https://developers.openai.com/codex/agent-approvals-security)
- 子代理：[Subagents](https://developers.openai.com/codex/concepts/subagents)
- 开源边界：[Open Source](https://developers.openai.com/codex/open-source)
- 品牌：[OpenAI Design Guidelines](https://openai.com/brand/)
- Apache-2.0 原文：[LICENSE-2.0](https://www.apache.org/licenses/LICENSE-2.0)
- 二手参考（版本/阈值/`wire_api`）：[Codex Harness 开源解析](https://segmentfault.com/a/1190000048185190)、[codex-rs 架构](https://codex.danielvaughan.com/2026/03/28/codex-rs-rust-rewrite-architecture/)、[自动压缩阈值](https://dev.to/its-tahir/i-read-codexs-source-to-find-when-it-auto-compacts-its-90-and-you-cant-turn-it-off-3fd6)

### 9.2 Aetheris 侧关键落点（供开发/前端/安全分工）

| 角色 | 首批工作 |
|---|---|
| 架构 | 定稿三类边界（外层/内层/域层）、threadId 外键、双写事件契约 |
| 开发 | RuntimeSupervisor、JSON-RPC 客户端、事件映射、`CODEX_HOME` 隔离、MCP server 子命令 |
| 前端 | Item 渲染器（命令/补丁/MCP 调用/压缩提示）、审批弹窗复用、引擎切换入口 |
| 安全 | MCP 工具参数与路径校验复用、遥测核查、沙箱逃逸用例、审批超时语义 |
| 部署 | 双架构产物、逐 Mach-O 签名、公证 staple、包体门禁、NOTICE/LICENSE 入包 |
| 产品 | 「实验」标签与灰度、计费口径、数据清理入口、命名与文案 |

### 9.3 建议的架构决策记录（ADR 草案）

1. **ADR-001 引擎边界**：Aetheris 拥有产品与科研域；Codex 仅作为进程级 Agent 运行时；不做库级链接。
2. **ADR-002 工具边界**：所有宿主能力以 MCP 暴露；MCP server 自行实施最小权限，不依赖 Codex 沙箱。
3. **ADR-003 数据边界**：`CODEX_HOME` 固定在 App 支持目录；现有 JSON 快照为权威索引；不迁移历史会话。
4. **ADR-004 发布边界**：Codex 版本随 App 版本；Developer ID + 公证；不走 MAS。
5. **ADR-005 品牌边界**：产品名保持 Aetheris；Codex 仅作描述性第三方组件引用。

---

*本文只做调研与方案，未修改任何源码；仓库工作区除本文件与上一份审计外无其他变更。*
