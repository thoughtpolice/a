#!/bin/sh
# SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
# SPDX-License-Identifier: Apache-2.0

# compare.sh NAME VARIANT CYCLES REPORT [NAME VARIANT CYCLES REPORT...]: the
# table of the eGPU designs (notes/design.md, "The eGPU"), printed by the
# `egpu-compare` target. For each row, a design and a variant (`optimized`,
# `no-opt` or `scheduled`): its name and variant, the cycles each program
# takes on its C++ simulator (a file of `<program> <cycles>` lines, `#`
# comments, as `<design>-cycles` writes it with check.sh --report-cycles, or
# `<design>-schedule-cycles` scheduled), and the report of its place and
# route (`pnr-<design>-ecp5`, `-no-opt`, `-schedule`). One row a design and
# variant: the total of the cycles over the programs, the cells, the
# frequency after routing and the critical path; then the cycles a program,
# one row a design, and one more for the design scheduled. The optimized
# design's cycles are the design's as written too: an optimization changes
# no tick, while the scheduler changes which rules fire together.

set -e
if [ $# -eq 0 ] || [ $(($# % 4)) -ne 0 ]; then
    echo "usage: compare.sh NAME VARIANT CYCLES REPORT..." >&2
    exit 2
fi

# `align`: tab-separated lines as columns two spaces apart, a column whose
# cells under the first line are all numbers aligned to the right.
align() {
    awk -F '\t' '
    {
        for (i = 1; i <= NF; i++) {
            cell[NR, i] = $i
            if (length($i) > width[i]) width[i] = length($i)
            if (NR > 1 && $i !~ /^[0-9.]+$/) text[i] = 1
        }
        if (NF > nf) nf = NF
    }
    END {
        for (r = 1; r <= NR; r++) {
            line = ""
            for (i = 1; i <= nf; i++) {
                v = cell[r, i]
                pad = sprintf("%" (width[i] - length(v)) "s", "")
                if (i == nf && text[i]) line = line v
                else line = line (text[i] ? v pad : pad v) (i < nf ? "  " : "")
            }
            sub(/ +$/, "", line)
            print line
        }
    }'
}

# `field REPORT NAME`: a cell count of a report, 0 if it has none of them.
field() { awk -v k="$2" '$1 == k ":" { n = $2 } END { print n + 0 }' "$1"; }

# `row NAME VARIANT CYCLES REPORT`: a row of the first table.
row() {
    total="`awk '!/^#/ && NF == 2 { n += $2 } END { print n + 0 }' "$3"`"
    mhz="`grep 'max frequency' "$4" | grep -o '[0-9.]* MHz' | head -n 1 | cut -d' ' -f1`"
    logic="`awk '$1 == "critical" && $2 == "path:" { print $3 }' "$4"`"
    routing="`awk '$1 == "critical" && $2 == "path:" { print $6 }' "$4"`"
    from="`awk '$1 == "from" { print $2 }' "$4"`"
    to="`awk '$1 == "to" { print $2 }' "$4"`"
    printf '%s\t%s\t%s' "$1" "$2" "$total"
    for cell in LUT4 TRELLIS_FF CCU2C DP16KD MULT18X18D; do
        printf '\t%s' "`field "$4" $cell`"
    done
    printf '\t%s\t%s\t%s\t%s -> %s\n' "${mhz:-?}" "${logic:-?}" "${routing:-?}" "${from:-?}" "${to:-?}"
}

tmp="`mktemp -d`"
trap 'rm -rf "$tmp"' EXIT

# The programs, in the order of the first design's cycles.
programs="`awk '!/^#/ && NF == 2 { print $1 }' "$3"`"
printf 'design\tvariant\tcycles\tLUT4\tTRELLIS_FF\tCCU2C\tDP16KD\tMULT18X18D\tFmax (MHz)\tlogic (ns)\trouting (ns)\tcritical path\n' > "$tmp/designs"
printf 'design' > "$tmp/programs"
for p in $programs; do printf '\t%s' "$p" >> "$tmp/programs"; done
echo >> "$tmp/programs"
# The labels of the rows of cycles so far, one a line: a design's, and its
# scheduled one's.
: > "$tmp/labels"
while [ $# -gt 0 ]; do
    row "$1" "$2" "$3" "$4" >> "$tmp/designs"
    label="$1"
    if [ "$2" = scheduled ]; then label="$1 scheduled"; fi
    if ! grep -qxF "$label" "$tmp/labels"; then
        echo "$label" >> "$tmp/labels"
        printf '%s' "$label" >> "$tmp/programs"
        for p in $programs; do
            n="`awk -v p="$p" '$1 == p { print $2; exit }' "$3"`"
            printf '\t%s' "${n:-?}" >> "$tmp/programs"
        done
        echo >> "$tmp/programs"
    fi
    shift 4
done

echo "The eGPU designs on an ECP5-85K (yosys synth_ecp5, nextpnr-ecp5 --85k, seed 1, one thread),"
echo "the cycles on the C++ simulator over the ten programs, the critical path after routing:"
echo
align < "$tmp/designs"
echo
echo "The cycles of each program:"
echo
align < "$tmp/programs"
