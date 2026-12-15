/**
 * 文件作用：为页面和子组件统一管理异步操作、忙碌状态、错误信息与路由跳转。
 *
 * 为什么需要它：保存地址、修改购物车、提交订单都需要等待数据库操作完成，
 * 都需要防止重复点击，也都可能产生错误。把共同步骤集中到这里，
 * 各页面的 save()/load()/submit() 就能专注于自己的业务。
 *
 * 调用关系：
 * 页面持有 @State task → task.run()/refresh()/open() → 页面业务方法 → Store.ets。
 * 同一个 task 还传给 components/CommonUI.ets 的 Feedback，通过 @ObjectLink 显示状态。
 * 本文件只定义任务类；反馈布局和返回标题放在 CommonUI.ets，避免工具代码混入界面布局。
 *
 * 三种用法：
 * 1. 按钮写操作：task.run(() => this.save())。
 * 2. 页面显示/标签切换后的读操作：task.refresh(() => this.load())。
 * 3. 前往其他页面：task.open('pages/OrderDetailPage', orderId)。
 *
 * 注意：这是页面级的交互控制，真正的数据权限、库存校验与事务在 Store.ets。
 * 页面不能仅凭按钮被禁用就认为数据库操作一定合法。
 */
// 引入页面路由服务。这里用它集中处理 pushUrl 的异步错误。
import { router } from '@kit.ArkUI';

// 页面只写业务步骤；这里统一管理等待状态、错误提示和重复点击。
// @Observed 让类实例的属性变化可被状态管理观察；页面用 @State 持有实例。
// export 使其他文件能够通过 import 使用这个类。
@Observed
export class PageTask {
  // true 表示当前页面正在执行任务；页面通常据此禁用可操作区域。
  busy: boolean = false;
  // 空字符串表示没有错误；有内容时由 Feedback 用红色文字展示。
  error: string = '';
  // 联合类型表示“一个无参数的异步函数，或者暂时没有函数”。
  // private 限定它只供类内部使用。这里只保留最后一次待刷新的任务。
  private pending: (() => Promise<void>) | undefined = undefined;

  /**
   * 执行按钮对应的工作。work 是函数参数，调用 work() 才真正开始业务。
   * Promise<void> 表示完成时没有业务返回值；结果通常已写到页面的 @State。
   * 本方法会把异常转换成 error，所以调用方应看页面反馈，而不是再次 catch。
   * 业务方法内部可 await this.load()，但不要嵌套 task.run()：busy 会阻止嵌套任务。
   */
  async run(work: () => Promise<void>): Promise<void> {
    // 忙时忽略新的普通操作，避免快速连续点击产生多次提交。
    if (this.busy) { return; }
    // 开始任务之前立即置忙并清除上一次错误，界面随状态变化更新。
    this.busy = true;
    this.error = '';
    try {
      // await 等待业务 Promise 完成，后面的 finally 才能代表本次操作结束。
      // await 不会把异步数据库查询变成同步阻塞。
      await work();
    } catch (error) {
      // as Error 是类型断言，便于读取 message；|| 为缺失或空消息提供默认提示。
      this.error = (error as Error).message || '操作失败，请重试';
    } finally {
      // finally 无论成功还是失败都会执行，保证页面不会一直停在忙碌状态。
      this.busy = false;
      // 先取出并清空待刷新的函数，避免下一次执行反复读取同一个 pending。
      const refresh = this.pending;
      this.pending = undefined;
      if (refresh) {
        // 保留本次写操作的错误，不能让后续成功的刷新把“库存不足”等提示抹掉。
        const message = this.error;
        await this.run(refresh);
        if (message) { this.error = message; }
      }
    }
  }

  // 返回页面、切换标签时若仍在处理操作，结束后补做一次刷新。
  /**
   * 与 run 的区别：刷新请求可以合并、延后，不能因页面正忙而直接丢弃。
   * 例如评价提交完成时，父页面仍在加载，就先记录一次“稍后重新加载”。
   * 参数是函数而不是已启动的 Promise，便于真正空闲后才读取最新状态。
   */
  refresh(work: () => Promise<void>): void {
    if (this.busy) { this.pending = work; }
    else { this.run(work); }
  }

  /**
   * url 是 main_pages.json 注册过的页面路径，不包含 .ets 扩展名。
   * id 默认 0，详情页传实际编号；不需要编号的页面可以忽略此参数。
   * { url }、{ id } 是属性简写，分别等价于 { url: url }、{ id: id }。
   * pushUrl 保留当前页面，目标页通过 getParams() 读取 params 中的 id。
   */
  open(url: string, id: number = 0): void {
    this.run(async () => { await router.pushUrl({ url, params: { id } }); });
  }
}
