#!/bin/sh
# tests/lib.sh - shared helpers for dsha_keepalive tests (POSIX sh, dash/mksh)
# Test scripts do:
#   TEST_NAME=test_xxx
#   . "$(dirname "$0")/lib.sh"
#   new_sandbox
#   trap 'cleanup_sandbox' EXIT
# and end with finish().

TEST_DIR=${TEST_DIR:-$(cd "$(dirname "$0")" 2>/dev/null && pwd)}
REPO_DIR=${REPO_DIR:-$(cd "$TEST_DIR/.." 2>/dev/null && pwd)}
TEST_NAME=${TEST_NAME:-test}

_t_pass=0
_t_fail=0
_BG_PIDS=""

pass() { _t_pass=$((_t_pass + 1)); printf 'PASS: %s\n' "$1"; }
fail() { _t_fail=$((_t_fail + 1)); printf 'FAIL: %s\n' "$1"; }

assert_eq() {
    if [ "$2" = "$3" ]; then pass "$1"; else fail "$1 (expected [$2], got [$3])"; fi
}
assert_file_eq() {
    _af_got=$(cat "$2" 2>/dev/null)
    if [ "$_af_got" = "$3" ]; then pass "$1"; else fail "$1 (file $2 expected [$3], got [$_af_got])"; fi
}
assert_contains() {
    case "$3" in
        *"$2"*) pass "$1";;
        *) fail "$1 (expected to contain [$2], got [$3])";;
    esac
}
assert_not_contains() {
    case "$3" in
        *"$2"*) fail "$1 (unexpected [$2] in [$3])";;
        *) pass "$1";;
    esac
}
assert_ok() {
    _ao_desc=$1; shift
    if "$@" >/dev/null 2>&1; then pass "$_ao_desc"; else fail "$_ao_desc (command failed: $*)"; fi
}
assert_fail() {
    _af_desc=$1; shift
    if "$@" >/dev/null 2>&1; then fail "$_af_desc (command unexpectedly succeeded: $*)"; else pass "$_af_desc"; fi
}
assert_grep() {
    if grep -q -- "$2" "$3" 2>/dev/null; then pass "$1"; else fail "$1 (pattern [$2] not found in $3)"; fi
}
assert_no_grep() {
    if grep -q -- "$2" "$3" 2>/dev/null; then fail "$1 (pattern [$2] unexpectedly found in $3)"; else pass "$1"; fi
}
assert_file_exists() {
    if [ -e "$2" ]; then pass "$1"; else fail "$1 (missing $2)"; fi
}
assert_file_missing() {
    if [ ! -e "$2" ]; then pass "$1"; else fail "$1 (unexpected $2)"; fi
}
assert_count_eq() {
    _ac_n=$(grep -c -- "$2" "$3" 2>/dev/null)
    [ -n "$_ac_n" ] || _ac_n=0
    if [ "$_ac_n" = "$4" ]; then pass "$1"; else fail "$1 (pattern [$2] in $3: expected $4, got $_ac_n)"; fi
}
assert_status() { # DESC EXPECTED_RC CMD...
    _as_desc=$1; _as_exp=$2; shift 2
    "$@" >/dev/null 2>&1
    _as_rc=$?
    if [ "$_as_rc" = "$_as_exp" ]; then pass "$_as_desc"; else fail "$_as_desc (expected rc $_as_exp, got $_as_rc: $*)"; fi
}

finish() {
    printf '# %s: PASS=%s FAIL=%s\n' "$TEST_NAME" "$_t_pass" "$_t_fail"
    [ "$_t_fail" -eq 0 ]
}

# ---- sandbox ----
new_sandbox() {
    SANDBOX=$(mktemp -d "${TMPDIR:-/tmp}/dska-${TEST_NAME}.XXXXXX") || { echo "mktemp failed" >&2; exit 1; }
    export SANDBOX
    export KL_BASE="$SANDBOX/base"
    export KL_PROC_ROOT="$SANDBOX/proc"
    export KL_CGROUP_ROOT="$SANDBOX/cgroup"
    export KL_LOG_MAX="${KL_LOG_MAX:-524288}"
    export MOCK_BIN="$SANDBOX/mockbin"
    export MOCK_STATE="$SANDBOX/mockstate"
    export MOCK_LOG="$SANDBOX/mock.log"
    export MOCK_STATE_DIR="$SANDBOX/mockstate"
    mkdir -p "$KL_BASE/Logs" "$KL_PROC_ROOT" "$KL_CGROUP_ROOT" "$MOCK_BIN" "$MOCK_STATE"
    : >"$MOCK_LOG"
    PATH="$MOCK_BIN:$PATH"
    export PATH
    _BG_PIDS=""
}

cleanup_sandbox() {
    for _cs_p in $_BG_PIDS; do
        kill "$_cs_p" 2>/dev/null || true
    done
    if [ -n "${SANDBOX:-}" ] && [ -d "$SANDBOX" ]; then
        rm -rf "$SANDBOX" 2>/dev/null || true
    fi
}

# ---- fake /proc ----
# fake_proc PID ARG0 [ARG1 ...]  (cmdline is NUL separated; argv0 = ARG0)
fake_proc() {
    _fp_pid=$1; shift
    mkdir -p "$KL_PROC_ROOT/$_fp_pid"
    : >"$KL_PROC_ROOT/$_fp_pid/cmdline"
    for _fp_arg in "$@"; do
        printf '%s\000' "$_fp_arg" >>"$KL_PROC_ROOT/$_fp_pid/cmdline"
    done
    printf '%s\n' "$1" >"$KL_PROC_ROOT/$_fp_pid/comm" 2>/dev/null || true
    chmod 0644 "$KL_PROC_ROOT/$_fp_pid/cmdline" 2>/dev/null || true
}
fake_proc_status() { # PID UID
    printf 'Name:\tapp\nUid:\t%s\t%s\t%s\t%s\n' "$2" "$2" "$2" "$2" >"$KL_PROC_ROOT/$1/status"
}
fake_proc_cgroup() { # PID PATH (v2 path; raw line if it contains ':')
    case "$2" in
        *:*) printf '%s\n' "$2" >"$KL_PROC_ROOT/$1/cgroup";;
        *) printf '0::%s\n' "$2" >"$KL_PROC_ROOT/$1/cgroup";;
    esac
}
fake_proc_oom() { # PID VALUE
    printf '%s\n' "$2" >"$KL_PROC_ROOT/$1/oom_score_adj"
}

# fake_app PID PKG UID CGROUP_PATH
fake_app() {
    fake_proc "$1" "$2"
    fake_proc_status "$1" "$3"
    fake_proc_cgroup "$1" "$4"
    printf '0\n' >"$KL_PROC_ROOT/$1/oom_score_adj"
}

# Register a *real* running PID in the fake PROC_ROOT with an explicit fake cmdline.
# A background watcher removes the fake entry once the real process exits (so pid_alive works).
fake_proc_real() {
    _fr_pid=$1; shift
    mkdir -p "$KL_PROC_ROOT/$_fr_pid"
    : >"$KL_PROC_ROOT/$_fr_pid/cmdline"
    for _fr_arg in "$@"; do
        printf '%s\000' "$_fr_arg" >>"$KL_PROC_ROOT/$_fr_pid/cmdline"
    done
    (
        _fr_i=0
        while [ "$_fr_i" -lt 4000 ]; do
            kill -0 "$_fr_pid" 2>/dev/null || break
            _fr_st=$(sed 's/^.*) //' "/proc/$_fr_pid/stat" 2>/dev/null | cut -d' ' -f1)
            [ "$_fr_st" = "Z" ] && break
            sleep 0.05 2>/dev/null || sleep 1
            _fr_i=$((_fr_i + 1))
        done
        rm -rf "$KL_PROC_ROOT/$_fr_pid" 2>/dev/null || true
    ) &
    _BG_PIDS="$_BG_PIDS $!"
}

# ---- mock PATH ----
# mock_write NAME <<'EOF' ... EOF  (writes an executable mock into $MOCK_BIN)
mock_write() {
    _mw_name=$1
    cat >"$MOCK_BIN/$_mw_name"
    chmod 0755 "$MOCK_BIN/$_mw_name"
}

install_core_mocks() {
    mock_write cmd <<'MOCK'
#!/bin/sh
printf 'cmd %s\n' "$*" >>"$MOCK_LOG"
case "$1 $2" in
    "appops get")
        _op=$4
        if [ -f "$MOCK_STATE/appops_raw_$_op" ]; then cat "$MOCK_STATE/appops_raw_$_op"; exit 0; fi
        if [ -f "$MOCK_STATE/appops_$_op" ]; then cat "$MOCK_STATE/appops_$_op"; exit 0; fi
        printf 'No operations.\nDefault mode: default\n'
        exit 0;;
    "appops set")
        printf '%s: %s\n' "$4" "$5" >"$MOCK_STATE/appops_$4"
        rm -f "$MOCK_STATE/appops_raw_$4" 2>/dev/null
        exit 0;;
    "power set-adaptive-power-saver-enabled")
        if [ -f "$MOCK_STATE/power_set_fail" ]; then exit 1; fi
        printf '%s\n' "$3" >"$MOCK_STATE/adaptive"
        exit 0;;
esac
exit 0
MOCK

    mock_write am <<'MOCK'
#!/bin/sh
printf 'am %s\n' "$*" >>"$MOCK_LOG"
case "$1" in
    get-standby-bucket)
        if [ -f "$MOCK_STATE/bucket" ]; then cat "$MOCK_STATE/bucket"; exit 0; fi
        exit 1;;
    set-standby-bucket)
        printf '%s\n' "$3" >"$MOCK_STATE/bucket_last_set"
        case "$3" in
            active) _n=10;;
            working_set) _n=20;;
            frequent) _n=30;;
            rare) _n=40;;
            restricted) _n=45;;
            *) _n="";;
        esac
        [ -n "$_n" ] && printf '%s\n' "$_n" >"$MOCK_STATE/bucket"
        exit 0;;
esac
exit 0
MOCK

    mock_write dumpsys <<'MOCK'
#!/bin/sh
printf 'dumpsys %s\n' "$*" >>"$MOCK_LOG"
case "$1" in
    power)
        if [ -f "$MOCK_STATE/dumpsys_power" ]; then cat "$MOCK_STATE/dumpsys_power"; fi
        exit 0;;
    deviceidle)
        if [ "$2" = "whitelist" ]; then
            case "$3" in
                "")
                    if [ -f "$MOCK_STATE/doze_whitelist" ]; then cat "$MOCK_STATE/doze_whitelist"; fi
                    ;;
                +*)
                    printf '%s\n' "$3" | sed 's/^+//' >>"$MOCK_STATE/doze_whitelist"
                    ;;
                -*)
                    _wm=$(printf '%s\n' "$3" | sed 's/^-//')
                    if [ -f "$MOCK_STATE/doze_whitelist" ]; then
                        grep -v -F "$_wm" "$MOCK_STATE/doze_whitelist" >"$MOCK_STATE/doze_whitelist.tmp" 2>/dev/null || true
                        mv -f "$MOCK_STATE/doze_whitelist.tmp" "$MOCK_STATE/doze_whitelist" 2>/dev/null || true
                    fi
                    ;;
            esac
            exit 0
        fi
        case "$2" in
            disable) exit 0;;
            enable) exit 0;;
        esac
        exit 0;;
esac
exit 0
MOCK

    mock_write device_config <<'MOCK'
#!/bin/sh
printf 'device_config %s\n' "$*" >>"$MOCK_LOG"
_key=$3
case "$1" in
    get)
        if [ -f "$MOCK_STATE/dc_$_key" ]; then cat "$MOCK_STATE/dc_$_key"; else echo null; fi
        exit 0;;
    put)
        if [ ! -f "$MOCK_STATE/dc_put_ignore" ]; then printf '%s\n' "$4" >"$MOCK_STATE/dc_$_key"; fi
        exit 0;;
    delete)
        rm -f "$MOCK_STATE/dc_$_key" 2>/dev/null
        exit 0;;
esac
exit 0
MOCK

    mock_write settings <<'MOCK'
#!/bin/sh
printf 'settings %s\n' "$*" >>"$MOCK_LOG"
_key=$3
case "$1" in
    get)
        if [ -f "$MOCK_STATE/set_$_key" ]; then cat "$MOCK_STATE/set_$_key"; else echo null; fi
        exit 0;;
    put)
        if [ ! -f "$MOCK_STATE/settings_put_ignore" ]; then printf '%s\n' "$4" >"$MOCK_STATE/set_$_key"; fi
        exit 0;;
    delete)
        rm -f "$MOCK_STATE/set_$_key" 2>/dev/null
        exit 0;;
esac
exit 0
MOCK

    mock_write id <<'MOCK'
#!/bin/sh
if [ "$1" = "-u" ]; then
    if [ -f "$MOCK_STATE/uid" ]; then cat "$MOCK_STATE/uid"; else echo 0; fi
    exit 0
fi
echo "uid=0(root) gid=0(root)"
exit 0
MOCK

    mock_write getprop <<'MOCK'
#!/bin/sh
if [ "$1" = "sys.boot_completed" ]; then
    if [ -f "$MOCK_STATE/boot_completed" ]; then cat "$MOCK_STATE/boot_completed"; else echo 1; fi
    exit 0
fi
if [ -f "$MOCK_STATE/getprop_$1" ]; then cat "$MOCK_STATE/getprop_$1"; else echo ""; fi
exit 0
MOCK

    mock_write logcat <<'MOCK'
#!/bin/sh
printf 'logcat %s\n' "$*" >>"$MOCK_LOG"
trap 'kill "$_child" 2>/dev/null; exit 0' TERM INT
sleep 300 &
_child=$!
wait "$_child"
exit 0
MOCK
}

reset_mock_log() { : >"$MOCK_LOG"; }
mock_log_contains() { grep -q -- "$1" "$MOCK_LOG" 2>/dev/null; }
