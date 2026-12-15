/**
 * 个人中心组件：显示当前账号，提供收货地址、收藏与退出登录入口。
 * 进入路径：HomePage 页的“我的”标签；本文件不是独立路由页，而是 HomePage 引入的子组件。
 * 依赖关系：shop 提供当前会话与退出方法；PageTask 管理按钮任务，Feedback 显示错误；
 * router 在退出时清理页面历史并切换至 pages/LoginPage 登录注册页。
 * 教学重点：@Prop 单向传参、@Watch 监听父组件通知、@State 更新显示、可选链与异步导航。
 * 退出仅结束当前登录会话，个人地址、订单、收藏等持久化数据仍保存在数据库中。
 */
import { router } from '@kit.ArkUI';
// shop 是 Store.ets 导出的 ShopStore 共享实例；shop.xxx() 调用的是这个实例的方法。
import { shop } from '../util/Store';
import { Product, money } from '../util/Models';
// PageTask 是 util 中管理任务的类；Feedback 是 CommonUI.ets 导出的 UI 组件。
import { PageTask } from '../util/PageTask';
import { Feedback } from './CommonUI';

// export 使 HomePage 可以 import 此组件；没有 @Entry，表示它通过父组件使用，而非独立页面入口。
@Component
export struct UserPanel {
  // 父组件传入 refresh 计数值作为刷新通知。@Prop 从父级单向接收，子组件不反向修改它。
  // @Watch 指定变化时调用的方法名；这里关注“值发生变化”，而不是计数值本身的含义。
  @Prop @Watch('onRefresh') refresh: number = 0;
  // 每个个人中心实例拥有自己的异步状态；退出失败等错误由 Feedback 显示。
  @State task: PageTask = new PageTask();
  // 只保存界面需要的用户名；赋值给 @State 后，账号文字会同步更新。
  @State username: string = '';
  @State recent: Product[] = [];

  // 子组件首次创建时主动读取一次。@Watch 负责后续变更，两者分别覆盖初始与刷新场景。
  aboutToAppear(): void { this.onRefresh(); }
  // 当前会话存放在内存中，读取用户名是同步操作，不必安排数据库异步任务。
  // ?. 在 currentUser 为空时停止访问；?? 将 null/undefined 结果替换为空字符串。
  onRefresh(): void {
    const account = shop.currentUser;
    this.username = account?.username ?? '';
    this.recent = [];
    if (!account) { return; }
    this.task.refresh(async () => {
      const recent = await shop.recentProducts();
      if (account === shop.currentUser) { this.recent = recent; }
    });
  }

  // 按钮通过 task.run 调用本方法；先结束会话，再清理历史页面并替换当前登录入口。
  // shop.logout 不删除数据库记录；下次登录同一账号仍可读取原有个人数据。
  async logout(): Promise<void> {
    shop.logout();
    // clear 清除其他路由历史，replaceUrl 再替换当前页，避免按返回回到旧的已登录页面。
    router.clear();
    // await 等待路由替换完成；失败会由外层 PageTask 捕获并显示。
    await router.replaceUrl({ url: 'pages/LoginPage' });
  }

  // 本组件位于首页标签内，因此直接显示标题，无需独立页面的返回按钮。
  build() {
    Column({ space: 20 }) {
      Text('个人中心').fontSize(22)
      Text(`当前账号 ${this.username}`).fontSize(18)
      Feedback({ task: this.task, retry: () => this.onRefresh() })
      // 将可操作按钮放在同一容器中，使用 enabled 一次控制任务期间的交互。
      Column({ space: 16 }) {
        // open 统一封装 pushUrl；地址页和收藏页不需要业务 id，使用方法的默认参数即可。
        Button('管理收货地址').onClick(() => this.task.open('pages/AddressPage'))
        Button('我的收藏').onClick(() => this.task.open('pages/FavoritesPage'))
        // 传入箭头回调而非直接调用 logout：点击后才执行，并保持 this 指向当前组件。
        // run 统一处理重复点击、等待状态与异常；此处不需要自行编写 try/catch。
        Button('退出登录').onClick(() => this.task.run(() => this.logout()))
      }.enabled(!this.task.busy)
      Text('最近浏览').fontSize(18).fontWeight(FontWeight.Medium).width('100%')
      if (!this.task.busy && !this.task.error && this.recent.length === 0) {
        Text('还没有浏览记录').fontColor('#707070')
      }
      List({ space: 8 }) {
        ForEach(this.recent, (product: Product) => {
          ListItem() {
            Row({ space: 8 }) {
              Text(product.name).layoutWeight(1)
              Text(money(product.price)).fontColor('#125EED')
              Text('›').fontSize(22)
            }.padding(12).width('100%').backgroundColor('#F3F4F5').borderRadius(10)
          }.onClick(() => this.task.open('pages/ProductDetailPage', product.id))
        }, (product: Product) => JSON.stringify(product))
      }.layoutWeight(1).width('100%').enabled(!this.task.busy)
    }.padding(16).width('100%').height('100%')
  }
}
