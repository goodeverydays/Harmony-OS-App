/**
 * 确认订单页面：选择收货地址，核对已勾选的购物车商品，提交后进入订单详情。
 *
 * 入口：CartPanel.ets 的“去结算”；地址管理跳到 pages/AddressPage.ets，
 * 下单成功后替换为 pages/OrderDetailPage.ets，并通过路由参数传递新订单 id。
 * Store.ets 负责读取当前用户的数据和事务下单；CartCalculator.ets 只计算界面上的合计。
 * PageTask.ets 统一管理异步操作、错误反馈和重复点击，页面只描述业务步骤。
 *
 * 主流程：显示页面 → 读取已选商品和地址 → 优先选默认地址 → 确认并创建订单 → 跳转详情。
 * 注意：这是确认界面，正式下单仍由 Store 重新校验地址、下架状态和库存，不能只信界面数据。
 */
// 导入数据服务、模型、公共组件以及util/CartCalculator.ets 的金额计算函数，分开处理读写、显示和计算。
import { shop } from '../util/Store';
import { Address, CartItem, money } from '../util/Models';
import { PageTask } from '../util/PageTask';
import { Feedback, PageTitle } from '../components/CommonUI';
import { canCheckout, getSelectedTotal } from '../util/CartCalculator';

// 带 @Entry 的页面入口可以接收页面级 onPageShow；@Component 提供声明式界面能力。
@Entry
@Component
struct CheckoutPage {
  // 本页任务状态：busy 禁止重复操作，error 供 Feedback 显示，避免每个事件重复 try/catch。
  @State task: PageTask = new PageTask();
  // 只保存购物车中已勾选的条目；未勾选商品不会显示在本次确认清单里。
  @State items: CartItem[] = [];
  // 当前用户的地址列表；从地址管理返回后重新读取，反映新增、修改或删除。
  @State addresses: Address[] = [];
  // 当前选择的地址主键，0 表示尚未选择有效地址；它与列表中的 address.id 对应。
  @State addressId: number = 0;
  // 记录本页面实例已成功创建的订单编号；0 表示还没创建，不是数据库中的合法订单编号。
  // 用于区分“创建订单失败”和“订单已创建但跳转失败”，避免后者重试时再次下单。
  @State createdOrderId: number = 0;

  // 首次显示及从地址管理返回都要刷新；refresh 忙时保留最后一次请求，稍后补做。
  // 箭头函数把读取动作交给 PageTask，同时保留当前页面 this。
  onPageShow(): void { this.task.refresh(() => this.load()); }

  // async/await 按顺序完成两次查询；Promise<void> 表示通过状态赋值更新页面而非返回数据。
  // 此函数仅描述读取步骤，由生命周期和重试按钮在外层统一调度。
  async load(): Promise<void> {
    // 先 await 得到完整购物车数组，再 filter 保留 selected=true 的条目；原始数组不被修改。
    this.items = (await shop.cart()).filter((item: CartItem) => item.selected);
    // 地址数据来自关系数据库；商品基础信息则由 Store 把静态目录与购物车记录组合而来。
    this.addresses = await shop.addresses();
    // some 检查当前选择是否仍在列表中。原选择有效就保留，避免每次刷新都强制改成默认地址。
    // 第一次进入、原地址被删除等情况下找不到原 id，才执行下面的自动选择。
    if (!this.addresses.some((address: Address) => address.id === this.addressId)) {
      // find 返回第一条默认地址，找不到则是 undefined；?? 只在左侧为 null/undefined 时取右侧。
      // 因此优先默认地址，其次列表第一项；列表为空时 preferred 仍为 undefined。
      const preferred = this.addresses.find((address: Address) => address.isDefault) ?? this.addresses[0];
      // ?. 是可选链：对象不存在时不读取 id；再用 ?? 0 把“无地址”统一表示为 0。
      this.addressId = preferred?.id ?? 0;
    }
  }

  // 提交由按钮的 task.run 包装，运行期间重复点击不会再次执行这段业务。
  async submit(): Promise<void> {
    // 创建成功后记住订单 ID，跳转失败重试时直接打开已有订单。
    // await 成功返回编号后才给 createdOrderId 赋值；创建失败则仍为 0，允许修正后重试。
    // Store 在一个事务内校验并写订单、订单明细与成交快照，同时清除已选购物车记录。
    if (this.createdOrderId === 0) { this.createdOrderId = await shop.createOrder(this.addressId, this.items); }
    // replaceUrl 用订单详情替换当前确认页，正常返回不会再次回到本次确认界面。
    // 若这里只是导航失败，PageTask 显示错误但保留已创建的 id，下次提交仅重试打开同一订单。
    // 该保护只针对本页面实例中的重试；不是跨进程、跨设备的全局幂等方案。
    await this.getUIContext().getRouter().replaceUrl({
      // params 是传给目标页面的对象；订单详情通过 id 查询刚才创建的订单。
      url: 'pages/OrderDetailPage', params: { id: this.createdOrderId }
    });
  }

  // 外层是标题和反馈；内层把可滚动的地址/商品与底部合计/提交按钮分开。
  build() {
    Column({ space: 12 }) {
      // 标题组件复用返回按钮，忙碌期间禁用，防止按钮连续触发导航。
      PageTitle({ title: '确认订单', disabled: this.task.busy })
      // 这里的“重试”重新读取页面数据；已创建订单的导航重试使用底部“查看已创建订单”。
      Feedback({ task: this.task, retry: () => this.task.refresh(() => this.load()) })
      // 此容器在 task.busy 时统一禁用，既防重复提交，也防提交途中切换地址。
      Column({ space: 12 }) {
        // 地址和商品可能有多项，放在 Scroll 中；合计和提交按钮位于滚动区域外。
        Scroll() {
          Column({ space: 12 }) {
            // 地址选择区域：展示联系信息，用按钮选择已有地址，不在此处编辑地址内容。
            Text('收货地址').fontSize(18)
            // 查询结束仍无地址才提示添加，之后通过“管理收货地址”进入维护页面。
            if (!this.task.busy && this.addresses.length === 0) { Text('请先添加收货地址。') }
            // ForEach 为每个地址生成一组内容；回调里的 address 表示当前这一项。
            ForEach(this.addresses, (address: Address) => {
              Column({ space: 4 }) {
                Text(address.recipient + '  ' + address.phone)
                Text(address.detail)
                // 三元表达式显示选中状态；点击只修改本次订单的地址选择，不更改数据库默认地址。
                Button(this.addressId === address.id ? '已选中此地址' : '使用此地址')
                  // 闭包记住当前地址，用户点击哪一项，就把那一项的 id 保存到 @State。
                  .onClick(() => { this.addressId = address.id; })
              }.width('100%').padding(8).backgroundColor('#F3F4F5')
            // 对小列表用整项字段生成 key，地址内容更新后会显示新记录。
            }, (address: Address) => JSON.stringify(address))
            // open 通过 pushUrl 进入地址管理；返回本页触发 onPageShow，重新验证原选择是否存在。
            Button('管理收货地址').onClick(() => this.task.open('pages/AddressPage'))
            // 分隔地址选择与商品清单，便于按“送到哪里、购买什么”的顺序核对。
            Divider()
            Text('订单商品').fontSize(18)
            // 无已选商品时提示返回购物车；正常新订单不允许提交空清单。
            if (!this.task.busy && this.items.length === 0) { Text('没有选中的商品，请返回购物车。') }
            // 清单只读，不在确认页改数量；数量和勾选由购物车页统一维护。
            ForEach(this.items, (item: CartItem) => {
              // 静态目录删除商品后，旧购物车仍保留占位条目；提示用户返回处理，并禁用新下单。
              if (item.delisted) {
                Text(item.name + '：请返回购物车移除此商品。').fontColor(Color.Red)
              } else {
                // 商品小计仍用整数分做乘法；money 只在最后一步把分转换为显示金额。
                Text(item.name + ' × ' + item.quantity + '  ' + money(item.price * item.quantity))
              }
            // 商品字段变化时 key 同步变化，避免刷新后条目仍展示旧价格或数量。
            }, (item: CartItem) => JSON.stringify(item))
          }.width('100%')
        }.layoutWeight(1).width('100%')
        // 复用购物车金额函数；items 已被筛为已选项，但函数仍保留 selected 检查。
        if (this.items.length > 0 && !canCheckout(this.items)) {
          Text('商品或库存已变化，请返回购物车调整。').fontColor('#B12727')
        }
        Text('合计 ' + money(getSelectedTotal(this.items))).fontSize(20)
        // 已有订单时按钮改为“查看已创建订单”，即使清单已被下单清空，也可再次尝试跳转。
        // 首次下单要求有效的地址和可结算的勾选商品。
        Button(this.createdOrderId > 0 ? '查看已创建订单' : '提交订单')
          .enabled(this.createdOrderId > 0 || (this.addressId > 0 && canCheckout(this.items)))
          // 箭头回调把完整 submit 交给 run；提交函数内部不再嵌套 run，避免被 busy 守卫跳过。
          .width('100%').onClick(() => this.task.run(() => this.submit()))
      // layoutWeight 让内层占用剩余高度；统一 enabled 控制地址和提交区域的交互。
      }.width('100%').layoutWeight(1).enabled(!this.task.busy)
    }.width('100%').height('100%').padding(16)
  }
}
