import { util } from '@kit.ArkTS'
import { Address, Cart, CartLine, Purchase, price } from './Models'
import { preview } from './Shop'
import { ApiError } from './Client'
import { Screen, Action, ink, muted, accent } from './Screen'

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
    Column({ space: 12 }) {
      Text(this.editingAddressId ? '编辑收货地址' : '新增收货地址').fontColor(ink).fontSize(19).fontWeight(FontWeight.Bold)
      TextInput({ text: this.name, placeholder: '收件人' }).maxLength(40).onChange((v: string) => { this.name = v })
      TextInput({ text: this.phone, placeholder: '11 位手机号' }).type(InputType.Number).maxLength(11)
        .onChange((v: string) => { this.phone = v })
      TextArea({ text: this.detail, placeholder: '省市区、街道与门牌号' }).maxLength(200)
        .onChange((v: string) => { this.detail = v })
      Row({ space: 8 }) {
        Checkbox().select(this.primary).onChange((v: boolean) => { this.primary = v })
        Text('默认地址').fontColor(ink)
        Blank()
        Action({ label: '保存', execute: () => this.save() })
        if (this.editingAddressId) { Action({ label: '取消', quiet: true, execute: () => this.edit(new Address()) }) }
      }.width('100%')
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
        }.width('100%').alignItems(HorizontalAlign.Start).backgroundColor(Color.White).padding(16).borderRadius(16)
      })
    }.width('100%').alignItems(HorizontalAlign.Start)
  }
}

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

  prepare(mode: string): void {
    this.ui.run(async () => {
      this.draft = preview(this.cart, this.addressId)
      this.checkoutKey = util.generateRandomUUID()
      this.confirm = mode
      this.retry = false
    })
  }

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
        Checkbox().select(item.selected).onChange((checked: boolean) => {
          if (checked !== item.selected) { this.change(() => this.ui.api.update(item.product_id, 0, checked)) }
        })
        Text(item.name).fontColor(ink).layoutWeight(1)
        Text(price(item.price_cents * item.quantity)).fontColor(accent)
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
    }.width('100%').padding(14).borderRadius(14).backgroundColor(Color.White)
  }

  build() {
    Column({ space: 12 }) {
      if (!this.confirm) {
        Row({ space: 6 }) {
          Action({ label: '全选', quiet: true, execute: () => this.batch('select_all') })
          Action({ label: '全不选', quiet: true, execute: () => this.batch('clear_selection') })
          Action({ label: '刷新', quiet: true, execute: () => this.reload() })
        }
        if (!this.cart.items.length) { Text('购物车为空，或需要刷新').fontColor(muted) }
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
            .fontColor(ink).width('100%').padding(12).backgroundColor(this.addressId === a.id ? '#DDEEEA' : Color.White)
            .borderRadius(12).onClick(() => { if (!this.confirm) { this.addressId = a.id } })
        }
      })
      Text('已选 ' + this.cart.selected_count + ' 件    合计 ' + price(this.cart.total_cents))
        .fontSize(19).fontWeight(FontWeight.Bold).fontColor(ink)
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
