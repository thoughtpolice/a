#!/bin/sh
# SPDX-FileCopyrightText: © 2026 Austin Seipp
# SPDX-License-Identifier: Apache-2.0
#
#   coverage.sh DIR [GAPS]
#
# What the tests cover of the kernel: each run of spec with T1K_COVERAGE=DIR
# wrote a file in DIR (spec/Main.lean) counting the calls of every function
# the kernel registered, natives and kernel words alike, one line per
# registration (name and parameter types), and the error that ended it.
# This sums them and lists the functions no test called, then the aborts
# and the analysis's rejections the tests saw, most frequent first. With
# GAPS, a file of such lines, it fails if a function no test called is not
# listed there, or one listed there is now called: the list of known gaps
# only shrinks. From Buck:
#
#   T1K_COVERAGE=$(mktemp -d) buck2 run depot-tilde//aseipp/t1k:spec-tests
#   buck2 run depot-tilde//aseipp/t1k:coverage -- "$T1K_COVERAGE"
set -eu

dir=$1
gaps=${2:-}
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

cat "$dir"/*.cov >"$tmp/all"
awk '$1 == "fn" { n = $2; $1 = ""; $2 = ""; sub(/^  /, ""); calls[$0] += n }
    END { for (f in calls) print calls[f] "\t" f }' "$tmp/all" | sort -t "$(printf '\t')" -k2 >"$tmp/calls"
total=$(wc -l <"$tmp/calls")
awk -F '\t' '$1 == 0 { print $2 }' "$tmp/calls" >"$tmp/uncalled"
uncalled=$(wc -l <"$tmp/uncalled")
echo "kernel functions: $total, called by no test: $uncalled"
sed 's/^/  /' "$tmp/uncalled"
echo "aborts:"
awk '$1 == "abort" { $1 = ""; sub(/^ /, ""); print }' "$tmp/all" | sort | uniq -c | sort -rn | sed 's/^/  /'
echo "rejections:"
awk '$1 == "reject" { $1 = ""; sub(/^ /, ""); print }' "$tmp/all" | sort | uniq -c | sort -rn | sed 's/^/  /'

if [ -n "$gaps" ]; then
    grep -v '^#' "$gaps" | grep -v '^$' | sort >"$tmp/gaps" || true
    sort "$tmp/uncalled" >"$tmp/uncalled.sorted"
    new=$(comm -23 "$tmp/uncalled.sorted" "$tmp/gaps")
    closed=$(comm -13 "$tmp/uncalled.sorted" "$tmp/gaps")
    if [ -n "$new" ]; then
        echo "called by no test, and not a known gap:" >&2
        echo "$new" | sed 's/^/  /' >&2
    fi
    if [ -n "$closed" ]; then
        echo "known gaps that tests now call (remove them from $gaps):" >&2
        echo "$closed" | sed 's/^/  /' >&2
    fi
    [ -z "$new" ] && [ -z "$closed" ]
fi
