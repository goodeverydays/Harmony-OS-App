import { Client, ApiError } from './Client'
import type { GuideQuery, GuideResult } from './Models'
import { GuideGate } from './Guide'
import { Address, Cart, CartLine, Listing, Order, Parcel, Product, ProductNotes, Purchase, Quote, Receipt, Summary, Trail } from './Models'

interface ReviewEmailRequest { email: string }

interface Created { id: number }
interface Purchased { order_id: number }
interface AddressForm {
  recipient: string
  phone: string
  detail: string
  is_default: boolean
}
interface CartEdit { quantity?: number; selected?: boolean }
interface Feedback { seller_order_id: number; rating: number; comment: string }

export function positive(value: string): number {
  if (!/^[1-9][0-9]*$/.test(value) || !Number.isSafeInteger(Number(value))) { throw new ApiError(0, 'input') }
  return Number(value)
}

export function preview(cart: Cart, address: number): Purchase {
  const draft = new Purchase()
  draft.address_id = address
  draft.cart_version = cart.cart_version
  let total = 0
  for (const item of cart.items) {
    if (!item.selected) { continue }
    if (!item.available || !Number.isInteger(item.quantity) || item.quantity < 1 ||
      item.quantity > item.stock || item.quantity > 999) { throw new ApiError(0, 'selection') }
    const q: Quote = { product_id: item.product_id, quantity: item.quantity, price_cents: item.price_cents }
    draft.items.push(q)
    total += q.price_cents * q.quantity
  }
  if (address < 1 || !cart.can_checkout || total !== cart.total_cents ||
    !draft.items.length || draft.items.length > 50) { throw new ApiError(0, 'selection') }
  return draft
}

export class Shop extends Client {
  products(q: string, category: string, before: number = 0): Promise<Product[]> {
    const path = this.who.role === 'seller' ? '/seller/products' : '/products'
    return this.request<Product[]>('GET', path + '?q=' + encodeURIComponent(q.trim()) +
      '&category=' + encodeURIComponent(category.trim()) + (before ? '&before=' + before : ''))
  }

  async view(id: number): Promise<Product> {
    const product = await this.request<Product>('GET', '/products/' + id)
    await this.request<void>('POST', '/buyer/recent/' + id)
    return product
  }

  recent(): Promise<Product[]> { return this.request<Product[]>('GET', '/buyer/recent') }

  similar(id: number): Promise<Product[]> {
    return this.request<Product[]>('GET', '/buyer/products/' + id + '/similar')
  }

  favorites(before: number = 0): Promise<Product[]> {
    return this.request<Product[]>('GET', '/buyer/favorites' + (before ? '?before=' + before : ''))
  }

  star(id: number, enabled: boolean): Promise<void> {
    return this.request<void>(enabled ? 'PUT' : 'DELETE', '/buyer/favorites/' + id)
  }

  notes(id: number, ranked: boolean): Promise<ProductNotes> {
    return this.request<ProductNotes>('GET', '/buyer/products/' + id + '/reviews' + (ranked ? '?sort=rating' : ''))
  }

  review(id: number, child: number, rating: number, text: string): Promise<void> {
    const data: Feedback = { seller_order_id: child, rating: rating, comment: text.trim() }
    return this.request<void>('POST', '/buyer/products/' + id + '/reviews', JSON.stringify(data))
  }

  addresses(): Promise<Address[]> { return this.request<Address[]>('GET', '/buyer/addresses') }

  async saveAddress(a: Address): Promise<number> {
    const body: AddressForm = { recipient: a.recipient.trim(), phone: a.phone.trim(), detail: a.detail.trim(), is_default: a.is_default }
    const result = await this.request<Created>(a.id ? 'PUT' : 'POST', '/buyer/addresses' +
      (a.id ? '/' + a.id : ''), JSON.stringify(body))
    return result.id
  }

  removeAddress(id: number): Promise<void> { return this.request<void>('DELETE', '/buyer/addresses/' + id) }

  cart(): Promise<Cart> { return this.request<Cart>('GET', '/buyer/cart') }

  update(id: number, quantity: number, selected: boolean): Promise<void> {
    const data: CartEdit = { selected: selected }
    if (quantity > 0) { data.quantity = quantity }
    return this.request<void>('PUT', '/buyer/cart/' + id, JSON.stringify(data))
  }

  async add(id: number): Promise<void> {
    const cart = await this.cart()
    const line = cart.items.find((row: CartLine) => row.product_id === id)
    await this.update(id, line ? line.quantity + 1 : 1, true)
  }

  remove(id: number): Promise<void> { return this.request<void>('DELETE', '/buyer/cart/' + id) }

  batch(action: string, version: number): Promise<void> {
    const data: Batch = { action: action, cart_version: version }
    return this.request<void>('POST', '/buyer/cart/batch', JSON.stringify(data))
  }

  async checkout(draft: Purchase, key: string): Promise<number> {
    const result = await this.request<Purchased>('POST', '/buyer/orders', JSON.stringify(draft), key)
    return result.order_id
  }

  async enqueue(draft: Purchase, key: string): Promise<number> {
    const result = await this.request<Receipt>('POST', '/buyer/order-requests', JSON.stringify(draft), key)
    return result.request_id
  }

  receipt(id: number): Promise<Receipt> { return this.request<Receipt>('GET', '/buyer/order-requests/' + id) }

  orders(before: number = 0): Promise<Summary[]> {
    const path = this.who.role === 'seller' ? '/seller/orders' : '/buyer/orders'
    return this.request<Summary[]>('GET', path + (before ? '?before=' + before : ''))
  }

  order(id: number): Promise<Order> { return this.request<Order>('GET', '/buyer/orders/' + id) }
  pay(id: number): Promise<void> { return this.request<void>('POST', '/buyer/orders/' + id + '/pay') }
  cancel(id: number): Promise<void> { return this.request<void>('POST', '/buyer/orders/' + id + '/cancel') }
  receive(id: number, child: number): Promise<void> {
    return this.request<void>('POST', '/buyer/orders/' + id + '/seller-orders/' + child + '/receive')
  }

  private guideGate: GuideGate = new GuideGate()
  private guideInFlight: boolean = false

  guidePending(): boolean { return this.guideInFlight }
  guideUntil(): number { return this.guideGate.until }
  canStartGuide(ai: boolean): boolean {
    return !this.guideInFlight && this.guideGate.allows(ai)
  }
  readonly guideListeners: Set<() => void> = new Set<() => void>()

  protected advanceSession(): number {
    const generation = super.advanceSession()
    this.guideGate = new GuideGate()
    this.notifyGuide()
    return generation
  }

  private notifyGuide(): void {
    this.guideListeners.forEach((refresh: () => void) => refresh())
  }

  async guide(body: GuideQuery): Promise<GuideResult> {
    const gate = this.guideGate
    const ai = body.semantic
    if (!this.canStartGuide(ai) || !gate.start(ai)) { throw new ApiError(0, 'guide_busy') }
    this.guideInFlight = true
    let retry = 0
    try {
      this.notifyGuide()
      const result = await this.request<GuideResult>('POST', '/buyer/guide', JSON.stringify(body))
      retry = result.retry_after_seconds
      return result
    } catch (e) {
      if (e instanceof ApiError) { retry = e.retryAfterSeconds }
      throw (e instanceof ApiError ? e : new ApiError(0, 'guide'))
    } finally {
      gate.finish(ai, retry)
      // A session change resets cooling state, but never releases the
      // outstanding transport until it actually finishes.
      this.guideInFlight = false
      this.notifyGuide()
    }
  }

  async saveProduct(id: number, listing: Listing): Promise<number> {
    const result = await this.request<Created>(id ? 'PUT' : 'POST', '/seller/products' +
      (id ? '/' + id : ''), JSON.stringify(listing))
    return result.id
  }

  publish(id: number, listed: boolean): Promise<void> {
    return this.request<void>('POST', '/seller/products/' + id + (listed ? '/list' : '/unlist'))
  }

  parcel(id: number): Promise<Parcel> { return this.request<Parcel>('GET', '/seller/orders/' + id) }

  ship(id: number, tracking: string): Promise<void> {
    const data: ShipmentRequest = { tracking: tracking.trim() }
    return this.request<void>('POST', '/seller/orders/' + id + '/ship', JSON.stringify(data))
  }

  private target(kind: string, id: number): string {
    if (kind === 'buyer' || kind === 'seller') { return '/admin/accounts/' + kind + '/' + id }
    if (kind === 'product' || kind === 'order') { return '/admin/' + kind + 's/' + id }
    throw new ApiError(0, 'input')
  }

  summary(kind: string, id: number): Promise<Object> {
    return this.request<Object>('GET', this.target(kind, id))
  }

  accountByEmail(kind: string, email: string): Promise<Object> {
    const value = email.trim()
    if (!['buyer', 'seller'].includes(kind) || !value.includes('@')) {
      throw new ApiError(0, 'input')
    }
    const body: ReviewEmailRequest = { email: value }
    return this.request<Object>('POST', '/admin/accounts/' + kind + '/lookup', JSON.stringify(body))
  }

  moderate(kind: string, id: number, action: string, reason: string): Promise<void> {
    if (!reason.trim() || kind === 'order' || (kind === 'product' ? action !== 'takedown' :
      !['ban','unban'].includes(action))) { throw new ApiError(0, 'input') }
    const data: ModerationRequest = { reason: reason.trim() }
    return this.request<void>('POST', this.target(kind, id) + '/' + action, JSON.stringify(data))
  }

  audit(kind: string, id: number): Promise<Trail> {
    return this.request<Trail>('GET', '/admin/audit?target=' + encodeURIComponent(kind) + '&id=' + id)
  }
}

interface ShipmentRequest { tracking: string }
interface ModerationRequest { reason: string }

interface Batch {
  action: string
  cart_version: number
}
