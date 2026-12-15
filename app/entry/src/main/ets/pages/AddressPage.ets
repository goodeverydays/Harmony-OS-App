/**
 * 收货地址管理页：在同一页完成新增、编辑、删除和默认地址设置。
 * 进入路径：个人中心 → 管理收货地址；结算页也可进入这里维护地址，返回后重新读取。
 * 依赖关系：Models 提供 Address 类型，Store 的 shop 负责当前账号的地址读写和校验；
 * PageTask 管理异步状态，PageTitle、Feedback 复用页面标题与错误提示。
 * 教学重点：@State 驱动界面、对象表单与列表分离、事件回调、async/await 和数据库刷新。
 * 页面仅组织交互步骤；用户归属、手机号校验和默认地址一致性由 Store 统一保证。
 */
// Address 描述一条地址的字段结构；类型约束帮助我们避免漏写或误写字段。
import { Address } from '../util/Models';
// shop 是 Store.ets 导出的 ShopStore 共享实例；shop.xxx() 调用的是这个实例的方法。
import { shop } from '../util/Store';
// PageTask 是 util 中管理任务的类；Feedback、PageTitle 是 CommonUI.ets 导出的 UI 组件。
import { PageTask } from '../util/PageTask';
import { Feedback, PageTitle } from '../components/CommonUI';

// 创建一份全新的表单对象。每次调用都返回新对象，新增与清空操作可以复用它。
// id 为 0 表示“尚未入库的新地址”；真实地址 id 由数据库生成。
function emptyAddress(): Address {
  return { id: 0, recipient: '', phone: '', detail: '', isDefault: false };
}

// @Entry 表示可由路由直接打开的页面；@Component 表示这是 ArkUI 自定义组件。
@Entry
@Component
struct AddressPage {
  // @State 保存页面状态；PageTask 是 @Observed 类，其 busy、error 变化可被界面观察。
  // 本页所有异步任务共享此对象，以统一提示错误并阻止重复提交。
  @State task: PageTask = new PageTask();
  // 数据库读取到的地址列表；重新赋值后，下面的 ForEach 会重新计算显示内容。
  @State addresses: Address[] = [];
  // 表单草稿包含 Address 的全部字段。控件修改草稿，点击保存后才写入数据库。
  @State form: Address = emptyAddress();

  // 每次页面显示都刷新，包括首次进入与从其他页面返回。
  // refresh 接收一个“稍后执行的异步函数”；任务忙时会记住刷新请求，结束后补做。
  // 箭头函数保留当前组件的 this，因此 this.load() 调用的仍是本页面的方法。
  onPageShow(): void { this.task.refresh(() => this.load()); }

  // 只描述“读数据并赋给状态”的业务步骤。async 方法返回 Promise<void>。
  // await 等待 shop.addresses() 完成；Store 只返回当前登录用户的地址。
  // 这里不嵌套 task.run，生命周期刷新和保存后的刷新均由外层任务统一管理。
  async load(): Promise<void> {
    this.addresses = await shop.addresses();
  }

  // 参数 address 来自用户点中的列表项；编辑只准备草稿，不立即访问数据库。
  // 保留 id 后，Store 在保存时就能区分“更新这一条”和“新增一条”。
  edit(address: Address): void {
    // 复制到表单，保存前不改动列表中的原地址。
    this.form = {
      id: address.id, recipient: address.recipient, phone: address.phone,
      detail: address.detail, isDefault: address.isDefault
    };
  }

  // 保存流程：提交草稿 → 成功后清空 → 重新查询列表。由按钮外层 task.run 托管。
  // Store 校验姓名、手机号和详细地址，并在事务中维护默认地址；失败会抛出错误。
  // saveAddress 失败时不会执行后面的清空，因此用户输入仍保留，Feedback 会显示错误。
  async save(): Promise<void> {
    await shop.saveAddress(this.form);
    this.form = emptyAddress();
    // 写入成功后直接 await 原始 load，使本次任务覆盖“保存及重新读取”全过程。
    await this.load();
  }

  // 参数 id 是待删除地址的数据库主键，来自该行的删除按钮。
  // 先等待确认框的选择，再决定是否删除；完整流程也在同一个 task.run 中执行。
  async remove(id: number): Promise<void> {
    // showDialog 返回 Promise；await 得到用户选择结果，buttons 的顺序对应索引 0、1。
    const choice = await this.getUIContext().getPromptAction().showDialog({
      title: '删除地址', message: '确认删除这条收货地址？',
      buttons: [{ text: '保留', color: '#666666' }, { text: '删除', color: '#CC3333' }]
    });
    // 只有选择索引 1 的“删除”才继续；return 会提前结束本次异步方法。
    if (choice.index !== 1) { return; }
    // Store 检查地址属于当前用户，并在必要时为剩余地址重新指定默认地址。
    await shop.deleteAddress(id);
    // 如果删除的是正在编辑的地址，清空草稿，避免继续保存已不存在的记录。
    if (this.form.id === id) { this.form = emptyAddress(); }
    await this.load();
  }

  // build 使用声明式语法描述 UI：当 @State 改变，ArkUI 更新依赖这些状态的部分。
  build() {
    Column({ space: 12 }) {
      // 标题组件内置返回按钮；忙碌时暂时禁用返回，防止写入未完成就离开。
      PageTitle({ title: '收货地址', disabled: this.task.busy })
      // Feedback 放在表单禁用区域外，负责加载提示、错误和重试。
      // retry 传入回调，点击重试时才安排刷新；不是在 build 阶段直接查询。
      Feedback({ task: this.task, retry: () => this.task.refresh(() => this.load()) })
      // 可滚动区同时容纳表单与列表，地址较多或键盘弹出时仍能查看内容。
      Scroll() {
        Column({ space: 12 }) {
          // 表单区：使用三元运算符根据 id 判断当前正在新增还是编辑。
          Text(this.form.id === 0 ? '新增地址' : '编辑地址').fontSize(18)
          // text 将状态显示到输入框，onChange 再把输入写回状态，形成显式的输入同步。
          // maxLength 限制输入长度；业务是否合法仍由 Store 再次校验。
          TextInput({ placeholder: '收货人', text: this.form.recipient })
            .maxLength(40).onChange((value: string) => { this.form.recipient = value; })
          // 手机号保留为字符串；InputType.Number 只是选择数字键盘，并不替代业务校验。
          TextInput({ placeholder: '11 位手机号码', text: this.form.phone })
            .type(InputType.Number).maxLength(11).onChange((value: string) => { this.form.phone = value; })
          // 详细地址合为一个输入框，保留完整收货信息，同时减少教学案例的控件数量。
          TextInput({ placeholder: '省市区、街道和门牌号', text: this.form.detail })
            .maxLength(200).onChange((value: string) => { this.form.detail = value; })
          Row({ space: 12 }) {
            // 开关绑定草稿中的布尔值；保存时才真正改变默认地址，切换开关不会立即入库。
            Text('设为默认地址')
            Toggle({ type: ToggleType.Switch, isOn: this.form.isDefault })
              .onChange((value: boolean) => { this.form.isDefault = value; })
          }
          Row({ space: 12 }) {
            // run 接收返回 Promise 的回调，统一处理等待、异常和重复点击。
            // 只传 () => this.save()，这样业务会在点击时执行，并保持正确的 this。
            Button('保存地址').onClick(() => this.task.run(() => this.save()))
            // 同步操作直接更新 @State；换成一个新对象即可恢复新增模式，不需要异步任务。
            Button('清空表单').onClick(() => { this.form = emptyAddress(); })
          }
          Divider()
          // 读取完成后再显示空列表提示，避免初次加载时把“尚未读取”误当成“没有地址”。
          if (!this.task.busy && this.addresses.length === 0) { Text('还没有收货地址，请先添加') }
          // 地址列表区：ForEach 的第二个参数是逐条生成 UI 的函数，address 就是当前记录。
          // 编辑/删除按钮捕获本次回调的 address，因此会操作用户点中的这一条。
          ForEach(this.addresses, (address: Address) => {
            Column({ space: 8 }) {
              Text(`${address.recipient}  ${address.phone}${address.isDefault ? '  默认' : ''}`)
              Text(address.detail)
              Row({ space: 12 }) {
                Button('编辑').onClick(() => this.edit(address))
                Button('删除').onClick(() => this.task.run(() => this.remove(address.id)))
              }
              Divider()
            }.width('100%').alignItems(HorizontalAlign.Start)
          // 第三个参数生成列表项标识。这里序列化全部字段，包含 id、默认标志及地址内容。
          // 重新查询得到新对象后，修改过的行会更新；只用 id 可能继续复用未更新的显示。
          }, (address: Address) => JSON.stringify(address))
        // 给整个编辑区统一设置 enabled，异步任务期间输入框和写操作按钮都暂时不可用。
        }.width('100%').enabled(!this.task.busy)
      // layoutWeight(1) 让滚动区占满标题和提示之外的剩余高度；百分比宽度跟随父容器。
      }.layoutWeight(1).width('100%')
    }.padding(16).width('100%').height('100%')
  }
}
