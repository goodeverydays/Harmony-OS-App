# 简易商城 · HarmonyOS 客户端与 Go 后端

这个仓库包含一个可独立验收的商城示例：鸿蒙客户端通过 HTTPS 调用 Go API，支持买家选购、卖家上架与履约、管理员审核。结算和支付面向教学与验收，**不会真实扣款**。

## 从哪里读

| 目录 | 内容 |
| --- | --- |
| [app/](app/) | HarmonyOS NEXT 客户端（ArkTS / ArkUI）。用 DevEco Studio 打开本目录，不要打开仓库根目录作为鸿蒙工程。见[客户端说明](app/README.md)和[中文代码阅读指南](app/客户端代码阅读指南.md)。 |
| [server/](server/) | Go / Gin API 与 Worker。MySQL 保存业务数据；Redis 用于会话、验证码和缓存等；RabbitMQ 用于异步处理与恢复。见[服务端说明](server/README.md)。 |
| [delivery/](delivery/) | 独立 Docker Compose 交付、回环 TLS、备份与恢复。见[交付手册](delivery/README.md)。 |
| [docs/](docs/) | [认证接口](docs/auth.yaml)、[商品与治理](docs/commerce.md)、[订单与消息](docs/orders.md)、[导购设计](docs/shopping-guide.md)及[阶段记录](docs/plan.md)。 |

## 本地快速开始

**准备：** 服务端用 Linux 或支持 Linux 容器的开发机、Bash、Go 1.26、Docker 与 Compose v2.24.4 或以上、Python 3、OpenSSL、curl、gzip、sha256sum。构建机与容器目标架构要相同。客户端用能构建 API 20 或更高版本的 DevEco Studio 及鸿蒙 SDK。运行 JavaScript 回归需要 Node.js 24。

**隔离起步：** 以下命令在仓库根目录执行。把示例实例名和端口换成自己机器上未使用的值，不在现网机器复用已有实例、卷或密钥。默认只发布回环 HTTPS，不开放数据库、Redis、RabbitMQ 或邮箱管理页。

```sh
delivery/mall localqa init 18443
delivery/mall localqa build
delivery/mall localqa up
delivery/mall localqa status
curl --noproxy '*' --cacert .secrets/mall-e-localqa/tls/cert.pem -i https://127.0.0.1:18443/readyz
```

`/readyz` 返回 204 才表示依赖已就绪；只查看页面可使用 DevEco **Previewer**，不必启动服务或登录。模拟器的 `127.0.0.1` 指向模拟器自己，联调需要使用[测试设备可达且证书验证通过的 HTTPS 入口](docs/native.md)，在独立构建副本里配置 `BACKEND_ORIGIN` 和信任材料，不要关闭证书校验。默认源码的客户端地址仍是已配置的公网演示入口。

仅在隔离栈中，可按[交付手册](delivery/README.md)运行 `delivery/mall localqa smoke`；它会创建合成账号、订单和模拟交易，邮件进入内部测试邮箱。结束用 `delivery/mall localqa stop`，保留数据卷。独立 HTTP 开发栈与集成测试另见[服务端说明](server/README.md)。不要把 `.env`、`.secrets/`、密钥、签名材料、真实数据或生成的安装包提交到 Git。

## 导购与管理员的边界

- **规则与 AI 分开。** 「按条件筛选（非AI）」不调用模型，旧后端也可用。「AI 推荐」是一项显式请求，并不保证成功。客户端根据选品来源和结果状态区分推荐、无匹配、依据不足、不可用及旧版语义；只有 `ranking_source=ai` 且结果相符才显示 AI 推荐，旧 `mode=semantic` 不能单独证明出自 AI。降级时不会自动展示规则商品或代用户重发。
- **Qdrant 不是推荐决策者。** 默认不启用外部模型或真实 SMTP。可选的新导购链中，Qdrant 仅在启用相应配置时召回候选，Chat Completions 兼容识别模型从候选中选商品，Go 服务再复核商品、库存和价格。旧向量链与新识别链各有配置，不绑定特定模型或供应商。不要输入姓名、联系方式等个人资料。
- **管理员仅受限注册。** 公网允许已有管理员登录、按权限使用接口，但不开放管理员注册和验证码。公网客户端的「管理员邀请码注册」只提示去哪里取得受限入口，不上传邀请码。只有明确配置的受限 HTTPS 构建才显示表单，后端仍校验邮箱验证码和一次性邀请码。设置方法见[客户端说明](app/README.md#管理员邀请码注册仅受限构建)，不需要把管理员注册路由开放到公网。

确需试用可选集成时，只在授权测试环境参考 [`.env.example`](.env.example)、[导购配置](docs/shopping-guide.md#私有配置)和[Qdrant 召回说明](docs/guide-qdrant-ai.md)，不要覆盖已有私有配置。以下是示例文件中的**键名**，没有需要复制的实际凭据：

| 集成 | 相关键名 |
| --- | --- |
| 旧向量排序 / 嵌入 | `GUIDE_AI_ENABLED`、`GUIDE_API_BASE`、`GUIDE_API_KEY`、`GUIDE_EMBEDDING_MODEL`、`GUIDE_EMBEDDING_DIMENSIONS` |
| 新 AI 识别 | `GUIDE_IDENTIFY_ENABLED`、`GUIDE_IDENTIFY_API_BASE`、`GUIDE_IDENTIFY_API_KEY`、`GUIDE_IDENTIFY_MODEL` |
| 向量库或可选召回 | `GUIDE_QDRANT_URL`、`GUIDE_QDRANT_API_KEY`、`GUIDE_QDRANT_COLLECTION`、`GUIDE_IDENTIFY_QDRANT_ENABLED`、`GUIDE_IDENTIFY_QDRANT_COLLECTION` |
| 邮件（默认仅测试） | `SMTP_TEST_ONLY`、`SMTP_ADDR`、`SMTP_FROM`、`SMTP_TLS_MODE`、`SMTP_USERNAME`、`SMTP_PASSWORD` |

## 版本与验收范围

这个合并版采用经过验证的源码组合：客户端 `5e17e87` 的完整 `app/`；后端和交付文件取 `e51631a`。客户端沿用自己的请求管理与美化界面，没有整套引入后端分支的客户端限频重构。**GitHub 更新不是部署。** 本轮没有替换云服务；此前确认的公网 Go 后端仍是旧版 `2426b31ac28d`，不能把新版 AI 选品当成公网已开通。

本地验证命令：

```sh
(cd server && go test -count=1 ./... && go vet ./...)
node --test app/tests/guide-state.test.mjs app/tests/admin-enrollment.test.mjs app/tests/store.test.mjs
```

Go 测试含导购状态、边界与适配逻辑；Node 验证客户端请求处理、导购提示、管理员入口及旧 SQLite 示例。另用 DevEco 验证 ArkTS 编译和未签名 HAP 打包。Windows 检出时，仓库的 Git 规则也会保持 ArkTS 源文件使用 LF，避免前述 Node 夹具因换行格式失败。此前模拟器导购验收使用本机隔离模拟服务，不等于真机或公网完整流程验证。

2026-12-21 另用同一源码组合做了真实模型联调：ArkTS 请求代码通过测试适配器运行（不含图形界面），Go 导购接入项目的 Qwen3-Embedding-0.6B、隔离的临时 Qdrant 和临时配置的 Qwen2.5-7B 选品模型，SQL、Redis 和登录使用合成夹具。两例全部通过：搜「书包」返回帆布双肩包；搜「操作手册」返回设备操作手册，没有推荐毛巾。这只是 2 个用例，不代表整体准确率，也未切换公网。真实邮件、生产负载和跨设备完整流程不在本轮验收范围内。请不要用正式用户数据跑验收。
