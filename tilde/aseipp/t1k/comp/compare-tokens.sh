#!/bin/sh
# SPDX-FileCopyrightText: © 2026 Austin Seipp
# SPDX-License-Identifier: Apache-2.0
#
#   compare-tokens.sh SPEC T1KC DIR
#
# t1kc's lexer against spec's, on every T1K source under DIR (the tests and
# the kernel): the same dump of the tokens (docs/dumps.md), or the same
# error. Each source goes to t1kc in a bundle of its own.
set -u

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
spec=$1
t1kc=$2
cd "$3"
n=0
bad=0
for f in $(find tests kernel -name '*.t1' | sort); do
    n=$((n + 1))
    want=$("$spec" --dump tokens "$f" 2>&1)
    got=$({ echo "--dump tokens"; echo "@ $(wc -c <"$f") $f"; cat "$f"; echo "@@"; } | "$t1kc" 2>&1)
    if [ "$want" != "$got" ]; then
        bad=$((bad + 1))
        echo "differs: $f"
        printf '%s\n' "$want" >"$tmp/want"
        printf '%s\n' "$got" >"$tmp/got"
        diff "$tmp/want" "$tmp/got" | head -6
    fi
done
echo "$n sources, $bad differing"
[ "$bad" -eq 0 ]
