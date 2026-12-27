#!/bin/sh
# SPDX-FileCopyrightText: © 2026 Austin Seipp
# SPDX-License-Identifier: Apache-2.0
#
#   fuzz.sh SPEC T1KC CC GEN FIRST COUNT [SAN-CC]
#
# Differential fuzzing (docs/bootstrap.md, plan F): for each seed from
# FIRST, COUNT of them, spec runs the generator GEN (gen.t1) for a
# program, then
#
# - spec interprets it;
# - spec compiles it with the C compiler CC, and the program runs;
# - t1kc interprets it (T1KC: t1kc with spec's command line, comp:t1k);
# - spec and t1kc analyse it (--check), and must say the same;
#
# SPEC and T1KC are commands, split on spaces, as CC and SAN-CC are;
# - with SAN-CC, spec compiles it again with the sanitizers, and it runs,
#   collecting at every allocation (T1K_GC_STRESS, docs/gc.md), with the
#   portable collector for odd seeds and the concurrent one for even.
#
# All must print the same, end with the same status, and report the same
# error: its message, without the position and functions the interpreters
# add. A seed that disagrees keeps its program and outputs in the directory
# named on standard error, and the script fails.
#
# Whatever the fuzzer finds becomes a regression test at once: for each
# seed that disagrees, regression.t1 beside its program is a lit test of
# it for tests/ (tests/README.md), checking what spec printed, its status
# and its message. Decide which implementation is right, reduce the
# program, fix the expectations if spec was wrong, and add it with the fix.
set -u

spec=$1
t1kc=$2
cc=$3
gen=$4
first=$5
count=$6
sancc=${7:-}
dir=$(mktemp -d)
bad=0

# The error message alone: the first line of an error, its position gone.
norm() {
    sed -e 's/^error: [^ ]*:[0-9]*:[0-9]*: /error: /' -e '/^  in /d' "$1"
}

# regression SEED DIR: a lit test of the program, with spec's results:
# of its analysis, if that is what disagreed.
regression() {
    status=$(cat "$2/spec.status")
    if [ -n "${checked:-}" ]; then
        {
            echo "# SPDX-FileCopyrightText: © 2026 Austin Seipp"
            echo "# SPDX-License-Identifier: Apache-2.0"
            echo
            echo "# REQUIRES: analyze"
            echo "# RUN: %t1k --check %s 2>&1 | FileCheck %s --match-full-lines"
            echo
            echo "# Found by the fuzzer (fuzz/fuzz.sh), seed $1: say what disagreed."
            echo
            sed -e 's/^error: [^ ]*:[0-9]*:[0-9]*: /error: /' -e '1s/^/# CHECK: /' -e '2,$s/^/# CHECK-NEXT: /' \
                -e 's/ *$//' "$2/spec.check"
            echo
            cat "$2/prog.t1"
        } >"$2/regression.t1"
        return
    fi
    {
        echo "# SPDX-FileCopyrightText: © 2026 Austin Seipp"
        echo "# SPDX-License-Identifier: Apache-2.0"
        echo
        if [ "$status" = 0 ]; then
            echo "# RUN: %t1k %s | FileCheck %s --match-full-lines"
            echo "# RUN: %{exe} %s && %t | FileCheck %s --match-full-lines"
        else
            if [ -s "$2/spec.out" ]; then
                echo "# RUN: not %t1k %s 2>/dev/null | FileCheck %s --match-full-lines"
                echo "# RUN: %{exe} %s && not %t 2>/dev/null | FileCheck %s --match-full-lines"
            fi
            echo "# RUN: not %t1k %s 2>&1 >/dev/null | FileCheck %s --check-prefix=ERR"
            echo "# RUN: %{exe} %s && not %t 2>&1 >/dev/null | FileCheck %s --check-prefix=ERR"
            echo "# ERR: $(norm "$2/spec.err" | head -1 | sed 's/^error: //')"
        fi
        echo
        echo "# Found by the fuzzer (fuzz/fuzz.sh), seed $1: say what disagreed."
        echo
        sed -e '1s/^/# CHECK: /' -e '2,$s/^/# CHECK-NEXT: /' -e 's/ *$//' "$2/spec.out"
        echo
        cat "$2/prog.t1"
    } >"$2/regression.t1"
}

seed=$first
last=$((first + count))
while [ "$seed" -lt "$last" ]; do
    d=$dir/$seed
    mkdir -p "$d"
    echo "$seed" | $spec "$gen" >"$d/prog.t1"
    $spec "$d/prog.t1" >"$d/spec.out" 2>"$d/spec.err" </dev/null
    echo $? >"$d/spec.status"
    fail=
    if $spec --cc "$cc" -o "$d/prog" "$d/prog.t1" >/dev/null 2>"$d/compile.err"; then
        "$d/prog" >"$d/exe.out" 2>"$d/exe.err" </dev/null
        echo $? >"$d/exe.status"
        cmp -s "$d/spec.out" "$d/exe.out" || fail="$fail output(compiled)"
        cmp -s "$d/spec.status" "$d/exe.status" || fail="$fail status(compiled)"
        [ "$(norm "$d/spec.err")" = "$(norm "$d/exe.err")" ] || fail="$fail error(compiled)"
    else
        fail="$fail rejected"
    fi
    checked=
    $spec --check "$d/prog.t1" >"$d/spec.check" 2>&1 </dev/null
    $t1kc --check "$d/prog.t1" >"$d/t1kc.check" 2>&1 </dev/null
    cmp -s "$d/spec.check" "$d/t1kc.check" || { fail="$fail check(t1kc)"; checked=1; }
    $t1kc "$d/prog.t1" >"$d/t1kc.out" 2>"$d/t1kc.err" </dev/null
    echo $? >"$d/t1kc.status"
    cmp -s "$d/spec.out" "$d/t1kc.out" || fail="$fail output(t1kc)"
    cmp -s "$d/spec.status" "$d/t1kc.status" || fail="$fail status(t1kc)"
    cmp -s "$d/spec.err" "$d/t1kc.err" || fail="$fail error(t1kc)"
    if [ -n "$sancc" ] && [ -z "$fail" ]; then
        if $spec --cc "$sancc" -o "$d/prog-san" "$d/prog.t1" >/dev/null 2>&1; then
            # Odd seeds take the portable collector, even ones the
            # concurrent one.
            mode=
            [ $((seed % 2)) = 1 ] && mode=portable
            T1K_GC_STRESS=1 T1K_GC_MODE=$mode "$d/prog-san" >"$d/san.out" 2>"$d/san.err" </dev/null
            echo $? >"$d/san.status"
            cmp -s "$d/spec.out" "$d/san.out" || fail="$fail output(sanitized)"
            [ "$(norm "$d/spec.err")" = "$(norm "$d/san.err")" ] || fail="$fail error(sanitized)"
        else
            fail="$fail rejected(sanitized)"
        fi
    fi
    if [ -n "$fail" ]; then
        bad=$((bad + 1))
        regression "$seed" "$d"
        echo "seed $seed:$fail (test: $d/regression.t1)"
    else
        rm -rf "$d"
    fi
    seed=$((seed + 1))
done
echo "$count seeds, $bad disagreeing"
if [ "$bad" -gt 0 ]; then
    echo "fuzz.sh: kept in $dir" >&2
    exit 1
fi
rm -rf "$dir"
