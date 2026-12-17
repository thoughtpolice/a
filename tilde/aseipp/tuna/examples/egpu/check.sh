#!/bin/sh
# SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
# SPDX-License-Identifier: Apache-2.0

# check.sh [--digests] EXPECT STIM ENGINE [ARG...]: run a program of the eGPU
# example (examples/egpu/egpu.tuna) on an engine and compare the result with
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
# see inside the block RAMs). Exit 0 when everything agrees, 1 with a line
# per difference.

set -e
digests=0
if [ "$1" = "--digests" ]; then digests=1; shift; fi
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

# The whole stimulus: the loading, the run, the read-back requests.
{
    cat "$stim"
    awk -v n="$run" 'BEGIN { for (i = 0; i < n; i++) print "tick clk" }'
    awk -v n="$words" 'BEGIN { for (a = 0; a < n; a++) printf "tick clk host_addr=0x%03x#12\n", a }'
} > "$tmp/full.stim"

# The trace's tail: the read-back ticks and the last state.
"$@" "$ticks" --stimulus "$tmp/full.stim" | tail -n "$((words * 120 + 400))" > "$tmp/tail"

# The words read back, in address order: `host_data` of the ticks after each
# request, one line each, as fixtures.py hashed them.
first="$((loading + run + 2))"
awk -v first="$first" -v n="$words" '
/^tick [0-9]+ clk/ && $2 >= first && $2 < first + n {
    if (match($0, /host_data = 0x[0-9a-f]+#32/)) print substr($0, RSTART + 12, RLENGTH - 12)
}' "$tmp/tail" > "$tmp/readback"
got="`sha256sum < "$tmp/readback" | cut -d' ' -f1`"
lines="`wc -l < "$tmp/readback"`"

awk -v expect="$expect" -v digests="$digests" -v readback="$got" -v lines="$lines" '
BEGIN {
    while ((getline line < expect) > 0) {
        if (line ~ /^#/ || line == "") continue
        split(line, f, " ")
        want[f[1]] = f[2]
    }
    close(expect)
}
/^tick [0-9]+ clk/ { tick = $2; tickline = $0; delete state; next }
/^  [A-Za-z0-9_.]+ = / {
    name = $1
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
        if (got != out[k]) { print k ": " got ", expected " out[k]; bad = 1 }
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
    print "egpu: " want["instructions"] " instructions in " want["cycles"] " cycles (emulator: " \
        want["emu_cycles"] "); halted at " want["pc"] ", the memory read back and " \
        (digests ? "every digest" : "the counters") " are the emulator'"'"'s"
}' "$tmp/tail"
