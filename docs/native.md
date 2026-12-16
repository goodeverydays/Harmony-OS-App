# HarmonyOS 6.0.0 / API 20 待验清单

## 工具与构建

本仓库固定 `compileSdkVersion`、`compatibleSdkVersion` 和 `targetSdkVersion` 为 `6.0.0(20)`。华为[DevEco Studio 6.0.0 版本表](https://developer.huawei.com/consumer/en/doc/harmonyos-releases/deveco-studio-new-features-600/)列出 SDK 6.0.0 Release、Hvigor 6.20.2、ohpm 5.3.2 和 modelVersion 6.0.0。工具仅从[官方渠道](https://developer.huawei.com/consumer/en/doc/harmonyos-guides/ide-software-install)获取，按授权安装和接受许可。

1. 用 DevEco Studio 打开仓库的 `app/` 目录，检查 SDK Manager 中 API 20、项目同步和本机签名设置。选择 entry、default 和获授权的 API 20 或更高版本模拟器或测试设备。
2. 通过 IDE 构建 HAP，或在已配置官方 ohpm、hvigorw 和 hdc 路径的终端从仓库根目录执行以下命令。仓库未内置 hvigorw。Windows 使用工具安装目录中的对应命令文件。

```sh
cd app
ohpm install
hvigorw --mode module -p product=default -p module=entry@default -p buildMode=debug assembleHap --no-daemon
hdc list targets
```

3. 查看 `entry/build/default/outputs/default/` 实际产物、签名状态及构建日志。仅对本人已授权的目标运行。优先选择 IDE Run。如已生成匹配目标的签名 HAP，可在 app 目录执行 `hdc -t <目标标识> install entry/build/default/outputs/default/entry-default-signed.hap`，文件名以实际产物为准。切勿提交 local.properties、证书、签名配置或调试令牌。参见[华为构建模式说明](https://developer.huawei.com/consumer/cn/doc/HarmonyOS-Guides/ide-hvigor-compilation-options-customizing-guide/)。

## 联网与证书

- 设备 localhost 指向设备本身。交付栈的 18443 只绑定开发机回环地址，Cloud 不自动暴露开发服务。不要把 Cloud 内部地址或开发机自签证书直接用作真机生产地址。
- 在获授权的隔离测试网络中，用设备可解析的测试域名和系统信任的完整证书链。可在同一开发机另设受控反向代理，只转发 `/api/v1/` 到 `https://127.0.0.1:18443`。代理须信任该实例的测试证书并核验 IP SAN，保留身份和幂等请求头。不要公开 Mailpit、数据库、缓存或消息端口。不要关闭证书验证或增加明文例外。
- 设备浏览器先验证测试域名下 `/api/v1/products`，再在构建前设置 `app/entry/src/main/ets/online/BackendConfig.ets` 的 `BACKEND_ORIGIN`（HTTPS，不附路径）。公网功能分支已有可直接使用的 HTTPS 源地址与公开 CA；只有私有测试包需要 HDC 和 SSH 转发。检查 INTERNET 权限及失信证书报错路径。测试邮箱仅接受合成 .test 收件地址，由测试维护者通过隔离收件箱配合验收。正式域名、真实邮件与生产证书另行配置和验收。

## 必须现场记录

- [ ] 记录 Git SHA、DevEco 与 SDK 版本、构建返回值、产物 SHA-256 和签名状态。
- [ ] 记录模拟器或真机型号及系统版本，安装并冷启动 OnlinePage。检查安全区、软键盘、长列表滚动、返回和身份切换。
- [ ] 在设备上执行登录和角色 `me` 请求，确认会话过期后清空上一身份的页面。不要收集密码、验证码、邀请或令牌。
- [ ] 按[角色验收](../app/README.md)复测双店铺履约、选中项结算、排队后修改购物车、失效、评价和管理权限。核对失效提示没有承诺实际退款。
- [ ] 分别记录 HAP 构建、安装、ArkUI 操作和设备 HTTPS 结果。主机测试、代码检查或截图不能代替上述记录。
