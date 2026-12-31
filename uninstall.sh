#!/system/bin/sh
# dsha_keepalive v4.0.0 - uninstall
# 卸载：读配置（不硬编码 PKG）-> 停守护 -> 迁回 App -> 还原全部系统改动 -> 删除 BASE
MODDIR=${0%/*}
[ "$MODDIR" = "$0" ] && MODDIR=.
. "$MODDIR/common.sh"

umask 077 2>/dev/null

config_defaults
if ! config_load "$MODDIR/config.sh"; then
    echo "dsha_keepalive: 警告：config.sh 读取或校验失败，按默认配置还原"
fi

log_line uninstall "uninstall start: stop daemon, release app, restore system state"
stop_daemon
release_app || true
restore_all
rm -rf "$BASE" 2>/dev/null
echo "dsha_keepalive: 已停止守护、迁回 App 进程、还原系统策略并删除 $BASE"
exit 0
