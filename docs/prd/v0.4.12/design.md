# v0.4.12 设计

面板 Space 归属是唯一致命点：accessory 应用未激活时 `moveToActiveSpace` 不迁移窗口，面板悬在 App 自己的 Space 上下文——窗口服务器里有、任何屏都看不到；`orderFrontRegardless` 只解决"排序"，不解决"归属"。改为 `canJoinAllSpaces` 让窗口挂上所有 Space，`fullScreenAuxiliary` 允许伴随全屏窗口显示；floating 层级下 `transient` 本就是默认行为，无需显式保留。`nonactivatingPanel`、`becomesKeyOnlyIfNeeded`、取屏落点与拖动能力全部不动，弹窗保持不抢焦点，不引入 `NSApp.activate`。

NSBox 的 contentView 受 0.5pt 边框影响被 autoresizing 约束内缩（每侧 0.5pt），`UI.group` 原有的"列宽 = width-28""盒高 = 列高+28"固定常量与实际相差 1px，属于重复且错误的几何描述；删除后由四边 pin 约束与 contentView 自动约束唯一决定尺寸，最终布局与此前冲突被系统打破后的现状一致，仅边距恢复精确 14pt。
