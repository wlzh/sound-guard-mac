# v0.4.12 验证计划

先跑 `zsh scripts/test-all.sh` 全量门禁（139 项核心回归、原生 UI 自检、文档与链接检查），并确认 UI 自检输出不再出现 AppKit:Layout 约束冲突；再 `zsh scripts/package-release.sh` 做 Universal 构建、ad-hoc 验签、ZIP 完整性与 SHA256 校验。

本机安装：退出旧实例，把 0.4.11 build 27 带时间戳移入废纸篓（不清空），替换 `/Applications/Sound Guard Preview.app` 后启动，用 `--status` 核对运行版本、PID、可执行路径、监测与采样状态，偏好导出前后逐字节对比。安装核验通过后本地 commit，不推送、不发 Release。

最终验收由用户在场目视完成：不点菜单栏图标，直接播放音量 0 的音乐，弹窗应在一至四秒内出现在播放源或鼠标所在屏右上角；再依次核验恢复点击、超时关闭、拖动、全屏 Space 与多桌面。复测通过前保留废纸篓回退路径，不清空废纸篓。
