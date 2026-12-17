#!/bin/sh
# SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
# SPDX-License-Identifier: Apache-2.0

# seeds.sh NAME VARIANT COUNT REPORT... [NAME VARIANT COUNT REPORT...]: the
# sweep of nextpnr's seeds printed by the `egpu-seeds` target. Each row is a
# design and a variant and the COUNT reports of its place and route at the
# seeds of `PNR_SEEDS`, in order (`pnr-<design>-ecp5[-variant][-seed<N>]`):
# its LUT4 (Yosys's, the same at every seed), its frequency after routing at
# each seed, and their least, median (the mean of the middle two of an even
# count) and greatest, in MHz.

set -e
if [ $# -eq 0 ]; then
    echo "usage: seeds.sh NAME VARIANT COUNT REPORT..." >&2
    exit 2
fi

first=1
while [ $# -gt 0 ]; do
    if [ $# -lt 3 ]; then
        echo "seeds.sh: a row needs a name, a variant and a count" >&2
        exit 2
    fi
    name="$1"; variant="$2"; count="$3"
    shift 3
    if [ $# -lt "$count" ]; then
        echo "seeds.sh: $name $variant: $count reports expected" >&2
        exit 2
    fi
    if [ "$first" = 1 ]; then
        printf 'design\tvariant\tLUT4'
        i=1
        while [ "$i" -le "$count" ]; do printf '\tseed %s' "$i"; i=$((i + 1)); done
        printf '\tmin\tmedian\tmax\n'
        first=0
    fi
    luts="`awk '$1 == "LUT4:" { print $2 }' "$1"`"
    mhz=""
    i=0
    while [ "$i" -lt "$count" ]; do
        f="`grep 'max frequency' "$1" | grep -o '[0-9.]* MHz' | head -n 1 | cut -d' ' -f1`"
        mhz="$mhz ${f:-?}"
        shift
        i=$((i + 1))
    done
    echo "$name $variant ${luts:-?}$mhz" | awk '{
        printf "%s\t%s\t%s", $1, $2, $3
        n = 0
        for (i = 4; i <= NF; i++) {
            printf "\t%s", $i
            if ($i != "?") v[++n] = $i + 0
        }
        if (n == 0) { print "\t?\t?\t?"; exit }
        for (i = 2; i <= n; i++) {
            x = v[i]
            for (j = i - 1; j >= 1 && v[j] > x; j--) v[j + 1] = v[j]
            v[j + 1] = x
        }
        median = n % 2 ? v[(n + 1) / 2] : (v[n / 2] + v[n / 2 + 1]) / 2
        printf "\t%.2f\t%.2f\t%.2f\n", v[1], median, v[n]
    }'
done
