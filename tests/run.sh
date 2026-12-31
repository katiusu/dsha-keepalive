#!/bin/sh
# tests/run.sh - 顺序执行同目录 test_*.sh；每个测试独立子进程；输出 PASS/FAIL 计数；失败 exit 1。
# 用法：dash tests/run.sh 或 sh tests/run.sh
TEST_DIR=$(cd "$(dirname "$0")" && pwd) || exit 1
TOTAL_PASS=0
TOTAL_FAIL=0
FAILED=""
TESTS=0

for f in "$TEST_DIR"/test_*.sh; do
    [ -f "$f" ] || continue
    TESTS=$((TESTS + 1))
    name=$(basename "$f")
    echo "=== RUN $name ==="
    out=$(mktemp) || exit 1
    TEST_DIR="$TEST_DIR" REPO_DIR=$(cd "$TEST_DIR/.." && pwd) sh "$f" >"$out" 2>&1
    rc=$?
    cat "$out"
    p=$(sed -n 's/^# .*: PASS=\([0-9][0-9]*\) FAIL=\([0-9][0-9]*\)$/\1/p' "$out" | tail -n 1)
    fl=$(sed -n 's/^# .*: PASS=\([0-9][0-9]*\) FAIL=\([0-9][0-9]*\)$/\2/p' "$out" | tail -n 1)
    [ -n "$p" ] || p=0
    [ -n "$fl" ] || fl=0
    TOTAL_PASS=$((TOTAL_PASS + p))
    TOTAL_FAIL=$((TOTAL_FAIL + fl))
    if [ "$rc" -ne 0 ]; then
        FAILED="$FAILED $name"
        if [ "$fl" = "0" ]; then
            TOTAL_FAIL=$((TOTAL_FAIL + 1))
        fi
        echo "--- $name FAILED (rc=$rc)"
    fi
    rm -f "$out"
done

echo
echo "TOTAL: tests=$TESTS PASS=$TOTAL_PASS FAIL=$TOTAL_FAIL"
if [ -n "$FAILED" ]; then
    echo "FAILED TESTS:$FAILED"
    exit 1
fi
exit 0