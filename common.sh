#!/system/bin/sh
# dsha_keepalive v4.0.0 - common.sh
# 共用函数库：被所有脚本 source。脚本先设置 MODDIR 再 . "$MODDIR/common.sh"。
# 本文件只做路径初始化与函数定义；不启动守护、不修改系统状态。
# 测试覆盖：KL_BASE（BASE）、KL_PROC_ROOT（PROC_ROOT）、KL_CGROUP_ROOT（CGROUP_ROOT）、KL_LOG_MAX。
# 所有函数名与参数见 docs/superpowers/plans/2026-12-31-dsha-keepalive-v4.md 的 Common API。

# ---- 路径与固定常量 ----
if [ -z "${MODDIR:-}" ] || [ "${MODDIR:-}" = "$0" ]; then
    MODDIR=$(cd "$(dirname "$0")" 2>/dev/null && pwd) || MODDIR=.
fi

BASE=${KL_BASE:-/data/local/DshaKeepalive}
PROC_ROOT=${KL_PROC_ROOT:-/proc}
CGROUP_ROOT=${KL_CGROUP_ROOT:-/sys/fs/cgroup}
LOG_DIR=$BASE/Logs
KEEP_LOG=$LOG_DIR/keepalive.log
APP_LOG=$LOG_DIR/app.log
PIDFILE=$BASE/keepalived.pid
WATCHDOG_PIDFILE=$BASE/watchdog.pid
APPLOG_PIDFILE=$BASE/applog.pid
LOCK_DIR=$BASE/.wd.lock
PAUSED_FILE=$BASE/.paused
APP_UID_FILE=$BASE/.app_uid
CGROUP_PREFIX_FILE=$BASE/.cgroup_prefix
ORIG_STANDBY_FILE=$BASE/.orig_standby_bucket
ORIG_POWER_FILE=$BASE/.orig_global_power
DOZE_MARKER=$BASE/.doze_disabled
BUCKET_MAP_FILE=$BASE/.bucket_map
LOG_MAX=${KL_LOG_MAX:-524288}
APP_LOG_TAGS="lmkd ActivityManager ActivityTaskManager PowerKeeper ActivityManagerService lowmemorykiller am_kill am_proc_died am_anr am_force_stop"
APP_OPS="RUN_IN_BACKGROUND RUN_ANY_IN_BACKGROUND START_FOREGROUND WAKE_LOCK"

# 进程内去重日志键（空格分隔）；sleep_interruptible 的子进程 pid
_KL_LOGGED=""
SLEEP_PID=""

# ---- 通用小工具 ----
_kl_trim() {
    printf '%s' "$1" | sed 's/^[[:space:]]*//; s/[[:space:]]*$//'
}

ensure_base() {
    umask 077 2>/dev/null
    [ -d "$BASE" ] || mkdir -p "$BASE" 2>/dev/null
    [ -d "$LOG_DIR" ] || mkdir -p "$LOG_DIR" 2>/dev/null
    chmod 700 "$BASE" "$LOG_DIR" 2>/dev/null || true
    return 0
}

log_line() {
    local _tag
    _tag=$1
    shift
    [ -d "$LOG_DIR" ] || mkdir -p "$LOG_DIR" 2>/dev/null
    printf '[%s] [%s] %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$_tag" "$*" >>"$KEEP_LOG" 2>/dev/null || true
    return 0
}

# 同一进程内相同 key 只记一次（用于反复失败/无法读取原值时避免刷屏）
_kl_log_once() {
    local _k
    _k=$1
    shift
    case " $_KL_LOGGED " in
        *" $_k "*) return 0;;
    esac
    _KL_LOGGED="$_KL_LOGGED $_k"
    log_line keepalived "$*"
    return 0
}

rotate_log() {
    local _f _sz
    _f=${1:-$KEEP_LOG}
    [ -f "$_f" ] || return 0
    _sz=$(wc -c <"$_f" 2>/dev/null | tr -d ' ')
    case "$_sz" in ''|*[!0-9]*) return 0;; esac
    if [ "$_sz" -gt "$LOG_MAX" ]; then
        mv -f "$_f" "$_f.old" 2>/dev/null || true
    fi
    return 0
}

atomic_write() {
    local _f _c _t
    _f=$1
    _c=$2
    _t="$_f.tmp.$$"
    if printf '%s\n' "$_c" >"$_t" 2>/dev/null && mv -f "$_t" "$_f" 2>/dev/null; then
        return 0
    fi
    rm -f "$_t" 2>/dev/null
    return 1
}

# 只替换 module.prop 的 description= 行，保留其它行
set_module_description() {
    local _file _text _tmp _line
    _file=$1
    _text=$2
    [ -f "$_file" ] || return 1
    _text=$(printf '%s' "$_text" | tr '\n' ' ')
    _tmp="$_file.tmp.$$"
    : >"$_tmp" 2>/dev/null || return 1
    while IFS= read -r _line || [ -n "$_line" ]; do
        case "$_line" in
            description=*) continue;;
        esac
        printf '%s\n' "$_line" >>"$_tmp" 2>/dev/null || { rm -f "$_tmp"; return 1; }
    done <"$_file"
    printf 'description=%s\n' "$_text" >>"$_tmp" 2>/dev/null || { rm -f "$_tmp"; return 1; }
    mv -f "$_tmp" "$_file" 2>/dev/null || { rm -f "$_tmp"; return 1; }
    return 0
}

# ---- 配置：安全解析（不 source），失败整体不提交 ----
config_defaults() {
    ENABLED=1
    PKG=dsh.android.client
    INTERVAL=20
    OOM_ADJ=-1000
    DISABLE_PHANTOM_LIMIT=1
    UNFREEZE_CGROUP=1
    MIGRATE_UID_CGROUP=1
    OPT_DISABLE_DOZE=0
    OPT_GLOBAL_POWER=0
    OPT_LOGCAT=1
    return 0
}

_kl_valid_switch() {
    case "$1" in 0|1) return 0;; esac
    return 1
}

_kl_valid_uint() {
    case "$1" in ''|*[!0-9]*) return 1;; esac
    case "$1" in 0?*) return 1;; esac
    [ "${#1}" -le 9 ] || return 1
    [ "$1" -ge "$2" ] && [ "$1" -le "$3" ]
}

_kl_valid_int() {
    local _v _d
    _v=$1
    case "$_v" in ''|-) return 1;; esac
    case "$_v" in
        -*) _d=${_v#-};;
        *) _d=$_v;;
    esac
    case "$_d" in ''|*[!0-9]*) return 1;; esac
    case "$_d" in 0?*) return 1;; esac
    [ "${#_d}" -le 9 ] || return 1
    [ "$_v" -ge "$2" ] && [ "$_v" -le "$3" ]
}

_kl_valid_pkg() {
    local _rest _seg _n
    case "$1" in ''|*[!A-Za-z0-9._]*) return 1;; esac
    case "$1" in .*|*.|*..*) return 1;; esac
    [ "${#1}" -le 255 ] || return 1
    _rest=$1
    _n=0
    while :; do
        _seg=${_rest%%.*}
        case "$_seg" in ''|[!A-Za-z]*) return 1;; esac
        case "$_seg" in *[!A-Za-z0-9_]*) return 1;; esac
        _n=$((_n + 1))
        case "$_rest" in
            *.*) _rest=${_rest#*.};;
            *) break;;
        esac
    done
    [ "$_n" -ge 2 ]
}

# config_load FILE：成功 0 并提交；失败 1 且不改变当前全局配置
config_load() {
    local _file _line _lineno _key _val _err _sw
    local _old_enabled _old_pkg _old_interval _old_oom _old_phantom _old_unfreeze _old_migrate _old_doze _old_power _old_logcat
    _file=$1
    if [ -z "$_file" ] || [ ! -r "$_file" ]; then
        printf 'config_load: cannot read %s\n' "${_file:-<empty>}" >&2
        return 1
    fi
    _old_enabled=$ENABLED
    _old_pkg=$PKG
    _old_interval=$INTERVAL
    _old_oom=$OOM_ADJ
    _old_phantom=$DISABLE_PHANTOM_LIMIT
    _old_unfreeze=$UNFREEZE_CGROUP
    _old_migrate=$MIGRATE_UID_CGROUP
    _old_doze=$OPT_DISABLE_DOZE
    _old_power=$OPT_GLOBAL_POWER
    _old_logcat=$OPT_LOGCAT
    config_defaults
    _err=0
    _lineno=0
    while IFS= read -r _line || [ -n "$_line" ]; do
        _lineno=$((_lineno + 1))
        _line=$(printf '%s' "$_line" | tr -d '\r')
        _line=$(_kl_trim "$_line")
        case "$_line" in
            ''|'#'*) continue;;
        esac
        case "$_line" in
            *=*) ;;
            *)
                printf 'config_load: line %s malformed: %s\n' "$_lineno" "$_line" >&2
                _err=1
                continue
                ;;
        esac
        _key=${_line%%=*}
        _val=${_line#*=}
        _key=$(_kl_trim "$_key")
        case "$_key" in
            ''|*[!A-Za-z0-9_]*)
                printf 'config_load: line %s bad key: %s\n' "$_lineno" "$_key" >&2
                _err=1
                continue
                ;;
        esac
        _val=$(printf '%s' "$_val" | sed 's/#.*$//')
        _val=$(_kl_trim "$_val")
        case "$_val" in
            \"*\")
                _val=${_val#\"}
                _val=${_val%\"}
                ;;
            \'*\')
                _val=${_val#\'}
                _val=${_val%\'}
                ;;
        esac
        case "$_key" in
            ENABLED) ENABLED=$_val;;
            PKG) PKG=$_val;;
            INTERVAL) INTERVAL=$_val;;
            OOM_ADJ) OOM_ADJ=$_val;;
            DISABLE_PHANTOM_LIMIT) DISABLE_PHANTOM_LIMIT=$_val;;
            UNFREEZE_CGROUP) UNFREEZE_CGROUP=$_val;;
            MIGRATE_UID_CGROUP) MIGRATE_UID_CGROUP=$_val;;
            OPT_DISABLE_DOZE) OPT_DISABLE_DOZE=$_val;;
            OPT_GLOBAL_POWER) OPT_GLOBAL_POWER=$_val;;
            OPT_LOGCAT) OPT_LOGCAT=$_val;;
            *) continue;;
        esac
    done <"$_file"
    if ! _kl_valid_switch "$ENABLED"; then printf 'config_load: invalid ENABLED=%s (0/1)\n' "$ENABLED" >&2; _err=1; fi
    if ! _kl_valid_pkg "$PKG"; then printf 'config_load: invalid PKG=%s\n' "$PKG" >&2; _err=1; fi
    if ! _kl_valid_uint "$INTERVAL" 5 3600; then printf 'config_load: invalid INTERVAL=%s (5..3600)\n' "$INTERVAL" >&2; _err=1; fi
    if ! _kl_valid_int "$OOM_ADJ" -1000 1000; then printf 'config_load: invalid OOM_ADJ=%s (-1000..1000)\n' "$OOM_ADJ" >&2; _err=1; fi
    for _key in DISABLE_PHANTOM_LIMIT UNFREEZE_CGROUP MIGRATE_UID_CGROUP OPT_DISABLE_DOZE OPT_GLOBAL_POWER OPT_LOGCAT; do
        case "$_key" in
            DISABLE_PHANTOM_LIMIT) _sw=$DISABLE_PHANTOM_LIMIT;;
            UNFREEZE_CGROUP) _sw=$UNFREEZE_CGROUP;;
            MIGRATE_UID_CGROUP) _sw=$MIGRATE_UID_CGROUP;;
            OPT_DISABLE_DOZE) _sw=$OPT_DISABLE_DOZE;;
            OPT_GLOBAL_POWER) _sw=$OPT_GLOBAL_POWER;;
            OPT_LOGCAT) _sw=$OPT_LOGCAT;;
        esac
        if ! _kl_valid_switch "$_sw"; then printf 'config_load: invalid %s=%s (0/1)\n' "$_key" "$_sw" >&2; _err=1; fi
    done
    if [ "$_err" != "0" ]; then
        ENABLED=$_old_enabled
        PKG=$_old_pkg
        INTERVAL=$_old_interval
        OOM_ADJ=$_old_oom
        DISABLE_PHANTOM_LIMIT=$_old_phantom
        UNFREEZE_CGROUP=$_old_unfreeze
        MIGRATE_UID_CGROUP=$_old_migrate
        OPT_DISABLE_DOZE=$_old_doze
        OPT_GLOBAL_POWER=$_old_power
        OPT_LOGCAT=$_old_logcat
        return 1
    fi
    return 0
}

# ---- 进程发现（遍历 PROC_ROOT，不用 pidof） ----
# 注意：PROC_ROOT != /proc 时（测试）以目录存在判定存活，不依赖真实 pid
pid_alive() {
    local _p _stf _state
    _p=$1
    case "$_p" in ''|*[!0-9]*) return 1;; esac
    if [ "$PROC_ROOT" != "/proc" ]; then
        [ -d "$PROC_ROOT/$_p" ] || return 1
    else
        kill -0 "$_p" 2>/dev/null || return 1
    fi
    _stf="$PROC_ROOT/$_p/stat"
    if [ -r "$_stf" ]; then
        _state=$(sed 's/^.*) //' "$_stf" 2>/dev/null | cut -d' ' -f1)
        [ "$_state" = "Z" ] && return 1
    fi
    return 0
}

argv0() {
    local _p
    _p=$1
    case "$_p" in ''|*[!0-9]*) return 1;; esac
    [ -r "$PROC_ROOT/$_p/cmdline" ] || return 1
    tr '\000' '\n' <"$PROC_ROOT/$_p/cmdline" 2>/dev/null | head -n1
}

# 单次遍历 PROC_ROOT，输出 "M <pid>"（主进程）或 "A <pid>"（附属进程）行。
# 真机 /proc 中进程数很多，先用 shell 内建 read 读 comm 预筛（不 fork），
# 只对候选进程做 tr 完整 cmdline 解析，避免每 tick 几十秒的扫描开销。
# 不能单看 comm 判断主进程（实测 Android 上 DSHA 主进程 comm=".android.client"），
# 所以 comm 只做「粗筛」，最终仍以 argv0 / 完整 cmdline 为准。
_kl_scan_pids() {
    local _d _p _a _cmd _c _cand _nl
    _nl='
'
    for _d in "$PROC_ROOT"/[0-9]*; do
        [ -d "$_d" ] || continue
        _p=${_d##*/}
        [ "$_p" = "$$" ] && continue
        [ -r "$_d/cmdline" ] || continue
        _c=""
        if [ -r "$_d/comm" ]; then
            IFS= read -r _c <"$_d/comm" 2>/dev/null || true
        fi
        if [ -n "$_c" ]; then
            _cand=0
            case "$_c" in
                sh|sh.*|bash|dash|mksh|ash|ksh|busybox|proot|proot.*|*proot*|*proroo*|logcat|logcat.*)
                    _cand=1;;
            esac
            case "$PKG" in
                "$_c"*) _cand=1;;
            esac
            if [ "$_cand" != "1" ]; then
                case "$_c" in
                    *"${PKG#*.}"*) _cand=1;;
                esac
            fi
            [ "$_cand" = "1" ] || continue
        fi
        _cmd=$(tr '\000' '\n' <"$_d/cmdline" 2>/dev/null)
        [ -n "$_cmd" ] || continue
        _a=${_cmd%%"$_nl"*}
        [ -n "$_a" ] || continue
        if [ "$_a" = "$PKG" ]; then
            printf 'M %s\n' "$_p"
            continue
        fi
        case "$_a" in
            "$PKG":*)
                printf 'A %s\n' "$_p"
                continue
                ;;
        esac
        case "$_cmd" in
            *libproot.so*) printf 'A %s\n' "$_p";;
        esac
    done
}

# 主进程：argv0 精确等于 PKG（避免 :shizuku 子进程误判）
main_pid() {
    local _out
    _out=$(_kl_scan_pids | sed -n 's/^M //p' | head -n1)
    [ -n "$_out" ] || return 1
    printf '%s\n' "$_out"
}

_kl_sort_pids() {
    local _p _acc
    _acc=""
    for _p in $1; do
        case "$_p" in ''|*[!0-9]*) continue;; esac
        _acc="$_acc
$_p"
    done
    printf '%s' "$_acc" | grep -v '^$' | sort -n -u | tr '\n' ' ' | sed 's/ $//'
}

# 附属进程：argv0 形如 $PKG:xxx（:shizuku 等），或 cmdline 含 libproot.so（proot 容器）
aux_pids() {
    local _out
    _out=$(_kl_scan_pids | sed -n 's/^A //p')
    _kl_sort_pids "$_out"
}

find_pids() {
    local _out
    _out=$(_kl_scan_pids | sed -n 's/^[MA] //p')
    _kl_sort_pids "$_out"
}

app_uid() {
    local _p _u
    _p=$1
    if [ -z "$_p" ]; then
        _p=$(main_pid) || return 1
    fi
    [ -r "$PROC_ROOT/$_p/status" ] || return 1
    _u=$(sed -n 's/^Uid:[[:space:]]*\([0-9][0-9]*\).*/\1/p' "$PROC_ROOT/$_p/status" 2>/dev/null | head -n1)
    [ -n "$_u" ] || return 1
    printf '%s\n' "$_u"
}

# ---- OOM 锁 / cgroup ----
protect_pids() {
    local _list _p _f _cur
    _list=$1
    if [ -z "$_list" ]; then
        _list=$(find_pids)
    fi
    for _p in $_list; do
        [ -d "$PROC_ROOT/$_p" ] || continue
        _f="$PROC_ROOT/$_p/oom_score_adj"
        [ -e "$_f" ] || continue
        _cur=$(cat "$_f" 2>/dev/null)
        if [ "$_cur" != "$OOM_ADJ" ]; then
            printf '%s\n' "$OOM_ADJ" >"$_f" 2>/dev/null || true
        fi
    done
    return 0
}

# 读进程 cgroup v2 路径（0:: 行），输出如 /apps/uid_10123/pid_456；无 v2 行返回 1
cgroup_path_of() {
    local _p _cg
    _p=$1
    [ -r "$PROC_ROOT/$_p/cgroup" ] || return 1
    _cg=$(sed -n 's/^0:://p' "$PROC_ROOT/$_p/cgroup" 2>/dev/null | head -n1)
    case "$_cg" in
        /*) printf '%s\n' "$_cg"; return 0;;
    esac
    return 1
}

# 输出路径中 /uid_<uid> 之前的部分（可为空字符串）；不含该组件返回 1
_kl_uid_prefix() {
    local _cg _uid
    _cg=$1
    _uid=$2
    case "$_cg" in
        */uid_"$_uid"|*/uid_"$_uid"/*)
            printf '%s\n' "${_cg%%/uid_"$_uid"*}"
            return 0;;
    esac
    return 1
}

# 解冻：按进程实际 cgroup 路径写 pid 级与父级的 cgroup.freeze=0
unfreeze_processes() {
    local _list _p _path _dir _f _cur
    [ "$UNFREEZE_CGROUP" = "1" ] || return 0
    _list=$1
    if [ -z "$_list" ]; then
        _list=$(find_pids)
    fi
    for _p in $_list; do
        _path=$(cgroup_path_of "$_p" 2>/dev/null) || continue
        for _dir in "$_path" "${_path%/*}"; do
            case "$_dir" in ''|/) continue;; esac
            _f="$CGROUP_ROOT$_dir/cgroup.freeze"
            [ -e "$_f" ] || continue
            _cur=$(cat "$_f" 2>/dev/null)
            if [ "$_cur" != "0" ]; then
                printf '0\n' >"$_f" 2>/dev/null || true
            fi
        done
    done
    return 0
}

# 单一写入点：把 PID 写入目标 cgroup 目录的 cgroup.procs（cgroupfs 语义：一次写一个 PID）。
# 测试可在 source 后重定义本函数，配合覆盖 cgroup_path_of 模拟 cgroupfs 的迁移/回读取代。
_kl_cgroup_write() {
    printf '%s' "$2" >"$1/cgroup.procs"
}

# 极硬模式：把 DSHA 进程迁到 uid_0 兄弟 cgroup（/apps/uid_0；没有 uid 组件则根 cgroup）
# 写后回读 /proc/<pid>/cgroup 校验；失败记一次日志并退回普通保护（OOM 锁仍生效）
migrate_pids() {
    local _uid _mp _list _fail _p _cg _pref _has _mode _target _dest _after _expect _pfx
    [ "$MIGRATE_UID_CGROUP" = "1" ] || return 0
    _uid=""
    _mp=$(main_pid) || _mp=""
    if [ -n "$_mp" ]; then
        _uid=$(app_uid "$_mp" 2>/dev/null) || _uid=""
    fi
    if [ -z "$_uid" ]; then
        _uid=$(cat "$APP_UID_FILE" 2>/dev/null | tr -d '\r\n')
    fi
    case "$_uid" in ''|*[!0-9]*) return 0;; esac
    _list=$(find_pids)
    [ -n "$_list" ] || return 0
    _fail=0
    for _p in $_list; do
        pid_alive "$_p" || continue
        if ! _cg=$(cgroup_path_of "$_p" 2>/dev/null); then
            _kl_log_once "migrate_nov2_$CGROUP_ROOT" "no cgroup v2 entry for pid $_p, plain protection only"
            continue
        fi
        case "$_cg" in
            *"/uid_0"|*"/uid_0/"*) continue;;
        esac
        _pref=""
        _has=0
        if _pref=$(_kl_uid_prefix "$_cg" "$_uid" 2>/dev/null); then
            _has=1
        else
            _pref=""
        fi
        if [ "$_has" = "1" ]; then
            _mode=uid0
            _target="$_pref/uid_0"
            _dest="$CGROUP_ROOT$_target"
            if ! mkdir -p "$_dest" 2>/dev/null || [ ! -e "$_dest/cgroup.procs" ]; then
                _kl_log_once "migrate_mkdir_$CGROUP_ROOT" "cgroup $_target unavailable under $CGROUP_ROOT, falling back to root cgroup"
                _mode=root
            fi
        else
            _mode=root
        fi
        if [ "$_mode" = "uid0" ]; then
            _dest="$CGROUP_ROOT$_target"
        else
            _dest="$CGROUP_ROOT"
            _target="/"
        fi
        if [ ! -w "$_dest/cgroup.procs" ]; then
            _kl_log_once "migrate_nowrite_$CGROUP_ROOT" "cgroup $_dest/cgroup.procs not writable, plain protection only"
            _fail=1
            continue
        fi
        if ! _kl_cgroup_write "$_dest" "$_p" 2>/dev/null; then
            _kl_log_once "migrate_write_$CGROUP_ROOT" "migrate pid $_p failed: cannot write $_dest/cgroup.procs"
            _fail=1
            continue
        fi
        _after=$(cgroup_path_of "$_p" 2>/dev/null) || _after=""
        if [ "$_mode" = "uid0" ]; then
            _expect="$_target"
        else
            _expect="/"
        fi
        if [ "$_after" != "$_expect" ]; then
            _kl_log_once "migrate_verify_$CGROUP_ROOT" "migrate pid $_p verify failed: expected $_expect got ${_after:-?}"
            _fail=1
            continue
        fi
        atomic_write "$APP_UID_FILE" "$_uid" || true
        if [ "$_has" = "1" ]; then
            _pfx=$_pref
            atomic_write "$CGROUP_PREFIX_FILE" "$_pfx" || true
        fi
        log_line keepalived "migrated pid $_p -> $_target"
    done
    return $_fail
}

# 迁回：只处理当前位于 uid_0 或根 cgroup 的 DSHA 进程；已在 uid_<app_uid> 子树中的不动
release_app() {
    local _uid _mp _list _fail _p _cg _before _saved _target _dest _after
    _uid=""
    _mp=$(main_pid) || _mp=""
    if [ -n "$_mp" ]; then
        _uid=$(app_uid "$_mp" 2>/dev/null) || _uid=""
    fi
    if [ -z "$_uid" ]; then
        _uid=$(cat "$APP_UID_FILE" 2>/dev/null | tr -d '\r\n')
    fi
    case "$_uid" in ''|*[!0-9]*) return 0;; esac
    _list=$(find_pids)
    _fail=0
    for _p in $_list; do
        pid_alive "$_p" || continue
        _cg=$(cgroup_path_of "$_p" 2>/dev/null) || continue
        case "$_cg" in
            *"/uid_$_uid"|*"/uid_$_uid/"*) continue;;
            *"/uid_0"|*"/uid_0/"*|"/") ;;
            *) continue;;
        esac
        _before=""
        case "$_cg" in
            */uid_0|*/uid_0/*) _before=${_cg%%/uid_0*};;
        esac
        if [ -z "$_before" ]; then
            _saved=$(cat "$CGROUP_PREFIX_FILE" 2>/dev/null | tr -d '\r\n')
            if [ -n "$_saved" ]; then
                _before=$_saved
            elif [ -d "$CGROUP_ROOT/apps" ] && [ ! -d "$CGROUP_ROOT/uid_$_uid" ]; then
                _before=/apps
            fi
        fi
        _target="$_before/uid_$_uid"
        _dest="$CGROUP_ROOT$_target"
        mkdir -p "$_dest" 2>/dev/null || true
        if [ ! -w "$_dest/cgroup.procs" ]; then
            _kl_log_once "release_nowrite_$CGROUP_ROOT" "release pid $_p failed: $_dest/cgroup.procs not writable"
            _fail=1
            continue
        fi
        if ! _kl_cgroup_write "$_dest" "$_p" 2>/dev/null; then
            _kl_log_once "release_write_$CGROUP_ROOT" "release pid $_p failed: cannot write $_dest/cgroup.procs"
            _fail=1
            continue
        fi
        _after=$(cgroup_path_of "$_p" 2>/dev/null) || _after=""
        case "$_after" in
            *"/uid_$_uid"|*"/uid_$_uid/"*) ;;
            *)
                _kl_log_once "release_verify_$CGROUP_ROOT" "release pid $_p verify failed: got ${_after:-?}"
                _fail=1
                continue
                ;;
        esac
        log_line keepalived "released pid $_p -> $_target"
    done
    if [ "$_fail" = "0" ]; then
        rm -f "$APP_UID_FILE" "$CGROUP_PREFIX_FILE" 2>/dev/null
    fi
    [ "$_fail" = "0" ]
}

# ---- appops / standby bucket / 自适应省电 / Doze / phantom ----
# 输出生效模式（allow/ignore/deny/default/foreground/unknown）；区分显式行与 "Default mode:"
appop_mode() {
    local _op _out _line _m
    _op=$1
    _out=$(cmd appops get "$PKG" "$_op" 2>/dev/null) || return 1
    [ -n "$_out" ] || { printf 'unknown\n'; return 0; }
    _line=$(printf '%s\n' "$_out" | grep -E "(^|: )$_op: " | head -n1)
    if [ -n "$_line" ]; then
        _m=${_line#*"$_op: "}
        _m=${_m%%;*}
        _m=${_m%% *}
        printf '%s\n' "$_m"
        return 0
    fi
    _line=$(printf '%s\n' "$_out" | grep -E '^Default mode: ' | head -n1)
    if [ -n "$_line" ]; then
        _m=${_line#Default mode: }
        _m=${_m%% *}
        printf '%s\n' "$_m"
        return 0
    fi
    printf 'unknown\n'
    return 0
}

# 输出数字 bucket（5/10/20/30/40/45/50），解析失败返回 1
standby_bucket() {
    local _out _b
    _out=$(am get-standby-bucket "$PKG" 2>/dev/null | head -n1 | tr -d '\r')
    _b=$(printf '%s\n' "$_out" | sed -n 's/^[^0-9]*\([0-9][0-9]*\).*/\1/p' | head -n1)
    [ -n "$_b" ] || return 1
    printf '%s\n' "$_b"
}

_kl_bucket_name() {
    case "$1" in
        5) printf 'exempted\n';;
        10) printf 'active\n';;
        20) printf 'working_set\n';;
        30) printf 'frequent\n';;
        40) printf 'rare\n';;
        45) printf 'restricted\n';;
        50) printf 'never\n';;
        *) printf '\n';;
    esac
}

# 记录原始 bucket 名称到 BUCKET_MAP_FILE（数字 -> 名称），供 restore_standby 使用
_kl_bucket_record() {
    local _num _name
    _num=$1
    _name=$(_kl_bucket_name "$_num")
    [ -n "$_name" ] || return 1
    atomic_write "$ORIG_STANDBY_FILE" "$_name"
}

# bucket 5/10（exempted/active）视为达标，不动；其余记录原值后升到 active
ensure_standby() {
    local _b _name
    _b=$(standby_bucket 2>/dev/null) || return 0
    case "$_b" in
        5|10) return 0;;
    esac
    _name=$(_kl_bucket_name "$_b")
    if [ -z "$_name" ]; then
        _kl_log_once "standby_unknown_$_b" "standby bucket $_b unknown, skip"
        return 0
    fi
    if [ ! -f "$ORIG_STANDBY_FILE" ]; then
        _kl_bucket_record "$_b" || true
    fi
    am set-standby-bucket "$PKG" active >/dev/null 2>&1 || true
    log_line keepalived "standby bucket $_b ($_name) -> active"
    return 0
}

restore_standby() {
    local _name
    [ -f "$ORIG_STANDBY_FILE" ] || return 0
    _name=$(cat "$ORIG_STANDBY_FILE" 2>/dev/null | tr -d '\r\n')
    case "$_name" in
        active|working_set|frequent|rare|restricted)
            am set-standby-bucket "$PKG" "$_name" >/dev/null 2>&1 || true
            log_line keepalived "standby bucket restored to $_name"
            ;;
        never)
            log_line keepalived "standby bucket original was never; not restorable, skip"
            ;;
        *)
            log_line keepalived "standby bucket original '${_name}' unknown, skip"
            ;;
    esac
    rm -f "$ORIG_STANDBY_FILE" 2>/dev/null
    return 0
}

# 从 dumpsys power 的 Battery saver state machine 块读取 adaptive=true|false；读不到输出空
read_global_power() {
    local _out
    # 不用 sed 的 \| 分支写法：Android toybox sed 不支持，改用两条替换
    _out=$(dumpsys power 2>/dev/null | sed -n 's/^[[:space:]]*adaptive=true.*/true/p; s/^[[:space:]]*adaptive=false.*/false/p' | head -n1)
    [ -n "$_out" ] && printf '%s\n' "$_out"
    return 0
}

global_power_disable() {
    local _orig
    if [ ! -f "$ORIG_POWER_FILE" ]; then
        _orig=$(read_global_power)
        case "$_orig" in
            true|false)
                atomic_write "$ORIG_POWER_FILE" "$_orig" || true
                ;;
            *)
                _kl_log_once "gp_unknown" "adaptive power saver: cannot read original value, skip global disable"
                return 0
                ;;
        esac
    fi
    if ! cmd power set-adaptive-power-saver-enabled false >/dev/null 2>&1; then
        _kl_log_once "gp_setfail" "cmd power set-adaptive-power-saver-enabled false failed"
        return 0
    fi
    _kl_log_once "gp_disabled" "global adaptive power saver disabled (original $(cat "$ORIG_POWER_FILE" 2>/dev/null | tr -d '\r\n'))"
    return 0
}

global_power_restore() {
    local _v
    [ -f "$ORIG_POWER_FILE" ] || return 0
    _v=$(cat "$ORIG_POWER_FILE" 2>/dev/null | tr -d '\r\n')
    case "$_v" in
        true|false)
            cmd power set-adaptive-power-saver-enabled "$_v" >/dev/null 2>&1 || true
            log_line keepalived "global adaptive power saver restored to $_v"
            ;;
        *)
            log_line keepalived "adaptive power original '${_v}' invalid, skip restore"
            ;;
    esac
    rm -f "$ORIG_POWER_FILE" 2>/dev/null
    return 0
}

doze_disable() {
    local _new
    _new=0
    if [ ! -f "$DOZE_MARKER" ]; then
        _new=1
        : >"$DOZE_MARKER" 2>/dev/null || true
    fi
    dumpsys deviceidle disable >/dev/null 2>&1 || true
    if [ "$_new" = "1" ]; then
        log_line keepalived "doze disabled (OPT_DISABLE_DOZE=1)"
    fi
    return 0
}

doze_restore() {
    [ -f "$DOZE_MARKER" ] || return 0
    dumpsys deviceidle enable >/dev/null 2>&1 || true
    rm -f "$DOZE_MARKER" 2>/dev/null
    log_line keepalived "doze re-enabled"
    return 0
}

# phantom：用 device_config get + settings get 检查（不跑 dumpsys activity）
phantom_ensure() {
    local _p _m _p2 _m2
    [ "$DISABLE_PHANTOM_LIMIT" = "1" ] || return 0
    _p=$(device_config get activity_manager max_phantom_processes 2>/dev/null | tr -d '\r\n')
    _m=$(settings get global settings_enable_monitor_phantom_procs 2>/dev/null | tr -d '\r\n')
    if [ "$_p" = "2147483647" ] && [ "$_m" = "false" ]; then
        return 0
    fi
    device_config put activity_manager max_phantom_processes 2147483647 >/dev/null 2>&1 || true
    settings put global settings_enable_monitor_phantom_procs false >/dev/null 2>&1 || true
    _p2=$(device_config get activity_manager max_phantom_processes 2>/dev/null | tr -d '\r\n')
    _m2=$(settings get global settings_enable_monitor_phantom_procs 2>/dev/null | tr -d '\r\n')
    if [ "$_p2" = "2147483647" ] && [ "$_m2" = "false" ]; then
        log_line keepalived "phantom limit cleared (max_phantom_processes was ${_p:-null}, monitor was ${_m:-null})"
    else
        _kl_log_once "phantom_fail" "phantom override failed (max=$_p2 monitor=$_m2)"
    fi
    return 0
}

phantom_restore() {
    device_config delete activity_manager max_phantom_processes >/dev/null 2>&1 || true
    settings delete global settings_enable_monitor_phantom_procs >/dev/null 2>&1 || true
    log_line keepalived "phantom overrides removed"
    return 0
}

# 全量刷新系统策略（appops 4 项 + Doze 白名单 + standby 条件升级 + 自适应省电/Doze 全局开关）
apply_policy() {
    local _op
    for _op in $APP_OPS; do
        cmd appops set "$PKG" "$_op" allow >/dev/null 2>&1 || true
    done
    dumpsys deviceidle whitelist "+$PKG" >/dev/null 2>&1 || true
    ensure_standby
    if [ "$OPT_GLOBAL_POWER" = "1" ]; then
        global_power_disable
    else
        global_power_restore
    fi
    if [ "$OPT_DISABLE_DOZE" = "1" ]; then
        doze_disable
    else
        doze_restore
    fi
    log_line keepalived "policy applied"
    return 0
}

# 漂移检查：appops 被改回则补设，standby 变差则升级；记日志
check_policy_drift() {
    local _op _mode _b
    for _op in $APP_OPS; do
        _mode=$(appop_mode "$_op" 2>/dev/null) || continue
        case "$_mode" in
            allow|unknown|'') ;;
            *)
                cmd appops set "$PKG" "$_op" allow >/dev/null 2>&1 || true
                log_line keepalived "appop $_op was $_mode -> allow"
                ;;
        esac
    done
    _b=$(standby_bucket 2>/dev/null) || _b=""
    case "$_b" in
        5|10|'') ;;
        *) ensure_standby ;;
    esac
    return 0
}

# 暂停/停用/停止：还原我们动过的可控状态（standby / 全局自适应省电 / Doze）
restore_control() {
    restore_standby
    global_power_restore
    doze_restore
    return 0
}

# 卸载：在 restore_control 基础上还原 phantom 与 appops/Doze 白名单
restore_all() {
    local _op
    restore_control
    phantom_restore
    for _op in $APP_OPS; do
        cmd appops set "$PKG" "$_op" default >/dev/null 2>&1 || true
    done
    dumpsys deviceidle whitelist "-$PKG" >/dev/null 2>&1 || true
    return 0
}

# ---- logcat 采集（单进程 -f 写入，自带轮转；无管道） ----
# 识别采集进程：argv0 含 logcat，或解释器脚本参数 basename 为 logcat（测试 mock），
# 且 cmdline 中恰好有等于 APP_LOG 的参数
_kl_pid_is_applog() {
    local _p _a _args
    _p=$1
    case "$_p" in ''|*[!0-9]*) return 1;; esac
    [ -r "$PROC_ROOT/$_p/cmdline" ] || return 1
    _args=$(tr '\000' '\n' <"$PROC_ROOT/$_p/cmdline" 2>/dev/null)
    [ -n "$_args" ] || return 1
    printf '%s\n' "$_args" | grep -Fqx -e "$APP_LOG" || return 1
    _a=$(argv0 "$_p" 2>/dev/null)
    case "$_a" in
        *logcat*) return 0;;
    esac
    printf '%s\n' "$_args" | grep -qE '(^|/)logcat$'
}

list_applog_pids() {
    local _d _p _out
    _out=""
    for _d in "$PROC_ROOT"/[0-9]*; do
        [ -d "$_d" ] || continue
        _p=${_d##*/}
        [ "$_p" = "$$" ] && continue
        [ -r "$_d/cmdline" ] || continue
        # 预筛：真实 logcat 的 comm 是 logcat；测试 mock 通过 sh 运行脚本
        _c=""
        if [ -r "$_d/comm" ]; then
            IFS= read -r _c <"$_d/comm" 2>/dev/null || true
        fi
        if [ -n "$_c" ]; then
            case "$_c" in
                logcat|logcat.*|sh|sh.*|bash|bash.*|dash|mksh|ash|ksh|busybox) ;;
                *) continue;;
            esac
        fi
        if _kl_pid_is_applog "$_p"; then
            _out="$_out $_p"
        fi
    done
    _kl_sort_pids "$_out"
}

applog_running() {
    [ -n "$(list_applog_pids)" ]
}

start_applog() {
    local _pids _fp _pid
    [ "$OPT_LOGCAT" = "1" ] || return 0
    _pids=$(list_applog_pids)
    if [ -n "$_pids" ]; then
        _fp=${_pids%% *}
        atomic_write "$APPLOG_PIDFILE" "$_fp" || true
        return 0
    fi
    rm -f "$APPLOG_PIDFILE" 2>/dev/null
    mkdir -p "$LOG_DIR" 2>/dev/null || true
    logcat -b main,system,events -v time -f "$APP_LOG" -r 512 -n 1 -s $APP_LOG_TAGS >/dev/null 2>&1 &
    _pid=$!
    atomic_write "$APPLOG_PIDFILE" "$_pid" || true
    log_line keepalived "logcat collector started (pid $_pid -> $APP_LOG)"
    return 0
}

stop_applog() {
    local _pids _pf _p _i _alive
    _pids=$(list_applog_pids)
    _pf=$(cat "$APPLOG_PIDFILE" 2>/dev/null | tr -d '\r\n')
    if [ -n "$_pf" ] && _kl_pid_is_applog "$_pf"; then
        _pids="$_pids $_pf"
    fi
    if [ -z "$_pids" ]; then
        rm -f "$APPLOG_PIDFILE" 2>/dev/null
        return 0
    fi
    for _p in $_pids; do
        kill "$_p" 2>/dev/null || true
    done
    _i=0
    while [ "$_i" -lt 20 ]; do
        _alive=0
        for _p in $_pids; do
            if pid_alive "$_p"; then
                _alive=1
            fi
        done
        [ "$_alive" = "0" ] && break
        sleep 0.1 2>/dev/null || sleep 1
        _i=$((_i + 1))
    done
    for _p in $_pids; do
        if pid_alive "$_p"; then
            kill -9 "$_p" 2>/dev/null || true
        fi
    done
    rm -f "$APPLOG_PIDFILE" 2>/dev/null
    log_line keepalived "logcat collector stopped"
    return 0
}

# 按 OPT_LOGCAT 启动或停止采集（每 tick 调用：复用已在跑的采集进程）
sync_applog() {
    if [ "$OPT_LOGCAT" = "1" ]; then
        start_applog
    else
        stop_applog
    fi
    return 0
}

# ---- 守护生命周期 ----
# PID 的 cmdline 中是否有恰好等于 SCRIPT 的参数（支持绝对路径与相对路径）
pid_is_script() {
    local _p _s
    _p=$1
    _s=$2
    [ -n "$_p" ] && [ -n "$_s" ] || return 1
    pid_alive "$_p" || return 1
    [ -r "$PROC_ROOT/$_p/cmdline" ] || return 1
    tr '\000' '\n' <"$PROC_ROOT/$_p/cmdline" 2>/dev/null | grep -Fqx -e "$_s"
}

list_script_pids() {
    local _s _d _p _out _self _cur _cur_rest
    _s=$1
    _out=""
    # command substitution 的子 shell 会继承脚本 cmdline，且 $\$ 仍是父 shell 的 pid；
    # 用 /proc/self 解析子 shell 自己的 pid 才能可靠跳过自身
    _self=$$
    _cur=""
    if [ -r /proc/self/stat ]; then
        read -r _cur _cur_rest < /proc/self/stat 2>/dev/null || _cur=""
    fi
    case "$_cur" in
        ''|*[!0-9]*) ;;
        *) _self=$_cur ;;
    esac
    _bn=${_s##*/}
    for _d in "$PROC_ROOT"/[0-9]*; do
        [ -d "$_d" ] || continue
        _p=${_d##*/}
        [ "$_p" = "$_self" ] && continue
        [ "$_p" = "$$" ] && continue
        [ -r "$_d/cmdline" ] || continue
        # 预筛：脚本进程的 comm 通常是 sh/bash 等解释器名，或脚本 basename 被截断后的名字
        _c=""
        if [ -r "$_d/comm" ]; then
            IFS= read -r _c <"$_d/comm" 2>/dev/null || true
        fi
        if [ -n "$_c" ]; then
            _cand=0
            case "$_c" in
                sh|sh.*|bash|bash.*|dash|mksh|ash|ksh|busybox) _cand=1;;
            esac
            case "$_bn" in
                "$_c"*) _cand=1;;
            esac
            [ "$_cand" = "1" ] || continue
        fi
        if pid_is_script "$_p" "$_s"; then
            _out="$_out $_p"
        fi
    done
    _kl_sort_pids "$_out"
}

# 停止所有运行 SCRIPT 的进程：TERM -> 最多等 5 秒 -> KILL
stop_script() {
    local _s _pids _p _i _any
    _s=$1
    _pids=$(list_script_pids "$_s")
    [ -n "$_pids" ] || return 0
    for _p in $_pids; do
        kill -TERM "$_p" 2>/dev/null || true
    done
    _i=0
    while [ "$_i" -lt 50 ]; do
        _any=0
        for _p in $_pids; do
            if pid_alive "$_p"; then
                _any=1
            fi
        done
        [ "$_any" = "0" ] && break
        sleep 0.1 2>/dev/null || sleep 1
        _i=$((_i + 1))
    done
    for _p in $_pids; do
        if pid_alive "$_p"; then
            kill -9 "$_p" 2>/dev/null || true
        fi
    done
    return 0
}

watchdog_running() {
    local _p
    _p=$(cat "$WATCHDOG_PIDFILE" 2>/dev/null | tr -d '\r\n')
    if pid_is_script "$_p" "$MODDIR/watchdog.sh"; then
        return 0
    fi
    [ -n "$(list_script_pids "$MODDIR/watchdog.sh")" ]
}

worker_running() {
    local _p
    _p=$(cat "$PIDFILE" 2>/dev/null | tr -d '\r\n')
    if pid_is_script "$_p" "$MODDIR/keepalived.sh"; then
        return 0
    fi
    [ -n "$(list_script_pids "$MODDIR/keepalived.sh")" ]
}

# 启动 watchdog（它负责启动/守护 worker）。不重复启动；清理陈旧 pid 文件
start_daemon() {
    local _i
    ensure_base
    if watchdog_running; then
        log_line service "watchdog already running"
        return 0
    fi
    rm -f "$WATCHDOG_PIDFILE" 2>/dev/null
    if [ -f "$PIDFILE" ] && ! worker_running; then
        rm -f "$PIDFILE" 2>/dev/null
    fi
    if command -v setsid >/dev/null 2>&1; then
        setsid sh "$MODDIR/watchdog.sh" >/dev/null 2>&1 &
    else
        sh "$MODDIR/watchdog.sh" >/dev/null 2>&1 &
    fi
    _i=0
    while [ "$_i" -lt 50 ]; do
        if watchdog_running; then
            log_line service "watchdog started (pid $(cat "$WATCHDOG_PIDFILE" 2>/dev/null))"
            return 0
        fi
        sleep 0.1 2>/dev/null || sleep 1
        _i=$((_i + 1))
    done
    log_line service "failed to start watchdog"
    return 1
}

# 停止整个守护：先 watchdog（其 trap 会收尾），再清残留 worker/applog、pid 文件与锁
stop_daemon() {
    stop_script "$MODDIR/watchdog.sh"
    stop_script "$MODDIR/keepalived.sh"
    stop_applog
    rm -f "$WATCHDOG_PIDFILE" "$PIDFILE" "$APPLOG_PIDFILE" 2>/dev/null
    rm -rf "$LOCK_DIR" 2>/dev/null
    log_line service "daemon stopped"
    return 0
}

# 可被信号打断的 sleep：后台 sleep + wait；trap 中先 kill "$SLEEP_PID" 再退出
sleep_interruptible() {
    local _s
    _s=${1:-1}
    sleep "$_s" 2>/dev/null &
    SLEEP_PID=$!
    wait "$SLEEP_PID" 2>/dev/null
    SLEEP_PID=""
    return 0
}

# 载入时先填安全默认值；任何脚本 source 后都有初始配置，随后应调用 config_load
config_defaults
