#!/bin/sh
# SPDX-FileCopyrightText: © 2026 Austin Seipp
# SPDX-License-Identifier: Apache-2.0
#
#   compare.sh SPEC T1KC DIR OPTION...
#
# t1kc against spec, on every test under DIR, given the same options
# (--dump code, --dump analysis, --check): the same output, and the same
# warnings and errors, after the kernel (docs/dumps.md). Each test goes to
# t1kc in a bundle of its own, with the kernel's sources first.
set -u

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
spec=$1
t1kc=$2
cd "$3"
shift 3
opts="$*"
n=0
bad=0
for f in $(find tests -name '*.t1' | sort); do
    n=$((n + 1))
    "$spec" $opts "$f" >"$tmp/want" 2>"$tmp/want-err" </dev/null
    { echo "$opts"
      for s in kernel/*.t1 "$f"; do echo "@ $(wc -c <"$s") $s"; cat "$s"; done
      echo "@@"; } | "$t1kc" >"$tmp/got" 2>"$tmp/got-err"
    # The two streams separately: how they interleave depends on buffering.
    if ! cmp -s "$tmp/want" "$tmp/got" || ! cmp -s "$tmp/want-err" "$tmp/got-err"; then
        bad=$((bad + 1))
        echo "differs: $f"
        diff "$tmp/want" "$tmp/got" | head -6
        diff "$tmp/want-err" "$tmp/got-err" | head -6
    fi
done
echo "$n tests, $bad differing"
[ "$bad" -eq 0 ]
