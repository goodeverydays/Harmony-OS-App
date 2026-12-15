/**
 * 购物车的纯计算函数：根据传入数组计算“已选件数”和“已选金额”。
 *
 * 使用者：CartPanel.ets 调用两个函数显示底部汇总；CheckoutPage.ets 调用金额函数显示总价。
 * 输入类型来自 Models.ets；Store 已经将数据库购物车记录和静态商品资料组合成 CartItem。
 * 本文件不读取数据库、不修改数组、不更新界面状态；相同输入始终得到相同输出。
 * 这些函数只负责显示用的计算，正式下单时 Store.createOrder 仍会在事务中重新校验并计算。
 */
// 导入类型，让参数数组的每一项都具有 quantity、selected、price 等已知字段。
import { CartItem } from './Models';

// 汇总已勾选商品的件数；Store 已将购物车记录与代码中的商品信息组合好。
/**
 * @param items 要汇总的购物车条目数组；允许为空。
 * @returns 已勾选商品的购买总件数。例：一条买 2 件、一条买 3 件，返回 5 而非条目数 2。
 * export 允许其他文件导入；参数后的 : number 指明返回数字。
 */
export function getSelectedCount(items: CartItem[]): number {
  // let 声明可修改的累加器，从 0 开始；空数组不进入循环，最终仍返回 0。
  let count = 0;
  // for...of 逐个取得数组元素，不是数组下标；const 表示本轮 item 变量不重新赋值。
  for (const item of items) {
    // 只有 selected=true 的项计入；+= 相当于 count = count + item.quantity。
    if (item.selected) { count += item.quantity; }
  }
  // 返回累加结果，让调用者决定如何显示；本函数没有保存或修改任何购物车记录。
  return count;
}

// 金额以整数分累计，显示时再转换为元。
/**
 * @param items 要汇总的购物车条目数组；本函数只累计其中 selected=true 的项。
 * @returns 已选总金额，单位仍然是“分”。例如单价 1690 分、数量 2，贡献 3380 分。
 * 统一使用整数分参与运算，避免把 16.90 这类元金额直接用于浮点累加；调用者用 money 显示元。
 * 下架商品是否允许结算由页面和 Store 判断，本函数不承担下单资格校验。
 */
export function getSelectedTotal(items: CartItem[]): number {
  // total 只在本次函数调用中使用；每次调用都会从 0 重新计算。
  let total = 0;
  // 顺序遍历所有条目，时间开销随条目数增长；无需为简单汇总建立额外数组。
  for (const item of items) {
    // 单条小计 = 整数分单价 × 件数；未勾选项直接跳过，不影响总金额。
    if (item.selected) { total += item.price * item.quantity; }
  }
  // 返回整数分，保留统一单位；不要在这里先转成元再交给 money。
  return total;
}

export function canCheckout(items: CartItem[]): boolean {
  return items.some((item: CartItem) => item.selected) &&
    items.every((item: CartItem) => !item.selected || (!item.delisted &&
      Number.isInteger(item.quantity) && item.quantity > 0 && item.quantity <= item.stock));
}
