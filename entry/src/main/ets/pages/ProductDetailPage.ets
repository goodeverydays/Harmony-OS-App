/**
 * 商品详情页面：查看商品、选择加入数量、收藏商品，并进入评价列表。
 *
 * 入口：ProductList、购物车条目的商品名或收藏页通过路由传入 { id: 商品编号 }。
 * 关联：Store.ets 提供查询与持久化；Models.ets 提供模型和金额格式；
 * PageTask.ets 提供任务状态，CommonUI.ets 提供反馈和返回标题；ReviewsPage.ets 显示商品评价。
 * 商品基础资料来自静态 ProductData，库存由 Store 结合数据库订单计算。
 * 收藏和购物车操作修改当前用户的数据库记录，不会直接修改静态商品数组。
 *
 * 主流程：页面显示 → 校验路由 id → 读取商品和收藏状态 → 处理用户操作。
 */
// 页面通过 shop 访问业务功能，不直接拼 SQL；模型类型帮助检查参数与字段。
import { shop } from '../util/Store';
import { Product, IdParams, money } from '../util/Models';
import { PageTask } from '../util/PageTask';
import { Feedback, PageTitle } from '../components/CommonUI';

// @Entry 声明路由页面的入口组件，@Component 使其可以使用声明式 build。
@Entry
@Component
struct ProductDetailPage {
  // 页面持有独立任务状态；PageTask 统一防止重复点击、捕获异常并通知 Feedback。
  @State task: PageTask = new PageTask();
  // 初始占位对象提供完整字段。id=0 表示尚未取得有效商品，不渲染详情区域。
  @State product: Product = { id: 0, name: '', category: '', description: '', price: 0, stock: 0 };
  // 当前登录用户是否收藏了本商品；更新后按钮文案会随状态变化。
  @State favorite: boolean = false;
  @State similar: Product[] = [];
  // 本次计划加入购物车的数量，不代表购物车中已经保存的总数量。
  @State quantity: number = 1;
  // 成功提示与 task.error 分开保存；初始空字符串表示不显示成功提示。
  @State message: string = '';

  // 页面级生命周期：首次显示和从评价等页面返回时都会刷新库存与收藏状态。
  // 与非入口子组件不同，这里可以使用 onPageShow；忙时 refresh 会保留最后一次刷新请求。
  onPageShow(): void { this.task.refresh(() => this.load()); }

  // async 函数返回 Promise<void>；调用方只关心读取完成，结果通过 @State 更新界面。
  async load(): Promise<void> {
    // 从路由取得 { id }。as IdParams 是类型断言，只辅助编译检查，不会自动校验实际数据。
    const params = this.getUIContext().getRouter().getParams() as IdParams;
    // 仍需运行时检查：参数存在、id 是整数且大于 0；throw 的错误由 PageTask 显示。
    if (!params || !Number.isInteger(params.id) || params.id <= 0) { throw new Error('商品参数无效'); }
    // await 保证取得商品后再使用它；目录中不存在的 id 会由 Store 抛出错误。
    this.product = await shop.viewProduct(params.id);
    this.similar = await shop.similarProducts(params.id);
    // 收藏状态属于用户数据库数据，不能仅根据商品对象判断。
    this.favorite = await shop.isFavorite(params.id);
    // 返回页面后库存可能减少，限制本次选择不超过新库存，且界面数量至少显示 1。
    // 库存为 0 时加购按钮会禁用，因此显示数量 1 并不允许购买无库存商品。
    this.quantity = Math.max(1, Math.min(this.quantity, this.product.stock));
  }

  // 先显示标题与操作反馈，再根据是否读到有效商品显示详情。
  build() {
    Column({ space: 12 }) {
      // 公共标题包含返回按钮；任务执行期间 disabled 防止按钮导航打断交互。
      PageTitle({ title: '商品详情', disabled: this.task.busy })
      // retry 是箭头函数：点击重试时才调用 refresh，并保留当前页面 this。
      Feedback({ task: this.task, retry: () => this.task.refresh(() => this.load()) })
      // 条件渲染避免初始化时出现空白商品名称、0 元等无效占位内容。
      if (this.product.id > 0) {
        // 详情较长时允许纵向滚动；内部 Column 按信息、数量、操作的顺序纵向排列。
        Scroll() {
          Column({ space: 12 }) {
            Text(this.product.name).fontSize(22)
            Text(this.product.category)
            Text(this.product.description)
            // price 存储整数分；展示时统一调用 money，计算时不把价格转成浮点元。
            Text(money(this.product.price)).fontSize(22).fontColor(Color.Red)
            Text('库存 ' + this.product.stock + ' 件')
            // 数量选择区：减号最低到 1，加号最高到库存；++ / -- 每次增加或减少 1。
            Row({ space: 16 }) {
              Button('−').enabled(this.quantity > 1).onClick(() => { this.quantity--; })
              Text('数量 ' + this.quantity)
              Button('+').enabled(this.quantity < this.product.stock).onClick(() => { this.quantity++; })
            }
            // 库存为 0 时显示售罄并禁止加购；Store 还会再次检查实际数量与库存。
            Button(this.product.stock === 0 ? '暂时售罄' : '加入购物车')
              .enabled(this.product.stock > 0)
              // 点击事件交给 run，内层 async 回调描述完整操作；忙时 run 忽略重复点击。
              .onClick(() => this.task.run(async () => {
                // 开始新一次操作时清除旧成功提示，避免本次失败却仍看到上次成功。
                this.message = '';
                // addCart 是追加本次数量；若购物车已有同商品，Store 会合并并校验总数量。
                await shop.addCart(this.product.id, this.quantity);
                // 只有 await 正常完成才执行这一行；出错会跳到 PageTask 的错误处理。
                this.message = '已加入购物车，可返回主页面结算。';
              }))
            // 三元表达式根据 favorite 决定文案；toggleFavorite 在数据库中添加或删除收藏。
            Button(this.favorite ? '取消收藏' : '收藏商品')
              .onClick(() => this.task.run(async () => {
                await shop.toggleFavorite(this.product.id);
                // 写入完成后重新读取真实收藏状态，使界面与持久化结果一致。
                this.favorite = await shop.isFavorite(this.product.id);
              }))
            // 非空字符串为真时显示成功信息；错误信息由上方 Feedback 负责。
            if (this.message) { Text(this.message) }
            // 把同一商品 id 传给评价页；返回本页又会触发 onPageShow 刷新。
            Button('查看商品评价')
              .onClick(() => this.task.open('pages/ReviewsPage', this.product.id))
            if (this.similar.length > 0) {
              Divider()
              Text('同类商品').fontSize(18).fontWeight(FontWeight.Medium).width('100%')
              ForEach(this.similar, (other: Product) => {
                Row({ space: 12 }) {
                  Text(other.name).layoutWeight(1)
                  Text(money(other.price)).fontColor('#125EED')
                  Text('›').fontSize(22)
                }.width('100%').padding(12).backgroundColor('#F3F4F5').borderRadius(10)
                  .onClick(() => this.task.open('pages/ProductDetailPage', other.id))
              }, (other: Product) => JSON.stringify(other))
            }
          // 父容器统一禁止内部交互，避免每个按钮重复判断 task.busy。
          }.width('100%').enabled(!this.task.busy)
        // 滚动内容占据标题和反馈之外的剩余高度。
        }.layoutWeight(1).width('100%')
      }
    }.padding(16).width('100%').height('100%')
  }
}
