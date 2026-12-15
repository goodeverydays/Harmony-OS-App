/**
 * 文件作用：登录后的商城主页面，用底部标签组织四个业务模块。
 *
 * 本文件只管理页面容器、登录入口检查和刷新通知，不直接执行购物 SQL。
 * 商品 ProductList、购物车 CartPanel、订单 OrdersPanel、我的 UserPanel 都是非入口组件，
 * 它们被放在 TabContent 内，不各自注册为独立页面。
 *
 * 跨文件刷新链：
 * HomePage.refresh 增加 → 子组件 @Prop refresh 改变 → @Watch 回调执行 →
 * PageTask.refresh() → 子组件 load() → Store 查询 → 子组件更新自己的 @State。
 *
 * 用户从商品详情、地址或订单详情返回时，主页面需要看到刚刚产生的数据变化。
 * 因此这里使用入口页面的 onPageShow，而不是仅在创建时执行的 aboutToAppear。
 */
// 命名导入对应其他文件中 export 的组件；路径相对于当前 HomePage.ets。
import { ProductList } from '../components/ProductList';
import { CartPanel } from '../components/CartPanel';
import { OrdersPanel } from '../components/OrdersPanel';
import { UserPanel } from '../components/UserPanel';
import { shop } from '../util/Store';

// 当前组件是路由页面入口，可接收页面显示生命周期回调 onPageShow。
@Entry
@Component
struct HomePage {
  // 这是刷新通知用的计数器，不是订单数量，也不是数据库版本。
  // 每次递增都会产生一个新值，便于子组件通过 @Watch 感知通知。
  @State refresh: number = 0;

  // 从详情、地址或订单页返回时重新读取数据库。
  // 初次显示以及从其他路由页面返回时都会触发这一页面生命周期。
  onPageShow(): void {
    // 这里是界面入口检查；Store 仍会对每一次用户数据操作独立检查账号归属。
    if (shop.currentUser === null) {
      // 没有当前登录账号时转回登录页，并通过 return 结束本次刷新流程。
      this.getUIContext().getRouter().replaceUrl({ url: 'pages/LoginPage' });
      return;
    }
    // ++ 是数值加一。状态变化由 ArkUI 传给下面四个子组件。
    this.refresh++;
  }

  // build 只组合子组件；各子组件自己维护商品、购物车等业务状态。
  build() {
    // BarPosition.End 将标签栏放在容器末端，此处形成底部导航。
    Tabs({ barPosition: BarPosition.End }) {
      // refresh: this.refresh 是组件参数传递；.tabBar() 设置标签显示文字。
      TabContent() { ProductList({ refresh: this.refresh }) }.tabBar('商品')
      TabContent() { CartPanel({ refresh: this.refresh }) }.tabBar('购物车')
      TabContent() { OrdersPanel({ refresh: this.refresh }) }.tabBar('订单')
      TabContent() { UserPanel({ refresh: this.refresh }) }.tabBar('我的')
    }
    // 标签切换也发送刷新通知；商品库存、购物车数量及订单状态因此能更新。
    // 通知可能同时到达已创建的多个子组件，并非只通知当前可见标签。
    .onChange(() => { this.refresh++; })
    // 连续的 .方法() 是属性链，配置的是上面已经声明的 Tabs 容器。
    .width('100%').height('100%')
  }
}
