# Harmony-OS-App

简易商城 · HarmonyOS NEXT，使用 ArkTS、ArkUI 和本地关系型数据库。

## 在 DevEco Studio 运行

1. 在 Windows 或 macOS 的 DevEco Studio 安装 HarmonyOS 6.0.0 SDK（API 20），准备相同或更高 API 的模拟器或设备。
2. 在 DevEco Studio 中打开本目录，等待工程同步。运行目标选择 `entry` 与 `default`。若 IDE 要求匹配 Hvigor 版本，使用该 IDE 的 HarmonyOS 6.0.0 Empty Ability 模板所配工具链。
3. 使用模拟器时选择对应设备并点 Run。使用真机时，在 **File → Project Structure → Signing Configs** 中配置本机调试签名，再点 Run。工程未附签名密钥。
4. 应用启动到 `LoginPage`。点击“创建账号”，用 3–20 字符用户名和 6–64 字符密码完成注册，再登录。账号、地址、订单及评价保存在设备本地。模拟支付、发货与收货均为本地订单状态变更。

[DevEco Studio 安装](https://developer.huawei.com/consumer/en/doc/HarmonyOS-Guides/ide-software-install/) · [HarmonyOS 6.0.0 SDK 配置](https://developer.huawei.com/consumer/en/doc/harmonyos-releases/overview-600/)

## 验收要点

| 场景 | 预期结果 |
| --- | --- |
| 注册后用错误密码登录，再使用正确密码 | 错误提示保留在登录页，正确密码进入商城 |
| 数码分类搜索 `Type-C`，再搜索 `zzzz` | 分别显示编织充电线和空结果 |
| 收藏鲜果杯，再从个人中心打开并取消收藏 | 收藏列表更新 |
| 加购 2 件鲜果杯和 1 件吐司，再增减数量及改勾选 | 总价依次可核对 ¥43.70、¥60.60、¥33.80 |
| 初次结算、添加及编辑地址、切换默认地址 | 无地址时阻止提交。保留一个默认地址，删除默认项后从剩余地址补选 |
| 提交订单并只结算勾选项 | 待付款订单保留成交及收货信息，未勾选商品仍在购物车 |
| 取消待付款订单，重新购买并模拟付款、收货 | 取消恢复库存。付款进入待收货，收货进入已完成 |
| 订单状态下拉筛选及打开详情 | 列表按所选状态更新，可查看订单明细 |
| 分别提交 5 星、3 星评价 | 每笔已完成购买只评价一次。最新优先与评分优先给出不同顺序 |
| 切换另一个账号 | 新账号购物车、地址和订单独立 |

## Cloud 验证

在 Linux Cloud 使用 Node.js 24 和内置 SQLite 直接执行恢复的 `ShopStore`、金额计算及评价排序。测试适配器提供 ArkData 的查询与事务接口以及 Node PBKDF2。运行命令如下。

```bash
node --test tests/store.test.mjs
```

### 订单进度

从订单列表打开详情，核对下单时的收货地址、商品和金额。模拟付款、确认收货和取消订单会写入实际时间。旧订单缺失的时间标注为未记录。取消仅限待付款订单，库存按有效订单汇总。

### 最近浏览和同类商品

“我的”按账号保存最近浏览的六件商品。再次打开详情会将商品移到首位。详情下方列出其他同类商品，价差小的排在前面，价差相同按商品编号升序展示。两处均可点入详情。
