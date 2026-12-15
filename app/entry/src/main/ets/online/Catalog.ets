import { Product, ProductNotes, Review, price, displayTime } from './Models'
import { Screen, Action, ink, muted, teal, accent } from './Screen'

@Component
export struct Catalog {
  @ObjectLink ui: Screen
  @State query: string = ''
  @State category: string = ''
  @State source: string = '全部'
  @State list: Product[] = []
  @State more: boolean = false
  @State product: Product = new Product()
  @State related: Product[] = []
  @State notes: ProductNotes = new ProductNotes()
  @State ranked: boolean = false
  @State comment: string = ''
  @State score: number = 5

  aboutToAppear(): void {
    const id = this.ui.productId
    this.ui.productId = 0
    if (id > 0) { this.open(id) } else { this.load('全部') }
  }

  load(source: string, next: boolean = false): void {
    this.ui.run(async () => {
      const before = next && this.list.length ? this.list[this.list.length - 1].id : 0
      let rows: Product[] = []
      if (source === '最近浏览') { rows = await this.ui.api.recent() }
      else if (source === '我的收藏') { rows = await this.ui.api.favorites(before) }
      else { rows = await this.ui.api.products(this.query, this.category, before) }
      this.product = new Product()
      this.source = source
      this.list = next ? this.list.concat(rows) : rows
      this.more = rows.length === 50
    })
  }

  open(id: number): void {
    this.ui.run(async () => {
      const product = await this.ui.api.view(id)
      const notes = await this.ui.api.notes(id, false)
      const related = await this.ui.api.similar(id)
      this.notes = notes
      this.related = related
      this.ranked = false
      this.comment = ''
      this.score = 5
      this.product = product
    })
  }

  favorite(): void {
    this.ui.run(async () => {
      await this.ui.api.star(this.product.id, !this.notes.favorite)
      this.notes = await this.ui.api.notes(this.product.id, this.ranked)
    })
  }

  @Builder
  listing(item: Product) {
    Row({ space: 12 }) {
      Column({ space: 6 }) {
        Text(item.name).fontColor(ink).fontSize(17).fontWeight(FontWeight.Medium)
        Text(item.category + '   /   店铺 ' + item.seller_id + '   /   库存 ' + item.stock)
          .fontColor(muted).fontSize(12)
      }.alignItems(HorizontalAlign.Start).layoutWeight(1)
      Text(price(item.price_cents) + '  ›').fontColor(accent).fontWeight(FontWeight.Bold)
    }.width('100%').padding(16).backgroundColor(Color.White).borderRadius(16)
    .onClick(() => this.open(item.id))
  }

  @Builder
  feedback() {
    Row() {
      Text('购买评价').fontSize(18).fontColor(ink).fontWeight(FontWeight.Bold)
      Blank()
      Action({ label: this.ranked ? '改为最新优先' : '改为高分优先', quiet: true, execute: () => {
        this.ui.run(async () => {
          this.notes = await this.ui.api.notes(this.product.id, !this.ranked)
          this.ranked = !this.ranked
        })
      } })
    }.width('100%')
    if (this.notes.eligible_id > 0) {
      Text('已收货子单 #' + this.notes.eligible_id + '  ·  每件商品可评一次').fontSize(13).fontColor(muted)
      Row({ space: 10 }) {
        ForEach([1,2,3,4,5], (n: number) => {
          Text(n <= this.score ? '★' : '☆').fontSize(30).fontColor(accent).onClick(() => { this.score = n })
        })
      }
      TextArea({ placeholder: '分享使用感受，请勿填写联系方式', text: this.comment })
        .maxLength(500).onChange((v: string) => { this.comment = v })
      Action({ label: '发布 ' + this.score + ' 星评价', execute: () => {
        this.ui.run(async () => {
          await this.ui.api.review(this.product.id, this.notes.eligible_id, this.score, this.comment)
          this.comment = ''
          this.notes = await this.ui.api.notes(this.product.id, this.ranked)
        })
      } })
    }
    if (!this.notes.reviews.length) { Text('还没有评价').fontColor(muted) }
    ForEach(this.notes.reviews, (note: Review) => {
      Column({ space: 6 }) {
        Text(note.rating + ' 星    ' + displayTime(note.created_at)).fontSize(13).fontColor(teal)
        Text(note.comment).fontSize(15).fontColor(ink)
      }.width('100%').alignItems(HorizontalAlign.Start).padding(14).backgroundColor(Color.White).borderRadius(14)
    })
  }

  build() {
    Column({ space: 12 }) {
      if (this.product.id === 0) {
        TextInput({ placeholder: '搜索商品名称或描述', text: this.query })
          .onChange((v: string) => { this.query = v })
        Row({ space: 8 }) {
          TextInput({ placeholder: '分类名称，可留空', text: this.category })
            .layoutWeight(1).onChange((v: string) => { this.category = v })
          Action({ label: '搜索', execute: () => this.load('全部') })
        }
        Row({ space: 8 }) {
          ForEach(['全部','最近浏览','我的收藏'], (label: string) => {
            Action({ label: label, quiet: this.source !== label, execute: () => {
              if (label === '全部') { this.query = ''; this.category = '' }
              this.load(label)
            } })
          })
        }
        if (!this.list.length && !this.ui.busy) { Text('暂无可显示的商品').fontColor(muted).padding(18) }
        ForEach(this.list, (item: Product) => { this.listing(item) })
        if (this.more) { Action({ label: '更多商品', execute: () => this.load(this.source, true) }) }
      } else {
        Action({ label: '‹ 返回列表', quiet: true, execute: () => this.load(this.source) })
        Text(this.product.name).fontSize(25).fontWeight(FontWeight.Bold).fontColor(ink)
        Text(price(this.product.price_cents)).fontSize(25).fontColor(accent)
        Text('商品 #' + this.product.id + '    店铺 ' + this.product.seller_id + '    剩余 ' + this.product.stock)
          .fontColor(muted).fontSize(13)
        Text(this.product.description).fontColor(ink)
        Row({ space: 10 }) {
          Action({ label: this.notes.favorite ? '取消收藏' : '收藏', quiet: true, execute: () => this.favorite() })
          Action({ label: '加入购物车', execute: () => {
            this.ui.run(async () => {
              await this.ui.api.add(this.product.id)
              this.ui.notice = '已加入购物车'
            })
          } }).enabled(this.product.stock > 0)
        }
        if (this.related.length) {
          Text('同类商品 · 按价差排序').fontSize(17).fontColor(ink).fontWeight(FontWeight.Bold)
          ForEach(this.related, (item: Product) => { this.listing(item) })
        }
        this.feedback()
      }
    }.width('100%').alignItems(HorizontalAlign.Start)
  }
}
