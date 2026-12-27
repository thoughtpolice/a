#!/bin/sh
# SPDX-FileCopyrightText: © 2026 Austin Seipp
# SPDX-License-Identifier: Apache-2.0
#
#   fuzz.sh [--mutate KERMIT DICT SAMPLES] SPEC T1KC CC GEN FIRST COUNT [SAN-CC]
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
# named on standard error, and the script fails. Every run stops after
# $FUZZ_TIMEOUT seconds (60); the campaign stops after $FUZZ_DURATION
# seconds, if set, short of COUNT.
#
# With --mutate, each seed's program is instead a mutant that KERMIT (the
# fozzie's radamsa-style mutator, src/fozzie/kermit) makes of a sample: the
# T1K sources under SAMPLES, or one of 64 programs of GEN, mutated with the
# tokens of the dictionary DICT among the edits. A mutant need not be a
# valid program, nor end: the implementations must still agree on what it
# prints and on the error that stops it, and on its analysis. Spec runs in
# 4 GiB of address space (but to compile, whose threads take more), and
# compiled code, t1kc's and spec's, with a heap of 2 GiB; a mutant that
# spec cannot run within the time or the space, or that writes more than
# 10 MB, is skipped; what compiled code does is not compared where it ran
# out of heap. Spec's compiled code runs where spec's analysis
# accepts the program, which must then compile; its output is compared
# where it must be the interpreter's:
# the program ends with its one `start NAME`, which runs its entry point
# (inside a definition, start runs it half-defined), and compiling it
# prints nothing. A mutant that exits while it is compiled has no compiled
# code ("exit ends everything, compiling included").
#
# Whatever the fuzzer finds becomes a regression test at once: for each
# seed that disagrees, regression.t1 beside its program is a lit test of
# it for tests/ (tests/README.md), checking what spec printed, its status
# and its message. Decide which implementation is right, reduce the
# program, fix the expectations if spec was wrong, and add it with the fix.
set -u

kermit=
if [ "${1:-}" = --mutate ]; then
    kermit=$2
    dict=$3
    samples=$4
    shift 4
fi
spec=$1
t1kc=$2
cc=$3
gen=$4
first=$5
count=$6
sancc=${7:-}
dir=$(mktemp -d)
bad=0
skipped=0
limit=${FUZZ_TIMEOUT:-60}

# run COMMAND...: the command, stopped after the time limit; bounded
# COMMAND...: and in 4 GiB of address space, with --mutate (for spec;
# not under the sanitizers, whose shadow memory takes more).
run() {
    timeout -k 2 "$limit" "$@"
}
bounded() {
    if [ -n "$kermit" ]; then
        (ulimit -v 4194304 && exec timeout -k 2 "$limit" "$@")
    else
        run "$@"
    fi
}

# heaped COMMAND...: a compiled program (t1kc, or spec's code), stopped
# after the time limit; with --mutate, its heap 2 GiB at most
# (T1K_GC_LIMIT, which its collector keeps to), as the address space a
# collector reserves may exceed what bounded allows.
heaped() {
    if [ -n "$kermit" ]; then
        run env T1K_GC_LIMIT=2g "$@"
    else
        run "$@"
    fi
}

# oom FILE: whether compiled code (t1kc's, or spec's) ran out of heap, a
# limit of resources, not of the language: with --mutate, what it did is
# then not compared (spec, which represents values otherwise, may not have).
oom() {
    [ -n "$kermit" ] && grep -qx 'error: out of memory' "$1"
}

# What mutants are made of: the samples, and programs of the generator.
# The mutations favour text: lines, numbers, bracketed nodes, splices of
# what earlier samples hold, and the dictionary's tokens.
if [ -n "$kermit" ]; then
    mkdir -p "$dir/samples"
    i=1
    while [ "$i" -le 64 ]; do
        echo "$i" | $spec "$gen" >"$dir/samples/gen-$i.t1"
        i=$((i + 1))
    done
    mutations=ft=2,fo=2,fn,num=5,ld,lds,lr2,li,ls,lp,lr,lis,lrs,td,tr2,ts1,ts2,sr,sd,bd,bi,br,ab,ui,di=4,dr=4
    # A mutant that writes without end stops at 10 MB.
    ulimit -f 20000
fi

# program SEED DIR: the seed's program, DIR/prog.t1.
program() {
    if [ -n "$kermit" ]; then
        $kermit -s "$1" -n 1 -r -D "$dict" -m "$mutations" -o "$2/prog.t1" "$samples" "$dir/samples"
    else
        echo "$1" | $spec "$gen" >"$2/prog.t1"
    fi
}

# The error message alone: the first line of an error, its position gone,
# without the warnings of reading the program, which compiled code never
# repeats.
norm() {
    sed -e 's/^error: [^ ]*:[0-9]*:[0-9]*: /error: /' -e '/^  in /d' -e '/: warning: /d' "$1"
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
            echo "# RUN: %t1k --check %s 2>/dev/null | FileCheck %s --match-full-lines"
            [ -s "$2/spec.checkerr" ] &&
                echo "# RUN: %t1k --check %s 2>&1 >/dev/null | FileCheck %s --check-prefix=ERR"
            echo
            echo "# Found by the fuzzer (fuzz/fuzz.sh${kermit:+ --mutate}), seed $1: say what disagreed."
            echo
            sed -e 's/^error: [^ ]*:[0-9]*:[0-9]*: /error: /' -e '1s/^/# CHECK: /' -e '2,$s/^/# CHECK-NEXT: /' \
                -e 's/ *$//' "$2/spec.check"
            sed -e 's/^error: [^ ]*:[0-9]*:[0-9]*: /error: /' -e 's/^[^ ]*:[0-9]*:[0-9]*: warning: /warning: /' \
                -e 's/^/# ERR: /' -e 's/ *$//' "$2/spec.checkerr" 2>/dev/null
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
        echo "# Found by the fuzzer (fuzz/fuzz.sh${kermit:+ --mutate}), seed $1: say what disagreed."
        echo
        sed -e '1s/^/# CHECK: /' -e '2,$s/^/# CHECK-NEXT: /' -e 's/ *$//' "$2/spec.out"
        echo
        cat "$2/prog.t1"
    } >"$2/regression.t1"
}

seed=$first
last=$((first + count))
start=$(date +%s)
while [ "$seed" -lt "$last" ]; do
    if [ -n "${FUZZ_DURATION:-}" ] && [ $(($(date +%s) - start)) -ge "$FUZZ_DURATION" ]; then
        break
    fi
    d=$dir/$seed
    mkdir -p "$d"
    program "$seed" "$d"
    bounded $spec "$d/prog.t1" >"$d/spec.out" 2>"$d/spec.err" </dev/null
    status=$?
    echo $status >"$d/spec.status"
    # Out of time (timeout's 124, or 137 once killed), of space (Lean's
    # panic), or past the file size limit (SIGXFSZ, 153): nothing to
    # compare a mutant with.
    if [ -n "$kermit" ] && { [ $status = 124 ] || [ $status = 137 ] || [ $status = 153 ] ||
        grep -q '^INTERNAL PANIC' "$d/spec.err"; }; then
        skipped=$((skipped + 1))
        rm -rf "$d"
        seed=$((seed + 1))
        continue
    fi
    fail=
    checked=
    compare=1
    # Each output apart: an implementation may write one before the other.
    bounded $spec --check "$d/prog.t1" >"$d/spec.check" 2>"$d/spec.checkerr" </dev/null
    accepted=$?
    heaped $t1kc --check "$d/prog.t1" >"$d/t1kc.check" 2>"$d/t1kc.checkerr" </dev/null
    { oom "$d/t1kc.checkerr" ||
        { cmp -s "$d/spec.check" "$d/t1kc.check" && cmp -s "$d/spec.checkerr" "$d/t1kc.checkerr"; }; } ||
        { fail="$fail check(t1kc)"; checked=1; }
    if [ -n "$kermit" ] && [ $accepted != 0 ]; then
        : # A mutant the analysis refuses has no compiled code.
    elif run $spec --cc "$cc" -o "$d/prog" "$d/prog.t1" >"$d/compile.out" 2>"$d/compile.err"; then
        if [ ! -x "$d/prog" ]; then
            if [ -n "$kermit" ]; then compare=; else fail="$fail rejected"; fi
        else
            heaped "$d/prog" >"$d/exe.out" 2>"$d/exe.err" </dev/null
            echo $? >"$d/exe.status"
            final=$(grep -v '^[[:space:]]*\(#.*\)\{0,1\}$' "$d/prog.t1" | tail -n 1)
            if [ -n "$kermit" ] && { [ "$(grep -ow start "$d/prog.t1" | wc -l)" != 1 ] ||
                ! printf '%s\n' "$final" | grep -q '^start [^ ]*$' || [ -s "$d/compile.out" ]; }; then
                compare=
            fi
        fi
        if [ -n "$compare" ] && [ -x "$d/prog" ] && ! oom "$d/exe.err"; then
            cmp -s "$d/spec.out" "$d/exe.out" || fail="$fail output(compiled)"
            cmp -s "$d/spec.status" "$d/exe.status" || fail="$fail status(compiled)"
            [ "$(norm "$d/spec.err")" = "$(norm "$d/exe.err")" ] || fail="$fail error(compiled)"
        fi
    else
        fail="$fail rejected"
    fi
    heaped $t1kc "$d/prog.t1" >"$d/t1kc.out" 2>"$d/t1kc.err" </dev/null
    echo $? >"$d/t1kc.status"
    if ! oom "$d/t1kc.err"; then
        cmp -s "$d/spec.out" "$d/t1kc.out" || fail="$fail output(t1kc)"
        cmp -s "$d/spec.status" "$d/t1kc.status" || fail="$fail status(t1kc)"
        cmp -s "$d/spec.err" "$d/t1kc.err" || fail="$fail error(t1kc)"
    fi
    if [ -n "$sancc" ] && [ -z "$fail" ] && [ -n "$compare" ] && { [ -z "$kermit" ] || [ $accepted = 0 ]; }; then
        if run $spec --cc "$sancc" -o "$d/prog-san" "$d/prog.t1" >/dev/null 2>&1; then
            # Odd seeds take the portable collector, even ones the
            # concurrent one.
            mode=
            [ $((seed % 2)) = 1 ] && mode=portable
            run env T1K_GC_STRESS=1 T1K_GC_MODE=$mode "$d/prog-san" >"$d/san.out" 2>"$d/san.err" </dev/null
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
count=$((seed - first))
if [ -n "$kermit" ]; then
    echo "$count mutants (from $first), $skipped skipped, $bad disagreeing"
else
    echo "$count seeds (from $first), $bad disagreeing"
fi
if [ "$bad" -gt 0 ]; then
    echo "fuzz.sh: kept in $dir" >&2
    exit 1
fi
rm -rf "$dir"
