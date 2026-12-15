/**
 * 这个文件是商城商品信息的来源。先结合 Models.ets 阅读一件商品的字段，
 * 再看同文件的 getProductCategories 如何生成分类，最后跟踪 Store.ets 中的 catalogWithStock 函数如何算出可售库存。
 * components/ProductList 调用分类函数显示筛选选项。页面读取的商品由 Store 提供，购物车只记录用户选了哪个编号。
 */
import { Product } from './Models';

// 商品目录：在数组中修改商品，或照现有格式追加一项。重新构建后即可看到更改。
// id 是购物车、收藏和订单共用的商品编号。新增时使用新的正整数，删除后不要复用。
// price 用整数分表示，例如 1690 表示 16.90 元。stock 是初始库存，补货时可增加它。
// 商城显示的可售库存 = 初始库存减去未取消订单的购买总量，最低为 0。
// 现有分类为食品、数码、生活。订单保留成交时的名称和价格，修改目录不会改写历史订单。
// export 允许 Store 导入同一份目录。Product[] 约束每一个对象都符合 Product 接口。
// 第一个商品售价 16.90 元、初始 40 件。假设未取消订单合计买走 2 件，则查询显示 38 件。
export const PRODUCT_CATALOG: Product[] = [
  { id: 1, name: '缤纷鲜果杯', category: '食品', description: '当季水果搭配，约 350 克', price: 1690, stock: 40 },
  { id: 2, name: '黑麦吐司', category: '食品', description: '独立包装，早餐四片装', price: 990, stock: 50 },
  { id: 3, name: '冷萃茉莉茶', category: '食品', description: '无糖茉莉茶，500 毫升', price: 650, stock: 36 },
  { id: 4, name: '折叠手机支架', category: '数码', description: '桌面支架，可调节角度', price: 2590, stock: 25 },
  { id: 5, name: '编织充电线', category: '数码', description: 'Type-C 接口，线长 1 米', price: 1990, stock: 30 },
  { id: 6, name: '无线鼠标', category: '数码', description: '便携鼠标，配 USB 接收器', price: 5990, stock: 15 },
  { id: 7, name: '帆布手提袋', category: '生活', description: '原色棉帆布，可放 A4 书本', price: 2900, stock: 28 },
  { id: 8, name: '随行保温杯', category: '生活', description: '不锈钢内胆，容量 450 毫升', price: 4990, stock: 20 }
];

// 从目录自动生成筛选标签。新增一个分类的商品后，商品页即可显示该分类。
export function getProductCategories(): string[] {
  // 无参数，返回 string[]。首项“全部”使页面能在未指定商品分类时显示整个目录。
  const categories: string[] = ['全部'];
  // for…of 按目录顺序取出每一件商品。includes 检查重复，push 在末尾加入新分类。
  for (const product of PRODUCT_CATALOG) {
    if (!categories.includes(product.category)) { categories.push(product.category); }
  }
  return categories;
}
