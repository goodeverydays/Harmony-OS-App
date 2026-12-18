import { Shop } from './Shop'
import { explain } from './Client'
import { Parcel, price, displayTime, eventName, Line, Moment, statusName } from './Models'

export const ink: string = '#12383A'
export const teal: string = '#08685C'
export const muted: string = '#536A6B'
export const accent: string = '#AF4627'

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

  async run(task: () => Promise<void>): Promise<void> {
    if (this.busy) { return }
    this.busy = true
    this.notice = ''
    try {
      await task()
    } catch (e) {
      this.notice = explain(e as Error)
    } finally {
      this.reconcileSession()
      this.busy = false
    }
  }

  guideExpired(api: Shop, generation: number): void {
    if (this.api !== api || api.sessionGeneration !== generation + 1 || api.who.id) { return }
    this.reconcileSession()
    this.notice = '登录信息无效或会话已结束，请重新登录'
  }

  private reconcileSession(): void {
    if (this.role && !this.api.who.id) {
      this.role = ''
      this.tab = '逛逛'
      this.receiptId = ''
      this.orderId = 0
      this.productId = 0
    }
  }

  go(tab: string): void {
    this.notice = ''
    this.tab = tab
  }
}

@Component
export struct Action {
  @Prop label: string
  @Prop quiet: boolean = false
  @Prop danger: boolean = false
  execute: () => void = () => {}

  build() {
    Button(this.label, { type: ButtonType.Normal })
      .height(40).borderRadius(12).fontSize(14).padding({ left: 14, right: 14 })
      .fontColor(this.quiet ? ink : Color.White)
      .backgroundColor(this.danger ? accent : (this.quiet ? '#E1EFEB' : teal))
      .onClick(() => this.execute())
  }
}

@Component
export struct ParcelCard {
  // Order reloads replace this snapshot; keep the card in sync with the parent.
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
      Divider()
      ForEach(this.item.timeline, (event: Moment) => {
        Text('●  ' + eventName(event.event) + '    ' + displayTime(event.at)).fontColor(teal).fontSize(13)
      })
      if (this.item.status === 'invalid') {
        Text('此子单已失效。模拟付款记录保留，未发生真实退款。').fontSize(14).fontColor(accent)
      }
    }.width('100%').alignItems(HorizontalAlign.Start).padding(16).backgroundColor(Color.White).borderRadius(16)
  }
}
