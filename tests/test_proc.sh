#!/bin/sh
# tests/test_proc.sh - 进程发现 / oom / pid_is_script / stop_script
TEST_NAME=test_proc
. "$(dirname "$0")/lib.sh"
new_sandbox
trap 'cleanup_sandbox' EXIT

MODDIR=$REPO_DIR
. "$REPO_DIR/common.sh"

# ---- argv0 ----
fake_proc 101 "com.example.app" "arg1"
assert_eq "argv0 reads first NUL arg" "com.example.app" "$(argv0 101)"
out=$(argv0 102 2>/dev/null); rc=$?
assert_eq "argv0 missing cmdline rc 1" 1 "$rc"
out=$(argv0 abc 2>/dev/null); rc=$?
assert_eq "argv0 non-numeric rc 1" 1 "$rc"

# ---- main / aux / find ----
fake_proc 1101 "dsh.android.client:shizuku" "--x"
fake_proc 1102 "dsh.android.client"
fake_proc 1103 "/system/bin/app_process64" "dsh.android.client"
fake_proc 1104 "proot" "--link2symlink" "/data/app/lib/libproot.so"
fake_proc 1105 "dsh.android.client.helper"
fake_proc 1106 "dsh.android.clientx:shizuku"
assert_eq "main_pid exact argv0" 1102 "$(main_pid)"
assert_eq "aux_pids shizuku+proot sorted" "1101 1104" "$(aux_pids)"
assert_eq "find_pids main+aux sorted" "1101 1102 1104" "$(find_pids)"

# 排除当前 shell PID
fake_proc "$$" "dsh.android.client"
_pids=$(find_pids)
case " $_pids " in
    *" $$ "*) fail "current shell pid excluded from find_pids ($_pids)";;
    *) pass "current shell pid excluded from find_pids";;
esac
rm -rf "$KL_PROC_ROOT/$$"

# 数值排序
fake_proc 999 "dsh.android.client:aux"
fake_proc 1000 "dsh.android.client:aux"
fake_proc 1301 "dsh.android.client"
assert_eq "find_pids numeric sort" "999 1000 1101 1102 1104 1301" "$(find_pids)"
rm -rf "$KL_PROC_ROOT/999" "$KL_PROC_ROOT/1000" "$KL_PROC_ROOT/1301"

# 无主进程时 main_pid 失败
rm -rf "$KL_PROC_ROOT/1102"
out=$(main_pid 2>/dev/null); rc=$?
assert_eq "main_pid missing rc 1" 1 "$rc"
fake_proc 1102 "dsh.android.client"

# ---- app_uid ----
fake_proc_status 1102 10430
assert_eq "app_uid from status Uid field" 10430 "$(app_uid 1102)"
assert_eq "app_uid fallback to main_pid" 10430 "$(app_uid)"
out=$(app_uid 1199 2>/dev/null); rc=$?
assert_eq "app_uid missing status rc 1" 1 "$rc"
printf 'Uid:\t 10500\t10500\t10500\t10500\n' >"$KL_PROC_ROOT/1102/status"
assert_eq "app_uid accepts leading spaces" 10500 "$(app_uid 1102)"
printf 'Uid:\tabc\n' >"$KL_PROC_ROOT/1102/status"
out=$(app_uid 1102 2>/dev/null); rc=$?
assert_eq "app_uid non-numeric rc 1" 1 "$rc"
rm -rf "$KL_PROC_ROOT/1199"
fake_proc 1102 "dsh.android.client"
fake_proc_status 1102 10430

# ---- app_uid with empty arg and missing main ----
rm -rf "$KL_PROC_ROOT/1101" "$KL_PROC_ROOT/1102" "$KL_PROC_ROOT/1104" "$KL_PROC_ROOT/1105" "$KL_PROC_ROOT/1106"
out=$(app_uid "" 2>/dev/null); rc=$?
assert_eq "app_uid no main rc 1" 1 "$rc"

# ---- protect_pids ----
fake_proc 1601 "other" "app"
fake_proc 1602 "other2" "app"
fake_proc_oom 1601 0
fake_proc_oom 1602 500
mkdir -p "$KL_PROC_ROOT/1603"
OOM_ADJ=-800
protect_pids "1601 1602 1603"
assert_file_eq "protect_pids writes OOM_ADJ 1601" "$KL_PROC_ROOT/1601/oom_score_adj" "-800"
assert_file_eq "protect_pids overwrites 1602" "$KL_PROC_ROOT/1602/oom_score_adj" "-800"
assert_file_missing "protect_pids skips missing oom file" "$KL_PROC_ROOT/1603/oom_score_adj"
fake_proc 1604 "dsh.android.client"
fake_proc_oom 1604 0
OOM_ADJ=500
protect_pids ""
assert_file_eq "protect_pids empty list uses find_pids" "$KL_PROC_ROOT/1604/oom_score_adj" "500"
assert_file_eq "protect_pids empty list leaves non-app" "$KL_PROC_ROOT/1601/oom_score_adj" "-800"

# ---- pid_alive ----
mkdir -p "$KL_PROC_ROOT/1701"
assert_ok "pid_alive fake dir exists" pid_alive 1701
assert_status "pid_alive missing dir rc 1" 1 pid_alive 1799
assert_status "pid_alive empty pid rc 1" 1 pid_alive ""
assert_status "pid_alive non-numeric rc 1" 1 pid_alive xyz
printf '1701 (app) Z 1 2 3 4\n' >"$KL_PROC_ROOT/1701/stat"
assert_status "pid_alive zombie state rc 1" 1 pid_alive 1701
printf '1701 (app) S 1 2 3 4\n' >"$KL_PROC_ROOT/1701/stat"
assert_ok "pid_alive running state" pid_alive 1701

# ---- pid_is_script / list_script_pids with fake proc (no kill) ----
MOD_FAKE="$SANDBOX/mod"
fake_proc 1801 "sh" "$SANDBOX/fake-script.sh"
fake_proc 1802 "sh" "$SANDBOX/fake-script.sh.bak"
assert_ok "pid_is_script matches exact arg" pid_is_script 1801 "$SANDBOX/fake-script.sh"
assert_status "pid_is_script rejects suffix arg" 1 pid_is_script 1802 "$SANDBOX/fake-script.sh"
assert_eq "list_script_pids fake" "1801" "$(list_script_pids "$SANDBOX/fake-script.sh")"

# ---- real background processes registered in fake proc ----
sh -c 'exec sleep 300' &
RP1=$!
sh -c 'exec sleep 300' &
RP2=$!
sh -c 'exec sleep 300' &
RP3=$!
sh -c 'exec sleep 300' &
RP4=$!
_BG_PIDS="$_BG_PIDS $RP1 $RP2 $RP3 $RP4"
fake_proc_real "$RP1" "sh" "$MOD_FAKE/watchdog.sh"
fake_proc_real "$RP2" "sh" "$MOD_FAKE/watchdog.sh"
fake_proc_real "$RP3" "sh" "$MOD_FAKE/keepalived.sh"
fake_proc_real "$RP4" "sh" "$MOD_FAKE/watchdog.sh.bak"

assert_ok "pid_is_script real watchdog" pid_is_script "$RP1" "$MOD_FAKE/watchdog.sh"
assert_status "pid_is_script real wrong script rc 1" 1 pid_is_script "$RP1" "$MOD_FAKE/keepalived.sh"
assert_status "pid_is_script suffix not matched" 1 pid_is_script "$RP4" "$MOD_FAKE/watchdog.sh"
_EXP=$(printf '%s\n%s\n' "$RP1" "$RP2" | sort -n | tr '\n' ' ' | sed 's/ $//')
assert_eq "list_script_pids real watchdog sorted" "$_EXP" "$(list_script_pids "$MOD_FAKE/watchdog.sh")"
assert_eq "list_script_pids real worker" "$RP3" "$(list_script_pids "$MOD_FAKE/keepalived.sh")"
assert_eq "list_script_pids unmatched empty" "" "$(list_script_pids "$MOD_FAKE/other.sh")"

# stop_script: 只结束 watchdog 参数匹配的真实进程（RP1/RP2），不碰 worker RP3/RP4
assert_ok "stop_script watchdog" stop_script "$MOD_FAKE/watchdog.sh"
wait "$RP1" 2>/dev/null || true
wait "$RP2" 2>/dev/null || true
assert_status "stop_script RP1 dead pid_alive" 1 pid_alive "$RP1"
assert_status "stop_script RP2 dead pid_alive" 1 pid_alive "$RP2"
assert_status "stop_script RP1 dead kill -0" 1 kill -0 "$RP1"
assert_ok "stop_script leaves worker RP3 alive" pid_alive "$RP3"
assert_ok "stop_script leaves worker RP3 kill -0" kill -0 "$RP3"
assert_ok "stop_script leaves suffix RP4 alive" pid_alive "$RP4"
assert_eq "list_script_pids watchdog empty after stop" "" "$(list_script_pids "$MOD_FAKE/watchdog.sh")"
assert_ok "stop_script no-op when none" stop_script "$MOD_FAKE/none.sh"

# ---- regression: list_script_pids must not match its own shell (direct call or command substitution) ----
_self="$SANDBOX/kl_selfcheck_proc.sh"
cat >"$_self" <<'EOF'
#!/bin/sh
MODDIR=$(cd "$(dirname "$0")" && pwd)
. "$REPO_DIR/common.sh"
_direct=$(list_script_pids "$MODDIR/kl_selfcheck_proc.sh")
_sub=$(list_script_pids "$MODDIR/kl_selfcheck_proc.sh")
if [ -z "$_direct" ]; then echo "direct=empty"; else echo "direct=$_direct"; fi
if [ -z "$_sub" ]; then echo "sub=empty"; else echo "sub=$_sub"; fi
EOF
_orig_proc=$KL_PROC_ROOT
_out=$(REPO_DIR="$REPO_DIR" KL_BASE="$KL_BASE" KL_PROC_ROOT=/proc sh "$_self" 2>&1)
assert_contains "list_script_pids direct call excludes own script" "direct=empty" "$_out"
assert_contains "list_script_pids in command substitution excludes subshell" "sub=empty" "$_out"
export KL_PROC_ROOT="$_orig_proc"

finish
