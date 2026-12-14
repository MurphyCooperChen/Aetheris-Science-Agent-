# Aetheris-Science-Agent-
Aetheris专为高校科研流程设计

## 说明文档

- [开发.md](开发.md)：总纲、进度与工程约定
- [Aetheris-说明书.md](Aetheris-说明书.md)：面向用户的功能与使用说明
- [LabCrew-说明书.md](LabCrew-说明书.md)：早期版本使用说明（历史参考）

## License / 源码可得性

- **许可证**：本项目（macOS 客户端与 `Cloudflare/` Worker 后端）基于 [Apache License 2.0](LICENSE) 发布。
- **源码仓库**：<https://github.com/MurphyCooperChen/Aetheris-Science-Agent->（默认分支 `main`）。
- **开源范围**：仓库内全部客户端与后端源码均为同一许可证下的完整源码，不存在 open core、Pro 闭源模块或付费门禁；付费/积分仅用于云端模型与账户服务，不影响源码可得性。
- **再分发义务**：修改或再分发时需保留版权行、[LICENSE](LICENSE) 与 [NOTICE](NOTICE)，并在修改过的文件中标注变更（Apache-2.0 第 4 条）。
- **第三方组件**：当前 App 侧无 SwiftPM 依赖，Cloudflare 侧无 npm 依赖，仅使用 Apple 系统框架、Node.js 标准库与 Cloudflare 运行时；这些平台组件不随仓库分发。详见 [THIRD-PARTY-NOTICES.md](THIRD-PARTY-NOTICES.md)。
- **贡献**：除非另有明确声明，提交到本仓库的贡献默认按 Apache-2.0 第 5 条以同一许可证授权。
- **商标**：Apache-2.0 不授予商标权。“Aetheris”“Aetheris Science Agent”名称与 Aetheris Logo 不在许可证授权范围内，不得用于暗示官方背书；合理描述来源的用法除外。
- **隐私与数据处理**：源码、Keychain 存储、更新检查与无遥测声明见 [Aetheris-说明书.md](Aetheris-说明书.md) 第 8 节。
