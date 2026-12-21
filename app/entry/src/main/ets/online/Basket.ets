import { util } from '@kit.ArkTS'
import { Address, Cart, CartLine, Purchase, price } from './Models'
import { preview } from './Shop'
import { ApiError } from './Client'
import { Screen, Action, ink, muted, accent, teal, surface, line, fieldSurface, fieldBorder, tinted } from './Screen'

// 地址表单本地编辑，保存后重新读取服务端地址列表，不把草稿当成交付地址。
@Component
export struct AddressBook {
  @ObjectLink ui: Screen
  @State rows: Address[] = []
  @State editingAddressId: number = 0
  @State name: string = ''
  @State phone: string = ''
  @State detail: string = ''
  @State primary: boolean = false
  @State deleting: number = 0

  aboutToAppear(): void {
    this.ui.run(async () => { this.rows = await this.ui.api.addresses() })
  }

  edit(a: Address): void {
    this.editingAddressId = a.id
    this.name = a.recipient
    this.phone = a.phone
    this.detail = a.detail
    this.primary = a.is_default
    this.deleting = 0
  }

  save(): void {
    this.ui.run(async () => {
      const a: Address = { id: this.editingAddressId, recipient: this.name, phone: this.phone, detail: this.detail, is_default: this.primary }
      await this.ui.api.saveAddress(a)
      this.edit(new Address())
      this.rows = await this.ui.api.addresses()
      this.ui.notice = '地址已保存'
    })
  }

  build() {
    Column({ space: 14 }) {
      Column({ space: 11 }) {
        Text(this.editingAddressId ? '编辑收货地址' : '新增收货地址').fontColor(ink).fontSize(19).fontWeight(FontWeight.Bold)
        TextInput({ text: this.name, placeholder: '收件人' })
          .constraintSize({ minHeight: 46 }).fontSize(15).fontColor(ink).placeholderColor(muted)
          .backgroundColor(fieldSurface).borderRadius(10).border({ width: 1, color: fieldBorder })
          .maxLength(40).onChange((v: string) => { this.name = v })
        TextInput({ text: this.phone, placeholder: '11 位手机号' })
          .constraintSize({ minHeight: 46 }).fontSize(15).fontColor(ink).placeholderColor(muted)
          .backgroundColor(fieldSurface).borderRadius(10).border({ width: 1, color: fieldBorder })
          .type(InputType.Number).maxLength(11)
          .onChange((v: string) => { this.phone = v })
        TextArea({ text: this.detail, placeholder: '省市区、街道与门牌号' })
          .constraintSize({ minHeight: 76 }).fontSize(15).fontColor(ink).placeholderColor(muted)
          .backgroundColor(fieldSurface).borderRadius(10).border({ width: 1, color: fieldBorder })
          .maxLength(200)
          .onChange((v: string) => { this.detail = v })
        Row({ space: 8 }) {
          Checkbox().selectedColor(teal).select(this.primary).onChange((v: boolean) => { this.primary = v })
          Text('默认地址').fontColor(ink)
          Blank()
          Action({ label: '保存', execute: () => this.save() })
          if (this.editingAddressId) { Action({ label: '取消', quiet: true, execute: () => this.edit(new Address()) }) }
        }.width('100%')
      }.width('100%').alignItems(HorizontalAlign.Start).padding(14)
        .backgroundColor(surface).borderRadius(16).border({ width: 1, color: line })
      ForEach(this.rows, (a: Address) => {
        Column({ space: 8 }) {
          Text((a.is_default ? '默认  ·  ' : '') + a.recipient + '   ' + a.phone).fontColor(ink)
          Text(a.detail).fontColor(muted)
          Row({ space: 10 }) {
            Action({ label: '编辑', quiet: true, execute: () => this.edit(a) })
            Action({ label: this.deleting === a.id ? '确认删除' : '删除', danger: true, execute: () => {
              if (this.deleting !== a.id) { this.deleting = a.id; return }
              this.ui.run(async () => {
                await this.ui.api.removeAddress(a.id)
                this.edit(new Address())
                this.rows = await this.ui.api.addresses()
              })
            } })
          }
        }.width('100%').alignItems(HorizontalAlign.Start).backgroundColor(surface).border({ width: 1, color: line }).padding(16).borderRadius(16)
      })
    }.width('100%').alignItems(HorizontalAlign.Start)
  }
}

// 买家购物车与结算确认：购物车快照由服务端提供，草稿只用于本次确认。
@Component
export struct Basket {
  @ObjectLink ui: Screen
  @State cart: Cart = new Cart()
  @State addresses: Address[] = []
  @State addressId: number = 0
  @State deleting: boolean = false
  @State confirm: string = ''
  @State retry: boolean = false
  private checkoutKey: string = ''
  private draft: Purchase = new Purchase()

  aboutToAppear(): void { this.reload() }

  reload(): void {
    this.ui.run(async () => {
      this.cart = await this.ui.api.cart()
      this.addresses = await this.ui.api.addresses()
      this.addressId = this.addresses.length ? this.addresses[0].id : 0
      this.deleting = false
      this.confirm = ''
      this.retry = false
    })
  }

  // 每次改购物车后重取快照，用最新勾选、价款和版本覆盖旧显示。
  change(action: () => Promise<void>): void {
    this.ui.run(async () => {
      this.deleting = false
      await action()
      this.cart = await this.ui.api.cart()
    })
  }

  batch(action: string): void {
    this.change(() => this.ui.api.batch(action, this.cart.cart_version))
  }

  // 准备草稿时生成一次请求键；用户点确认之前不建单。
  prepare(mode: string): void {
    this.ui.run(async () => {
      this.draft = preview(this.cart, this.addressId)
      this.checkoutKey = util.generateRandomUUID()
      this.confirm = mode
      this.retry = false
    })
  }

  // 普通订单和排队凭证走不同入口；两者都不是支付完成。
  // 若结果未知，保留草稿与键供用户按原请求重试；明确的 4xx 则退出确认态。
  submit(): void {
    this.ui.run(async () => {
      try {
        if (this.confirm === '排队') {
          this.ui.receiptId = String(await this.ui.api.enqueue(this.draft, this.checkoutKey))
        } else {
          this.ui.orderId = await this.ui.api.checkout(this.draft, this.checkoutKey)
        }
        this.ui.go('订单')
      } catch (e) {
        if (e instanceof ApiError && e.status >= 400 && e.status < 500) {
          this.confirm = ''
          this.cart = new Cart()
        } else {
          this.retry = true
        }
        throw (e instanceof Error ? e : new Error('request failed'))
      }
    })
  }

  @Builder
  line(item: CartLine) {
    Column({ space: 8 }) {
      Row({ space: 8 }) {
        Checkbox().selectedColor(teal).select(item.selected).onChange((checked: boolean) => {
          if (checked !== item.selected) { this.change(() => this.ui.api.update(item.product_id, 0, checked)) }
        })
        Text(item.name).fontColor(ink).fontSize(16).fontWeight(FontWeight.Medium).layoutWeight(1)
        Text(price(item.price_cents * item.quantity)).fontColor(accent).fontWeight(FontWeight.Bold)
      }.width('100%')
      Text('店铺 ' + item.seller_id + '    ' + (item.available ? '单价 ' + price(item.price_cents) : '库存不足或商品不可用'))
        .fontSize(13).fontColor(muted)
      Row({ space: 10 }) {
        Action({ label: '−', quiet: true, execute: () =>
          this.change(() => this.ui.api.update(item.product_id, item.quantity - 1, item.selected)) }).enabled(item.quantity > 1)
        Text(String(item.quantity)).fontColor(ink)
        Action({ label: '+', quiet: true, execute: () =>
          this.change(() => this.ui.api.update(item.product_id, item.quantity + 1, item.selected)) }).enabled(item.quantity < item.stock)
        Blank()
        Action({ label: '移除', quiet: true, execute: () => this.change(() => this.ui.api.remove(item.product_id)) })
      }.width('100%')
    }.width('100%').padding(14).borderRadius(14).backgroundColor(surface).border({ width: 1, color: line })
  }

  build() {
    Column({ space: 14 }) {
      if (!this.confirm) {
        Row({ space: 6 }) {
          Action({ label: '全选', quiet: true, execute: () => this.batch('select_all') })
          Action({ label: '全不选', quiet: true, execute: () => this.batch('clear_selection') })
          Action({ label: '刷新', quiet: true, execute: () => this.reload() })
        }
        if (!this.cart.items.length) { Text('购物车为空，或需要刷新').fontColor(muted).width('100%').padding(16)
          .backgroundColor(tinted).borderRadius(12) }
        ForEach(this.cart.items, (item: CartLine) => { this.line(item) })
        if (this.cart.selected_count > 0) {
          Action({ label: this.deleting ? '确认删除所选商品' : '删除所选', danger: this.deleting, quiet: !this.deleting, execute: () => {
            if (this.deleting) { this.batch('delete_selected') } else { this.deleting = true }
          } })
        }
      } else {
        Text('确认' + this.confirm + '结算').fontSize(22).fontColor(ink).fontWeight(FontWeight.Bold)
        ForEach(this.cart.items, (item: CartLine) => {
          if (item.selected) { Text(item.name + ' × ' + item.quantity + '    ' + price(item.price_cents * item.quantity)).fontColor(ink) }
        })
      }
      Text('收货地址').fontWeight(FontWeight.Bold).fontColor(ink)
      if (!this.addresses.length) { Action({ label: '添加地址', execute: () => this.ui.go('地址') }) }
      ForEach(this.addresses, (a: Address) => {
        if (!this.confirm || this.addressId === a.id) {
          Text((this.addressId === a.id ? '●  ' : '○  ') + a.recipient + '  ' + a.phone + '  ' + a.detail)
            .fontColor(ink).width('100%').padding(12).backgroundColor(this.addressId === a.id ? tinted : surface)
            .borderRadius(12).border({ width: 1, color: this.addressId === a.id ? teal : line })
            .onClick(() => { if (!this.confirm) { this.addressId = a.id } })
        }
      })
      Text('已选 ' + this.cart.selected_count + ' 件    合计 ' + price(this.cart.total_cents))
        .fontSize(20).fontWeight(FontWeight.Bold).fontColor(teal).width('100%').padding(15)
        .backgroundColor(tinted).borderRadius(13)
      if (!this.confirm) {
        Row({ space: 10 }) {
          Action({ label: '普通结算', execute: () => this.prepare('普通') })
          Action({ label: '高峰排队', quiet: true, execute: () => this.prepare('排队') })
        }.enabled(this.cart.can_checkout && this.addressId > 0)
      } else {
        Text(this.retry ? '结果未确认，请用原请求重试，避免重复提交。' : '仅提交订单，支付需另行确认。排队不锁定库存。')
          .fontColor(muted).fontSize(14)
        Row({ space: 10 }) {
          Action({ label: this.retry ? '重试原请求' : '确认提交', execute: () => this.submit() })
          if (!this.retry) { Action({ label: '返回修改', quiet: true, execute: () => { this.confirm = '' } }) }
        }
      }
    }.width('100%').alignItems(HorizontalAlign.Start)
  }
}
