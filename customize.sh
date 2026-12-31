#!/system/bin/sh
# KernelSU / ReSukiSU 安装钩子 - dsha_keepalive v4.0.0
# MODPATH 由框架提供；本脚本只处理安装期目录/权限与旧进程清理，不启动任何守护或 App。

if ! command -v ui_print >/dev/null 2>&1; then
    ui_print() { echo "$*"; }
fi
if ! command -v set_perm >/dev/null 2>&1; then
    set_perm() {
        chown "$2:$3" "$1" 2>/dev/null
        chmod "$4" "$1" 2>/dev/null
    }
fi
if ! command -v set_perm_recursive >/dev/null 2>&1; then
    set_perm_recursive() {
        chown -R "$2:$3" "$1" 2>/dev/null
        find "$1" -type d -exec chmod "$4" {} + 2>/dev/null
        find "$1" -type f -exec chmod "$5" {} + 2>/dev/null
    }
fi

ui_print "- DSHA 保活模块 dsha_keepalive v4.0.0 安装中"
ui_print "- 仅支持 DSHA（默认 dsh.android.client）"

# 基础目录 0700（日志写入其 Logs 子目录）
mkdir -p /data/local/DshaKeepalive/Logs
chmod 700 /data/local/DshaKeepalive /data/local/DshaKeepalive/Logs 2>/dev/null

# 结束旧版本守护与日志采集：按 /proc/<pid>/cmdline 中的脚本路径匹配，不做模糊 pkill
for d in /proc/[0-9]*; do
    [ -d "$d" ] || continue
    [ -r "$d/cmdline" ] || continue
    _pid=${d#/proc/}
    [ "$_pid" = "$$" ] && continue
    _cmd=$(tr '\000' ' ' <"$d/cmdline" 2>/dev/null)
    case "$_cmd" in
        */dsha_keepalive/watchdog.sh*|*/dsha_keepalive/keepalived.sh*)
            if kill "$_pid" 2>/dev/null; then
                ui_print "- 已结束旧守护进程 $_pid"
            fi
            ;;
        *logcat*"/data/local/DshaKeepalive/Logs/app.log"*)
            if kill "$_pid" 2>/dev/null; then
                ui_print "- 已结束旧日志采集进程 $_pid"
            fi
            ;;
    esac
done
rm -f /data/local/DshaKeepalive/keepalived.pid \
      /data/local/DshaKeepalive/watchdog.pid \
      /data/local/DshaKeepalive/applog.pid 2>/dev/null

# 模块文件权限
set_perm_recursive "$MODPATH" 0 0 0755 0644
for _f in common.sh watchdog.sh keepalived.sh service.sh post-fs-data.sh action.sh uninstall.sh customize.sh; do
    set_perm "$MODPATH/$_f" 0 0 0755
done

ui_print "- v4.0.0：无图形界面，仅保留 root 命令行 action.sh"
ui_print "- 不拉起 App：App 不在时只记日志（app gone）"
ui_print "- 默认极硬模式（MIGRATE_UID_CGROUP=1）：迁移期间系统「强行停止」对 DSHA 可能无效"
ui_print "- 配置见 config.sh；原理、代价与恢复方法详见 README.md"
ui_print "- 安装完成：重启设备后生效（由 service.sh 在开机后启动守护；安装阶段不启动守护）"
