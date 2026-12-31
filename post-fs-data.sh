#!/system/bin/sh
# dsha_keepalive v4.0.0 - post-fs-data
# 只建目录并清理轮次状态；不启动 App，也不启动守护。
MODDIR=${0%/*}
[ "$MODDIR" = "$0" ] && MODDIR=.
. "$MODDIR/common.sh"

umask 077 2>/dev/null
ensure_base
: >"$KEEP_LOG" 2>/dev/null

# 清理上一轮/本次开机的临时状态；保留 .orig_*、.app_uid、.cgroup_prefix（跨重启自愈/还原用）
rm -f "$PAUSED_FILE" "$BASE/.seen" "$BASE/.daemon_mode" \
    "$PIDFILE" "$WATCHDOG_PIDFILE" "$APPLOG_PIDFILE" "$BASE/.applog" 2>/dev/null
rm -rf "$LOCK_DIR" 2>/dev/null

date +%s >"$BASE/.boot_ts" 2>/dev/null

log_line post-fs-data "post-fs-data: base=$BASE, runtime state cleared (orig markers and cgroup memory kept); no app or daemon started"
exit 0
