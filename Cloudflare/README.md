# Aetheris Cloud

Aetheris macOS App 的 Cloudflare Workers + KV + R2 后端。负责账户、积分、OpenAI 兼容聊天中转，以及保留原始签名信息的更新分发。支付未接入时 `/v1/billing/checkout` 明确返回 `501 payments_not_configured`。

## 本地测试

```sh
npm test
```

无需安装第三方依赖。测试使用 Node 内置测试运行器、内存 KV/R2 mock 和虚构上游，不访问真实服务。

本地开发时复制 `.dev.vars.example` 为 `.dev.vars` 并填入本地值；`.dev.vars` 不应提交。`PBKDF2_ITERATIONS=1000` 只供测试；Cloudflare WebCrypto 当前最高支持 100000 次，生产默认并上限为 100000。

## 部署（不在本次交付中执行）

1. 在 Cloudflare 创建 KV namespace、名为 `aetheris-identity` 的 D1 database，以及名为 `aetheris-releases` 的 R2 bucket。
2. 核对 `wrangler.jsonc` 的 `kv_namespaces` 中 `AETHERIS_KV` ID 是否属于目标环境，并将 `REPLACE_WITH_AETHERIS_D1_DATABASE_ID` 替换为真实 D1 ID；如 database 名称不同，同步修改配置。`AETHERIS_DB` 是 `/v2/auth/*`、设备吊销、刷新轮换和一次性旧会话兑换的必要绑定；未配置时这些接口返回 503。更新分发还需要为 `AETHERIS_RELEASES` 配置 R2 bucket 绑定；当前仓库的 `wrangler.jsonc` 尚未包含该绑定，不能据此认定更新上传/下载已具备生产配置。
3. 设置 secrets（不要写入 `wrangler.jsonc`）：

```sh
npx wrangler secret put ADMIN_TOKEN
npx wrangler secret put UPSTREAM_API_KEY
npx wrangler secret put AETHERIS_PASSWORD_PEPPER
npx wrangler secret put AETHERIS_FINGERPRINT_PEPPER
```

缺少 password pepper 时，新注册和需要升级的密码哈希会 fail closed；旧 KV 密码登录仅用于兼容过渡。两个 pepper 应使用独立的高熵随机值并备份在可靠的密钥管理位置；丢失 pepper 会使已升级密码无法验证。

`UPSTREAM_BASE_URL` 是非 secret 变量时可加入 `vars`，也可按环境设置；必须为 HTTPS，例如 `https://api.example.com/v1`。不要在日志、客户端或仓库中保存真实 token。

4. 按需设置非敏感变量：`APP_ORIGIN`（默认 `null`，禁止浏览器跨域；macOS 原生请求不受 CORS 限制）、`ALLOWED_MODELS`（逗号分隔，空为不限制模型名）、`SIGNUP_CREDITS`、`CREDITS_PER_1K_TOKENS`、`PRICE_MULTIPLIER`、`CREDITS_PER_CNY`、`MODEL_PRICING_JSON`、`RELAY_RESERVE_CREDITS`、`RELAY_MODE`。
5. 先在本地 D1 或临时环境验证，再由运营方对目标 D1 按顺序应用 `migrations/0001_identity.sql` 和 `0002_legacy_exchange_and_password_verification.sql`。生产执行不属于本次交付，必须单独批准。旧 KV 用户批量迁移默认 dry-run；只有在保留 ID/积分、处理邮箱/ID 冲突并完成 D1 登录验证后，才可由运维调用 `migrateLegacyUsers({ apply: true, clearLegacyPassword: true })`。`clearLegacyPassword` 仍要求账户存在 `legacy_password_verified_at`，单独的运维开关不能清除未验证 verifier。
6. 检查配置后由运营方自行执行 `npx wrangler deploy`；本次交付不执行部署。仓库 `wrangler.jsonc` 显式使用 `RELAY_MODE=beta`，不会因代码默认值而退回匿名 trial。

`RELAY_MODE=beta` 要求有效 v2 访问令牌、账户、设备和会话，不检查余额、不预扣或写积分流水，成功响应带 `X-Aetheris-Billing: beta-free`。过渡期旧 KV Bearer 仅在 `LEGACY_SESSIONS_ENABLED=true` 且尚未兑换时按兼容逻辑接受；完成一次性兑换后立即失效。`trial` 允许匿名调用且始终免费；`closed` 要求登录且有积分并进行预扣/结算；`open` 仅允许 `ADMIN_TOKEN` 管理调用，不经过用户积分。速率限制是 Worker isolate 内存中的 best-effort 固定窗口，不是全局限额或支付级风控。

## 发布、迁移与回滚 Runbook

以下步骤由运营人员在获得单独发布批准后执行；仓库中的脚本和文档不会自动部署。

### 发布前

1. 在仓库根目录运行 `./Scripts/preflight_release.sh`，处理全部 `FAIL`，记录 `SKIP` 的签名、公证或第三方运行时检查。
2. 运行 `swift build --disable-sandbox` 与 `swift test --disable-sandbox`，保存退出码和测试总数。
3. 将 `wrangler.jsonc` 中的 KV/D1 占位符替换为目标环境的**非 secret 资源 ID**；不要把真实 ID 提交回公开仓库，可使用本地未跟踪配置或部署时覆盖。
4. 确认 `RELAY_MODE`、上游地址、模型价格和积分参数属于目标环境；先用测试账户验证注册、登录、余额、幂等中继和更新清单，不使用真实生产密钥做压测。

### D1 迁移顺序与回滚

1. 备份目标 D1，并在预发环境按顺序执行 `migrations/0001_identity.sql`、`0002_legacy_exchange_and_password_verification.sql`；记录执行时间、迁移文件名和行数校验。
2. 生产先执行向后兼容的扩展式迁移（新增表/列、保留旧列），确认旧版 Worker 仍可读写后再切换 Worker。
3. 若新版本异常，优先回滚 Worker 代码与 `RELAY_MODE`/价格配置；**不要立即删除新表、新列或回填数据**。只有确认旧版本兼容且已备份时，才执行经单独评审的逆向 SQL。
4. 旧 KV 用户批量迁移先 dry-run；只有在保留 ID/积分、处理邮箱冲突并验证 D1 登录后才允许 apply。回滚期间暂停 `clearLegacyPassword`，避免破坏旧登录兼容链。

### Worker 与更新站回滚

- 使用 Cloudflare 的版本回滚到上一已知良好 Worker；恢复上一版非 secret 配置后重新检查 `/v1/health`、登录和余额。
- 更新清单与 ZIP 采用不可变文件名和原子切换：保留上一版已签名 `manifest.json`、ZIP 与 SHA-256。异常时把 `updates/manifest.json` 恢复为上一版并刷新 CDN 缓存，不删除新包以便审计。
- 暂停公开更新时，App 必须显示“更新已暂停”且不发起检查/下载；强制升级策略只能由已签名且经过验证的清单字段驱动，不能靠远程任意 JSON 关闭安全校验。
- 强制最低版本使用清单可选字段 `minimumSupportedBuild`（纯数字 build，且不得高于该清单自身 `build`）。该字段仅在存在时追加到原 V2 签名 payload 的最后一行（普通清单 payload 不变）；旧版 App 不认识它，因此带此字段的新清单不能使用旧 V1 签名。低于下限的构建进入阻断页，不能“跳过此版本”；未配置该字段时保持普通可选更新。签名命令示例：`swift Scripts/sign_release.swift --archive Aetheris.zip --version 1.2.0 --build 120 --file Aetheris-1.2.0.zip --output manifest.json --minimum-supported-build 118`（真实私钥只从本机安全位置读取，不进入命令历史、仓库或日志）。

### 密钥轮换

- `ADMIN_TOKEN`、`UPSTREAM_API_KEY`、`AETHERIS_PASSWORD_PEPPER`、`AETHERIS_FINGERPRINT_PEPPER` 与 Ed25519 更新签名私钥分开管理，不写入 Git、日志、截图或反馈诊断。
- 上游/管理员令牌：先在云端设置新 secret，再验证新旧切换窗口，最后撤销旧令牌。
- 密码 pepper：轮换会影响既有密码验证，必须先设计双 pepper 解密/验证或强制重置流程；**不得直接替换后宣称平滑兼容**。
- 更新签名密钥：使用 `keyID` 和受信任公钥列表轮换，保留旧公钥至少覆盖仍在安装的旧版本；私钥泄露时立即停用对应 keyID、发布撤销清单并评估强制升级。
- 每季度或怀疑泄露时轮换；离开团队/设备丢失时立即撤销相关令牌和设备会话。真实资源 ID 不是密钥，但也不应出现在公开模板或截图中。

## API 摘要

所有 JSON 错误均为 `{"error":{"code":"...","message":"..."}}`。认证使用 `Authorization: Bearer <session>`；管理接口使用 `Authorization: Bearer <ADMIN_TOKEN>`。

| 方法与路径 | 说明 |
| --- | --- |
| `POST /v1/auth/register` | `{email,password,displayName?}`；密码 10–1024 位；成功 `201 {token,expiresAt,expiresIn,user}`；重复邮箱 `409 email_exists` |
| `POST /v1/auth/login` | 同上凭证；失败统一 `401 invalid_credentials`；成功返回 session |
| `GET /v1/auth/me` | 返回 `{user,credits}` |
| `POST /v1/auth/logout` | 删除当前 session，返回 `{ok:true}` |
| `GET /v1/credits/balance` | `{credits,currency:"credits"}` |
| `GET /v1/credits/ledger` | 最近最多 50 条，`{entries,ledger}`，不含密码或令牌 |
| `POST /v1/admin/credits/grant` | 管理员；`{email,amount,reason,idempotencyKey}`，非零整数；同键同指纹重放，同键不同请求 `409` |
| `POST /v1/billing/checkout` | `501 payments_not_configured` |
| `POST /v1/relay/chat/completions` | 登录会话；OpenAI chat completions 请求，最大 1 MiB；支持 `stream` |
| `GET /v1/update/info?currentVersion=1.2.3` | 有更新时在顶层及 `manifest` 返回清单；否则 `updateAvailable:false` |
| `GET /updates/manifest.json` | R2 `updates/manifest.json`，公开缓存 60 秒 |
| `GET /updates/<file>` | 仅 `.json` / `.zip`；读取 R2 `updates/<file>` |
| `PUT /v1/admin/updates/<filename>` | 管理员；仅 `manifest.json` 或 `Aetheris-*.zip`，最大 300 MiB，流式写 R2 |
| `GET /v1/health` | `{ok:true,service:"aetheris-cloud",version}` |

### 代金券积分与真实价格

云端 `credits` 是 **Worker/KV 服务端记账的代金券积分**，不是现金、可提现余额、股权或其他资产，也不代表上游厂商的实际账单金额。当前支付未开通，不能购买或提现，只能由管理员发放，或通过 `SIGNUP_CREDITS` 配置注册赠送。`CREDITS_PER_CNY=100` 表示按当前记账口径 **100 积分 = 1 元代金券面额**。

`MODEL_PRICING_JSON` 中的 `inputCNYPerMillion` / `outputCNYPerMillion` 是每百万 token 的人民币价格。仓库中的 `1`、`2` 等数字仅演示 JSON 结构，**不是任何厂商的当前报价**；真实价格、倍率和记账口径必须由运营方根据与上游的实际合同/账单、税费、汇率及运营策略配置并定期复核。`PRICE_MULTIPLIER` 默认 `1.25`，允许 `0.1–10`；`CREDITS_PER_CNY` 默认 `100`，允许 `1–100000`。

**App 中可能显示的 `dev5000`、`stable100` 等只是当前本地展示/开发标识，不代表这些积分已经发放到云端账户。** 云端余额只以 `/v1/credits/balance`、登录返回的用户积分及 KV 账本为准；如需云端额度，必须由管理员发放或显式配置注册赠送，不能通过修改 App 本地显示推断到账。

启用真实分模型计费需要同时满足：

1. `RELAY_MODE=closed`。`trial` 始终免费，配置价格也不会登录、预扣或扣费；`open` 是管理员通道，不走用户余额。
2. 按真实上游价格设置 `MODEL_PRICING_JSON`。本地 `.dev.vars` 示例：

```dotenv
PRICE_MULTIPLIER=1.25
CREDITS_PER_CNY=100
MODEL_PRICING_JSON='{"deepseek-flash":{"inputCNYPerMillion":1,"outputCNYPerMillion":2}}'
```

在 `wrangler.jsonc` 的 `vars` 中，它必须是转义后的 JSON 字符串，例如 `"{\"deepseek-flash\":{\"inputCNYPerMillion\":1,\"outputCNYPerMillion\":2}}"`。该变量不是 secret，不要把上游密钥放进价格 JSON。

3. 按需设置 `CREDITS_PER_1K_TOKENS`（未配置模型的回退单价）、`RELAY_RESERVE_CREDITS` 和 `SIGNUP_CREDITS`，再由运营方检查并部署。只修改仓库配置不会影响已部署 Worker，也不会给任何既有账户补发积分。

### 中继计费、回退与幂等

对价格表内且 `prompt_tokens`、`completion_tokens` 均为有效非负安全整数的模型：

```text
原始积分 = (输入 tokens / 1,000,000 × 输入单价
           + 输出 tokens / 1,000,000 × 输出单价)
           × PRICE_MULTIPLIER × CREDITS_PER_CNY
实际积分 = ceil(原始积分)；若成本 > 0，最低 1 积分；显式单价均为 0 时为 0
```

- 最多配置 32 个模型；模型名须为 1–160 个字符、首尾无空白且不含控制字符。每项必须且只能包含有限非负数字 `inputCNYPerMillion`、`outputCNYPerMillion`。非法 JSON、数组、缺字段、额外字段、负数、`NaN`/无穷大、超过 32 项，以及非法倍率/换算率都会使 `loadConfig` 抛错并 **fail closed**：请求返回配置错误（当前通用为 `500 internal_error`），不会静默按 0 元处理。`PRICE_MULTIPLIER` 和 `CREDITS_PER_CNY` 越界同样拒绝加载。
- **未配置价格的模型不免费**：有有效 `total_tokens` 时沿用旧规则 `max(1, ceil(total_tokens/1000) × CREDITS_PER_1K_TOKENS)`，`total=0` 为 0；此时 `pricingSource=legacy-total`、`estimated=false`。
- 已定价模型若缺少输入/输出分项但有合法 `total_tokens`，也回退上述旧 total 单价，并标记 `estimated=true`、`pricingSource=legacy-total`，不会把缺失的输出当成 0。若既无完整分项又无合法 total，或完全无有效 usage，则按预扣积分预估，`pricingSource=reserve-estimate`、`estimated=true`。流式响应未携带 usage 时同样按预扣预估；携带 usage 时在流结束后结算。
- 请求前预扣 `min(RELAY_RESERVE_CREDITS, 当前余额)`；上游拒绝、不可用或响应无法读取时退回。结算后 request charge 始终保存模型、价格版本、输入/输出/total tokens、实际积分、倍率、`CREDITS_PER_CNY`、单价、来源和 `estimated` 标记；`pricingVersion` 是价格表、倍率、换算率及旧单价的稳定配置指纹。每次成功结算都会写一条 `relay_settlement` 审计流水及其 `billing` 字段，`reason` 明确区分分项、total 回退和预扣预估；实际费用恰好等于预扣时该流水 `amount=0`，只用于审计，不会再次改变余额。
- 请求 id 可通过 `Idempotency-Key`、`X-Request-Id` 或 JSON `requestId` 提供；长度 1–128，允许 `[A-Za-z0-9._:-]`。同一用户同一 id 绑定实际转发请求指纹，重复处理中/已完成请求返回 `409`，不会再次扣费。失败并退款后允许使用同一 id 重试；成功记录保持幂等，不会重复结算或退款。
- 客户端只收到上游状态允许的聊天响应；不会转发上游错误正文、响应头或 `UPSTREAM_API_KEY`。

### 更新安全边界

Worker 只存储和分发清单，不验证也不重建签名；`sha256`、`signature` 等字段原样保留。App 必须继续验证 Ed25519 签名、SHA-256、大小和版本，不能因来自此 Worker 而跳过验证。
