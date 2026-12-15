# Harmony-OS-App

简易商城的客户端和服务端在同一仓库中分目录维护。

- [app/](app/) 是 HarmonyOS NEXT 客户端。请在 DevEco Studio 中打开 `app/`，选择 `entry` 模块运行。详见[客户端运行说明](app/README.md)。
- [server/](server/) 提供 Go/Gin 三角色认证、商品、购物车、地址、跨店结算、模拟支付、履约及管理员审核接口。客户端仍使用设备本地数据库，可独立运行。

在仓库根目录使用 Node.js 24 运行客户端业务测试。

```bash
cd app
node --test tests/store.test.mjs
```

[阶段计划与验收记录](docs/plan.md) · [认证接口](docs/auth.yaml) · [订单与消息](docs/orders.md)
