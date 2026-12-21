import { BACKEND_ORIGIN } from '../online/BackendConfig'
import { ADMIN_SIGNUP_NOTICE, canEnrollAdmin } from '../online/AdminEnrollment'
import {
  Screen, Action, ink, teal, muted, canvas, surface, line, fieldBorder, fieldSurface, tinted,
  hero, heroText, brass, noticeSurface, warningBorder
} from '../online/Screen'
import { Catalog } from '../online/Catalog'
import { AddressBook, Basket } from '../online/Basket'
import { Orders } from '../online/Orders'
import { AdminDesk, SellerCatalog } from '../online/Management'

// 在线应用的导航壳：未登录时显示表单，登录后按服务端确认的身份装载工作区。
@Entry
@Component
struct OnlinePage {
  @State ui: Screen = new Screen()
  // Fixed at build time; the public pilot goes straight to the HTTPS edge.
  private origin: string = BACKEND_ORIGIN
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

  // 表单凭据只供本次提交；清表单和注销服务端会话是两件事。
  private forget(): void {
    this.password = ''
    this.code = ''
    this.invite = ''
  }

  private choose(role: string): void {
    this.forget()
    this.email = ''
    if (role === 'admin' || this.role === 'admin') { this.signup = false }
    this.role = role
    this.ui.notice = ''
  }

  private signupActionLabel(): string {
    if (this.signup) { return '已有账号，去登录' }
    return this.role === 'admin' ? '管理员邀请码注册' : '创建账号'
  }

  private toggleSignup(): void {
    this.forget()
    this.ui.notice = ''
    // 默认公网包显示登记说明，只有明确配置的受限构建才进入管理员表单。
    if (!this.signup && this.role === 'admin' && !canEnrollAdmin(this.origin)) {
      this.ui.notice = ADMIN_SIGNUP_NOTICE
      return
    }
    this.signup = !this.signup
  }

  private checkSignup(): boolean {
    if (this.role !== 'admin') { return true }
    if (!canEnrollAdmin(this.origin)) {
      this.ui.notice = ADMIN_SIGNUP_NOTICE
      return false
    }
    // 先阻止空邀请码，避免无效提交消耗邮箱验证码。
    if (!this.invite.trim()) {
      this.ui.notice = '请先输入内部一次性邀请码'
      return false
    }
    return true
  }

  private send(): void {
    this.ui.run(async () => {
      if (!this.checkSignup()) { return }
      this.ui.api.configure(this.origin)
      await this.ui.api.sendCode(this.role, this.email)
      this.ui.notice = '请查收对应角色的验证码，5 分钟内有效'
    })
  }

  // 注册完成先回登录；只有 Client.login 完成令牌与身份核对后才进入工作区。
  private submit(): void {
    this.ui.run(async () => {
      if (this.signup && !this.checkSignup()) { return }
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
    Column({ space: 16 }) {
      Text(this.signup ? (this.role === 'admin' ? '管理员邀请码注册' : '创建账号') : '登录商城')
        .fontSize(29).fontWeight(FontWeight.Bold).fontColor(ink)
      Row({ space: 8 }) {
        ForEach(this.names, (name: string, i: number) => {
          Action({ label: name, quiet: this.role !== this.roles[i], execute: () => this.choose(this.roles[i]) }).layoutWeight(1)
        })
      }.width('100%')
      TextInput({ text: this.email, placeholder: '电子邮箱' })
        .constraintSize({ minHeight: 46 }).fontSize(15).fontColor(ink).placeholderColor(muted)
        .backgroundColor(fieldSurface).borderRadius(10).border({ width: 1, color: fieldBorder })
        .type(InputType.Email)
        .onChange((v: string) => { this.email = v })
      TextInput({ text: this.password, placeholder: '密码（8 至 72 字节）' })
        .constraintSize({ minHeight: 46 }).fontSize(15).fontColor(ink).placeholderColor(muted)
        .backgroundColor(fieldSurface).borderRadius(10).border({ width: 1, color: fieldBorder })
        .type(InputType.Password)
        .enableAutoFill(false).onChange((v: string) => { this.password = v })
      if (this.signup) {
        if (this.role === 'admin') {
          TextInput({ text: this.invite, placeholder: '内部一次性邀请码' })
            .constraintSize({ minHeight: 46 }).fontSize(15).fontColor(ink).placeholderColor(muted)
            .backgroundColor(fieldSurface).borderRadius(10).border({ width: 1, color: fieldBorder })
            .type(InputType.Password)
            .enableAutoFill(false).onChange((v: string) => { this.invite = v })
        }
        Row({ space: 8 }) {
          TextInput({ text: this.code, placeholder: '邮箱验证码' })
            .constraintSize({ minHeight: 46 }).fontSize(15).fontColor(ink).placeholderColor(muted)
            .backgroundColor(fieldSurface).borderRadius(10).border({ width: 1, color: fieldBorder })
            .type(InputType.Number).maxLength(6)
            .layoutWeight(1).onChange((v: string) => { this.code = v })
          Action({ label: '发送验证码', quiet: true, execute: () => this.send() })
        }
      }
      Button(this.signup ? '完成注册' : '登录').width('100%').constraintSize({ minHeight: 50 }).borderRadius(12).fontSize(16)
        .fontWeight(FontWeight.Medium).fontColor(Color.White).backgroundColor(teal)
        .onClick(() => this.submit())
      Button(this.signupActionLabel()).width('100%').constraintSize({ minHeight: 44 }).fontSize(14).fontColor(teal)
        .backgroundColor(tinted).borderRadius(11).onClick(() => this.toggleSignup())
    }.padding({ left: 20, right: 20, top: 22, bottom: 18 }).borderRadius(20).width('100%')
      .alignItems(HorizontalAlign.Start).backgroundColor(surface).border({ width: 1, color: line })
  }

  // 切选项卡时回到滚动顶部，避免把上一个工作区的浏览位置带过来。
  @Builder
  tabs(labels: string[]) {
    Row({ space: 6 }) {
      ForEach(labels, (tab: string) => {
        Button(tab, { type: ButtonType.Normal }).fontSize(14).constraintSize({ minHeight: 44 }).borderRadius(9)
          .fontWeight(FontWeight.Medium).padding({ left: 4, right: 4, top: 8, bottom: 8 })
          .fontColor(this.ui.tab === tab ? Color.White : teal)
          .backgroundColor(this.ui.tab === tab ? teal : Color.Transparent).layoutWeight(1)
          .onClick(() => {
            this.ui.go(tab)
            this.scroller.scrollEdge(Edge.Top)
          })
      })
    }.width('100%').padding(4).backgroundColor(surface).borderRadius(14)
      .border({ width: 1, color: line }).enabled(!this.ui.busy)
  }

  build() {
    Column() {
      Column({ space: 14 }) {
        Row({ space: 12 }) {
          Column({ space: 5 }) {
            Row().width(26).height(3).borderRadius(2).backgroundColor(brass)
            Text('简易商城').fontWeight(FontWeight.Bold).fontSize(26).fontColor(Color.White)
            if (this.ui.role) {
              Text(this.names[this.roles.indexOf(this.ui.role)] + '  ·  #' + this.ui.api.who.id)
                .fontSize(13).fontColor(heroText)
            } else {
              Text('在线版   /   模拟交易').fontSize(13).fontColor(heroText)
            }
          }.alignItems(HorizontalAlign.Start).layoutWeight(1)
          if (this.ui.role) {
            Action({ label: '退出 / 切换身份', quiet: true, execute: () => this.leave() }).enabled(!this.ui.busy)
          }
        }.width('100%').padding({ left: 16, right: 12, top: 13, bottom: 14 })
          .backgroundColor(hero).borderRadius(18)
        if (this.ui.role === 'buyer') { this.tabs(this.buyerTabs) }
        if (this.ui.role === 'seller') { this.tabs(this.sellerTabs) }
        if (this.ui.busy) {
          Text('正在连接服务…').fontColor(teal).fontSize(14)
        } else if (this.ui.notice) {
          Text(this.ui.notice).fontColor(ink).fontSize(14).padding(12).width('100%')
            .backgroundColor(noticeSurface).borderRadius(12).border({ width: 1, color: warningBorder })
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
      }.width('100%').height('100%').constraintSize({ maxWidth: 640 })
        .padding({ top: 16, left: 16, right: 16, bottom: 12 }).alignItems(HorizontalAlign.Start)
    }.width('100%').height('100%').backgroundColor(canvas).alignItems(HorizontalAlign.Center)
  }
}
