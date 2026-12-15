/**
 * 商城里页面、业务层和静态目录交换数据时，使用这里声明的公共类型。
 * 学习时先区分“商品当前价格 Product.price”和“订单成交单价 OrderItem.price”，
 * 再读 ProductData.ets 的示例和 Store.ets 的行转换函数，沿着同一个 id 找到对应页面。
 * interface 约定一个对象必须提供哪些字段。export 允许其他文件通过命名导入复用这些约定。
 * number、string、boolean 分别代表数值、文本和布尔值，字段名后的问号表示允许省略这个字段。
 */
/** 登录后的账号摘要。Store.login 取得这两个字段，components/UserPanel 用 username 显示当前账号。 */
export interface User {
  // 用户表主键，购物车、地址和订单通过 user_id 区分归属。
  id: number;
  // 注册时保存的用户名，用作登录名和评价署名。
  username: string;
}
// ProductData 中的 stock 是初始库存；Store 返回给页面的 stock 是扣除订单占用后的剩余库存。
// delisted 仅用于展示已下架商品的旧收藏、购物车记录，编辑商品目录时无需填写。
/** 商品目录和商品展示页共用的结构。ProductData 提供原始资料，Store.products 和 product 返回附有可售库存的对象。 */
export interface Product {
  // 稳定商品编号，用于连接静态目录、购物记录与详情路由。
  id: number;
  // 商品列表和详情显示的名称，订单成交时会另外保存当时的名称。
  name: string;
  // 分类标签，ProductList 选择分类后用它筛选列表。
  category: string;
  // 详情说明，也是关键词搜索的匹配内容。
  description: string;
  // 当前目录单价，整数分。单件 1690 分在页面显示为 ¥16.90。
  price: number;
  // 在目录里代表初始供给量，在页面查询结果里代表当前可售量。
  stock: number;
  // 带问号的可选字段。旧记录指向已下架商品时为 true，详情按钮据此禁用。
  delisted?: boolean;
}
/** 购物车展示用的一行数据。Store.ets 中的 cartFor 函数将用户选购记录与商品资料合并，CartPanel 和 CheckoutPage 读取这些字段。 */
export interface CartItem {
  // 商品编号，与当前账号一起确定购物车中的唯一一行。
  productId: number;
  // 来自当前商品目录的名称，失效商品显示带编号的占位名。
  name: string;
  // 当前单价，整数分。结算需要用它乘以数量。
  price: number;
  // 可售数量，用于限制加购与结算。
  stock: number;
  // 用户想购买的件数，购物车保存的是正整数。
  quantity: number;
  // 是否参与本次结算，从数据库的 0 或 1 转为布尔值。
  selected: boolean;
  // 可选的下架标记，帮助页面区分库存为零与商品已移除这两种情况。
  delisted?: boolean;
}
/** 地址表单与结算页共用的收货信息。保存时由 Store.saveAddress 决定执行新增还是编辑。 */
export interface Address {
  // 持久化主键。新建表单暂用 0，保存时由数据库分配编号。
  id: number;
  // 收件人姓名，提交时会去除首尾空白。
  recipient: string;
  // 联系电话按字符串保存，避免把电话号码当作数值计算。
  phone: string;
  // 具体送达位置，结算时复制进订单。
  detail: string;
  // 默认地址标记，用户可以有多条地址但至多一条默认。
  isDefault: boolean;
}
/** 订单主信息。Store.order 和 orders 将数据库列转为下列字段，订单详情与列表使用同一结构。 */
export interface OrderEvent {
  label: string;
  occurredAt: number;
}

export interface Order {
  // 内部订单主键，详情跳转和状态变更用它定位。
  id: number;
  // 展示给用户的唯一订单号。
  orderNo: string;
  // 本次所有明细成交金额之和，整数分。
  total: number;
  // 订单当前阶段，决定页面可以提供付款、取消或收货中的哪些动作。
  status: string;
  // 下单当时的收件人快照。
  recipient: string;
  // 下单当时的联系电话快照。
  phone: string;
  // 下单当时的详细地址文本，即使地址簿后来修改也保留。
  address: string;
  // 下单时间，用自 Unix 纪元起的毫秒数表示，可交给 Date 构造函数显示。
  createdAt: number;
}
/** 一条订单明细。OrderDetailPage 按行展示，可用本行 id 提交评价。 */
export interface OrderItem {
  // 明细本身的主键，评价表通过这个编号绑定一次购买。
  id: number;
  // 所购商品的目录编号，相同商品可以出现在不同订单明细中。
  productId: number;
  // 成交时保存的商品名，不受后来改名影响。
  name: string;
  // 成交时的单价，整数分。
  price: number;
  // 此订单买了几件该商品。
  quantity: number;
  // 查询时根据是否已有评价计算，供页面选择显示评价入口还是已评价状态。
  reviewed: boolean;
}
/** 面向读者的商品评价。Store.reviews 将评价、订单、明细及账号表联查后，ReviewsPage 按此结构显示。 */
export interface Review {
  // 评价主键，用它标识一条评价。
  id: number;
  // 通过订单所属账号查询出的作者名。
  username: string;
  // 从 1 到 5 的整数星级。
  rating: number;
  // 提交并去掉首尾空白后的评价内容。
  content: string;
  // 评价提交时的毫秒时间戳。
  createdAt: number;
}
/** 页面路由只传一个数字编号。ProductDetailPage 和 ReviewsPage 将其视为商品编号，OrderDetailPage 将其视为订单编号。 */
export interface IdParams {
  // 编号含义由目标页面约定。TypeScript 类型声明在运行时不会代替参数检查。
  id: number;
}
// 所有价格以整数分存储，显示时转换为元。
// cents 是金额分数，除以 100 转成元。toFixed(2) 返回保留两位小数的字符串，再加货币符号供 Text 显示。
export function money(cents: number): string { return '¥' + (cents / 100).toFixed(2); }
