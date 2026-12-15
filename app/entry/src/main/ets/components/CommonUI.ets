/**
 * 两个简单的公共界面组件：Feedback 显示异步状态，PageTitle 显示返回按钮与页面标题。
 * 使用入口：pages 中的路由页和 components 中的业务组件按需导入它们。
 * 依赖关系：Feedback 读取 util/PageTask.ets 的任务对象；PageTitle 通过 UI 上下文返回上一页。
 * 教学重点：@ObjectLink 观察父级共享状态、@Prop 接收标题参数、可选函数属性提供重试回调。
 * UI 只呈现状态和触发回调；异步调度由 PageTask 完成，数据库操作与权限校验由 Store 完成。
 */
import { PageTask } from '../util/PageTask';

// @Component + struct 定义可复用的 ArkUI 自定义组件，不是独立路由页面。
// 页面示例：Feedback({ task: this.task, retry: () => this.loadAgain() })。
@Component
export struct Feedback {
  // @ObjectLink 引用父页面持有的 @Observed 实例；这里读取的是同一个任务状态。
  @ObjectLink task: PageTask;
  // 可选的普通函数属性，用于重试“读取数据”；未提供时不显示额外按钮。
  retry: (() => void) | undefined = undefined;

  // build 声明界面结构；条件为真时对应 Text/Button 才会进入组件树。
  build() {
    Column({ space: 8 }) {
      if (this.task.busy) { Text('处理中…') }
      if (this.task.error) {
        Text(this.task.error).fontColor(Color.Red)
        if (this.retry) {
          // ?.() 是可选调用：有回调才执行。busy 时禁止重复重试。
          Button('重试').enabled(!this.task.busy).onClick(() => this.retry?.())
        }
      }
    }
  }
}

/**
 * 二级页面共用的顶部栏：标题由调用页面指定，返回按钮交给路由处理。
 * HomePage 等标签主页面不需要返回按钮，因此直接用 Text 显示自己的标题。
 */
@Component
export struct PageTitle {
  // @Prop 接收父组件单向传入的值。标题或忙碌状态变化时，子组件跟随更新。
  @Prop title: string = '';
  @Prop disabled: boolean = false;

  build() {
    Row({ space: 12 }) {
      // getUIContext() 获取当前组件的 UI 上下文；back() 返回路由栈上一页。
      Button('返回').enabled(!this.disabled).onClick(() => this.getUIContext().getRouter().back())
      Text(this.title).fontSize(22)
    // width 使用父容器的全部可用宽度，Row 的 space 指定子组件间距。
    }.width('100%')
  }
}
