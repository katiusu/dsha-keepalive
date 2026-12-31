#!/system/bin/sh
# dsha_keepalive v4.0.0 - late_start service
# 等 sys.boot_completed（最多 600 秒）后总是启动 watchdog；
# 是否真正保护由 worker 每轮按 ENABLED / .paused 决定（不看 ENABLED 启动，保证双向切换生效）。
MODDIR=${0%/*}
[ "$MODDIR" = "$0" ] && MODDIR=.
. "$MODDIR/common.sh"

_boot_tries=0
while [ "$(getprop sys.boot_completed 2>/dev/null | tr -d ' \r\n')" != "1" ]; do
    if [ "$_boot_tries" -ge 600 ]; then
        break
    fi
    sleep 1
    _boot_tries=$((_boot_tries + 1))
done

umask 077 2>/dev/null
ensure_base

if [ "$(getprop sys.boot_completed 2>/dev/null | tr -d ' \r\n')" = "1" ]; then
    log_line service "service.sh start: sys.boot_completed=1 (waited ${_boot_tries}s)"
else
    log_line service "service.sh start: sys.boot_completed timeout after ${_boot_tries}s, continue"
fi

config_defaults
if config_load "$MODDIR/config.sh"; then
    log_line service "config loaded: ENABLED=$ENABLED PKG=$PKG INTERVAL=$INTERVAL OOM_ADJ=$OOM_ADJ MIGRATE_UID_CGROUP=$MIGRATE_UID_CGROUP"
else
    log_line service "config load failed, using defaults: ENABLED=$ENABLED PKG=$PKG INTERVAL=$INTERVAL OOM_ADJ=$OOM_ADJ MIGRATE_UID_CGROUP=$MIGRATE_UID_CGROUP"
fi

log_line service "starting daemon (watchdog); ENABLED=$ENABLED (always start so ENABLED toggles work)"
if start_daemon; then
    _started=1
    log_line service "daemon started (watchdog running)"
else
    _started=0
    log_line service "daemon start failed"
fi

# 更新模块说明：版本、极硬开关、ENABLED、无 WebUI / 不拉起、详见 README
_ver=$(sed -n 's/^version=//p' "$MODDIR/module.prop" 2>/dev/null | head -n1)
[ -n "$_ver" ] || _ver="v4.0.0"
case "$MIGRATE_UID_CGROUP" in
    1) _hard="极硬开(MIGRATE_UID_CGROUP=1)";;
    *) _hard="极硬关(MIGRATE_UID_CGROUP=$MIGRATE_UID_CGROUP)";;
esac
if [ "$_started" = "1" ]; then _daemon_txt="守护运行中"; else _daemon_txt="守护启动失败"; fi
if [ "$ENABLED" = "1" ]; then _en_txt="启用"; else _en_txt="已停用(空闲并还原控制)"; fi
_desc="$_ver | $_daemon_txt | $_hard | ENABLED=$ENABLED($_en_txt) | 无图形界面（仅 action.sh 命令行），不拉起 App | 详见 README"
if set_module_description "$MODDIR/module.prop" "$_desc"; then
    log_line service "module.prop description updated"
else
    log_line service "module.prop description update failed"
fi

exit 0
