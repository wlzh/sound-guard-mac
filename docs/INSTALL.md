# 安装与卸载

v0.4.11 / build 27，开发预览；macOS 14.2+，Universal arm64/x86_64。实机范围见测试报告，其他平台及设备仍需验证。

## 安装

若 [公开 Release](https://github.com/wlzh/sound-guard-mac/releases) 已发布此版本，下载 `SoundGuard-v0.4.11-macos-universal.zip` 和 SHA256.txt，在同一目录执行 `shasum -a 256 -c SHA256.txt`。若尚未发布附件，可运行 `zsh scripts/package-release.sh` 本地构建。脚本同时保留版本专用 `.zip.sha256` 校验文件；同版本归档已存在时在构建前拒绝覆盖，先保管旧归档再决定是否重建。解压后把 Sound Guard.app 放入 `/Applications` 或 `~/Applications` 再打开。

当前 ad-hoc 签名，没有 Apple Developer ID 和公证。若 macOS 拦截，在确认来源和校验和后按系统“隐私与安全性”提供的允许打开流程操作；不建议全局关闭 Gatekeeper。升级前退出旧实例，再替换 App，不同时运行两份。

构建和打包不会自动替换 `/Applications` 中正在运行的 App。升级退出会丢失仅在内存中的恢复记录，因此不把生成发行包等同于安装或实机验收。

源码构建：在项目根运行 `zsh scripts/test-all.sh` 和 `zsh scripts/build-app.sh`，产物位于 `dist/Sound Guard.app`。默认模式无需录音权限；严格模式在非零受保护输出或启用的零音量守望中才会访问系统音频。恢复提醒关闭时不请求辅助功能；开启时系统会提示授权，拒绝后仍可运行并回退到鼠标所在屏幕。

## 升级与回退

升级前在 App 菜单正常退出，备份现装 App 和偏好。用 `codesign --verify --deep --strict` 确认待安装包，核对版本与二进制 SHA256 后再替换。启动后用 App 可执行文件的 `--status` 核对实际运行版本、音量、监听与严格模式的采样状态。本版本不迁移偏好格式，不需要重设音量、应用例外、登录项或系统权限。不要仅依据归档名称判断运行版本。

若启动、检测或实测未通过，正常退出新版，把旧 App 备份原样换回并启动；确认旧二进制 SHA256、版本及运行状态恢复。偏好若未变化无需导回，不用回退时重置权限或重启系统音频服务。保留旧包备份，直到新版通过正常设置下的持续监测和真实提醒复验。

## 卸载

先在 App 设置中关闭登录启动，再从菜单退出，删除 App。偏好位于 macOS 用户偏好域 `uk.869hr.SoundGuard`，如需彻底清除可执行 `defaults delete uk.869hr.SoundGuard`。可删除 `~/Library/Caches/uk.869hr.SoundGuard` 的单实例锁目录。应用退出后锁自动释放，文件残留不代表后台仍在运行。

卸载不修改系统当前音量，不会恢复被归零前的数值。
