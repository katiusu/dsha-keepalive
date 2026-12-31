#!/bin/sh
# tests/test_policy.sh - appops / standby / Doze / 自适应省电 / phantom 策略与恢复
TEST_NAME=test_policy
. "$(dirname "$0")/lib.sh"
new_sandbox
trap 'cleanup_sandbox' EXIT
install_core_mocks
. "$REPO_DIR/common.sh"

PKG=dsh.android.client
config_defaults

clean_all() {
    rm -f "$MOCK_STATE"/* 2>/dev/null
    rm -f "$KEEP_LOG" "$APP_UID_FILE" "$CGROUP_PREFIX_FILE" "$ORIG_STANDBY_FILE" "$ORIG_POWER_FILE" "$DOZE_MARKER" "$PAUSED_FILE" 2>/dev/null
    : > "$KEEP_LOG"
    : > "$MOCK_LOG"
}

# ---- appop_mode 各种输出形态 ----
clean_all
printf 'RUN_IN_BACKGROUND: allow; time=+1s ago\n' > "$MOCK_STATE/appops_raw_RUN_IN_BACKGROUND"
assert_eq "appop_mode explicit allow" "allow" "$(appop_mode RUN_IN_BACKGROUND)"
printf 'RUN_IN_BACKGROUND: ignore\n' > "$MOCK_STATE/appops_raw_RUN_IN_BACKGROUND"
assert_eq "appop_mode explicit ignore" "ignore" "$(appop_mode RUN_IN_BACKGROUND)"
printf 'RUN_IN_BACKGROUND: deny;\n' > "$MOCK_STATE/appops_raw_RUN_IN_BACKGROUND"
assert_eq "appop_mode deny with semicolon" "deny" "$(appop_mode RUN_IN_BACKGROUND)"
printf 'RUN_IN_BACKGROUND: foreground\n' > "$MOCK_STATE/appops_raw_RUN_IN_BACKGROUND"
assert_eq "appop_mode foreground" "foreground" "$(appop_mode RUN_IN_BACKGROUND)"
printf 'No operations.\nDefault mode: default\n' > "$MOCK_STATE/appops_raw_RUN_IN_BACKGROUND"
assert_eq "appop_mode Default mode line" "default" "$(appop_mode RUN_IN_BACKGROUND)"
printf 'Default mode: foreground\n' > "$MOCK_STATE/appops_raw_RUN_IN_BACKGROUND"
assert_eq "appop_mode Default mode foreground" "foreground" "$(appop_mode RUN_IN_BACKGROUND)"
: > "$MOCK_STATE/appops_raw_RUN_IN_BACKGROUND"
assert_eq "appop_mode empty output unknown" "unknown" "$(appop_mode RUN_IN_BACKGROUND)"
printf 'garbage without modes\n' > "$MOCK_STATE/appops_raw_RUN_IN_BACKGROUND"
assert_eq "appop_mode unparsable unknown" "unknown" "$(appop_mode RUN_IN_BACKGROUND)"
rm -f "$MOCK_STATE/appops_raw_RUN_IN_BACKGROUND"
assert_eq "appop_mode mock default output" "default" "$(appop_mode RUN_IN_BACKGROUND)"
mkdir -p "$SANDBOX/failbin"
printf '#!/bin/sh\nexit 1\n' > "$SANDBOX/failbin/cmd"
chmod 0755 "$SANDBOX/failbin/cmd"
_saved_path=$PATH
PATH="$SANDBOX/failbin:$PATH"
assert_status "appop_mode cmd failure rc 1" 1 appop_mode RUN_IN_BACKGROUND
PATH=$_saved_path

# ---- bucket 名称/解析/read_global_power ----
assert_eq "bucket name 5" "exempted" "$(_kl_bucket_name 5)"
assert_eq "bucket name 10" "active" "$(_kl_bucket_name 10)"
assert_eq "bucket name 20" "working_set" "$(_kl_bucket_name 20)"
assert_eq "bucket name 30" "frequent" "$(_kl_bucket_name 30)"
assert_eq "bucket name 40" "rare" "$(_kl_bucket_name 40)"
assert_eq "bucket name 45" "restricted" "$(_kl_bucket_name 45)"
assert_eq "bucket name 50" "never" "$(_kl_bucket_name 50)"
assert_eq "bucket name unknown empty" "" "$(_kl_bucket_name 99)"

clean_all
printf '40\n' > "$MOCK_STATE/bucket"
assert_eq "standby_bucket numeric" "40" "$(standby_bucket)"
printf 'Bucket: 30 (frequent)\n' > "$MOCK_STATE/bucket"
assert_eq "standby_bucket parses first number" "30" "$(standby_bucket)"
printf 'abc\n' > "$MOCK_STATE/bucket"
assert_status "standby_bucket non-numeric rc 1" 1 standby_bucket
rm -f "$MOCK_STATE/bucket"
assert_status "standby_bucket missing output rc 1" 1 standby_bucket

printf 'Battery saver state machine:\n  adaptive=false\n  other=1\n' > "$MOCK_STATE/dumpsys_power"
assert_eq "read_global_power false" "false" "$(read_global_power)"
printf '  adaptive=true\n' > "$MOCK_STATE/dumpsys_power"
assert_eq "read_global_power true" "true" "$(read_global_power)"
printf 'Battery saver state machine:\n  enabled=false\n' > "$MOCK_STATE/dumpsys_power"
assert_eq "read_global_power missing line empty" "" "$(read_global_power)"
rm -f "$MOCK_STATE/dumpsys_power"
assert_eq "read_global_power no dumpsys empty" "" "$(read_global_power)"

# ---- ensure_standby ----
clean_all
printf '5\n' > "$MOCK_STATE/bucket"
assert_ok "ensure_standby bucket 5 rc 0" ensure_standby
assert_no_grep "ensure_standby bucket 5 no set" "^am set-standby-bucket" "$MOCK_LOG"
assert_file_missing "ensure_standby bucket 5 no orig file" "$ORIG_STANDBY_FILE"
printf '10\n' > "$MOCK_STATE/bucket"
assert_ok "ensure_standby bucket 10 rc 0" ensure_standby
assert_no_grep "ensure_standby bucket 10 no set" "^am set-standby-bucket" "$MOCK_LOG"
assert_file_missing "ensure_standby bucket 10 no orig file" "$ORIG_STANDBY_FILE"

printf '20\n' > "$MOCK_STATE/bucket"
assert_ok "ensure_standby bucket 20 rc 0" ensure_standby
assert_grep "ensure_standby 20 set active" "^am set-standby-bucket dsh.android.client active$" "$MOCK_LOG"
assert_file_eq "ensure_standby 20 records working_set" "$ORIG_STANDBY_FILE" "working_set"
assert_file_eq "ensure_standby 20 bucket becomes active(10)" "$MOCK_STATE/bucket" "10"
assert_grep "ensure_standby 20 log" "standby bucket 20 (working_set) -> active" "$KEEP_LOG"

# 已有原始记录时不覆盖
printf 'rare\n' > "$ORIG_STANDBY_FILE"
printf '30\n' > "$MOCK_STATE/bucket"
reset_mock_log
assert_ok "ensure_standby bucket 30 with existing orig" ensure_standby
assert_file_eq "ensure_standby preserves original record" "$ORIG_STANDBY_FILE" "rare"
assert_grep "ensure_standby 30 logs" "standby bucket 30 (frequent) -> active" "$KEEP_LOG"

# 从未知 bucket 跳过
clean_all
printf '99\n' > "$MOCK_STATE/bucket"
assert_ok "ensure_standby unknown rc 0" ensure_standby
assert_no_grep "ensure_standby unknown no set" "^am set-standby-bucket" "$MOCK_LOG"
assert_file_missing "ensure_standby unknown no orig" "$ORIG_STANDBY_FILE"
assert_grep "ensure_standby unknown log" "standby bucket 99 unknown, skip" "$KEEP_LOG"

# am get 失败跳过
clean_all
assert_ok "ensure_standby no bucket rc 0" ensure_standby
assert_no_grep "ensure_standby no bucket no set" "^am set-standby-bucket" "$MOCK_LOG"

# ---- restore_standby ----
clean_all
printf 'rare\n' > "$ORIG_STANDBY_FILE"
printf '10\n' > "$MOCK_STATE/bucket"
assert_ok "restore_standby rare rc 0" restore_standby
assert_grep "restore_standby rare set" "^am set-standby-bucket dsh.android.client rare$" "$MOCK_LOG"
assert_file_eq "restore_standby rare bucket" "$MOCK_STATE/bucket" "40"
assert_file_missing "restore_standby removes orig" "$ORIG_STANDBY_FILE"
assert_grep "restore_standby rare log" "standby bucket restored to rare" "$KEEP_LOG"

clean_all
printf 'active\n' > "$ORIG_STANDBY_FILE"
reset_mock_log
assert_ok "restore_standby active rc 0" restore_standby
assert_grep "restore_standby active set" "^am set-standby-bucket dsh.android.client active$" "$MOCK_LOG"
assert_file_eq "restore_standby active bucket" "$MOCK_STATE/bucket" "10"
assert_grep "restore_standby active log" "standby bucket restored to active" "$KEEP_LOG"

clean_all
printf 'never\n' > "$ORIG_STANDBY_FILE"
reset_mock_log
assert_ok "restore_standby never rc 0" restore_standby
assert_no_grep "restore_standby never no set" "^am set-standby-bucket" "$MOCK_LOG"
assert_file_missing "restore_standby never removes orig" "$ORIG_STANDBY_FILE"
assert_grep "restore_standby never log" "standby bucket original was never; not restorable, skip" "$KEEP_LOG"

clean_all
printf 'bogus\n' > "$ORIG_STANDBY_FILE"
reset_mock_log
assert_ok "restore_standby bogus rc 0" restore_standby
assert_no_grep "restore_standby bogus no set" "^am set-standby-bucket" "$MOCK_LOG"
assert_file_missing "restore_standby bogus removes orig" "$ORIG_STANDBY_FILE"
assert_grep "restore_standby bogus log" "standby bucket original 'bogus' unknown, skip" "$KEEP_LOG"

clean_all
reset_mock_log
assert_ok "restore_standby no orig rc 0" restore_standby
assert_no_grep "restore_standby no orig no set" "^am set-standby-bucket" "$MOCK_LOG"

# ---- phantom_ensure / phantom_restore ----
clean_all
DISABLE_PHANTOM_LIMIT=1
assert_ok "phantom_ensure rc 0" phantom_ensure
assert_file_eq "phantom sets max_phantom_processes" "$MOCK_STATE/dc_max_phantom_processes" "2147483647"
assert_file_eq "phantom sets monitor false" "$MOCK_STATE/set_settings_enable_monitor_phantom_procs" "false"
assert_grep "phantom put call" "^device_config put activity_manager max_phantom_processes 2147483647$" "$MOCK_LOG"
assert_grep "phantom settings put call" "^settings put global settings_enable_monitor_phantom_procs false$" "$MOCK_LOG"
assert_grep "phantom cleared log" "phantom limit cleared (max_phantom_processes was null, monitor was null)" "$KEEP_LOG"
assert_count_eq "phantom cleared logged once" "phantom limit cleared" "$KEEP_LOG" 1
reset_mock_log
assert_ok "phantom_ensure compliant rc 0" phantom_ensure
assert_no_grep "phantom compliant no put" "^device_config put" "$MOCK_LOG"
assert_no_grep "phantom compliant no settings put" "^settings put" "$MOCK_LOG"
assert_count_eq "phantom cleared log still once" "phantom limit cleared" "$KEEP_LOG" 1

# 失败路径（写入被忽略 → 回读不达标）
clean_all
DISABLE_PHANTOM_LIMIT=1
printf 'true\n' > "$MOCK_STATE/set_settings_enable_monitor_phantom_procs"
: > "$MOCK_STATE/dc_put_ignore"
: > "$MOCK_STATE/settings_put_ignore"
assert_ok "phantom failure rc 0" phantom_ensure
assert_file_missing "phantom failure dc still missing" "$MOCK_STATE/dc_max_phantom_processes"
assert_grep "phantom failure attempted put" "^device_config put" "$MOCK_LOG"
assert_grep "phantom failure log" "phantom override failed (max=null monitor=true)" "$KEEP_LOG"
assert_no_grep "phantom failure no cleared log" "phantom limit cleared" "$KEEP_LOG"

# 关闭时不动
clean_all
DISABLE_PHANTOM_LIMIT=0
assert_ok "phantom disabled rc 0" phantom_ensure
assert_no_grep "phantom disabled no calls" "^device_config\|^settings" "$MOCK_LOG"
assert_file_missing "phantom disabled no files" "$MOCK_STATE/dc_max_phantom_processes"

# phantom_restore
clean_all
printf '2147483647\n' > "$MOCK_STATE/dc_max_phantom_processes"
printf 'false\n' > "$MOCK_STATE/set_settings_enable_monitor_phantom_procs"
assert_ok "phantom_restore rc 0" phantom_restore
assert_file_missing "phantom_restore deletes dc" "$MOCK_STATE/dc_max_phantom_processes"
assert_file_missing "phantom_restore deletes setting" "$MOCK_STATE/set_settings_enable_monitor_phantom_procs"
assert_grep "phantom_restore delete call" "^device_config delete activity_manager max_phantom_processes$" "$MOCK_LOG"
assert_grep "phantom_restore settings delete" "^settings delete global settings_enable_monitor_phantom_procs$" "$MOCK_LOG"
assert_grep "phantom_restore log" "phantom overrides removed" "$KEEP_LOG"

# ---- Doze ----
clean_all
DISABLE_PHANTOM_LIMIT=1
assert_ok "doze_disable rc 0" doze_disable
assert_file_exists "doze_disable creates marker" "$DOZE_MARKER"
assert_grep "doze_disable calls deviceidle disable" "^dumpsys deviceidle disable$" "$MOCK_LOG"
assert_grep "doze_disable log" "doze disabled (OPT_DISABLE_DOZE=1)" "$KEEP_LOG"
assert_count_eq "doze_disable log once" "doze disabled (OPT_DISABLE_DOZE=1)" "$KEEP_LOG" 1
reset_mock_log
assert_ok "doze_disable second rc 0" doze_disable
assert_count_eq "doze_disable log still once" "doze disabled (OPT_DISABLE_DOZE=1)" "$KEEP_LOG" 1
assert_grep "doze_disable still calls disable" "^dumpsys deviceidle disable$" "$MOCK_LOG"
assert_ok "doze_restore rc 0" doze_restore
assert_file_missing "doze_restore removes marker" "$DOZE_MARKER"
assert_grep "doze_restore calls enable" "^dumpsys deviceidle enable$" "$MOCK_LOG"
assert_grep "doze_restore log" "doze re-enabled" "$KEEP_LOG"
assert_count_eq "doze_restore log once" "doze re-enabled" "$KEEP_LOG" 1
reset_mock_log
assert_ok "doze_restore second rc 0" doze_restore
assert_count_eq "doze_restore no marker no extra enable" "dumpsys deviceidle enable" "$MOCK_LOG" 0

# ---- 全局自适应省电 ----
clean_all
OPT_GLOBAL_POWER=1
printf 'Battery saver state machine:\n  adaptive=true\n' > "$MOCK_STATE/dumpsys_power"
assert_ok "global_power_disable rc 0" global_power_disable
assert_file_eq "global_power records original true" "$ORIG_POWER_FILE" "true"
assert_grep "global_power set false" "^cmd power set-adaptive-power-saver-enabled false$" "$MOCK_LOG"
assert_file_eq "global_power mock adaptive false" "$MOCK_STATE/adaptive" "false"
assert_grep "global_power disabled log" "global adaptive power saver disabled (original true)" "$KEEP_LOG"
assert_count_eq "global_power disabled log once" "global adaptive power saver disabled" "$KEEP_LOG" 1
reset_mock_log
printf '  adaptive=true\n' > "$MOCK_STATE/dumpsys_power"
assert_ok "global_power_disable second rc 0" global_power_disable
assert_file_eq "global_power keeps original record" "$ORIG_POWER_FILE" "true"
assert_grep "global_power second set false" "^cmd power set-adaptive-power-saver-enabled false$" "$MOCK_LOG"
assert_count_eq "global_power disabled log still once" "global adaptive power saver disabled" "$KEEP_LOG" 1
assert_ok "global_power_restore rc 0" global_power_restore
assert_file_missing "global_power_restore removes orig" "$ORIG_POWER_FILE"
assert_grep "global_power_restore set true" "^cmd power set-adaptive-power-saver-enabled true$" "$MOCK_LOG"
assert_file_eq "global_power_restore mock adaptive true" "$MOCK_STATE/adaptive" "true"
assert_grep "global_power_restore log" "global adaptive power saver restored to true" "$KEEP_LOG"

# cmd 失败
clean_all
OPT_GLOBAL_POWER=1
printf '  adaptive=true\n' > "$MOCK_STATE/dumpsys_power"
: > "$MOCK_STATE/power_set_fail"
assert_ok "global_power disable cmd fail rc 0" global_power_disable
assert_file_eq "global_power cmd fail still records orig" "$ORIG_POWER_FILE" "true"
assert_grep "global_power cmd fail log" "cmd power set-adaptive-power-saver-enabled false failed" "$KEEP_LOG"

# 原值无效
clean_all
printf 'weird\n' > "$ORIG_POWER_FILE"
assert_ok "global_power invalid restore rc 0" global_power_restore
assert_file_missing "global_power invalid restore removes orig" "$ORIG_POWER_FILE"
assert_no_grep "global_power invalid restore no cmd" "^cmd power" "$MOCK_LOG"
assert_grep "global_power invalid restore log" "adaptive power original 'weird' invalid, skip restore" "$KEEP_LOG"

# 读不到原值跳过
clean_all
OPT_GLOBAL_POWER=1
assert_ok "global_power unreadable rc 0" global_power_disable
assert_file_missing "global_power unreadable no orig" "$ORIG_POWER_FILE"
assert_no_grep "global_power unreadable no cmd" "^cmd power" "$MOCK_LOG"
assert_grep "global_power unreadable log" "adaptive power saver: cannot read original value, skip global disable" "$KEEP_LOG"

# 无记录 restore 不动作
clean_all
assert_ok "global_power restore no orig rc 0" global_power_restore
assert_no_grep "global_power restore no orig no cmd" "^cmd power" "$MOCK_LOG"
assert_file_missing "global_power restore no orig no log" "$ORIG_POWER_FILE"

# ---- apply_policy: 4 appops + Doze 白名单 + standby（全局开关关） ----
clean_all
OPT_GLOBAL_POWER=0
OPT_DISABLE_DOZE=0
DISABLE_PHANTOM_LIMIT=0
printf '40\n' > "$MOCK_STATE/bucket"
printf '  adaptive=false\n' > "$MOCK_STATE/dumpsys_power"
assert_ok "apply_policy rc 0" apply_policy
for _op in RUN_IN_BACKGROUND RUN_ANY_IN_BACKGROUND START_FOREGROUND WAKE_LOCK; do
    assert_grep "apply_policy appops set $_op" "^cmd appops set dsh.android.client $_op allow$" "$MOCK_LOG"
    assert_file_eq "apply_policy appop state $_op" "$MOCK_STATE/appops_$_op" "$_op: allow"
done
assert_grep "apply_policy whitelist add" "^dumpsys deviceidle whitelist +dsh.android.client$" "$MOCK_LOG"
assert_grep "apply_policy whitelist stored" "dsh.android.client" "$MOCK_STATE/doze_whitelist"
assert_grep "apply_policy standby set active" "^am set-standby-bucket dsh.android.client active$" "$MOCK_LOG"
assert_file_eq "apply_policy standby orig rare" "$ORIG_STANDBY_FILE" "rare"
assert_file_eq "apply_policy standby state 10" "$MOCK_STATE/bucket" "10"
assert_no_grep "apply_policy no global power cmd when off" "^cmd power" "$MOCK_LOG"
assert_file_missing "apply_policy no doze marker when off" "$DOZE_MARKER"
assert_grep "apply_policy log" "policy applied" "$KEEP_LOG"
assert_grep "apply_policy standby log" "standby bucket 40 (rare) -> active" "$KEEP_LOG"

# ---- apply_policy: 全局自适应省电 + Doze 开；bucket 已达标不动 ----
clean_all
OPT_GLOBAL_POWER=1
OPT_DISABLE_DOZE=1
DISABLE_PHANTOM_LIMIT=0
printf '10\n' > "$MOCK_STATE/bucket"
printf '  adaptive=true\n' > "$MOCK_STATE/dumpsys_power"
assert_ok "apply_policy global+doze rc 0" apply_policy
assert_grep "apply_policy global set false" "^cmd power set-adaptive-power-saver-enabled false$" "$MOCK_LOG"
assert_file_eq "apply_policy global orig true" "$ORIG_POWER_FILE" "true"
assert_file_eq "apply_policy global state false" "$MOCK_STATE/adaptive" "false"
assert_file_exists "apply_policy doze marker" "$DOZE_MARKER"
assert_grep "apply_policy doze disable" "^dumpsys deviceidle disable$" "$MOCK_LOG"
assert_no_grep "apply_policy bucket 10 no standby set" "^am set-standby-bucket" "$MOCK_LOG"
assert_file_missing "apply_policy bucket 10 no orig" "$ORIG_STANDBY_FILE"
assert_grep "apply_policy log 2" "policy applied" "$KEEP_LOG"

# ---- apply_policy: 自适应省电读不到原值时跳过，不阻塞策略 ----
clean_all
OPT_GLOBAL_POWER=1
OPT_DISABLE_DOZE=0
printf '5\n' > "$MOCK_STATE/bucket"
assert_ok "apply_policy power unreadable rc 0" apply_policy
assert_no_grep "apply_policy power unreadable no cmd" "^cmd power" "$MOCK_LOG"
assert_file_missing "apply_policy power unreadable no orig" "$ORIG_POWER_FILE"
assert_grep "apply_policy power unreadable still applied" "policy applied" "$KEEP_LOG"

# ---- restore_control ----
clean_all
printf 'rare\n' > "$ORIG_STANDBY_FILE"
printf 'true\n' > "$ORIG_POWER_FILE"
: > "$DOZE_MARKER"
printf '10\n' > "$MOCK_STATE/bucket"
assert_ok "restore_control rc 0" restore_control
assert_grep "restore_control standby" "^am set-standby-bucket dsh.android.client rare$" "$MOCK_LOG"
assert_grep "restore_control power" "^cmd power set-adaptive-power-saver-enabled true$" "$MOCK_LOG"
assert_grep "restore_control doze" "^dumpsys deviceidle enable$" "$MOCK_LOG"
assert_file_missing "restore_control removes standby orig" "$ORIG_STANDBY_FILE"
assert_file_missing "restore_control removes power orig" "$ORIG_POWER_FILE"
assert_file_missing "restore_control removes doze marker" "$DOZE_MARKER"
assert_grep "restore_control standby log" "standby bucket restored to rare" "$KEEP_LOG"
assert_grep "restore_control power log" "global adaptive power saver restored to true" "$KEEP_LOG"
assert_grep "restore_control doze log" "doze re-enabled" "$KEEP_LOG"
assert_file_eq "restore_control bucket state 40" "$MOCK_STATE/bucket" "40"

clean_all
assert_ok "restore_control no state rc 0" restore_control
assert_file_eq "restore_control no state no mock calls" "$MOCK_LOG" ""
assert_no_grep "restore_control no state no doze log" "doze re-enabled" "$KEEP_LOG"

# ---- check_policy_drift ----
clean_all
OPT_GLOBAL_POWER=0
OPT_DISABLE_DOZE=0
printf 'RUN_IN_BACKGROUND: ignore; time=+3s ago\n' > "$MOCK_STATE/appops_raw_RUN_IN_BACKGROUND"
printf 'RUN_ANY_IN_BACKGROUND: allow\n' > "$MOCK_STATE/appops_raw_RUN_ANY_IN_BACKGROUND"
printf 'Default mode: foreground\n' > "$MOCK_STATE/appops_raw_START_FOREGROUND"
: > "$MOCK_STATE/appops_raw_WAKE_LOCK"
printf '40\n' > "$MOCK_STATE/bucket"
assert_ok "check_policy_drift rc 0" check_policy_drift
assert_grep "drift fixes ignore" "^cmd appops set dsh.android.client RUN_IN_BACKGROUND allow$" "$MOCK_LOG"
assert_grep "drift fixes foreground" "^cmd appops set dsh.android.client START_FOREGROUND allow$" "$MOCK_LOG"
assert_no_grep "drift leaves allow untouched" "appops set dsh.android.client RUN_ANY_IN_BACKGROUND" "$MOCK_LOG"
assert_no_grep "drift skips unknown" "appops set dsh.android.client WAKE_LOCK" "$MOCK_LOG"
assert_grep "drift log ignore" "appop RUN_IN_BACKGROUND was ignore -> allow" "$KEEP_LOG"
assert_grep "drift log foreground" "appop START_FOREGROUND was foreground -> allow" "$KEEP_LOG"
assert_grep "drift standby set active" "^am set-standby-bucket dsh.android.client active$" "$MOCK_LOG"
assert_file_eq "drift standby orig rare" "$ORIG_STANDBY_FILE" "rare"
assert_grep "drift standby log" "standby bucket 40 (rare) -> active" "$KEEP_LOG"

clean_all
printf 'RUN_IN_BACKGROUND: allow\n' > "$MOCK_STATE/appops_RUN_IN_BACKGROUND"
printf 'RUN_ANY_IN_BACKGROUND: allow\n' > "$MOCK_STATE/appops_RUN_ANY_IN_BACKGROUND"
printf 'START_FOREGROUND: allow\n' > "$MOCK_STATE/appops_START_FOREGROUND"
printf 'WAKE_LOCK: allow\n' > "$MOCK_STATE/appops_WAKE_LOCK"
printf '10\n' > "$MOCK_STATE/bucket"
assert_ok "check_policy_drift compliant rc 0" check_policy_drift
assert_no_grep "drift compliant no appops set" "^cmd appops set" "$MOCK_LOG"
assert_no_grep "drift compliant no standby set" "^am set-standby-bucket" "$MOCK_LOG"
assert_no_grep "drift compliant no drift log" "appop .* -> allow" "$KEEP_LOG"
assert_file_missing "drift compliant no orig standby" "$ORIG_STANDBY_FILE"

# ---- restore_all ----
clean_all
printf 'rare\n' > "$ORIG_STANDBY_FILE"
printf 'true\n' > "$ORIG_POWER_FILE"
: > "$DOZE_MARKER"
printf '2147483647\n' > "$MOCK_STATE/dc_max_phantom_processes"
printf 'false\n' > "$MOCK_STATE/set_settings_enable_monitor_phantom_procs"
for _op in RUN_IN_BACKGROUND RUN_ANY_IN_BACKGROUND START_FOREGROUND WAKE_LOCK; do
    printf '%s: allow\n' "$_op" > "$MOCK_STATE/appops_$_op"
done
printf 'dsh.android.client\n' > "$MOCK_STATE/doze_whitelist"
assert_ok "restore_all rc 0" restore_all
for _op in RUN_IN_BACKGROUND RUN_ANY_IN_BACKGROUND START_FOREGROUND WAKE_LOCK; do
    assert_grep "restore_all appops default $_op" "^cmd appops set dsh.android.client $_op default$" "$MOCK_LOG"
    assert_file_eq "restore_all appops state $_op" "$MOCK_STATE/appops_$_op" "$_op: default"
done
assert_grep "restore_all whitelist remove" "^dumpsys deviceidle whitelist -dsh.android.client$" "$MOCK_LOG"
assert_no_grep "restore_all whitelist content cleared" "dsh.android.client" "$MOCK_STATE/doze_whitelist"
assert_file_missing "restore_all removes dc" "$MOCK_STATE/dc_max_phantom_processes"
assert_file_missing "restore_all removes setting" "$MOCK_STATE/set_settings_enable_monitor_phantom_procs"
assert_file_missing "restore_all removes standby orig" "$ORIG_STANDBY_FILE"
assert_file_missing "restore_all removes power orig" "$ORIG_POWER_FILE"
assert_file_missing "restore_all removes doze marker" "$DOZE_MARKER"
assert_grep "restore_all standby restored" "^am set-standby-bucket dsh.android.client rare$" "$MOCK_LOG"
assert_grep "restore_all power restored" "^cmd power set-adaptive-power-saver-enabled true$" "$MOCK_LOG"
assert_grep "restore_all doze enabled" "^dumpsys deviceidle enable$" "$MOCK_LOG"
assert_grep "restore_all phantom log" "phantom overrides removed" "$KEEP_LOG"
assert_grep "restore_all standby log" "standby bucket restored to rare" "$KEEP_LOG"
assert_grep "restore_all power log" "global adaptive power saver restored to true" "$KEEP_LOG"
assert_grep "restore_all doze log" "doze re-enabled" "$KEEP_LOG"

finish
