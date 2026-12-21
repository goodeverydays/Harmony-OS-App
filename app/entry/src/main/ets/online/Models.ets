// 在线 API 的数据形状，字段名跟随 JSON；与旧版 SQLite 的 util/Models 独立。
export class Listing {
  name: string = ''
  description: string = ''
  category: string = ''
  price_cents: number = 0
  stock: number = 0
}
export class Product extends Listing {
  id: number = 0
  seller_id: number = 0
  status: string = ''
}
export class Destination {
  recipient: string = ''
  phone: string = ''
  detail: string = ''
}
export class Address extends Destination {
  id: number = 0
  is_default: boolean = false
}
export class Quote {
  product_id: number = 0
  price_cents: number = 0
  quantity: number = 0
}
export class Line extends Quote {
  name: string = ''
}
export class CartLine extends Line {
  seller_id: number = 0
  selected: boolean = false
  available: boolean = false
  stock: number = 0
}
export class Cart {
  items: CartLine[] = []
  cart_version: number = 0
  can_checkout: boolean = false
  selected_count: number = 0
  total_cents: number = 0
}
export class Purchase {
  address_id: number = 0
  cart_version: number = 0
  items: Quote[] = []
}
// 排队凭证和正式订单是不同数据：有 request_id 不等于已有 order_id。
export class Receipt {
  request_id: number = 0
  state: string = ''
  order_id?: number
  reason?: string
}
export class Summary {
  id: number = 0
  total_cents: number = 0
  status: string = ''
  created_at: string = ''
}
export class Moment {
  event: string = ''
  at: string = ''
}
// 一个主单可含不同店铺的子单，物流、状态与事件各按子单显示。
export class Parcel {
  id: number = 0
  seller_id: number = 0
  status: string = ''
  total_cents: number = 0
  items: Line[] = []
  timeline: Moment[] = []
  address?: Destination
  tracking?: string
}
export class Order {
  id: number = 0
  total_cents: number = 0
  status: string = ''
  expires_at: string = ''
  address: Destination = new Destination()
  seller_orders: Parcel[] = []
}
export class Review {
  rating: number = 0
  comment: string = ''
  created_at: string = ''
}
export class ProductNotes {
  favorite: boolean = false
  eligible_id: number = 0
  reviews: Review[] = []
}

export interface GuideQuery {
  query: string
  category: string
  budget: string
  cheapest: boolean
  semantic: boolean
}
export class GuideFilters {
  keyword: string = ''
  category: string = ''
  max_cents: number = 0
  cheapest: boolean = false
}
// products、filters 与 mode 为旧版也提供的字段；新版另给选品状态和来源。
export class GuideResult {
  products: Product[] = []
  filters: GuideFilters = new GuideFilters()
  mode: string = 'rules'
  guide_state?: string
  ranking_source?: string
  retry_after_seconds: number = 0
}

export class Audit {
  id: number = 0
  admin_id: number = 0
  action: string = ''
  reason: string = ''
  created_at: string = ''
}
export class Trail {
  records: Audit[] = []
}

// 接口以整数分传输金额，在展示层才换算为带两位小数的元。
export function price(cents: number): string {
  return '¥' + (cents / 100).toFixed(2)
}

export function statusName(value: string): string {
  switch (value) {
    case 'pending': return '待付款'
    case 'paid': return '待发货'
    case 'processing': return '履约中'
    case 'shipped': return '已发货'
    case 'completed': return '已完成'
    case 'invalid': return '已失效'
    case 'partial_invalid': return '部分失效'
    case 'cancelled': return '已取消'
    case 'draft': return '草稿'
    case 'listed': return '在售'
    case 'offline': return '已下架'
    case 'blocked': return '平台下架'
    case 'queued': return '排队中'
    case 'created': return '已建单'
    case 'rejected': return '未建单'
    case 'review': return '待人工复核'
    case 'active': return '正常'
    case 'banned': return '已封禁'
    default: return value
  }
}

export function eventName(value: string): string {
  if (value === 'paid') { return '模拟支付成功' }
  if (value === 'completed') { return '已确认收货' }
  return statusName(value)
}

export function displayTime(iso: string): string {
  return new Date(iso).toLocaleString()
}
