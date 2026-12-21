import { Listing, Product, Audit, price, statusName, displayTime } from './Models'
import { Screen, Action, ink, muted, accent, teal, surface, line, fieldSurface, fieldBorder, tinted } from './Screen'
import { positive } from './Shop'
import { ApiError } from './Client'

// 卖家商品工作区：保存草稿和上架是独立操作，平台下架的商品不提供重上架按钮。
@Component
export struct SellerCatalog {
  @ObjectLink ui: Screen
  @State rows: Product[] = []
  @State editing: boolean = false
  @State editingProductId: number = 0
  @State name: string = ''
  @State category: string = ''
  @State description: string = ''
  @State amount: string = ''
  @State stock: string = ''
  @State more: boolean = false

  aboutToAppear(): void { this.load() }

  async refresh(next: boolean): Promise<void> {
    const rows = await this.ui.api.products('', '', next ? this.rows[this.rows.length - 1].id : 0)
    this.rows = next ? this.rows.concat(rows) : rows
    this.more = rows.length === 50
  }

  load(next: boolean = false): void {
    this.ui.run(() => this.refresh(next))
  }

  edit(p: Product): void {
    this.editingProductId = p.id
    this.name = p.name
    this.category = p.category
    this.description = p.description
    this.amount = p.id ? (p.price_cents / 100).toFixed(2) : ''
    this.stock = String(p.stock)
    this.editing = true
  }

  // 表单金额用元输入；提交前转成整数分，存货数量仍是整数件。
  save(): void {
    this.ui.run(async () => {
      if (!/^\d{1,7}(\.\d{1,2})?$/.test(this.amount) || !/^\d{1,7}$/.test(this.stock)) {
        throw new ApiError(0, 'input')
      }
      const body: Listing = {
        name: this.name.trim(), category: this.category.trim(), description: this.description,
        price_cents: Math.round(Number(this.amount) * 100), stock: Number(this.stock)
      }
      const id = await this.ui.api.saveProduct(this.editingProductId, body)
      this.editing = false
      this.ui.notice = '商品 #' + id + ' 已保存'
      await this.refresh(false)
    })
  }

  build() {
    Column({ space: 14 }) {
      if (this.editing) {
        Column({ space: 11 }) {
          Text(this.editingProductId ? '编辑商品 #' + this.editingProductId : '新建商品草稿').fontColor(ink).fontSize(22).fontWeight(FontWeight.Bold)
          TextInput({ text: this.name, placeholder: '商品名称' })
            .constraintSize({ minHeight: 46 }).fontSize(15).fontColor(ink).placeholderColor(muted)
            .backgroundColor(fieldSurface).borderRadius(10).border({ width: 1, color: fieldBorder })
            .maxLength(100).onChange((v: string) => { this.name = v })
          TextInput({ text: this.category, placeholder: '分类' })
            .constraintSize({ minHeight: 46 }).fontSize(15).fontColor(ink).placeholderColor(muted)
            .backgroundColor(fieldSurface).borderRadius(10).border({ width: 1, color: fieldBorder })
            .maxLength(40).onChange((v: string) => { this.category = v })
          TextArea({ text: this.description, placeholder: '商品描述' })
            .constraintSize({ minHeight: 76 }).fontSize(15).fontColor(ink).placeholderColor(muted)
            .backgroundColor(fieldSurface).borderRadius(10).border({ width: 1, color: fieldBorder })
            .maxLength(2000)
            .onChange((v: string) => { this.description = v })
          Text('单价（元）').fontColor(muted)
          TextInput({ text: this.amount, placeholder: '最多两位小数' })
            .constraintSize({ minHeight: 46 }).fontSize(15).fontColor(ink).placeholderColor(muted)
            .backgroundColor(fieldSurface).borderRadius(10).border({ width: 1, color: fieldBorder })
            .type(InputType.NUMBER_DECIMAL)
            .onChange((v: string) => { this.amount = v })
          Text('可售库存（件）').fontColor(muted)
          TextInput({ text: this.stock })
            .constraintSize({ minHeight: 46 }).fontSize(15).fontColor(ink).placeholderColor(muted)
            .backgroundColor(fieldSurface).borderRadius(10).border({ width: 1, color: fieldBorder })
            .type(InputType.Number).onChange((v: string) => { this.stock = v })
          Row({ space: 10 }) {
            Action({ label: '保存', execute: () => this.save() })
            Action({ label: '取消', quiet: true, execute: () => { this.editing = false } })
          }
        }.width('100%').alignItems(HorizontalAlign.Start).padding(14)
          .backgroundColor(surface).borderRadius(16).border({ width: 1, color: line })
      } else {
        Row({ space: 10 }) {
          Action({ label: '＋ 新商品', execute: () => this.edit(new Product()) })
          Action({ label: '刷新', quiet: true, execute: () => this.load() })
        }
        ForEach(this.rows, (p: Product) => {
          Column({ space: 10 }) {
            Text('#' + p.id + '   ' + p.name).fontColor(ink).fontWeight(FontWeight.Bold).fontSize(18)
            Text(statusName(p.status) + '   ·   ' + price(p.price_cents) + '   ·   库存 ' + p.stock).fontColor(muted)
            if (p.status !== 'blocked') {
              Row({ space: 10 }) {
                Action({ label: '编辑', quiet: true, execute: () => this.edit(p) })
                Action({ label: p.status === 'listed' ? '下架' : '上架', execute: () => {
                  this.ui.run(async () => {
                    await this.ui.api.publish(p.id, p.status !== 'listed')
                    await this.refresh(false)
                  })
                } })
              }
            }
          }.width('100%').alignItems(HorizontalAlign.Start).padding(16).backgroundColor(surface).border({ width: 1, color: line }).borderRadius(16)
        })
        if (this.more) { Action({ label: '更多商品', execute: () => this.load(true) }) }
      }
    }.width('100%').alignItems(HorizontalAlign.Start)
  }
}

class StoreSummary {
  id: number = 0
  seller_id: number = 0
  total_cents: number = 0
  status: string = ''
}

class Projection {
  id: number = 0
  status: string = ''
  email: string = ''
  masked_email: string = ''
  seller_id: number = 0
  buyer_id: number = 0
  price_cents: number = 0
  stock: number = 0
  total_cents: number = 0
  seller_orders: StoreSummary[] = []
}

// 管理员只读取所选目标的投影；订单仅可查询，账号和商品的处置由服务端授权。
@Component
export struct AdminDesk {
  @ObjectLink ui: Screen
  @State kind: string = 'buyer'
  @State numberText: string = ''
  @State summary: Projection = new Projection()
  @State reason: string = ''
  @State logs: Audit[] = []
  @State confirm: boolean = false
  private kinds: string[] = ['buyer','seller','product','order']
  private labels: string[] = ['买家','卖家','商品','订单']

  reset(): void {
    this.summary = new Projection()
    this.reason = ''
    this.logs = []
    this.confirm = false
  }

  // 邮箱查询只给买家/卖家；若请求返回前输入目标已改，就不覆盖当前结果。
  query(): void {
    this.reset()
    this.ui.run(async () => {
      const kind = this.kind
      const query = this.numberText.trim()
      const result = ['buyer', 'seller'].includes(kind) && query.includes('@')
        ? await this.ui.api.accountByEmail(kind, query)
        : await this.ui.api.summary(kind, positive(query))
      if (this.kind === kind && this.numberText.trim() === query) {
        this.summary = result as Projection
      }
    })
  }

  actionLabel(): string {
    if (this.kind === 'product') { return '平台下架' }
    return this.summary.status === 'active' ? '封禁' : '解封'
  }

  // 第一次点击只进入确认态；真正处置需要原因，成功后重新取目标状态。
  apply(): void {
    if (!this.confirm) { this.confirm = true; return }
    this.ui.run(async () => {
      const action = this.kind === 'product' ? 'takedown' : (this.summary.status === 'active' ? 'ban' : 'unban')
      const id = this.summary.id
      await this.ui.api.moderate(this.kind, id, action, this.reason)
      this.reset()
      this.summary = await this.ui.api.summary(this.kind, id) as Projection
      this.ui.notice = '操作已记录'
    })
  }

  build() {
    Column({ space: 14 }) {
      Column({ space: 11 }) {
        Text('审核查询').fontColor(ink).fontSize(22).fontWeight(FontWeight.Bold)
        Row({ space: 6 }) {
          ForEach(this.labels, (name: string, i: number) => {
            Action({ label: name, quiet: this.kind !== this.kinds[i], execute: () => {
              this.reset()
              this.numberText = ''
              this.kind = this.kinds[i]
            } }).layoutWeight(1)
          })
        }.width('100%')
        Row({ space: 8 }) {
          TextInput({ text: this.numberText, placeholder: ['buyer', 'seller'].includes(this.kind) ? '输入编号或完整邮箱' : '输入准确编号' })
            .constraintSize({ minHeight: 46 }).fontSize(15).fontColor(ink).placeholderColor(muted)
            .backgroundColor(fieldSurface).borderRadius(10).border({ width: 1, color: fieldBorder })
            .type(['buyer', 'seller'].includes(this.kind) ? InputType.Normal : InputType.Number).maxLength(254)
            .onChange((v: string) => { this.reset(); this.numberText = v }).layoutWeight(1)
          Action({ label: '查询', execute: () => this.query() })
        }.width('100%')
      }.width('100%').alignItems(HorizontalAlign.Start).padding(14)
        .backgroundColor(surface).borderRadius(16).border({ width: 1, color: line })
      if (this.summary.id > 0) {
        Column({ space: 10 }) {
          Text('#' + this.summary.id + '   ·   ' + statusName(this.summary.status)).fontColor(ink).fontSize(20)
          if (this.kind === 'order') {
            Text('买家 #' + this.summary.buyer_id + '   ·   ' + price(this.summary.total_cents)).fontColor(ink)
            ForEach(this.summary.seller_orders, (row: StoreSummary) => {
              Text('子单 #' + row.id + '   店铺 ' + row.seller_id + '   ' + price(row.total_cents) +
                '   ' + statusName(row.status)).fontColor(muted)
            })
          } else if (this.kind === 'product') {
            Text('店铺 ' + this.summary.seller_id + '   ·   ' + price(this.summary.price_cents) +
              '   ·   库存 ' + this.summary.stock).fontColor(ink)
          } else {
            Text(this.summary.email || this.summary.masked_email).fontColor(muted)
          }
          if (this.kind !== 'order' && this.summary.status !== 'blocked') {
            TextArea({ text: this.reason, placeholder: '操作原因（必填，勿含联系方式）' })
              .constraintSize({ minHeight: 76 }).fontSize(15).fontColor(ink).placeholderColor(muted)
              .backgroundColor(fieldSurface).borderRadius(10).border({ width: 1, color: fieldBorder })
              .maxLength(200).onChange((v: string) => { this.reason = v; this.confirm = false })
            if (this.confirm) {
              Text('请核对编号和原因。封禁会影响尚未完成的订单。').fontColor(accent)
            }
            Action({ label: (this.confirm ? '确认' : '') + this.actionLabel(), danger: true,
              execute: () => this.apply() }).enabled(this.reason.trim().length > 0)
          }
          Action({ label: '查看操作审计', quiet: true, execute: () => {
            this.ui.run(async () => {
              this.logs = (await this.ui.api.audit(this.kind, this.summary.id)).records
            })
          } })
        }.width('100%').alignItems(HorizontalAlign.Start).padding(14)
          .backgroundColor(tinted).borderRadius(16)
        ForEach(this.logs, (row: Audit) => {
          Column({ space: 6 }) {
            Text(displayTime(row.created_at) + '   管理员 #' + row.admin_id).fontColor(muted).fontSize(13)
            Text(row.action + '  ·  ' + row.reason).fontColor(ink)
          }.alignItems(HorizontalAlign.Start).padding(12).width('100%').backgroundColor(surface).border({ width: 1, color: line }).borderRadius(12)
        })
      }
    }.width('100%').alignItems(HorizontalAlign.Start)
  }
}
