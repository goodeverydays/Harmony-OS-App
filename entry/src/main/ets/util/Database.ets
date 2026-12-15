/**
 * 本文件负责建立 SQLite 表结构，并迁移曾经将商品目录存入 products 表的旧数据库。
 * 登录页初始化 shop，Store.init 打开库、启用外键，再把同一个事务交给 prepareDatabase。
 * 先阅读 SCHEMA 中的 users、orders、order_items、reviews，顺着外键理解账号、订单和评价的关系。
 * 再读 prepareDatabase 的判断、改名、复制和清理步骤；可对照根目录的 schema.sql 查看建表语法。
 */
import { relationalStore } from '@kit.ArkData';

// SCHEMA 的类型 string[] 表示每个元素是一条完整 SQL。反引号包住多行 SQL，数组中的先后次序即执行次序。
// IF NOT EXISTS 让库第二次打开时保留已有表与记录。schema.sql 以独立 SQL 脚本列出相同的表结构。
export const SCHEMA: string[] = [
  // 账号表。INTEGER PRIMARY KEY AUTOINCREMENT 分配编号，用户名的唯一约束使用 SQLite 内置 NOCASE 排序规则。
  // salt 与 password_hash 用 BLOB 保存二进制数据，Store.register 和 login 在这里写入和读取认证资料。
  `CREATE TABLE IF NOT EXISTS users (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  username TEXT NOT NULL UNIQUE COLLATE NOCASE,
  salt BLOB NOT NULL, password_hash BLOB NOT NULL
)`,
  // 收藏关系。user_id 引用用户主键，product_id 来自代码目录。一对编号作为主键，同一用户只能收藏同一商品一次。
  `CREATE TABLE IF NOT EXISTS favorites (
  user_id INTEGER NOT NULL REFERENCES users(id),
  product_id INTEGER NOT NULL,
  PRIMARY KEY(user_id, product_id)
)`,
  // 自增序号确定访问顺序，同一毫秒打开多个详情也能稳定排序。
  `CREATE TABLE IF NOT EXISTS recent_views (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  user_id INTEGER NOT NULL REFERENCES users(id),
  product_id INTEGER NOT NULL,
  UNIQUE(user_id, product_id)
)`,
  // 购物车。联合主键同样是一人一商品一行，quantity 要大于零，selected 以 0 或 1 表示是否结算。
  // 插入新行时默认选中；数量减为零由 Store.setQuantity 删除整行。
  `CREATE TABLE IF NOT EXISTS cart (
  user_id INTEGER NOT NULL REFERENCES users(id),
  product_id INTEGER NOT NULL,
  quantity INTEGER NOT NULL CHECK(quantity > 0),
  selected INTEGER NOT NULL DEFAULT 1 CHECK(selected IN (0,1)),
  PRIMARY KEY(user_id, product_id)
)`,
  // 地址主键 id 标识一条地址。user_id 决定谁能管理它，recipient、phone、detail 供结算和订单快照使用。
  `CREATE TABLE IF NOT EXISTS addresses (
  id INTEGER PRIMARY KEY AUTOINCREMENT, user_id INTEGER NOT NULL REFERENCES users(id),
  recipient TEXT NOT NULL, phone TEXT NOT NULL, detail TEXT NOT NULL,
  is_default INTEGER NOT NULL DEFAULT 0 CHECK(is_default IN (0,1))
)`,
  // 这是带 WHERE 条件的唯一索引。只有标为默认的行参加唯一性检查，每个用户最多有一个默认地址。
  `CREATE UNIQUE INDEX IF NOT EXISTS idx_default_address ON addresses(user_id) WHERE is_default=1`,
  // 订单头保存一笔交易的公共信息。order_no 供用户识别，total 用整数分存储，created_at 用毫秒。
  // CHECK 列出允许的状态值；Store.transition 决定用户当前能执行哪种状态变更。
  `CREATE TABLE IF NOT EXISTS orders (
  id INTEGER PRIMARY KEY AUTOINCREMENT, user_id INTEGER NOT NULL REFERENCES users(id),
  order_no TEXT NOT NULL UNIQUE, total INTEGER NOT NULL CHECK(total > 0),
  status TEXT NOT NULL CHECK(status IN ('待付款','待收货','已完成','已取消')),
  recipient TEXT NOT NULL, phone TEXT NOT NULL, address TEXT NOT NULL, created_at INTEGER NOT NULL
)`,
  // 保留实际发生的状态变更，旧订单的下单时间仍从 orders 读取。
  `CREATE TABLE IF NOT EXISTS order_events (
  id INTEGER PRIMARY KEY AUTOINCREMENT, order_id INTEGER NOT NULL REFERENCES orders(id),
  status TEXT NOT NULL CHECK(status IN ('待收货','已完成','已取消')),
  occurred_at INTEGER NOT NULL,
  UNIQUE(order_id, status)
)`,
  // 按 (user_id, id) 建索引，适合个人订单列表先按账号筛选、再按最近订单读取。
  `CREATE INDEX IF NOT EXISTS idx_orders_user ON orders(user_id,id)`,
  // 订单明细保存当时的商品编号、名称、价格和数量。order_id 指向订单头，联合唯一约束避免同一订单重复该商品。
  `CREATE TABLE IF NOT EXISTS order_items (
  id INTEGER PRIMARY KEY AUTOINCREMENT, order_id INTEGER NOT NULL REFERENCES orders(id),
  product_id INTEGER NOT NULL, name TEXT NOT NULL,
  price INTEGER NOT NULL CHECK(price > 0), quantity INTEGER NOT NULL CHECK(quantity > 0),
  UNIQUE(order_id,product_id)
)`,
  // 评价关联具体的订单明细，order_item_id 唯一。评分范围由 CHECK 限制，正文与时间戳供商品评价页读取。
  `CREATE TABLE IF NOT EXISTS reviews (
  id INTEGER PRIMARY KEY AUTOINCREMENT, order_item_id INTEGER NOT NULL UNIQUE REFERENCES order_items(id),
  rating INTEGER NOT NULL CHECK(rating BETWEEN 1 AND 5), content TEXT NOT NULL, created_at INTEGER NOT NULL
)`
];

// 旧数据库将商品存入 products。升级时复用当前建表语句，搬回购物记录和订单快照。
// 按父表在前的顺序列出，复制时先恢复明细，再恢复引用明细的评价。
const REBUILD_TABLES: string[] = ['favorites', 'cart', 'order_items', 'reviews'];

// 异步入口，由 Store.init 通过 atomic 调用。参数 tx 是正在进行的事务，成功后返回 Promise<void>；提交和回滚由调用方管理。
export async function prepareDatabase(tx: relationalStore.Transaction): Promise<void> {
  // sqlite_master 是 SQLite 的结构目录。如果查询到旧 products 表，则需要把旧商品表引用迁出。
  const cursor = await tx.querySql("SELECT name FROM sqlite_master WHERE type='table' AND name='products'");
  let legacy: boolean;
  try {
    // 执行一次 goToNextRow 即可知道是否有记录。finally 保证无论结果如何都关闭游标。
    legacy = cursor.goToNextRow();
  } finally {
    cursor.close();
  }

  // 只有旧库进入这段。先把四张旧表改名，腾出原表名，同时保留数据作为稍后搬迁的来源。
  if (legacy) {
    for (const table of REBUILD_TABLES) {
      // 此处 SQL 必须拼接表名。允许的标识符只来自文件内的固定数组，未使用外部输入。
      await tx.execute('ALTER TABLE ' + table + ' RENAME TO ' + table + '_old');
    }
  }
  // 新库在循环中建立业务表及索引。已升级的库遇到 IF NOT EXISTS 后略过，然后直接返回。
  // 只有带旧 products 的库继续复制数据，这使反复初始化不会重复导入旧行。
  for (const sql of SCHEMA) { await tx.execute(sql); }
  if (!legacy) { return; }

  // 本版只取消商品编号的外键，四张表的列名与顺序相同，保留所有数据及原编号。
  for (const table of REBUILD_TABLES) {
    // INSERT INTO … SELECT * 逐行复制现有列，包括既有 id，以维持订单、明细、评价之间的关系。
    await tx.execute('INSERT INTO ' + table + ' SELECT * FROM ' + table + '_old');
  }
  // SQLite 重命名表时也更新自增序列。保留已删除记录用过的编号。
  // 复制后新表可能已有临时的自增序列行。存在旧序列时先删除对应的新序列，随后再把旧序列移回原名。
  await tx.execute("DELETE FROM sqlite_sequence WHERE name IN ('reviews','order_items') AND EXISTS (SELECT 1 FROM sqlite_sequence s WHERE s.name=sqlite_sequence.name || '_old')");
  // sqlite_sequence 记录已提交记录曾使用的最大编号。即使最高编号的记录被删除，也应保留原来的增长进度。
  await tx.execute("UPDATE sqlite_sequence SET name=replace(name,'_old','') WHERE name IN ('reviews_old','order_items_old')");

  // 从子表开始删除，整个升级过程开启外键检查，失败时由调用方回滚。
  // 复制时父表先行，清理时倒序操作。先处理引用者 reviews_old，再删除被引用的 order_items_old。
  for (let i = REBUILD_TABLES.length - 1; i >= 0; i--) {
    await tx.execute('DROP TABLE ' + REBUILD_TABLES[i] + '_old');
  }
  // 完成关系重建才删除旧商品表。此后商品资料由 ProductData.ets 提供，所有个人记录继续留在原库。
  await tx.execute('DROP TABLE products');
}
