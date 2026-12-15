/**
 * 收藏列表页：查看当前账号收藏的商品、进入商品详情，以及取消收藏。
 * 进入路径：个人中心 → 我的收藏；从商品详情返回本页时会再次读取收藏。
 * 依赖关系：Models 提供 Product 和金额格式化函数；Store 关联个人收藏记录与静态商品目录；
 * PageTask、Feedback、PageTitle 负责通用异步状态、提示和返回标题。
 * 教学重点：列表渲染、条件显示、导航参数与“写入成功后重新查询”的数据更新方式。
 * 收藏关系存放在关系数据库中，商品资料在 ProductData 中；商品下架后仍可取消收藏。
 */
// Product 是商品结构，money 把以“分”为单位的整数金额格式化为人民币显示文本。
import { Product, money } from '../util/Models';
// shop 是 Store.ets 导出的 ShopStore 共享实例；shop.xxx() 调用的是这个实例的方法。
import { shop } from '../util/Store';
// PageTask 是 util 中管理任务的类；Feedback、PageTitle 是 CommonUI.ets 导出的 UI 组件。
import { PageTask } from '../util/PageTask';
import { Feedback, PageTitle } from '../components/CommonUI';

// 这是独立路由页面；@Entry 用于页面入口，@Component 用于声明 ArkUI 组件。
@Entry
@Component
struct FavoritesPage {
  // 页面异步控制器：busy 控制等待与禁用，error 由 Feedback 展示。
  @State task: PageTask = new PageTask();
  // 当前账号的收藏商品列表；@State 使重新赋值后的结果自动反映到界面。
  @State products: Product[] = [];

  // 页面每次显示时刷新，确保在商品详情取消/添加收藏后，返回即可看到最新结果。
  // refresh 在忙碌时保留刷新请求；箭头函数中的 this 仍指向本页面实例。
  onPageShow(): void { this.task.refresh(() => this.load()); }

  // 原始读取方法：等待 Store 查询当前用户的收藏关系，再取得商品资料并赋给列表。
  // 不在 load 内再调用 run，避免被外层任务的 busy 防重复逻辑拦截。
  async load(): Promise<void> {
    this.products = await shop.favorites();
  }

  // 参数 id 是商品 id。列表中这一项已被收藏，因此 toggleFavorite 会取消该收藏。
  // 按钮在外层使用 task.run；先完成写入，再直接 await load 更新列表。
  async remove(id: number): Promise<void> {
    await shop.toggleFavorite(id);
    await this.load();
  }

  // 声明式界面依赖 task 与 products；事件回调只在用户操作时执行。
  build() {
    Column({ space: 12 }) {
      // 复用带返回按钮的标题；任务执行中禁用返回操作。
      PageTitle({ title: '我的收藏', disabled: this.task.busy })
      // 提示组件位于列表外：即使列表被禁用，加载和错误信息仍然清楚可见。
      // 点击重试会重新读数据库，错误处理由同一个 PageTask 承担。
      Feedback({ task: this.task, retry: () => this.task.refresh(() => this.load()) })
      // 只有读取结束且数组为空时，才显示没有收藏的提示。
      if (!this.task.busy && this.products.length === 0) { Text('还没有收藏的商品') }
      // List 提供纵向滚动区域；每个商品必须包在一个 ListItem 中。
      List({ space: 12 }) {
        // ForEach 遍历状态数组；回调参数 product 代表当前正在构建的商品行。
        ForEach(this.products, (product: Product) => {
          ListItem() {
            Column({ space: 8 }) {
              Text(product.name).fontSize(18)
              // delisted 是 Store 为已从静态目录移除的商品补充的标志。
              // 缺失商品仍保留占位行让用户取消收藏；正常商品显示格式化后的价格与可售库存。
              Text(product.delisted ? '此商品已下架，可以取消收藏。' : `${money(product.price)}  库存 ${product.stock}`)
              Row({ space: 10 }) {
                // 下架商品禁用详情入口。open 封装路由跳转，并把 product.id 作为参数 id 传给详情页。
                Button('商品详情').enabled(!product.delisted)
                  .onClick(() => this.task.open('pages/ProductDetailPage', product.id))
                // 箭头函数捕获这一行的商品 id；run 会等待整个取消与重新加载流程，并捕获错误。
                Button('取消收藏').onClick(() => this.task.run(() => this.remove(product.id)))
              }
              Divider()
            }.width('100%').alignItems(HorizontalAlign.Start)
          }
        // 列表标识包含商品 id 及全部展示字段，使价格、库存或下架状态变化后对应行能更新。
        }, (product: Product) => JSON.stringify(product))
      // 列表占据剩余高度；任务期间整体禁用其中按钮，减少重复点击和并发导航。
      }.layoutWeight(1).width('100%').enabled(!this.task.busy)
    }.padding(16).width('100%').height('100%')
  }
}
