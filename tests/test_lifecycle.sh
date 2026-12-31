#!/bin/sh
# test_lifecycle.sh - daemon lifecycle with real /proc, temp BASE/MODDIR/cgroup, no mocks
TEST_NAME=test_lifecycle
. "$(dirname "$0")/lib.sh"
new_sandbox
trap 'cleanup_sandbox' EXIT

export KL_PROC_ROOT=/proc
KEEP_LOG="$KL_BASE/Logs/keepalive.log"
W=$SANDBOX/mod
mkdir -p "$W"
cp "$REPO_DIR/common.sh" "$REPO_DIR/keepalived.sh" "$REPO_DIR/watchdog.sh" "$REPO_DIR/module.prop" "$W/"
cat >"$W/config.sh" <<'EOF'
ENABLED=0
INTERVAL=5
OPT_LOGCAT=0
EOF

MODDIR="$W"
. "$REPO_DIR/common.sh"
trap 'stop_daemon >/dev/null 2>&1; cleanup_sandbox' EXIT
config_defaults
config_load "$W/config.sh" 2>/dev/null || true

start_daemon >/dev/null 2>&1
assert_status "start_daemon rc 0" 0 start_daemon
# wait for both pid files
_i=0
while [ "$_i" -lt 40 ]; do
    [ -f "$WATCHDOG_PIDFILE" ] && [ -f "$PIDFILE" ] && break
    sleep 0.25
    _i=$((_i + 1))
done
_wd=$(cat "$WATCHDOG_PIDFILE" 2>/dev/null)
_wk=$(cat "$PIDFILE" 2>/dev/null)
assert_ok "watchdog pid file script matches" pid_is_script "$_wd" "$W/watchdog.sh"
assert_ok "worker pid file script matches" pid_is_script "$_wk" "$W/keepalived.sh"
assert_eq "one watchdog running" "$_wd" "$(list_script_pids "$W/watchdog.sh")"
assert_eq "one worker running" "$_wk" "$(list_script_pids "$W/keepalived.sh")"
assert_grep "watchdog started log" "watchdog started (pid=$_wd module=$W)" "$KEEP_LOG"
assert_grep "worker initial start log" "worker start (initial)" "$KEEP_LOG"
assert_grep "worker start log" "keepalived start (version=v4.0.0 pid=$_wk" "$KEEP_LOG"

# second start must not duplicate
start_daemon >/dev/null 2>&1
_wd2=$(cat "$WATCHDOG_PIDFILE" 2>/dev/null)
_wk2=$(cat "$PIDFILE" 2>/dev/null)
assert_eq "second start keeps watchdog pid" "$_wd" "$_wd2"
assert_eq "second start keeps worker pid" "$_wk" "$_wk2"
assert_eq "second start no extra watchdog" "1" "$(list_script_pids "$W/watchdog.sh" | wc -w | tr -d ' ')"
assert_eq "second start no extra worker" "1" "$(list_script_pids "$W/keepalived.sh" | wc -w | tr -d ' ')"
assert_grep "second start logs already running" "watchdog already running" "$KEEP_LOG"

# kill -9 worker; watchdog should restart it within 12s
kill -9 "$_wk" 2>/dev/null || true
_new=""
_i=0
while [ "$_i" -lt 24 ]; do
    sleep 0.5
    _cur=$(cat "$PIDFILE" 2>/dev/null)
    if [ -n "$_cur" ] && [ "$_cur" != "$_wk" ] && pid_is_script "$_cur" "$W/keepalived.sh"; then
        _new=$_cur
        break
    fi
    _i=$((_i + 1))
done
if [ -n "$_new" ]; then pass "worker restarted within 12s (new pid $_new)"; else fail "worker restarted within 12s (old $_wk, list [$(list_script_pids "$W/keepalived.sh")])"; fi
assert_grep "worker restart #1 log" "worker restart #1 (worker not running)" "$KEEP_LOG"
assert_eq "restarted worker in pidfile" "$_new" "$(cat "$PIDFILE" 2>/dev/null)"
assert_ok "watchdog still alive after worker kill" pid_is_script "$_wd" "$W/watchdog.sh"
assert_eq "watchdog pid unchanged" "$_wd" "$(cat "$WATCHDOG_PIDFILE" 2>/dev/null)"
assert_eq "exactly one worker after restart" "1" "$(list_script_pids "$W/keepalived.sh" | wc -w | tr -d ' ')"

# stop: no watchdog/worker left, pid files and lock removed
stop_daemon >/dev/null 2>&1
sleep 0.3
assert_eq "no watchdog after stop" "" "$(list_script_pids "$W/watchdog.sh")"
assert_eq "no worker after stop" "" "$(list_script_pids "$W/keepalived.sh")"
assert_file_missing "watchdog pidfile removed" "$WATCHDOG_PIDFILE"
assert_file_missing "worker pidfile removed" "$PIDFILE"
assert_file_missing "lock dir removed" "$LOCK_DIR"
assert_grep "stop_daemon log" "daemon stopped" "$KEEP_LOG"
assert_grep "watchdog exiting log" "watchdog exiting" "$KEEP_LOG"
assert_grep "worker exiting log" "keepalived exiting" "$KEEP_LOG"

finish
