# 开发、发布与架构

给要编译、修改或发布 Appidge 的人看。产品介绍见 [README](../README.zh-CN.md)。

## 本地开发

开发命令**不需要任何云凭证**：

- **API 默认 mock**：`pnpm dev:api` 默认 `MOCK_MODE=true`，不触真实 Creem。
- **秘密最小化**：Web/API 开发不读 Apple 签名 `.env`，原生构建不读 Cloudflare/Creem secret。
- **普通 Debug build 不需要签名配置**。

前置：Node ≥ 22、pnpm ≥ 10（`packageManager` 锁定 `pnpm@10.13.1`）、Xcode 27（CI 和出包用 27.3；Xcode 26.6 编译出的 `AppFeature` 测试会崩溃，不要用）、XcodeGen。

### Web / API（pnpm + Turborepo）

```bash
pnpm install --frozen-lockfile   # Web/API workspace
pnpm dev:web                     # Astro 官网 dev server
pnpm dev:api                     # wrangler dev（默认 MOCK_MODE=true）
pnpm check                       # lint + typecheck + test + build（web/api）
```

### macOS App / Network Extension

```bash
pnpm check:swift                 # 五个 Swift package tests
scripts/test-ui.sh               # 界面测试：不显示窗口、不签名、不启动扩展
scripts/forward-bench/run.sh     # 转发压测：吞吐、延迟、CPU（约 1 分钟）
scripts/traffic-bench/run.sh     # App 压测：连接事件的 CPU 和内存（约 40 秒）
xcodebuild -project appidge.xcodeproj -scheme App -configuration Debug build
```

> **提示**：macOS 工程由 XcodeGen 生成。改了 `project.yml` 或增删源文件后跑 `xcodegen generate` 并提交 `project.pbxproj`。做签名/公证构建才需要根 `.env`（模板 `.env.example`）+ `./scripts/gen-signing-xcconfig.sh`。

### 自行编译使用

许可证允许你出于**个人、非商业**目的编译、修改并自用本仓库代码。

- **没有付费的 Apple 开发者账号**：能编译、能打开界面，不能接管流量。macOS 只加载带 Network Extension 权限签名的系统扩展，免费账号申请不到这个权限。不签名的编译命令见 [`scripts/package-unsigned.sh`](../scripts/package-unsigned.sh)。
- **有付费账号**：把应用 ID、扩展 ID 和应用组换成自己的，申请对应的描述文件，再按 [`docs/public-distribution-signing.md`](./public-distribution-signing.md) 与 `.env.example` 配置签名。应用组 `group.com.appidge` 和以它开头的服务名直接写在源码里，用 `git grep group.com.appidge` 找出来一起改。
- 关闭 SIP 并执行 `systemextensionsctl developer on` 只适合专门的开发机，本项目没有验证过，也会降低系统安全性。
- 不想折腾签名，或需要在工作/商业场景使用：请在 [appidge.com](https://appidge.com) 购买官方签名、公证并支持自动更新的版本。

> **质量闸门**：Swift 6 并发零 warning、SwiftLint strict、五包测试全绿、`pnpm check` 全绿；TDD 约定与完整闸门见 [`CLAUDE.md`](../CLAUDE.md)。

<details>
<summary><b>环境与发布（点击展开）</b></summary>

<br>

### 1. 双环境拓扑

双环境全部跑在 Cloudflare Free；矩阵单一真相源 `ops/environments/*.conf`，发布唯一入口 `ops/bin/appidge-ops`（详细 runbook：[`ops/README.md`](../ops/README.md)）。

| 组件 | Staging | Production |
|---|---|---|
| Web | staging.appidge.com | appidge.com / www |
| API | api-staging.appidge.com（Creem test） | api.appidge.com（Creem live） |
| Updates | updates-staging.appidge.com | updates.appidge.com |
| D1 | appidge-licensing-staging | appidge-licensing-production |

### 2. 发布命令

```bash
ops/bin/appidge-ops preflight staging          # 本地校验（--remote 加只读远端检查）
ops/bin/appidge-ops plan production            # 打印发布计划，不改任何东西
ops/bin/appidge-ops release staging --apply --build-number <N>   # staging 一键发布（fail-fast）
```

### 3. 发布纪律

- **production 三重保护**：每个远端写命令须同时带 `--apply` + `--confirm-production` + 环境变量 `APPIDGE_PRODUCTION_APPROVED=YES`，缺一 fail-closed；解锁前提清单见 [`docs/prod-launch-checklist.md`](./prod-launch-checklist.md)。
- **build 号**是 staging/production 共用的全局单调序列，`build-macos` 会拉两个 feed 校验；首发 feed 不存在时用一次性开关 `APPIDGE_ALLOW_MISSING_FEED=YES` 放行。
- **系统扩展版本与 app build 解耦**：没改 `Extension/`、`EngineKit`、`IPCContract` 就不 bump；改了必须在 `project.yml` bump `APPIDGE_EXT_BUILD_NUMBER` 并跑 `scripts/check-extension-version.sh --update`，出包闸门对两个方向硬失败。
- **回滚**：Worker 用 `wrangler rollback`/Dashboard 恢复上一 deployment；D1 只前滚（补偿 migration）；macOS 错误包只能发更高 build 修复，不能降号。
- macOS staging/production 共用 Bundle ID 与签名身份，两个包**不能并存**，staging 包只装内部测试机。

</details>

<details>
<summary><b>环境变量与秘密边界（点击展开）</b></summary>

<br>

### 1. 环境变量

| 位置 | 变量 | 性质 |
|---|---|---|
| `apps/web/.env` | `PUBLIC_SITE_URL` / `PUBLIC_POLAR_CHECKOUT_URL`（历史名，值为 **Creem** 支付链接） / `PUBLIC_API_BASE_URL` / `PUBLIC_DOWNLOAD_URL` | 构建期公开，进静态产物；缺失即 build 失败 |
| `apps/api/.dev.vars`（本地，模板 `.dev.vars.example`） | `MOCK_MODE`、`CREEM_API_KEY`、`CREEM_API_BASE`、`CREEM_PRODUCT_ID`、`CREEM_WEBHOOK_SECRET`、`LICENSE_HMAC_PEPPER` | 本地 secret，git-ignored |
| Cloudflare（线上） | 同上三个 secret 用 `wrangler secret put <NAME> --env <env>` 注入；`MOCK_MODE`/`CREEM_API_BASE`/`CREEM_PRODUCT_ID` 是 `wrangler.toml [env.*.vars]` 公开值 | secret 只存 Worker binding |
| 根 `.env`（模板 `.env.example`） | `TEAM_ID`、`DEVELOPER_ID_APPLICATION`、`PROFILE_APP/EXT`、公证凭证（Apple ID + app 专用密码，或 ASC API key 三件套） | 签名/公证专用，git-ignored，只在 release Mac |
| `ops/environments/*.conf` | 域名、D1 名、公开 checkout 链接等 | 全部公开值，可提交，无 secret |

### 2. 秘密与安全边界

Creem API key、webhook secret、Cloudflare token、Apple/Sparkle 私钥一律不进源码/日志/git：Worker 用 secret binding（本地 `.dev.vars` git-ignored），macOS 签名走 `.env` + `scripts/gen-signing-xcconfig.sh`，客户端只调用 `api.appidge.com`，绝不直连持密上游。

</details>

## 架构

* **Swift 单仓多包**：`Packages/` 下 Core（纯函数 reducer + `@MainActor` Store，单向数据流）、IPCContract（App ↔ Extension 唯一 DTO 契约）、EngineKit（规则匹配、SOCKS5/HTTP CONNECT 客户端、本机代理识别、各类旁路排除）、AppFeature（Effect/持久化/授权客户端）、ArchitectureTests（依赖方向守门）。
* **License facade**：`apps/api` 是 Cloudflare Worker，只暴露 `/healthz` 与 `/v1/licenses/{activate,validate,deactivate}`、`/v1/webhooks/creem`；Creem webhook 用 `creem-signature` HMAC-SHA256 验签 + 事件 ID 幂等登记进 D1；吊销主路是每日 validate，本地 revoked 优先于上游 active。客户端离线宽限默认 7 天，Worker/Creem 临时不可用只进 grace、不误锁。
* **更新链路**：Sparkle 2（只链接进 App target，Extension 不链接），`archive-and-notarize.sh` → `make-dmg.sh` → `generate_appcast` → 发布到 `updates.appidge.com`；系统扩展版本单独钉版，避免每次升级都触发扩展替换竞态。

<details>
<summary><b>仓库布局（点击展开）</b></summary>

<br>

```text
App/ Extension/ Packages/     macOS App、Network Extension、Swift packages（Core/IPCContract/EngineKit/AppFeature/ArchitectureTests）
appidge.xcodeproj project.yml XcodeGen 工程（改 project.yml 后 xcodegen generate）
apps/web                      Astro 静态官网（中/英）
apps/api                      Cloudflare Worker license facade + Creem webhook + D1
contracts/                    licensing.openapi.yaml（App ↔ Worker 唯一契约）+ 脱敏 fixtures
infra/cloudflare              D1 migrations 与部署说明
ops/                          环境矩阵（ops/environments/*.conf）与发布入口（ops/bin/appidge-ops），runbook 见 ops/README.md
scripts/                      签名、公证、DMG、扩展版本闸门
skills/                       可分发的开发经验 skill 快照（NE、macOS 发布、Creem、Cloudflare 免费层）
docs/                         设计与运营文档（见下）
```

</details>

## 关键文档

| 文档 | 说明 |
| --- | --- |
| [`CLAUDE.md`](../CLAUDE.md) | 仓库总控：架构边界、并行协作协议、验收标准 |
| [`docs/creem-integration.md`](./creem-integration.md) | **现行** Creem license 集成基线（2026-07 test 模式全链路实测） |
| [`ops/README.md`](../ops/README.md) | staging/production 双环境部署与发布 runbook |
| [`docs/prod-launch-checklist.md`](./prod-launch-checklist.md) | production 上线单一操作清单与剩余人工闸门 |
| [`docs/commercialization-status.md`](./commercialization-status.md) | 商业化阶段历史证据存档（勾选为当时状态） |
| [`docs/polar-integration.md`](./polar-integration.md) | ⚠️ 已废弃（Polar 方案，仅历史参考） |
| [`docs/experience-playbook.md`](./experience-playbook.md) | 开发经验手册：macOS 出包、NE 转发坑、Creem、Cloudflare 免费层（可迁移） |

## 路线图

- [ ] **staging 全链路 smoke**：买单 → activate → validate → 退款 + disable → validate=revoked，通过后做 production 发布审批（`docs/prod-launch-checklist.md` §10）。
- [ ] **release Mac 真机验证**：`build-macos` 签名/公证凭证 + 系统扩展升级 smoke。
- [ ] **live webhook 端到端验证**：向 `api.appidge.com/v1/webhooks/creem` 重投一条事件确认落库。
- [ ] **支付链接变量改名**：`PUBLIC_POLAR_CHECKOUT_URL` 统一改为 `PUBLIC_CHECKOUT_URL`，整条链路（`apps/web` 构建 + `check-site`）一起改（`docs/creem-integration.md` §8）。

