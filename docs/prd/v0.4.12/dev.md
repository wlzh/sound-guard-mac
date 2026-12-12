# v0.4.12 技术说明

改动集中在 Sources/SoundGuard/RecoveryUI.swift（collectionBehavior 一处）与 Sources/SoundGuard/Visuals.swift（UI.group 删除两条冗余约束）；UIChecks 新增 collectionBehavior 精确断言防止回退。弹窗显示路径其余代码（orderFrontRegardless、取屏、倒计时、拖动）不动；检测、恢复写入与偏好读写零变化。

版本、Info.plist、Policy.swift、文档与 CHANGELOG 按统一门禁同步为 v0.4.12 / build 28。UI 自检在面板创建后直接断言 collectionBehavior == [.canJoinAllSpaces, .fullScreenAuxiliary]，并沿用既有渲染与交互检查覆盖拖动、滑块与倒计时。
