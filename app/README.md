# 简易商城 · 在线版

HarmonyOS NEXT，ArkTS / ArkUI，SDK 6.0.0（API 20）。应用只注册 `pages/OnlinePage`。旧版商城页面、SQLite 示例和回归测试保留在源码中，在线入口不加载旧 Store，不导入旧密码、地址、购物车或模拟订单。

想从启动入口读到登录、导购或订单，可先看[客户端代码阅读指南](客户端代码阅读指南.md)。

## 公网模拟器验收（本功能分支）

用 DevEco Studio 打开 `app/`，选择 `entry/default` 和兼容的鸿蒙模拟器运行，或直接安装已交付的公网 HAP。应用默认访问 `https://47.115.223.178:19443`，不需要 SSH、手填地址或自行安装 CA。仓库仅包含试运行的公开 CA 证书，不包含私钥或凭据。可登录买家、卖家或已有的测试管理员账号，不用 SSH。公网「管理员邀请码注册」会显示如何取得受限入口，不采集邀请码或发送注册验证码；已有管理员仍从公网登录。公网导购仅规则模式。

下文为维护者的独立开发环境与验收说明。

## 准备开发服务

1. 在开发机按[服务端说明](../server/README.md)构建并启动 API 和 Worker。升级既有开发栈时保留原数据卷及密钥，执行迁移以建立收藏、浏览和评价表。只用合成测试数据。
2. Compose 的 HTTP API 默认仅监听开发机 `127.0.0.1:18080`。在授权的隔离测试网络中，准备一台设备可达、证书链受设备信任且域名与证书匹配的 HTTPS 反向代理。代理只转发 `/api/v1/` 到开发机 API，保留路径、Authorization、Idempotency-Key 和 JSON 请求体。不要开放测试邮箱、数据库或消息服务，不记录凭据和请求体。本地开发环境不用公网试运行配置。
3. 在设备侧先确认测试域名能解析并访问 `https://<测试域名>/api/v1/products`，预期返回 JSON 数组。设备或模拟器的 localhost 指向其自身。Cloud 容器的回环地址不能直接作为设备地址。登录和注册页不提供服务地址输入。如需本地回环验收，在独立构建里将 `entry/src/main/ets/online/BackendConfig.ets` 的 `BACKEND_ORIGIN` 设为相应受信的 HTTPS 源地址，并配套转发或代理。客户端自行追加 `/api/v1`。证书错误应修复域名或信任链，应用没有关闭校验或启用明文回退。
4. 在配套 DevEco Studio 中打开 `app/`，等待工程同步。选择 `entry` 和 `default`，准备 API 20 或更高版本的模拟器或获授权的测试机。真机调试签名只在本机配置。先构建 HAP 再运行，确认出现“登录商城”。`module.json5` 声明了 `ohos.permission.INTERNET`。

[华为工具链版本表](https://developer.huawei.com/consumer/en/doc/harmonyos-releases/deveco-studio-new-features-600/) · [DevEco Studio 安装](https://developer.huawei.com/consumer/en/doc/harmonyos-guides/ide-software-install) · [Network Kit HTTP 请求](https://developer.huawei.com/consumer/cn/doc/HarmonyOS-Guides/http-request/)

### 管理员邀请码注册（仅受限构建）

公网边缘不开放管理员验证码和注册路由。要在获授权的环境验证邀请登记，请创建独立构建副本，在 `BackendConfig.ets` 中将 `BACKEND_ORIGIN` 与 `BACKEND_ADMIN_SIGNUP_ORIGIN` 同时指向同一个受限、证书验证正常的 HTTPS 源地址；不要改 `PUBLIC_PILOT_ORIGIN`，不要将这些路由发布到公网。两项不一致、不是 HTTPS 或使用默认公网地址时，客户端保留提示，不会开放管理员登记表单。邀请码由维护者另行签发，正式登记仍由服务端校验邮箱验证码和一次性邀请码；不要将邀请码、证书私钥或账号信息打包进客户端。

## 按角色验收

- 登录时选定身份。注册用独立 `.test` 邮箱，验证码在开发机的 Mailpit 查看。买家和卖家不需要邀请，管理员还需维护者按服务端说明签发的单次邀请。登录成功后客户端再读对应角色的 `/me`，校验角色与状态。令牌仅在内存中保留。切换身份先退出，401 会清空会话和页面状态。
- 卖家分别创建两家店的测试商品，填写单价（元）和可售库存，保存草稿后上架。核对编辑与下架流程。平台下架商品没有重新发布按钮。
- 买家按名称、描述或分类搜索。打开商品后查看同类价差推荐、最近六件和收藏。新增地址、勾选跨店商品，在购物车核对数量及总价。批量删除需二次确认。同步结算或排队前都会显示确认页。遇到版本冲突须刷新后重新确认。
- 排队成功后记下凭证编号，在订单页查询。排队不保证库存。新会话可以重新输入本账号的编号。建单后单独模拟支付，未付可取消。卖家在各自的子单录入物流单号并发货，买家逐个确认收货。点订单中的商品名称进入详情，对已完成购买评价一次。
- 管理员可按编号或完整邮箱查询买家、卖家，结果显示完整邮箱；商品和订单仍按编号查询。邮箱精确匹配，不进入地址栏或审计原因。封禁、解封及平台下架需要原因和二次确认。按同一编号查看审计。检查失效子单、未受影响子单和已完成历史。模拟支付不会真实扣款，失效也不代表实际退款。

## 主机回归

导购状态可用 `node --test app/tests/guide-state.test.mjs` 离线验证，不访问商城、模型或测试数据库。

仅验证管理员入口及表单处理可运行 `node --test app/tests/admin-enrollment.test.mjs`。该测试模拟 HTTP，不连接商城或邮箱，不创建真实账号。

在仓库根目录启动隔离 Compose 后，使用 Node.js 24、Python 3、OpenSSL 和 Docker Compose v2 运行以下命令。避免并发运行其他会停启容器的验收脚本。

```sh
node --test app/tests/online.mjs
node --test app/tests/store.test.mjs
```

第一组用临时回环 HTTPS 代理和受测试进程信任的临时证书访问真实 Compose API。通过 Node 适配 Network Kit，读取本工程的请求代码和页面处理函数，使用 Mailpit 收取合成验证码及邀请码。测试删除声明式布局和装饰器后执行处理函数，未运行 ArkUI 渲染、鸿蒙网络栈、HAP 或设备。第二组仅验证保留的旧 SQLite 示例，与在线验收分开统计。

[商品与买家接口](../docs/commerce.md) · [订单与消息恢复](../docs/orders.md) · [阶段记录](../docs/plan.md)

## 原生构建与设备记录

[API 20 构建命令及剩余检查单](../docs/native.md) · [单机 TLS 入口与数据恢复](../delivery/README.md)
