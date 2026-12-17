#!/bin/sh
# SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
# SPDX-License-Identifier: Apache-2.0

# check.sh [--digests] [--cycles FILE] EXPECT STIM ENGINE [ARG...]: run a
# program of an eGPU design (examples/egpu/egpu.tuna, or another design of
# the same host port and outputs) on an engine and compare the result with
# the final state the emulator reached, as examples/egpu/fixtures.py wrote
# it in EXPECT. The engine is a command that takes `<ticks> --stimulus
# <file>` and prints a plain trace: `tuna run --plain <design>`, the C++
# simulator or the Verilator harness. The stimulus run is STIM (the
# program's loading and start) followed by the `run` silent ticks and a
# `host_addr` request for each of the `words` of the shared memory, so that
# the trace's last ticks read the memory back through `host_data`.
#
# Checked: the last tick is `ticks`; its outputs `halted`, `cycles` and `pc`
# are as expected; the SHA-256 of the words read back is `readback`; and with
# `--digests`, the FNV-1a digests of the instruction memory, the banks and
# the register files in the last tick's state lines are the emulator's (the
# cycle semantics and the C++ simulator show them; the RTL harness does not
# see inside the block RAMs; the state line of `X.ram`, a block RAM inside a
# server module, is `X`'s). Exit 0 when everything agrees, 1 with a line per
# difference.
#
# EXPECT's `cycles` is egpu.tuna's, by its slot model. A design that spends
# other cycles has its own, a golden FILE of `<program> <cycles>` lines
# (`#` comments), one per program, e.g. examples/egpu/egpu_bsv.cycles; with
# `--cycles FILE` the program, EXPECT's basename without `.expected`, is
# looked up in FILE (a missing one is an error), `cycles` is checked against
# FILE's count instead of EXPECT's, and the run is that design's: `run` is
# its cycles and 4 more, as fixtures.py makes it for egpu.tuna, with the
# read-back and `ticks` after it. Everything else is checked as without it,
# against the emulator.
#
# check.sh --report-cycles [--budget K] EXPECT STIM ENGINE [ARG...]: check
# nothing, but run STIM and up to K times EXPECT's `run` silent ticks (K is
# 4 by default), no read-back, and print `<program> <cycles>`, the `cycles`
# of the first tick that shows the core halted, after which the counter
# stands still: a line of a cycles FILE. Exit 1 if the core has not halted
# by then.

set -e
digests=0
cycles_file=""
report=0
budget=4
while :; do
    case "$1" in
        --digests) digests=1; shift ;;
        --cycles) cycles_file="$2"; shift 2 ;;
        --report-cycles) report=1; shift ;;
        --budget) budget="$2"; shift 2 ;;
        *) break ;;
    esac
done
expect="$1"
stim="$2"
shift 2
tmp="`mktemp -d`"
trap 'rm -rf "$tmp"' EXIT

field() { awk -v k="$1" '$1 == k { print $2; exit }' "$expect"; }
loading="`field loading`"
run="`field run`"
words="`field words`"
ticks="`field ticks`"
program="`basename "$expect" .expected`"

# The cycles of the core's run, by the last tick's `cycles` output, where it
# stops when the core halts.
if [ "$report" = 1 ]; then
    n="$((loading + budget * run))"
    {
        cat "$stim"
        awk -v n="$((budget * run))" 'BEGIN { for (i = 0; i < n; i++) print "tick clk" }'
    } > "$tmp/full.stim"
    # The first tick that shows the core halted is the count; the engine is
    # not waited for past it.
    "$@" "$n" --stimulus "$tmp/full.stim" |
        awk '/^tick / { last = $0; if (last ~ /halted = 0x1#1/) exit } END { if (last != "") print last }' > "$tmp/last"
    awk -v program="$program" -v n="$n" '
    {
        found = 1
        if (!match($0, /halted = 0x[0-9a-f]+#1/) || substr($0, RSTART + 9, RLENGTH - 11) != "0x1") {
            print program ": the core has not halted in " n " ticks" > "/dev/stderr"
            exit 1
        }
        if (!match($0, /cycles = 0x[0-9a-f]+#32/)) { print program ": no cycles in the trace" > "/dev/stderr"; exit 1 }
        print program " " strtonum(substr($0, RSTART + 9, RLENGTH - 12))
    }
    END { if (!found) { print program ": no tick in the trace" > "/dev/stderr"; exit 1 } }' "$tmp/last"
    exit 0
fi

# The design's own cycles: its run, its read-back and its last tick move
# with them.
design="egpu"
want_cycles="`field cycles`"
if [ -n "$cycles_file" ]; then
    design="`basename "$cycles_file" .cycles`"
    want_cycles="`awk -v p="$program" '$1 == p { print $2; exit }' "$cycles_file"`"
    if [ -z "$want_cycles" ]; then
        echo "$program: no cycles in $cycles_file" >&2
        exit 1
    fi
    run="$((want_cycles + 4))"
    ticks="$((loading + run + words + 1))"
fi

# The whole stimulus: the loading, the run, the read-back requests.
{
    cat "$stim"
    awk -v n="$run" 'BEGIN { for (i = 0; i < n; i++) print "tick clk" }'
    awk -v n="$words" 'BEGIN { for (a = 0; a < n; a++) printf "tick clk host_addr=0x%03x#12\n", a }'
} > "$tmp/full.stim"

# The trace's tail: the read-back ticks and the last state, however many
# state lines a tick has; a trace that stops short of them keeps its last
# tick, for the checks below to say so.
first="$((loading + run + 2))"
"$@" "$ticks" --stimulus "$tmp/full.stim" | awk -v first="$first" '
/^tick [0-9]+ clk/ { keep = ($2 >= first); if (!keep) n = 0 }
keep { print; kept = 1; next }
{ last[n++] = $0 }
END { if (!kept) for (i = 0; i < n; i++) print last[i] }' > "$tmp/tail"

# The words read back, in address order: `host_data` of the ticks after each
# request, one line each, as fixtures.py hashed them.
awk -v first="$first" -v n="$words" '
/^tick [0-9]+ clk/ && $2 >= first && $2 < first + n {
    if (match($0, /host_data = 0x[0-9a-f]+#32/)) print substr($0, RSTART + 12, RLENGTH - 12)
}' "$tmp/tail" > "$tmp/readback"
got="`sha256sum < "$tmp/readback" | cut -d' ' -f1`"
lines="`wc -l < "$tmp/readback"`"

awk -v expect="$expect" -v digests="$digests" -v readback="$got" -v lines="$lines" \
    -v design="$design" -v cycles="$want_cycles" -v ticks="$ticks" -v cycles_file="$cycles_file" '
BEGIN {
    while ((getline line < expect) > 0) {
        if (line ~ /^#/ || line == "") continue
        split(line, f, " ")
        want[f[1]] = f[2]
    }
    close(expect)
    want["cycles"] = cycles
    want["ticks"] = ticks
}
/^tick [0-9]+ clk/ { tick = $2; tickline = $0; delete state; next }
/^  [A-Za-z0-9_.]+ = / {
    name = $1
    # A block RAM behind a server module (`bramServer` of egpu_bsv.tuna) is
    # the `ram` of the server: `sp3.rfa.ram` is the digest of `sp3.rfa`.
    sub(/\.ram$/, "", name)
    if (match($0, /mem #fnv64 0x[0-9a-f]+/)) state[name] = substr($0, RSTART + 11, RLENGTH - 11)
    next
}
END {
    bad = 0
    if (tick == "") { print "no tick in the trace"; exit 1 }
    if (tick != want["ticks"]) { print "ran " tick " ticks, expected " want["ticks"]; bad = 1 }
    out["halted"] = sprintf("0x%x#1", want["halted"])
    out["cycles"] = sprintf("0x%08x#32", want["cycles"])
    out["pc"] = sprintf("0x%04x#16", strtonum(want["pc"]))
    for (k in out) {
        if (match(tickline, k " = [^;]*")) got = substr(tickline, RSTART + length(k) + 3, RLENGTH - length(k) - 3)
        else got = "(missing)"
        if (got == out[k]) continue
        if (k == "cycles" && cycles_file != "" && got != "(missing)")
            print "cycles: " strtonum(substr(got, 1, index(got, "#") - 1)) ", expected " cycles " (" cycles_file ")"
        else print k ": " got ", expected " out[k]
        bad = 1
    }
    if (lines != want["words"]) { print "read back " lines " words, expected " want["words"]; bad = 1 }
    else if (readback != want["readback"]) { print "the words read back differ (sha256 " readback ")"; bad = 1 }
    if (digests) {
        for (k in want) {
            if (k ~ /^(imem|bank[0-9]|sp[0-9]+\.rf[ab])$/) {
                got = (k in state) ? state[k] : "(missing)"
                if (got != want[k]) { print k ": " got ", expected " want[k]; bad = 1 }
            }
        }
    }
    if (bad) exit 1
    print design ": " want["instructions"] " instructions in " want["cycles"] " cycles (emulator: " \
        want["emu_cycles"] "); halted at " want["pc"] ", the memory read back and " \
        (digests ? "every digest" : "the counters") " are the emulator'"'"'s"
}' "$tmp/tail"
