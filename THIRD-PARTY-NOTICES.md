# 第三方组件说明（Third-Party Notices）

本文档记录 Aetheris 仓库中实际使用的第三方组件、不随仓库分发的平台组件，以及未来引入第三方代码时的登记规则。

## 1. 当前依赖结论

截至本文件新增时，仓库内**没有随源码分发或链接的第三方代码包**：

| 范围 | 依赖情况 | 核查依据 |
| --- | --- | --- |
| macOS 客户端 `Sources/ResearchOS` | 无 Swift Package Manager 依赖 | [Package.swift](Package.swift) 的 `dependencies` 为空 |
| Cloudflare Worker `Cloudflare/` | 无 npm 运行时/开发依赖 | [package.json](Cloudflare/package.json) 未声明 `dependencies` / `devDependencies` |
| 执行脚本 `ExecutionScripts/*.py` | 仅使用 Python 标准库 | 脚本 `import` 均为 `json`、`sys`、`csv`、`math`、`statistics` 等标准库模块 |
| 图标 | 由仓库内脚本生成 | `Scripts/make_icons.sh`、`Scripts/generate_icon.swift` |
| 测试 | XCTest（Apple 系统框架）与 `node --test`（Node.js 内置测试运行器） | `Tests/`、`Cloudflare/test/` |

因此当前不需要为任何第三方代码包附加许可证副本。`NOTICE` 已按实际情况声明上述结论。

## 2. Apple 系统框架与平台组件

Aetheris 客户端使用 SwiftUI、AppKit、Foundation、PDFKit、Charts、WebKit、QuickLookUI、Security、CryptoKit、Carbon、UniformTypeIdentifiers 等 Apple 系统框架。这些框架：

- 由 Apple 随 macOS SDK 与操作系统提供，**不包含在本仓库中**，也不随本仓库源码分发；
- 使用与分发受 Apple 的 SDK 许可协议、Xcode 许可协议及 App Store 相关条款约束，而不是 Apache License 2.0；
- 构建产物（`.app`）在分发时仍需遵守 Apple 对系统框架和运行时的要求。

同理，Swift 工具链、Node.js、Cloudflare Workers 运行时也不在本仓库内分发。

## 3. 外部服务不是第三方代码

Aetheris 会按用户配置访问模型服务、Crossref API、Cloudflare Worker 与更新站点。这些是**网络服务**，不是随仓库分发的代码；其数据处理规则由各服务提供方自己的条款约束。相关数据处理边界见 [Aetheris-说明书.md](Aetheris-说明书.md) 第 8 节。

## 4. 未来引入第三方代码时的登记规则

任何新增的第三方源码、二进制依赖、字体、图标或代码片段，必须在同一个改动中完成以下登记：

1. **记录来源**：名称、版本或 commit、上游仓库地址、引入方式（SwiftPM、npm、直接复制、生成物）。
2. **记录许可证**：附上许可证名称与全文或稳定链接；不得引入与 Apache-2.0 不兼容的许可证。
3. **补充 NOTICE**：若上游要求保留归属声明（Apache-2.0、BSD、MIT 等），把必要声明加入根目录 `NOTICE`。
4. **更新本文件**：在本文档新增一行，写明组件、版本、许可证、用途与是否随二进制分发。
5. **随二进制分发**：若组件被链接或打包进 `.app`，发布流程必须同时分发 `LICENSE`、`NOTICE` 与本文件，并保留上游要求的版权行。
6. **禁止静默引入**：不得通过复制粘贴、生成式工具输出或未登记的间接依赖引入第三方代码。

## 5. 商标

“Aetheris”“Aetheris Science Agent”名称与 Aetheris Logo 不属于 Apache-2.0 的授权范围。详见 [README.md](README.md) 的「License / 源码可得性」一节。
