# Aetheris 本机构建、测试与验收指南（macOS）

> 适用对象：在自己的 Mac 上构建、测试并验收 `MurphyCooperChen/Aetheris-Science-Agent-`（默认分支 `main`）的开发者/测试人员。
>
> 编写依据：本文所有构建、测试、后端命令均取自仓库现有文件——[build.sh](file:///workspace/Aetheris-Science-Agent-5mx5sado/build.sh)、[Package.swift](file:///workspace/Aetheris-Science-Agent-5mx5sado/Package.swift)、[Scripts/](file:///workspace/Aetheris-Science-Agent-5mx5sado/Scripts)、[Cloudflare/package.json](file:///workspace/Aetheris-Science-Agent-5mx5sado/Cloudflare/package.json)、[Cloudflare/wrangler.jsonc](file:///workspace/Aetheris-Science-Agent-5mx5sado/Cloudflare/wrangler.jsonc)、[Cloudflare/README.md](file:///workspace/Aetheris-Science-Agent-5mx5sado/Cloudflare/README.md)、[开发.md](file:///workspace/Aetheris-Science-Agent-5mx5sado/开发.md)。少数步骤仓库没有现成脚本，会明确标注「推导」，并给出代码/配置出处，绝未凭经验臆造。
>
> 当前基线：版本 `0.7.0`（build `11`），App 侧 57 个测试文件 / 466 项用例；后端 4 个测试文件 / 45 项用例。

---

## 0. 速查（可整段复制执行）

```zsh
# 1) 环境自检
sw_vers && swift --version && xcode-select -p && node --version && python3 --version

# 2) 获取代码
git clone https://github.com/MurphyCooperChen/Aetheris-Science-Agent-.git
cd Aetheris-Science-Agent-
git switch main

# 3) 首次构建（默认 release + dev 通道）
./build.sh

# 4) App 全量测试
swift test --disable-sandbox

# 5) 后端测试
cd Cloudflare && npm test && cd ..

# 6) 启动 Dev 版 App
open "dist/Aetheris Dev.app"
```

---

## 1. 环境准备

### 1.1 版本要求（含出处）

| 组件 | 要求 | 出处 |
| --- | --- | --- |
| macOS | **14.0 或更高** | [Package.swift](file:///workspace/Aetheris-Science-Agent-5mx5sado/Package.swift#L6) 声明 `platforms: [.macOS(.v14)]`；[Info.plist](file:///workspace/Aetheris-Science-Agent-5mx5sado/Resources/Info.plist#L31-L32) 的 `LSMinimumSystemVersion=14.0` |
| Swift 工具链 | **Swift 5.9 及以上**（即 Xcode 15 及以上的工具链；更高版本如 Xcode-beta 也被仓库实测使用过） | [Package.swift](file:///workspace/Aetheris-Science-Agent-5mx5sado/Package.swift#L1) `swift-tools-version: 5.9` |
| Xcode / Command Line Tools | 需要能编译 SwiftUI + AppKit 的 macOS SDK；**建议装完整 Xcode**。因为测试依赖 `XCTest`，打包还要用 `codesign`、`plutil`、`iconutil`/`sips` 等 macOS 工具 | 测试文件均 `import XCTest`（如 [ResearchOSTests.swift](file:///workspace/Aetheris-Science-Agent-5mx5sado/Tests/ResearchOSTests/ResearchOSTests.swift)）；[build.sh](file:///workspace/Aetheris-Science-Agent-5mx5sado/build.sh#L31-L52) 使用 `plutil`、`codesign`；[make_icons.sh](file:///workspace/Aetheris-Science-Agent-5mx5sado/Scripts/make_icons.sh#L8-L19) 使用 `sips`、`iconutil` |
| shell | **zsh**（脚本首行为 `#!/bin/zsh`，并用到 zsh 专属语法 `${0:A:h}`） | [build.sh](file:///workspace/Aetheris-Science-Agent-5mx5sado/build.sh#L1-L4)、[make_icons.sh](file:///workspace/Aetheris-Science-Agent-5mx5sado/Scripts/make_icons.sh#L1-L3) |
| Node.js | 仓库声明 **`>=20`**；但完整后端测试含 `node:sqlite`（Node 22.5 起提供），**建议直接装 Node 22 LTS** | [Cloudflare/package.json](file:///workspace/Aetheris-Science-Agent-5mx5sado/Cloudflare/package.json#L10-L12)；`node:sqlite` 见 [sqlite-smoke.mjs](file:///workspace/Aetheris-Science-Agent-5mx5sado/Cloudflare/test/sqlite-smoke.mjs#L1-L3) |
| npm 第三方依赖 | **无**，App 侧 SwiftPM 零第三方依赖，后端 `npm test` 也不需要 `npm install` | [Package.swift](file:///workspace/Aetheris-Science-Agent-5mx5sado/Package.swift#L5-L20) 无 `dependencies`；[Cloudflare/README.md](file:///workspace/Aetheris-Science-Agent-5mx5sado/Cloudflare/README.md#L5-L13)「无需安装第三方依赖」 |
| python3 | **可选但影响测试**：`MissionSandboxTests`、数据分析/化学描述符能力需要 `python3`；RDKit 为可选增强 | 解释器查找顺序见 [MissionCodeRunner.swift](file:///workspace/Aetheris-Science-Agent-5mx5sado/Sources/ResearchOS/Mission/MissionCodeRunner.swift#L33-L38)；RDKit 相关 skip 见 [ResearchAnalysisServiceTests.swift](file:///workspace/Aetheris-Science-Agent-5mx5sado/Tests/ResearchOSTests/ResearchAnalysisServiceTests.swift#L170-L190) |

### 1.2 环境自检命令（环境检查，非仓库脚本）

```zsh
sw_vers                      # 应为 14.x 或更高
swift --version              # 应显示 Swift 5.9+（Apple Swift version ...）
xcode-select -p              # 应指向 /Applications/Xcode.app/Contents/Developer（仅 CLT 时指向 CommandLineTools）
xcodebuild -version          # 完整 Xcode 才有输出；仅有 CLT 会报错，见第 6 节
node --version               # 建议 v22.x
npm --version
python3 --version            # 可选
ls -l /usr/bin/sandbox-exec  # 代码沙箱依赖，缺失时 Mission 代码执行会被拒绝
```

> 建议在**本机桌面登录会话的终端**里执行构建与测试；无 WindowServer 的纯 SSH 会话下，涉及 AppKit/SwiftUI 的测试可能出现与业务无关的异常。

---

## 2. 获取代码与首次构建

### 2.1 克隆并确认分支

```zsh
git clone https://github.com/MurphyCooperChen/Aetheris-Science-Agent-.git
cd Aetheris-Science-Agent-
git switch main
git log --oneline -1
```

### 2.2 首次构建

```zsh
./build.sh
```

- 该命令等价于 `./build.sh release dev`（默认参数见 [build.sh](file:///workspace/Aetheris-Science-Agent-5mx5sado/build.sh#L5-L6)）。
- 脚本内部执行 `swift build --disable-sandbox -c release`，再用 `swift build ... --show-bin-path` 找到可执行文件，组装出 `dist/Aetheris Dev.app`（[build.sh](file:///workspace/Aetheris-Science-Agent-5mx5sado/build.sh#L22-L30)）。
- 构建成功时终端最后两行形如：

```text
BUILT_APP=/…/Aetheris-Science-Agent-/dist/Aetheris Dev.app
UPDATE_CHANNEL=dev BUNDLE_ID=local.aetheris.desktop.dev DATA_DIR=LabCrew
```

（输出格式来自 [build.sh](file:///workspace/Aetheris-Science-Agent-5mx5sado/build.sh#L54-L55)。）

- 若提示 `permission denied`，执行一次 `chmod +x build.sh Scripts/make_icons.sh` 后重试。
- 产物目录 `dist/`、`.build/` 均被忽略提交（[.gitignore](file:///workspace/Aetheris-Science-Agent-5mx5sado/.gitignore#L9-L11)）。

---

## 3. 构建：debug/release × dev/stable

### 3.1 命令矩阵

`build.sh` 的参数顺序固定为 `配置 通道`：`./build.sh [debug|release] [dev|stable]`（[build.sh](file:///workspace/Aetheris-Science-Agent-5mx5sado/build.sh#L4-L20)）。

| 目的 | 命令 | 产物 | Bundle ID | 数据目录 | 更新通道 |
| --- | --- | --- | --- | --- | --- |
| 默认（发布配置 + 开发通道） | `./build.sh` | `dist/Aetheris Dev.app` | `local.aetheris.desktop.dev` | `LabCrew` | `dev` |
| 开发配置 + 开发通道 | `./build.sh debug dev` | `dist/Aetheris Dev.app` | `local.aetheris.desktop.dev` | `LabCrew` | `dev` |
| 发布配置 + 开发通道 | `./build.sh release dev` | `dist/Aetheris Dev.app` | `local.aetheris.desktop.dev` | `LabCrew` | `dev` |
| 开发配置 + 稳定通道 | `./build.sh debug stable` | `dist/Aetheris.app` | `local.aetheris.desktop` | `Aetheris` | `stable` |
| **正式验收（稳定通道）** | `./build.sh release stable` | `dist/Aetheris.app` | `local.aetheris.desktop` | `Aetheris` | `stable` |

通道差异来自 [build.sh](file:///workspace/Aetheris-Science-Agent-5mx5sado/build.sh#L7-L20)：

- `stable`：应用名 `Aetheris`，默认工作区 `~/Library/Application Support/Aetheris/Workspace`。
- 其他任何通道值都会被强制修正为 `dev`，应用名 `Aetheris Dev`。
- 两种通道 Bundle ID 不同，可同时安装运行，数据互不覆盖（另见 [Aetheris-说明书.md](file:///workspace/Aetheris-Science-Agent-5mx5sado/Aetheris-说明书.md#L11-L12)）。

### 3.2 产物位置与 Info.plist 注入项

```text
dist/Aetheris Dev.app/Contents/MacOS/ResearchOS     # 可执行文件（dev）
dist/Aetheris.app/Contents/MacOS/ResearchOS         # 可执行文件（stable）
dist/<App>.app/Contents/Info.plist                  # 被 plutil 改写后的清单
dist/<App>.app/Contents/Resources/AppIcon.icns
dist/<App>.app/Contents/Resources/ExecutionScripts/ # 内置 Python 脚本
```

构建时写入/覆盖的键（[build.sh](file:///workspace/Aetheris-Science-Agent-5mx5sado/build.sh#L31-L42)）：

| 键 | 值 |
| --- | --- |
| `CFBundleDisplayName` / `CFBundleName` | `Aetheris` 或 `Aetheris Dev` |
| `CFBundleIdentifier` | `local.aetheris.desktop` / `local.aetheris.desktop.dev` |
| `AetherisUpdateChannel` | `stable` / `dev` |
| `AetherisDataDirectory` | `Aetheris` / `LabCrew` |
| `AetherisReleasePaused` | `false` |
| `LabCrewUpdateFeedURL` | `https://aetheris-updates.pages.dev/<channel>/manifest.json` |
| `AetherisDefaultWorkspace` | 仅 stable 写入 |

### 3.3 构建后校验命令

```zsh
ls -l "dist/Aetheris Dev.app/Contents/MacOS/ResearchOS"
/usr/bin/plutil -p "dist/Aetheris Dev.app/Contents/Info.plist" | grep -E 'CFBundle(ShortVersionString|Version|Identifier)|Aetheris(UpdateChannel|DataDirectory)'
codesign --verify --deep --strict --verbose=2 "dist/Aetheris Dev.app"
```

- 版本号仍来自 [Resources/Info.plist](file:///workspace/Aetheris-Science-Agent-5mx5sado/Resources/Info.plist#L21-L24)：`CFBundleShortVersionString=0.7.0`、`CFBundleVersion=11`；`build.sh` **不会**自动改版本号。
- `codesign` 使用 ad-hoc 签名：`codesign --force --deep --sign -`，且失败被 `|| true` 吞掉（[build.sh](file:///workspace/Aetheris-Science-Agent-5mx5sado/build.sh#L51-L52)）。这是本地可运行签名，**没有 Apple Developer 公证**（[Aetheris-说明书.md](file:///workspace/Aetheris-Science-Agent-5mx5sado/Aetheris-说明书.md#L217)），不能作为对外正式分发包。

### 3.4 图标（仅当图标源改动时需要）

```zsh
./Scripts/make_icons.sh
```

该脚本用 `swift Scripts/generate_icon.swift` 重新生成 1024 源图，再用 `sips` 生成全套尺寸、`iconutil` 输出 `Resources/AppIcon.icns`（[make_icons.sh](file:///workspace/Aetheris-Science-Agent-5mx5sado/Scripts/make_icons.sh#L1-L20)）。仓库已提交 `Resources/AppIcon.icns`，常规构建不需要执行。

---

## 4. 测试

### 4.1 App 侧（SwiftPM + XCTest）

```zsh
swift test --disable-sandbox
```

- `--disable-sandbox` 是仓库明确要求：`build.sh` 的构建命令、以及 [开发.md](file:///workspace/Aetheris-Science-Agent-5mx5sado/开发.md#L410-L411) 记录的全量测试都使用它（历史上 macOS 27 / Xcode-beta 环境下系统 Python 启动器在 SwiftPM 沙箱内 `realpath` 报 `Operation not permitted`）。
- **基线预期**（[开发.md](file:///workspace/Aetheris-Science-Agent-5mx5sado/开发.md#L410)）：**466 项用例、0 失败、8 项显式 skip，退出码 0**。
- 用例总数可静态核对：`Tests/ResearchOSTests` 下 57 个测试文件，`func test` 共 466 个。

```zsh
# 核对用例规模（可选）
ls Tests/ResearchOSTests/*.swift | wc -l
grep -c "func test" Tests/ResearchOSTests/*.swift | awk -F: '{s+=$2} END {print s}'
```

带日志与退出码的运行方式：

```zsh
set -o pipefail
swift test --disable-sandbox 2>&1 | tee /tmp/aetheris-test.log
echo "EXIT=$?"
```

**8 项固定 skip 的来源**（默认不设置任何环境变量时）：

| 测试 | 数量 | 触发条件 | 出处 |
| --- | --- | --- | --- |
| `InterfaceSnapshotTests.testReviewSnapshots` | 1 | 需 `RESEARCHOS_UI_SNAPSHOT=1` | [InterfaceSnapshotTests.swift](file:///workspace/Aetheris-Science-Agent-5mx5sado/Tests/ResearchOSTests/InterfaceSnapshotTests.swift#L8-L11) |
| `R5InterfaceSnapshotTests`（3 个方法） | 3 | 需 `RESEARCHOS_UI_SNAPSHOT=1`（另需 fixture） | [R5InterfaceSnapshotTests.swift](file:///workspace/Aetheris-Science-Agent-5mx5sado/Tests/ResearchOSTests/R5InterfaceSnapshotTests.swift#L7-L20) |
| `WorkflowCanvasViewModelTests.testCanvasOffscreenSnapshotForVisualReview` | 1 | 需 `RESEARCHOS_CANVAS_SNAPSHOT=1` | [WorkflowCanvasViewModelTests.swift](file:///workspace/Aetheris-Science-Agent-5mx5sado/Tests/ResearchOSTests/WorkflowCanvasViewModelTests.swift#L67-L70) |
| `MissionLiveAspirinTests`（3 个真实模型验收） | 3 | 需 `AETHERIS_LIVE_CLOUD_PING=1` / `AETHERIS_LIVE_DEEPSEEK=1` / `AETHERIS_LIVE_MISSION=1` | [MissionLiveAcceptanceTests.swift](file:///workspace/Aetheris-Science-Agent-5mx5sado/Tests/ResearchOSTests/MissionLiveAcceptanceTests.swift#L4-L26) |

> 补充：本机**没有 RDKit** 时，还会额外 skip 4 项（[ResearchAnalysisServiceTests.swift](file:///workspace/Aetheris-Science-Agent-5mx5sado/Tests/ResearchOSTests/ResearchAnalysisServiceTests.swift#L170-L190)、[AgentResearchExecutionTests.swift](file:///workspace/Aetheris-Science-Agent-5mx5sado/Tests/ResearchOSTests/AgentResearchExecutionTests.swift#L39-L41)、[WorkflowResearchExecutionTests.swift](file:///workspace/Aetheris-Science-Agent-5mx5sado/Tests/ResearchOSTests/WorkflowResearchExecutionTests.swift#L8)）。因此「8 skip」对应的宿主环境是已装 RDKit；无 RDKit 时出现 12 skip 仍属正常，但**失败数必须为 0**。

按模块定位问题：

```zsh
swift test --disable-sandbox --filter PaperCompletionEngineTests
swift test --disable-sandbox --filter MissionSandboxTests
swift test --disable-sandbox --filter ConnectionPolicyTests
```

`MissionSandboxTests` 依赖 `/usr/bin/sandbox-exec` 与可用的 `python3`（[MissionSandboxTests.swift](file:///workspace/Aetheris-Science-Agent-5mx5sado/Tests/ResearchOSTests/MissionSandboxTests.swift#L17-L40)），缺失时是**失败**而不是 skip。

可选的真实云端验收（默认关闭，会产生真实模型调用）：

```zsh
AETHERIS_LIVE_CLOUD_PING=1 swift test --disable-sandbox --filter MissionLiveAspirinTests
```

### 4.2 后端（Cloudflare Worker）

```zsh
cd Cloudflare
npm test
```

- 脚本定义：`node --test test/*.test.js`（[package.json](file:///workspace/Aetheris-Science-Agent-5mx5sado/Cloudflare/package.json#L7-L9)）。
- **不需要 `npm install`**；测试使用 Node 内置运行器、内存 KV/R2 mock 与虚构上游，不访问真实服务（[Cloudflare/README.md](file:///workspace/Aetheris-Science-Agent-5mx5sado/Cloudflare/README.md#L5-L13)）。
- **基线预期**（本次在 Node v22.23.4 实测）：**45 项全通过、0 失败、0 skip**，分布为：

| 文件 | 用例数 |
| --- | --- |
| `test/worker.test.js` | 24 |
| `test/identity-v2.test.js` | 14 |
| `test/d1-sqlite.test.js` | 4 |
| `test/identity-migration.test.js` | 3 |

- Node 版本注意：`engines` 写的是 `>=20`，但 [d1-sqlite.test.js](file:///workspace/Aetheris-Science-Agent-5mx5sado/Cloudflare/test/d1-sqlite.test.js#L1-L3) 依赖 `node:sqlite`（Node ≥ 22.5）。若本机只有 Node 20，可先跑不依赖 sqlite 的三组（推导，依据上述 glob 与 import）：

```zsh
node --test test/worker.test.js test/identity-v2.test.js test/identity-migration.test.js
```

---

## 5. 本地运行与验收

### 5.1 启动 App

```zsh
open "dist/Aetheris Dev.app"      # dev 通道
open "dist/Aetheris.app"          # stable 通道（需先 ./build.sh release stable）
```

需要在终端看运行日志时，直接运行包内可执行文件（路径取自 [build.sh](file:///workspace/Aetheris-Science-Agent-5mx5sado/build.sh#L29)，可执行名取自 [Info.plist](file:///workspace/Aetheris-Science-Agent-5mx5sado/Resources/Info.plist#L9-L10)）：

```zsh
"dist/Aetheris Dev.app/Contents/MacOS/ResearchOS"
```

数据落盘位置：dev 为 `~/Library/Application Support/LabCrew`，stable 为 `~/Library/Application Support/Aetheris`（`AetherisDataDirectory`，[build.sh](file:///workspace/Aetheris-Science-Agent-5mx5sado/build.sh#L7-L20)；[Aetheris-说明书.md](file:///workspace/Aetheris-Science-Agent-5mx5sado/Aetheris-说明书.md#L11-L12)）。

### 5.2 App 人工验收要点

无自动化 UI 用例（快照测试默认 skip），按用户手册走查：

1. 首条消息同步创建会话并直接发送，不需要第二次输入（[Aetheris-说明书.md](file:///workspace/Aetheris-Science-Agent-5mx5sado/Aetheris-说明书.md#L30-L31)）。
2. 输入框左下「模式」可切换答疑/科研；答疑模式不创建 Mission。
3. 「设置 → 模型与路由」可配置本地模型或云端 trial；密钥只进钥匙串（[Aetheris-说明书.md](file:///workspace/Aetheris-Science-Agent-5mx5sado/Aetheris-说明书.md#L9-L16)）。
4. 工作区文件夹可切换，`Missions/`、`PROJECT_MEMORY.md`、产物落在所选工作区。
5. 右侧任务面板可看到执行状态；长任务可停止/恢复。
6. 论文主线：阶段看板、G1–G6 门禁、版本与回流记录可见（[开发.md](file:///workspace/Aetheris-Science-Agent-5mx5sado/开发.md#L376-L398)）。
7. 「检查更新」在 dev 通道请求 `https://aetheris-updates.pages.dev/dev/manifest.json`（[build.sh](file:///workspace/Aetheris-Science-Agent-5mx5sado/build.sh#L37)）。

### 5.3 启动本地后端

```zsh
cd Cloudflare
cp .dev.vars.example .dev.vars      # 首次
# 编辑 .dev.vars，填入本地随机值；该文件禁止提交
npx wrangler --version              # 仓库未锁定 wrangler 版本，建议记录实际版本
npx wrangler dev
```

- `.dev.vars` 的字段与示例值来自 [.dev.vars.example](file:///workspace/Aetheris-Science-Agent-5mx5sado/Cloudflare/.dev.vars.example#L1-L22)；`.dev.vars` 在 [.gitignore](file:///workspace/Aetheris-Science-Agent-5mx5sado/.gitignore#L49-L50) 中禁止提交。
- 本地可用简化值：`PBKDF2_ITERATIONS=1000` 仅供测试，生产默认并上限为 `100000`（[Cloudflare/README.md](file:///workspace/Aetheris-Science-Agent-5mx5sado/Cloudflare/README.md#L13)）。
- 健康检查：

```zsh
curl -s http://127.0.0.1:8787/v1/health
```

  接口定义见 [Cloudflare/README.md](file:///workspace/Aetheris-Science-Agent-5mx5sado/Cloudflare/README.md#L57)，端口 8787 与历史文档记录一致（[LabCrew-说明书.md](file:///workspace/Aetheris-Science-Agent-5mx5sado/LabCrew-说明书.md#L130)）；若端口被占用改用 `npx wrangler dev --port 8788`。

- 本地 D1 需要按顺序建表（[Cloudflare/README.md](file:///workspace/Aetheris-Science-Agent-5mx5sado/Cloudflare/README.md#L33)；迁移目录绑定见 [wrangler.jsonc](file:///workspace/Aetheris-Science-Agent-5mx5sado/Cloudflare/wrangler.jsonc#L30-L37)）。两种等价写法（推导自 wrangler 配置与迁移文件顺序）：

```zsh
npx wrangler d1 migrations apply aetheris-identity --local
# 或按文件顺序显式执行
npx wrangler d1 execute aetheris-identity --local --file=migrations/0001_identity.sql
npx wrangler d1 execute aetheris-identity --local --file=migrations/0002_legacy_exchange_and_password_verification.sql
```

> `wrangler.jsonc` 中的 `REPLACE_WITH_AETHERIS_KV_NAMESPACE_ID` 与 `REPLACE_WITH_AETHERIS_D1_DATABASE_ID` 只是占位符（[wrangler.jsonc](file:///workspace/Aetheris-Science-Agent-5mx5sado/Cloudflare/wrangler.jsonc#L24-L37)）。本地 `--local` 运行不需要真实云端 ID；接入真实 Cloudflare 资源时才需替换，且属于线上操作，须另行确认。

### 5.4 让本地 App 连本地后端（仅 debug 构建）

App 的云端基地址默认 `https://aetheris-api.pages.dev`（[ConnectionPolicy.swift](file:///workspace/Aetheris-Science-Agent-5mx5sado/Sources/ResearchOS/Services/ConnectionPolicy.swift#L126)）。debug 构建会读取偏好键 `AetherisCloudBaseURL`（[CloudSessionCoordinator.swift](file:///workspace/Aetheris-Science-Agent-5mx5sado/Sources/ResearchOS/Services/CloudSessionCoordinator.swift#L60-L72)），且只有 debug 才允许非官方 origin（[ConnectionPolicy.swift](file:///workspace/Aetheris-Science-Agent-5mx5sado/Sources/ResearchOS/Services/ConnectionPolicy.swift#L113-L114)、#L248-L253）。

```zsh
# 1) 必须使用 debug 配置构建
./build.sh debug dev

# 2) 指向本地 Worker
defaults write local.aetheris.desktop.dev AetherisCloudBaseURL "http://127.0.0.1:8787"

# 3) 先退出正在运行的 App（⌘Q），再启动使偏好生效
open "dist/Aetheris Dev.app"

# 4) 验收后恢复默认
defaults delete local.aetheris.desktop.dev AetherisCloudBaseURL
```

> `release` 构建会忽略该偏好，强制使用官方 origin（[ConnectionPolicy.swift](file:///workspace/Aetheris-Science-Agent-5mx5sado/Sources/ResearchOS/Services/ConnectionPolicy.swift#L258-L296)）。因此**本地后端联调只能对 debug 构建做**，`release` 包只验证联网/登录/中继正式环境。

### 5.5 云端部署（本次不执行，仅列出依据）

生产部署步骤在 [Cloudflare/README.md](file:///workspace/Aetheris-Science-Agent-5mx5sado/Cloudflare/README.md#L15-L36)，涉及 Cloudflare 账号凭据、D1/KV/R2 资源与 4 个 secret（`ADMIN_TOKEN`、`UPSTREAM_API_KEY`、`AETHERIS_PASSWORD_PEPPER`、`AETHERIS_FINGERPRINT_PEPPER`），并明确要求「生产执行必须单独批准」。本地验收阶段**不要**执行 `npx wrangler deploy`、`npx wrangler secret put` 或对生产 D1 应用迁移。

---

## 6. 常见失败与排查

| 现象 | 原因 | 处理 |
| --- | --- | --- |
| `swift: command not found` / `xcrun: error: invalid active developer path` | 未安装 Command Line Tools 或 Xcode 路径失效 | `xcode-select --install`；装好完整 Xcode 后 `sudo xcode-select -s /Applications/Xcode.app/Contents/Developer`，必要时 `sudo xcodebuild -license accept`（Apple 工具链修复命令，非仓库脚本） |
| `no such module 'XCTest'`，或测试目标编译失败 | 只有 Command Line Tools，缺少 XCTest | 安装完整 Xcode（测试文件均 `import XCTest`），再确认 `xcode-select -p` 指向 Xcode |
| `xcodebuild -version` 报 `requires Xcode, but active developer directory ... is a command line tools instance` | 活动工具链是 CLT | 同上切换 `xcode-select`；仅编译可执行文件时 CLT 可能够用，但测试与打包需完整 Xcode |
| 在 Linux/CI 上 `swift build` 失败（找不到 SwiftUI/AppKit） | 项目是 macOS 14+ 原生 App | 只能在 macOS（arm64/Intel）构建，Linux 无法编译 |
| `swift test` 报 `Operation not permitted`（涉及 `/Library/Developer/CommandLineTools/usr/bin/realpath`） | macOS/Xcode-beta 的 SwiftPM 沙箱限制，历史已知问题 | 始终加 `--disable-sandbox`；**不要**为了绕过去关闭测试沙箱或改 `allow default`（[开发.md](file:///workspace/Aetheris-Science-Agent-5mx5sado/开发.md#L411)） |
| `MissionSandboxTests` 失败：提示 sandbox-exec 不存在或 Python 不可用 | 代码沙箱强制要求 `/usr/bin/sandbox-exec` 与 `python3`，缺失时拒绝无沙箱执行 | 安装 Command Line Tools 获得 `sandbox-exec`/`python3`；错误文案见 [MissionCodeRunner.swift](file:///workspace/Aetheris-Science-Agent-5mx5sado/Sources/ResearchOS/Mission/MissionCodeRunner.swift#L13-L17) |
| App 内提示「未找到 python3」/ 检测不到运行时 | 未装 Python 或路径不在查找列表 | 安装 `python3`（Homebrew 或 CLT 版本）；查找顺序 [MissionCodeRunner.swift](file:///workspace/Aetheris-Science-Agent-5mx5sado/Sources/ResearchOS/Mission/MissionCodeRunner.swift#L33-L38) |
| 测试出现 12 个 skip 而非 8 个 | 本机缺 RDKit（另有 4 项 RDKit 用例 skip） | 属正常；只要失败数为 0 即通过。需要覆盖这 4 项时装 RDKit 后重跑 |
| `./build.sh: bad substitution` / `${0:A:h}` 报错 | 用 bash/sh 执行了 zsh 脚本 | 用 `./build.sh`（shebang 为 `/bin/zsh`），不要 `bash build.sh` |
| 构建成功但 `codesign --verify` 失败或 App 打不开 | build.sh 的 ad-hoc 签名被 `\|\| true` 忽略失败；签名后若再改动包内容会失效 | 重新执行 `./build.sh`，不要手工改 `dist/*.app` 内文件；`codesign --force --deep --sign - "dist/Aetheris Dev.app"` 可修复本地包（与 build.sh 同一策略） |
| macOS 拦截打开（「无法验证开发者」） | 本地为 ad-hoc 签名、无公证 | 系统设置 → 隐私与安全性 → 「仍要打开」；仅对本机构建或可信内测包使用 `xattr -dr com.apple.quarantine`，不要全局关闭 Gatekeeper |
| 双击启动后立刻退出 / 无窗口 | 可能缺少资源或崩溃 | 用 `"dist/Aetheris Dev.app/Contents/MacOS/ResearchOS"` 前台运行看 stderr；检查 `Resources/AppIcon.icns`、`ExecutionScripts/` 是否被误删 |
| `dist/…app` 找不到 | 通道名拼错（脚本只认 `stable`，其他值一律变 `dev`） | 按 [build.sh](file:///workspace/Aetheris-Science-Agent-5mx5sado/build.sh#L7-L20) 用 `dev`/`stable`；看终端 `BUILT_APP=` 行确认实际路径 |
| 图标缺失/不显示 | `Resources/AppIcon.icns` 被删或图标源变更 | `./Scripts/make_icons.sh` 重新生成（需要 macOS 的 `sips`/`iconutil`） |
| `npm test` 报 `Cannot find module 'node:sqlite'` | Node 版本低于 22.5 | 升级到 Node 22 LTS；或先跑 4.2 中不含 sqlite 的三组 |
| `npx wrangler` 行为与文档不一致 | 仓库未固定 wrangler 版本，`npx` 会拉最新版 | `npx wrangler --version` 记录版本；必要时固定到已验证版本后重试 |
| 本地后端启动后登录/注册失败 | 缺少 `.dev.vars` 或 pepper | 复制 [.dev.vars.example](file:///workspace/Aetheris-Science-Agent-5mx5sado/Cloudflare/.dev.vars.example#L1-L22) 并填值；缺 password pepper 会 fail closed（[Cloudflare/README.md](file:///workspace/Aetheris-Science-Agent-5mx5sado/Cloudflare/README.md#L28)） |
| release 包连不上本地后端（报自定义端点不允许） | Release 只允许官方 origin | 用 `./build.sh debug dev` 做本地联调；release 包按 5.5 走正式环境 |
| 8787 端口被占用 | 其他进程或上一次 wrangler 未退出 | `npx wrangler dev --port 8788`，并同步 `defaults write ... 8788` |
| `swift test` 出现与 UI/AppKit 相关的莫名失败 | 无 WindowServer 的 SSH 会话 | 在本机桌面登录的终端中运行；不要用无人值守 SSH 跑 UI 相关测试 |

---

## 7. 交付前检查清单

### A. 环境

- [ ] `sw_vers` 显示 macOS 14.0 或更高
- [ ] `swift --version` 显示 5.9 或更高
- [ ] `xcode-select -p` 指向完整 Xcode（不是仅 CommandLineTools）
- [ ] `node --version` ≥ 20（跑完整后端测试建议 ≥ 22.5）
- [ ] `python3 --version` 可用；`ls /usr/bin/sandbox-exec` 存在
- [ ] 在桌面登录会话的终端中操作（非纯 SSH）

### B. 代码

- [ ] 仓库克隆完成，当前在 `main` 分支
- [ ] `git status --short` 干净（除本指南文档外无改动）
- [ ] 未提交 `.dev.vars`、`dist/`、`.build/`、`node_modules/`

### C. 构建

- [ ] `./build.sh debug dev` 成功，产出 `dist/Aetheris Dev.app`
- [ ] `./build.sh release stable` 成功，产出 `dist/Aetheris.app`
- [ ] 终端出现 `BUILT_APP=...` 与 `UPDATE_CHANNEL=...` 两行
- [ ] `plutil -p` 核对 `CFBundleShortVersionString=0.7.0`、`CFBundleVersion=11`、通道与 Bundle ID 正确
- [ ] `codesign --verify --deep --strict "dist/…app"` 通过（ad-hoc 签名即预期状态）
- [ ] `Contents/Resources/ExecutionScripts/` 内两个 Python 脚本存在

### D. 测试

- [ ] `swift test --disable-sandbox` 退出码为 0
- [ ] 输出为 466 项用例、0 失败、8 项 skip（无 RDKit 时 12 项 skip 亦可接受）
- [ ] skip 项均为快照/真实模型/RDKit 类条件跳过，无业务用例被跳过
- [ ] `MissionSandboxTests` 未失败（9 项通过，含 Python/sandbox-exec 用例）
- [ ] `cd Cloudflare && npm test` 45 项全通过、0 失败
- [ ] 未设置任何 `AETHERIS_LIVE_*` / `RESEARCHOS_*_SNAPSHOT` 环境变量做常规回归

### E. 运行与验收

- [ ] `open "dist/Aetheris Dev.app"` 可正常启动且窗口出现
- [ ] 首条消息可同步创建会话并直接发送
- [ ] 「设置 → 模型与路由」可保存并显示模型配置
- [ ] 可切换工作区，产物写入所选目录
- [ ] `npx wrangler dev` 启动后 `curl -s http://127.0.0.1:8787/v1/health` 返回 `{"ok":true,...}`
- [ ] 本地 D1 已按 `migrations/0001` → `0002` 顺序应用（如验收涉及登录/账户）
- [ ] debug 包已通过 `AetherisCloudBaseURL` 指向本地后端并完成一次请求（验收后已删除该偏好）
- [ ] `release` 包仅验证官方云端地址，未使用本地覆盖

### F. 交付与记录

- [ ] 记录本次构建命令、通道、产物绝对路径
- [ ] 记录测试日志路径与最终统计行（466/0/8、45/0/0）
- [ ] 记录 Xcode、Swift、Node、wrangler、python3 实际版本
- [ ] 明确交付包为 **ad-hoc 签名、未公证**，不可对外分发（[Aetheris-说明书.md](file:///workspace/Aetheris-Science-Agent-5mx5sado/Aetheris-说明书.md#L217)）
- [ ] 未执行任何生产部署/生产迁移/生产 secret 写入
- [ ] 回滚方式：直接删除 `dist/` 重新构建，或用上一版本产物替换；不涉及线上数据

---

## 8. 附：仓库中不存在、不要照抄的内容

| 容易误用的东西 | 实际情况 |
| --- | --- |
| `.xcodeproj` / `.xcworkspace` | 仓库**没有** Xcode 工程，全部构建走 `build.sh` / `swift build`，不要用 `xcodebuild -project` |
| `Scripts/publish_router_release.sh` | 仅在历史文档 [LabCrew-说明书.md](file:///workspace/Aetheris-Science-Agent-5mx5sado/LabCrew-说明书.md#L107-L117) 出现，当前 `Scripts/` 只有 `make_icons.sh`、`generate_icon.swift`、`sign_release.swift`，该发布脚本**不存在** |
| `npm run dev` | [Cloudflare/package.json](file:///workspace/Aetheris-Science-Agent-5mx5sado/Cloudflare/package.json#L7-L9) 只有 `test` 脚本，本地后端用 `npx wrangler dev` |
| `npm install` | 后端零第三方依赖，测试不需要安装（[Cloudflare/README.md](file:///workspace/Aetheris-Science-Agent-5mx5sado/Cloudflare/README.md#L11)） |
| 生产部署/迁移 | 明确不在本次交付范围，且必须单独批准（[Cloudflare/README.md](file:///workspace/Aetheris-Science-Agent-5mx5sado/Cloudflare/README.md#L15-L36)；[开发.md](file:///workspace/Aetheris-Science-Agent-5mx5sado/开发.md#L409)） |
| 更新包签名工具 | `Scripts/sign_release.swift` 存在（参数 `--archive --version --build --file --notes --output [--private-key]`，默认私钥 `~/Library/Application Support/LabCrew/signing/release-private-key.bin`），但**发布上传链路未包含在仓库中**；本地验收不需要它 |

---

## 9. 出处索引

| 文件 | 本文引用内容 |
| --- | --- |
| [build.sh](file:///workspace/Aetheris-Science-Agent-5mx5sado/build.sh) | 参数、通道、产物路径、`swift build --disable-sandbox`、plutil 注入、ad-hoc 签名、`BUILT_APP` 输出 |
| [Package.swift](file:///workspace/Aetheris-Science-Agent-5mx5sado/Package.swift) | Swift 5.9 工具链、macOS 14、可执行目标 `ResearchOS`、测试目标 `ResearchOSTests` |
| [Scripts/make_icons.sh](file:///workspace/Aetheris-Science-Agent-5mx5sado/Scripts/make_icons.sh) | 图标生成流程与依赖工具 |
| [Scripts/sign_release.swift](file:///workspace/Aetheris-Science-Agent-5mx5sado/Scripts/sign_release.swift) | 更新清单签名参数与私钥默认路径 |
| [Tests/ResearchOSTests/](file:///workspace/Aetheris-Science-Agent-5mx5sado/Tests/ResearchOSTests) | 57 个测试文件、466 个 `func test`、条件 skip 条件 |
| [Cloudflare/package.json](file:///workspace/Aetheris-Science-Agent-5mx5sado/Cloudflare/package.json) | `npm test` 命令、Node engines |
| [Cloudflare/wrangler.jsonc](file:///workspace/Aetheris-Science-Agent-5mx5sado/Cloudflare/wrangler.jsonc) | Worker 入口、KV/D1 绑定、迁移目录、占位符 |
| [Cloudflare/README.md](file:///workspace/Aetheris-Science-Agent-5mx5sado/Cloudflare/README.md) | 无依赖测试、`.dev.vars`、部署与迁移顺序、健康检查、secret 清单 |
| [Cloudflare/.dev.vars.example](file:///workspace/Aetheris-Science-Agent-5mx5sado/Cloudflare/.dev.vars.example) | 本地环境变量字段 |
| [开发.md](file:///workspace/Aetheris-Science-Agent-5mx5sado/开发.md#L402-L411) | 466/0/8 测试基线、`--disable-sandbox` 原因、未发布未部署状态 |
| [Aetheris-说明书.md](file:///workspace/Aetheris-Science-Agent-5mx5sado/Aetheris-说明书.md) | 版本号、macOS 14+、双通道数据目录、无公证说明、人工验收路径 |
| [ConnectionPolicy.swift](file:///workspace/Aetheris-Science-Agent-5mx5sado/Sources/ResearchOS/Services/ConnectionPolicy.swift#L113-L296) | 官方云端 origin、release 禁止自定义端点 |
| [CloudSessionCoordinator.swift](file:///workspace/Aetheris-Science-Agent-5mx5sado/Sources/ResearchOS/Services/CloudSessionCoordinator.swift#L60-L72) | `AetherisCloudBaseURL` 偏好键 |
| [MissionCodeRunner.swift](file:///workspace/Aetheris-Science-Agent-5mx5sado/Sources/ResearchOS/Mission/MissionCodeRunner.swift#L13-L38) | `sandbox-exec` 与 `python3` 依赖 |
