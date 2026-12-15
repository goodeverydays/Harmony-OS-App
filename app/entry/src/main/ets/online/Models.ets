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

export function price(cents: number): string {
  return '¥' + (cents / 100).toFixed(2)
}

export function statusName(value: string): string {
  const names: Record<string, string> = {
    pending: '待付款', paid: '待发货', processing: '履约中', shipped: '已发货',
    completed: '已完成', invalid: '已失效', partial_invalid: '部分失效', cancelled: '已取消',
    draft: '草稿', listed: '在售', offline: '已下架', blocked: '平台下架',
    queued: '排队中', created: '已建单', rejected: '未建单', review: '待人工复核',
    active: '正常', banned: '已封禁'
  }
  return names[value] || value
}

export function eventName(value: string): string {
  if (value === 'paid') { return '模拟支付成功' }
  if (value === 'completed') { return '已确认收货' }
  return statusName(value)
}

export function displayTime(iso: string): string {
  return new Date(iso).toLocaleString()
}
