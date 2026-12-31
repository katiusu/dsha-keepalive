#!/system/bin/sh
# dsha_keepalive v4.0.0 - watchdog.sh
# 监督 keepalived.sh：每 5 秒检查一次 worker，不在就重启并记 restart #N。
# 单实例：LOCK_DIR（mkdir 原子）+ 锁内 pid 文件（\$LOCK_DIR/pid）；
# 自身 pid 写入 WATCHDOG_PIDFILE。退出（INT/TERM/HUP）时停 worker/applog 并清理自己的 pid 与锁。
# 不启动 App，不修改系统策略。

MODDIR=${MODDIR:-$(cd "$(dirname "$0")" 2>/dev/null && pwd)}
if [ -z "$MODDIR" ] || [ ! -f "$MODDIR/common.sh" ]; then
    MODDIR=$(dirname "$0")
fi
if [ ! -f "$MODDIR/common.sh" ]; then
    echo "watchdog.sh: common.sh not found in $MODDIR" >&2
    exit 1
fi
. "$MODDIR/common.sh"

RESTARTS=0
FIRST=1

# 锁内 pid 是否为存活的 watchdog 脚本（严格匹配绝对路径；手工相对路径启动时按脚本名兜底）
_is_watchdog_pid() {
    local _p
    _p=$1
    [ -n "$_p" ] || return 1
    pid_is_script "$_p" "$MODDIR/watchdog.sh" && return 0
    [ -r "$PROC_ROOT/$_p/cmdline" ] || return 1
    tr '\000' '\n' <"$PROC_ROOT/$_p/cmdline" 2>/dev/null | grep -q -E '(^|/)watchdog\.sh$'
}

_lock_pid() {
    cat "$LOCK_DIR/pid" 2>/dev/null | tr -d '\r\n'
}

# 返回 0=拿到锁；1=已有 watchdog 在运行或锁被接管；2=无法获取
_acquire_lock() {
    local _i _j _lp _own
    _i=0
    while [ "$_i" -lt 5 ]; do
        if mkdir "$LOCK_DIR" 2>/dev/null; then
            atomic_write "$LOCK_DIR/pid" "$$" || true
            sleep 0.1 2>/dev/null || sleep 1
            _own=$(_lock_pid)
            if [ "$_own" = "$$" ]; then
                return 0
            fi
            log_line watchdog "lock $LOCK_DIR taken over by pid ${_own:-?}, exiting"
            return 1
        fi
        # 锁已存在：读锁内 pid；刚创建的锁可能还没写完 pid，短暂重试
        _lp=$(_lock_pid)
        _j=0
        while [ -z "$_lp" ] && [ "$_j" -lt 10 ]; do
            sleep 0.1 2>/dev/null || sleep 1
            _lp=$(_lock_pid)
            _j=$((_j + 1))
        done
        if _is_watchdog_pid "$_lp"; then
            log_line watchdog "another watchdog is running (pid $_lp), exiting"
            return 1
        fi
        # 陈旧锁（pid 缺失/已死/不是 watchdog）：清理后重试
        case "$LOCK_DIR" in
            ''|/) log_line watchdog "invalid lock dir '$LOCK_DIR'"; return 2;;
        esac
        rm -rf "$LOCK_DIR" 2>/dev/null
        _i=$((_i + 1))
    done
    log_line watchdog "cannot acquire lock $LOCK_DIR"
    return 2
}

_start_worker() {
    if command -v setsid >/dev/null 2>&1; then
        setsid sh "$MODDIR/keepalived.sh" >/dev/null 2>&1 &
    else
        sh "$MODDIR/keepalived.sh" >/dev/null 2>&1 &
    fi
    return 0
}

cleanup() {
    trap '' INT TERM HUP
    local _pf _lp
    [ -n "${SLEEP_PID:-}" ] && kill "$SLEEP_PID" 2>/dev/null
    stop_script "$MODDIR/keepalived.sh"
    stop_applog
    _pf=$(cat "$WATCHDOG_PIDFILE" 2>/dev/null | tr -d '\r\n')
    if [ "$_pf" = "$$" ]; then
        rm -f "$WATCHDOG_PIDFILE" 2>/dev/null
    fi
    _lp=$(_lock_pid)
    if [ "$_lp" = "$$" ]; then
        case "$LOCK_DIR" in
            ''|/) ;;
            *) rm -rf "$LOCK_DIR" 2>/dev/null;;
        esac
    fi
    log_line watchdog "watchdog exiting (pid=$$ restarts=$RESTARTS)"
    exit 0
}

ensure_base
_acquire_lock
_rc=$?
if [ "$_rc" = "1" ]; then
    exit 0
elif [ "$_rc" != "0" ]; then
    exit 1
fi

atomic_write "$WATCHDOG_PIDFILE" "$$" || true
trap cleanup INT TERM HUP
log_line watchdog "watchdog started (pid=$$ module=$MODDIR)"

while :; do
    if worker_running; then
        :
    elif [ "$FIRST" = "1" ]; then
        _start_worker
        log_line watchdog "worker start (initial)"
    else
        RESTARTS=$((RESTARTS + 1))
        log_line watchdog "worker restart #$RESTARTS (worker not running)"
        _start_worker
    fi
    FIRST=0
    sleep_interruptible 5
done
