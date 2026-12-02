#!/bin/sh
# tests/run_unit_tests.sh - Pure-module C unit test runner (AGENTS.md mandate)
# Compiles each src/**/<module>_test.c together with its <module>.asm into
# TMPDIR, executes it in the FOREGROUND, and removes all artifacts on exit.
#
# Usage: ./tests/run_unit_tests.sh [optional_test_file_or_dir]
set -u
cd "$(dirname "$0")/.."

UT_TMP="${TMPDIR:-/tmp}/concrete-unit-tests"
rm -rf "$UT_TMP"
mkdir -p "$UT_TMP"
trap 'rm -rf "$UT_TMP"' EXIT INT TERM

if [ $# -ge 1 ]; then
    if [ -d "$1" ]; then
        TEST_FILES=$(find "$1" -name '*_test.c' | sort)
    else
        TEST_FILES="$1"
    fi
else
    TEST_FILES=$(find src -name '*_test.c' | sort)
fi

fail=0
run_count=0
for test_c in $TEST_FILES; do
    mod=$(basename "$test_c" _test.c)
    dir=$(dirname "$test_c")
    asm="$dir/$mod.asm"

    if [ ! -f "$asm" ]; then
        echo "SKIP  $test_c (no sibling $asm)"
        continue
    fi

    echo "==>   $mod"
    if ! nasm -f elf64 -I src/ "$asm" -o "$UT_TMP/$mod.o"; then
        echo "FAIL  $mod (nasm)"
        fail=1
        continue
    fi
    if ! gcc -no-pie -Wall -Wextra "$test_c" "$UT_TMP/$mod.o" -o "$UT_TMP/$mod"; then
        echo "FAIL  $mod (gcc)"
        fail=1
        continue
    fi
    if "$UT_TMP/$mod"; then
        run_count=$((run_count + 1))
    else
        echo "FAIL  $mod (runtime)"
        fail=1
    fi
done

echo "------------------------------------------------"
if [ "$fail" -eq 0 ]; then
    echo "SUCCESS: $run_count unit suite(s) passed."
else
    echo "FAILURE: one or more unit suites failed."
fi
exit "$fail"
