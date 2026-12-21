import { BACKEND_SEMANTIC_ENABLED } from './BackendConfig'
import type { GuideQuery } from './Models'
import { Product, ProductNotes, Review, price, displayTime } from './Models'
import { ApiError } from './Client'
import { GuidePresentation, presentGuide, unavailableGuide } from './Guide'
import { Screen, Action, ink, muted, teal, accent, surface, line, fieldSurface, fieldBorder, tinted, hero, heroText, noticeSurface } from './Screen'

// 买家目录、详情和导购共享同一工作区；切入口不等同于发出导购请求。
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


  @State guideOn: boolean = false
  @State guideText: string = ''
  @State guideCategory: string = ''
  @State guideBudget: string = ''
  @State guideCheapest: boolean = false
  @State guidePending: boolean = false
  @State guideRows: Product[] = []
  @State guideOutcome: GuidePresentation = new GuidePresentation()

  private resetGuideOutcome(): void {
    this.guideRows = []
    this.guideOutcome = new GuidePresentation()
  }

  // 两个按钮分别发 semantic:true/false；只按响应的真实来源呈现，不因按钮文案换标签。
  filterGuide(ai: boolean): void {
    if (!this.guideOn || this.ui.role !== 'buyer' || this.ui.tab !== '逛逛' ||
      !this.ui.api.who.id || (ai && !BACKEND_SEMANTIC_ENABLED)) { return }
    this.ui.run(async () => {
      this.resetGuideOutcome()
      this.guidePending = true
      try {
        const body: GuideQuery = { query: this.guideText, category: this.guideCategory,
          budget: this.guideBudget, cheapest: this.guideCheapest, semantic: ai }
        const result = await this.ui.api.guide(body)
        this.guideOutcome = presentGuide(ai, result)
        if (this.guideOutcome.showRows) { this.guideRows = result.products }
      } catch (e) {
        const status = e instanceof ApiError ? e.status : 0
        if (status === 400 || status === 401 || status === 403) {
          // 沿用 Screen.run 的业务提示和会话退出，不把鉴权错误说成 AI 没找到。
          throw (e instanceof Error ? e : new Error('guide request failed'))
        }
        this.guideOutcome = unavailableGuide(ai, 0, status === 429)
      } finally {
        this.guidePending = false
      }
    })
  }

  // 从订单跳来可带商品 ID；读后清零，下一次进入不会重复打开同一件。
  aboutToAppear(): void {
    const id = this.ui.productId
    this.ui.productId = 0
    if (id > 0) { this.open(id) } else { this.load('全部') }
  }

  // 用最后一条数据的 ID 作分页游标。最近浏览、收藏和普通搜索是不同 API。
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

  // 详情写入浏览轨迹后，再取评价和同类商品；数据齐了才替换详情状态。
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
      Column().width(3).height(36).borderRadius(2).backgroundColor(tinted)
      Column({ space: 5 }) {
        Text(item.name).fontColor(ink).fontSize(17).fontWeight(FontWeight.Bold)
        Text(item.category + '   /   店铺 ' + item.seller_id + '   /   库存 ' + item.stock)
          .fontColor(muted).fontSize(13)
      }.alignItems(HorizontalAlign.Start).layoutWeight(1)
      Text(price(item.price_cents) + '  ›').fontColor(accent).fontSize(17).fontWeight(FontWeight.Bold)
    }.width('100%').padding(14).backgroundColor(surface).border({ width: 1, color: line }).borderRadius(16)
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
        .constraintSize({ minHeight: 76 }).fontSize(15).fontColor(ink).placeholderColor(muted)
        .backgroundColor(fieldSurface).borderRadius(10).border({ width: 1, color: fieldBorder })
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
      }.width('100%').alignItems(HorizontalAlign.Start).padding(14).backgroundColor(surface).border({ width: 1, color: line }).borderRadius(14)
    })
  }

  @Builder
  guideFeedback() {
    Column({ space: 6 }) {
      Text(this.guideOutcome.title).fontSize(15).fontWeight(FontWeight.Bold)
        .fontColor(this.guideOutcome.tone === 'ai' ? Color.White : ink)
      if (this.guideOutcome.description) {
        Text(this.guideOutcome.description).fontSize(14).fontColor(muted)
      }
      if (this.guideOutcome.filters) {
        Text(this.guideOutcome.filters).fontSize(13)
          .fontColor(this.guideOutcome.tone === 'ai' ? heroText : muted)
      }
    }.width('100%').alignItems(HorizontalAlign.Start).padding(14).borderRadius(12)
      .backgroundColor(this.guideOutcome.tone === 'ai' ? hero :
        (this.guideOutcome.tone === 'notice' ? noticeSurface : tinted))
  }

  build() {
    Column({ space: 14 }) {
      if (this.product.id === 0) {
        Action({ label: this.guideOn ? '返回商品列表' : '帮我挑商品', quiet: this.guideOn, execute: () => {
          this.resetGuideOutcome()
          if (this.guideOn) { this.guideOn = false; this.load('全部') } else { this.guideOn = true }
        } })
        if (this.guideOn) {
          Column({ space: 12 }) {
            Text('智能导购 · 仅推荐有货商品').fontSize(20).fontColor(ink).fontWeight(FontWeight.Bold)
            TextInput({ placeholder: '例如：200元以内的无线鼠标，优先便宜', text: this.guideText })
              .constraintSize({ minHeight: 46 }).fontSize(15).fontColor(ink).placeholderColor(muted)
              .backgroundColor(fieldSurface).borderRadius(10).border({ width: 1, color: fieldBorder })
              .maxLength(160).onChange((v: string) => { this.guideText = v; this.resetGuideOutcome() })
            TextInput({ placeholder: '品类（可选）', text: this.guideCategory })
              .constraintSize({ minHeight: 46 }).fontSize(15).fontColor(ink).placeholderColor(muted)
              .backgroundColor(fieldSurface).borderRadius(10).border({ width: 1, color: fieldBorder })
              .maxLength(40).onChange((v: string) => { this.guideCategory = v; this.resetGuideOutcome() })
            TextInput({ placeholder: '最高预算（元，可选）', text: this.guideBudget })
              .constraintSize({ minHeight: 46 }).fontSize(15).fontColor(ink).placeholderColor(muted)
              .backgroundColor(fieldSurface).borderRadius(10).border({ width: 1, color: fieldBorder })
              .type(InputType.NUMBER_DECIMAL).maxLength(10).onChange((v: string) => { this.guideBudget = v; this.resetGuideOutcome() })
            Row({ space: 8 }) {
              Checkbox().selectedColor(teal).select(this.guideCheapest).onChange((v: boolean) => {
                this.guideCheapest = v
                this.resetGuideOutcome()
              })
              Text('低价优先').fontColor(ink).layoutWeight(1)
            }.width('100%')
            Text('请勿输入姓名、联系方式等个人资料。').fontSize(13).fontColor(muted)
            Action({ label: 'AI 推荐', execute: () => this.filterGuide(true) })
              .width('100%').enabled(BACKEND_SEMANTIC_ENABLED && !this.ui.busy && !this.guidePending)
            Action({ label: '按条件筛选（非AI）', quiet: true, execute: () => this.filterGuide(false) })
              .width('100%').enabled(!this.ui.busy && !this.guidePending)
            if (!BACKEND_SEMANTIC_ENABLED) {
              Text('当前未启用 AI 推荐。').fontSize(13).fontColor(muted)
            }
            if (this.guidePending) { Text('导购请求处理中，请稍候。').fontSize(13).fontColor(muted) }
          }.width('100%').alignItems(HorizontalAlign.Start).padding(14)
            .backgroundColor(surface).borderRadius(16).border({ width: 1, color: line })
          if (this.guideOutcome.title) { this.guideFeedback() }
          ForEach(this.guideRows, (item: Product) => { this.listing(item) })
        } else {
          Column({ space: 10 }) {
            TextInput({ placeholder: '搜索商品名称或描述', text: this.query })
              .constraintSize({ minHeight: 46 }).fontSize(15).fontColor(ink).placeholderColor(muted)
              .backgroundColor(fieldSurface).borderRadius(10).border({ width: 1, color: fieldBorder })
              .onChange((v: string) => { this.query = v })
            Row({ space: 8 }) {
              TextInput({ placeholder: '分类名称，可留空', text: this.category })
                .constraintSize({ minHeight: 46 }).fontSize(15).fontColor(ink).placeholderColor(muted)
                .backgroundColor(fieldSurface).borderRadius(10).border({ width: 1, color: fieldBorder })
                .layoutWeight(1).onChange((v: string) => { this.category = v })
              Action({ label: '搜索', execute: () => this.load('全部') })
            }
            Row({ space: 8 }) {
              ForEach(['全部','最近浏览','我的收藏'], (label: string) => {
                Action({ label: label, quiet: this.source !== label, execute: () => {
                  if (label === '全部') { this.query = ''; this.category = '' }
                  this.load(label)
                } }).layoutWeight(1)
              })
            }.width('100%')
          }.width('100%').alignItems(HorizontalAlign.Start).padding(14)
            .backgroundColor(surface).borderRadius(16).border({ width: 1, color: line })
          if (!this.list.length && !this.ui.busy) {
            Text('暂无可显示的商品').fontColor(muted).padding(16).width('100%').backgroundColor(tinted).borderRadius(12)
          }
          ForEach(this.list, (item: Product) => { this.listing(item) })
          if (this.more) { Action({ label: '更多商品', execute: () => this.load(this.source, true) }) }
        }
      } else {
        Action({ label: '‹ 返回列表', quiet: true, execute: () => { if (this.guideOn) { this.product = new Product() } else { this.load(this.source) } } })
        Column({ space: 11 }) {
          Text(this.product.name).fontSize(28).fontWeight(FontWeight.Bold).fontColor(ink)
          Text(price(this.product.price_cents)).fontSize(25).fontColor(accent).fontWeight(FontWeight.Bold)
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
        }.width('100%').alignItems(HorizontalAlign.Start).padding(18)
          .backgroundColor(surface).borderRadius(18).border({ width: 1, color: line })
        if (this.related.length) {
          Text('同类商品 · 按价差排序').fontSize(17).fontColor(ink).fontWeight(FontWeight.Bold)
          ForEach(this.related, (item: Product) => { this.listing(item) })
        }
        this.feedback()
      }
    }.width('100%').alignItems(HorizontalAlign.Start)
  }
}
