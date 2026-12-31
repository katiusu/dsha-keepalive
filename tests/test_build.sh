#!/bin/sh
# test_build.sh - build.sh output whitelist / permissions / no WebUI / no forbidden launch code
TEST_NAME=test_build
. "$(dirname "$0")/lib.sh"
new_sandbox
trap 'cleanup_sandbox' EXIT

ZIP=$SANDBOX/out/dsha-keepalive-v4.0.0.zip
OUT=$(OUT_DIR="$SANDBOX/out" sh "$REPO_DIR/build.sh" 2>&1)
RC=$?
assert_eq "build.sh rc 0" "0" "$RC"
assert_contains "build prints contents header" "contents of dsha-keepalive-v4.0.0.zip:" "$OUT"
assert_contains "build prints 0755 perm" "0755" "$OUT"
assert_contains "build prints 0644 perm" "0644" "$OUT"
assert_contains "build prints zip size" "bytes" "$OUT"
assert_file_exists "zip exists" "$ZIP"
_size=$(wc -c <"$ZIP" | tr -d ' ')
if [ "$_size" -gt 1000 ]; then pass "zip non-trivial size ($_size bytes)"; else fail "zip non-trivial size ($_size bytes)"; fi

# python3: exact whitelist, root-level entries, modes, byte-identical contents, zip integrity
_PY_OUT=$(python3 - "$ZIP" "$REPO_DIR" <<'PY' 2>&1
import os, sys, zipfile
zpath, repo = sys.argv[1], sys.argv[2]
wl = ["module.prop", "config.sh", "common.sh", "post-fs-data.sh", "service.sh",
      "keepalived.sh", "watchdog.sh", "action.sh", "customize.sh", "uninstall.sh"]
z = zipfile.ZipFile(zpath)
names = sorted(z.namelist())
assert names == sorted(wl), "names mismatch: " + repr(names)
for i in z.infolist():
    assert "/" not in i.filename, "nested path: " + i.filename
    mode = (i.external_attr >> 16) & 0o777
    want = 0o755 if i.filename.endswith(".sh") else 0o644
    assert mode == want, "mode mismatch %s got %04o want %04o" % (i.filename, mode, want)
    data = z.read(i.filename)
    src = open(os.path.join(repo, i.filename), "rb").read()
    assert data == src, "content mismatch: " + i.filename
    assert i.create_system == 3, "create_system not unix: " + i.filename
assert z.testzip() is None, "corrupt zip"
for bad in ("README.md", "build.sh", "tests/", "docs/", "LICENSE", ".git"):
    for n in names:
        assert not n.startswith(bad.rstrip("/")) or (bad.endswith("/") and not n.startswith(bad)), "forbidden in zip: " + n
print("ZIP_OK %d" % len(names))
PY
)
_PY_RC=$?
assert_eq "python zip verification rc 0" "0" "$_PY_RC"
assert_contains "python zip ok" "ZIP_OK 10" "$_PY_OUT"
assert_not_contains "zip has no forbidden README" "README.md" "$(python3 -c 'import zipfile,sys; print("\n".join(zipfile.ZipFile(sys.argv[1]).namelist()))' "$ZIP")"
assert_not_contains "zip has no tests" "tests/" "$(python3 -c 'import zipfile,sys; print("\n".join(zipfile.ZipFile(sys.argv[1]).namelist()))' "$ZIP")"
assert_not_contains "zip has no docs" "docs/" "$(python3 -c 'import zipfile,sys; print("\n".join(zipfile.ZipFile(sys.argv[1]).namelist()))' "$ZIP")"
assert_not_contains "zip has no build.sh" "build.sh" "$(python3 -c 'import zipfile,sys; print("\n".join(zipfile.ZipFile(sys.argv[1]).namelist()))' "$ZIP")"
assert_not_contains "zip has no webroot" "webroot" "$(python3 -c 'import zipfile,sys; print("\n".join(zipfile.ZipFile(sys.argv[1]).namelist()))' "$ZIP")"

# module.prop fields
assert_grep "module.prop id" "^id=dsha_keepalive$" "$REPO_DIR/module.prop"
assert_grep "module.prop version" "^version=v4.0.0$" "$REPO_DIR/module.prop"
assert_grep "module.prop versionCode" "^versionCode=40000$" "$REPO_DIR/module.prop"
assert_grep "module.prop no WebUI description" "无 WebUI" "$REPO_DIR/module.prop"
assert_grep "module.prop 极硬 description" "极硬" "$REPO_DIR/module.prop"
assert_grep "module.prop no-launch description" "不拉起" "$REPO_DIR/module.prop"
_desc_lines=$(grep -c '^description=' "$REPO_DIR/module.prop" | tr -d ' ')
assert_eq "module.prop single description line" "1" "$_desc_lines"
assert_grep "module.prop description no pipe" "^description=[^|]*$" "$REPO_DIR/module.prop"

# runtime scripts: no app launch, no WebUI, no ctl.sh / v3 FGS leftovers
for _f in module.prop config.sh common.sh post-fs-data.sh service.sh keepalived.sh watchdog.sh action.sh customize.sh uninstall.sh; do
    assert_no_grep "$_f: no am start" "am start" "$REPO_DIR/$_f"
    assert_no_grep "$_f: no monkey" "monkey" "$REPO_DIR/$_f"
    assert_no_grep "$_f: no startservice" "startservice" "$REPO_DIR/$_f"
    assert_no_grep "$_f: no webroot" "webroot" "$REPO_DIR/$_f"
    assert_no_grep "$_f: no ctl.sh" "ctl.sh" "$REPO_DIR/$_f"
    assert_no_grep "$_f: no FORCE_FGS" "FORCE_FGS" "$REPO_DIR/$_f"
    assert_no_grep "$_f: no FGS_COOLDOWN" "FGS_COOLDOWN" "$REPO_DIR/$_f"
done
assert_file_missing "repo has no webroot dir" "$REPO_DIR/webroot"
assert_no_grep "README: no WebUI feature claim" "WebUI 控制" "$REPO_DIR/README.md"
assert_no_grep "README: no ctl.sh" "ctl.sh" "$REPO_DIR/README.md"
assert_no_grep "README: no FGS_COOLDOWN" "FGS_COOLDOWN" "$REPO_DIR/README.md"

# sh -n on every shell script
for _f in "$REPO_DIR"/*.sh "$REPO_DIR"/tests/*.sh; do
    assert_status "sh -n $_f" 0 sh -n "$_f"
done

finish
