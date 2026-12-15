/**
 * 订单列表组件：展示当前账号的订单，并按订单状态筛选、进入订单详情。
 * 进入路径：HomePage 页的“订单”标签；由 HomePage 引入此组件并传递 refresh 刷新计数。
 * 依赖关系：Store 查询当前用户订单；Models 提供 Order 类型与 money 金额格式化；
 * PageTask 统一安排刷新和导航，Feedback 展示加载状态、异常与重试。
 * 教学重点：@Prop + @Watch 接收父级通知、@State 保存列表、filter 生成展示子集。
 * 状态顺序：待付款 → 待收货 → 已完成；待付款订单也可取消，成为已取消。
 * 本页只负责查询和展示；支付、收货、取消等操作在 OrderDetailPage 中完成。
 */
import { Order, money } from '../util/Models';
// shop 是 Store.ets 导出的 ShopStore 共享实例；shop.xxx() 调用的是这个实例的方法。
import { shop } from '../util/Store';
// PageTask 是 util 中管理任务的类；Feedback 是 CommonUI.ets 导出的 UI 组件。
import { PageTask } from '../util/PageTask';
import { Feedback } from './CommonUI';

// export 使首页可以导入 OrdersPanel；这是首页内的自定义组件，不声明独立路由入口 @Entry。
@Component
export struct OrdersPanel {
  // refresh 由父组件单向传入，用计数值变化通知子组件重新读取。
  // @Watch 的字符串对应本组件方法名；通知发生时会调用 onRefresh，而无需子组件猜测路由状态。
  @Prop @Watch('onRefresh') refresh: number = 0;
  // 保存忙碌与错误状态；PageTask 是可观察对象，Feedback 与按钮会响应内部字段变化。
  @State task: PageTask = new PageTask();
  // 保存数据库返回的完整订单列表，限定为当前登录账号，用户隔离由 Store 查询条件负责。
  @State orderList: Order[] = [];
  // 当前筛选状态仅影响展示，不修改订单记录；默认“全部”显示所有状态。
  @State filter: string = '全部';

  // 首次创建组件时主动读取。后续父级 refresh 改变时，则由 @Watch 再调用 onRefresh。
  aboutToAppear(): void { this.onRefresh(); }
  // 生命周期/父级通知统一用 refresh；如果已有任务未结束，会在结束后补做最后一次刷新。
  // 箭头函数保留组件的 this，并把 load 作为延后执行的工作传入。
  onRefresh(): void { this.task.refresh(() => this.load()); }

  // 原始异步读取步骤：await 等待 Store 返回，再赋值触发界面更新。
  // 不要在 load 内套 task.run；外层 refresh 已负责 busy 和错误处理。
  async load(): Promise<void> {
    this.orderList = await shop.orders();
  }

  // 返回要展示的数组。Array.filter 会生成新数组，保留满足条件的元素，原列表不变。
  // 这里不访问数据库；改变筛选值即可用已有数据即时切换显示。
  visibleOrders(): Order[] {
    // 回调必须返回布尔值：选择“全部”，或者订单状态等于所选状态时，保留这一项。
    // 左侧 this.filter 是字符串字段，右侧 orderList.filter(...) 是数组方法，两者含义不同。
    return this.orderList.filter((order: Order) => this.filter === '全部' || order.status === this.filter);
  }

  // 首页标签组件不需要返回按钮；列表和筛选器均通过 @State 自动更新。
  build() {
    Column({ space: 12 }) {
      Text('我的订单').fontSize(22)
      // 读取失败时显示错误；retry 的回调复用 onRefresh，不重复编写读取与捕错逻辑。
      Feedback({ task: this.task, retry: () => this.onRefresh() })
      // 下拉选项与订单状态文本一一对应；改变选项只更新本页的筛选字段。
      Select([{ value: '全部' }, { value: '待付款' }, { value: '待收货' }, { value: '已完成' }, { value: '已取消' }])
        // value 绑定当前显示文本。onSelect 提供索引和文字，这里直接使用文字作为筛选条件。
        .value(this.filter).onSelect((index: number, value: string) => { this.filter = value; })
      // 根据筛选后的结果判断空状态；等加载结束再显示，避免出现短暂的误导提示。
      if (!this.task.busy && this.visibleOrders().length === 0) { Text('暂无这类订单') }
      // List 占据余下空间并支持滚动；ForEach 为筛选结果生成多个 ListItem。
      List({ space: 12 }) {
        // 每次界面求值都根据当前 filter 获取展示子集，order 是当前这一行的订单。
        ForEach(this.visibleOrders(), (order: Order) => {
          ListItem() {
            Column({ space: 8 }) {
              Text(`订单 ${order.orderNo}`)
              // 金额始终以整数“分”存储；money 只负责转换显示，不参与业务金额运算。
              Text(`${order.status}  ${money(order.total)}`)
              // createdAt 是毫秒时间戳；Date 转成日期对象，再按系统地区设置生成便于阅读的文本。
              Text(new Date(order.createdAt).toLocaleString()).fontSize(12)
              // open 把当前行的订单主键放到路由参数 id 中；详情页读取并校验该参数。
              // 回调中的 order 来自本次列表迭代，this 通过箭头函数仍指向 OrdersPanel 组件。
              Button('查看订单').onClick(() => this.task.open('pages/OrderDetailPage', order.id))
              Divider()
            }.width('100%').alignItems(HorizontalAlign.Start)
          }
        // 第三个参数用于识别列表项，包含 id、status、total 等内容。
        // 从详情返回后状态发生变化，这一行的标识也会变化，从而显示新的订单状态。
        }, (order: Order) => JSON.stringify(order))
      // layoutWeight 分配剩余高度；忙碌时统一禁用列表内按钮，避免重复导航。
      }.layoutWeight(1).width('100%').enabled(!this.task.busy)
    }.padding(16).width('100%').height('100%')
  }
}
