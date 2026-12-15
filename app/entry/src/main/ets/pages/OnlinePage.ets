import { Screen, Action, ink, teal, muted } from '../online/Screen'
import { Catalog } from '../online/Catalog'
import { AddressBook, Basket } from '../online/Basket'
import { Orders } from '../online/Orders'
import { AdminDesk, SellerCatalog } from '../online/Management'

@Entry
@Component
struct OnlinePage {
  @State ui: Screen = new Screen()
  @State origin: string = ''
  @State role: string = 'buyer'
  @State signup: boolean = false
  @State email: string = ''
  @State password: string = ''
  @State code: string = ''
  @State invite: string = ''
  private roles: string[] = ['buyer', 'seller', 'admin']
  private names: string[] = ['买家', '卖家', '管理员']
  private buyerTabs: string[] = ['逛逛', '购物车', '地址', '订单']
  private sellerTabs: string[] = ['商品', '订单']
  private scroller: Scroller = new Scroller()

  private forget(): void {
    this.password = ''
    this.code = ''
    this.invite = ''
  }

  private choose(role: string): void {
    this.forget()
    this.email = ''
    this.role = role
    this.ui.notice = ''
  }

  private send(): void {
    this.ui.run(async () => {
      this.ui.api.configure(this.origin)
      await this.ui.api.sendCode(this.role, this.email)
      this.ui.notice = '请查收对应角色的验证码，5 分钟内有效'
    })
  }

  private submit(): void {
    this.ui.run(async () => {
      this.ui.api.configure(this.origin)
      if (this.signup) {
        await this.ui.api.register(this.role, this.email, this.password, this.code, this.invite)
        this.signup = false
        this.forget()
        this.ui.notice = '注册成功，请登录'
        return
      }
      const me = await this.ui.api.login(this.role, this.email, this.password)
      this.forget()
      this.email = ''
      this.ui.tab = me.role === 'buyer' ? '逛逛' : '商品'
      this.ui.role = me.role
    })
  }

  private leave(): void {
    this.ui.run(async () => {
      this.forget()
      this.email = ''
      this.signup = false
      await this.ui.api.logout()
    })
  }

  @Builder
  login() {
    Column({ space: 14 }) {
      Text(this.signup ? '创建账号' : '登录商城').fontSize(26).fontWeight(FontWeight.Bold).fontColor(ink)
      Row({ space: 8 }) {
        ForEach(this.names, (name: string, i: number) => {
          Action({ label: name, quiet: this.role !== this.roles[i], execute: () => this.choose(this.roles[i]) })
        })
      }
      Text('开发服务地址').fontColor(muted).fontSize(13)
      TextInput({ placeholder: 'https://域名 或 https://域名:端口', text: this.origin })
        .onChange((v: string) => { this.origin = v; this.forget() })
      Text('仅连接自己信任的 HTTPS 服务。设备上的 localhost 指向设备自身。')
        .fontSize(12).fontColor(muted)
      TextInput({ text: this.email, placeholder: '电子邮箱' }).type(InputType.Email)
        .onChange((v: string) => { this.email = v })
      TextInput({ text: this.password, placeholder: '密码（8 至 72 字节）' }).type(InputType.Password)
        .enableAutoFill(false).onChange((v: string) => { this.password = v })
      if (this.signup) {
        Row({ space: 8 }) {
          TextInput({ text: this.code, placeholder: '邮箱验证码' }).type(InputType.Number).maxLength(6)
            .layoutWeight(1).onChange((v: string) => { this.code = v })
          Action({ label: '发送验证码', quiet: true, execute: () => this.send() })
        }
        if (this.role === 'admin') {
          TextInput({ text: this.invite, placeholder: '内部一次性邀请码' }).type(InputType.Password)
            .enableAutoFill(false).onChange((v: string) => { this.invite = v })
        }
      }
      Button(this.signup ? '完成注册' : '登录').width('100%').height(48).backgroundColor(teal)
        .onClick(() => this.submit())
      Button(this.signup ? '已有账号，去登录' : '创建账号').width('100%').fontColor(teal)
        .backgroundColor(Color.Transparent).onClick(() => {
          this.forget()
          this.ui.notice = ''
          this.signup = !this.signup
        })
    }.padding(18).borderRadius(22).width('100%').alignItems(HorizontalAlign.Start).backgroundColor(Color.White)
  }

  @Builder
  tabs(labels: string[]) {
    Row({ space: 6 }) {
      ForEach(labels, (tab: string) => {
        Button(tab, { type: ButtonType.Normal }).fontSize(14).height(42).borderRadius(12)
          .fontColor(this.ui.tab === tab ? Color.White : teal)
          .backgroundColor(this.ui.tab === tab ? teal : '#E1EFEB').layoutWeight(1)
          .onClick(() => {
            this.ui.go(tab)
            this.scroller.scrollEdge(Edge.Top)
          })
      })
    }.width('100%').enabled(!this.ui.busy)
  }

  build() {
    Column({ space: 12 }) {
      Row({ space: 12 }) {
        Column({ space: 4 }) {
          Text('简易商城').fontWeight(FontWeight.Bold).fontSize(23).fontColor(ink)
          if (this.ui.role) {
            Text(this.names[this.roles.indexOf(this.ui.role)] + '  ·  #' + this.ui.api.who.id)
              .fontSize(13).fontColor(muted)
          } else {
            Text('在线版   /   模拟交易').fontSize(13).fontColor(muted)
          }
        }.alignItems(HorizontalAlign.Start)
        Blank()
        if (this.ui.role) {
          Action({ label: '退出 / 切换身份', quiet: true, execute: () => this.leave() }).enabled(!this.ui.busy)
        }
      }.width('100%')
      if (this.ui.role === 'buyer') { this.tabs(this.buyerTabs) }
      if (this.ui.role === 'seller') { this.tabs(this.sellerTabs) }
      if (this.ui.busy) {
        Text('正在连接服务…').fontColor(teal).fontSize(14)
      } else if (this.ui.notice) {
        Text(this.ui.notice).fontColor(ink).fontSize(14).padding(12).width('100%')
          .backgroundColor('#FFF1D7').borderRadius(12)
      }
      Scroll(this.scroller) {
        Column() {
          if (!this.ui.role) {
            this.login()
          } else if (this.ui.role === 'admin') {
            AdminDesk({ ui: this.ui })
          } else if (this.ui.tab === '订单') {
            Orders({ ui: this.ui })
          } else if (this.ui.role === 'seller') {
            SellerCatalog({ ui: this.ui })
          } else if (this.ui.tab === '购物车') {
            Basket({ ui: this.ui })
          } else if (this.ui.tab === '地址') {
            AddressBook({ ui: this.ui })
          } else {
            Catalog({ ui: this.ui })
          }
        }.width('100%').enabled(!this.ui.busy)
      }.width('100%').layoutWeight(1).align(Alignment.Top).scrollBar(BarState.Auto)
    }.width('100%').height('100%').padding({ top: 20, left: 16, right: 16, bottom: 12 })
    .backgroundColor('#F3F7F5').alignItems(HorizontalAlign.Start)
  }
}
