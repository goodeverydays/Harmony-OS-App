/**
 * 文件作用：应用入口 UIAbility，负责建立窗口并装载登录页面。
 *
 * 系统根据 entry/src/main/module.json5 中 abilities 的 srcEntry 找到此文件。
 * 点击桌面应用图标 → 系统创建 EntryAbility → onCreate() →
 * 创建 WindowStage → onWindowStageCreate() → 加载 pages/OnlinePage。
 *
 * UIAbility 是系统管理的应用组件；pages/OnlinePage.ets 等是 ArkUI 页面组件。
 * 两者的生命周期层级不同，不能把 onCreate 与页面的 aboutToAppear 混为一谈。
 * 旧版 LoginPage 和 SQLite 仍留在源码中；在线包注册的入口仅有 OnlinePage。
 * 商城页面跳转、数据读写分别在页面和在线服务 中，本文件只做启动准备。
 */
// AbilityKit 提供 UIAbility 基类及应用颜色模式枚举。
import { ConfigurationConstant, UIAbility } from '@kit.AbilityKit';
// hilog 用于系统日志；日志不会作为页面文字显示。
import { hilog } from '@kit.PerformanceAnalysisKit';
// window 命名空间提供 WindowStage 类型，用来访问本次创建的窗口舞台。
import { window } from '@kit.ArkUI';

// export default 是默认导出；extends 表示继承系统的 UIAbility。
export default class EntryAbility extends UIAbility {
  // 系统创建此 Ability 实例时调用，适合完成应用组件级初始化。void 表示不返回业务值。
  onCreate(): void {
    // 跟随系统颜色模式。
    // setColorMode 可能抛出异常，用 try/catch 保证颜色设置失败不阻断页面启动。
    try {
      // this.context 是 Ability 上下文；再取应用上下文来配置全应用颜色模式。
      // COLOR_MODE_NOT_SET 表示不强制指定明/暗色模式，跟随系统配置。
      this.context.getApplicationContext().setColorMode(ConfigurationConstant.ColorMode.COLOR_MODE_NOT_SET);
    } catch (error) {
      // warn 记录警告：0 为日志域，商城为日志标签，最后一个参数是日志文本。
      hilog.warn(0, '商城', '读取系统颜色模式失败');
    }
  }

  // windowStage 是系统传入的窗口对象。窗口准备好后才可装载页面内容。
  onWindowStageCreate(windowStage: window.WindowStage): void {
    // 窗口创建后进入登录页，其他生命周期无需额外处理。
    // 页面路径来自 resources/base/profile/main_pages.json，不带 .ets 扩展名。
    // 第二个参数是完成回调；箭头函数接收系统返回的 BusinessError 信息。
    windowStage.loadContent('pages/OnlinePage', (error) => {
      // 非零 code 表示装载失败；%{public}s 是可公开输出的字符串占位符。
      if (error.code) { hilog.error(0, '商城', '页面加载失败：%{public}s', error.message); }
    });
  }
}
