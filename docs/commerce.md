# B 阶段接口与数据约束

本地 API 前缀为 `http://127.0.0.1:18080/api/v1`。先按[认证接口](auth.yaml)取得相应角色的令牌。受保护的请求携带 `Authorization: Bearer <token>`。写请求体使用 JSON，金额均为整数分。带数据成功返回 200，无内容成功返回 204。输入不合法返回 400，会话失效 401，角色不符 403，资源不存在或不属于当前用户 404，状态冲突 409，服务暂时不可用 503。

## 商品

| 方法和路径 | 行为 |
| --- | --- |
| GET /products | 公开在售列表，卖家必须处于正常状态 |
| GET /products/{id} | 公开单件详情 |
| GET /seller/products | 当前卖家自己的商品，含草稿和下架商品 |
| POST /seller/products | 创建草稿，返回 id |
| PUT /seller/products/{id} | 完整替换商品资料，返回 id |
| POST /seller/products/{id}/list | 将草稿或自主下架商品上架 |
| POST /seller/products/{id}/unlist | 主动下架已上架商品 |

两种列表都按 id 倒序，每页最多 50 件。可组合传入 `q`（名称或描述子串）、`category`（分类）和 `before`（上一页末项 id）。创建和编辑使用相同字段。

```json
{
  "name": "编织充电线",
  "category": "数码",
  "description": "Type-C 接口，线长 1 米",
  "price_cents": 1990,
  "stock": 30
}
```

名称和分类分别限制为 100 和 40 个字符，描述最多 2000 个字符。价格范围为 1 到 100000000 分，库存为 0 到 1000000。每个卖家名下商品名唯一。平台下架后状态为 `blocked`，禁止原记录编辑和重新上架，也不能按原名新建。不同名称的商品仍需要平台审核判断。

详情缓存使用 45–75 秒随机有效期，同商品同版本的并发详情回源合并。读取正缓存前，MySQL 校验商品版本、上架状态和卖家状态。仅对数据库查无记录的编号设置 3 秒空缓存。商品写入提交后失效缓存。列表和详情共用 8 个并发读取名额，超限返回 503。Redis 读取超时后仍通过 MySQL 校验。购物车读取实时价格及库存。

## 买家

| 方法和路径 | 行为 |
| --- | --- |
| GET /buyer/cart | 按卖家和商品编号排序，返回 cart_version、items、selected_count、total_cents 和 can_checkout |
| PUT /buyer/cart/{productId} | quantity 为 1–999 的目标数量，selected 为布尔值。至少传一项。首次加入须传数量，默认选中 |
| DELETE /buyer/cart/{productId} | 移除本人的单项 |
| POST /buyer/cart/batch | action 可为 select_all、clear_selection 或 delete_selected |
| GET /buyer/addresses | 默认地址优先，其余按 id 倒序 |
| POST /buyer/addresses | 新增并返回 id |
| PUT /buyer/addresses/{id} | 完整替换本人的一条地址 |
| DELETE /buyer/addresses/{id} | 删除本人的地址，默认项删除后补选最早保留的地址 |

全选只勾选在售、卖家正常且库存充足的商品。件数包含已勾选的不可用项，金额仅汇总已勾选且可购买的商品。空选或含不可用项时 can_checkout 为 false。批量删除仅作用于执行时该买家已勾选的商品。购物车不预占库存。

地址字段为 `recipient`、`phone`、`detail`、`is_default`。收件人和地址分别最多 40、200 个字符，电话为以 1 开头的 11 位数字。每个非空地址簿保留一个默认项。

## 管理员

| 方法和路径 | 行为 |
| --- | --- |
| GET /admin/accounts/{role}/{id} | 仅买家或卖家的编号、角色、掩码邮箱和状态 |
| GET /admin/products/{id} | 仅商品编号、卖家编号、价格、库存和状态 |
| GET /admin/audit?target=seller&id=1 | 指定 buyer、seller 或 product 和目标编号，最近 50 条记录 |
| POST /admin/accounts/{role}/{id}/ban | 封禁 buyer 或 seller |
| POST /admin/accounts/{role}/{id}/unban | 解封，旧会话持续失效 |
| POST /admin/products/{id}/takedown | 平台下架 |

写操作必须传入 `reason`，1–200 字符，请使用不含联系方式的审核事由。查询和写操作记录操作者、动作、目标、原因和时间。重复封禁、解封和平台下架只追加无状态变化的审计记录。管理查询按目标精确读取，订单摘要见[订单接口](orders.md)。

## C 阶段接续

两个身份库分别拥有 outbox。封禁发生时，同一 MySQL 实例上的事务更新账号状态、撤销会话、写入 account.banned 事件和管理审计。事件标识取身份库名和 outbox.id 的组合。消费者需要按身份、事件和子单去重，处理封禁时刻的受影响交易，保留已完成历史。解封不会清空未处理事件。C 阶段 Worker 在路由确认后设置 published_at，消费进度由 commerce.deliveries 保存。
