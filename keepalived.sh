#!/system/bin/sh
# dsha_keepalive v4.0.0 - keepalived.sh
# worker：每 INTERVAL 秒一轮。
# 每轮：ensure_base/rotate_log -> 重载校验 config（失败保留旧值且只记一次）-> 模式判定
#   disabled: ENABLED!=1；paused: .paused 存在；否则 active。
# active: unfreeze_processes(UNFREEZE=1) -> protect_pids -> migrate_pids(MIGRATE=1) 或
#   release_app(MIGRATE=0) -> unfreeze_processes(UNFREEZE=1) -> 自身 oom ->
#   phantom_ensure+apply_policy（首次活跃/每 ~600s）/ check_policy_drift（每 ~60s 且 app 在线）。
# 非 active: release_app + restore_control（不写 oom、不迁移、不调 apply_policy）。
# 非 --once 时每 tick 按 OPT_LOGCAT 同步 app.log 采集（暂停/停用期间也保留采集）。
# --once：只跑一轮后退出，不写/删 pid、不起停 logcat、不 sleep。任何模式都不启动 App。

MODDIR=${MODDIR:-$(cd "$(dirname "$0")" 2>/dev/null && pwd)}
if [ -z "$MODDIR" ] || [ ! -f "$MODDIR/common.sh" ]; then
    MODDIR=$(dirname "$0")
fi
if [ ! -f "$MODDIR/common.sh" ]; then
    echo "keepalived.sh: common.sh not found in $MODDIR" >&2
    exit 1
fi
. "$MODDIR/common.sh"

CONFIG_FILE=$MODDIR/config.sh
ONCE=0
[ "${1:-}" = "--once" ] && ONCE=1

VERSION=$(sed -n 's/^version=//p' "$MODDIR/module.prop" 2>/dev/null | head -n1)
VERSION=${VERSION:-unknown}

LAST_MODE=""
LAST_APP=""
FAIL_LOGGED=0
POLICY_DONE=0
SINCE_POLICY=0
SINCE_DRIFT=0
TICK=0

# 重载配置；失败保留旧值；连续失败只记一次日志，恢复成功后重置标记
_load_config() {
    if config_load "$CONFIG_FILE" 2>/dev/null; then
        FAIL_LOGGED=0
        return 0
    fi
    if [ "$FAIL_LOGGED" = "0" ]; then
        log_line keepalived "config load failed ($CONFIG_FILE); keeping defaults/previous values"
        FAIL_LOGGED=1
    fi
    return 1
}

cleanup() {
    trap '' INT TERM HUP
    local _pf
    [ -n "${SLEEP_PID:-}" ] && kill "$SLEEP_PID" 2>/dev/null
    log_line keepalived "keepalived exiting (pid=$$)"
    stop_applog
    release_app
    restore_control
    _pf=$(cat "$PIDFILE" 2>/dev/null | tr -d '\r\n')
    if [ "$_pf" = "$$" ]; then
        rm -f "$PIDFILE" 2>/dev/null
    fi
    exit 0
}

run_tick() {
    local _pids _mpid _mode _app
    TICK=$((TICK + 1))
    ensure_base
    rotate_log "$KEEP_LOG"
    _load_config

    if [ "$ENABLED" != "1" ]; then
        _mode=disabled
    elif [ -f "$PAUSED_FILE" ]; then
        _mode=paused
    else
        _mode=active
    fi
    if [ "$_mode" != "$LAST_MODE" ]; then
        if [ -z "$LAST_MODE" ]; then
            case "$_mode" in
                active)   log_line keepalived "mode=active";;
                paused)   log_line keepalived "mode=paused ($PAUSED_FILE present)";;
                disabled) log_line keepalived "mode=disabled (ENABLED=$ENABLED)";;
            esac
        else
            log_line keepalived "mode change: $LAST_MODE -> $_mode"
        fi
        LAST_MODE=$_mode
    fi

    _mpid=$(main_pid) || _mpid=""
    _pids=$(find_pids)
    if [ -n "$_mpid" ]; then
        _app=up
    else
        _app=down
    fi
    if [ "$_app" != "$LAST_APP" ]; then
        if [ "$_app" = "up" ]; then
            log_line keepalived "app online (pid=$_mpid)"
        else
            log_line keepalived "app gone (main pid missing)"
        fi
        LAST_APP=$_app
    fi

    if [ "$_mode" = "active" ]; then
        # 先按当前 cgroup 路径解冻，再锁 OOM / 迁移；迁移后再按新路径解冻一次
        if [ "$UNFREEZE_CGROUP" = "1" ] && [ -n "$_pids" ]; then
            unfreeze_processes "$_pids"
        fi
        if [ -n "$_pids" ]; then
            protect_pids "$_pids"
        fi
        if [ "$MIGRATE_UID_CGROUP" = "1" ]; then
            migrate_pids
        else
            release_app
        fi
        if [ "$UNFREEZE_CGROUP" = "1" ] && [ -n "$_pids" ]; then
            unfreeze_processes "$_pids"
        fi
        # worker 自身 oom（仅在 oom_score_adj 存在时尝试；测试 fake proc 下通常不存在）
        if [ -e "$PROC_ROOT/$$/oom_score_adj" ]; then
            printf '%s\n' "$OOM_ADJ" >"$PROC_ROOT/$$/oom_score_adj" 2>/dev/null || true
        fi
        if [ "$POLICY_DONE" = "0" ] || [ "$SINCE_POLICY" -ge 600 ]; then
            phantom_ensure
            apply_policy
            rotate_log "$KEEP_LOG"
            POLICY_DONE=1
            SINCE_POLICY=0
            SINCE_DRIFT=0
        fi
        if [ -n "$_mpid" ] && [ "$SINCE_DRIFT" -ge 60 ]; then
            check_policy_drift
            SINCE_DRIFT=0
        fi
    else
        release_app
        restore_control
        POLICY_DONE=0
    fi

    if [ "$ONCE" = "0" ]; then
        sync_applog
    fi

    SINCE_POLICY=$((SINCE_POLICY + INTERVAL))
    SINCE_DRIFT=$((SINCE_DRIFT + INTERVAL))
    return 0
}

if [ "$ONCE" = "1" ]; then
    config_defaults
    run_tick
    log_line keepalived "one-shot done"
    exit 0
fi

# ---- daemon 模式 ----
ensure_base
config_defaults
_load_config

# 已有 worker 在跑则不重复启动（只看 PIDFILE 指向的进程；不用 list_script_pids，
# 避免 command substitution 子 shell 继承 cmdline 导致把自己当成另一个 worker）
_existing=$(cat "$PIDFILE" 2>/dev/null | tr -d '\r\n')
if [ -n "$_existing" ] && [ "$_existing" != "$$" ] && pid_is_script "$_existing" "$MODDIR/keepalived.sh"; then
    log_line keepalived "another worker is already running (pid $_existing), exiting"
    exit 0
fi

trap cleanup INT TERM HUP

atomic_write "$PIDFILE" "$$" || true
log_line keepalived "keepalived start (version=$VERSION pid=$$ pkg=$PKG interval=${INTERVAL}s oom=$OOM_ADJ migrate=$MIGRATE_UID_CGROUP)"

while :; do
    run_tick
    # 1 秒粒度累计到 INTERVAL，TERM/INT/HUP 可在 1 秒内触发 cleanup
    _sec=0
    while [ "$_sec" -lt "$INTERVAL" ]; do
        sleep_interruptible 1
        _sec=$((_sec + 1))
    done
done
