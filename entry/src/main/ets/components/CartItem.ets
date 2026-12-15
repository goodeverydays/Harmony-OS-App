/**
 * 购物车条目组件 CartItem：展示一个商品，并向父组件报告用户想做的操作。
 *
 * 使用者是同目录的 CartPanel.ets；商品数据来自父组件读取的 CartItemData。
 * 本文件只依赖 Models.ets 的模型和 money，不导入 Store，也不直接写数据库。
 * 主流程：接收 item → 渲染名称、勾选、数量 → 触发回调 → 等父组件保存并传回新数据。
 * 学习重点：@Prop 单向传值与函数回调配合，实现“数据向下传，操作向上报”。
 */
// CartItemData 包含商品字段、购买数量和勾选状态；money 把整数分格式化为金额。
// CartItemData 是模型 CartItem 的本地别名，用来与 CartItem 界面组件区分；并未创建新类型。
import { CartItem as CartItemData, money } from '../util/Models';

// 条目通过回调提交勾选和数量变化，页面负责保存并刷新。
// export 使父组件能够导入 CartItem；它是普通子组件，不是带 @Entry 的路由页面。
@Component
export struct CartItem {
  // @Prop 接收父组件传来的条目。这里仅读取字段，不直接给 item.quantity/selected 赋值。
  // 重新读库后，父组件传入新数据，子组件据此更新显示。
  @Prop item: CartItemData;
  // 函数类型 () => void：不接收参数，不返回业务结果；调用它请求父组件打开商品详情。
  // = () => {} 提供默认空函数，父组件没有传入处理函数时也能安全调用。
  onOpen: () => void = () => {};
  // (selected: boolean) => void：把 Checkbox 的新勾选值交给父组件。
  onSelect: (selected: boolean) => void = () => {};
  // (quantity: number) => void：报告目标总数量；约定 quantity=0 表示删除。
  // 三个回调都是普通属性，并不保存界面状态；实际处理函数由 CartPanel 传入。
  onQuantity: (quantity: number) => void = () => {};

  // 一个条目分三行：勾选与名称、库存与小计、数量和删除操作。
  build() {
    Column({ space: 8 }) {
      // Row 横向排列；商品名用 layoutWeight(1) 占据剩余宽度，价格放在其后。
      Row({ space: 8 }) {
        // name 使用商品编号字符串；select 展示已有状态，onChange 把用户新状态向上报告。
        // 子组件不直接修改 item.selected，数据库保存完成后的状态由父组件统一刷新。
        Checkbox({ name: this.item.productId.toString() })
          .select(this.item.selected).onChange((selected: boolean) => this.onSelect(selected))
        // 仅商品名称可以点击进入详情，避免点击数量按钮时整张卡片也触发导航。
        // !delisted 为真时才允许打开；已从静态目录移除的商品不再有有效详情。
        Text(this.item.name).layoutWeight(1).enabled(!this.item.delisted)
          .onClick(() => this.onOpen())
        // 下架占位条目没有当前有效售价，因此隐藏普通商品的价格展示。
        if (!this.item.delisted) { Text(money(this.item.price)) }
      }.width('100%')
      // delisted 是可选的下架标记。旧购物车记录不会因商品从静态目录删除而自动丢失，
      // Store 为它返回占位数据，界面提示用户取消勾选或删除，结算页面也会阻止下单。
      if (this.item.delisted) {
        Text('商品已下架，请取消勾选或删除后再结算。').fontColor(Color.Red)
      } else {
        // 单价 price 乘数量 quantity 得到整数分的小计，再用 money 转为可读字符串。
        Text('库存 ' + this.item.stock + ' 件，小计 ' + money(this.item.price * this.item.quantity))
      }
      // 数量与删除区域。父 CartPanel 的容器还会在任务执行期间整体禁止交互。
      Row({ space: 12 }) {
        // 正常购物数量最低为 1；减到 0 的删除操作由专门的“删除”按钮表达。
        if (!this.item.delisted && this.item.stock > 0 &&
          (!Number.isInteger(this.item.quantity) || this.item.quantity < 1 || this.item.quantity > this.item.stock)) {
          Button('改为 1 件').onClick(() => this.onQuantity(1))
        } else {
          Button('−').enabled(this.item.quantity > 1 && this.item.stock > 0 && !this.item.delisted)
            // 箭头回调在点击时计算目标数量并上报；不直接执行 item.quantity--。
            .onClick(() => this.onQuantity(this.item.quantity - 1))
          // toString 将数字转换成 Text 可直接显示的字符串。
          Text(this.item.quantity.toString())
          // 加号受当前可售库存限制；父组件调用 Store 保存时还会再次检查库存。
          Button('+').enabled(this.item.quantity < this.item.stock && !this.item.delisted)
            .onClick(() => this.onQuantity(this.item.quantity + 1))
        }
        // 下架商品仍允许删除。
        Button('删除').onClick(() => this.onQuantity(0))
      }
    // 整个条目设置少量留白与底色，帮助辨认边界，不把样式混入业务计算。
    }.padding(12).width('100%').backgroundColor('#F3F4F5')
  }
}
