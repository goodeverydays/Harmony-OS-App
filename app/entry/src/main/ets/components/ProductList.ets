/**
 * 商品标签页：显示商品目录，按关键词和分类筛选，并进入商品详情。
 *
 * 阅读路线：HomePage.ets → ProductList → Store.ets → ProductData.ets / 数据库。
 * HomePage.ets 是带 @Entry 的主页面；本文件只是放在 TabContent 中的子组件。
 * 商品名称、分类、描述、单价和初始库存来自 ProductData.ets 的静态数组，
 * Store 再读取数据库中未取消订单的购买量，算出当前可售库存后交给页面。
 * 因而页面只调用 shop.products()，不直接操作静态目录或编写 SQL。
 *
 * 主流程：初次创建 / 父页面发出刷新通知 → 读取全部商品 → 本地筛选 → 点击商品跳转。
 * 搜索和分类筛选只影响显示结果，不会修改商品数据，也不会每输入一个字就查数据库。
 */
// import 从其他文件导入已导出的成员；shop 是商城共用的数据服务对象。
import { shop } from '../util/Store';
// Product 约束商品对象的字段；money 将整数分转换为用于显示的金额字符串。
import { Product, money } from '../util/Models';
import { getProductCategories } from '../util/ProductData';
// PageTask 集中管理异步任务；Feedback 显示其处理中状态、错误以及重试按钮。
import { PageTask } from '../util/PageTask';
import { Feedback } from './CommonUI';

// @Component 声明自定义组件；export 允许 HomePage.ets 导入并使用 ProductList。
@Component
export struct ProductList {
  // @Prop 接收父组件传入的单向数据；这里的数字不是商品数量，而是刷新通知。
  // HomePage 每次显示、切换标签时递增 refresh；@Watch 检测到值变化后调用 reload。
  @Prop @Watch('reload') refresh: number = 0;
  // @State 保存本组件的界面状态。PageTask 带 @Observed，其 busy/error 变化可被界面观察。
  // 本组件和 Feedback 共用这个 task，因此无需各自维护一套加载与错误状态。
  @State task: PageTask = new PageTask();
  // 搜索输入内容；初始为空，空关键词会匹配所有商品。
  @State keyword: string = '';
  // 当前分类；与关键词一起参与筛选，初始显示所有分类。
  @State category: string = '全部';
  // Product[] 表示商品数组。保存完整查询结果，筛选时不覆盖原数组。
  @State products: Product[] = [];
  // 分类由静态目录自动提取并去重；本次组件使用期间不修改，所以不加 @State。
  categories: string[] = getProductCategories();

  // 组件创建后、首次构建界面前执行，负责初次读数据；重新创建组件时也会再次执行。
  // 本组件不是 @Entry 页面，不能依赖页面级 onPageShow；后续返回刷新由父 HomePage 通知。
  aboutToAppear(): void { this.reload(); }
  // refresh 接收一个稍后执行的函数，而不是立即执行 load 的结果。
  // 箭头函数保留当前组件的 this；若 task 正忙，会记下最新一次刷新并在当前任务结束后执行。
  reload(): void { this.task.refresh(() => this.load()); }
  // async 表示异步函数，Promise<void> 表示等待完成但不向调用者返回业务数据。
  // await 等待读取结果后再赋给 @State products；异常交由外层 PageTask 捕获与显示。
  // load 只写读取步骤，不再调用 task.run，避免在已有任务内部重复进入忙碌检查。
  async load(): Promise<void> { this.products = await shop.products(); }

  // 输入和分类在本地筛选，异步读取只负责更新目录与库存。
  // 返回满足条件的新数组；filter 不修改 products，切换筛选条件后仍能找回完整目录。
  filtered(): Product[] {
    // trim 去掉首尾空白，toLowerCase 统一大小写，便于搜索含英文的商品。
    const word = this.keyword.trim().toLowerCase();
    // 箭头函数对每个 p 返回布尔值：分类符合且名称或描述含关键词，才保留该商品。
    // || 表示“或者”，&& 表示“并且”；includes('') 为 true，因此清空搜索即可恢复结果。
    return this.products.filter((p: Product) => (this.category === '全部' || p.category === this.category)
      && (p.name + ' ' + p.description).toLowerCase().includes(word));
  }

  // build 是声明式界面：描述当前状态应显示什么，状态变化后由 ArkUI 更新相关内容。
  build() {
    // Column 纵向排列：标题 → 操作反馈 → 搜索 → 分类 → 商品列表。space 是子组件间距。
    Column({ space: 12 }) {
      Text('商品商城').fontSize(24)
      // 将同一 task 和重试回调交给公共组件；点击重试会重新读取商品与库存。
      Feedback({ task: this.task, retry: () => this.reload() })
      // text 显示当前状态，onChange 将用户新输入写回状态，形成明确的输入数据流。
      TextInput({ placeholder: '输入关键词搜索商品', text: this.keyword })
        .onChange((value: string) => { this.keyword = value; })
      // 分类横向滚动，避免类别增多时挤在一行；Row 负责横向排列按钮。
      Scroll() {
        Row({ space: 8 }) {
          // ForEach 的第二个参数创建每项界面，第三个参数返回该项的稳定标识。
          ForEach(this.categories, (category: string) => {
            Button(category)
              // 三元表达式 条件 ? 值1 : 值2：当前分类使用选中色，其他分类使用灰色。
              .backgroundColor(this.category === category ? '#1769AA' : '#777777')
              // 回调记住这一轮循环的 category；点击只更改筛选状态，不重新请求数据。
              .onClick(() => { this.category = category; })
          }, (category: string) => category)
        }
      }.scrollable(ScrollDirection.Horizontal).width('100%').height(44)
      // 确认读取结束且没有错误后才提示无结果，避免把“尚未加载”误认为“没有商品”。
      if (!this.task.busy && !this.task.error && this.filtered().length === 0) {
        Text('没有找到商品，请调整关键词或分类。')
      }
      // List 适合展示可滚动的重复条目；只把 filtered() 的结果交给 ForEach。
      List({ space: 12 }) {
        ForEach(this.filtered(), (product: Product) => {
          ListItem() {
            Column({ space: 6 }) {
              Text(product.name).fontSize(18)
              Text(product.category + ' · 库存 ' + product.stock)
              Text(money(product.price)).fontColor(Color.Red)
            // 链式属性依次设置左对齐、宽度、留白与底色，保持布局简单便于阅读。
            }.alignItems(HorizontalAlign.Start).width('100%').padding(12)
            .backgroundColor('#F3F4F5')
            // open 内部统一处理导航异常；商品 id 随路由参数传给 ProductDetailPage。
            .onClick(() => this.task.open('pages/ProductDetailPage', product.id))
          }
        // 小目录把整项序列化为 key；库存等字段变化时 key 也变化，条目能使用新数据。
        }, (product: Product) => JSON.stringify(product))
      // layoutWeight(1) 让列表占用剩余高度；读取或导航期间禁止条目点击，避免重复操作。
      }.layoutWeight(1).width('100%').enabled(!this.task.busy)
    }.width('100%').height('100%').padding(16)
  }
}
