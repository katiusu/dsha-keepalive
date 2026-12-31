#!/bin/sh
# test_worker.sh - keepalived.sh --once (mocked command functions) and short daemon behaviour
TEST_NAME=test_worker
. "$(dirname "$0")/lib.sh"
new_sandbox
trap 'cleanup_sandbox' EXIT

install_core_mocks
KEEP_LOG="$KL_BASE/Logs/keepalive.log"
W=$SANDBOX/mod
mkdir -p "$W"
cp "$REPO_DIR/common.sh" "$REPO_DIR/keepalived.sh" "$REPO_DIR/watchdog.sh" "$REPO_DIR/module.prop" "$W/"

# The container's PRoot resets PATH on every exec, so command mocks are injected as
# shell functions into a wrapper that sources keepalived.sh with --once.
{
    printf '#!/bin/sh\n'
    for _c in cmd am dumpsys device_config settings id getprop logcat; do
        printf '%s() { "$MOCK_BIN/%s" "$@"; }\n' "$_c" "$_c"
    done
    printf 'MODDIR="%s"\n' "$W"
    printf 'set -- --once\n'
    printf '. "$MODDIR/keepalived.sh"\n'
} >"$W/run_once.sh"
chmod 0755 "$W/run_once.sh"

reset_env() {
    rm -rf "$KL_PROC_ROOT" "$KL_CGROUP_ROOT" "$KL_BASE" "$MOCK_STATE"
    mkdir -p "$KL_PROC_ROOT" "$KL_CGROUP_ROOT" "$KL_BASE/Logs" "$MOCK_STATE"
    : >"$MOCK_LOG"
}
write_cfg() {
    cat >"$W/config.sh"
}
run_once() {
    MODDIR="$W" sh "$W/run_once.sh"
}

# ===== 1) ENABLED=0: release + restore_control, no oom / no policy / no migrate =====
reset_env
write_cfg <<'EOF'
ENABLED=0
INTERVAL=5
OPT_LOGCAT=0
EOF
fake_app 2001 dsh.android.client 10430 /apps/uid_0/pid_2001
mkdir -p "$KL_CGROUP_ROOT/apps/uid_10430"
: >"$KL_CGROUP_ROOT/apps/uid_10430/cgroup.procs"
printf 'rare\n' >"$KL_BASE/.orig_standby_bucket"
printf 'true\n' >"$KL_BASE/.orig_global_power"
run_once
assert_grep "disabled mode log" "mode=disabled (ENABLED=0)" "$KEEP_LOG"
assert_grep "disabled still logs app online" "app online (pid=2001)" "$KEEP_LOG"
assert_grep "disabled releases app" "release pid 2001 verify failed" "$KEEP_LOG"
assert_grep "disabled restores standby" "standby bucket restored to rare" "$KEEP_LOG"
assert_grep "disabled restores global power" "global adaptive power saver restored to true" "$KEEP_LOG"
assert_grep "disabled calls am restore" "am set-standby-bucket dsh.android.client rare" "$MOCK_LOG"
assert_grep "disabled calls cmd restore" "cmd power set-adaptive-power-saver-enabled true" "$MOCK_LOG"
assert_file_eq "disabled leaves oom_score_adj" "$KL_PROC_ROOT/2001/oom_score_adj" "0"
assert_no_grep "disabled no policy applied" "policy applied" "$KEEP_LOG"
assert_no_grep "disabled no appops set" "appops set" "$MOCK_LOG"
assert_no_grep "disabled no whitelist" "deviceidle whitelist" "$MOCK_LOG"
assert_no_grep "disabled no phantom calls" "device_config" "$MOCK_LOG"
assert_no_grep "disabled no migrated log" "migrated pid" "$KEEP_LOG"
assert_grep "disabled one-shot done" "one-shot done" "$KEEP_LOG"

# ===== 2) .paused: release + restore_control even when ENABLED=1 =====
reset_env
write_cfg <<'EOF'
ENABLED=1
INTERVAL=5
OPT_LOGCAT=0
EOF
fake_app 2001 dsh.android.client 10430 /apps/uid_0/pid_2001
mkdir -p "$KL_CGROUP_ROOT/apps/uid_10430"
: >"$KL_CGROUP_ROOT/apps/uid_10430/cgroup.procs"
: >"$KL_BASE/.paused"
printf 'rare\n' >"$KL_BASE/.orig_standby_bucket"
run_once
assert_grep "paused mode log" "mode=paused (" "$KEEP_LOG"
assert_grep "paused releases app" "release pid 2001 verify failed" "$KEEP_LOG"
assert_grep "paused restores standby" "standby bucket restored to rare" "$KEEP_LOG"
assert_file_eq "paused leaves oom_score_adj" "$KL_PROC_ROOT/2001/oom_score_adj" "0"
assert_no_grep "paused no policy applied" "policy applied" "$KEEP_LOG"
assert_no_grep "paused no appops set" "appops set" "$MOCK_LOG"
assert_file_exists "paused flag kept" "$KL_BASE/.paused"

# ===== 3) active: oom, unfreeze, policy, no migrate when already uid_0, no app launch =====
reset_env
write_cfg <<'EOF'
ENABLED=1
INTERVAL=5
OPT_LOGCAT=0
EOF
fake_app 2001 dsh.android.client 10430 /apps/uid_0/pid_2001
mkdir -p "$KL_CGROUP_ROOT/apps/uid_0/pid_2001" "$KL_CGROUP_ROOT/apps/uid_0"
printf '1\n' >"$KL_CGROUP_ROOT/apps/uid_0/pid_2001/cgroup.freeze"
printf '1\n' >"$KL_CGROUP_ROOT/apps/uid_0/cgroup.freeze"
run_once
assert_grep "active mode log" "mode=active" "$KEEP_LOG"
assert_grep "active app online log" "app online (pid=2001)" "$KEEP_LOG"
assert_file_eq "active sets oom_score_adj" "$KL_PROC_ROOT/2001/oom_score_adj" "-1000"
assert_file_eq "active unfreezes pid cgroup" "$KL_CGROUP_ROOT/apps/uid_0/pid_2001/cgroup.freeze" "0"
assert_file_eq "active unfreezes parent cgroup" "$KL_CGROUP_ROOT/apps/uid_0/cgroup.freeze" "0"
assert_grep "active appops RUN_IN_BACKGROUND" "cmd appops set dsh.android.client RUN_IN_BACKGROUND allow" "$MOCK_LOG"
assert_grep "active appops RUN_ANY_IN_BACKGROUND" "cmd appops set dsh.android.client RUN_ANY_IN_BACKGROUND allow" "$MOCK_LOG"
assert_grep "active appops START_FOREGROUND" "cmd appops set dsh.android.client START_FOREGROUND allow" "$MOCK_LOG"
assert_grep "active appops WAKE_LOCK" "cmd appops set dsh.android.client WAKE_LOCK allow" "$MOCK_LOG"
assert_grep "active whitelist" "dumpsys deviceidle whitelist +dsh.android.client" "$MOCK_LOG"
assert_grep "active phantom max" "device_config put activity_manager max_phantom_processes 2147483647" "$MOCK_LOG"
assert_grep "active phantom monitor" "settings put global settings_enable_monitor_phantom_procs false" "$MOCK_LOG"
assert_grep "active policy applied log" "policy applied" "$KEEP_LOG"
assert_grep "active phantom cleared log" "phantom limit cleared" "$KEEP_LOG"
assert_no_grep "active no migrated (already uid_0)" "migrated pid" "$KEEP_LOG"
assert_no_grep "worker no am start" "am start" "$MOCK_LOG"
assert_no_grep "worker no monkey" "monkey" "$MOCK_LOG"
assert_no_grep "worker no startservice" "startservice" "$MOCK_LOG"
assert_no_grep "worker no broadcast" "broadcast" "$MOCK_LOG"

# ===== 4) MIGRATE_UID_CGROUP=0: release instead of migrate =====
reset_env
write_cfg <<'EOF'
ENABLED=1
INTERVAL=5
OPT_LOGCAT=0
MIGRATE_UID_CGROUP=0
EOF
fake_app 2001 dsh.android.client 10430 /apps/uid_0/pid_2001
mkdir -p "$KL_CGROUP_ROOT/apps/uid_10430"
: >"$KL_CGROUP_ROOT/apps/uid_10430/cgroup.procs"
run_once
assert_grep "migrate off releases app" "release pid 2001 verify failed" "$KEEP_LOG"
assert_no_grep "migrate off no migrated log" "migrated pid" "$KEEP_LOG"
assert_file_eq "migrate off still protects oom" "$KL_PROC_ROOT/2001/oom_score_adj" "-1000"

# ===== 5) rotate_log: keepalive.log over KL_LOG_MAX moves to .old =====
reset_env
write_cfg <<'EOF'
ENABLED=0
INTERVAL=5
OPT_LOGCAT=0
EOF
_i=0
while [ "$_i" -lt 20 ]; do
    printf 'x%.0s' 1 2 3 4 5 6 7 8 9 10 >>"$KL_BASE/Logs/keepalive.log"
    _i=$((_i + 1))
done
KL_LOG_MAX=100 MODDIR="$W" sh "$W/run_once.sh"
assert_file_exists "rotate_log creates .old" "$KL_BASE/Logs/keepalive.log.old"
assert_file_exists "rotate_log keeps new log" "$KEEP_LOG"
_old_sz=$(wc -c <"$KEEP_LOG.old" | tr -d ' ')
assert_eq "rotate_log old size kept" "200" "$_old_sz"
assert_no_grep "rotate new log has no x fill" "xxxxxxxxxx" "$KEEP_LOG"
rm -f "$KEEP_LOG.old"

# ===== 6) daemon short run: app gone logged once across two ticks; cleanup on TERM =====
reset_env
write_cfg <<'EOF'
ENABLED=0
INTERVAL=5
OPT_LOGCAT=0
EOF
MODDIR="$W" sh "$W/keepalived.sh" >/dev/null 2>&1 &
_dpid=$!
_BG_PIDS="$_BG_PIDS $_dpid"
_i=0
while [ "$_i" -lt 80 ]; do
    [ -f "$KL_BASE/keepalived.pid" ] && break
    sleep 0.1
    _i=$((_i + 1))
done
sleep 6
kill -TERM "$_dpid" 2>/dev/null || true
wait "$_dpid" 2>/dev/null || true
assert_grep "daemon start log" "keepalived start (version=v4.0.0" "$KEEP_LOG"
assert_count_eq "daemon app gone logged once across ticks" "app gone (main pid missing)" "$KEEP_LOG" "1"
assert_grep "daemon cleanup log" "keepalived exiting (pid=$_dpid)" "$KEEP_LOG"
assert_file_missing "daemon cleanup removes pidfile" "$KL_BASE/keepalived.pid"
assert_file_missing "daemon cleanup removes lock" "$KL_BASE/.wd.lock"

# ===== 7) applog: start/reuse/stop via real /proc scanning (in-process, mock PATH works) =====
reset_env
write_cfg <<'EOF'
ENABLED=0
INTERVAL=5
OPT_LOGCAT=1
EOF
_saved_proc=$KL_PROC_ROOT
export KL_PROC_ROOT=/proc
MODDIR="$W"
. "$REPO_DIR/common.sh"
config_defaults
OPT_LOGCAT=1
start_applog
_lpid=$(cat "$KL_BASE/applog.pid" 2>/dev/null)
_BG_PIDS="$_BG_PIDS $_lpid"
assert_file_exists "applog pidfile created" "$KL_BASE/applog.pid"
if [ -n "$_lpid" ] && kill -0 "$_lpid" 2>/dev/null; then pass "applog logcat process alive"; else fail "applog logcat process alive (pid $_lpid)"; fi
assert_grep "applog logcat command recorded" "logcat -b main,system,events -v time -f $KL_BASE/Logs/app.log -r 512 -n 1" "$MOCK_LOG"
start_applog
_lpid2=$(cat "$KL_BASE/applog.pid" 2>/dev/null)
assert_eq "applog reuses existing pid" "$_lpid" "$_lpid2"
assert_count_eq "applog no second logcat spawned" "logcat -b main,system,events" "$MOCK_LOG" "1"
OPT_LOGCAT=0
sync_applog
sleep 0.3
if [ -n "$_lpid" ] && kill -0 "$_lpid" 2>/dev/null; then fail "applog sync stops logcat"; else pass "applog sync stops logcat"; fi
assert_file_missing "applog stop removes pidfile" "$KL_BASE/applog.pid"
assert_grep "applog stop logged" "logcat collector stopped" "$KEEP_LOG"
export KL_PROC_ROOT="$_saved_proc"
kill "$_lpid" 2>/dev/null || true

finish
