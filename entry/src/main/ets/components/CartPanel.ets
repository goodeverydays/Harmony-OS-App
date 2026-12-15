/**
 * 购物车标签页：读取当前用户的购物车，处理勾选、数量、删除和去结算。
 *
 * 入口：pages/HomePage.ets 把本组件放入“购物车”标签，并传入 refresh 通知刷新。
 * 分工：CartPanel 管理数据和业务操作；CartItem.ets 展示一条商品并发出回调；
 * util/CartCalculator.ets 计算已选件数与金额；Store.ets 负责数据库读写；CheckoutPage.ets 负责确认订单。
 *
 * 关键数据流：父组件传 item → 子组件触发回调 → 父组件调用 shop 写库 → 重新读取 items。
 * 不让子组件直接修改父数据或操作数据库，便于看清“显示”和“保存”的职责。
 * Store 返回的 CartItemData 是购物车记录与静态商品目录、可售库存组合后的展示对象。
 */
// import 关联业务层、共享模型、公共界面和同目录的条目组件、util 中的纯计算函数。
import { shop } from '../util/Store';
// CartItemData 是模型 CartItem 的本地别名，用来与 CartItem 界面组件区分；并未创建新类型。
import { CartItem as CartItemData, money } from '../util/Models';
import { PageTask } from '../util/PageTask';
import { Feedback } from './CommonUI';
import { CartItem } from './CartItem';
import { canCheckout, getSelectedCount, getSelectedTotal } from '../util/CartCalculator';

// 本组件被 HomePage 引用，所以需要 export；没有 @Entry，不是独立路由页面。
@Component
export struct CartPanel {
  // @Prop 从父 HomePage 单向接收数值；@Watch 在数值变化时调用 reload。
  // refresh 只是通知信号，父页面每次显示或切换标签会递增它，并非购物车数量。
  @Prop @Watch('reload') refresh: number = 0;
  // @State 配合 PageTask 的 @Observed，让 busy/error 的变化更新按钮状态和错误反馈。
  @State task: PageTask = new PageTask();
  // 当前用户的购物车列表。CartItemData[] 表示元素必须符合 CartItemData 类型的数组。
  @State items: CartItemData[] = [];

  // 初次创建组件时加载。该子组件不使用页面级 onPageShow，返回页面后的刷新由 HomePage 通知。
  aboutToAppear(): void { this.reload(); }
  // 箭头函数让 this 仍指向当前组件；refresh 会在忙碌时保留最后一次读取请求。
  reload(): void { this.task.refresh(() => this.load()); }
  // 原始读取函数只负责赋值；await 等待 Store 完成，异常和 busy 由外层 PageTask 管理。
  // 所有写操作也复用这个 load，不能在内部再次 task.run，否则会被忙碌保护挡住。
  async load(): Promise<void> { this.items = await shop.cart(); }

  // 写入成功后重新读取，勾选、数量和金额一起更新。
  // productId 是商品编号；quantity 是期望保存的最终数量，传 0 表示删除该购物车项。
  // async 返回 Promise<void>，调用者通过 await/任务包装等待写入与刷新全部完成。
  async changeQuantity(productId: number, quantity: number): Promise<void> {
    // 先保存，再读取：若保存失败，await 抛错，不继续执行后面的刷新。
    await shop.setQuantity(productId, quantity);
    await this.load();
  }

  // selected 是 Checkbox 传出的布尔值；勾选状态也存入数据库，返回页面后可以恢复。
  async selectItem(productId: number, selected: boolean): Promise<void> {
    // 保存后读取新数组，让条目勾选、底部已选件数和金额使用同一份数据。
    await shop.selectCart(productId, selected);
    await this.load();
  }

  allSelected(): boolean {
    return this.items.length > 0 && this.items.every((item: CartItemData) => item.selected);
  }

  async toggleAll(): Promise<void> {
    await shop.selectAllCart(!this.allSelected());
    await this.load();
  }

  async deleteSelected(): Promise<void> {
    const ids = this.items.filter((item: CartItemData) => item.selected)
      .map((item: CartItemData) => item.productId);
    if (ids.length === 0) { return; }
    const choice = await this.getUIContext().getPromptAction().showDialog({
      title: '删除已选商品',
      message: '确定从购物车移除选中的 ' + ids.length + ' 种商品？',
      buttons: [{ text: '保留', color: '#666666' }, { text: '删除', color: '#CC3333' }]
    });
    if (choice.index !== 1) { return; }
    await shop.deleteSelectedCart(ids);
    await this.load();
  }

  build() {
    Column({ space: 12 }) {
      Text('购物车').fontSize(24)
      // 将本页 task 交给 Feedback；发生错误时，重试回调会重新读取购物车。
      Feedback({ task: this.task, retry: () => this.reload() })
      // 内层容器统一受 busy 控制；外层 Feedback 仍能显示处理进度和错误信息。
      Column({ space: 12 }) {
        // 等待读取结束后再判断空购物车，避免刚进入时显示空状态。
        if (!this.task.busy && this.items.length === 0) { Text('购物车为空，请到商品页添加商品。') }
        if (this.items.length > 0) {
          Row() {
            Button(this.allSelected() ? '取消全选' : '全选')
              .onClick(() => this.task.run(() => this.toggleAll()))
            Blank()
            Button('删除已选').fontColor('#B12727').backgroundColor('#FDECEC')
              .enabled(this.items.some((item: CartItemData) => item.selected))
              .onClick(() => this.task.run(() => this.deleteSelected()))
          }.width('100%')
        }
        List({ space: 12 }) {
          ForEach(this.items, (item: CartItemData) => {
            ListItem() {
              // 对象形式传参：item 提供显示数据，下面三个函数提供事件处理方式。
              // 回调闭包记住本次循环的 item.productId，所以点击不同条目会操作不同商品。
              CartItem({
                item: item,
                // 只有商品名称触发 onOpen；open 统一传路由 id，并处理导航错误。
                onOpen: () => this.task.open('pages/ProductDetailPage', item.productId),
                // 子组件只传新的勾选值，父组件补上商品编号，再通过 run 防止重复写入。
                onSelect: (selected: boolean) => this.task.run(() => this.selectItem(item.productId, selected)),
                // 加、减、删除共用数量回调：子组件决定目标数量，父组件负责持久化。
                onQuantity: (quantity: number) => this.task.run(() => this.changeQuantity(item.productId, quantity))
              })
            }
          // key 包含条目的字段内容；重新读取的数量/勾选/库存有变化时可正确更新条目。
          }, (item: CartItemData) => JSON.stringify(item))
        // 列表占剩余高度，底部汇总和结算按钮留在滚动列表之外。
        }.width('100%').layoutWeight(1)
        // 两个纯函数都只汇总 selected=true 的条目；金额按整数分累计，money 仅负责显示。
        Text('已选 ' + getSelectedCount(this.items) + ' 件，合计 ' + money(getSelectedTotal(this.items)))
        if (this.items.some((item: CartItemData) => item.selected) && !canCheckout(this.items)) {
          Text('请调整数量，或取消勾选库存不足、已下架的商品。').fontColor('#B12727').fontSize(14)
        }
        Button('去结算').width('100%').enabled(canCheckout(this.items))
          // 此处只跳转，不创建订单；地址选择与正式下单由 CheckoutPage 完成。
          .onClick(() => this.task.open('pages/CheckoutPage'))
      // 执行写入或刷新期间禁用整个操作区域，避免数量、勾选和导航交错执行。
      }.width('100%').layoutWeight(1).enabled(!this.task.busy)
    }.width('100%').height('100%').padding(16)
  }
}
