#!/bin/sh
# SPDX-FileCopyrightText: © 2026 Austin Seipp
# SPDX-License-Identifier: Apache-2.0
#
#   run.sh T1K DIR
#
# Times the benchmarks in DIR (this directory) with T1K, an implementation
# run as the tests run it: the interpreter on each program, then the
# analysis of search.t1 and of call graphs of growing depth (callgraph.t1),
# with what --stats reports of each. Times are wall-clock milliseconds,
# with peak memory where /usr/bin/time can measure it. From Buck:
#
#   buck2 run depot-tilde//aseipp/t1k:bench
set -eu

t1k=$1
dir=$2
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

# measure NAME COMMAND...: runs the command, its output discarded.
measure() {
    name=$1
    shift
    start=$(date +%s%N)
    if [ -x /usr/bin/time ]; then
        /usr/bin/time -f %M -o "$tmp/mem" "$@" >/dev/null 2>"$tmp/err" || failed "$name"
        mem="$(cat "$tmp/mem") KB"
    else
        "$@" >/dev/null 2>"$tmp/err" || failed "$name"
        mem=
    fi
    end=$(date +%s%N)
    printf '%-26s %7d ms  %s\n' "$name" $(((end - start) / 1000000)) "$mem"
}

failed() {
    echo "$1: failed" >&2
    cat "$tmp/err" >&2
    exit 1
}

for b in interp-loop interp-alloc interp-collections interp-text; do
    measure "$b" "$t1k" "$dir/$b.t1"
done
measure search "$t1k" --heap 49152 "$dir/search.t1" <"$dir/search.in"
measure "search --check" "$t1k" --check "$dir/search.t1"
"$t1k" --check --stats "$dir/search.t1" 2>&1 >/dev/null | sed 's/^/  /'
for graph in "4 3" "5 3" "6 3" "7 3" "5 4" "6 4"; do
    echo "$graph" | "$t1k" "$dir/callgraph.t1" >"$tmp/graph.t1"
    measure "callgraph $graph --check" "$t1k" --check "$tmp/graph.t1"
    "$t1k" --check --stats "$tmp/graph.t1" 2>&1 >/dev/null | sed 's/^/  /'
done
