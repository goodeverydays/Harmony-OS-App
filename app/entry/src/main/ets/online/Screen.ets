import { Shop } from './Shop'
import { explain } from './Client'
import { Parcel, price, displayTime, eventName, Line, Moment, statusName } from './Models'

// Shared presentation palette for the online storefront and role workspaces.
export const canvas: string = '#F5F1E9'
export const surface: string = '#FFFEFA'
export const ink: string = '#20362F'
export const teal: string = '#155344'
export const muted: string = '#53645C'
export const accent: string = '#994225'
export const line: string = '#E3DBCE'
export const fieldBorder: string = '#829085'
export const fieldSurface: string = '#FAF8F2'
export const tinted: string = '#E5EEE6'
export const hero: string = '#143E34'
export const heroText: string = '#D4E8DA'
export const brass: string = '#D4AD68'
export const noticeSurface: string = '#F8EBD3'
export const warningBorder: string = '#E8D4AF'

// 工作区共享的可观察状态；组件自己的搜索词、表单输入仍由各组件管理。
@Observed
export class Screen {
  api: Shop = new Shop()
  role: string = ''
  tab: string = '逛逛'
  busy: boolean = false
  notice: string = ''
  receiptId: string = ''
  orderId: number = 0
  productId: number = 0

  // 避免界面动作重叠，同时集中设置忙碌状态和用户提示。
  // 这不是服务端幂等机制：结算仍要走独立的请求键。
  async run(task: () => Promise<void>): Promise<void> {
    if (this.busy) { return }
    this.busy = true
    this.notice = ''
    try {
      await task()
    } catch (e) {
      this.notice = explain(e as Error)
    } finally {
      // Reset through the observed instance so the previous workspace is
      // unmounted even when the server revoked the token during a request.
      if (this.role && !this.api.who.id) {
        this.role = ''
        this.tab = '逛逛'
        this.receiptId = ''
        this.orderId = 0
        this.productId = 0
      }
      this.busy = false
    }
  }

  go(tab: string): void {
    this.notice = ''
    this.tab = tab
  }
}

// 组件只统一按钮外观和回调入口；传入的 execute 决定具体业务动作。
@Component
export struct Action {
  @Prop label: string
  @Prop quiet: boolean = false
  @Prop danger: boolean = false
  execute: () => void = () => {}

  build() {
    Button(this.label, { type: ButtonType.Normal })
      .constraintSize({ minHeight: 44 }).borderRadius(11).fontSize(14).fontWeight(FontWeight.Medium)
      .padding({ left: 12, right: 12, top: 9, bottom: 9 })
      .fontColor(this.danger || !this.quiet ? Color.White : teal)
      .backgroundColor(this.danger ? accent : (this.quiet ? tinted : teal))
      .onClick(() => this.execute())
  }
}

@Component
export struct ParcelCard {
  // 订单刷新会替换子单快照；用 @Prop 接收新数据，不在卡片内复制订单状态。
  @Prop item: Parcel = new Parcel()
  openProduct?: (id: number) => void

  build() {
    Column({ space: 10 }) {
      Text('店铺 ' + this.item.seller_id + '   ·   子单 #' + this.item.id)
        .fontSize(13).fontColor(muted)
      Row() {
        Text(statusName(this.item.status)).fontWeight(FontWeight.Bold).fontColor(ink)
        Blank()
        Text(price(this.item.total_cents)).fontColor(accent).fontWeight(FontWeight.Bold)
      }.width('100%')
      ForEach(this.item.items, (line: Line) => {
        Text(line.name + '   × ' + line.quantity + '   ·   ' + price(line.price_cents))
          .fontSize(15).fontColor(this.openProduct ? teal : ink)
          .onClick(() => { if (this.openProduct) { this.openProduct(line.product_id) } })
      })
      if (this.item.address) {
        Text(this.item.address.recipient + '  ' + this.item.address.phone + '  ' + this.item.address.detail)
          .fontSize(14).fontColor(ink)
      }
      if (this.item.tracking) {
        Text('物流单号  ' + this.item.tracking).fontSize(14).fontColor(muted)
      }
      Divider().color(line)
      ForEach(this.item.timeline, (event: Moment) => {
        Text('●  ' + eventName(event.event) + '    ' + displayTime(event.at)).fontColor(teal).fontSize(13)
      })
      if (this.item.status === 'invalid') {
        Text('此子单已失效。模拟付款记录保留，未发生真实退款。').fontSize(14).fontColor(accent)
      }
    }.width('100%').alignItems(HorizontalAlign.Start).padding(16).backgroundColor(surface).borderRadius(16).border({ width: 1, color: line })
  }
}
