# v0.4.8 技术设计

## 提示机制移除

删除 `StatusTooltipProvider`（`NSViewToolTipOwner` 的视图帮助标签提供者）及 `AppDelegate` 的 `statusTooltip` 属性与 `attachStatusTooltip(to:)` 方法；`applicationDidFinishLaunching` 不再对状态栏按钮调用 `addToolTip`。悬停时系统找不到任何已注册的帮助标签，也没有属性式 toolTip，因此不弹出任何提示。v0.4.5 的“提示跟随光标”问题随机制一并消失，不再需要“注册一次、显示时读取”的规避。

状态栏按钮生命周期不变：创建、模板图标、无障碍标签、菜单挂接照旧。`updateStatus()` 仍同步 `accessibilityHelp`（VoiceOver 通道），属性式 toolTip 从未被赋值，状态刷新不产生任何悬停可见内容。

## 验证

原生 UI 自检构造真实 `NSStatusItem` 走同一路径后断言：按钮 `toolTip == nil`、`accessibilityLabel` 为“声音守卫：声波盾牌”、`accessibilityHelp` 等于“声音守卫：”+ stateText，连续 `updateStatus()` 后仍无工具提示。全量回归与文档门禁不变。实机悬停截图核对无提示弹出。
