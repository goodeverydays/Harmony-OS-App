# Harmony-OS-App

简易商城的客户端和服务端在同一仓库中分目录维护。

- [app/](app/) 是 HarmonyOS NEXT 客户端。请在 DevEco Studio 中打开 `app/`，选择 `entry` 模块运行。详见[客户端运行说明](app/README.md)。
- [server/](server/) 提供 Go/Gin 三角色认证、商品、购物车、地址、跨店结算、模拟支付、履约及管理员审核接口。在线客户端通过 HTTPS 连接 API，使用服务端数据。

## 独立 HTTPS 交付验收

在仓库根目录使用未占用的实例名及端口，前置工具和备份恢复步骤见[交付手册](delivery/README.md)。

```sh
delivery/mall proof init 18443
delivery/mall proof build
delivery/mall proof up
delivery/mall proof smoke
delivery/mall proof status
```

交付栈只开放本机 TLS 入口。合成测试邮箱和基础服务留在内部网络。运行结束可执行 `delivery/mall proof stop`。原生 HAP 与设备操作见[API 20 检查单](docs/native.md)。

## 开发模式

按[开发服务说明](server/README.md)在仓库根目录启动隔离开发栈后，使用 Node.js 24 运行在线客户端测试。

```bash
node --test app/tests/online.mjs
```

[阶段计划与验收记录](docs/plan.md) · [认证接口](docs/auth.yaml) · [订单与消息](docs/orders.md)
