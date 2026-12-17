# SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
# SPDX-License-Identifier: Apache-2.0

"""The fixtures of the eGPU example (examples/egpu/egpu.tuna): for each
program, a stimulus that loads it and starts the core, and the final state
the reference emulator of the eGPU toolchain reaches, which the design must
reach too (examples/egpu/check.sh compares a trace with it).

The emulator is the `egpu` package of the toolchain (not in this
repository), run with the configuration this design implements: the
features `base`, `pred` and `branch`, 4096 words of shared memory, 8
predicate levels, a one-cycle branch penalty, and hazards as errors, so a
program that is not hazard-free under the toolchain's model is refused
(the design runs hazard-free programs as the emulator does, notes/design.md,
"The eGPU"). Run it from the toolchain's checkout, which has the package:

    cd ~/src/egpu && uv run python <tuna>/examples/egpu/fixtures.py \\
        <tuna>/examples/egpu/programs <tuna>/examples/egpu/programs/smoke.s examples/gcd.s ...

For each program `NAME.s` it writes `NAME.stim` and `NAME.expected` in the
output directory:

- the stimulus loads every instruction word (`host_imem`, address and
  43-bit word), every non-zero word of the data image (`host_mem`, address
  and word, to all four banks) and starts the core (`host_start`: the
  number of wavefronts and log2 of dim_x), one tick each (`loading` ticks);
  the ticks that run the program (`run`: the cycles the design takes and a
  few to drain) and the read-back of the shared memory (`words` requests
  through `host_addr`, one a tick, each answered on `host_data` the tick
  after) are appended by examples/egpu/check.sh, which runs it;
- the expectation has those counts and `ticks`, the total; `cycles` (what
  the design's counter must show: the slots of every instruction executed,
  by the design's slot model, plus one to fetch the first word),
  `emu_cycles` (the emulator's own count, under the ISA's model, for
  reference), `halted 1`, `pc` (where STOP is), `readback` (the SHA-256 of
  the words read back, one `0x%08x#32` a line, the shared memory's final
  contents), and the FNV-1a digest of the instruction memory, of each
  shared-memory bank and of each SP's register-file copies, as the traces
  of the cycle semantics and of the C++ simulator print them (the RTL
  harness cannot see inside the block RAMs: there the read-back checks the
  memory).

The design issues a 16-lane wavefront over its 8 SPs as two slots (one for
`.w4` and `.w1`), a load as four, a store as one per lane, a sequencer
instruction as one plus one more when a branch is taken, and NOP as one per
wavefront; `slots` below is that model.
"""

from __future__ import annotations

import hashlib
import sys
from pathlib import Path

import numpy as np

from egpu import assemble, isa
from egpu.emulator import MachineFault, machine_for
from egpu.isa import Kind, ThreadSpace

LANES = 16
SPS = 8
REGS = 32
MAX_WAVEFRONTS = 32
SHARED_WORDS = 4096
IMEM_WORDS = 1024
PRED_DEPTH = 8
FEATURES = frozenset({"base", "pred", "branch"})

# The digest of the traces (Tuna.Externs.fnvWord): 64-bit FNV-1a over each
# word's bytes, the least significant first, (bits + 7) / 8 bytes a word.
FNV_BASIS = 0xCBF29CE484222325
FNV_PRIME = 0x100000001B3
MASK64 = (1 << 64) - 1


def fnv(words, bits: int) -> int:
    h = FNV_BASIS
    nbytes = (bits + 7) // 8
    for v in words:
        v = int(v)
        for k in range(nbytes):
            h = ((h ^ ((v >> (8 * k)) & 0xFF)) * FNV_PRIME) & MASK64
    return h


def slots(m, pc: int, ins) -> int:
    """The slots the design spends on one executed instruction."""
    kind = ins.op.kind
    if kind is Kind.CONTROL:
        taken = ins.op.key != "STOP" and m.next_pc != pc + 1
        return 2 if taken else 1
    sp = ThreadSpace.of(ins.ts, m.D)
    if kind is Kind.NOP:
        return sp.depth
    if kind is Kind.LOAD:
        return sp.depth * (4 if sp.width == LANES else 1)
    if kind is Kind.STORE:
        return sp.depth * sp.width
    return sp.depth * (2 if sp.width == LANES else 1)


def generate(source: Path, outdir: Path) -> str:
    name = source.stem
    timing = {"branch_penalty": 1}
    prog = assemble(source.read_text(), str(source), hazards=True, timing=timing)
    for w in prog.warnings:
        print(f"{name}: {w}", file=sys.stderr)
    threads = prog.threads or 512
    dim_x = prog.dim_x or threads
    if threads % LANES or threads > LANES * MAX_WAVEFRONTS:
        raise SystemExit(f"{name}: {threads} threads; the design runs up to 512, in wavefronts of 16")
    if dim_x & (dim_x - 1):
        raise SystemExit(f"{name}: dim_x = {dim_x} is not a power of two")
    if len(prog.text) > IMEM_WORDS:
        raise SystemExit(f"{name}: {len(prog.text)} instructions; the design holds {IMEM_WORDS}")
    if len(prog.data) > SHARED_WORDS:
        raise SystemExit(f"{name}: {len(prog.data)} data words; the design holds {SHARED_WORDS}")
    m = machine_for(
        prog,
        features=FEATURES,
        shared_words=SHARED_WORDS,
        pred_depth=PRED_DEPTH,
        branch_penalty=1,
        hazards="error",
        threads=threads,
        dim_x=dim_x,
    )
    total = [1]  # the cycle that fetches the first word

    def trace(m, pc, ins, start, cycles):
        total[0] += slots(m, pc, ins)

    try:
        result = m.run(trace=trace)
    except MachineFault as e:
        raise SystemExit(f"{name}: the emulator faulted: {e}") from None
    if not result.halted:
        raise SystemExit(f"{name}: the program did not halt")

    wavefronts = threads // LANES
    dxl = dim_x.bit_length() - 1
    stim = ["# SPDX-FileCopyrightText: © 2024-2026 Austin Seipp", "# SPDX-License-Identifier: Apache-2.0", ""]
    stim.append(f"# {name}: {len(prog.text)} instructions, {threads} threads (dim_x {dim_x}),")
    stim.append(f"# {sum(1 for v in prog.data if v)} data words; generated by examples/egpu/fixtures.py.")
    for i, word in enumerate(prog.text):
        stim.append(f"tick clk host_imem=0x{(i << 43) | word:014x}#53")
    for a, v in enumerate(prog.data):
        if v:
            stim.append(f"tick clk host_mem=0x{(a << 32) | int(v):011x}#44")
    stim.append(f"tick clk host_start=0x{(wavefronts << 4) | dxl:03x}#10")
    loading = len(stim) - 5
    (outdir / f"{name}.stim").write_text("\n".join(stim) + "\n")

    R = np.asarray(m.R)
    run = total[0] + 4
    readback = "".join(f"0x{int(v):08x}#32\n" for v in m.mem[0]).encode()
    lines = [
        f"# {name}: the final state of the emulator; generated by examples/egpu/fixtures.py.",
        f"loading {loading}",
        f"run {run}",
        f"words {SHARED_WORDS}",
        f"ticks {loading + run + SHARED_WORDS + 1}",
        f"cycles {total[0]}",
        f"emu_cycles {result.cycles}",
        f"instructions {result.instructions}",
        f"threads {threads}",
        "halted 1",
        f"pc 0x{m.pc:04x}",
        f"readback {hashlib.sha256(readback).hexdigest()}",
    ]
    imem = list(prog.text) + [0] * (IMEM_WORDS - len(prog.text))
    lines.append(f"imem 0x{fnv(imem, 43):016x}")
    for b in range(isa.VBANKS):
        lines.append(f"bank{b} 0x{fnv(m.mem[b], 32):016x}")
    for s in range(SPS):
        words = [0] * (REGS * MAX_WAVEFRONTS * 2)
        for reg in range(REGS):
            for w in range(wavefronts):
                for h in range(2):
                    words[reg * 64 + 2 * w + h] = int(R[reg, LANES * w + SPS * h + s])
        d = fnv(words, 32)
        lines.append(f"sp{s}.rfa 0x{d:016x}")
        lines.append(f"sp{s}.rfb 0x{d:016x}")
    (outdir / f"{name}.expected").write_text("\n".join(lines) + "\n")
    return (
        f"{name}: {len(prog.text)} words, {threads} threads, emulator {result.cycles} cycles, "
        f"design {total[0]} cycles, {loading} loading ticks"
    )


def main(argv: list[str]) -> int:
    if len(argv) < 3:
        print("usage: fixtures.py OUTDIR PROGRAM.s...", file=sys.stderr)
        return 2
    outdir = Path(argv[1])
    outdir.mkdir(parents=True, exist_ok=True)
    for arg in argv[2:]:
        print(generate(Path(arg), outdir))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
