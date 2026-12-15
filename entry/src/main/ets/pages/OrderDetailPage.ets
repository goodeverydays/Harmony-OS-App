/**
 * 订单详情页：展示下单快照，完成取消、模拟支付、确认收货及购买评价入口。
 * 进入路径：订单列表“查看订单”，或结算创建订单成功后跳转；路由参数 id 是订单主键。
 * 依赖关系：Store 查询和修改当前用户订单；Models 定义 Order、OrderItem、IdParams 及金额格式；
 * PageTask 统一处理异步工作，components/ReviewForm.ets 中的 ReviewForm 完成单条订单明细的评价提交。
 * 教学重点：路由参数运行时校验、异步步骤顺序、状态控制 UI、子组件通过回调通知父组件。
 * 订单保存的是下单时的商品与地址快照，后续商品目录或个人地址变化不会改写旧订单。
 * 支付和发货均为本地教学模拟：待付款 → 待收货 → 已完成；待付款也可转为已取消。
 */
// router 读取上一个页面传来的参数；公共 PageTitle 内部负责返回。
import { router } from '@kit.ArkUI';
import { IdParams, Order, OrderEvent, OrderItem, money } from '../util/Models';
// shop 是 Store.ets 导出的 ShopStore 共享实例；shop.xxx() 调用的是这个实例的方法。
import { shop } from '../util/Store';
// PageTask 是 util 中管理任务的类；Feedback、PageTitle 是 CommonUI.ets 导出的 UI 组件。
import { PageTask } from '../util/PageTask';
import { Feedback, PageTitle } from '../components/CommonUI';
// 跨目录复用评价表单：订单页决定何时能显示，表单负责收集输入并调用 Store 提交。
import { ReviewForm } from '../components/ReviewForm';

// 独立路由页面使用 @Entry；@Component 声明可参与 ArkUI 状态更新的自定义组件。
@Entry
@Component
struct OrderDetailPage {
  // 详情页自己的异步控制器，用于读取、修改状态及在评价完成后刷新。
  // 每个评价表单另外持有自己的任务状态，避免输入草稿相互影响。
  @State task: PageTask = new PageTask();
  // 订单头包含订单号、总价、状态和收货快照；先用 id 为 0 的对象满足完整类型。
  // 读取成功赋予真实 id 后才展示详情，避免把初始占位值当作真实订单。
  @State orderData: Order = {
    id: 0, orderNo: '', total: 0, status: '', recipient: '', phone: '', address: '', createdAt: 0
  };
  // 订单明细数组：每项包含下单商品名称、单价、数量及是否已评价等数据。
  @State items: OrderItem[] = [];
  @State events: OrderEvent[] = [];

  // 首次进入和再次显示时都读取。refresh 会在忙碌期间记录请求，任务结束后补做。
  // 箭头函数使 this.load 保持当前页面上下文，避免普通函数回调中的 this 指向变化。
  onPageShow(): void { this.task.refresh(() => this.load()); }

  // 原始加载流程：校验路由 id → 读取订单头 → 读取订单明细。
  // 外层通过 task.refresh/run 托管异常；此方法只描述步骤，不再嵌套 run。
  async load(): Promise<void> {
    // as IdParams 是编译时类型断言，不会自动检查运行时数据，所以仍需要下面的判断。
    const params = router.getParams() as IdParams;
    // 先判断对象是否存在，再检查 id 为正整数；|| 短路求值避免访问空对象属性。
    if (!params || !Number.isInteger(params.id) || params.id <= 0) {
      // 抛出异常会终止本次加载，外层 PageTask 捕获后交给 Feedback 显示。
      throw new Error('订单参数无效');
    }
    // Store 按当前登录用户查询，不能仅凭其他人的订单 id 访问其订单。
    this.orderData = await shop.order(params.id);
    // 两个 await 按顺序执行；读取完成后 @State 数组赋值驱动明细更新。
    this.items = await shop.orderItems(params.id);
    this.events = await shop.timeline(params.id);
  }

  // 参数 action 由本页三个操作按钮传入：取消、付款、收货。
  // 用一个方法汇总共同步骤：按动作调用 Store，成功后直接 await load 刷新状态。
  // 每个写操作由按钮外层 task.run 管理，Store 再检查订单归属与允许的状态转换。
  async updateOrder(action: string): Promise<void> {
    // 只有取消操作需要二次确认；付款和收货按钮会直接进入对应业务步骤。
    if (action === '取消') {
      // await 等待确认框返回。buttons 数组的第 0 项为保留，第 1 项为确认取消。
      const choice = await this.getUIContext().getPromptAction().showDialog({
        title: '取消订单', message: '取消后订单商品将恢复库存。是否继续？',
        buttons: [{ text: '保留订单', color: '#666666' }, { text: '取消订单', color: '#CC3333' }]
      });
      // 选择保留就提前结束，不写数据库；task.run 仍会正常结束并恢复可操作状态。
      if (choice.index !== 1) { return; }
      // Store 只允许取消待付款订单。取消后该订单不再占用可售库存。
      // 本项目库存由静态初始库存减去未取消订单数量计算，并非直接修改商品表。
      await shop.cancelOrder(this.orderData.id);
    } else if (action === '付款') {
      // 本地模拟支付：只把待付款订单变为待收货，不涉及真实支付接口或资金扣款。
      await shop.payOrder(this.orderData.id);
    } else {
      // 此分支由“收货”按钮使用；Store 只允许待收货转为已完成，随后才能提交评价。
      await shop.receiveOrder(this.orderData.id);
    }
    // 直接复用原始 load，确保写入与刷新属于同一次任务；不要在这里嵌套 task.run。
    await this.load();
  }

  // 界面由订单状态决定可用操作，展示层控制入口，数据层负责最终权限校验。
  build() {
    Column({ space: 12 }) {
      // 任务期间禁用标题返回按钮，防止修改操作未完成就离开当前页。
      PageTitle({ title: '订单详情', disabled: this.task.busy })
      // 加载和错误提示位于详情内容之外；重试回调安排重新读取，不立即在 build 中执行。
      Feedback({ task: this.task, retry: () => this.task.refresh(() => this.load()) })
      // 刷新时保留明细组件，其他商品尚未提交的评价草稿可继续编辑。
      // 只根据是否已有真实订单决定详情是否存在，不用 busy 条件销毁已有组件。
      // 这样某条评价提交引发刷新时，其余未提交表单的 @State 草稿仍有机会保持。
      if (this.orderData.id > 0) {
        // 订单头、明细、总价和操作按钮置于一个滚动区域，适应多商品订单。
        Scroll() {
          Column({ space: 12 }) {
            // 订单头区域展示持久化的订单编号、状态和创建时间。
            Text(`订单号 ${this.orderData.orderNo}`)
            Text(`订单状态 ${this.orderData.status}`).fontSize(18)
            Divider()
            Text('订单进度').fontSize(18).fontWeight(FontWeight.Medium)
            ForEach(this.events, (event: OrderEvent) => {
              Row({ space: 8 }) {
                Text('●').fontColor('#125EED').fontSize(12)
                Column({ space: 4 }) {
                  Text(event.label).fontSize(16)
                  Text(new Date(event.occurredAt).toLocaleString()).fontSize(13).fontColor('#707070')
                }.alignItems(HorizontalAlign.Start)
              }
            }, (event: OrderEvent) => event.label)
            if (this.orderData.status !== '待付款' &&
              this.events.length < (this.orderData.status === '已完成' ? 3 : 2)) {
              Text('历史订单的部分状态时间未记录').fontSize(14)
            }
            Divider()
            Text('下单时的收货信息').fontSize(18).fontWeight(FontWeight.Medium)
            // 收货信息直接来自订单快照，不再查询地址簿，因此修改/删除地址不会影响此处。
            Text(`${this.orderData.recipient}  ${this.orderData.phone}`)
            Text(this.orderData.address)
            Divider()
            // 明细区逐项展示下单快照。item.id 是订单明细 id，与商品 id 不同。
            ForEach(this.items, (item: OrderItem) => {
              Column({ space: 8 }) {
                Text(item.name).fontSize(18)
                // 先按整数单价 × 数量计算小计，再用 money 格式化，避免在展示金额文本上做计算。
                Text(`${money(item.price)} × ${item.quantity} = ${money(item.price * item.quantity)}`)
                // 只有收货完成才显示评价区；待付款、待收货和已取消状态不提供评价入口。
                if (this.orderData.status === '已完成') {
                  // reviewed 来自数据库查询：一条订单明细只能评价一次，成功后改为“已评价”。
                  if (item.reviewed) {
                    Text('已评价')
                  } else {
                    // 将这一项作为 @Prop 数据传给子表单，并传入“保存成功”的回调。
                    // 子组件调用 onSaved 后，父页使用 refresh 读取最新 reviewed 标志；忙时也不会丢失请求。
                    // 回调只通知父页刷新，不把子组件的输入草稿作为父页状态保存。
                    ReviewForm({ item: item, onSaved: () => this.task.refresh(() => this.load()) })
                  }
                }
                Divider()
              }.width('100%').alignItems(HorizontalAlign.Start)
            // 列表标识包含明细全部字段。未变化项的标识保持不变，可继续复用表单与草稿；
            // 某项 reviewed 改变时只更新该项，使其从输入表单切换为“已评价”。
            }, (item: OrderItem) => JSON.stringify(item))
            // 总价取自下单时保存的订单头，与各明细的小计对应，不随商品当前价格变化。
            Text(`订单合计 ${money(this.orderData.total)}`).fontSize(20)
            // 操作区按状态显示按钮。字符串应与 Store 中的状态值保持一致。
            if (this.orderData.status === '待付款') {
              Text('教学模拟支付，确认后订单将进入待收货状态。').fontSize(14)
              // 点击时执行箭头回调，传入动作后由 task.run 统一捕错与防重复；不是构建时就支付。
              Button('确认模拟支付').onClick(() => this.task.run(() => this.updateOrder('付款')))
              Button('取消订单').onClick(() => this.task.run(() => this.updateOrder('取消')))
            } else if (this.orderData.status === '待收货') {
              // 支付后进入待收货；确认收货后成为已完成，不再显示状态操作按钮。
              Text('本地演示订单已模拟发货。').fontSize(14)
              Button('确认收货').onClick(() => this.task.run(() => this.updateOrder('收货')))
            }
          // 整个详情操作区随父任务统一禁用；Feedback 在区域外，始终能显示等待与错误信息。
          }.width('100%').alignItems(HorizontalAlign.Start).enabled(!this.task.busy)
        }.layoutWeight(1).width('100%')
      }
    }.padding(16).width('100%').height('100%')
  }
}
