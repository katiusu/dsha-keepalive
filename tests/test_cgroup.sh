#!/bin/sh
# tests/test_cgroup.sh - cgroup 路径/派生/迁移/迁回/解冻（用注入的 _kl_cgroup_write + 回读状态模拟 cgroupfs）
TEST_NAME=test_cgroup
. "$(dirname "$0")/lib.sh"
new_sandbox
trap 'cleanup_sandbox' EXIT

PKG=dsh.android.client
. "$REPO_DIR/common.sh"

CG_WRITES="$SANDBOX/cg_writes"
CG_STATE="$SANDBOX/cgstate"
mkdir -p "$CG_STATE"
: > "$CG_WRITES"

# ---- 原始 cgroup_path_of / _kl_uid_prefix（先于注入测试） ----
mkdir -p "$KL_PROC_ROOT/1901"
printf '1::/legacy/path\n' > "$KL_PROC_ROOT/1901/cgroup"
out=$(cgroup_path_of 1901 2>/dev/null); rc=$?
assert_eq "cgroup_path_of v1-only rc 1" 1 "$rc"
printf '0::/apps/uid_10430/pid_1901\n' > "$KL_PROC_ROOT/1901/cgroup"
assert_eq "cgroup_path_of v2 path" "/apps/uid_10430/pid_1901" "$(cgroup_path_of 1901)"
printf '1::/legacy/x\n0::/apps/uid_7/pid_1901\n' > "$KL_PROC_ROOT/1901/cgroup"
assert_eq "cgroup_path_of skips v1 line" "/apps/uid_7/pid_1901" "$(cgroup_path_of 1901)"
printf '0::/\n' > "$KL_PROC_ROOT/1901/cgroup"
assert_eq "cgroup_path_of root" "/" "$(cgroup_path_of 1901)"
out=$(cgroup_path_of 1999 2>/dev/null); rc=$?
assert_eq "cgroup_path_of missing rc 1" 1 "$rc"

assert_eq "uid prefix /apps" "/apps" "$(_kl_uid_prefix /apps/uid_10430/pid_1 10430)"
assert_eq "uid prefix empty" "" "$(_kl_uid_prefix /uid_10430/pid_1 10430)"
assert_eq "uid prefix nested" "/x/y" "$(_kl_uid_prefix /x/y/uid_10430 10430)"
assert_status "uid prefix no match rc 1" 1 _kl_uid_prefix /apps/uid_1043/pid_1 10430
assert_status "uid prefix suffix no match rc 1" 1 _kl_uid_prefix /apps/uid_10430x/pid_1 10430
rm -rf "$KL_PROC_ROOT/1901"

# ---- 测试注入点：写 cgroup.procs 更新 fake 状态；回读读 fake 状态 ----
_kl_cgroup_write() {
    printf '%s %s\n' "$1" "$2" >> "$CG_WRITES"
    if [ -e "$1/.kl_write_fail" ]; then return 1; fi
    if [ -e "$1/.kl_stuck" ]; then return 0; fi
    _newcg=$(printf '%s\n' "$1" | sed "s|^$KL_CGROUP_ROOT||")
    if [ -z "$_newcg" ]; then _newcg="/"; fi
    printf '%s\n' "$_newcg" > "$CG_STATE/$2"
    return 0
}
cgroup_path_of() {
    _cp=$1
    if [ -r "$CG_STATE/$_cp" ]; then cat "$CG_STATE/$_cp"; return 0; fi
    return 1
}

mkapp() {
    _mk_pid=$1; _mk_uid=$2; _mk_cg=$3
    mkdir -p "$KL_PROC_ROOT/$_mk_pid"
    printf '%s\000' "$PKG" > "$KL_PROC_ROOT/$_mk_pid/cmdline"
    printf 'Name:\tapp\nUid:\t%s\t%s\t%s\t%s\n' "$_mk_uid" "$_mk_uid" "$_mk_uid" "$_mk_uid" > "$KL_PROC_ROOT/$_mk_pid/status"
    printf '%s\n' "$_mk_cg" > "$CG_STATE/$_mk_pid"
}
reset_all() {
    rm -rf "$KL_PROC_ROOT"/2* "$KL_PROC_ROOT"/3* 2>/dev/null
    rm -rf "$KL_CGROUP_ROOT/apps" "$KL_CGROUP_ROOT/uid_10430" 2>/dev/null
    rm -f "$KL_CGROUP_ROOT/cgroup.procs" 2>/dev/null
    rm -f "$CG_STATE"/* 2>/dev/null
    rm -f "$APP_UID_FILE" "$CGROUP_PREFIX_FILE"
    : > "$CG_WRITES"
    : > "$KEEP_LOG"
}
writes_contain() {
    grep -qF -- "$1" "$CG_WRITES"
}

# ---- migrate: MIGRATE_UID_CGROUP=0 ----
reset_all
mkdir -p "$KL_CGROUP_ROOT/apps/uid_0"
: > "$KL_CGROUP_ROOT/apps/uid_0/cgroup.procs"
: > "$KL_CGROUP_ROOT/cgroup.procs"
mkapp 2001 10430 /apps/uid_10430/pid_2001
MIGRATE_UID_CGROUP=0
assert_ok "migrate disabled rc 0" migrate_pids
assert_file_eq "migrate disabled no writes" "$CG_WRITES" ""
assert_no_grep "migrate disabled no migrated log" "migrated pid" "$KEEP_LOG"

# ---- migrate: 无主进程/无 uid 时直接返回 0 ----
reset_all
MIGRATE_UID_CGROUP=1
assert_ok "migrate no app rc 0" migrate_pids
assert_file_eq "migrate no app no writes" "$CG_WRITES" ""
mkapp 2002 10430 /apps/uid_10430/pid_2002
# 去掉 cgroup 状态 → cgroup_path_of 失败
rm -f "$CG_STATE/2002"
assert_ok "migrate no cgroup v2 rc 0" migrate_pids
assert_file_eq "migrate no cgroup v2 no writes" "$CG_WRITES" ""
assert_grep "migrate no cgroup v2 log" "no cgroup v2 entry for pid 2002, plain protection only" "$KEEP_LOG"

# ---- migrate: uid_0 目录缺 cgroup.procs → 退回根 cgroup，回退日志去重 ----
reset_all
rm -rf "$KL_CGROUP_ROOT/apps"
mkdir -p "$KL_CGROUP_ROOT"
: > "$KL_CGROUP_ROOT/cgroup.procs"
mkapp 2021 10430 /apps/uid_10430/pid_2021
mkapp 2022 10430 /apps/uid_10430/pid_2022
assert_ok "migrate fallback root rc 0" migrate_pids
assert_grep "fallback logged" "cgroup /apps/uid_0 unavailable under $KL_CGROUP_ROOT, falling back to root cgroup" "$KEEP_LOG"
assert_count_eq "fallback log deduped once (2 pids)" "falling back to root cgroup" "$KEEP_LOG" 1
assert_grep "fallback write pid 2021" "$KL_CGROUP_ROOT 2021" "$CG_WRITES"
assert_grep "fallback write pid 2022" "$KL_CGROUP_ROOT 2022" "$CG_WRITES"
assert_grep "migrated 2021 root" "migrated pid 2021 -> /" "$KEEP_LOG"
assert_grep "migrated 2022 root" "migrated pid 2022 -> /" "$KEEP_LOG"
assert_eq "fallback state 2021 root" "/" "$(cat "$CG_STATE/2021")"
assert_file_eq "fallback records uid" "$APP_UID_FILE" "10430"
assert_file_eq "fallback records prefix" "$CGROUP_PREFIX_FILE" "/apps"

# ---- migrate: uid_0 成功路径 ----
reset_all
mkdir -p "$KL_CGROUP_ROOT/apps/uid_0"
: > "$KL_CGROUP_ROOT/apps/uid_0/cgroup.procs"
mkapp 2031 10430 /apps/uid_10430/pid_2031
assert_ok "migrate uid_0 success rc 0" migrate_pids
assert_grep "migrate uid_0 write dest" "$KL_CGROUP_ROOT/apps/uid_0 2031" "$CG_WRITES"
assert_eq "migrate uid_0 state target" "/apps/uid_0" "$(cat "$CG_STATE/2031")"
assert_grep "migrate uid_0 log" "migrated pid 2031 -> /apps/uid_0" "$KEEP_LOG"
assert_no_grep "migrate uid_0 no fallback" "falling back" "$KEEP_LOG"
assert_file_eq "migrate uid_0 app_uid file" "$APP_UID_FILE" "10430"
assert_file_eq "migrate uid_0 prefix file" "$CGROUP_PREFIX_FILE" "/apps"

# ---- migrate: 已在 uid_0 不动 ----
reset_all
mkdir -p "$KL_CGROUP_ROOT/apps/uid_0"
: > "$KL_CGROUP_ROOT/apps/uid_0/cgroup.procs"
mkapp 2041 10430 /apps/uid_0
assert_ok "migrate already uid_0 rc 0" migrate_pids
assert_file_eq "migrate already uid_0 no writes" "$CG_WRITES" ""
assert_no_grep "migrate already uid_0 no migrated log" "migrated pid" "$KEEP_LOG"

# ---- migrate: uid_0 写入失败 ----
reset_all
mkdir -p "$KL_CGROUP_ROOT/apps/uid_0"
: > "$KL_CGROUP_ROOT/apps/uid_0/cgroup.procs"
: > "$KL_CGROUP_ROOT/apps/uid_0/.kl_write_fail"
mkapp 2051 10430 /apps/uid_10430/pid_2051
assert_status "migrate write failure rc 1" 1 migrate_pids
assert_grep "migrate write failure log" "migrate pid 2051 failed: cannot write $KL_CGROUP_ROOT/apps/uid_0/cgroup.procs" "$KEEP_LOG"
assert_no_grep "migrate write failure no migrated" "migrated pid 2051" "$KEEP_LOG"
assert_file_missing "migrate write failure no app_uid file" "$APP_UID_FILE"
rm -f "$KL_CGROUP_ROOT/apps/uid_0/.kl_write_fail"

# ---- migrate: uid_0 回读校验失败（写成功但路径未变） ----
reset_all
mkdir -p "$KL_CGROUP_ROOT/apps/uid_0"
: > "$KL_CGROUP_ROOT/apps/uid_0/cgroup.procs"
: > "$KL_CGROUP_ROOT/apps/uid_0/.kl_stuck"
mkapp 2061 10430 /apps/uid_10430/pid_2061
assert_status "migrate verify failure rc 1" 1 migrate_pids
assert_grep "migrate verify failure log" "migrate pid 2061 verify failed: expected /apps/uid_0 got /apps/uid_10430/pid_2061" "$KEEP_LOG"
assert_no_grep "migrate verify failure no migrated" "migrated pid 2061" "$KEEP_LOG"
assert_file_missing "migrate verify failure no app_uid file" "$APP_UID_FILE"
rm -f "$KL_CGROUP_ROOT/apps/uid_0/.kl_stuck"

# ---- migrate: 无 uid 组件时走根 cgroup；根 cgroup.procs 不可写 → 普通保护 ----
reset_all
rm -f "$KL_CGROUP_ROOT/cgroup.procs"
mkapp 2071 10430 /system/other/pid_2071
assert_status "migrate root not writable rc 1" 1 migrate_pids
assert_grep "migrate root not writable log" "cgroup $KL_CGROUP_ROOT/cgroup.procs not writable, plain protection only" "$KEEP_LOG"
assert_file_eq "migrate root not writable no writes" "$CG_WRITES" ""

# ---- migrate: 无 uid 组件 + 根 cgroup.procs 可写 → 成功 ----
reset_all
: > "$KL_CGROUP_ROOT/cgroup.procs"
mkapp 2081 10430 /system/other/pid_2081
assert_ok "migrate root success rc 0" migrate_pids
assert_grep "migrate root success write" "$KL_CGROUP_ROOT 2081" "$CG_WRITES"
assert_eq "migrate root success state" "/" "$(cat "$CG_STATE/2081")"
assert_grep "migrate root success log" "migrated pid 2081 -> /" "$KEEP_LOG"
assert_no_grep "migrate no-prefix does not write prefix file" "APP_UID" "$KEEP_LOG"
assert_file_exists "migrate no-prefix records app_uid" "$APP_UID_FILE"

# ---- release: 已在 uid_<uid> 不动 ----
reset_all
mkdir -p "$KL_CGROUP_ROOT/apps/uid_10430"
: > "$KL_CGROUP_ROOT/apps/uid_10430/cgroup.procs"
mkapp 2101 10430 /apps/uid_10430/pid_2101
assert_ok "release already in uid rc 0" release_app
assert_file_eq "release already in uid no writes" "$CG_WRITES" ""
assert_no_grep "release already in uid no released log" "released pid" "$KEEP_LOG"

# ---- release: 目标不可写 → 失败 ----
reset_all
mkdir -p "$KL_CGROUP_ROOT/apps/uid_10430"
: > "$KL_CGROUP_ROOT/apps/uid_10430/.keep"
mkapp 2111 10430 /apps/uid_0
assert_status "release not writable rc 1" 1 release_app
assert_grep "release not writable log" "release pid 2111 failed: $KL_CGROUP_ROOT/apps/uid_10430/cgroup.procs not writable" "$KEEP_LOG"
assert_file_eq "release not writable no writes" "$CG_WRITES" ""
: > "$KL_CGROUP_ROOT/apps/uid_10430/cgroup.procs"

# ---- release: 写入失败 ----
reset_all
mkdir -p "$KL_CGROUP_ROOT/apps/uid_10430"
: > "$KL_CGROUP_ROOT/apps/uid_10430/cgroup.procs"
: > "$KL_CGROUP_ROOT/apps/uid_10430/.kl_write_fail"
mkapp 2121 10430 /apps/uid_0
assert_status "release write fail rc 1" 1 release_app
assert_grep "release write fail log" "release pid 2121 failed: cannot write $KL_CGROUP_ROOT/apps/uid_10430/cgroup.procs" "$KEEP_LOG"
rm -f "$KL_CGROUP_ROOT/apps/uid_10430/.kl_write_fail"

# ---- release: 回读校验失败；失败时不删记录文件 ----
reset_all
mkdir -p "$KL_CGROUP_ROOT/apps/uid_10430"
: > "$KL_CGROUP_ROOT/apps/uid_10430/cgroup.procs"
: > "$KL_CGROUP_ROOT/apps/uid_10430/.kl_stuck"
printf '10430\n' > "$APP_UID_FILE"
printf '/apps\n' > "$CGROUP_PREFIX_FILE"
mkapp 2131 10430 /apps/uid_0
assert_status "release verify fail rc 1" 1 release_app
assert_grep "release verify fail log" "release pid 2131 verify failed: got /apps/uid_0" "$KEEP_LOG"
assert_file_exists "release verify fail keeps app_uid file" "$APP_UID_FILE"
assert_file_exists "release verify fail keeps prefix file" "$CGROUP_PREFIX_FILE"
rm -f "$KL_CGROUP_ROOT/apps/uid_10430/.kl_stuck"

# ---- release: 根 cgroup 使用保存的 prefix 迁回 ----
reset_all
mkdir -p "$KL_CGROUP_ROOT/apps/uid_10430"
: > "$KL_CGROUP_ROOT/apps/uid_10430/cgroup.procs"
printf '/apps\n' > "$CGROUP_PREFIX_FILE"
printf '10430\n' > "$APP_UID_FILE"
mkapp 2141 10430 /
assert_ok "release root with saved prefix rc 0" release_app
assert_grep "release root saved prefix write" "$KL_CGROUP_ROOT/apps/uid_10430 2141" "$CG_WRITES"
assert_eq "release root saved prefix state" "/apps/uid_10430" "$(cat "$CG_STATE/2141")"
assert_grep "release root saved prefix log" "released pid 2141 -> /apps/uid_10430" "$KEEP_LOG"
assert_file_missing "release success removes app_uid file" "$APP_UID_FILE"
assert_file_missing "release success removes prefix file" "$CGROUP_PREFIX_FILE"

# ---- release: 根 cgroup 无记录但 /apps 布局存在 → 推导 /apps ----
reset_all
mkdir -p "$KL_CGROUP_ROOT/apps/uid_10430"
: > "$KL_CGROUP_ROOT/apps/uid_10430/cgroup.procs"
mkapp 2151 10430 /
assert_ok "release root derived /apps rc 0" release_app
assert_grep "release root derived write" "$KL_CGROUP_ROOT/apps/uid_10430 2151" "$CG_WRITES"
assert_grep "release root derived log" "released pid 2151 -> /apps/uid_10430" "$KEEP_LOG"

# ---- release: 其他 cgroup 跳过 ----
reset_all
mkapp 2161 10430 /vendor/foo/pid_2161
assert_ok "release unknown cgroup rc 0" release_app
assert_file_eq "release unknown cgroup no writes" "$CG_WRITES" ""
assert_no_grep "release unknown cgroup no log" "released pid" "$KEEP_LOG"

# ---- release: app 已在 uid_0 且 prefix 为空时无记录也无 /apps → 不写入（无 uid 组件的 / 仍会尝试 /uid_） ----
reset_all
printf '10430\n' > "$APP_UID_FILE"
mkapp 2171 10430 /uid_0
mkdir -p "$KL_CGROUP_ROOT/uid_10430"
: > "$KL_CGROUP_ROOT/uid_10430/cgroup.procs"
assert_ok "release uid_0 without apps uses root-level uid dir" release_app
assert_grep "release root-level uid write" "$KL_CGROUP_ROOT/uid_10430 2171" "$CG_WRITES"
assert_grep "release root-level uid log" "released pid 2171 -> /uid_10430" "$KEEP_LOG"

# ---- unfreeze: 进程与父 cgroup.freeze 置 0 ----
reset_all
mkapp 2201 10430 /apps/uid_10430/pid_2201
mkdir -p "$KL_CGROUP_ROOT/apps/uid_10430/pid_2201"
printf '1\n' > "$KL_CGROUP_ROOT/apps/uid_10430/pid_2201/cgroup.freeze"
printf '1\n' > "$KL_CGROUP_ROOT/apps/uid_10430/cgroup.freeze"
UNFREEZE_CGROUP=1
assert_ok "unfreeze rc 0" unfreeze_processes
assert_file_eq "unfreeze child cgroup.freeze" "$KL_CGROUP_ROOT/apps/uid_10430/pid_2201/cgroup.freeze" "0"
assert_file_eq "unfreeze parent cgroup.freeze" "$KL_CGROUP_ROOT/apps/uid_10430/cgroup.freeze" "0"
printf '1\n' > "$KL_CGROUP_ROOT/apps/uid_10430/pid_2201/cgroup.freeze"
UNFREEZE_CGROUP=0
assert_ok "unfreeze disabled rc 0" unfreeze_processes
assert_file_eq "unfreeze disabled leaves file" "$KL_CGROUP_ROOT/apps/uid_10430/pid_2201/cgroup.freeze" "1"

# ---- release with MIGRATE=0 path (ensure release_app independent of MIGRATE var) ----
reset_all
mkdir -p "$KL_CGROUP_ROOT/apps/uid_10430"
: > "$KL_CGROUP_ROOT/apps/uid_10430/cgroup.procs"
mkapp 2211 10430 /apps/uid_0
MIGRATE_UID_CGROUP=0
assert_ok "release works with MIGRATE=0" release_app
assert_eq "release works state" "/apps/uid_10430" "$(cat "$CG_STATE/2211")"

finish
