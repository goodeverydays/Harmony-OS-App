# Harmony-OS-App

简易商城的客户端和服务端在同一仓库中分目录维护。

- [app/](app/) 是 HarmonyOS NEXT 客户端。请在 DevEco Studio 中打开 `app/`，选择 `entry` 模块运行。详见[客户端运行说明](app/README.md)。
- [server/](server/) 预留给 Go 后端，目前尚未开发。客户端使用设备本地数据库，可独立运行。

在仓库根目录使用 Node.js 24 运行客户端业务测试。

```bash
cd app
node --test tests/store.test.mjs
```
