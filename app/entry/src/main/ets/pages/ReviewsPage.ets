/**
 * 商品评价页：展示某个商品已有的购买评价，并支持按最新或最高评分排序。
 * 进入路径：ProductDetailPage 商品详情 → 查看评价；路由参数 id 表示商品 id。
 * 依赖关系：Store 读取商品名称与公开评价；ReviewItem.ets 展示单条评价；
 * ReviewSorter.ets 的 handleSort 生成排序结果；PageTask、Feedback、PageTitle 提供通用页面能力。
 * 教学重点：路由参数校验、async/await、页面状态、父子组件传参以及纯函数排序。
 * 本页只负责浏览；评价必须从已完成订单的详情页提交，由 Store 验证购买关系和权限。
 * 商品评价展示该商品的所有购买者评价，与仅查询本人地址、收藏、订单的规则不同。
 */
// ArkUI 的 router 用于接收商品详情传来的 id；IdParams 是约定的参数结构。
import { router } from '@kit.ArkUI';
import { IdParams, Review } from '../util/Models';
// shop 是 Store.ets 导出的 ShopStore 共享实例；shop.xxx() 调用的是这个实例的方法。
import { shop } from '../util/Store';
// PageTask 是 util 中管理任务的类；Feedback、PageTitle 是 CommonUI.ets 导出的 UI 组件。
import { PageTask } from '../util/PageTask';
import { Feedback, PageTitle } from '../components/CommonUI';
// 将单条评价布局拆到 components/ReviewItem.ets，页面只关心读取、排序与列表组织。
import { ReviewItem } from '../components/ReviewItem';
// 排序逻辑放在普通函数中，不依赖组件状态，也不直接访问数据库。
import { handleSort } from '../util/ReviewSorter';

// @Entry 将组件声明为路由页，@Component 使其使用 ArkUI 的声明式布局与状态更新。
@Entry
@Component
struct ReviewsPage {
  // 异步任务状态：refresh 管理加载，Feedback 读取 busy、error 并展示。
  @State task: PageTask = new PageTask();
  // 当前商品名称，读取成功后显示在评价列表上方，说明正在查看哪件商品。
  @State productName: string = '';
  // 保存 Store 读取的原始评价数组；排序时不会直接改变这个数组。
  @State reviews: Review[] = [];
  // 排序选项用数字索引表示：0 为最新，1 为评分最高，与 Select 选项的排列一致。
  @State sortType: number = 0;

  // 页面每次显示都刷新，确保返回时可以看到刚产生的新评价。
  // refresh 接收异步回调；若正在执行其他任务，会记住刷新请求并在任务结束后补做。
  onPageShow(): void { this.task.refresh(() => this.load()); }

  // 加载步骤：读取并验证商品 id → 读取商品名称 → 读取该商品评价。
  // 这是原始业务方法，不再调用 task.run；外层 refresh 负责异常、等待状态与刷新调度。
  async load(): Promise<void> {
    // as 只作类型断言，不会自动保证传入值正确，所以接下来仍检查参数的实际内容。
    const params = router.getParams() as IdParams;
    // 参数必须存在，id 必须是大于 0 的整数；|| 短路求值保证对象不存在时不会继续访问属性。
    if (!params || !Number.isInteger(params.id) || params.id <= 0) {
      // 无效参数抛出异常，阻止后续查询；PageTask 捕获后由 Feedback 显示。
      throw new Error('商品参数无效，请从商品详情进入评价页');
    }
    // await 等待 Promise 完成；括号使我们先取得 Product 对象，再读取其 name 字段。
    this.productName = (await shop.product(params.id)).name;
    // Store 关联评价、订单明细及用户等数据，返回此商品的购买评价和作者名称。
    // 赋给 @State 后，评价数量和列表都会按新数据更新。
    this.reviews = await shop.reviews(params.id);
  }

  // build 通过当前状态描述页面；排序变化只重新组织已有数据，不需要再请求数据库。
  build() {
    Column({ space: 12 }) {
      // 公共标题内置返回按钮；任务忙时禁用，避免加载中重复导航。
      PageTitle({ title: '商品评价', disabled: this.task.busy })
      // 将重试动作作为回调传入；点击后才刷新，箭头函数中的 this 保持为本页面实例。
      Feedback({ task: this.task, retry: () => this.task.refresh(() => this.load()) })
      Text(this.productName).fontSize(18)
      // 向用户交代评价入口和前提，购买权限仍由 Store 验证，不能只依靠页面提示限制。
      Text('完成订单收货后，可在订单详情中发表评价。').fontSize(14)
      // 排序控件：selected 控制选中索引，value 控制显示文字，两者都根据同一个 sortType 计算。
      Select([{ value: '最新评价' }, { value: '评分最高' }])
        .selected(this.sortType).value(this.sortType === 0 ? '最新评价' : '评分最高')
        // 用户选择后只修改 @State 的选项索引，列表会用新的 sortType 再调用 handleSort。
        .onSelect((index: number) => { this.sortType = index; })
      // 初次读取期间暂不显示总数，避免把数组初始值误解释成数据库没有评价。
      if (!this.task.busy) {
        Text(this.reviews.length === 0 ? '这件商品还没有评价' : `共 ${this.reviews.length} 条评价`)
      }
      // 评价列表可滚动；每一项用 ListItem 包住复用的 ReviewItem 组件。
      List({ space: 12 }) {
        // handleSort 返回排序后的新数组；review 是遍历到的单条评价，不会在此写数据库。
        ForEach(handleSort(this.sortType, this.reviews), (review: Review) => {
          ListItem() {
            // 父页面把 review 传给 ReviewItem 的 @Prop 字段，子组件负责显示，数据流由父向子。
            ReviewItem({ review: review })
          }
        // 序列化评价作为列表标识，包含 id 与展示内容；记录变化时更新对应组件。
        // 仅切换排序时，同一评价的标识不变，可按新顺序复用已有行。
        }, (review: Review) => JSON.stringify(review))
      // 列表占用标题、排序和提示之外的剩余高度，避免长评价把整个页面撑出屏幕。
      }.layoutWeight(1).width('100%')
    }.padding(16).width('100%').height('100%')
  }
}
