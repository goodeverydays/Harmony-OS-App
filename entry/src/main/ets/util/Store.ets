/**
 * 商城业务数据入口。LoginPage 调用 shop.init 打开本地库，ProductList 用 shop.products 读取目录，
 * 商品详情调用 addCart，购物车修改数量与勾选状态，CheckoutPage 最终调用 createOrder 写入交易。
 * 学习时先对照 Models.ets 的接口与 ProductData.ets 的商品，再读 cartFor 和 createOrder。
 * 随后阅读 userWork、atomic 和 Database.ets，理解账号归属、并发与建表是如何配合的。
 *
 * 数据分工：ProductData 提供商品资料；数据库保存账号、地址和购物行为。
 * 页面显示的 Product/CartItem 是组装结果，数据库中没有对应的 products 表。
 * 所有读写发生在当前设备的应用沙箱内，本文件没有发送 HTTP 请求。
 *
 * 两个同名 run 的区别：PageTask.run 防止某个页面重复点击并显示错误；
 * 本类的私有 run 则为共享 shop 实例排队，成功返回业务结果，失败通知调用者。
 * 事务保证多条 SQL 一起提交或一起回滚，账号检查保证操作只影响所属用户。
 */
import { relationalStore } from '@kit.ArkData';
// common.UIAbilityContext 为当前应用提供打开沙箱数据库所需的上下文。
import { common } from '@kit.AbilityKit';
// 系统提供的密码学接口用于生成随机盐和派生密码校验值。
import { cryptoFramework } from '@kit.CryptoArchitectureKit';
// 命名导入让编译器检查页面与数据层之间的字段、类型及方法返回值。
import { User, Product, CartItem, Address, Order, OrderEvent, OrderItem, Review } from './Models';
import { PRODUCT_CATALOG } from './ProductData';
import { prepareDatabase } from './Database';
// 重新导出建表常量，使调用方也可以从本模块查看当前表结构。建表语句的定义只有一份。
export { SCHEMA } from './Database';

// type 声明类型别名。Value 是 SDK 允许绑定的参数值，字符串、整数和二进制盐都可按原类型传入。
type Value = relationalStore.ValueType;
// 每一行查询结果以列名作键。下文用 row['列名'] 取得数据并转换成组件认识的类型。
type Row = relationalStore.ValuesBucket;
// Tx 表示一个已经开启的事务。多次 SQL 操作需要一同成功时会传递同一个 tx。
type Tx = relationalStore.Transaction;
// 竖线表示联合类型。普通库连接和事务都支持 querySql，下面的查询函数可复用。
type Reader = relationalStore.RdbStore | relationalStore.Transaction;

// 业务提示可直接显示；底层数据库和密钥派生错误统一转换为中文。
// 继承 Error 使 run 可以通过 instanceof 识别业务校验错误，并将中文原因交给页面处理。
class ShopError extends Error {}

// 游标只在这个函数中打开，所有返回路径都会关闭游标。
// db 指定查询在哪个连接或事务上运行，sql 是单条查询语句，args 数组给每一个 ? 按出现顺序提供值。
// async 函数返回 Promise<Row[]>。调用方 await 后得到普通数组，查询无匹配项时是空数组。
async function rows(db: Reader, sql: string, args: Value[] = []): Promise<Row[]> {
  const result = await db.querySql(sql, args);
  // 结果集有自己的游标，刚打开时位于第一行之前。先移动，再将当前行复制进返回数组。
  const list: Row[] = [];
  try {
    while (result.goToNextRow()) {
      list.push(result.getRow());
    }
  // finally 在读取成功或中途抛错时都会执行，使后续查询可继续使用数据库资源。
  } finally {
    result.close();
  }
  return list;
}

// 读取第一行并把未命中转换成调用方指定的中文错误。用于查询预期一定存在并且允许访问的记录。
async function one(db: Reader, sql: string, args: Value[], message: string): Promise<Row> {
  const list = await rows(db, sql, args);
  if (!list.length) {
    throw new ShopError(message);
  }
  return list[0];
}

// 订单明细保留成交数量。按商品汇总所有用户未取消的订单，得到已占用库存。
// 接收 db，返回 Promise<Product[]>。按商品汇总所有用户的购买数量，购物车中的待选商品不会占用库存。
async function catalogWithStock(db: Reader): Promise<Product[]> {
  // i 是订单明细的别名，o 是订单的别名。JOIN 配对主外键，WHERE 排除已取消订单，再以商品编号分组求和。
  const usedRows = await rows(db,
    "SELECT i.product_id,SUM(i.quantity) AS used FROM order_items i JOIN orders o ON o.id=i.order_id WHERE o.status<>'已取消' GROUP BY i.product_id");
  // Map<number, number> 的键是商品编号，值是已占数量。先建立索引，随后每件商品只需按键读取一次。
  const used = new Map<number, number>();
  for (const row of usedRows) { used.set(Number(row['product_id']), Number(row['used'])); }
  // map 创建新的商品对象数组。?? 在尚无订单时取 0；Math.max 可在调低初始库存后保持显示值不小于零。
  return PRODUCT_CATALOG.map((p: Product): Product => ({
    id: p.id, name: p.name, category: p.category, description: p.description, price: p.price,
    stock: Math.max(0, p.stock - (used.get(p.id) ?? 0))
  }));
}

// 购物车和收藏保留下架商品的占位项，方便用户移除。其他页面只接受在售商品。
// 按 id 查找指定目录中的商品。默认禁止访问已下架项；收藏或购物车可传 true，获得用于清理的占位数据。
function byId(catalog: Product[], id: number, includeDelisted: boolean = false): Product {
  const product = catalog.find((p: Product) => p.id === id);
  if (product) { return product; }
  if (!includeDelisted) { throw new ShopError('商品已下架或不存在'); }
  return { id, name: '已下架商品 #' + id, category: '', description: '该商品已下架', price: 0, stock: 0, delisted: true };
}

// 读取 uid 对应的购物车并组装 CartItem 数组。普通购物车要全部项目，下单时传 selectedOnly=true 只读已勾选。
async function cartFor(db: Reader, uid: number, selectedOnly: boolean = false): Promise<CartItem[]> {
  // 这里只有预先写好的 SQL 条件可拼接；真正的用户编号由参数绑定提供。
  const filter = selectedOnly ? ' AND selected=1' : '';
  const records = await rows(db, 'SELECT product_id,quantity,selected FROM cart WHERE user_id=?' + filter + ' ORDER BY product_id', [uid]);
  const catalog = await catalogWithStock(db);
  // 数据库提供数量和选择状态，代码目录提供名称、单价及库存。保留下架条目才能提示用户取消勾选。
  return records.map((row: Row): CartItem => {
    const product = byId(catalog, Number(row['product_id']), true);
    return { productId: product.id, name: product.name, price: product.price, stock: product.stock,
      quantity: Number(row['quantity']), selected: Number(row['selected']) === 1, delisted: product.delisted === true };
  });
}
// 把 addresses 的一条记录转成 Address 表单。数据库用 0/1 记录默认标记，页面接收布尔值。
function addressFrom(r: Row): Address {
  return { id: Number(r['id']), recipient: String(r['recipient']), phone: String(r['phone']),
    detail: String(r['detail']), isDefault: Number(r['is_default']) === 1 };
}
// 把订单主表的一行转成 Order。蛇形列名 order_no、created_at 在页面模型中对应驼峰属性。
function orderFrom(r: Row): Order {
  return { id: Number(r['id']), orderNo: String(r['order_no']), total: Number(r['total']),
    status: String(r['status']), recipient: String(r['recipient']), phone: String(r['phone']),
    address: String(r['address']), createdAt: Number(r['created_at']) };
}
// 把明细查询结果转成 OrderItem。reviewed 由查询里的 EXISTS 计算，原始明细无需单独保存评价标志。
function itemFrom(r: Row): OrderItem {
  return { id: Number(r['id']), productId: Number(r['product_id']), name: String(r['name']),
    price: Number(r['price']), quantity: Number(r['quantity']), reviewed: Number(r['reviewed']) === 1 };
}

// 给定输入密码与注册时的盐，派生用于比较的字节数组。相同密码配上不同盐会得到不同校验值。
async function derive(password: string, salt: Uint8Array): Promise<Uint8Array> {
  // Uint8Array 存储逐字节数据。PBKDF2 使用 SHA-256 作为伪随机函数的哈希基础，迭代 600000 次得到 32 字节。
  const spec: cryptoFramework.PBKDF2Spec = {
    algName: 'PBKDF2', password, salt, iterations: 600000, keySize: 32
  };
  // 等待系统异步完成派生，再取返回对象中的 data。密码验证通过重新计算并比较完成，无需解密。
  return (await cryptoFramework.createKdf('PBKDF2|SHA256').generateSecret(spec)).data;
}

// 各页面共享文件末尾创建的 shop 实例。类负责映射结果、验证业务约束及协调数据库更新。
export class ShopStore {
  // User | null 表示“已登录用户”或“尚未登录”。User 仅包含公开标识，页面无法从这里读取密码校验值。
  currentUser: User | null = null;
  // 数据库句柄初始为 undefined。init 成功后，后续页面通过同一个句柄发起读写。
  private store: relationalStore.RdbStore | undefined = undefined;
  // tail 始终指向队列最后一次操作的完成通知，初始已完成，第一项工作即可开始。
  private tail: Promise<void> = Promise.resolve();
  // 每次登录成功或退出都推进会话序号，用于判断还在队列中等待的请求是否属于旧会话。
  private session: number = 0;

  // 同一实例的请求按提交顺序处理。上一个操作失败时，后续请求仍能继续。
  // T 是调用方期望的结果类型。work 是一个尚未执行的函数；排队轮到时调用，成功后原样返回它的结果。
  private run<T>(work: () => Promise<T>): Promise<T> {
    const request = this.tail.then(async (): Promise<T> => {
      try {
        return await work();
      // 页面可直接呈现 ShopError 的中文原因。其他异常转为统一提示，避免显示 SDK 内部信息。
      } catch (err) {
        if (err instanceof ShopError) { throw err; }
        throw new ShopError('数据操作失败，请稍后重试');
      }
    });
    // 给队尾安排成功和失败两个处理器，让 tail 最终都能完成。返回给原调用者的 request 保留自己的失败状态。
    this.tail = request.then(() => {}, () => {});
    return request;
  }

  // 提供已初始化的库句柄。通过这个检查后，调用代码可以按非空 RdbStore 访问 SDK。
  private db(): relationalStore.RdbStore {
    if (!this.store) { throw new ShopError('数据库尚未准备好'); }
    return this.store;
  }

  // work(id) 只收到当前登录用户的主键。这个主键由 Store 提供，购物车、地址和订单页面都不需要传 user_id。
  private async userWork<T>(work: (id: number) => Promise<T>): Promise<T> {
    // 先记下发起请求的账号和会话，再等待队列。任务开始前如果账号已经变化，就拒绝执行旧请求。
    const user = this.currentUser;
    const session = this.session;
    if (!user) { throw new ShopError('请先登录'); }
    return this.run(async (): Promise<T> => {
      if (session !== this.session) { throw new ShopError('登录账号已切换'); }
      return work(user.id);
    });
  }

  // work(tx) 接收新事务并返回 Promise<T>。所有写入应使用传入的 tx，以便 commit 或 rollback 统一生效。
  private async atomic<T>(work: (tx: Tx) => Promise<T>): Promise<T> {
    const tx = await this.db().createTransaction();
    try {
      const value = await work(tx);
      // 只有提交成功才把业务结果交给页面，写入过程中出错则跳到 catch。
      await tx.commit();
      return value;
    } catch (err) {
      await tx.rollback();
      // 类型断言 as Error 不创建新异常，此处重新抛出原错误，使上层知道事务失败。
      throw err as Error;
    }
  }

  // 写入用户数据前检查当前账号，并在同一个事务内完成所有步骤。
  // 把“当前用户主键”和“当前事务”一起注入业务回调。下单等方法只需编写具体的 SQL 步骤。
  private userTransaction<T>(work: (uid: number, tx: Tx) => Promise<T>): Promise<T> {
    return this.userWork((uid: number) => this.atomic((tx: Tx) => work(uid, tx)));
  }

  // LoginPage 传入 Ability 上下文。Promise<void> 表示调用方等待初始化结束，成功时没有业务数据返回。
  async init(context: common.UIAbilityContext): Promise<void> {
    return this.run(async () => {
      // 已打开则直接返回。初始化也排进 run 队列，同时触发的两个初始化请求不会重复打开这个实例。
      if (this.store) { return; }
      const db = await relationalStore.getRdbStore(context, {
        // 数据库名用于定位应用沙箱中的本地文件，S3 指定 SDK 的数据安全级别。
        name: 'campus_mall.db', securityLevel: relationalStore.SecurityLevel.S3
      });
      this.store = db;
      try {
        // 先启用数据库外键检查，再在事务中调用 Database.ets 导出的 prepareDatabase 函数。
        await db.executeSql('PRAGMA foreign_keys=ON');
        await this.atomic(prepareDatabase);
      } catch (err) {
        // 建库或升级失败时释放句柄并清除引用，下一次调用 init 可重新打开并尝试。
        this.store = undefined;
        await db.close();
        throw new ShopError('商城数据库初始化失败');
      }
    });
  }

  // 登录注册页传入用户名和密码。创建账号成功后用户可继续登录，返回值仅表示写入已完成。
  async register(username: string, password: string): Promise<void> {
    // 规范化用户名，保留密码本身含有的字符。两者分别检查长度。
    const name = username.trim();
    if (name.length < 3 || name.length > 20) { throw new ShopError('用户名须为 3 至 20 个字符'); }
    if (password.length < 6 || password.length > 64) { throw new ShopError('密码须为 6 至 64 个字符'); }
    return this.run(async () => {
      // SQL 中 ? 绑定 [name]，账号名中的引号也作为普通值处理。users 表的 UNIQUE 约束另行确保唯一。
      if ((await rows(this.db(), 'SELECT id FROM users WHERE username=?', [name])).length) {
        throw new ShopError('该用户名已被注册');
      }
      // 每个账号单独生成 16 字节随机盐。库中保存用户名、盐和派生值，不保存输入的明文密码。
      const salt = cryptoFramework.createRandom().generateRandomSync(16).data;
      const hash = await derive(password, salt);
      await this.db().executeSql('INSERT INTO users(username,salt,password_hash) VALUES(?,?,?)', [name,salt,hash]);
    });
  }

  // 通过账号名读取登记的盐和校验值，使用本次输入重新派生。成功后填充 currentUser。
  async login(username: string, password: string): Promise<void> {
    const session = this.session;
    return this.run(async () => {
      const r = await one(this.db(), 'SELECT * FROM users WHERE username=?', [username.trim()], '用户名或密码错误');
      // 从二进制列取回整数数组，再与本次生成的对应字节比较。
      const expected = r['password_hash'] as Uint8Array;
      const actual = await derive(password, r['salt'] as Uint8Array);
      // ^ 按位异或，可检查长度或字节的差异；|= 将差异累计。遍历完成后只检查一次 diff。
      let diff = expected.length ^ actual.length;
      for (let i = 0; i < actual.length; i++) { diff |= actual[i] ^ expected[i]; }
      if (diff !== 0) { throw new ShopError('用户名或密码错误'); }
      // 派生需要时间。比较会话号，避免已被退出或切换的登录请求覆盖当前会话。
      if (session !== this.session) { throw new ShopError('登录操作已取消'); }
      this.session++;
      this.currentUser = { id: Number(r['id']), username: String(r['username']) };
    });
  }

  // User 页面退出时清除内存中的当前用户并更新会话序号。持久化的订单、地址和账号仍然保存在数据库。
  logout(): void { this.session++; this.currentUser = null; }

  // 查询商品并补上可售库存。两个参数均可省略，默认返回各分类的全部商品。Promise<Product[]> 可被列表页面 await。
  async products(search: string = '', category: string = '全部'): Promise<Product[]> {
    return this.run(async () => {
      // trim 与 toLowerCase 将输入规范化。filter 同时检查分类和关键词，商品名与描述都参与匹配。
      const word = search.trim().toLowerCase();
      const catalog = await catalogWithStock(this.db());
      return catalog.filter((p: Product) => (category === '全部' || p.category === category)
        && (p.name + ' ' + p.description).toLowerCase().includes(word));
    });
  }

  // 根据商品 id 返回单个 Product。商品详情和评论页通过路由取得 id，编号失效时会收到业务错误。
  async product(id: number): Promise<Product> {
    return this.run(async () => byId(await catalogWithStock(this.db()), id));
  }

  // 收藏页读取自己的收藏列表；每个编号映射为当前目录商品或可移除的下架占位，返回 Product[]。
  async favorites(): Promise<Product[]> {
    return this.userWork(async (uid: number) => {
      const list = await rows(this.db(), 'SELECT product_id FROM favorites WHERE user_id=? ORDER BY product_id', [uid]);
      const catalog = await catalogWithStock(this.db());
      return list.map((r: Row): Product => byId(catalog, Number(r['product_id']), true));
    });
  }

  // 检查指定商品在当前账号下是否有收藏记录。SELECT 1 只关心记录存在，返回 boolean 供按钮显示。
  async isFavorite(id: number): Promise<boolean> {
    return this.userWork(async (uid: number) => (await rows(this.db(), 'SELECT 1 FROM favorites WHERE user_id=? AND product_id=?', [uid,id])).length > 0);
  }

  // 点击收藏或取消时执行切换。传入商品编号 id，成功时无返回数据；再次查询 isFavorite 可刷新按钮。
  async toggleFavorite(id: number): Promise<void> {
    return this.userTransaction(async (uid: number, tx: Tx) => {
      // 在同一事务中先查本用户与商品的组合键，命中就删除。未命中时确认商品在售，再插入收藏。
      if ((await rows(tx, 'SELECT 1 FROM favorites WHERE user_id=? AND product_id=?', [uid,id])).length) {
        await tx.execute('DELETE FROM favorites WHERE user_id=? AND product_id=?', [uid,id]);
      } else {
        byId(PRODUCT_CATALOG, id);
        await tx.execute('INSERT INTO favorites(user_id,product_id) VALUES(?,?)', [uid,id]);
      }
    });
  }

  // 读取当前账号的购物车。返回全部 CartItem，购物车页可显示每一行，结算页据 selected 组织预览。
  async cart(): Promise<CartItem[]> {
    return this.userWork((uid: number) => cartFor(this.db(), uid));
  }

  // 详情页传商品编号和新增件数；quantity 省略时为 1。最后的 true 指定数量要累加。
  addCart(productId: number, quantity: number = 1): Promise<void> {
    return this.changeQuantity(productId, quantity, true);
  }

  // 购物车页传入最终件数。false 指定替换数量；数量为零用于删除项目。
  setQuantity(productId: number, quantity: number): Promise<void> {
    return this.changeQuantity(productId, quantity, false);
  }

  // 商品详情页追加数量，购物车设置最终数量。两处共用库存检查和写入逻辑。
  // 三个参数分别是商品编号、件数、是否追加。返回 Promise<void>，让页面在操作完成后重新读取列表。
  private async changeQuantity(productId: number, quantity: number, add: boolean): Promise<void> {
    // 追加至少一件。设置最终数量允许零。Number.isInteger 排除小数、NaN 等不合法输入。
    if (!Number.isInteger(quantity) || quantity < (add ? 1 : 0)) { throw new ShopError('商品数量无效'); }
    return this.userTransaction(async (uid: number, tx: Tx) => {
      const current = await rows(tx, 'SELECT quantity FROM cart WHERE user_id=? AND product_id=?', [uid,productId]);
      if (!add && !current.length) { throw new ShopError('购物车中没有该商品'); }
      // 删除先于查库存。即使商品已从静态目录移除，用户仍可以从自己的购物车清理旧行。
      if (quantity === 0) {
        await tx.execute('DELETE FROM cart WHERE user_id=? AND product_id=?', [uid,productId]);
        return;
      }
      const product = byId(await catalogWithStock(tx), productId);
      // 追加操作用旧数量加新数量。设置操作直接采用传入件数，随后用当前可售库存校验。
      const total = add && current.length ? quantity + Number(current[0]['quantity']) : quantity;
      if (total > product.stock) { throw new ShopError('购买数量超过库存'); }
      // 这条 UPSERT 用联合主键识别已有行。新行采用默认勾选；冲突时只更新 quantity，保留原 selected。
      // excluded.quantity 表示本来准备插入的新件数。[uid,productId,total] 依次填入三个问号。
      await tx.execute(`INSERT INTO cart(user_id,product_id,quantity) VALUES(?,?,?)
        ON CONFLICT(user_id,product_id) DO UPDATE SET quantity=excluded.quantity`, [uid,productId,total]);
    });
  }

  // 购物车勾选框传入商品编号和布尔值。UPDATE 只匹配当前用户的该商品，把 true / false 分别写成 1 / 0。
  async selectCart(productId: number, selected: boolean): Promise<void> {
    return this.userWork(async (uid: number) => {
      await this.db().executeSql('UPDATE cart SET selected=? WHERE user_id=? AND product_id=?', [selected ? 1 : 0,uid,productId]);
    });
  }

  async selectAllCart(selected: boolean): Promise<void> {
    return this.userWork(async (uid: number) => {
      await this.db().executeSql('UPDATE cart SET selected=? WHERE user_id=?', [selected ? 1 : 0, uid]);
    });
  }

  async deleteSelectedCart(expectedIds: number[]): Promise<void> {
    return this.userTransaction(async (uid: number, tx: Tx) => {
      const selected = await rows(tx, 'SELECT product_id FROM cart WHERE user_id=? AND selected=1', [uid]);
      if (!selected.length) { throw new ShopError('请先勾选要删除的商品'); }
      if (selected.length !== expectedIds.length ||
        selected.some((row: Row) => !expectedIds.includes(Number(row['product_id'])))) {
        throw new ShopError('购物车勾选已变化，请刷新后重试');
      }
      await tx.execute('DELETE FROM cart WHERE user_id=? AND selected=1', [uid]);
    });
  }

  async viewProduct(id: number): Promise<Product> {
    return this.userTransaction(async (uid: number, tx: Tx) => {
      const product = byId(await catalogWithStock(tx), id);
      await tx.execute('INSERT OR REPLACE INTO recent_views(user_id,product_id) VALUES(?,?)', [uid, id]);
      await tx.execute(`DELETE FROM recent_views WHERE user_id=? AND id NOT IN
        (SELECT id FROM recent_views WHERE user_id=? ORDER BY id DESC LIMIT 6)`, [uid, uid]);
      return product;
    });
  }

  async recentProducts(): Promise<Product[]> {
    return this.userWork(async (uid: number) => {
      const records = await rows(this.db(),
        'SELECT product_id FROM recent_views WHERE user_id=? ORDER BY id DESC', [uid]);
      const catalog = await catalogWithStock(this.db());
      const products: Product[] = [];
      for (const record of records) {
        const product = catalog.find((item: Product) => item.id === Number(record['product_id']));
        if (product) { products.push(product); }
      }
      return products;
    });
  }

  async similarProducts(id: number): Promise<Product[]> {
    return this.run(async () => {
      const catalog = await catalogWithStock(this.db());
      const current = byId(catalog, id);
      return catalog.filter((item: Product) => item.id !== id && item.category === current.category)
        .sort((a: Product, b: Product) => {
          const difference = Math.abs(a.price - current.price) - Math.abs(b.price - current.price);
          return difference || a.id - b.id;
        });
    });
  }

  // 读取当前账号所有地址，默认地址优先，其余按较大 id 在前。每一行通过 addressFrom 转为页面模型。
  async addresses(): Promise<Address[]> {
    return this.userWork(async (uid: number) => (await rows(this.db(), 'SELECT * FROM addresses WHERE user_id=? ORDER BY is_default DESC,id DESC', [uid])).map(addressFrom));
  }

  // 地址管理页提交一个 Address。id 为 0 表示新增，其余情况编辑已有记录；收件人、电话和地址先去除首尾空白。
  async saveAddress(address: Address): Promise<void> {
    const name = address.recipient.trim();
    const phone = address.phone.trim();
    const detail = address.detail.trim();
    if (!name || name.length > 40 || !detail || detail.length > 200) { throw new ShopError('请填写有效的收件人和详细地址'); }
    // ^ 与 $ 要求整段电话号码匹配，开头为 1，后面还有十个数字。
    if (!/^1[0-9]{10}$/.test(phone)) { throw new ShopError('请输入 11 位手机号'); }
    return this.userTransaction(async (uid: number, tx: Tx) => {
      // 编辑时同时验证地址编号和用户编号；另一个账号即使知道 id，也无法修改这条地址。
      if (address.id !== 0) {
        await one(tx, 'SELECT id FROM addresses WHERE id=? AND user_id=?', [address.id,uid], '地址不存在');
      }
      // 设为默认前先撤销旧默认，确保后面的插入或更新满足每人至多一个默认地址的唯一索引。
      if (address.isDefault) {
        await tx.execute('UPDATE addresses SET is_default=0 WHERE user_id=? AND is_default=1', [uid]);
      }
      const isDefault = address.isDefault ? 1 : 0;
      if (address.id === 0) {
        await tx.execute('INSERT INTO addresses(user_id,recipient,phone,detail,is_default) VALUES(?,?,?,?,?)',
          [uid,name,phone,detail,isDefault]);
      } else {
        await tx.execute('UPDATE addresses SET recipient=?,phone=?,detail=?,is_default=? WHERE id=? AND user_id=?',
          [name,phone,detail,isDefault,address.id,uid]);
      }
      // 最后补全默认值，避免新增第一条地址或取消最后一个默认标记后，地址簿没有默认项。
      await this.ensureDefault(tx, uid);
    });
  }

  // 首次添加或删除默认地址时，为仍有地址的用户保留一个默认项。
  // tx 复用增删地址时的事务，uid 限定归属。若此用户还没有默认项，则选其最小 id；没有地址时更新零行。
  private async ensureDefault(tx: Tx, uid: number): Promise<void> {
    await tx.execute('UPDATE addresses SET is_default=1 WHERE id=(SELECT min(id) FROM addresses WHERE user_id=?) AND NOT EXISTS(SELECT 1 FROM addresses WHERE user_id=? AND is_default=1)', [uid,uid]);
  }

  // 删除 id 对应的自有地址，再为剩余地址补选默认项。订单保存的收货信息是下单时的快照。
  async deleteAddress(id: number): Promise<void> {
    return this.userTransaction(async (uid: number, tx: Tx) => {
      await one(tx, 'SELECT id FROM addresses WHERE user_id=? AND id=?', [uid,id], '地址不存在');
      await tx.execute('DELETE FROM addresses WHERE user_id=? AND id=?', [uid,id]);
      await this.ensureDefault(tx, uid);
    });
  }

  // 创建订单时复制收货地址、品名和价格。后续修改原数据不会改写订单历史。
  // 结算页提供 addressId，成功时得到新订单的整数主键用于跳转。以下读写共享同一用户和事务。
  async createOrder(addressId: number, preview?: CartItem[]): Promise<number> {
    return this.userTransaction(async (uid: number, tx: Tx) => {
      // 先读取当前用户的收货地址，再从数据库重新取已勾选的商品，不依赖结算预览中可能过期的数量与库存。
      const address = addressFrom(await one(tx, 'SELECT * FROM addresses WHERE user_id=? AND id=?', [uid,addressId], '请选择自己的收货地址'));
      const selected = await cartFor(tx, uid, true);
      if (!selected.length) { throw new ShopError('请先勾选购物车商品'); }
      if (preview) {
        for (let index = 0; index < selected.length; index++) {
          const current = selected[index];
          const shown = preview[index];
          if (preview.length !== selected.length || current.productId !== shown.productId ||
            current.quantity !== shown.quantity || current.price !== shown.price) {
            throw new ShopError('购物车已变化，请刷新后重新确认');
          }
        }
      }
      // 逐行拒绝下架或库存不足的项目，同时将“数量 × 单价分”累加为整数总额。任一校验失败都会中止整个下单。
      let total = 0;
      for (const item of selected) {
        if (item.delisted) { throw new ShopError(item.name + '，请移除或取消勾选后再下单'); }
        if (!Number.isInteger(item.quantity) || item.quantity <= 0) {
          throw new ShopError(item.name + '数量无效，请重新设置');
        }
        if (item.quantity > item.stock) { throw new ShopError(item.name + '库存不足'); }
        total += item.quantity * item.price;
      }
      // Date.now() 是毫秒时间，用于订单显示和订单号的时间部分。
      const now = Date.now();
      // 使用本事务刚插入的订单主键关联明细。订单号由时间和随机后缀组成。
      // SQL 的 || 连接字符串。随机 8 字节转成十六进制文本，用于区分同一毫秒创建的订单；表上还约束 order_no 唯一。
      await tx.execute(`INSERT INTO orders(user_id,order_no,total,status,recipient,phone,address,created_at)
        VALUES(?,'SC' || ? || lower(hex(randomblob(8))),?,'待付款',?,?,?,?)`,
        [uid,now,total,address.recipient,address.phone,address.detail,now]);
      // last_insert_rowid() 读取当前 SQLite 连接刚插入的主键。紧跟订单头 INSERT，用同一个 tx 查询，避免取错其他连接的记录。
      const head = await one(tx, 'SELECT last_insert_rowid() AS id', [], '订单创建失败');
      const id = Number(head['id']);
      for (const item of selected) {
        // 用刚取回的 id 关联每条明细，同时复制商品名称、成交单价和数量，后续目录改价不追溯历史订单。
        await tx.execute('INSERT INTO order_items(order_id,product_id,name,price,quantity) VALUES(?,?,?,?,?)',
          [id,item.productId,item.name,item.price,item.quantity]);
      }
      // 明细写入后即占用库存，清理已选购物车项也在同一事务内完成。
      // 只移除该账号此次已勾选的行。事务提交后重复点击时已选记录为空；中途失败则购物车、订单头和明细一起回滚。
      await tx.execute('DELETE FROM cart WHERE user_id=? AND selected=1', [uid]);
      return id;
    });
  }

  // 订单列表按当前用户过滤，按主键倒序读取，最近的订单优先显示。
  async orders(): Promise<Order[]> {
    return this.userWork(async (uid: number) => (await rows(this.db(), 'SELECT * FROM orders WHERE user_id=? ORDER BY id DESC', [uid])).map(orderFrom));
  }

  // 订单详情传路由中的整数 id；WHERE 同时限定账号。单条结果映射为 Order，越权或不存在均报订单不存在。
  async order(id: number): Promise<Order> {
    return this.userWork(async (uid: number) => orderFrom(await one(this.db(), 'SELECT * FROM orders WHERE id=? AND user_id=?', [id,uid], '订单不存在')));
  }

  async timeline(id: number): Promise<OrderEvent[]> {
    return this.userWork(async (uid: number) => {
      const order = await one(this.db(), 'SELECT created_at,status FROM orders WHERE id=? AND user_id=?',
        [id, uid], '订单不存在');
      const events: OrderEvent[] = [{ label: '提交订单', occurredAt: Number(order['created_at']) }];
      const changes = await rows(this.db(),
        'SELECT status,occurred_at FROM order_events WHERE order_id=? ORDER BY id', [id]);
      for (const change of changes) {
        const status = String(change['status']);
        const label = status === '待收货' ? '模拟付款，等待收货' : status === '已完成' ? '确认收货' : '取消订单';
        events.push({ label, occurredAt: Number(change['occurred_at']) });
      }
      return events;
    });
  }

  // 读取指定自有订单的明细列表。参数 id 是订单编号，不是商品编号或明细编号。
  async orderItems(id: number): Promise<OrderItem[]> {
    return this.userWork(async (uid: number) => {
      await one(this.db(), 'SELECT id FROM orders WHERE id=? AND user_id=?', [id,uid], '订单不存在');
      // EXISTS 为每条明细检查评价是否存在。查询只取属于当前用户的订单内容，然后映射成 OrderItem[]。
      const list = await rows(this.db(), 'SELECT i.*,EXISTS(SELECT 1 FROM reviews r WHERE r.order_item_id=i.id) AS reviewed FROM order_items i JOIN orders o ON o.id=i.order_id WHERE o.id=? AND o.user_id=? ORDER BY i.id', [id,uid]);
      return list.map(itemFrom);
    });
  }

  // 状态检查与更新在同一事务中，防止重复支付、取消、收货。
  // id 标识订单，from 是这次操作允许的原状态，to 是目标状态。订单详情的三个操作复用此方法。
  private async transition(id: number, from: string, to: string): Promise<void> {
    return this.userTransaction(async (uid: number, tx: Tx) => {
      const o = await one(tx, 'SELECT status FROM orders WHERE user_id=? AND id=?', [uid,id], '订单不存在');
      if (o['status'] !== from) { throw new ShopError('订单状态已变化，请刷新'); }
      // 改为已取消后，库存汇总会自动排除该订单。
      // UPDATE 的条件再次包含订单 id、账号及原状态，将状态变化限制在被检查的订单上。
      await tx.execute('UPDATE orders SET status=? WHERE id=? AND user_id=? AND status=?', [to,id,uid,from]);
      await tx.execute('INSERT INTO order_events(order_id,status,occurred_at) VALUES(?,?,?)',
        [id, to, Date.now()]);
    });
  }

  // 模拟付款的入口。只允许待付款订单变为待收货；返回 Promise<void> 供详情页等待并刷新。
  payOrder(id: number): Promise<void> { return this.transition(id, '待付款', '待收货'); }
  // 取消入口。只有待付款订单可取消；库存汇总会跳过这笔订单，因此可售数量随之恢复。
  cancelOrder(id: number): Promise<void> { return this.transition(id, '待付款', '已取消'); }
  // 确认收货入口。待收货订单进入已完成状态后，订单明细才满足下方评价条件。
  receiveOrder(id: number): Promise<void> { return this.transition(id, '待收货', '已完成'); }

  // 商品评价页传入 productId，读取这个商品的公开评价，返回按评价 id 倒序排列的 Review[]。
  // “公开”指当前设备数据库中各账号对该商品的评价，不代表连接了互联网评价服务。
  async reviews(productId: number): Promise<Review[]> {
    return this.run(async () => {
      // 从 r.order_item_id 找到购买明细，再通过订单找到作者账号。productId 限定所评商品，页面得到用户名和评价内容。
      const list = await rows(this.db(), 'SELECT r.id,u.username,r.rating,r.content,r.created_at FROM reviews r JOIN order_items i ON i.id=r.order_item_id JOIN orders o ON o.id=i.order_id JOIN users u ON u.id=o.user_id WHERE i.product_id=? ORDER BY r.id DESC', [productId]);
      return list.map((r: Row): Review => ({
        id: Number(r['id']), username: String(r['username']), rating: Number(r['rating']),
        content: String(r['content']), createdAt: Number(r['created_at'])
      }));
    });
  }

  // 评价组件传入订单明细编号、整数星级与正文。操作成功后，页面重新查询评价状态，不靠用户传入作者名。
  async addReview(orderItemId: number, rating: number, content: string): Promise<void> {
    const message = content.trim();
    if (!Number.isInteger(rating) || rating < 1 || rating > 5) { throw new ShopError('评分须为 1 至 5 星'); }
    if (!message || message.length > 500) { throw new ShopError('请输入 1 至 500 字的评价'); }
    return this.userTransaction(async (uid: number, tx: Tx) => {
      // JOIN orders 检查购买归属。LEFT JOIN reviews 保留还没有评价的明细，此时 review_id 是 NULL。
      const item = await one(tx, `SELECT o.status,r.id AS review_id FROM order_items i
        JOIN orders o ON o.id=i.order_id LEFT JOIN reviews r ON r.order_item_id=i.id
        WHERE i.id=? AND o.user_id=?`, [orderItemId,uid], '订单商品不存在');
      // 检查已完成状态和评价是否存在后方可写入。数据库还通过 UNIQUE(order_item_id) 限制每次购买只评价一次。
      if (item['status'] !== '已完成') { throw new ShopError('请先确认收货'); }
      if (item['review_id'] != null) { throw new ShopError('该商品已经评价'); }
      await tx.execute('INSERT INTO reviews(order_item_id,rating,content,created_at) VALUES(?,?,?,?)',
        [orderItemId,rating,message,Date.now()]);
    });
  }
}

// 模块初始化时创建共享实例。页面用 import { shop } 导入它，所以能共享当前登录账号、数据库连接和请求队列。
export const shop = new ShopStore();
