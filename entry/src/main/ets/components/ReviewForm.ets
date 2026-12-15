/**
 * 购买评价表单：为一条已完成的订单明细收集星级与正文，并提交评价。
 * 使用入口：pages/OrderDetailPage.ets 只为已完成且尚未评价的明细创建本组件。
 * 依赖关系：Models 提供 OrderItem；Store 执行持久化及权限校验；
 * PageTask 管理提交状态，CommonUI 的 Feedback 展示处理中或错误，onSaved 回调通知父页刷新。
 * 教学重点：@Prop 接收明细、@State 保存草稿、async/await 等待写入、函数回调通知父组件。
 * 组件只负责输入；是否属于当前账号、是否已收货、是否重复评价仍由 Store 再次验证。
 */
import { OrderItem } from '../util/Models';
// shop 是 Store.ets 导出的 ShopStore 共享实例，负责写库及业务条件检查。
import { shop } from '../util/Store';
// 任务类和界面组件分别导入；表单的每个实例独立持有自己的 task。
import { PageTask } from '../util/PageTask';
import { Feedback } from './CommonUI';

// 每个未评价的订单明细拥有独立表单，与 ReviewItem 的只读展示分工不同。
// 评价绑定订单明细，数据层校验所属账号、收货状态以及是否已经评价。
// 订单详情只在订单已完成且该项未评价时创建此组件；Store 仍会重复检查这些业务条件。
@Component
export struct ReviewForm {
  // 父级传入当前订单明细。item.id 是订单明细主键，不是商品主键。
  // 评价绑定具体购买记录，才能判断所属账号、完成状态和是否已评价。
  @Prop item: OrderItem;
  // 本表单独立的任务状态，用于阻止同一表单重复提交，并把错误显示在对应输入旁。
  @State task: PageTask = new PageTask();
  // 评分草稿默认 5 星；@State 变化会更新下拉控件的选中项及显示值。
  @State rating: number = 5;
  // 评价正文草稿只保存在当前组件内，用户输入时不立即写数据库。
  @State content: string = '';
  // 父组件注入的成功回调：() => void 表示“无参数、无返回值”的函数类型。
  // 默认空箭头函数保证未传入时调用也安全；这里无需 @State，因为它不是界面数据。
  // 订单页传入 () => this.task.refresh(() => this.load())，用于更新 reviewed 状态。
  onSaved: () => void = () => {};

  // 提交流程：等待 Store 写入 → 清空已成功保存的正文 → 通知父级刷新。
  // 按钮外层使用 task.run，本方法只写业务步骤，不再嵌套 run。
  async submit(): Promise<void> {
    // 依次传入订单明细 id、星级和正文。Store 校验当前账号、订单已完成、评分范围和正文长度，
    // 并保证同一订单明细只能评价一次；验证或写入失败会抛出异常给 PageTask。
    await shop.addReview(this.item.id, this.rating, this.content);
    // 只有 await 成功才会执行此行。失败时正文保持原样，便于用户修改或重试。
    this.content = '';
    // 子组件不直接读取整个订单；通过回调把“保存完成”通知父组件，由父级刷新自己的数据。
    // 父级 refresh 在其任务忙时会保留刷新请求，因此不会漏掉本次评价状态更新。
    this.onSaved();
  }

  // 每个表单都显示自己的提示与输入区，因此一项提交失败时可在该项直接看到原因。
  build() {
    Column({ space: 8 }) {
      // 不设置 retry 回调；错误后用户可检查输入，再点击同一“提交评价”按钮重试。
      Feedback({ task: this.task })
      // 将可编辑控件集中到一个子容器，任务忙时统一禁用；Feedback 保持在容器外。
      Column({ space: 8 }) {
        // 评分控件只提供 1 到 5 星，减少无效输入；数据层仍会检查整数和范围。
        Select([{ value: '1 星' }, { value: '2 星' }, { value: '3 星' }, { value: '4 星' }, { value: '5 星' }])
          // Select 索引从 0 开始，而业务评分从 1 开始，因此显示时用 rating - 1 转换。
          .selected(this.rating - 1).value(`${this.rating} 星`)
          // 选择时反向转换：索引 + 1 得到星级，更新 @State 后刷新绑定内容。
          .onSelect((index: number) => { this.rating = index + 1; })
        // text 把正文草稿显示到输入框，onChange 把用户新输入写回 content，形成显式输入同步。
        TextArea({ placeholder: '写下使用感受', text: this.content })
          // 限制正文输入长度为 500；高度固定使多项订单中的评价表单仍容易阅读。
          .height(80).maxLength(500).onChange((value: string) => { this.content = value; })
        // 点击才执行箭头回调；this 指向当前表单实例。run 等待 submit 并统一处理忙碌、异常。
        Button('提交评价').onClick(() => this.task.run(() => this.submit()))
      }.width('100%').enabled(!this.task.busy)
    }.width('100%')
  }
}
