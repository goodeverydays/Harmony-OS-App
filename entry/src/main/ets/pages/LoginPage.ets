/**
 * 文件作用：商城启动后的第一个页面，同一套表单同时支持注册和登录。
 *
 * 进入路径：module.json5 → EntryAbility.ets → loadContent('pages/LoginPage')。
 * 登录成功后：Store.login() 设置内存中的 currentUser → replaceUrl() 进入 HomePage。
 *
 * 依赖：Store.ets 负责数据库初始化、输入规则、密码派生与账号查询；
 * PageTask.ets 负责等待状态及错误捕获，Feedback 负责显示错误。
 * 页面只保存输入内容，不把明文密码写入数据库，也不自己执行 SQL。
 *
 * 阅读顺序：状态变量 → prepare() 建库 → submit() 分支处理 → build() 绑定事件。
 */
// common 提供 UIAbilityContext 类型，用于把页面宿主上下文交给数据库初始化。
import { common } from '@kit.AbilityKit';
import { shop } from '../util/Store';
import { PageTask } from '../util/PageTask';
import { Feedback } from '../components/CommonUI';

// @Entry 表示本文件的路由页面入口；@Component 使下面的 struct 成为 ArkUI 组件。
@Entry
@Component
struct LoginPage {
  // @State 表示组件自身管理的状态；状态被界面读取后，变化会触发相关界面更新。
  // 每个页面创建自己的 PageTask，避免一个页面的忙碌状态影响其他页面。
  @State task: PageTask = new PageTask();
  // 以下三个字符串分别保存用户名、密码、确认密码的输入值。
  @State username: string = '';
  @State password: string = '';
  @State confirmation: string = '';
  // false 显示登录表单，true 显示注册表单；切换模式不需要新建一个页面。
  @State registering: boolean = false;
  // 数据库初始化成功后才置为 true，防止在数据库未准备好时提交。
  @State ready: boolean = false;
  // 普通提示或成功消息，与 task.error 中的失败消息分开保存。
  @State message: string = '首次使用请注册账号';

  // 组件即将出现时初始化数据库。此回调不是“每次返回页面都执行”的 onPageShow。
  // Store.init() 自身保证同一实例重复调用不会重复打开数据库。
  aboutToAppear(): void { this.task.refresh(() => this.prepare()); }

  // async 方法返回 Promise<void>；await 成功后才允许用户登录或注册。
  async prepare(): Promise<void> {
    // getHostContext() 取得宿主上下文。as 只声明类型，不会创建新的 UIAbilityContext。
    await shop.init(this.getUIContext().getHostContext() as common.UIAbilityContext);
    this.ready = true;
  }

  // 页面负责收集输入，用户名和密码规则统一由 Store 校验。
  /**
   * 点击登录/注册按钮后，经 task.run() 调用本方法。
   * 注册：先检查两次密码一致，再交给 Store 校验规则并保存账号。
   * 登录：Store 验证密码，成功后用 replaceUrl 替换当前路由页面。
   * 这里抛出的错误由 PageTask 捕获，再交给 Feedback 显示。
   */
  async submit(): Promise<void> {
    if (this.registering) {
      // !== 做严格不等比较；throw 会终止当前 async 方法并使 Promise 失败。
      if (this.password !== this.confirmation) { throw new Error('两次输入的密码不一致'); }
      await shop.register(this.username, this.password);
      // 注册不等于登录。注册成功后回到登录模式，清空密码输入，保留用户名。
      this.registering = false;
      this.password = '';
      this.confirmation = '';
      this.message = '注册成功，请登录';
    } else {
      // Store.currentUser 只存在于当前运行内存中；账号本身保存在数据库。
      await shop.login(this.username, this.password);
      // replaceUrl 替换登录页，使通常的返回操作不会直接回到原登录表单。
      await this.getUIContext().getRouter().replaceUrl({ url: 'pages/HomePage' });
    }
  }

  // build 是声明式界面：用当前状态描述“此刻应该显示什么”，不在这里执行数据库读写。
  build() {
    Column({ space: 16 }) {
      Text('简易商城').fontSize(26)
      // 三元运算符“条件 ? 真分支 : 假分支”按当前模式选择文字。
      Text(this.registering ? '注册账号' : '账号登录').fontSize(20)
      // text 把状态交给输入框；onChange 再把输入值写回状态，形成显式的数据回写。
      // 箭头函数保留当前组件的 this，value 是本次输入框变化后的完整文本。
      TextInput({ placeholder: '用户名（3～20 个字符）', text: this.username })
        .onChange((value: string) => { this.username = value; })
      // InputType.Password 遮蔽屏幕上的密码字符，不代表数据库的密码存储方式。
      TextInput({ placeholder: '密码（6～64 个字符）', text: this.password }).type(InputType.Password)
        .onChange((value: string) => { this.password = value; })
      // 条件渲染：只有注册模式需要确认密码这一项。
      if (this.registering) {
        TextInput({ placeholder: '再次输入密码', text: this.confirmation }).type(InputType.Password)
          .onChange((value: string) => { this.confirmation = value; })
      }
      Text(this.message)
      // 将同一 task 传给公共反馈组件，页面无需再写一套 try/catch 和错误 Text。
      Feedback({ task: this.task })
      // 传入 () => this.submit() 是延后执行的回调；不要在这里立即调用 submit()。
      Button(this.registering ? '注册' : '登录').enabled(this.ready)
        .onClick(() => this.task.run(() => this.submit()))
      // 切换模式时清理旧输入和提示，避免上一种操作的消息留在新表单中。
      Button(this.registering ? '返回登录' : '创建账号').onClick(() => {
        this.registering = !this.registering;
        this.password = '';
        this.confirmation = '';
        this.message = '';
        this.task.error = '';
      })
      // ! 表示逻辑取反；初始化失败时仍提供重新连接入口。
      if (!this.ready) { Button('重新连接数据库').onClick(() => this.task.refresh(() => this.prepare())) }
    // 容器统一禁用交互，避免操作未完成时修改输入。
    // 百分比宽高填满可用区域，padding 设置内边距，Center 让表单纵向居中。
    }.enabled(!this.task.busy).padding(24).width('100%').height('100%').justifyContent(FlexAlign.Center)
  }
}
