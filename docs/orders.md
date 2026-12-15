# 跨店结算与履约

所有路径相对于 /api/v1，使用对应角色的 Bearer 令牌。币值均为整数分。仅模拟付款，系统不接收银行卡信息，不发生资金划转。

## 同步路径

1. 买家 GET /buyer/cart 后，POST /buyer/orders。Idempotency-Key 请求头使用 1 至 96 位字母、数字、点、下划线、冒号或连字符，每次新意图生成独立随机值。网络中断后用相同键重发原请求。

```json
{"address_id":1,"items":[{"product_id":2,"quantity":1,"price_cents":1250}]}
```

2. 服务端校验当前勾选集合完全一致，最多 50 种商品。按商品 ID 升序锁定，核对价格、库存、上架和账号状态。服务端计价、地址和商品快照、分店拆单、扣库存、移出已选购物车与幂等结果同事务提交。成功返回 order_id。相同买家同键同内容忽略数组顺序，返回同一订单。已提交后改内容返回 409。失败回滚不占用同步键。更新购物车或价格后需重新确认。Redis 每买家 5 秒 20 次，超限 429，短时间重试稍作延迟。Redis 异常时仍由 InnoDB 负责互斥、判重与库存。
3. 买家 POST /buyer/orders/{id}/pay 整单模拟支付，或 /cancel 取消未支付主单。成功返回 204。重复已成功的支付只确认原支付记录。待付有效期 15 分钟，到期即拒付，API 进程循环回收过期预留。取消和释放只执行一次。库存编辑以可售量为准，并为可能退回的预留保留容量。
4. 卖家 POST /seller/orders/{子单ID}/ship，提交 `{"tracking":"示例物流编号"}`。买家 POST /buyer/orders/{主单ID}/seller-orders/{子单ID}/receive 确认。所有变更先锁主单，支付核对全部店铺，发收货只核对相关店铺。封禁事件编号变化后，解封也不能继续旧单支付或履约。

## 查询

- GET /buyer/orders 和 /seller/orders 各返回最近 30 条，可传 before 为上一页最后的 id。买家查主单，卖家查本店子单。在路径后加 /{id} 读取详情。每个子单的 timeline 只使用真实时间。卖家仅在待发货和运输中可查收货地址。
- GET /admin/orders/{主单ID} 固定返回主子单编号、买卖方编号、金额、状态及主单创建时间，同时写入查询审计。没有地址、联系方式、物流号或改写入口。
- 主单状态 pending、processing、completed、cancelled、partial_invalid、invalid。子单状态 pending、paid、shipped、completed、cancelled、invalid。部分失效时仍可履约未受影响的子单。

## 隔离验收

按服务端说明重新迁移并构建，启动本地开发栈，在 server 目录运行 `python3 -B tests/orders.py`。测试注册合成账号，写入专用测试卷，调早一条本轮合成订单的到期时间，不使用生产库。
