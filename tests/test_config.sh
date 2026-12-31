#!/bin/sh
# tests/test_config.sh - config_load 行为
TEST_NAME=test_config
. "$(dirname "$0")/lib.sh"
new_sandbox
trap 'cleanup_sandbox' EXIT

MODDIR=$REPO_DIR
. "$REPO_DIR/common.sh"
CFG="$SANDBOX/cfg.sh"

reset_prev() {
    config_defaults
    printf 'ENABLED=1\nPKG=dsh.android.client\nINTERVAL=20\nOOM_ADJ=-1000\n' >"$CFG"
    config_load "$CFG" || true
}

# ---- 默认值 ----
config_defaults
assert_eq "default ENABLED" 1 "$ENABLED"
assert_eq "default PKG" dsh.android.client "$PKG"
assert_eq "default INTERVAL" 20 "$INTERVAL"
assert_eq "default OOM_ADJ" -1000 "$OOM_ADJ"
assert_eq "default DISABLE_PHANTOM_LIMIT" 1 "$DISABLE_PHANTOM_LIMIT"
assert_eq "default UNFREEZE_CGROUP" 1 "$UNFREEZE_CGROUP"
assert_eq "default MIGRATE_UID_CGROUP" 1 "$MIGRATE_UID_CGROUP"
assert_eq "default OPT_DISABLE_DOZE" 0 "$OPT_DISABLE_DOZE"
assert_eq "default OPT_GLOBAL_POWER" 0 "$OPT_GLOBAL_POWER"
assert_eq "default OPT_LOGCAT" 1 "$OPT_LOGCAT"
assert_no_grep "config.sh has no BASE key" '^[[:space:]]*BASE=' "$REPO_DIR/config.sh"
assert_no_grep "README/config no BASE key in repo config" '^[[:space:]]*BASE=' "$REPO_DIR/config.sh"

# ---- 有效覆盖（全部键） ----
cat >"$CFG" <<'EOF'
ENABLED=0
PKG=com.example.my_app
INTERVAL=5
OOM_ADJ=1000
DISABLE_PHANTOM_LIMIT=0
UNFREEZE_CGROUP=0
MIGRATE_UID_CGROUP=0
OPT_DISABLE_DOZE=1
OPT_GLOBAL_POWER=1
OPT_LOGCAT=0
EOF
assert_ok "full valid config loads" config_load "$CFG"
assert_eq "override ENABLED" 0 "$ENABLED"
assert_eq "override PKG" com.example.my_app "$PKG"
assert_eq "override INTERVAL" 5 "$INTERVAL"
assert_eq "override OOM_ADJ" 1000 "$OOM_ADJ"
assert_eq "override DISABLE_PHANTOM_LIMIT" 0 "$DISABLE_PHANTOM_LIMIT"
assert_eq "override UNFREEZE_CGROUP" 0 "$UNFREEZE_CGROUP"
assert_eq "override MIGRATE_UID_CGROUP" 0 "$MIGRATE_UID_CGROUP"
assert_eq "override OPT_DISABLE_DOZE" 1 "$OPT_DISABLE_DOZE"
assert_eq "override OPT_GLOBAL_POWER" 1 "$OPT_GLOBAL_POWER"
assert_eq "override OPT_LOGCAT" 0 "$OPT_LOGCAT"

# ---- 缺失文件：失败且不改当前配置 ----
config_defaults
ENABLED=0
PKG=custom.pkg
INTERVAL=33
_err=$(config_load "$SANDBOX/does-not-exist.sh" 2>&1)
_rc=$?
assert_eq "missing file rc 1" 1 "$_rc"
assert_contains "missing file stderr" "config_load: cannot read" "$_err"
assert_eq "missing file keeps ENABLED" 0 "$ENABLED"
assert_eq "missing file keeps PKG" custom.pkg "$PKG"
assert_eq "missing file keeps INTERVAL" 33 "$INTERVAL"

# ---- 最小配置：未指定键回默认 ----
config_defaults
ENABLED=0
PKG=foo.bar
INTERVAL=30
OOM_ADJ=5
printf 'ENABLED=1\n' >"$CFG"
assert_ok "minimal config loads" config_load "$CFG"
assert_eq "minimal ENABLED" 1 "$ENABLED"
assert_eq "minimal PKG default" dsh.android.client "$PKG"
assert_eq "minimal INTERVAL default" 20 "$INTERVAL"
assert_eq "minimal OOM_ADJ default" -1000 "$OOM_ADJ"
assert_eq "minimal MIGRATE default" 1 "$MIGRATE_UID_CGROUP"

# ---- 注释 / 引号 / 行内注释 / 未知键 / CRLF ----
cat >"$CFG" <<'EOF'
# full-line comment

ENABLED = 0  # inline comment
PKG="com.example.app"   # quoted value
INTERVAL='30' # single quoted
OOM_ADJ = -500
UNKNOWN_KEY=1
BASE=/data/local/evil
FGS_COOLDOWN=5
FORCE_FGS=1
EOF
printf 'OPT_LOGCAT=0\r\n' >>"$CFG"
assert_ok "comments/quotes/unknown keys load" config_load "$CFG"
assert_eq "comment ENABLED" 0 "$ENABLED"
assert_eq "quoted PKG" com.example.app "$PKG"
assert_eq "single quoted INTERVAL" 30 "$INTERVAL"
assert_eq "OOM_ADJ with spaces" -500 "$OOM_ADJ"
assert_eq "unknown key ignored OPT_LOGCAT" 0 "$OPT_LOGCAT"
assert_eq "BASE key does not override path" "$KL_BASE" "$BASE"
assert_eq "unknown keys leave defaults" 1 "$DISABLE_PHANTOM_LIMIT"

# ---- 非法 INTERVAL ----
for bad in 4 3601 abc 020 5.5 -5; do
    reset_prev
    printf 'INTERVAL=%s\n' "$bad" >"$CFG"
    _err=$(config_load "$CFG" 2>&1)
    _rc=$?
    assert_eq "INTERVAL=$bad rejected" 1 "$_rc"
    assert_contains "INTERVAL=$bad message" "invalid INTERVAL=" "$_err"
    assert_eq "INTERVAL=$bad keeps old" 20 "$INTERVAL"
done
for good in 5 3600 20 007x; do
    reset_prev
    if [ "$good" = "007x" ]; then
        printf 'INTERVAL=%s\n' "$good" >"$CFG"
        assert_fail "INTERVAL=$good rejected" config_load "$CFG"
        continue
    fi
    printf 'INTERVAL=%s\n' "$good" >"$CFG"
    assert_ok "INTERVAL=$good accepted" config_load "$CFG"
    assert_eq "INTERVAL=$good value" "$good" "$INTERVAL"
done

# ---- 非法开关 ----
for kv in ENABLED=2 DISABLE_PHANTOM_LIMIT=2 UNFREEZE_CGROUP=x MIGRATE_UID_CGROUP=yes OPT_DISABLE_DOZE=2 OPT_GLOBAL_POWER=-1 OPT_LOGCAT=true; do
    reset_prev
    printf '%s\n' "$kv" >"$CFG"
    _err=$(config_load "$CFG" 2>&1)
    _rc=$?
    assert_eq "switch $kv rejected" 1 "$_rc"
    assert_contains "switch $kv message" "invalid " "$_err"
done

# ---- 非法 PKG ----
for bad in dsh 1abc.x dsh.android-client dsh..x .x.y x.y. "dsh android.x" "dsh.x/y" ""; do
    reset_prev
    printf 'PKG=%s\n' "$bad" >"$CFG"
    _err=$(config_load "$CFG" 2>&1)
    _rc=$?
    assert_eq "PKG=[$bad] rejected" 1 "$_rc"
    assert_contains "PKG=[$bad] message" "invalid PKG=" "$_err"
done
reset_prev
printf 'PKG=com.example_1.app\n' >"$CFG"
assert_ok "PKG valid underscores" config_load "$CFG"
assert_eq "PKG underscore value" com.example_1.app "$PKG"
reset_prev
printf 'PKG=dsh.android.client\n' >"$CFG"
assert_ok "PKG valid default" config_load "$CFG"

# ---- 非法 OOM_ADJ ----
for bad in -1001 1001 1.5 abc - 000; do
    reset_prev
    printf 'OOM_ADJ=%s\n' "$bad" >"$CFG"
    _err=$(config_load "$CFG" 2>&1)
    _rc=$?
    assert_eq "OOM_ADJ=$bad rejected" 1 "$_rc"
    assert_contains "OOM_ADJ=$bad message" "invalid OOM_ADJ=" "$_err"
done
reset_prev
printf 'OOM_ADJ=-1000\n' >"$CFG"
assert_ok "OOM_ADJ -1000 accepted" config_load "$CFG"
reset_prev
printf 'OOM_ADJ=1000\n' >"$CFG"
assert_ok "OOM_ADJ 1000 accepted" config_load "$CFG"

# ---- 畸形行 / 坏键 ----
reset_prev
printf 'ENABLED\n' >"$CFG"
_err=$(config_load "$CFG" 2>&1)
_rc=$?
assert_eq "malformed line rejected" 1 "$_rc"
assert_contains "malformed line message" "malformed" "$_err"
reset_prev
printf 'BAD KEY=1\n' >"$CFG"
_err=$(config_load "$CFG" 2>&1)
_rc=$?
assert_eq "bad key rejected" 1 "$_rc"
assert_contains "bad key message" "bad key" "$_err"
reset_prev
printf '=1\n' >"$CFG"
assert_fail "empty key rejected" config_load "$CFG"

# ---- 失败不提交部分修改（保留上一份有效值） ----
config_defaults
cat >"$CFG" <<'EOF'
ENABLED=0
PKG=com.prev.app
INTERVAL=40
OOM_ADJ=-200
DISABLE_PHANTOM_LIMIT=0
UNFREEZE_CGROUP=0
MIGRATE_UID_CGROUP=0
OPT_DISABLE_DOZE=1
OPT_GLOBAL_POWER=1
OPT_LOGCAT=0
EOF
assert_ok "previous valid config loaded" config_load "$CFG"
cat >"$CFG" <<'EOF'
ENABLED=1
PKG=com.new.app
INTERVAL=3600
OOM_ADJ=500
OPT_LOGCAT=1
INTERVAL=2
EOF
_err=$(config_load "$CFG" 2>&1)
_rc=$?
assert_eq "partial bad config rejected" 1 "$_rc"
assert_eq "partial keeps ENABLED" 0 "$ENABLED"
assert_eq "partial keeps PKG" com.prev.app "$PKG"
assert_eq "partial keeps INTERVAL" 40 "$INTERVAL"
assert_eq "partial keeps OOM_ADJ" -200 "$OOM_ADJ"
assert_eq "partial keeps OPT_LOGCAT" 0 "$OPT_LOGCAT"
assert_eq "partial keeps MIGRATE" 0 "$MIGRATE_UID_CGROUP"

# ---- 非法文件后仍可再次加载有效配置 ----
printf 'ENABLED=1\nPKG=com.again.app\n' >"$CFG"
assert_ok "recover after failure" config_load "$CFG"
assert_eq "recover ENABLED" 1 "$ENABLED"
assert_eq "recover PKG" com.again.app "$PKG"

finish
