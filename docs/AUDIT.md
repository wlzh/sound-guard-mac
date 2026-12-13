# 全链路审计记录

v0.4.16 / build 32，2026-12-13。菜单顶部布局变更，不改 Core Audio、恢复凭据、权限或偏好。回归见[测试报告](TESTING.md)。

v0.4.15 / build 31，2026-12-13。独立探针在 macOS 27.2.1 的内建输出音量 0% 时，从与旧版相同的设备定向 tap 和两个对照 tap 均测得 0.15 的峰值；排除本机 0% 必然造成 tap 全零。旧 tap 是否曾经失配不能由新建探针直接证明。新版以输出/零音量边界重建 tap、以非零边沿主动检查，不使用全局音频替代当前输出，不用播放进程活动替代严格 PCM 证据。

同机第一轮新版真实试播已通过 PCM 与确认，但系统日志记录面板不可见。独立 AppKit A/B：使用 `open -gj` 隐藏启动时，旧配置 `canHide=true` 不上屏；改为 `canHide=false` 后 WindowServer 将面板列为上屏，应用保持未激活；两组实测 `hidesOnDeactivate` 均为 false。旧版没有面板日志，不能倒推其早晨未进入确认的全部原因。

v0.4.14 / build 30，2026-12-13。秒级回调仅刷新打开菜单的标题，不读写 Core Audio；一分钟以上仅安排一次阈值唤醒，关闭、到期或离开等待状态取消。继续沿用 build 29 的音量来源区分和 build 28 的弹窗修复。

v0.4.12 / build 28，2026-12-12。修复恢复提醒弹窗后台未激活时不上屏（Space 行为改 canJoinAllSpaces + fullScreenAuxiliary）并清理建窗路径的 NSBox 冗余约束冲突；检测、恢复写入、偏好格式、权限与采样范围零变化。验证范围见[测试报告](TESTING.md)。

## v0.4.8 历史记录

本轮由用户反馈驱动：菜单栏图标悬停会弹出软件名与状态文字提示，用户要求关闭该提示。

## 实机证据与根因

用户观察（v0.4.7 运行时）：鼠标放到菜单栏盾牌图标上，弹出“声音守卫：…”状态文字。代码证据：该提示来自 v0.4.5 为修复“提示跟随光标”而引入的 `StatusTooltipProvider`（`addToolTip` 注册的视图帮助标签，显示时动态读取状态文字）；属性式 toolTip 始终为 nil。v0.4.5 解决的是“怎么显示不异常”，本轮按用户要求回答“不应显示”。

## 范围与结果

| 链路 | 审查与处理 |
| --- | --- |
| 状态栏提示 | 整体移除：删除 StatusTooltipProvider、statusTooltip 属性、attachStatusTooltip 及调用，悬停无任何提示 |
| 无障碍 | 保留标签“声音守卫：声波盾牌”与随 updateStatus 同步的 accessibilityHelp，VoiceOver 通道不变 |
| 其他提示 | 菜单头部截断名称/错误摘要的悬停提示、恢复弹窗关闭按钮与“不再提醒”说明零改动 |
| 残留检查 | StatusTooltipProvider、attachStatusTooltip、statusTooltip 在源码中无残留引用 |
| 安全边界 | 保护、恢复写入、零音量守望、诊断、偏好格式零变化；`--status` 字段不变 |
| 文档 → 版本 | 同步 0.4.8 / build 24 全套入口；构建与安装分离 |

## 自动化证据

不新增注入回归（130 项 / 674 次断言维持通过）；原生 UI 自检改为断言真实 `NSStatusItem` 走启动同一路径后按钮 toolTip 为 nil、无障碍标签与帮助文字正确，连续 updateStatus 不回退。实机悬停核对见[测试报告](TESTING.md)。

## 保留边界

- 状态含义对不了解菜单的用户少了一处悬停入口，可打开菜单查看头部状态。
- 本地构建、安装、Git 提交、远端 CI 和公开 Release 是独立交付门禁，不相互推导；无 Developer ID/公证。
