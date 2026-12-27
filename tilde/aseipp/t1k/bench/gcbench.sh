#!/bin/sh
# SPDX-FileCopyrightText: © 2026 Austin Seipp
# SPDX-License-Identifier: Apache-2.0
#
#   gcbench.sh GCBENCH [SCALE]
#
# Runs the collectors' benchmark (gcbench.c) over its workloads, each with
# the portable collector and the concurrent one, with one 16 GiB heap and
# with 8 threads of a 1 GiB heap each, and prints a Markdown table of what
# it measured. SCALE divides the bytes allocated (1: the full runs, some
# 30 GiB each). Each run is held in a scope of 24 GiB of memory, so that a
# heap that grows past what was meant cannot take the machine down.
set -eu

bench=$1
scale=${2:-1}
k=1024
m=$((k * k))
g=$((m * k))

run() {
    # WORKLOAD HEAP THREADS ALLOC LIVE
    for c in portable c4; do
        systemd-run --user --scope -q -p MemoryMax=24G \
            "$bench" "$1" "$c" "$2" "$3" "$(( $4 / scale ))" "$5" || echo "$1	$c	$2	$3	failed"
    done
}

# The window of what stays alive in mixed: a quarter of the heap, at some
# 24 KiB a slot.
window() {
    echo $(( $1 / 4 / (24 * k) ))
}

echo "| workload | collector | heap | threads | wall s | CPU s | GB/s | collections | minor | pauses | pauses ms | max pause ms | stalls | stalls ms | cycle ms | max cycle ms | live MB | peak RSS MB |"
echo "| --- | --- | --- | --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |"
{
    run churn 16g 1 $((32 * g)) $((1024 * k))
    run live 16g 1 $((16 * g)) $((4 * g))
    run mixed 16g 1 $((32 * g)) "$(window $((16 * g)))"
    run churn 1g 8 $((8 * g)) $((128 * k))
    run live 1g 8 $((4 * g)) $((256 * m))
    run mixed 1g 8 $((4 * g)) "$(window $g)"
} | sed 's/^/| /; s/	/ | /g; s/$/ |/'
