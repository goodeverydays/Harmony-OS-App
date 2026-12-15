/**
 * 评价排序辅助函数：供 ReviewsPage 在构建列表时调用，决定评价的展示顺序。
 * 调用关系：ReviewsPage 的 ForEach → handleSort(sortType, reviews) → 返回新的 Review 数组。
 * 此文件只依赖 Review 类型，不访问 Store，不修改数据库，也不持有任何组件状态。
 * 教学重点：函数参数与返回类型、数组浅复制、sort 比较函数、降序和多条件排序。
 * 把纯计算从 UI 中取出后，可以单独阅读排序规则，同时保持页面代码聚焦展示。
 */
import { Review } from './Models';

// 返回排序后的副本，保留从数据库读取的原列表。
// type 为 0 按发表时间排序，为 1 按评分排序。
// export 使页面可以 import 此函数。type 是排序模式，reviews 是读取到的原始数组，返回值仍为 Review[]。
// 0 使用时间优先；1 使用评分优先；其他值也会走默认的时间排序。
export function handleSort(type: number, reviews: Review[]): Review[] {
  // slice() 先浅复制数组：新数组拥有独立顺序，但其中的评价对象仍引用原对象。
  // sort 会原地修改调用它的数组，所以先复制可避免在 build 中改变 @State 保存的原始顺序。
  // 比较函数接收 a、b 两项；返回负数时 a 在前，正数时 b 在前，0 表示此条件相同。
  return reviews.slice().sort((a: Review, b: Review) => {
    // 评分模式且分数不同时，先比较分数；相同评分会继续用下方时间与 id 决定顺序。
    if (type === 1 && a.rating !== b.rating) {
      // 用 b - a 实现降序：分数更高的评价排在前面。
      return b.rating - a.rating;
    }
    // 默认按时间戳降序，新发表的评价在前。
    // 若两个时间戳相同，差值为 0，逻辑或 || 才继续取 b.id - a.id，按 id 降序作稳定的次级规则。
    // 该次级规则避免同一毫秒发表的多条评价顺序不明确。
    return b.createdAt - a.createdAt || b.id - a.id;
  });
}
