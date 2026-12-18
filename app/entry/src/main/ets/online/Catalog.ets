import { BACKEND_SEMANTIC_ENABLED } from './BackendConfig'
import type { GuideQuery } from './Models'
import { Product, ProductNotes, Review, price, displayTime } from './Models'
import { Screen, Action, ink, muted, teal, accent } from './Screen'
import { ApiError, explain } from './Client'
import { Shop } from './Shop'
import { guideState } from './Guide'
import { uiObserver } from '@kit.ArkUI'

@Component
export struct Catalog {
  @ObjectLink @Watch('screenChanged') ui: Screen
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
  @State guideRows: Product[] = []
  @State guideReason: string = ''
  @State guideFiltersText: string = ''
  @State guideRetryLabel: boolean = false
  @State guidePending: boolean = false
  @State guideWait: number = 0
  private owner?: Shop
  private session: number = -1
  private revision: number = 0
  private guideTimer: number = -1

  editGuide(): void {
    this.revision++
    this.guideRows = []
    this.guideReason = ''
    this.guideFiltersText = ''
    this.guideRetryLabel = false
  }

  closeGuide(): void {
    this.guideOn = false
    this.editGuide()
    clearTimeout(this.guideTimer)
  }

  screenChanged(): void {
    if (this.guideOn && this.ui.tab !== '逛逛') { this.closeGuide() }
  }

  private pageEvent = (info: uiObserver.RouterPageInfo): void => {
    if (info.state === uiObserver.RouterPageState.ON_PAGE_HIDE) { this.closeGuide() }
  }

  private refreshGuide = (): void => {
    clearTimeout(this.guideTimer)
    const api = this.owner
    if (!api) { return }
    if (this.session !== api.sessionGeneration || api !== this.ui.api) {
      this.closeGuide()
      this.session = api.sessionGeneration
      this.guideText = ''
      this.guideCategory = ''
      this.guideBudget = ''
      this.guideCheapest = false
    }
    if (!this.guideOn) { return }
    this.guidePending = api.guidePending()
    const left = Math.max(0, api.guideUntil() - Date.now())
    this.guideWait = Math.ceil(left / 1000)
    if (left > 0) { this.guideTimer = setTimeout(this.refreshGuide, Math.min(1000, left)) }
  }

  async filterGuide(ai: boolean): Promise<void> {
    const ui = this.ui
    const api = ui.api
    const generation = api.sessionGeneration
    if (!this.guideOn || this.owner !== api || this.session !== generation || ui.busy ||
      ui.tab !== '逛逛' || ui.role !== 'buyer' || !api.who.id ||
      (ai && !BACKEND_SEMANTIC_ENABLED) || !api.canStartGuide(ai)) { return }
    this.editGuide()
    const ticket = this.revision
    const current = (): boolean => this.ui === ui && api === ui.api && generation === api.sessionGeneration &&
      ticket === this.revision && this.guideOn && this.owner === api && !ui.busy && ui.tab === '逛逛' && ui.role === 'buyer'
    const body: GuideQuery = { query: this.guideText, category: this.guideCategory,
      budget: this.guideBudget, cheapest: this.guideCheapest, semantic: ai }
    try {
      const result = await api.guide(body)
      if (!current()) { return }
      const rows: Product[] = Array.isArray(result.products) ? result.products : []
      const state = guideState(ai, result.mode, result.guide_state, result.ranking_source, rows.length)
      if (state === 'ai_matches' || state === 'rules_selected') {
        this.guideRows = rows
        const bound = result.filters
        if (bound) {
          const labels: string[] = []
          if (bound.max_cents > 0) { labels.push('预算 ≤ ' + price(bound.max_cents)) }
          if (bound.category) { labels.push('品类：' + bound.category) }
          if (bound.cheapest) { labels.push('低价优先') }
          this.guideFiltersText = labels.join(' · ')
        }
        this.guideReason = ai ? 'AI推荐 · 有货商品' :
          (rows.length ? '按条件筛选（非AI）· 有货商品' : '按条件筛选（非AI）· 暂无符合条件的商品')
      } else if (state === 'ai_no_match') {
        this.guideReason = 'AI未找到可确认的商品，请尝试调整条件。'
      } else if (state === 'ai_insufficient_evidence') {
        this.guideReason = '可用商品或推荐依据不足，请调整条件。'
      } else if (ai) {
        this.guideRetryLabel = true
        this.guideReason = 'AI 暂不可用。可以手动重试，或按条件筛选。'
      } else {
        this.guideReason = '条件筛选暂不可用，请稍后手动重试。'
      }
    } catch (e) {
      const status = e instanceof ApiError ? e.status : 0
      if (status === 401) { ui.guideExpired(api, generation) }
      if (!current()) { return }
      if (status === 400 || status === 401 || status === 403 || (status === 429 && !ai)) {
        this.guideReason = explain(e as Error)
      } else if (ai) {
        this.guideRetryLabel = true
        this.guideReason = status === 429 ? 'AI 请求频繁，暂不可用。请稍候重试。' :
          'AI 暂不可用。可以手动重试，或按条件筛选。'
      } else {
        this.guideReason = '条件筛选暂不可用，请稍后手动重试。'
      }
    }
  }

  aboutToAppear(): void {
    this.owner = this.ui.api
    this.session = this.ui.api.sessionGeneration
    this.ui.api.guideListeners.add(this.refreshGuide)
    this.getUIContext().getUIObserver().on('routerPageUpdate', this.pageEvent)
    const id = this.ui.productId
    this.ui.productId = 0
    if (id > 0) { this.open(id) } else { this.load('全部') }
  }

  aboutToDisappear(): void {
    this.closeGuide()
    if (this.owner) { this.owner.guideListeners.delete(this.refreshGuide) }
    this.owner = undefined
    this.getUIContext().getUIObserver().off('routerPageUpdate', this.pageEvent)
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
        Action({ label: this.guideOn ? '返回商品列表' : '帮我挑商品', quiet: this.guideOn, execute: () => {
          if (this.guideOn) { this.closeGuide() } else { this.guideOn = true; this.refreshGuide() }
        } })
        if (this.guideOn) {
          Text('智能导购 · 仅推荐有货商品').fontSize(19).fontColor(ink)
          TextInput({ placeholder: '例如：200元以内的无线鼠标，优先便宜', text: this.guideText })
            .maxLength(160).onChange((v: string) => { this.guideText = v; this.editGuide() })
          TextInput({ placeholder: '品类（可选）', text: this.guideCategory })
            .maxLength(40).onChange((v: string) => { this.guideCategory = v; this.editGuide() })
          TextInput({ placeholder: '最高预算（元，可选）', text: this.guideBudget })
            .type(InputType.NUMBER_DECIMAL).maxLength(10).onChange((v: string) => { this.guideBudget = v; this.editGuide() })
          Row({ space: 8 }) {
            Checkbox().select(this.guideCheapest).onChange((v: boolean) => { this.guideCheapest = v; this.editGuide() })
            Text('低价优先').fontColor(ink)
          }
          Text('请勿输入姓名、联系方式等个人资料。').fontSize(13).fontColor(muted)
          Action({ label: this.guideRetryLabel ? '重试 AI' : 'AI 推荐', execute: () => { this.filterGuide(true) } })
            .enabled(BACKEND_SEMANTIC_ENABLED && !this.ui.busy && !this.guidePending && this.guideWait === 0)
          Action({ label: '按条件筛选（非AI）', quiet: true, execute: () => { this.filterGuide(false) } })
            .enabled(!this.ui.busy && !this.guidePending)
          if (!BACKEND_SEMANTIC_ENABLED) {
            Text('当前未启用AI推荐。').fontColor(muted)
          } else if (this.guideWait > 0) {
            Text('AI推荐还需等待 ' + this.guideWait + ' 秒，之后可手动重试。').fontColor(muted)
          }
          if (this.guidePending) { Text('导购请求处理中，请稍候。').fontColor(muted) }
          if (this.guideReason) { Text(this.guideReason).fontSize(13).fontColor(teal) }
          if (this.guideFiltersText) { Text(this.guideFiltersText).fontSize(13).fontColor(muted) }
          ForEach(this.guideRows, (item: Product) => { this.listing(item) })
        } else {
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
        }
      } else {
        Action({ label: '‹ 返回列表', quiet: true, execute: () => { if (this.guideOn) { this.product = new Product() } else { this.load(this.source) } } })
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
