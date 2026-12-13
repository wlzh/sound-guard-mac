#!/bin/zsh
set -euo pipefail
umask 077
if [[ $# != 1 ]]; then
    print -u2 '用法：zsh scripts/install-upgrade.sh /path/to/new/Sound\ Guard.app'
    exit 1
fi
installed='/Applications/Sound Guard.app'
incoming="${1:A}"
domain=uk.869hr.SoundGuard
executable=Contents/MacOS/SoundGuard
info=Contents/Info.plist
plist() { /usr/libexec/PlistBuddy -c "Print :$2" "$1"; }
json() { /usr/bin/plutil -extract "$2" raw -o - "$1"; }
installed_pid() {
    local command
    [[ "$1" == <-> ]] || return 1
    command=$(/bin/ps -ww -p "$1" -o command=) || return 1
    [[ "$command" == "$installed/$executable" || "$command" == "$installed/$executable "* ]]
}
[[ -d "$incoming" && "$incoming" != "$installed" && ! -L "$installed" && -w /Applications ]]
[[ "$(plist "$incoming/$info" CFBundleIdentifier)" == "$domain" ]]
[[ "$(plist "$installed/$info" CFBundleIdentifier)" == "$domain" ]]
source_build=$(plist "$installed/$info" CFBundleVersion)
target_build=$(plist "$incoming/$info" CFBundleVersion)
[[ "$source_build" == <-> && "$target_build" == <-> ]]
if (( source_build < 32 || target_build <= source_build )); then
    print -u2 '源版本未支持交接，或目标 build 没有递增；未退出或替换应用。'
    exit 1
fi
[[ "$(plist "$incoming/$info" SoundGuardUpgradeProtocol)" == 1 ]]
/usr/bin/codesign --verify --deep --strict "$incoming"
/usr/bin/codesign --verify --deep --strict "$installed"

backup_root="$HOME/Library/Application Support/Sound Guard/Backups"
mkdir -p "$backup_root"
backup=$(mktemp -d "$backup_root/upgrade.XXXXXXXX")
stage=$(mktemp -d /Applications/.soundguard-upgrade.XXXXXXXX)
cleanup() {
    # If replacement failed, retain the original staging bundle and the backup for recovery.
    if [[ ! -e "$stage/previous.app" ]]; then /bin/rm -r "$stage"; fi
}
trap cleanup EXIT
/usr/bin/ditto "$incoming" "$stage/next.app"
/usr/bin/codesign --verify --deep --strict "$stage/next.app"
/usr/bin/ditto "$installed" "$backup/Sound Guard.app"
/usr/bin/defaults export "$domain" "$backup/preferences.plist"
/usr/bin/cmp "$installed/$executable" "$backup/Sound Guard.app/$executable"
print "备份：$backup"
"$installed/$executable" --status > "$stage/before.json"
[[ "$(json "$stage/before.json" upgradeProtocol)" == 1 ]]
[[ "$(json "$stage/before.json" build)" == "$source_build" ]]
pid=$(json "$stage/before.json" pid)
record=$(json "$stage/before.json" upgradeRecoveryID)
if [[ "$record" == none && "$(json "$stage/before.json" zeroWatchSuppressed)" == true ]]; then
    print -u2 '当前静音选择没有可验证的恢复交接记录；旧实例保持运行，未替换应用。'
    exit 1
fi
installed_pid "$pid"
token=$(/usr/bin/uuidgen)
coproc "$installed/$executable" --prepare-upgrade "$token" "$pid" "$target_build" "$record"
helper=$!
if ! read -r -t 14 -p prepared || [[ "$prepared" != UPGRADE_READY=* ]]; then
    print -u2 '旧实例没有及时确认交接；未替换应用。'
    exit 1
fi
/bin/mv "$installed" "$stage/previous.app"
if ! /bin/mv "$stage/next.app" "$installed"; then
    /bin/mv "$stage/previous.app" "$installed"
    print -u2 '未能替换应用，已恢复原安装包；没有自动重启旧版。'
    exit 1
fi
/usr/bin/open -gj "$installed" --args --accept-upgrade "$token"
wait "$helper"
# LaunchServices can return before the new instance finishes Core Audio setup.
status_ready=false
for attempt in {1..6}; do
    if "$installed/$executable" --status > "$stage/after.json" 2> "$stage/status-error.log" &&
       [[ "$(json "$stage/after.json" build)" == "$target_build" ]]; then
        status_ready=true
        break
    fi
    sleep 1
done
if [[ "$status_ready" != true ]]; then
    print -u2 "未能核实新进程状态；请复核 --status，旧安装包仍在 $stage/previous.app。"
    exit 1
fi
[[ "$(json "$stage/after.json" build)" == "$target_build" ]]
new_pid=$(json "$stage/after.json" pid)
[[ "$new_pid" != "$pid" ]]
installed_pid "$new_pid"
[[ "$(json "$stage/after.json" sustainedFault)" == "" ]]
/usr/bin/cmp "$incoming/$executable" "$installed/$executable"
/usr/bin/codesign --verify --deep --strict "$installed"
/usr/bin/defaults export "$domain" "$stage/after-preferences.plist"
/usr/bin/cmp "$backup/preferences.plist" "$stage/after-preferences.plist"
expected=accepted
[[ "$record" != none ]] || expected=noExplicitRecord
if [[ "$(json "$stage/after.json" upgradeResult)" != "$expected" ]]; then
    print -u2 "目标已启动但未确认恢复交接；未调节音量。原包仍保留在 $stage/previous.app"
    exit 1
fi
/bin/mv "$stage/previous.app" "$backup/previous-install.app"
print "UPGRADE_VERIFIED=$expected; PID=$new_pid"
