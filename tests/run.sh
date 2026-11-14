#!/usr/bin/env bash
# Usage: bash tests/run.sh [FILE...]
# Runs every test_* function of tests/test_*.sh (or of FILE...), each in its own
# subshell and sandbox. Output of passing tests is hidden; failing tests print it.

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
export ROOT
# shellcheck source=tests/lib.sh
source "$ROOT/tests/lib.sh"

files=("$@")
if [ "${#files[@]}" -eq 0 ]; then
  files=("$ROOT"/tests/test_*.sh)
fi

passed=0
failed=0

for file in "${files[@]}"; do
  if [ ! -f "$file" ]; then
    printf 'FAIL %s (no such file)\n' "$file"
    failed=$((failed + 1))
    continue
  fi
  while IFS= read -r name; do
    out=$(
      (
        set -e
        sandbox_init
        trap 'rm -rf "$SB"' EXIT
        source "$file"
        "$name"
      ) 2>&1 </dev/null
    )
    rc=$?
    if [ "$rc" -eq 0 ]; then
      printf 'PASS %s\n' "$name"
      passed=$((passed + 1))
    else
      printf 'FAIL %s\n' "$name"
      printf '%s\n' "$out" | sed 's/^/    /'
      failed=$((failed + 1))
    fi
  done < <(sed -n 's/^\(test_[A-Za-z0-9_]*\) *().*/\1/p' "$file")
done

printf '%d passed, %d failed\n' "$passed" "$failed"
[ "$failed" -eq 0 ]
