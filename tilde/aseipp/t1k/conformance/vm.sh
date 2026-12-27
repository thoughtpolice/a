#!/usr/bin/env bash
# SPDX-FileCopyrightText: © 2026 Austin Seipp
# SPDX-License-Identifier: Apache-2.0

# Runs programs compiled for the VM: each argument pair is a binary and the
# expected output of its source in the interpreter, whose analysis reports
# (from --analyze) are not part of the program's output. The input, as for
# the interpreter, is the .in file beside the .out file, if any.
set -euo pipefail

failed=0
count=0
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

while [ $# -ge 2 ]; do
  bin=$1
  want=$2
  shift 2
  count=$((count + 1))
  grep -v ': accepted (' "$want" >"$tmp/want" || true
  input=/dev/null
  if [ -f "${want%.out}.in" ]; then input=${want%.out}.in; fi
  status=0
  "$bin" <"$input" >"$tmp/out" 2>"$tmp/err" || status=$?
  if [ "$status" -ne 0 ]; then
    echo "FAIL $bin: exit status $status"
    sed 's/^/  stderr: /' "$tmp/err"
    failed=$((failed + 1))
  elif ! diff -u "$tmp/want" "$tmp/out" >"$tmp/diff"; then
    echo "FAIL $bin: unexpected output"
    sed 's/^/  /' "$tmp/diff"
    failed=$((failed + 1))
  fi
done

echo "$((count - failed))/$count passed"
[ "$failed" -eq 0 ]
