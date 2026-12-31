#!/system/bin/sh
# dsha_keepalive v4.0.0 - action.sh
# root 命令行入口：action.sh [status|start|stop|pause|resume|restart|verify|log [n]|expert|help]

_uid=$(id -u 2>/dev/null | tr -d ' \r\n')
if [ "$_uid" != "0" ]; then
    echo "需要 root：请在 KernelSU 模块页点「执行」或用 root shell 运行本脚本"
    exit 1
fi

MODDIR=${0%/*}
[ "$MODDIR" = "$0" ] && MODDIR=.
. "$MODDIR/common.sh"

umask 077 2>/dev/null

config_defaults
if ! config_load "$MODDIR/config.sh"; then
    echo "警告：$MODDIR/config.sh 读取或校验失败，使用默认配置"
fi

usage() {
    cat <<'EOF'
用法: action.sh [命令]
  status            查看守护/进程/配置摘要/cgroup/最近 15 行日志（默认）
  start             启动守护（watchdog + worker）
  stop              停止守护，迁回 App 进程并还原系统策略
  pause             暂停保护（写入 .paused，迁回进程并还原控制；重启后不保留）
  resume            移除 .paused，下一轮自动恢复保护
  restart           重启守护（保留 .paused）
  verify            自检：oom_score_adj、cgroup、phantom、standby、appops、Doze、adaptive power、守护
  log [n]           查看 keepalive.log 最近 n 行（默认 30，n 为 1-1000 的正整数）
  expert            已移除（v4 默认极硬）
  help, -h          显示本帮助
EOF
}

script_pid() {
    local _file _script _p _list
    _file=$1
    _script=$2
    _p=$(cat "$_file" 2>/dev/null | tr -d '\r\n')
    if pid_is_script "$_p" "$_script"; then
        printf '%s\n' "$_p"
        return 0
    fi
    _list=$(list_script_pids "$_script")
    if [ -n "$_list" ]; then
        printf '%s\n' "${_list%% *}"
        return 0
    fi
    return 1
}

print_watchdog() {
    local _p
    if watchdog_running; then
        _p=$(script_pid "$WATCHDOG_PIDFILE" "$MODDIR/watchdog.sh" 2>/dev/null) || _p=""
        echo "watchdog: [运行] PID ${_p:-未知}"
    else
        echo "watchdog: [未运行]"
    fi
}

print_worker() {
    local _p
    if worker_running; then
        _p=$(script_pid "$PIDFILE" "$MODDIR/keepalived.sh" 2>/dev/null) || _p=""
        echo "worker:   [运行] PID ${_p:-未知}"
    else
        echo "worker:   [未运行]"
    fi
}

show_status() {
    local _mp _aux _pids _p _cg _en
    echo "== dsha_keepalive 状态 =="
    print_watchdog
    print_worker
    if applog_running; then
        echo "logcat:   [运行] PID $(list_applog_pids)"
    else
        echo "logcat:   [未运行]"
    fi
    _mp=$(main_pid 2>/dev/null) || _mp=""
    _aux=$(aux_pids 2>/dev/null) || _aux=""
    echo "主进程(main): ${_mp:-未运行}"
    echo "关联进程(aux): ${_aux:-无}"
    if [ "$ENABLED" = "1" ]; then _en="启用"; else _en="已停用（自动释放迁移并还原控制）"; fi
    echo "ENABLED: $ENABLED ($_en)"
    if [ -f "$PAUSED_FILE" ]; then
        if [ -s "$PAUSED_FILE" ]; then
            echo "paused: 是（重启后不保留；resume 恢复） $(head -n1 "$PAUSED_FILE" 2>/dev/null)"
        else
            echo "paused: 是（重启后不保留；resume 恢复）"
        fi
    else
        echo "paused: 否"
    fi
    echo "配置: INTERVAL=$INTERVAL OOM_ADJ=$OOM_ADJ MIGRATE_UID_CGROUP=$MIGRATE_UID_CGROUP DISABLE_PHANTOM_LIMIT=$DISABLE_PHANTOM_LIMIT OPT_LOGCAT=$OPT_LOGCAT UNFREEZE_CGROUP=$UNFREEZE_CGROUP OPT_DISABLE_DOZE=$OPT_DISABLE_DOZE OPT_GLOBAL_POWER=$OPT_GLOBAL_POWER"
    echo "== 进程 cgroup =="
    _pids=$(find_pids 2>/dev/null) || _pids=""
    if [ -n "$_pids" ]; then
        for _p in $_pids; do
            _cg=$(cgroup_path_of "$_p" 2>/dev/null) || _cg="未知"
            echo "  pid $_p -> $_cg"
        done
    else
        echo "  (无 DSHA 进程)"
    fi
    echo "== 最近 15 行日志 =="
    if [ -f "$KEEP_LOG" ]; then
        tail -n 15 "$KEEP_LOG" 2>/dev/null
    else
        echo "(无日志：$KEEP_LOG)"
    fi
    echo
    echo "提示：action.sh verify 查看防线；action.sh log [n] 看日志；action.sh help 看用法"
}

show_verify() {
    local _pids _p _oom _cg _op _mode _val _wl _ap
    echo "== 自检 verify =="
    echo "-- 进程 / cgroup / oom_score_adj --"
    _pids=$(find_pids 2>/dev/null) || _pids=""
    if [ -n "$_pids" ]; then
        for _p in $_pids; do
            _oom=$(cat "$PROC_ROOT/$_p/oom_score_adj" 2>/dev/null) || _oom="?"
            [ -n "$_oom" ] || _oom="?"
            _cg=$(cgroup_path_of "$_p" 2>/dev/null) || _cg="未知(非 cgroup v2)"
            echo "  pid $_p: oom_score_adj=$_oom cgroup=$_cg"
        done
    else
        echo "  DSHA 进程未运行（无 oom_score_adj / cgroup）"
    fi
    echo "-- phantom --"
    _val=$(device_config get activity_manager max_phantom_processes 2>/dev/null | tr -d '\r\n')
    echo "  max_phantom_processes: ${_val:-（空）}"
    _val=$(settings get global settings_enable_monitor_phantom_procs 2>/dev/null | tr -d '\r\n')
    echo "  settings_enable_monitor_phantom_procs: ${_val:-（空）}"
    echo "-- standby / appops --"
    _val=$(standby_bucket 2>/dev/null) || _val=""
    if [ -n "$_val" ]; then
        _mode=$(_kl_bucket_name "$_val" 2>/dev/null) || _mode=""
        if [ -n "$_mode" ]; then
            echo "  standby bucket: $_val ($_mode)"
        else
            echo "  standby bucket: $_val"
        fi
    else
        echo "  standby bucket: 未知"
    fi
    for _op in $APP_OPS; do
        _mode=$(appop_mode "$_op" 2>/dev/null) || _mode="unknown"
        [ -n "$_mode" ] || _mode="unknown"
        echo "  appop $_op: $_mode"
    done
    echo "-- doze / adaptive power --"
    _wl=$(dumpsys deviceidle whitelist 2>/dev/null | grep -F "$PKG")
    if [ -n "$_wl" ]; then
        echo "  doze whitelist: $_wl"
    else
        echo "  doze whitelist: (未在白名单)"
    fi
    _ap=$(read_global_power 2>/dev/null)
    echo "  adaptive power: ${_ap:-（无法读取）}"
    echo "-- daemon --"
    print_watchdog
    print_worker
}

cmd=${1:-status}
case "$cmd" in
    status)
        show_status
        exit 0
        ;;
    start)
        if watchdog_running; then
            _wp=$(script_pid "$WATCHDOG_PIDFILE" "$MODDIR/watchdog.sh" 2>/dev/null) || _wp=""
            echo "守护已在运行 (watchdog PID ${_wp:-未知})"
            if [ -f "$PAUSED_FILE" ]; then
                echo "注意：当前处于暂停状态（.paused），执行 action.sh resume 后下一轮恢复保护"
            fi
            exit 0
        fi
        if start_daemon; then
            _wp=$(script_pid "$WATCHDOG_PIDFILE" "$MODDIR/watchdog.sh" 2>/dev/null) || _wp=""
            echo "已启动守护 (watchdog PID ${_wp:-未知})"
            if [ -f "$PAUSED_FILE" ]; then
                echo "注意：当前处于暂停状态（.paused），执行 action.sh resume 后下一轮恢复保护"
            fi
            exit 0
        fi
        echo "启动守护失败，请查看日志：$KEEP_LOG"
        exit 1
        ;;
    stop)
        stop_daemon
        _rel=0
        release_app || _rel=1
        restore_control
        if [ "$_rel" = "1" ]; then
            echo "守护已停止，已还原系统策略；警告：部分进程未能迁回 cgroup（详见日志 $KEEP_LOG）"
        else
            echo "守护已停止，进程已迁回 cgroup，系统策略已还原"
        fi
        exit 0
        ;;
    pause)
        ensure_base
        if ! : >"$PAUSED_FILE" 2>/dev/null; then
            echo "暂停失败：无法写入 $PAUSED_FILE"
            exit 1
        fi
        log_line action "paused by action.sh"
        _rel=0
        release_app || _rel=1
        restore_control
        if [ "$_rel" = "1" ]; then
            echo "已暂停保护（.paused 已写入，重启后不保留）；警告：部分进程未能迁回 cgroup（详见日志 $KEEP_LOG）"
        else
            echo "已暂停保护（.paused 已写入，进程已迁回并还原系统策略；重启后不保留；action.sh resume 恢复）"
        fi
        exit 0
        ;;
    resume)
        rm -f "$PAUSED_FILE" 2>/dev/null
        log_line action "resumed by action.sh"
        echo "已移除暂停标记 .paused：守护将在下一轮轮询（约 ${INTERVAL} 秒内）自动恢复保护"
        if ! watchdog_running; then
            echo "注意：守护当前未运行，请执行 action.sh start"
        fi
        exit 0
        ;;
    restart)
        stop_daemon
        release_app || true
        restore_control
        if start_daemon; then
            _wp=$(script_pid "$WATCHDOG_PIDFILE" "$MODDIR/watchdog.sh" 2>/dev/null) || _wp=""
            echo "已重启守护 (watchdog PID ${_wp:-未知})"
            if [ -f "$PAUSED_FILE" ]; then
                echo "注意：.paused 保留，当前仍为暂停状态；执行 action.sh resume 后恢复保护"
            fi
            exit 0
        fi
        echo "重启守护失败，请查看日志：$KEEP_LOG"
        exit 1
        ;;
    verify)
        show_verify
        exit 0
        ;;
    log)
        _n=${2:-30}
        _bad=0
        case "$_n" in
            ''|*[!0-9]*) _bad=1;;
            *)
                _n=$(printf '%s' "$_n" | sed 's/^0*//')
                case "$_n" in ''|*[!0-9]*) _bad=1;; esac
                ;;
        esac
        if [ "$_bad" = "0" ]; then
            if [ "${#_n}" -gt 4 ] || [ "$_n" -lt 1 ] || [ "$_n" -gt 1000 ]; then
                _bad=1
            fi
        fi
        if [ "$_bad" = "1" ]; then
            echo "用法：action.sh log [n]，n 为 1-1000 的正整数（默认 30）"
            exit 1
        fi
        if [ -f "$KEEP_LOG" ]; then
            tail -n "$_n" "$KEEP_LOG" 2>/dev/null
        else
            echo "(无日志：$KEEP_LOG)"
        fi
        exit 0
        ;;
    expert)
        echo "v4 极硬已是默认，expert 已移除（MIGRATE_UID_CGROUP=1）"
        exit 0
        ;;
    help|-h|--help)
        usage
        exit 0
        ;;
    *)
        echo "未知命令：$cmd"
        usage
        exit 1
        ;;
esac
