#!/bin/sh
# test_cli.sh - action.sh CLI (mocked id/am/cmd/dumpsys/... injected as shell functions)
TEST_NAME=test_cli
. "$(dirname "$0")/lib.sh"
new_sandbox
trap 'cleanup_sandbox' EXIT

install_core_mocks
KEEP_LOG="$KL_BASE/Logs/keepalive.log"
W=$SANDBOX/mod
mkdir -p "$W"
cp "$REPO_DIR/common.sh" "$REPO_DIR/action.sh" "$W/"
cat >"$W/config.sh" <<'EOF'
ENABLED=1
INTERVAL=20
OPT_LOGCAT=1
EOF

# action.sh derives MODDIR from "$0"; the wrapper lives in the same module dir and
# injects mock command functions before sourcing action.sh (PRoot resets child PATH).
{
    printf '#!/bin/sh\n'
    for _c in cmd am dumpsys device_config settings id getprop logcat; do
        printf '%s() { "$MOCK_BIN/%s" "$@"; }\n' "$_c" "$_c"
    done
    printf '. "$(dirname "$0")/action.sh"\n'
} >"$W/wrap.sh"
chmod 0755 "$W/wrap.sh"

run_cli() {
    OUT=$(sh "$W/wrap.sh" "$@" 2>&1)
    RC=$?
}

# ===== non-root rejected =====
printf '1000\n' >"$MOCK_STATE/uid"
run_cli status
assert_eq "non-root status rc 1" "1" "$RC"
assert_contains "non-root message" "需要 root" "$OUT"
run_cli pause
assert_eq "non-root pause rc 1" "1" "$RC"
assert_file_missing "non-root pause writes no .paused" "$KL_BASE/.paused"
rm -f "$MOCK_STATE/uid"

# ===== help / unknown / expert =====
run_cli help
assert_eq "help rc 0" "0" "$RC"
assert_contains "help lists status" "status" "$OUT"
assert_contains "help lists verify" "verify" "$OUT"
assert_contains "help lists log" "log [n]" "$OUT"
assert_contains "help says expert removed" "expert" "$OUT"
run_cli bogus
assert_eq "unknown rc 1" "1" "$RC"
assert_contains "unknown message" "未知命令：bogus" "$OUT"
assert_contains "unknown prints usage" "用法: action.sh" "$OUT"
run_cli expert
assert_eq "expert rc 0" "0" "$RC"
assert_contains "expert removed message" "v4 极硬已是默认，expert 已移除（MIGRATE_UID_CGROUP=1）" "$OUT"

# ===== status with fake app, no daemon =====
fake_app 2001 dsh.android.client 10430 /apps/uid_10430/pid_2001
run_cli status
assert_eq "status rc 0" "0" "$RC"
assert_contains "status header" "== dsha_keepalive 状态 ==" "$OUT"
assert_contains "status watchdog label" "watchdog:" "$OUT"
assert_contains "status shows main pid" "主进程(main): 2001" "$OUT"
assert_contains "status shows ENABLED 1" "ENABLED: 1 (启用)" "$OUT"
assert_contains "status paused no" "paused: 否" "$OUT"
assert_contains "status cgroup section" "pid 2001 -> /apps/uid_10430/pid_2001" "$OUT"
assert_contains "status hint" "action.sh verify" "$OUT"
assert_contains "status no daemon watchdog 未运行" "[未运行]" "$OUT"

# ===== verify with mock policy state =====
printf '40\n' >"$MOCK_STATE/bucket"
printf 'RUN_IN_BACKGROUND: allow;\n' >"$MOCK_STATE/appops_raw_RUN_IN_BACKGROUND"
printf '2147483647\n' >"$MOCK_STATE/dc_max_phantom_processes"
printf 'false\n' >"$MOCK_STATE/set_settings_enable_monitor_phantom_procs"
printf '  adaptive=true\n' >"$MOCK_STATE/dumpsys_power"
printf 'dsh.android.client\n' >"$MOCK_STATE/doze_whitelist"
run_cli verify
assert_eq "verify rc 0" "0" "$RC"
assert_contains "verify header" "== 自检 verify ==" "$OUT"
assert_contains "verify process oom/cgroup" "pid 2001: oom_score_adj=0 cgroup=/apps/uid_10430/pid_2001" "$OUT"
assert_contains "verify phantom max" "max_phantom_processes: 2147483647" "$OUT"
assert_contains "verify phantom monitor" "settings_enable_monitor_phantom_procs: false" "$OUT"
assert_contains "verify standby bucket" "standby bucket: 40 (rare)" "$OUT"
assert_contains "verify appop allow" "appop RUN_IN_BACKGROUND: allow" "$OUT"
assert_contains "verify appop default" "appop WAKE_LOCK: default" "$OUT"
assert_contains "verify whitelist" "doze whitelist: dsh.android.client" "$OUT"
assert_contains "verify adaptive power" "adaptive power: true" "$OUT"
assert_contains "verify daemon section" "-- daemon --" "$OUT"

# ===== log [n] =====
_i=1
while [ "$_i" -le 40 ]; do
    printf 'logline-%s\n' "$_i" >>"$KEEP_LOG"
    _i=$((_i + 1))
done
run_cli log
assert_eq "log default rc 0" "0" "$RC"
assert_contains "log default shows last line" "logline-40" "$OUT"
assert_contains "log default shows 30th from end" "logline-11" "$OUT"
assert_not_contains "log default hides older" "logline-10" "$OUT"
run_cli log 5
assert_eq "log 5 rc 0" "0" "$RC"
assert_contains "log 5 shows logline-36" "logline-36" "$OUT"
assert_not_contains "log 5 hides logline-35" "logline-35" "$OUT"
run_cli log 0
assert_eq "log 0 rc 1" "1" "$RC"
assert_contains "log 0 usage" "n 为 1-1000 的正整数" "$OUT"
run_cli log 1001
assert_eq "log 1001 rc 1" "1" "$RC"
run_cli log abc
assert_eq "log abc rc 1" "1" "$RC"
run_cli log -3
assert_eq "log -3 rc 1" "1" "$RC"

# ===== pause: writes .paused, releases uid_0 app, restores control =====
fake_app 2002 dsh.android.client 10430 /apps/uid_0/pid_2002
mkdir -p "$KL_CGROUP_ROOT/apps/uid_10430"
: >"$KL_CGROUP_ROOT/apps/uid_10430/cgroup.procs"
printf 'rare\n' >"$KL_BASE/.orig_standby_bucket"
printf 'true\n' >"$KL_BASE/.orig_global_power"
: >"$MOCK_LOG"
run_cli pause
assert_eq "pause rc 0" "0" "$RC"
assert_contains "pause message" "已暂停保护" "$OUT"
assert_contains "pause mentions reboot clears" "重启后不保留" "$OUT"
assert_file_exists "pause creates .paused" "$KL_BASE/.paused"
assert_grep "pause logs action" "paused by action.sh" "$KEEP_LOG"
assert_grep "pause attempts release" "release pid 2002 verify failed" "$KEEP_LOG"
assert_grep "pause restores standby via am" "am set-standby-bucket dsh.android.client rare" "$MOCK_LOG"
assert_grep "pause restores power via cmd" "cmd power set-adaptive-power-saver-enabled true" "$MOCK_LOG"

# ===== resume: removes .paused and logs =====
run_cli resume
assert_eq "resume rc 0" "0" "$RC"
assert_contains "resume message" "已移除暂停标记 .paused" "$OUT"
assert_file_missing "resume removes .paused" "$KL_BASE/.paused"
assert_grep "resume logs action" "resumed by action.sh" "$KEEP_LOG"
assert_contains "resume warns no daemon" "注意：守护当前未运行" "$OUT"

# ===== stop with no daemon running: clean release of already-uid apps =====
fake_proc_cgroup 2002 /apps/uid_10430/pid_2002
fake_app 2003 dsh.android.client 10430 /apps/uid_10430/pid_2003
: >"$MOCK_LOG"
run_cli stop
assert_eq "stop rc 0" "0" "$RC"
assert_contains "stop message clean" "守护已停止，进程已迁回 cgroup，系统策略已还原" "$OUT"
assert_grep "stop daemon stopped log" "daemon stopped" "$KEEP_LOG"
assert_file_missing "stop removes pidfile" "$KL_BASE/keepalived.pid"
assert_file_missing "stop removes watchdog pidfile" "$KL_BASE/watchdog.pid"
assert_file_missing "stop removes lock" "$KL_BASE/.wd.lock"

finish
