# Aetheris · 科研多智能体工作台

> Aetheris 是一款面向高校科研流程的 macOS 原生应用，把「文献检索 → 实验设计 → 论文撰写 → 同行评审」串成一条由多个 LLM 智能体协作完成的流水线。

**在线中继演示**：https://aetheris-api.pages.dev

---

## 它解决什么问题

传统科研写作工具只是「更好的编辑器」，Aetheris 把研究过程本身工程化：

- **多智能体协作**：Agent、Mission、Paper、Workflow 四类智能体分工，可并行检索、分析、起草、评审。
- **云中继 + 直连双模式**：内置 Cloudflare Workers 边缘中继，把多家 LLM（MiMo / DeepSeek 等）统一成 OpenAI 兼容接口；也支持用户填自己的 API Key 直连。
- **科研质量门**：每一步产出都经过证据核对、引用校验、逻辑一致性检查，不把「看起来像论文」当成果。
- **本地优先**：8 万行 Swift 代码跑在 macOS 上，数据落本地，密钥进 Keychain，不做云端锁定。

## 技术栈

| 层 | 技术 |
|---|---|
| 客户端 | Swift / SwiftUI / macOS 原生 |
| 云中继 | Cloudflare Workers + KV + D1 + R2 |
| 模型接入 | OpenAI 兼容协议（MiMo V2.6、DeepSeek V4） |
| 认证 | PBKDF2 口令派生 + 设备指纹 + 匿名试用 |
| 测试 | XCTest（92 个测试文件）+ Node 单测（Worker 46 项） |

## 项目规模

- **182** 个 Swift 源文件 · 约 **80,000** 行客户端代码
- **15** 个 Cloudflare Worker 模块 · **4,558** 行边缘中继代码
- **92** 个测试文件，覆盖 Agent 运行时、Mission 编排、论文引擎、模型路由等核心路径

## 模块一览

```
Sources/ResearchOS/
├── Agent/      智能体循环、模型客户端、审批策略、子智能体
├── Mission/     任务编排、沙箱、工件版本管理
├── Paper/      论文生命周期引擎、实验引擎、门禁决策
├── Workflow/    画布编排、步骤规划、执行引擎
├── Services/    云账号、Keychain、更新、网络策略
├── Browser/     内置任务浏览器
└── App/         macOS 应用壳、设置、模型选择器
```

Cloudflare 侧：
```
Cloudflare/src/
├── relay.js            OpenAI 兼容中继转发
├── routes-v2-auth.js    账号注册/登录/试用配额
├── identity-repository.js 用户身份与指纹存储
├── security.js         速率限制与注入防护
├── updates.js           R2 发布与更新通道
└── models.js            模型目录与推理能力声明
```

## 近期动态

- **2026-12-22** · 智能体循环与研究工作流推进（`108c083`）
- **2026-12-22** · 中继与客户端全面支持 **MiMo V2.6 Pro**（1M 上下文，共享上游透传）（`8079973`）
- **2026-12-14** · 清理图标与本地运行产物，整理为可开源状态（`2207098` / `9ba19f6`）
- **2026-12-14** · 导入 Aetheris 源码与说明文档（`4b13e3f`）

## 当前限制（诚实说明）

- **云端中继为试用模式**：匿名试用有配额限制，正式账号体系仍在灰度；不用于生产级研究。
- **MiMo Pro 线上放行待完成**：代码已支持，线上白名单仍在切换中（本地测试 46 项全绿）。
- **macOS-only**：未做 iOS / Linux / Windows 适配。
- **论文引擎为规则驱动**：门禁与评审基于启发式规则，不是经过同行评议的学术系统。
- **文档为中文**：工程文档与说明书以中文撰写，英文版本未维护。

## 说明文档

- [开发.md](开发.md)：总纲、进度与工程约定
- [Aetheris-说明书.md](Aetheris-说明书.md)：面向用户的功能与使用说明
- [LabCrew-说明书.md](LabCrew-说明书.md)：早期版本使用说明（历史参考）
- [Aetheris-Agent任务流程重设计-2026-12-14.md](Aetheris-Agent任务流程重设计-2026-12-14.md)：Agent 任务流程重设计

## 许可证

本项目基于 [Apache License 2.0](LICENSE) 开源。
