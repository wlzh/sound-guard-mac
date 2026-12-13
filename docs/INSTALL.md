# 安装与卸载

v0.4.19 / build 35，开发预览；macOS 14.2+，Universal arm64/x86_64。本机验证范围见[测试报告](TESTING.md)。

## 保留升级前恢复记录

先用 `"/Applications/Sound Guard.app/Contents/MacOS/SoundGuard" --status` 只读检查。如果 `recoveryContextRetained=true` 且 `recoveryImplicit=false`，有一份显式原音量记录。build 31 及更早版本不导出精确的各声道原值；此时不可退出、覆盖或重启等待中的实例，先按原流程消费记录，复查没有新的显式记录后再升级。菜单百分比不能代替声道原值。

从 build 32 向更高且带升级协议 v1 的 build 更新时，可用仓库的 `zsh scripts/install-upgrade.sh "/本地构建路径/Sound Guard.app"`。脚本核对 Bundle ID、签名和 build，预先暂存经验证的 App 并备份偏好和旧包，使用只针对源 PID、记录 ID 与目标 build 的一次性令牌请求优雅退出。源端和目标端通过重叠的只读 Core Audio 监听及两端读数确认输出，目标启动前销毁令牌，不自动恢复声音。不要在升级时改变输出、静音、音量或偏好；若检测到变化、校验失败、超时或接口不兼容，不接续原音量。勿强制退出或手动复用旧令牌；失败时检查终端输出、备份和 `upgradeResult`。正常退出、重启、崩溃和直接拖拽替换均不启用交接。

## 安装

如果当前静音选择没有可验证的显式恢复记录，安装脚本会保留旧实例并停止，不会通过重启清除静音范围。

若 [公开 Release](https://github.com/wlzh/sound-guard-mac/releases) 已发布此版本，下载 `SoundGuard-v0.4.19-macos-universal.zip` 和 SHA256.txt，在同一目录执行 `shasum -a 256 -c SHA256.txt`。若尚未发布附件，可运行 `zsh scripts/package-release.sh` 本地构建。脚本同时保留版本专用 `.zip.sha256` 校验文件；同版本归档已存在时在构建前拒绝覆盖，先保管旧归档再决定是否重建。解压后把 Sound Guard.app 放入 `/Applications` 或 `~/Applications` 再打开。

当前 ad-hoc 签名，没有 Apple Developer ID 和公证。若 macOS 拦截，在确认来源和校验和后按系统“隐私与安全性”提供的允许打开流程操作；不建议全局关闭 Gatekeeper。有待恢复记录时使用上述交接流程，不手动退出；无记录且不需要交接时，退出旧实例再替换 App，不同时运行两份。

构建和打包不会自动替换 `/Applications` 中正在运行的 App。升级退出会丢失仅在内存中的恢复记录，因此不把生成发行包等同于安装或实机验收。

源码构建：在项目根运行 `zsh scripts/test-all.sh` 和 `zsh scripts/build-app.sh`，产物位于 `dist/Sound Guard.app`。默认模式无需录音权限；严格模式在非零受保护输出或启用的零音量守望中才会访问系统音频。恢复提醒关闭时不请求辅助功能；开启时系统会提示授权，拒绝后仍可运行并回退到鼠标所在屏幕。

## 升级与回退

升级前在 App 菜单正常退出，备份现装 App 和偏好。用 `codesign --verify --deep --strict` 确认待安装包，核对版本与二进制 SHA256 后再替换。启动后用 App 可执行文件的 `--status` 核对实际运行版本、音量、监听与严格模式的采样状态。本版本不迁移偏好格式，不需要重设音量、应用例外、登录项或系统权限。不要仅依据归档名称判断运行版本。

若启动、检测或实测未通过，正常退出新版，把旧 App 备份原样换回并启动；确认旧二进制 SHA256、版本及运行状态恢复。偏好若未变化无需导回，不用回退时重置权限或重启系统音频服务。保留旧包备份，直到新版通过正常设置下的持续监测和真实提醒复验。

本机 v0.4.12 / build 28 预览使用 `/Applications/Sound Guard Preview.app`，还不是对标准路径的正式替换。两版共用同一个 Bundle ID 和偏好，必须只运行一份。确认没有旧实例时，可用 `open -a "/Applications/Sound Guard Preview.app"` 按路径启动；再执行 `"/Applications/Sound Guard Preview.app/Contents/MacOS/SoundGuard" --status`，核对版本、PID 和实际可执行路径，不以 App 名称判断。

按 2026-12-12 的修复交付，预览版已由 0.4.11 build 27 原地替换为 0.4.12 build 28：旧 App 以「Sound Guard Preview 0.4.11 build 27 (removed 20261212-191955).app」移入废纸篓，未清空；偏好域 `uk.869hr.SoundGuard` 未改动。回退时先正常退出新版（菜单退出或 `osascript -e 'quit app "Sound Guard Preview"'`），在废纸篓找到上述副本，用 Finder 的「放回原处」或手动拖回 `/Applications` 恢复原路径，核对签名后打开，再以 `--status` 确认显示 0.4.11 / build 27；目视复测通过前不要清空废纸篓。

按本次用户授权，`/Applications/Sound Guard.app` 和 12 份已识别的旧版 App 回退副本已移入废纸篓，未清空，且未移动新版或用户设置。原登录项未改动，若仍指向已移走的旧路径，重新登录时可能不启动预览版；必要时手动按上述路径检查。回退时先从废纸篓找到原安装包，使用 Finder 的「放回原处」恢复原路径并核对签名和 0.4.10 / build 26；确认预览版已正常退出后再打开旧版。验收期间不要清空废纸篓。

## 卸载

先在 App 设置中关闭登录启动，再从菜单退出，删除 App。偏好位于 macOS 用户偏好域 `uk.869hr.SoundGuard`，如需彻底清除可执行 `defaults delete uk.869hr.SoundGuard`。可删除 `~/Library/Caches/uk.869hr.SoundGuard` 的单实例锁目录。应用退出后锁自动释放，文件残留不代表后台仍在运行。

卸载不修改系统当前音量，不会恢复被归零前的数值。
