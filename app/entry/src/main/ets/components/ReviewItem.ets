/**
 * 商品评价展示组件：把一条 Review 显示为作者、评分、正文和时间。
 * 使用入口：pages/ReviewsPage.ets 的 ForEach 调用本组件，当前评价通过 @Prop 传入。
 * 依赖关系：util/Models.ets 提供 Review 数据类型；本组件不读取或修改数据库。
 * 教学重点：把列表条目布局拆成可复用组件，父页面负责查询与排序，子组件只负责展示。
 * 提交评价由另一个组件 ReviewForm.ets 完成，两者分别用于评价列表和已完成的订单明细。
 */
import { Review } from '../util/Models';

// 纯展示组件：export 允许 ReviewsPage 导入；没有 @Entry，因为它嵌入在其他页面中。
@Component
export struct ReviewItem {
  // @Prop 从父级接收当前评价，包含作者、评分、正文和时间。
  // 此组件只读取，不修改评价；父级更新数据时再同步到显示。
  @Prop review: Review;

  // 将一个 Review 映射为一块界面：作者与星级、正文、发表时间和分隔线。
  // 模板字符串中的 ${...} 把字段值插入文字，避免手动拼接多个字符串。
  build() {
    Column({ space: 8 }) {
      Text(`${this.review.username} · ${this.review.rating} 星`).fontSize(16)
      Text(this.review.content).width('100%')
      // createdAt 是数据库保存的毫秒时间戳；转换为 Date 后按系统格式显示。
      Text(new Date(this.review.createdAt).toLocaleString()).fontSize(12)
      Divider()
    }.width('100%').alignItems(HorizontalAlign.Start)
  }
}
