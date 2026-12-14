# Aetheris Agent 任务流程重设计（v2）

- 日期：2026-12-14
- 前置文档：[Aetheris-基础Agent能力差距调研-2026-12-14.md](file:///Users/cooper/📃文件库/🛠%20项目/blender工程/Aetheris-基础Agent能力差距调研-2026-12-14.md)（现状基线与三方对照）
- 本轮性质：**设计文档，未修改任何业务代码**；待评审批准后按排期开发
- 置信度约定（沿用前置文档）：
  - **A 级（代码可证实）**：仓库内 `文件:行号`
  - **B 级（官方文档/论文可证实）**：附来源 URL
  - **C 级（推断/待自验）**：显式标注，不给概率式结论

---

## 1. 设计依据：四步调研结论

本设计按「先读开山文献 → 再读工程细节 → 最后读顶级实现」四步完成，全部结论附来源。

### 1.1 第一步：ReAct（Agent 开山鼻祖）

- **核心循环**：Thought → Action → Observation 交替，动作空间 = 语言 ∪ 行动；Thought 稀疏出现，用于分解目标、更新计划、从观察抽取信息、处理异常。【B 级：arXiv 2210.03629 §2，ICLR 2023】
- **与 CoT 区别**：CoT 静态黑箱易幻觉；ReAct 让"推理指导行动"与"外部反馈纠正推理"互相支撑。【B 级：同上】
- **自认失败模式**：重复生成同样的 thought/action（循环）、检索失败约占错误 23%、幻觉观察。对策：最大步数、报错去重、人工改 Thought 在线纠偏。【B 级：论文 §6、附录 E】
- **设计哲学**：工具故意保持"笨"（search/lookup/finish 三动作），强迫模型用语言推理决定查什么。【B 级：§3.1】

### 1.2 第二步：SWE-agent（文件操作的工程答案）

- **ACI（Agent Computer Interface）**：为 LLM 专用设计命令集+反馈格式+历史管理，而非裸 shell。四原则：动作简单、紧凑、反馈精要、护栏阻断错误传播。【B 级：arXiv 2405.15793 §1-2，NeurIPS 2024】
- **消融数据（核心证据）**：
  | 变量 | 档位 → 得分 |
  |---|---|
  | 编辑接口 | 无 10.3 → edit 15.0 → **edit+lint 18.0** |
  | 文件窗口 | 全文件 12.7 → 30 行 14.3 → **100 行 18.0** |
  | 历史管理 | 全量 15.0 → **最近 5 条 18.0** |
  | 搜索方式 | 逐条翻页 12.0（**比无搜索 15.7 还差**）→ 汇总式 18.0 |

  【B 级：NeurIPS 2024 PDF Table 3，数字方向无争议】
- **失败归因**：未解轨迹 23.4% 为反复编辑同片段无法恢复；51.7% 至少一次编辑被 lint 拒绝。【B 级：同上】
- **演进警示**：mini-swe-agent 约 100 行、只用 bash 一个工具达 SWE-bench Verified >74%，官方取代 SWE-agent——**先做简单 harness，按失败证据再加工具**。【B 级：mini-swe-agent.com】

### 1.3 第三步：通用范式

综合两者收敛为：

```
稀疏 Thought（计划/反思）
  → 紧凑 Action（专用接口，非裸 shell）
  → 精要 Observation（固定预算 + 旧结果折叠）
  → 护栏回执（校验 + 回滚 + 错误三件套）
  → 循环防护（机制化步数上限 + 报错去重 + 重复动作拦截）
```

### 1.4 第四步：顶级 coding agent 的三件工程

**Memory**（官方文档，B 级）：
- Claude Code 五层 CLAUDE.md 宽→窄加载、拼接不覆盖、单文件 <200 行、`@path` 导入；`.claude/rules/` 带 `paths:` glob 按需注入。
- auto memory：模型自写 `MEMORY.md` 索引（每条一行）+ 每条一个 topic 文件；启动只注入索引前 200 行/25KB，topic 文件按需 Read；四类 type（user/feedback/project/reference）。
- AGENTS.md 开放标准（Linux 基金会 AAIF 治理）：Codex 全局→仓库→子目录三层。
- **共同思想：文件系统就是长期记忆，状态写盘、压缩后从磁盘重载。**

**Context management**（官方文档，B 级）：
- auto-compact 阈值：Claude Code ≈ 窗口 83%（200K→167K）；Codex = min(用户值, 90%窗口)、95% 强制。
- 压后重载清单：CLAUDE.md、auto memory、plan、最近 5 个读过文件、在跑的后台任务——"**摘要管叙事/意图，磁盘管事实**"。
- 渐进式披露：先摘要/符号图，grep 优先于整读；稳定前缀放最前保 prompt cache。
- 压缩只在回合间/空闲时做（idle compaction 刻意安排在缓存过期时，断缓存成本≈0）。

**Multi-agent**（官方文档+博客，B 级）：
- 子代理独立上下文+独立 system prompt，**父只见 final message**；嵌套默认 3 层；并发 ≥20。
- Anthropic orchestrator-worker：worker prompt 必含 objective/输出格式/工具指引/任务边界四要素；大产物落盘只回传引用；并行提速最多 90%。
- **成本反面实证**：agent ≈4× chat token、multi-agent ≈15×；arXiv 2611.33893 实证**等成本下单代理 ≥ 多代理**。结论：仅"独立可并行 + 产出超 3k token + 高价值"才开子代理；多数 coding 任务不并行。【B 级：Anthropic 工程博客 + 预印本（预印本=C 级）】

### 1.5 深化调研补充（四个专题）

**Compaction 算法细节**：
- 双层压缩是业界收敛做法：免费层 microcompact（无 LLM，原地把旧 tool_result 换占位，保留最近 3–5 个）+ 摘要层（独立单轮 LLM 调用，禁工具，输出 `<analysis>` 草稿 + `<summary>` 九节：Primary Request / Key Concepts / Files / Errors and Fixes / Problem Solving / **All User Messages 逐条保留** / Pending Tasks / Current Work / Next Step）。
- Codex 摘要 = "CONTEXT CHECKPOINT 交接摘要"，压后 = 摘要 + 最近约 20K token 原文。
- 已知失败（Codex issues #57608 等，确凿）：压缩丢当前指令 → agent 问"接下来做什么"；循环压缩。对策：**任务定义写盘 + 压后重读**、压后 token 不降即停用并告警。
- 与缓存交互：摘要块作为新前缀断点；system prompt 单独打断点；清理旧 tool_result 只在缓存已过期或收益 >20K token 时做。

**Subagent 隔离与调度**：
- Claude Code 子代理初始上下文**无父会话历史**（fork 类型例外：继承历史+共享缓存，更便宜）；工具白名单两层过滤，恒剔除 AskUserQuestion/Plan/Workflow；权限提示上浮主会话并标注发起者；deny 只否决该次调用不杀进程。
- 失败处理：API 错误→后台标 failed+部分输出；maxTurns 截断标 partial 可 resume；预算超标停子代理返回 `error_budget`。
- opencode/Cline：子代理独立子会话、后台运行、空闲向父汇报；无共享状态。

**文件编辑护栏**：
- 两族接口：str_replace（old_str 精确唯一匹配，0/N 处失败并回可执行指导——Anthropic 称"最高可靠性"）vs 行区间+lint（行号漂移）vs apply_patch（原子但报错粗）。**选 str_replace 族**。
- 回执：成功固定短句+更新区段预览；失败三件套（可行动错误 + before/after 片段 + is_error）；**禁止静默成功**（无输出强制回固定文案）。
- 校验-回滚流水线：写临时文件 → 按扩展名分级校验 → 通过才 rename；失败保原文回喂三件套。分级：Swift `swiftc -parse`（秒级）、JSON/CSV 结构校验、MD 链接检查；编译/测试级异步化。
- 原子写：同目录 temp + fsync + rename + 编辑前 sha256 比对（防读旧写新）。
- 审批结合：Codex 双轴正交（approval_policy × sandbox_mode）；Claude Code `ToolName(path-glob)` 三档。

**Memory 分层与 auto-memory**：
- 三层：`~/.aetheris/AGENTS.md`（人写·全局）→ `PROJECT_MEMORY.md`（人写·项目）→ `Missions/<id>/MEMORY.md`（模型写·任务级），拼接不覆盖。
- 索引+主题两段式：常驻只给索引 ≤200 行/25KB，详情 `notes/<topic>.md` 按需 Read（MemGPT 换页思想轻量版）。
- auto-memory 触发：记住/remember、用户纠错、同一纠正第二次出现、代码推不出的事实；跳过可推导内容。
- **审批同构**：模型写先进 `pending/` 暂存生成 diff 提案，批准才移入正式——与"写必审批"硬约束天然一致。
- 污染防护（MPBench，arXiv 2606.04329=C 级）：记忆写锁定根目录、canonical 校验防 `../`、外部来源标 source 降权。

---

## 2. 现状与差距（A 级，均经源码核实）

| # | 设计项 | 现状 | 证据 |
|---|---|---|---|
| 1 | 历史 compaction | **缺失**：每轮 `conversation.messages.dropLast()` 全量发送 | [AgentRuntime.swift](file:///Users/cooper/📃文件库/🛠%20项目/blender工程/ResearchOS/Sources/ResearchOS/Agent/AgentRuntime.swift) L601 |
| 2 | 通用文件读写/编辑工具 | **完全缺失**（前置文档能力矩阵 #4） | 工具表 ResearchTools L19-L61；系统规则明示"不修改原始资料" AgentContextPacket L274 |
| 3 | 步数控制 | 提示词约束"最多 8 步"+ `maxToolSteps` 6–24 硬上限（机制在但粗放） | AgentModels L79-L88；AgentRuntime L584 |
| 4 | 重复动作/报错去重 | **缺失** | runLoop 全文无此逻辑 |
| 5 | 记忆分层 | 仅 PROJECT_MEMORY.md + mission 状态（8k/10k 前缀截断注入） | AgentContextPacket L154-L169 |
| 6 | 用户可编程规则文件 | **缺失**：规则硬编码在 system prompt | AgentContextPacket L261-L283 |
| 7 | auto-memory（模型自写） | **缺失** | 无 pending 提案机制 |
| 8 | subagent | **半成品**：`sendTeam`/`runTeamLoop` 存在但无 UI 接入 | AgentRuntime L202-L225、L849-L947 |
| 9 | DAG 步骤调度 | 已有依赖感知并发调度器（可作 subagent 接入点） | AgentDAGScheduler 全文 |
| 10 | 会话分叉 | 已有（fork 类型子代理的天然基础） | AgentStore/CodexConversationColumn |
| 11 | 结构化 trajectory | timeline.jsonl 已有，缺 plan/耗时/错误分类字段 | Missions/<id>/ 目录 |
| 12 | 观察预算/旧结果折叠 | **缺失**：工具结果直接进消息 | AgentRuntime L670-L770 |

**三条硬边界**（承接前置文档）：Agent 无文件/命令基础工具；单轮步数硬上限；审批仅 manual/非 manual 两档。

---

## 3. 设计原则

1. **机制优先于提示词**：能用代码约束的不写进 system prompt（步数、重复拦截、观察预算皆然）。
2. **磁盘管事实，摘要管意图**：可确定性重建的状态一律落盘重载，不依赖摘要保真。
3. **写必审批不变**：所有新写入路径（编辑、auto-memory、规则提案）复用同一审批机制，auto-memory 走 pending/diff 提案。
4. **简单 harness 先行**：先做最小可用闭环，按 P5 trajectory 的失败证据再加工具（mini-swe-agent 教训）。
5. **成本闸门**：subagent 仅用于三类高价值场景；不为"看起来高级"引入 4–15× token 开销。
6. **兼容现有安全协议**：继续遵守 stdin/stdout 脚本协议、O_EXCL/openat 安全写、命令参数白名单、lstat/realpath 路径复核。

---

## 4. 分项设计

### P0 · Context Compaction（历史压缩）

**改动文件**：`AgentRuntime.swift`（runLoop 发送前）、新增 `AgentCompaction.swift`、`AgentContextPacket.swift`（重载钩子）

**机制**：
1. **双阈值触发**（按字符预算折算 token，系数 chars/3 已有）：
   - ~70% 预算：microcompact——无 LLM，把旧轮次 tool_result 原地替换为一行占位（保留最近 3–5 个），图片→`[image]`
   - ~83% 预算：full compact——独立单轮 LLM 调用，**禁工具、禁 thinking**，输出上限 `max(16K, 0.1×窗口)` token
   - 95%：强制压缩兜底；仍溢出则逐条删最老消息
2. **时机**：只在 assistant 回合结束或闲置 ≥50 分钟时压，绝不在工具循环中途。
3. **摘要 schema**（字段固定，逐字项强制保留）：
   ```
   intent                  当前任务意图
   constraints[]           用户硬约束/否定指令（逐字）
   files[{path,role,snippet}]
   errors_and_fixes[]
   decisions[]
   discoveries[]
   user_messages_verbatim[]  全部用户原话（逐条）
   pending_tasks[]
   current_work
   next_step               含原文引用
   ```
   输出前缀 `<analysis>` 草稿段，入库前删除；摘要落盘为会话目录内 `conversation-summary.md` 并标记 compaction point。
4. **压后重载顺序**：system rules → AGENTS.md（P3 后）→ PROJECT_MEMORY.md → mission 状态 → 当前 plan（写盘）→ 最近修改的 5 个资源（超预算只给路径）→ 在跑任务列表。
5. **近端尾巴**：摘要后保留最近 15–20K token 原文拼接。
6. **缓存友好**：system prompt 单独打缓存断点；摘要块作为新前缀断点。
7. **失败兜底**：压后首轮 token 不降 → 标记失败、本会话停用自动压缩并提示手动；压后模型出现"问用户接下来做什么" → 判定丢任务告警（P5 记录）。

**验收标准**：
- [ ] 构造 100 轮长会话，自动触发压缩且模型能复述 constraints 与 pending_tasks
- [ ] 压缩事件写入 timeline.jsonl（输入/输出 token、触发阈值、耗时）
- [ ] 压后 token 不降场景有告警与停用路径
- [ ] 现有 259+ 项 XCTest 回归通过

**把握程度**：机制与阈值 B 级（官方文档确凿）；对科研长会话的收益 C 级（需验收自验）。

---

### P1 · 文件编辑护栏（SWE-agent 式 ACI）

**改动文件**：新增 `AgentFileTools.swift`、`AgentPermissionPolicy.swift`（路径 glob 三档）、`ResearchTools.swift`（注册）

**工具签名**：
```swift
read_file(path, offset?, limit?)      // 默认 100 行窗口，回显总行数与省略行数
edit_file(path, old_str, new_str, replace_all=false)  // str_replace 语义
list_dir(path) / grep(pattern, path?, glob?)          // 搜索 ≤50 条，超限回"请细化查询"
```

**回执 schema**：
```json
// 成功
{"ok":true,"path":"...","sha256":"...","preview":"更新后 10 行","replaced":[3,5]}
// 失败三件套
{"ok":false,"error":"Found 3 matches","before":"...","after":"...","hint":"请提供更长的唯一上下文"}
```

**校验-回滚流水线**（写审批通过后执行）：
1. 同目录 temp 写入（沿用 O_EXCL/openat 协议）
2. 分级校验：`.swift`→`swiftc -parse`；`.json/.csv/.tsv`→结构校验；`.md`→链接检查；其余→非空+编码校验
3. 通过 → rename 覆盖 + 目录 fsync；失败 → 丢弃 temp 保原文，回喂三件套
4. 编辑前比对上次读取的 sha256，不匹配报"文件已被修改，请重读"

**配套机制**：
- **禁止静默成功**：任何无输出操作回固定文案
- **观察预算**：旧 tool_result 折叠（接 P0 microcompact）；空结果/越界 offset/截断显式标注
- **回滚留痕**：每次编辑 journal（前 sha256+备份），提供 `undo_last_edit`
- **审批接入**：`read_file/list_dir/grep` 默认 allow；`edit_file` 默认 ask，可按 `edit_file(<工作区glob>)` 放宽；工作区外硬 deny；慢校验（编译/测试）异步为可选 `verify_file`
- **系统规则更新**：AgentContextPacket L274 的"不修改项目原始资料"改为"仅可编辑工作区 Artifacts/ 与经批准的路径"（与产物预览的资源范围限制对齐）

**验收标准**：
- [ ] str_replace 0/1/N 处匹配三种路径的回执正确
- [ ] 校验失败回滚后原文件 sha256 不变
- [ ] 编辑 journal 可 undo
- [ ] 越区路径写入被 deny（真实越权测试，参照 MissionSandboxTests 9/9 的做法）

**把握程度**：接口与流水线 B 级（SWE-agent 消融+Anthropic 实践确凿）；对科研 CSV/Swift 的收益量级 C 级。

---

### P2 · 循环层（ReAct 化）

**改动文件**：`AgentRuntime.swift`（runLoop）、`AgentModels.swift`

**机制**：
1. **机制化步数上限**：runLoop 计数器强制截断（已有 maxToolSteps），到限插入结构化系统消息要求拆分/总结——提示词里的"最多 8 步"同步改为引用机制值，消除两处不一致
2. **重复动作拦截**：连续 2 次相同 `(tool, args)` → 第 3 次直接拒绝并回"该操作已尝试且未改变状态，请换方法或求助用户"
3. **报错去重**：同类错误（同 tool+同 error kind）只保留首条，后续折叠为 `×N`
4. **稀疏反思**：plan 阶段输出结构化 plan（接入 DAG scheduler）；执行中仅在工具连续失败 ≥2 次或阶段切换时允许插入一条反思消息，不强制每步 Thought

**验收标准**：
- [ ] 构造重复调用场景被拦截且有明确提示
- [ ] 同类报错在历史中只出现一次全文
- [ ] plan 生成 → DAG 步骤 → 执行的链路走通

**把握程度**：A 级（现状）+ B 级（ReAct 失败模式），实现风险低。

---

### P3 · Memory 分层 + auto-memory

**改动文件**：新增 `AgentMemoryStore.swift`、`AgentContextPacket.swift`（分层注入）、`MissionMemory.swift`（扩展）、审批流复用

**三层结构**：
```
~/.aetheris/AGENTS.md              人写 · 全局（每会话注入）
<项目>/PROJECT_MEMORY.md           人写 · 项目（已有，入版本控制）
<Missions>/<ID>/MEMORY.md          模型写 · 任务级（索引）
<Missions>/<ID>/notes/<topic>.md   模型写 · 主题详情（按需 Read）
```

**注入预算**：常驻只给各层索引，合计 ≤200 行/25KB，超出截断并提示重写；单文件 >4MiB 跳过。

**auto-memory 流程**（写必审批的同构实现）：
1. 触发：用户说"记住/remember/always"、用户纠错、同一纠正第二次出现
2. 模型调用 `propose_memory(type, summary, detail)` → 写入 `pending/<uuid>.md` + 生成 diff 提案
3. 审批 UI 展示 diff → 批准 → 移入正式记忆并更新索引行（自动打 `modified` ISO 时间戳）；拒绝 → 删除 pending
4. type ∈ {user, feedback, project, reference}；跳过可从代码推导的内容

**按需加载**：`rules/*.md` 支持 `paths:` glob，Read/Write/Edit 匹配文件时注入；任务目录记忆仅访问该目录时载入。

**污染防护**：记忆写锁 canonical 校验在记忆根内；来自网页/工具输出的写入标 source 并降权；外部来源记忆文件需批准才载入。

**验收标准**：
- [ ] 三层注入顺序与拼接正确，索引超限截断
- [ ] pending 提案 → 批准/拒绝两条路径走通，拒绝不留残留
- [ ] `../` 路径逃逸写入被拒
- [ ] topic 文件不预载、按需 Read 可取回

**把握程度**：B 级（Claude Code/AGENTS.md 官方文档确凿）；审批同构是我们对业界"模型直写"模式的**主动改造**（C 级收益，但符合硬约束必然如此）。

---

### P4 · Multi-agent（orchestrator-worker）

**改动文件**：`AgentRuntime.swift`（sendTeam/runTeamLoop 半成品接 UI）、`AgentDAGScheduler.swift`（fan-out 节点）、新增 `AgentSubagentTypes.swift`

**子代理类型（首发 3 个，克制）**：
| 类型 | 工具权限 | 用途 |
|---|---|---|
| 文献检索员 | 网络+PDF 只读 | 批量检索/综述（信息超窗） |
| 文件探索员 | Glob/Grep/Read（低配模型） | 大目录探索、大文件读取 |
| 数据分析员 | 沙箱 Python（复用 MissionCodeRunner） | 并行独立数据集分析 |

**接入方式**：
- 封装为 AgentDAGScheduler 的可 fan-out 节点：一个 plan 步展开为 N 个并行子代理步，并发上限 5–8，超限排队
- 会话分叉 = fork 类型（继承父历史、共享缓存前缀，更便宜）
- 输入 schema：`{type, task, context_digest(≤2k token), deliverable_format, allowed_paths, budget{maxTurns, timeoutMs}}`——四要素必填
- 输出 schema：`{status: ok|partial|failed, summary_md, findings[{claim, source}], artifacts[path], tokens_used}`——**大产物落盘只回传引用**
- 隔离：独立 history + 独立 system prompt，不注入父完整历史
- **审批继承**：权限提示上浮主会话并标注发起者；只读类型默认免审批，写/网络走现有机制；deny 只否决该次调用
- **成本闸门**：仅当"独立可并行 + 产出超 3k token + 高价值"才开；单步 <30 秒琐事主会话直接做；**coding/写作任务不并行**
- 返回文本做注入扫描（防子代理读到的网页指令劫持主会话）
- 嵌套：默认禁止（深度=1），最多 2 层
- 可观测：每子代理独立 trace 落 JSONL（agent-{id}.jsonl 式）

**验收标准**：
- [ ] 文献检索员 fan-out 3 路并行、结果聚合回主对话
- [ ] 审批提示正确上浮并标注子代理身份
- [ ] 超时返回 partial+已产出；deny 不杀进程
- [ ] 成本闸门：不满足条件时 UI 不提供子代理选项

**把握程度**：B 级（Anthropic/官方文档确凿）；**成本数据为官方 4–15× + 预印本反面实证（C 级）**，故首发严格限定 3 类场景。

---

### P5 · Trajectory 可观测性

**改动文件**：`timeline.jsonl` 写入点（AgentRuntime 各事件）

**补充字段**：每步 `plan_index / thought / tool / duration_ms / error_kind / tokens{in,out}`；压缩事件 `compaction{kind, threshold, tokens_before/after}`；子代理事件 `subagent{type, status, tokens}`。

**消费方式**：失败归因（对照本设计验收项）、压缩效果自验（P0 C 级项）、逐项对照验收流程直接吃这份数据。

**验收标准**：一次完整任务的 timeline 可还原为步骤序列 + 每步耗时/错误分类。

**把握程度**：方法论 B 级（SWE-agent trajectory 归因实践）。

---

## 5. 实施排期与依赖

| 阶段 | 内容 | 依赖 | 说明 |
|---|---|---|---|
| 第一批 | P0 compaction + P5 字段 | 无 | 收益最大、改动集中在 AgentRuntime |
| 第二批 | P1 编辑护栏 + P2 循环防护 | P1 依赖现有审批；P2 独立 | P1 与 P0 无耦合，可并行 |
| 第三批 | P3 memory 分层 | 依赖 P0 的压后重载钩子 | auto-memory 复用审批 UI |
| 第四批 | P4 subagent | 依赖 P2 plan + P5 观测 | 半成品 sendTeam 接 UI |
| 全程 | P5 数据回流 | — | 每批验收后用 trajectory 复盘 |

**非目标（本轮不做）**：MCP/插件、Git/worktree 集成、多模态输入、向量库检索（文件式记忆够用前不上）、商业化计费。

**风险**：
1. P1 的"不修改原始资料"规则放开需与安全审查对齐（旧审批卡误批、路径替换竞态是已知重点）
2. P0 摘要质量无自动指标，靠 schema 强制 + 丢任务告警兜底
3. P4 成本闸门条件（3k token 阈值）是 C 级，需 P5 数据校准

---

## 6. 来源索引

| 主题 | 来源 |
|---|---|
| ReAct | arXiv 2210.03629（ICLR 2023） |
| SWE-agent | arXiv 2405.15793（NeurIPS 2024）；github.com/SWE-agent/SWE-agent |
| mini-swe-agent | mini-swe-agent.com |
| Claude Code memory | code.claude.com/docs/en/memory |
| Claude Code context/compaction | code.claude.com/docs/en/context-window；platform.claude.com/docs/en/build-with-claude/compaction |
| Claude Code subagents | code.claude.com/docs/en/sub-agents；agent-sdk 文档 |
| Claude Code hooks | docs.anthropic.com/en/docs/claude-code/hooks |
| Anthropic multi-agent | anthropic.com/engineering/built-multi-agent-research-system |
| Anthropic context engineering | anthropic.com/engineering/effective-context-engineering-for-ai-agents |
| Codex AGENTS.md / config | agents.md；developers.openai.com/codex/config-reference |
| OpenAI Agents SDK | openai.github.io/openai-agents-python（handoffs/guardrails/tracing） |
| SWE-agent 逆向（microcompact 等） | arXiv 2604.14228《Dive into Claude Code》 |
| 记忆污染 | arXiv 2606.04329（MPBench） |
| 多代理成本反面实证 | arXiv 2611.33893（预印本，C 级） |
| MemGPT / Reflexion | arXiv 2310.08560 / 2303.11366 |
