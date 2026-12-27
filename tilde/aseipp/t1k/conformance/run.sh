#!/usr/bin/env bash
# SPDX-FileCopyrightText: © 2026 Austin Seipp
# SPDX-License-Identifier: Apache-2.0

# Runs T1K programs and compares what they print with what they should.
#
#   run.sh T1K KERNEL DIR...
#
# For every NAME.t1 in each DIR, the expected standard output is NAME.out.
# If NAME.err exists, the program must fail, and its standard error must
# contain the first line of NAME.err. If NAME.args exists, its words are
# passed to t1k before the file (--analyze main, say).
set -euo pipefail

bin=$1
kernel=$2
shift 2

failed=0
count=0
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

for dir in "$@"; do
  for t in "$dir"/*.t1; do
    count=$((count + 1))
    base=${t%.t1}
    status=0
    args=()
    if [ -f "$base.args" ]; then read -r -a args <"$base.args"; fi
    input=/dev/null
    if [ -f "$base.in" ]; then input=$base.in; fi
    "$bin" --kernel "$kernel" "${args[@]}" "$t" <"$input" >"$tmp/out" 2>"$tmp/err" || status=$?
    if [ -f "$base.err" ]; then
      want=$(head -n 1 "$base.err")
      if [ "$status" -eq 0 ] || ! grep -qF -- "$want" "$tmp/err"; then
        echo "FAIL $t: expected an error containing: $want"
        sed 's/^/  stderr: /' "$tmp/err"
        failed=$((failed + 1))
        continue
      fi
    elif [ "$status" -ne 0 ]; then
      echo "FAIL $t: exit status $status"
      sed 's/^/  stderr: /' "$tmp/err"
      failed=$((failed + 1))
      continue
    fi
    if [ -f "$base.warn" ] && ! grep -qF -- "$(head -n 1 "$base.warn")" "$tmp/err"; then
      echo "FAIL $t: expected a warning containing: $(head -n 1 "$base.warn")"
      sed 's/^/  stderr: /' "$tmp/err"
      failed=$((failed + 1))
      continue
    fi
    if [ -f "$base.out" ] && ! diff -u "$base.out" "$tmp/out" >"$tmp/diff"; then
      echo "FAIL $t: unexpected output"
      sed 's/^/  /' "$tmp/diff"
      failed=$((failed + 1))
    fi
  done
done

echo "$((count - failed))/$count passed"
[ "$failed" -eq 0 ]
