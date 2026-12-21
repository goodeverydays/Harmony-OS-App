import { positive } from './Shop'
import { Order, Parcel, Receipt, Summary, price, displayTime, statusName } from './Models'
import { Action, ParcelCard, Screen, ink, muted, accent, teal, surface, line, fieldSurface, fieldBorder, tinted } from './Screen'

// 买家看主单和分店子单；卖家看属于自己店铺的子单。
@Component
export struct Orders {
  @ObjectLink ui: Screen
  @State rows: Summary[] = []
  @State order: Order = new Order()
  @State parcel: Parcel = new Parcel()
  @State tracking: string = ''
  @State receipt: Receipt = new Receipt()
  @State more: boolean = false
  @State filter: string = ''
  @State confirming: string = ''

  aboutToAppear(): void {
    const id = this.ui.orderId
    this.ui.orderId = 0
    if (id > 0) { this.open(id) }
    else { this.load() }
  }

  load(next: boolean = false): void {
    this.ui.run(async () => {
      const rows = await this.ui.api.orders(next ? this.rows[this.rows.length - 1].id : 0)
      this.rows = next ? this.rows.concat(rows) : rows
      this.more = rows.length === 30
      this.order = new Order()
      this.parcel = new Parcel()
      this.confirming = ''
    })
  }

  open(id: number): void {
    this.ui.run(async () => {
      this.confirming = ''
      this.tracking = ''
      if (this.ui.role === 'seller') { this.parcel = await this.ui.api.parcel(id) }
      else { this.order = await this.ui.api.order(id) }
    })
  }

  // 同一个动作第二次确认才提交；提交成功后按身份重取详情，不直接猜订单新状态。
  mutate(label: string, action: () => Promise<void>): void {
    if (this.confirming !== label) { this.confirming = label; return }
    this.ui.run(async () => {
      this.confirming = ''
      await action()
      if (this.ui.role === 'seller') { this.parcel = await this.ui.api.parcel(this.parcel.id) }
      else { this.order = await this.ui.api.order(this.order.id) }
    })
  }

  // 排队只凭 request_id 查进度；出现 order_id 后才提供查看订单入口。
  @Builder
  queuePanel() {
    Row({ space: 8 }) {
      TextInput({ text: this.ui.receiptId, placeholder: '输入排队凭证编号' })
        .constraintSize({ minHeight: 46 }).fontSize(15).fontColor(ink).placeholderColor(muted)
        .backgroundColor(fieldSurface).borderRadius(10).border({ width: 1, color: fieldBorder })
        .type(InputType.Number)
        .onChange((v: string) => { this.ui.receiptId = v; this.receipt = new Receipt() }).layoutWeight(1)
      Action({ label: '查询凭证', execute: () => {
        this.ui.run(async () => { this.receipt = await this.ui.api.receipt(positive(this.ui.receiptId)) })
      } })
    }.width('100%').padding(10).backgroundColor(surface).borderRadius(14).border({ width: 1, color: line })
    if (this.receipt.request_id) {
      Text('凭证 #' + this.receipt.request_id + '  ·  ' + statusName(this.receipt.state)).fontColor(ink)
      if (this.receipt.order_id) {
        Action({ label: '查看订单 #' + this.receipt.order_id, execute: () => this.open(this.receipt.order_id || 0) })
      } else if (this.receipt.state === 'rejected') {
        Text(this.receipt.reason === 'cart_changed' ? '购物车已修改，保留了你的编辑。请重新确认。' :
          '价格、库存或地址已变化，请重新确认。').fontColor(accent)
        Action({ label: '重新核对购物车', execute: () => this.ui.go('购物车') })
      }
    } else if (this.ui.receiptId) {
      Text('记下凭证编号，稍后可查询进度。排队不代表付款。').fontSize(13).fontColor(muted)
    }
  }

  @Builder
  buyerDetail() {
    Text('主订单 #' + this.order.id + '   ·   ' + statusName(this.order.status)).fontColor(ink).fontSize(22).fontWeight(FontWeight.Bold)
    Text('整单金额  ' + price(this.order.total_cents)).fontSize(20).fontWeight(FontWeight.Bold).fontColor(accent)
    Text(this.order.address.recipient + '  ' + this.order.address.phone + '  ' + this.order.address.detail).fontColor(muted)
    if (this.order.status === 'pending') {
      Text('付款期限  ' + displayTime(this.order.expires_at)).fontSize(13).fontColor(muted)
      Text('仅模拟支付，不会实际扣款。').fontSize(14).fontColor(accent)
      Row({ space: 8 }) {
        Action({ label: this.confirming === 'pay' ? '确认模拟支付' : '模拟支付',
          execute: () => this.mutate('pay', () => this.ui.api.pay(this.order.id)) })
        Action({ label: this.confirming === 'cancel' ? '确认取消' : '取消订单', quiet: true,
          execute: () => this.mutate('cancel', () => this.ui.api.cancel(this.order.id)) })
      }
    }
    Text('点商品名称可查看商品和评价').fontColor(muted).fontSize(13)
    ForEach(this.order.seller_orders, (child: Parcel) => {
      ParcelCard({ item: child, openProduct: (id: number) => { this.ui.productId = id; this.ui.go('逛逛') } })
      if (child.status === 'shipped') {
        Action({ label: this.confirming === String(child.id) ? '确认已收到货' : '确认收货',
          execute: () => this.mutate(String(child.id), () => this.ui.api.receive(this.order.id, child.id)) })
      }
    })
  }

  build() {
    Column({ space: 14 }) {
      if (this.order.id || this.parcel.id) {
        Row({ space: 10 }) {
          Action({ label: '‹ 订单列表', quiet: true, execute: () => this.load() })
          Action({ label: '刷新详情', quiet: true, execute: () => this.open(this.order.id || this.parcel.id) })
        }
        if (this.order.id) {
          this.buyerDetail()
        } else {
          ParcelCard({ item: this.parcel })
          if (this.parcel.status === 'paid') {
            TextInput({ text: this.tracking, placeholder: '物流单号' })
              .constraintSize({ minHeight: 46 }).fontSize(15).fontColor(ink).placeholderColor(muted)
              .backgroundColor(fieldSurface).borderRadius(10).border({ width: 1, color: fieldBorder })
              .maxLength(100)
              .onChange((v: string) => { this.tracking = v; this.confirming = '' })
            Action({ label: this.confirming === 'ship' ? '确认发货' : '发货',
              execute: () => this.mutate('ship', () => this.ui.api.ship(this.parcel.id, this.tracking)) })
              .enabled(this.tracking.trim().length > 0)
          }
        }
      } else {
        if (this.ui.role === 'buyer') { this.queuePanel() }
        Row({ space: 8 }) {
          TextInput({ text: this.filter, placeholder: '按状态筛选已加载订单' })
            .constraintSize({ minHeight: 46 }).fontSize(15).fontColor(ink).placeholderColor(muted)
            .backgroundColor(fieldSurface).borderRadius(10).border({ width: 1, color: fieldBorder })
            .layoutWeight(1)
            .onChange((v: string) => { this.filter = v.trim() })
          Action({ label: '刷新', quiet: true, execute: () => this.load() })
        }
        if (!this.rows.length && !this.ui.busy) { Text('暂无订单').fontColor(muted).width('100%').padding(16).backgroundColor(tinted).borderRadius(12) }
        ForEach(this.rows, (row: Summary) => {
          if (statusName(row.status).includes(this.filter)) {
            Column({ space: 8 }) {
              Row() {
                Text('#' + row.id + '   ' + statusName(row.status)).fontColor(ink).fontWeight(FontWeight.Bold)
                Blank()
                Text(price(row.total_cents) + '   ›').fontColor(accent).fontWeight(FontWeight.Bold)
              }.width('100%')
              Text(displayTime(row.created_at)).fontSize(13).fontColor(muted)
            }.width('100%').alignItems(HorizontalAlign.Start).padding(16).borderRadius(16)
            .backgroundColor(surface).border({ width: 1, color: line }).onClick(() => this.open(row.id))
          }
        })
        if (this.more) { Action({ label: '加载更多', execute: () => this.load(true) }) }
      }
    }.width('100%').alignItems(HorizontalAlign.Start)
  }
}
