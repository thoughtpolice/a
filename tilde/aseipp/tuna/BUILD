# SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
# SPDX-License-Identifier: Apache-2.0

load("@root//buck/shims:shims.bzl", depot = "shims")

# Tuna, the core IR of a rule-based hardware language. See notes/design.md.

# The Lean settings of every Lean target here.
LEAN = {
    "options": {"autoImplicit": False},
    "warnings_as_errors": True,
}

depot.lean.library(
    name = "tuna-lib",
    srcs = [
        "Tuna.lean",
        "Tuna/Backend/Cpp.lean",
        "Tuna/Backend/Expr.lean",
        "Tuna/Backend/Netlist.lean",
        "Tuna/Backend/Testbench.lean",
        "Tuna/Backend/Verilog.lean",
        "Tuna/Check/Lint.lean",
        "Tuna/Check/WellFormed.lean",
        "Tuna/Circuit/Basic.lean",
        "Tuna/Circuit/Compile.lean",
        "Tuna/Concrete/Elab.lean",
        "Tuna/Concrete/MemFile.lean",
        "Tuna/Concrete/Parse.lean",
        "Tuna/Concrete/Pretty.lean",
        "Tuna/Concrete/Surface.lean",
        "Tuna/Externs.lean",
        "Tuna/Flat/Basic.lean",
        "Tuna/Flat/Flatten.lean",
        "Tuna/IR/Prims.lean",
        "Tuna/IR/Syntax.lean",
        "Tuna/IR/Types.lean",
        "Tuna/Opt/Basic.lean",
        "Tuna/Opt/Local.lean",
        "Tuna/Proofs/Certificate.lean",
        "Tuna/Proofs/Certify.lean",
        "Tuna/Proofs/Circuit.lean",
        "Tuna/Proofs/Compile.lean",
        "Tuna/Proofs/Equiv.lean",
        "Tuna/Proofs/Externs.lean",
        "Tuna/Proofs/Flat.lean",
        "Tuna/Proofs/Flatten.lean",
        "Tuna/Proofs/FlattenCycle.lean",
        "Tuna/Proofs/FlattenKernel.lean",
        "Tuna/Proofs/Guard.lean",
        "Tuna/Proofs/IR.lean",
        "Tuna/Proofs/KernelEquiv.lean",
        "Tuna/Proofs/Netlist.lean",
        "Tuna/Proofs/NetlistBuild.lean",
        "Tuna/Proofs/NetlistDerived.lean",
        "Tuna/Proofs/NetlistExpr.lean",
        "Tuna/Proofs/NetlistNames.lean",
        "Tuna/Proofs/NetlistRules.lean",
        "Tuna/Proofs/NetlistWF.lean",
        "Tuna/Proofs/Oraat.lean",
        "Tuna/Proofs/OraatTree.lean",
        "Tuna/Proofs/Reads.lean",
        "Tuna/Proofs/Refinement.lean",
        "Tuna/Proofs/Reorder.lean",
        "Tuna/Proofs/Schedule.lean",
        "Tuna/Proofs/Semantics.lean",
        "Tuna/Proofs/Spec.lean",
        "Tuna/Proofs/Tactics.lean",
        "Tuna/Proofs/WellFormed.lean",
        "Tuna/Semantics/Cycle.lean",
        "Tuna/Semantics/Equiv.lean",
        "Tuna/Semantics/Force.lean",
        "Tuna/Semantics/ForceState.lean",
        "Tuna/Semantics/Kernel.lean",
        "Tuna/Semantics/Refinement.lean",
        "Tuna/Semantics/Spec.lean",
        "Tuna/Semantics/State.lean",
        "Tuna/Stimulus.lean",
        "Tuna/Theorems.lean",
    ],
    package = "tuna",
    visibility = ["PUBLIC"],
    **LEAN
)

# The programs of the Kôika paper and a few more, as designs. Tests and later
# steps use them; the library stays free of examples.
depot.lean.library(
    name = "tuna-examples",
    srcs = ["Tuna/Examples.lean"],
    package = "tuna_examples",
    visibility = ["PUBLIC"],
    deps = [":tuna-lib"],
    **LEAN
)

# What the `tuna` program does, as a function from its arguments to its
# output, so tests can run it while they elaborate.
depot.lean.library(
    name = "tuna-driver",
    srcs = ["Tuna/Driver.lean"],
    package = "tuna_driver",
    visibility = ["PUBLIC"],
    deps = [
        ":tuna-examples",
        ":tuna-lib",
    ],
    **LEAN
)

depot.lean.binary(
    name = "tuna",
    srcs = ["Main.lean"],
    deps = [":tuna-driver"],
    **LEAN
)

# What a test imports: the library, with the examples, or with the examples
# and the driver.
LIB = [":tuna-lib"]

EXAMPLES = [
    ":tuna-examples",
    ":tuna-lib",
]

DRIVER = [
    ":tuna-driver",
    ":tuna-examples",
    ":tuna-lib",
]

# What the tests of the semantics share (Test/Common.lean): the registers of
# a state by name, the oracle for designs without externs, and outcomes
# compared as values.
depot.lean.library(
    name = "test-common",
    srcs = ["Test/Common.lean"],
    package = "tuna_test_common",
    deps = LIB,
    **LEAN
)

# The examples and Test/Common.lean.
COMMON = [":test-common"] + EXAMPLES

# The tests whose checks are their modules' `#guard`s and proofs, which run
# while they elaborate: name, file of Test/, imports.
[
    depot.lean.test(
        name = name,
        srcs = ["Test/" + file],
        deps = deps,
        **LEAN
    )
    for (name, file, deps) in [
        ("types", "Types.lean", LIB),
        ("prims", "Prims.lean", LIB),
        ("syntax", "Syntax.lean", LIB),
        ("examples", "Examples.lean", EXAMPLES),
        ("kernel", "Kernel.lean", COMMON),
        # With the driver, to compare `run --plain` with `--no-opt --flatten`.
        (
            "opt",
            "Opt.lean",
            COMMON + [":tuna-driver"],
        ),
        ("cycle", "Cycle.lean", COMMON),
        ("wellformed", "WellFormed.lean", EXAMPLES),
        ("oraat", "Oraat.lean", COMMON),
        ("refinement", "Refinement.lean", COMMON),
        ("circuit", "Circuit.lean", LIB),
        ("compile", "Compile.lean", COMMON),
        # The emitter's netlist evaluated against the circuits.
        ("netlist", "Netlist.lean", COMMON),
        ("verilog", "Verilog.lean", DRIVER),
        ("theorems", "Theorems.lean", LIB),
        ("pretty", "Pretty.lean", EXAMPLES),
        ("flatten", "Flatten.lean", COMMON),
        ("driver", "Driver.lean", DRIVER),
        # The concrete syntax read back: round trips, layout, errors, design
        # files.
        ("parse", "Parse.lean", DRIVER),
        # Stimuli: the parser's words, values, events and errors, runs of
        # cycles, and `tuna run --stimulus`.
        ("stimulus", "Stimulus.lean", DRIVER),
        # The library of externs: their specifications (latency, refusal, the
        # order of calls in a cycle), `tuna externs` and what `tuna check`
        # says of externs the library does not cover.
        ("externs", "Externs.lean", DRIVER),
    ]
]

# A chain of conflicting rules, compiled and printed: checks while it
# elaborates, then times the compiler and the emitter on longer chains. Run
# `:chain--bin -- <k>...` to time other lengths.
depot.lean.test(
    name = "chain",
    srcs = ["Test/Chain.lean"],
    args = [
        "28",
        "400",
    ],
    executable = True,
    deps = LIB,
    **LEAN
)

# The SystemVerilog modules of the library's externs, sv/tuna_externs.sv.
depot.filegroup(
    name = "sv-files",
    srcs = glob(["sv/*.sv"]),
)

# The library's modules against the emitter: sv/tuna_externs.sv is
# `Externs.verilogFile`, every module declares the ports the emitter connects,
# and every library instance it prints connects exactly those. The `rtl-*`
# targets below simulate them with Verilator.
# `:verilog-externs--bin -- print` prints the file.
depot.lean.test(
    name = "verilog-externs",
    srcs = ["Test/VerilogExterns.lean"],
    args = [
        "check",
        "$(location :sv-files)/sv/tuna_externs.sv",
    ],
    executable = True,
    deps = DRIVER,
    **LEAN
)

# Bindings (Test/Bound.lean): composed along paths, elaborated from
# examples/bound.tuna, through the flattening, in both semantics, their
# errors and their printing, while the test elaborates; then that the files
# are the texts the test checks.
depot.lean.test(
    name = "bound",
    srcs = ["Test/Bound.lean"],
    args = [
        "$(location :example-files)/examples",
        "$(location :stimulus-files)/stimuli",
    ],
    executable = True,
    deps = DRIVER,
    **LEAN
)

# Reset polarity (Test/LowReset.lean): examples/lowReset.tuna, active-low
# resets elaborated, printed, checked, traced as their active-high twin's,
# emitted as SystemVerilog and driven by the testbench in their polarity,
# while the test elaborates; then that the files are the texts the test
# checks.
depot.lean.test(
    name = "low-reset",
    srcs = ["Test/LowReset.lean"],
    args = [
        "$(location :example-files)/examples",
        "$(location :stimulus-files)/stimuli",
    ],
    executable = True,
    deps = DRIVER,
    **LEAN
)

# Derived resets (Test/Derived.lean): examples/derived.tuna, resets derived
# from expressions, elaborated, printed, flattened (a sub-module's hoisted by
# its path) and read back, traced the same every way, replayed by the kernel
# with its settles, refused and checked where they are wrong, and emitted as
# SystemVerilog wires and C++, while the test elaborates; then that the files
# are the texts the test checks.
depot.lean.test(
    name = "derived",
    srcs = ["Test/Derived.lean"],
    args = [
        "$(location :example-files)/examples",
        "$(location :stimulus-files)/stimuli",
    ],
    executable = True,
    deps = DRIVER + [":test-common"],
    **LEAN
)

# A cascade of derived resets (Test/Cascade.lean): examples/cascade.tuna, a
# power-on reset through three stages, each resetting the next by the reset
# its output derives, well formed without a lint, traced the same every way,
# every stage reset at once when the first reset is asserted, which a settle's
# passes reach, emitted as SystemVerilog wires, whose netlist nodes are
# evaluated against the resets' assertions on a run, and a C++ settle of four
# passes, while the test elaborates; then that the files are the texts the
# test checks.
depot.lean.test(
    name = "cascade",
    srcs = ["Test/Cascade.lean"],
    args = [
        "$(location :example-files)/examples",
        "$(location :stimulus-files)/stimuli",
    ],
    executable = True,
    deps = DRIVER + [":test-common"],
    **LEAN
)

# Memory image files (Tuna/Concrete/MemFile.lean): the readers of `.hex`,
# `.bin` and `.mif` and their errors, the writer of `.hex` read back, and a
# design whose memory is read from a file, while the test elaborates; then
# the files of fixtures/ read as the test's texts are.
depot.filegroup(
    name = "fixture-files",
    srcs = glob(["fixtures/*"]),
)

depot.lean.test(
    name = "memfile",
    srcs = ["Test/MemFile.lean"],
    args = ["$(location :fixture-files)/fixtures"],
    executable = True,
    deps = DRIVER,
    **LEAN
)

# The C++ simulator: names, the plain trace, goldens of the generated code,
# and designs for the `sim-*` targets below. `:cpp--bin` is the `tuna` program
# with those designs beside the examples, and takes its arguments.
depot.lean.test(
    name = "cpp",
    srcs = ["Test/Cpp.lean"],
    args = ["list"],
    executable = True,
    deps = DRIVER,
    **LEAN
)

# The program itself, run with each command line, named after the command;
# each passes if it exits 0.
[
    depot.run_test(
        name = "cli-" + command.split(" ")[0],
        args = command.split(" "),
        dep = ":tuna",
    )
    for command in [
        "list",
        "externs",
        "print fifoPipe",
        "flatten fifoPipe",
        "check twoClocks",
        "run collatzEhr 4",
        "fire oraat incr copy decr",
        "verilog memFwd",
        "cpp collatz",
    ]
]

# `expect_error <message> <argument>...` runs `$tuna` with the arguments and
# fails unless it exits with 2 and says the message on standard error. For
# the scripts below, after they set `tuna`. Backticks because `$(` is buck2's
# own macro syntax here.
EXPECT_ERROR = """
        expect_error() {
            want="$1"
            shift
            status=0
            err="`"$tuna" "$@" 2>&1 >/dev/null`" || status=$?
            printf 'tuna %s: exit %s: %s\\n' "$*" "$status" "$err"
            if [ "$status" -ne 2 ]; then
                echo "expected exit code 2" >&2
                exit 1
            fi
            case "$err" in
                *"$want"*) ;;
                *) echo "unexpected message" >&2; exit 1 ;;
            esac
        }
"""

# An unknown example or rule, or an option given to a command it does not
# apply to, is an error: a message on standard error and exit code 2.
depot.command_test(
    name = "cli-errors",
    script = """
        tuna="$(exe :tuna)"
""" + EXPECT_ERROR + """
        expect_error "no example named noSuchExample" print noSuchExample
        expect_error "oraat has no rule named noSuchRule" fire oraat incr noSuchRule
        expect_error "--mode is an option of run and fire only" cpp collatz --mode strict
        expect_error "--plain is an option of run only" print collatz --plain
    """,
)

# The cells of cclib, a library of common SystemVerilog cells, written in
# the concrete syntax (examples/cclib/<cell>.tuna, one parameterization each;
# notes/design.md, "The cclib cells"): the design files that the simulators
# are compared on (below), that `cli-files` round-trips, and whose stimuli
# the `cclib-*` tests run.
CCLIB = [
    "cc_mux",
    "cc_onehot_mux",
    "cc_lzc",
    "cc_gray_codec",
    "cc_counter",
    "cc_edge_detect",
    "cc_fifo",
    "cc_fifo_ft",
    "cc_rr_arbiter",
    "cc_sync",
    "cc_pulse_sync",
    "cc_rst_sync",
    "cc_cdc_fifo",
    "cc_sram",
    "cc_dp_sram",
]

# The design files of examples/, in the concrete syntax.
depot.filegroup(
    name = "example-files",
    srcs = glob([
        "examples/*.tuna",
        "examples/egpu/*.tuna",
        "examples/cclib/*.tuna",
    ]) + ["fixtures/cpu.mif"],
)

# The program on the design files: each parses, prints and runs as the example
# it is written after does (`fifoParam`, `fifoPipe` with its FIFO a named
# module, as `fifoPipe`), and every other command takes it. `dma`, whose
# externs are the library's, also runs its stimulus as the example does, and
# compiles to the same simulator. The designs that are files only, `bram`,
# `cpu`, `fsm` and `decode`, and the cells of examples/cclib, parse, check,
# flatten, and print to a text that parses and prints the same.
depot.command_test(
    name = "cli-files",
    script = """
        tuna="$(exe :tuna)"
        dir="$(location :example-files)/examples"
        # A file named otherwise than its example is `file:example`.
        for example in collatz fifoPipe fifoPipe2 memSum dma fifoParam:fifoPipe; do
            file="$dir/${example%%:*}.tuna"
            example="${example##*:}"
            "$tuna" parse "$file"
            diff <("$tuna" print "$file") <("$tuna" print "$example")
            diff <("$tuna" run "$file" 8) <("$tuna" run "$example" 8)
            diff <("$tuna" --flatten verilog "$file") <("$tuna" --flatten verilog "$example")
            "$tuna" check "$file" >/dev/null
            "$tuna" flatten "$file" >/dev/null
            "$tuna" fire "$file" >/dev/null
        done
        stim="$(location :stimulus-files)/stimuli/dma.stim"
        diff <("$tuna" run "$dir/dma.tuna" --stimulus "$stim") <("$tuna" run dma --stimulus "$stim")
        diff <("$tuna" run --plain "$dir/dma.tuna" --stimulus "$stim") \
            <("$tuna" run --plain dma --stimulus "$stim")
        diff <("$tuna" cpp --flatten "$dir/dma.tuna") <("$tuna" cpp --flatten dma)
        "$tuna" check "$dir/dma.tuna"
        tmp="`mktemp -d`"
        trap 'rm -rf "$tmp"' EXIT
        for design in bram cpu fsm decode bound lowReset derived cascade egpu/egpu """ + " ".join(["cclib/" + name for name in CCLIB]) + """; do
            file="$dir/$design.tuna"
            base="${design##*/}"
            "$tuna" parse "$file"
            "$tuna" check "$file"
            "$tuna" flatten "$file" >/dev/null
            "$tuna" print "$file" > "$tmp/$base.tuna"
            "$tuna" parse "$tmp/$base.tuna"
            diff "$tmp/$base.tuna" <("$tuna" print "$tmp/$base.tuna")
        done
        # A flattening prints its leaves in the top's names, through their
        # bindings: the text reads back as a design that prints the same and,
        # with the library's externs, runs the same.
        "$tuna" flatten "$dir/bound.tuna" > "$tmp/flat.tuna"
        diff "$tmp/flat.tuna" <("$tuna" print "$tmp/flat.tuna")
        stim="$(location :stimulus-files)/stimuli/bound.stim"
        diff <("$tuna" run --plain "$tmp/flat.tuna" --stimulus "$stim") \
            <("$tuna" run --plain "$dir/bound.tuna" --stimulus "$stim")
        # So does a flattening with derived resets, which it prints at the
        # top, the leaves on them named by them, a cascade of them too.
        for design in derived cascade; do
            "$tuna" flatten "$dir/$design.tuna" > "$tmp/flat_$design.tuna"
            diff "$tmp/flat_$design.tuna" <("$tuna" print "$tmp/flat_$design.tuna")
            stim="$(location :stimulus-files)/stimuli/$design.stim"
            diff <("$tuna" run --plain "$tmp/flat_$design.tuna" --stimulus "$stim") \
                <("$tuna" run --plain "$dir/$design.tuna" --stimulus "$stim")
        done
    """,
)

# The CPU (examples/cpu.tuna) runs the prototype's demo to its end: after 150
# cycles a and the output port hold 0xfc (the sum of 10, 20, ..., 60 and the
# input port's 0x2a), x is 0, y 6 and sp back at 0xff, and `halted` was set at
# the commit of cycle 117, as `HLT` retired. Backticks as in `EXPECT_ERROR`.
depot.command_test(
    name = "cli-cpu",
    script = """
        tuna="$(exe :tuna)"
        tmp="`mktemp -d`"
        trap 'rm -rf "$tmp"' EXIT
        "$tuna" run --plain "$(location :example-files)/examples/cpu.tuna" 150 > "$tmp/trace"
        # The state after the last cycle: the lines after its "tick" line.
        awk '/^tick 150 /{ last = 1; next } last' "$tmp/trace" > "$tmp/final"
        cat "$tmp/final"
        for line in "a = 0xfc#8" "out_port = 0xfc#8" "halted = 0x1#1" "x = 0x00#8" \
            "y = 0x06#8" "sp = 0xff#8"; do
            if ! grep -qxF "  $line" "$tmp/final"; then
                echo "expected the final state to have $line" >&2
                exit 1
            fi
        done
        # The first cycle after whose commit `halted` is 1.
        first="`awk '/^tick /{ t = $2 } /^  halted = 0x1#1$/ { print t; exit }' "$tmp/trace"`"
        echo "halted after cycle $first"
        if [ "$first" != 117 ]; then
            echo "expected HLT to retire at cycle 117" >&2
            exit 1
        fi
    """,
)

# A design file that does not elaborate (an unknown instance, a memory larger
# than the backends support), or cannot be read, is an error: a message on
# standard error and exit code 2. Backticks as in `EXPECT_ERROR`.
depot.command_test(
    name = "cli-file-errors",
    script = """
        tuna="$(exe :tuna)"
        tmp="`mktemp -d`"
        trap 'rm -rf "$tmp"' EXIT
        printf 'design bad\\nmodule top @(clk) : {}\\n  rule r @clk =\\n    nope.rd0\\n' \
            > "$tmp/bad.tuna"
""" + EXPECT_ERROR + """
        expect_error "bad.tuna:4:5: unknown instance nope; the module has no instances" \\
            print "$tmp/bad.tuna"
        expect_error "cannot read $tmp/missing.tuna" run "$tmp/missing.tuna"
        # The sugar is checked as what it stands for: a literal without a
        # width where nothing gives one, inside a guarded rule's `match`.
        printf 'design sugar\\nmodule top @(clk) : {}\\n  reg r : bits 8 @clk = 0\\n  rule a @clk when r.rd0 != 0 =\\n    match r.rd0 with | 1 => r.wr0(2) | _ => (let x = 3 in r.wr0(x)) end\\n' \
            > "$tmp/sugar.tuna"
        expect_error "sugar.tuna:5:54: literal 3 has no width here; write it with one, 3#w" \\
            check "$tmp/sugar.tuna"
        # A bundle's field that it does not have.
        printf 'design bun\\ntype p = { hi : bits 4; lo : bits 4 }\\nmodule top @(clk) : {}\\n  reg r : bits 8 @clk = 0\\n  rule a @clk =\\n    r.wr0((r.rd0 : p).mid)\\n' \\
            > "$tmp/bun.tuna"
        expect_error "bun.tuna:6:23: p has no field mid; its fields are hi and lo" check "$tmp/bun.tuna"
        # A named module given more types than it has parameters.
        printf 'design nm\\nmodule fifo(t) @(clk) : {}\\n  reg r : t @clk = 0\\nmodule top @(clk) : {}\\n  inst q = fifo(bits 8, bool) @(clk)\\n' \\
            > "$tmp/nm.tuna"
        expect_error "nm.tuna:5:12: fifo takes 1 type parameter, t, and 2 are given" check "$tmp/nm.tuna"
        # A memory larger than the backends support, refused with their message.
        printf 'design big\\nmodule top @(clk) : {}\\n  mem m : [bits 21] bits 8 @clk\\n' \
            > "$tmp/big.tuna"
        expect_error "big.tuna:3:3: memory m has 2 ^ 21 entries (up to 2 ^ 20 are supported)" \\
            check "$tmp/big.tuna"
        # A memory's image file, read relative to the design's directory: one
        # that is missing, and one with a word too wide for the memory.
        printf 'design rom\\nmodule top @(clk) : {}\\n  mem m : [bits 3] bits 8 @clk = file "rom.hex"\\n' \\
            > "$tmp/rom.tuna"
        expect_error "rom.tuna:3:39: cannot read rom.hex" print "$tmp/rom.tuna"
        printf '00\\n1ff\\n' > "$tmp/rom.hex"
        expect_error "rom.tuna:3:39: rom.hex:2: the word 1ff does not fit in 8 bits" \\
            run "$tmp/rom.tuna"
        printf '00\\n@8 01\\n' > "$tmp/rom.hex"
        expect_error "rom.tuna:3:39: rom.hex:2: the address 8 is past the end" check "$tmp/rom.tuna"
        printf 'ff\\n' > "$tmp/rom.hex"
        "$tuna" print "$tmp/rom.tuna" | grep -qF '= [0xff#8]'
    """,
)

# A design file whose externs the library does not cover: `tuna check` reports
# each, an unknown name or an interface that differs from the library's and
# how (clock ports other than its one among others), and exits with 1, as for
# a problem. A library extern on a clock of the design's choosing is bound.
depot.command_test(
    name = "cli-extern-errors",
    script = """
        tuna="$(exe :tuna)"
        tmp="`mktemp -d`"
        trap 'rm -rf "$tmp"' EXIT
        cat > "$tmp/bad.tuna" <<'END'
design bad
module top @(clk, sys) : {}
  reg r : bits 32 @clk = 0
  extern mem = dram : { value data : unit -> bits 32 @clk } @(clk)
  extern m2 = ddr : { value valid : unit -> bool @clk; value data : unit -> bits 16 @clk; action deq : unit @clk; action write : bits 48 @clk; action read : bits 16 @clk } @(clk)
  extern t = tick : { value count : unit -> bits 32 @sys } @(sys)
  extern rng = random : { value value : unit -> bits 32 @clk; action seed : bits 32 @sys } @(clk, sys)
  rule go @clk =
    r.wr0(mem.data + zext[32](m2.data))
  schedule clk = [go]
END
        status=0
        "$tuna" check "$tmp/bad.tuna" > "$tmp/out" || status=$?
        cat "$tmp/out"
        if [ "$status" -ne 1 ]; then
            echo "expected exit code 1, got $status" >&2
            exit 1
        fi
        expect() {
            if ! grep -qxF "$1" "$tmp/out"; then
                echo "expected the line: $1" >&2
                exit 1
            fi
        }
        expect "  unbound extern: mem = dram: no extern named dram; the library has tick, random, ddr, bram (tuna externs)"
        expect "  unbound extern: m2 = ddr: not the interface of ddr: value data must return bits 32, not bits 16; the action methods must come in the order deq, read, write"
        expect "  unbound extern: rng = random: not the interface of random: its clock ports must be clk, not clk, sys; action seed must be on clock clk, not sys"
        expect "bad: well formed, 3 unbound externs, 1 lint"
        # A library extern on any one clock is bound: `t`, on sys.
        if grep -q "unbound extern: t " "$tmp/out"; then
            echo "t = tick on sys is the library's tick" >&2
            exit 1
        fi
    """,
)

# The C++ simulator of each example without externs (`tuna cpp --flatten`,
# compiled without warnings), and a test that its trace for 8 cycles is the
# cycle semantics' (`tuna run --plain --flatten`), failures' reasons
# included. Then the same for the designs of Test/Cpp.lean, which exercise
# every operator at widths up to 128 bits and above (`wide` values), every
# port conflict and kind of method, a memory of 4096 entries written beyond
# the 256 the trace lists (compared by the digest of every entry that the
# trace prints), and registers, a memory, methods and an extern of more than
# 128 bits, for 32 cycles. The externs of `pipeline`, `resetDomains`, `calls`
# and `wideState` are implemented as their oracles say, in
# Test/PipelineExterns.cpp, Test/ResetDomainsExterns.cpp, Test/CallsExterns.cpp
# and Test/WideExterns.cpp; those of `dma` and
# `clockDomains` are the library's, on the clocks the designs choose, which the
# generated code binds to the providers of cpp/tuna_externs.hpp, each ticked by
# its own clock, and their traces are compared for 80 cycles.
SIM_EXAMPLES = [
    "increment",
    "swap",
    "aborts",
    "conditionalAbort",
    "collatz",
    "collatzEhr",
    "fwd",
    "blocked",
    "parallel",
    "oraat",
    "fifoPipe",
    "fifoPipe2",
    "fjfjViolation",
    "twoClocks",
    "io",
    "memSum",
    "memFwd",
    "memConflict",
    "resetLevels",
]

# `tuna opt` on every example the simulators are compared on, and the plain
# trace of one optimized, as `run` takes it by default, which is the
# flattened one's since nothing of it is dropped (Test/Opt.lean compares them
# on every example).
depot.command_test(
    name = "cli-opt",
    script = """
        tuna="$(exe :tuna)"
        for example in """ + " ".join(SIM_EXAMPLES) + """; do
            "$tuna" opt "$example" > /dev/null
        done
        diff <("$tuna" run --plain collatz 8) <("$tuna" run --plain --no-opt --flatten collatz 8)
    """,
)

SIM_DESIGNS = [
    "ops",
    "ports",
    "methods",
    "corners",
    "bigMem",
    "wideOps",
    "bramTest",
]

SIM_FLAGS = [
    "-Wall",
    "-Wextra",
    "-Werror",
]

# The examples that use the library's externs: `dma` on one clock, `sys`, and
# `clockDomains` on two, each extern on one of them.
SIM_LIBRARY = [
    "dma",
    "clockDomains",
]

# The C++ providers of the library's externs (Tuna/Externs.lean), which the
# generated simulators include as "tuna_externs.hpp" when they use one.
depot.cxx_library(
    name = "tuna-externs",
    exported_headers = {"tuna_externs.hpp": "cpp/tuna_externs.hpp"},
    header_namespace = "",
    visibility = ["PUBLIC"],
)

# The program that prints a simulator's C++ model (`<program> cpp <design>`)
# and runs the cycle semantics it is compared with (`<program> run --plain
# <design> ...`): for the examples `tuna --flatten`, since the simulator takes
# flat designs and the flattening makes the failures' reasons agree, which is
# also the design optimized (as every command that runs or compiles a design
# takes it unless `--no-opt` is given) and compiled with every optimization;
# for the designs of Test/Cpp.lean `cpp--bin --no-opt`, which is `tuna` with
# those designs too, and compares them as they are, flat already (flattening
# would inline the methods of the childless leaf of `methods`, which its
# simulator calls), compiled as Kôika would.
SIM_TUNA = '"$(exe :tuna)" --flatten'

SIM_CPP_BIN = '"$(exe :cpp--bin)" --no-opt'

# The design files of examples/ that the simulators are compared on, by the
# name of their targets, with the file and the cycles they are compared for:
# `bram`, the library's block RAM as a ROM booted from fixtures/cpu.mif and a
# RAM it is copied to; `cpu`, the Kôika prototype's pipelined CPU booted from
# that image, which halts at its 117th cycle; and `fsm`, a state machine of
# one rule per state, whose SystemVerilog the compiler's certificate changes
# (the checks between its exclusive rules left out, notes/design.md, "The
# compiler (Figures 3–5)"), so that the `rtl-fsm-*` targets compare certified
# circuits with the cycle semantics; and `decode`, a dispatch of sixteen
# exclusive rules on an opcode after one rule that conflicts with them all,
# whose certified circuits keep some of the checks and leave out others; and
# `bound`, sub-modules with ports of their own names bound to the top's
# clocks and resets, two instances of one module on two clocks and a module
# with two clock ports bound to one; `lowReset`, active-low resets, one
# asynchronous and one synchronous, emitted and driven in their polarity; and
# `derived`, resets derived from expressions, an asynchronous one from a port
# and an extern's count bound to a synchronizer's port and an active-low
# synchronous one from the synchronizer's output, emitted as wires; and
# `cascade`, a cascade of derived resets, a power-on reset asserting an
# active-low asynchronous one through a stage it resets, which asserts a
# third through another, and that a synchronous one, every stage in reset at
# once when the first is asserted.
SIM_FILES = [
    ("bram", "$(location :example-files)/examples/bram.tuna", 40),
    ("cpu", "$(location :example-files)/examples/cpu.tuna", 150),
    ("fsm", "$(location :example-files)/examples/fsm.tuna", 40),
    ("decode", "$(location :example-files)/examples/decode.tuna", 40),
    ("bound", "$(location :example-files)/examples/bound.tuna", 12),
    ("lowReset", "$(location :example-files)/examples/lowReset.tuna", 8),
    ("derived", "$(location :example-files)/examples/derived.tuna", 16),
    ("cascade", "$(location :example-files)/examples/cascade.tuna", 16),
    ("egpu", "$(location :example-files)/examples/egpu/egpu.tuna", 8),
] + [(
    name,
    "$(location :example-files)/examples/cclib/" + name + ".tuna",
    8,
) for name in CCLIB]

# Every simulator: the name of its targets, its program (above), the cycles
# they are compared for, the file of Test/ that implements its externs, if
# they are not the library's, and the design the program takes: a name of its
# registry (the targets' name), or a design file.
SIMS = [(name, SIM_TUNA, 8, None, name) for name in SIM_EXAMPLES] + [
    ("pipeline", SIM_TUNA, 8, "PipelineExterns.cpp", "pipeline"),
    ("resetDomains", SIM_TUNA, 8, "ResetDomainsExterns.cpp", "resetDomains"),
] + [(name, SIM_TUNA, 80, None, name) for name in SIM_LIBRARY] + [
    (name, SIM_CPP_BIN, 32, None, name)
    for name in SIM_DESIGNS
] + [
    ("calls", SIM_CPP_BIN, 32, "CallsExterns.cpp", "calls"),
    ("wideState", SIM_CPP_BIN, 32, "WideExterns.cpp", "wideState"),
] + [(name, SIM_TUNA, cycles, None, path) for (name, path, cycles) in SIM_FILES]

[
    depot.genrule(
        name = "cpp-" + name,
        out = name + ".cpp",
        cmd = program + " cpp " + design + " > $OUT",
    )
    for (name, program, _, _, design) in SIMS
]

[
    depot.cxx_binary(
        name = "sim-" + name,
        srcs = [":cpp-" + name],
        compiler_flags = SIM_FLAGS,
        deps = [":tuna-externs"],
    )
    for (name, _, _, externs, _) in SIMS
    if not externs
]

[
    depot.cxx_binary(
        name = "sim-" + name,
        srcs = ["Test/" + externs],
        compiler_flags = SIM_FLAGS,
        header_namespace = "",
        headers = {name + ".inc": ":cpp-" + name},
        deps = [":tuna-externs"],
    )
    for (name, _, _, externs, _) in SIMS
    if externs
]

# Backticks because `$(` is buck2's own macro syntax here.
[
    depot.command_test(
        name = "sim-" + name + "-trace",
        script = """
            tmp="`mktemp -d`"
            trap 'rm -rf "$tmp"' EXIT
            """ + program + " run --plain " + design + " " + str(cycles) + """ > "$tmp/expected"
            "$(exe :sim-""" + name + """)" """ + str(cycles) + """ > "$tmp/actual"
            diff -u "$tmp/expected" "$tmp/actual"
            head -n 3 "$tmp/actual"
        """,
    )
    for (name, program, cycles, _, design) in SIMS
]

# The stimuli of stimuli/, which drive inputs and assert resets (see
# notes/design.md, "Simulator (C++)").
depot.filegroup(
    name = "stimulus-files",
    srcs = glob(["stimuli/*.stim"]),
)

# The designs with a stimulus in stimuli/.
SIM_STIMULI = [
    "io",
    "twoClocks",
    "calls",
    "methods",
    "corners",
    "wideState",
    "dma",
    "clockDomains",
    "resetDomains",
    "bramTest",
    "fsm",
    "decode",
    "resetLevels",
    "bound",
    "lowReset",
    "derived",
    "cascade",
]

# Each stimulus run by the cycle semantics (`<program> run --plain`, as in
# `SIMS`) and by the simulator, as it is, cut to 3 cycles and padded to 12: the
# traces are the same. Backticks as in the `sim-*-trace` tests.
[
    depot.command_test(
        name = "sim-" + name + "-stim",
        script = """
            tmp="`mktemp -d`"
            trap 'rm -rf "$tmp"' EXIT
            stim="$(location :stimulus-files)/stimuli/""" + name + """.stim"
            for n in "" 3 12; do
                """ + program + " run --plain " + design + """ $n --stimulus "$stim" > "$tmp/expected"
                "$(exe :sim-""" + name + """)" $n --stimulus "$stim" > "$tmp/actual"
                diff -u "$tmp/expected" "$tmp/actual"
                echo "same trace for $n cycles: `wc -l < "$tmp/actual"` lines"
            done
        """,
    )
    for (name, program, _, _, design) in SIMS
    if name in SIM_STIMULI
]

# The SystemVerilog of every simulator's design, simulated: `<program> verilog
# --externs` (with the modules of Test/ for the externs that are not the
# library's, the C++ file of `SIMS` with `.sv` for `.cpp`) and `<program>
# testbench`, its harness for Verilator, built by Verilator into a program that
# takes the simulator's arguments and prints the trace of `<program> run --plain
# --rtl` (see notes/design.md, "SystemVerilog"). `-Wall` makes every warning
# an error, and four are left out, each spurious for the emitted text:
#
# - PROCASSINIT: a register's or memory's initial value is its declaration's
#   initializer, which is its value at power-on, and the only way to give one
#   to a variable that an `always_ff` writes, which no other process may write
#   (IEEE 1800 §9.2.2.4), as an `initial` block would;
# - PINCONNECTEMPTY: an output of a library module that the design does not
#   read is left open on purpose, `.valid_ret()`, so that every port of the
#   module is visibly connected;
# - DECLFILENAME: the file is the design followed by the modules of its externs,
#   not one file per module;
# - VARHIDDEN: an instance named as a variable of its module (`dma`'s `mem`, an
#   instance of `ddr`, whose memory is `mem`), which hides nothing, the two
#   being in different scopes.
#
# UNUSEDSIGNAL does not arise, since every signal is public for the harness to
# read (`--public-flat-rw`). Verilator and its runtime are compiled with the dev
# shell's `c++`, a clang (its makefile's default `g++` is the system's, with
# which the program aborts at its start).
RTL_VERILATOR = " ".join([
    "verilator",
    "--cc",
    "--exe",
    "--build",
    "-Wall",
    "-Wno-PROCASSINIT",
    "-Wno-PINCONNECTEMPTY",
    "-Wno-DECLFILENAME",
    "-Wno-VARHIDDEN",
    "--public-flat-rw",
    "--prefix Vtuna",
    "--compiler clang",
    "-MAKEFLAGS 'CXX=c++ LINK=c++'",
    "-CFLAGS -Wno-unknown-warning-option",
    "-j 2",
])

[
    depot.genrule(
        name = "rtl-" + name,
        srcs = ["Test/" + externs.replace(".cpp", ".sv")] if externs else [],
        out = name,
        cmd = """
            set -e
            dir="$TMP/rtl"
            mkdir -p "$dir"
            """ + program + " verilog --externs " + design + """ > "$dir/design.sv"
            """ + program + " testbench " + design + """ > "$dir/testbench.cpp"
            """ + RTL_VERILATOR + """ --Mdir "$dir/obj" -o testbench \
                "$dir/design.sv" $SRCS "$dir/testbench.cpp" > "$dir/verilator.log" 2>&1 ||
                { cat "$dir/verilator.log" >&2; exit 1; }
            cp "$dir/obj/testbench" "$OUT"
        """,
    )
    for (name, program, _, externs, design) in SIMS
]

# The `$readmemh` files of a design's images (`<program> images`), which its
# SystemVerilog's library instances read by a name without a directory
# (`INIT_FILE`), and which Verilator's model reads when it starts: `images
# <design>` writes them into "$tmp/run" (none for a design without one), and
# `in_run <program> <argument>...` runs a program there, its path and the
# stimulus's made absolute first. For the scripts below, after they set `tmp`.
# Backticks as in `EXPECT_ERROR`.
IN_RUN = """
        mkdir -p "$tmp/run"
        abs() { case "$1" in /*) printf '%s' "$1" ;; *) printf '%s/%s' "$PWD" "$1" ;; esac; }
        in_run() {
            bin="`abs "$1"`"
            shift
            (cd "$tmp/run" && exec "$bin" "$@")
        }
"""

# Each simulated design's trace for as many cycles as its simulator's, compared
# byte for byte with the cycle semantics' as the RTL shows it (`<program> run
# --plain --rtl`: no reasons of failures, no state of externs). Backticks as in
# the `sim-*-trace` tests.
[
    depot.command_test(
        name = "rtl-" + name + "-trace",
        script = """
            tmp="`mktemp -d`"
            trap 'rm -rf "$tmp"' EXIT
""" + IN_RUN + """
            """ + program + " images " + design + """ "$tmp/run"
            """ + program + " run --plain --rtl " + design + " " + str(cycles) + """ > "$tmp/expected"
            in_run "$(location :rtl-""" + name + """)" """ + str(cycles) + """ > "$tmp/actual"
            if ! cmp -s "$tmp/expected" "$tmp/actual"; then
                diff -u "$tmp/expected" "$tmp/actual"
                exit 1
            fi
            head -n 3 "$tmp/actual"
        """,
    )
    for (name, program, cycles, _, design) in SIMS
]

# The design as written, compiled as Kôika would (`--no-opt`: not optimized,
# `Flags.plain`), simulated as RTL against the cycle semantics of the design
# as written: the harness and the module of `verilog --no-opt` and `testbench
# --no-opt` agree with `run --rtl --no-opt`, as the `rtl-*-trace` tests check
# the design optimized and compiled with every optimization.
RTL_NO_OPT = [
    "fsm",
    "decode",
]

[
    depot.genrule(
        name = "rtl-" + name + "-no-opt",
        out = name,
        cmd = """
            set -e
            dir="$TMP/rtl"
            mkdir -p "$dir"
            """ + program + " verilog --externs --no-opt " + design + """ > "$dir/design.sv"
            """ + program + " testbench --no-opt " + design + """ > "$dir/testbench.cpp"
            """ + RTL_VERILATOR + """ --Mdir "$dir/obj" -o testbench \
                "$dir/design.sv" "$dir/testbench.cpp" > "$dir/verilator.log" 2>&1 ||
                { cat "$dir/verilator.log" >&2; exit 1; }
            cp "$dir/obj/testbench" "$OUT"
        """,
    )
    for (name, program, _, externs, design) in SIMS
    if name in RTL_NO_OPT
]

[
    depot.command_test(
        name = "rtl-" + name + "-no-opt-trace",
        script = """
            tmp="`mktemp -d`"
            trap 'rm -rf "$tmp"' EXIT
""" + IN_RUN + """
            """ + program + " images --no-opt " + design + """ "$tmp/run"
            """ + program + " run --plain --rtl --no-opt " + design + " " + str(cycles) + """ > "$tmp/expected"
            in_run "$(location :rtl-""" + name + """-no-opt)" """ + str(cycles) + """ > "$tmp/actual"
            if ! cmp -s "$tmp/expected" "$tmp/actual"; then
                diff -u "$tmp/expected" "$tmp/actual"
                exit 1
            fi
            head -n 3 "$tmp/actual"
        """,
    )
    for (name, program, cycles, _, design) in SIMS
    if name in RTL_NO_OPT
]

# Each stimulus run by the cycle semantics and by the simulated SystemVerilog,
# as it is, cut to 3 cycles and padded to 12, as the `sim-*-stim` tests run it.
[
    depot.command_test(
        name = "rtl-" + name + "-stim",
        script = """
            tmp="`mktemp -d`"
            trap 'rm -rf "$tmp"' EXIT
""" + IN_RUN + """
            """ + program + " images " + design + """ "$tmp/run"
            stim="`abs "$(location :stimulus-files)/stimuli/""" + name + """.stim"`"
            for n in "" 3 12; do
                """ + program + " run --plain --rtl " + design + """ $n --stimulus "$stim" > "$tmp/expected"
                in_run "$(location :rtl-""" + name + """)" $n --stimulus "$stim" > "$tmp/actual"
                if ! cmp -s "$tmp/expected" "$tmp/actual"; then
                    diff -u "$tmp/expected" "$tmp/actual"
                    exit 1
                fi
                echo "same trace for $n cycles: `wc -l < "$tmp/actual"` lines"
            done
        """,
    )
    for (name, program, _, _, design) in SIMS
    if name in SIM_STIMULI
]

# A synthesis smoke test of every simulator's design: Yosys reads the
# SystemVerilog (`<program> verilog --externs`, with the modules of Test/ as for
# the `rtl-*` targets), elaborates it from the design's module, and synthesizes
# it for no device, then checks the netlist (no multiple drivers, no logic
# loops, no undriven inputs of cells). A failure is a finding about the emitter
# or a module. Not synthesized, for what the modules are rather than what the
# emitter prints:
#
# - `dma` and `clockDomains`, whose library module `ddr` is a transcription of
#   a specification whose reset empties all 2 ^ 16 words of its memory at once,
#   which no RAM does (the memory is 2 ^ 21 flip-flops), and which is written
#   with what Yosys's front end does not read (assignment patterns, assignments
#   of whole unpacked arrays);
# - `calls`, whose extern's module counts the ticks of two clocks in one
#   register, as its specification does, which no flip-flop does;
# - `wideState`, for time rather than for what it is: its memory of 512 entries
#   of 256 bits synthesizes to 2 ^ 17 flip-flops for no device, about 30 s,
#   most of the suite's run. It gets its target back when memories map to a
#   device's RAM (design.md, *Cost*);
# - `egpu`, for time too: its sixteen register files and four banks are 2 ^ 20
#   bits of block RAM, flip-flops for no device, minutes of synthesis. The
#   ECP5 target `pnr-egpu-ecp5` synthesizes it for a device (design.md, *The
#   eGPU*).
SYNTH_SKIP = [
    "dma",
    "clockDomains",
    "calls",
    "wideState",
    "egpu",
]

# The modules of the externs of the designs of Test/ that are not the library's.
depot.filegroup(
    name = "test-sv-files",
    srcs = glob(["Test/*.sv"]),
)

[
    depot.command_test(
        name = "synth-" + name,
        script = """
            tmp="`mktemp -d`"
            trap 'rm -rf "$tmp"' EXIT
            mkdir -p "$tmp/run"
            """ + program + " images " + design + """ "$tmp/run" > /dev/null
            """ + program + " verilog --externs " + design + """ > "$tmp/run/design.sv"
            """ + ("cat \"$(location :test-sv-files)/Test/" + externs.replace(".cpp", ".sv") +
                   "\" >> \"$tmp/run/design.sv\"" if externs else "") + """
            cd "$tmp/run"
            yosys -q -p "read_verilog -sv design.sv; hierarchy -check -top """ + name + """; proc; synth -top """ + name + """; check -assert"
            echo "synthesized """ + name + """"
        """,
    )
    for (name, program, _, externs, design) in SIMS
    if name not in SYNTH_SKIP
]

# Hardware accuracy of the library's `bram`: Yosys maps `bramTest`'s RAM (2 ^ 9
# words of 8 bits) and ROM (2 ^ 8 words of 32 bits, booted from its image) to
# the block RAMs of an iCE40, SB_RAM40_4K, and not to flip-flops: the netlist
# has block RAMs and fewer flip-flops than the design's registers and output
# registers could take with some to spare, where the RAM alone as flip-flops
# would be 4096. The images are written where Yosys reads them, as for the
# `synth-*` targets.
depot.command_test(
    name = "synth-bramTest-ice40",
    script = """
        tmp="`mktemp -d`"
        trap 'rm -rf "$tmp"' EXIT
        mkdir -p "$tmp/run"
        # By default, flattened, optimized and compiled with every
        # optimization, as the hardware would be built.
        cpp_bin="$(exe :cpp--bin)"
        "$cpp_bin" images bramTest "$tmp/run"
        "$cpp_bin" verilog --externs bramTest > "$tmp/run/design.sv"
        cd "$tmp/run"
        yosys -q -p "read_verilog -sv design.sv; synth_ice40 -top bramTest; tee -q -o stat.txt stat" \
            > yosys.log 2>&1 || { cat yosys.log >&2; exit 1; }
        # The cell counts of the netlist, as "<count> <cell>" lines.
        cells="`awk '$2 ~ /^SB_/ { print $1, $2 }' stat.txt | sort -u -k2`"
        echo "$cells"
        brams="`echo "$cells" | awk '$2 == "SB_RAM40_4K" { n += $1 } END { print n + 0 }'`"
        ffs="`echo "$cells" | awk '$2 ~ /^SB_DFF/ { n += $1 } END { print n + 0 }'`"
        echo "SB_RAM40_4K: $brams, flip-flops: $ffs"
        if [ "$brams" -lt 1 ] || [ "$ffs" -gt 128 ]; then
            echo "expected block RAMs and at most 128 flip-flops" >&2
            exit 1
        fi
    """,
)

# The same of `cpu`: its ROM (2 ^ 8 words of 32 bits, booted from
# fixtures/cpu.mif) and RAM (2 ^ 9 bytes) are three SB_RAM40_4K, two for the
# ROM and one for the RAM, and its flip-flops are at most its registers' 266
# bits, the output registers of the RAMs being in the block RAMs.
depot.command_test(
    name = "synth-cpu-ice40",
    script = """
        tmp="`mktemp -d`"
        trap 'rm -rf "$tmp"' EXIT
        mkdir -p "$tmp/run"
        design="$(location :example-files)/examples/cpu.tuna"
        """ + SIM_TUNA + """ images "$design" "$tmp/run"
        """ + SIM_TUNA + """ verilog --externs "$design" > "$tmp/run/design.sv"
        cd "$tmp/run"
        yosys -q -p "read_verilog -sv design.sv; synth_ice40 -top cpu; tee -q -o stat.txt stat" \
            > yosys.log 2>&1 || { cat yosys.log >&2; exit 1; }
        # The cell counts of the netlist, as "<count> <cell>" lines.
        cells="`awk '$2 ~ /^SB_/ { print $1, $2 }' stat.txt | sort -u -k2`"
        echo "$cells"
        brams="`echo "$cells" | awk '$2 == "SB_RAM40_4K" { n += $1 } END { print n + 0 }'`"
        ffs="`echo "$cells" | awk '$2 ~ /^SB_DFF/ { n += $1 } END { print n + 0 }'`"
        echo "SB_RAM40_4K: $brams, flip-flops: $ffs"
        if [ "$brams" -ne 3 ] || [ "$ffs" -gt 266 ]; then
            echo "expected 3 block RAMs and at most 266 flip-flops" >&2
            exit 1
        fi
    """,
)

# What the optimizations buy in hardware (notes/design.md, *Cost*): each
# design of `TIMING`, by the name of its module and file in examples/,
# optimized and compiled with every optimization (`tuna verilog`) and as
# written, compiled as Kôika would (`tuna verilog --no-opt`), each synthesized by Yosys for an iCE40
# HX8K and placed and routed by nextpnr with one seed, and one line printed
# with each variant's maximum frequency after routing and its logic cells
# (`ICESTORM_LC`). The target of 200 MHz is above what either reaches, and
# `--timing-allow-fail` makes missing it exit with 0, so that the test fails
# only when a flow does; it asserts nothing about the figures, which move by
# about 8% from one seed to another.
TIMING = [
    "fsm",
    "decode",
]

[
    depot.command_test(
        name = "timing-" + name,
        script = """
            tmp="`mktemp -d`"
            trap 'rm -rf "$tmp"' EXIT
            top=""" + name + """
            design="$(location :example-files)/examples/$top.tuna"
            # `variant <name> <option of tuna verilog>...`: the variant's
            # frequency and logic cells, as "<MHz> MHz, <count> LCs".
            variant() {
                v="$tmp/$1"
                shift
                """ + SIM_TUNA + """ verilog "$@" "$design" > "$v.sv"
                yosys -q -p "read_verilog -sv $v.sv; synth_ice40 -top $top -json $v.json" \
                    > "$v.yosys.log" 2>&1 || { cat "$v.yosys.log" >&2; exit 1; }
                nextpnr-ice40 --hx8k --package ct256 --json "$v.json" --seed 1 --freq 200 \
                    --timing-allow-fail --pcf-allow-unconstrained > "$v.pnr.log" 2>&1 ||
                    { cat "$v.pnr.log" >&2; exit 1; }
                # The last figure is the one after routing.
                mhz="`grep 'Max frequency' "$v.pnr.log" | tail -n 1 | grep -o ': [0-9.]* MHz' | cut -d' ' -f2`"
                lcs="`awk '$2 == "ICESTORM_LC:" { print $3; exit }' "$v.pnr.log" | cut -d/ -f1`"
                if [ -z "$mhz" ] || [ -z "$lcs" ]; then
                    echo "no frequency or no logic cells in nextpnr's log" >&2
                    cat "$v.pnr.log" >&2
                    exit 1
                fi
                echo "$mhz MHz, $lcs LCs"
            }
            optimized="`variant optimized`" || exit 1
            noopt="`variant no-opt --no-opt`" || exit 1
            echo "$top: optimized $optimized; no-opt $noopt"
        """,
    )
    for name in TIMING
]

# The eGPU example (examples/egpu/egpu.tuna; notes/design.md, "The eGPU"):
# its programs, in examples/egpu/programs, each with the stimulus that loads
# and starts it and the final state the eGPU toolchain's emulator reaches,
# which examples/egpu/fixtures.py wrote (the emulator is not in this
# repository; the script says how to run it). `egpu-<program>-sim` runs a
# program on the C++ simulator and `egpu-<program>-rtl` on the Verilator
# model, each checked by examples/egpu/check.sh: the design halts where the
# emulator does, in the cycles its slot model predicts, with the emulator's
# shared memory read back through the host port, and (the simulator, which
# sees inside the block RAMs) the emulator's register files. `egpu-mini-trace`
# runs the smallest program by the cycle semantics too, against the simulator
# and, as the RTL shows it, against the Verilator model, tick by tick; the
# cycle semantics takes a tenth of a second a tick on this design (the digests
# of sixteen register files in every tick's trace), so the other programs are
# not run by it. `pnr-egpu-ecp5` synthesizes the design for a Lattice ECP5-85K
# and places and routes it, a report of the cells and the frequency; built on
# request, about two minutes.
depot.filegroup(
    name = "egpu-files",
    srcs = glob(["examples/egpu/programs/*"]) + ["examples/egpu/check.sh"],
)

EGPU_PROGRAMS = [
    "mini",
    "smoke",
    "gcd",
    "isqrt",
    "prefix_sum",
    "fir_q15",
    "cordic",
    "hamming_knn",
    "floyd_warshall",
    "collatz",
]

[
    depot.command_test(
        name = "egpu-" + name + "-sim",
        script = """
            dir="$(location :egpu-files)/examples/egpu"
            sh "$dir/check.sh" --digests "$dir/programs/""" + name + """.expected" \
                "$dir/programs/""" + name + """.stim" "$(exe :sim-egpu)"
        """,
    )
    for name in EGPU_PROGRAMS
]

[
    depot.command_test(
        name = "egpu-" + name + "-rtl",
        script = """
            dir="$(location :egpu-files)/examples/egpu"
            sh "$dir/check.sh" "$dir/programs/""" + name + """.expected" \
                "$dir/programs/""" + name + """.stim" "$(location :rtl-egpu)"
        """,
    )
    for name in EGPU_PROGRAMS
]

depot.command_test(
    name = "egpu-mini-trace",
    script = """
        tmp="`mktemp -d`"
        trap 'rm -rf "$tmp"' EXIT
        dir="$(location :egpu-files)/examples/egpu"
        design="$(location :example-files)/examples/egpu/egpu.tuna"
        stim="$dir/programs/mini.stim"
        # The loading ticks and the run: the program halts and its results
        # are written back; the read-back of the memory is the checks' above.
        n="`awk '$1 == "loading" || $1 == "run" { n += $2 } END { print n }' "$dir/programs/mini.expected"`"
        """ + SIM_TUNA + """ run --plain "$design" $n --stimulus "$stim" > "$tmp/expected"
        "$(exe :sim-egpu)" $n --stimulus "$stim" > "$tmp/actual"
        cmp "$tmp/expected" "$tmp/actual" || { diff -u "$tmp/expected" "$tmp/actual" | head -n 40; exit 1; }
        echo "the cycle semantics and the simulator agree for $n ticks: `wc -l < "$tmp/actual"` lines"
        """ + SIM_TUNA + """ run --plain --rtl "$design" $n --stimulus "$stim" > "$tmp/expected"
        "$(location :rtl-egpu)" $n --stimulus "$stim" > "$tmp/actual"
        cmp "$tmp/expected" "$tmp/actual" || { diff -u "$tmp/expected" "$tmp/actual" | head -n 40; exit 1; }
        echo "the cycle semantics and the RTL agree for $n ticks: `wc -l < "$tmp/actual"` lines"
    """,
)

depot.genrule(
    name = "pnr-egpu-ecp5",
    out = "report.txt",
    cmd = """
        set -e
        dir="$TMP/pnr"
        mkdir -p "$dir"
        """ + SIM_TUNA + """ verilog --externs "$(location :example-files)/examples/egpu/egpu.tuna" > "$dir/egpu.sv"
        yosys -q -p "read_verilog -sv $dir/egpu.sv; synth_ecp5 -top egpu -json $dir/egpu.json; tee -q -o $dir/stat.txt stat" \
            > "$dir/yosys.log" 2>&1 || { cat "$dir/yosys.log" >&2; exit 1; }
        nextpnr-ecp5 --85k --package CABGA381 --json "$dir/egpu.json" --seed 1 --freq 100 \
            --timing-allow-fail > "$dir/pnr.log" 2>&1 || { cat "$dir/pnr.log" >&2; exit 1; }
        {
            echo "egpu on an ECP5-85K (yosys synth_ecp5, nextpnr-ecp5 --85k, seed 1):"
            awk '/^ +[0-9]+ +(CCU2C|DP16KD|L6MUX21|LUT4|MULT18X18D|PFUMX|TRELLIS_DPR16X4|TRELLIS_FF)$/ { print "  " $2 ": " $1 }' "$dir/stat.txt"
            grep 'Max frequency' "$dir/pnr.log" | tail -n 1 | sed 's/^.*Max frequency/  max frequency/'
        } > "$OUT"
    """,
)

# The cclib cells (examples/cclib; notes/design.md, "The cclib cells"): each
# has a stimulus that exercises the SV cell's contract and the trace of `tuna
# run` on it, checked against the cell's SystemVerilog by hand when it was
# written. `cclib-<cell>-trace` runs the stimulus by the cycle semantics and
# compares the trace with the golden; `cclib-<cell>-sim` runs it on the C++
# simulator and `cclib-<cell>-rtl` on the Verilator model, each against the
# cycle semantics' plain trace, as the `sim-*-stim` and `rtl-*-stim` tests
# do for the stimuli of stimuli/. Backticks as in `EXPECT_ERROR`.
depot.filegroup(
    name = "cclib-files",
    srcs = glob([
        "examples/cclib/*.stim",
        "examples/cclib/*.expected",
    ]),
)

[
    depot.command_test(
        name = "cclib-" + name + "-trace",
        script = """
            tmp="`mktemp -d`"
            trap 'rm -rf "$tmp"' EXIT
            dir="$(location :cclib-files)/examples/cclib"
            design="$(location :example-files)/examples/cclib/""" + name + """.tuna"
            "$(exe :tuna)" run "$design" --stimulus "$dir/""" + name + """.stim" > "$tmp/actual"
            diff -u "$dir/""" + name + """.expected" "$tmp/actual"
            head -n 1 "$tmp/actual"
        """,
    )
    for name in CCLIB
]

[
    depot.command_test(
        name = "cclib-" + name + "-sim",
        script = """
            tmp="`mktemp -d`"
            trap 'rm -rf "$tmp"' EXIT
            dir="$(location :cclib-files)/examples/cclib"
            design="$(location :example-files)/examples/cclib/""" + name + """.tuna"
            """ + SIM_TUNA + """ run --plain "$design" --stimulus "$dir/""" + name + """.stim" > "$tmp/expected"
            "$(exe :sim-""" + name + """)" --stimulus "$dir/""" + name + """.stim" > "$tmp/actual"
            diff -u "$tmp/expected" "$tmp/actual"
            echo "same trace: `wc -l < "$tmp/actual"` lines"
        """,
    )
    for name in CCLIB
]

[
    depot.command_test(
        name = "cclib-" + name + "-rtl",
        script = """
            tmp="`mktemp -d`"
            trap 'rm -rf "$tmp"' EXIT
""" + IN_RUN + """
            dir="$(location :cclib-files)/examples/cclib"
            design="$(location :example-files)/examples/cclib/""" + name + """.tuna"
            stim="`abs "$dir/""" + name + """.stim"`"
            """ + SIM_TUNA + """ run --plain --rtl "$design" --stimulus "$stim" > "$tmp/expected"
            in_run "$(location :rtl-""" + name + """)" --stimulus "$stim" > "$tmp/actual"
            if ! cmp -s "$tmp/expected" "$tmp/actual"; then
                diff -u "$tmp/expected" "$tmp/actual"
                exit 1
            fi
            echo "same trace: `wc -l < "$tmp/actual"` lines"
        """,
    )
    for name in CCLIB
]

# A stimulus that does not parse: `tuna run` and the simulator both exit with
# 2 and report the same line and message, after their own names.
depot.command_test(
    name = "sim-stim-errors",
    script = """
        tmp="`mktemp -d`"
        trap 'rm -rf "$tmp"' EXIT
        tuna="$(exe :tuna)"
        cpp_bin="$(exe :cpp--bin)"
        sim_io="$(exe :sim-io)"
        sim_two="$(exe :sim-twoClocks)"
        sim_calls="$(exe :sim-calls)"
        sim_corners="$(exe :sim-corners)"
        sim_wide="$(exe :sim-wideState)"
        # check <simulator> <tuna run's arguments> <expected message> <line>...
        check() {
            sim="$1"
            lean="$2"
            want="$3"
            shift 3
            printf '%s\\n' "$@" > "$tmp/bad.stim"
            s1=0
            e1="`$lean --stimulus "$tmp/bad.stim" 2>&1 >/dev/null`" || s1=$?
            s2=0
            e2="`"$sim" --stimulus "$tmp/bad.stim" 2>&1 >/dev/null`" || s2=$?
            printf '%s\\n' "$e1"
            if [ "$s1" -ne 2 ] || [ "$s2" -ne 2 ]; then
                echo "expected exit code 2 from both, got $s1 and $s2" >&2
                exit 1
            fi
            if [ "${e1#tuna: }" != "$tmp/bad.stim:$want" ]; then
                echo "expected $tmp/bad.stim:$want" >&2
                exit 1
            fi
            if [ "${e2#*: }" != "$tmp/bad.stim:$want" ]; then
                echo "the simulator says $e2" >&2
                exit 1
            fi
        }
        io="$tuna run --plain io"
        two="$tuna run --plain twoClocks"
        calls="$cpp_bin run --plain calls"
        corners="$cpp_bin run --plain corners"
        wide="$cpp_bin run --plain wideState"
        check "$sim_io" "$io" "1: expected tick or async, found tock" "tock clk"
        check "$sim_io" "$io" "2: expected a clock after tick" "tick clk" "tick # no clock"
        check "$sim_io" "$io" "1: no clock named clkB; the clocks are clk" "tick clkB"
        check "$sim_io" "$io" "1: no input or output named foo" "tick clk foo=1"
        check "$sim_io" "$io" "1: put needs a value, put=v" "tick clk put"
        check "$sim_io" "$io" "1: no reset named rst" "tick clk rst"
        check "$sim_io" "$io" "1: put given twice" "tick clk put=1 put=2"
        check "$sim_io" "$io" "1: expected a value after put=" "tick clk put="
        check "$sim_io" "$io" "1: expected a name before = in =5" "tick clk =5"
        check "$sim_io" "$io" "1: 0x is not a value" "tick clk put=0x"
        check "$sim_io" "$io" "1: 5# is not a value" "tick clk put=5#"
        check "$sim_io" "$io" "1: 12ab is not a value" "tick clk put=12ab"
        check "$sim_io" "$io" "1: put takes bits 8, not 0x05#4" "tick clk put=0x05#4"
        check "$sim_io" "$io" "1: put takes bits 8, not 0b101" "tick clk put=0b101"
        check "$sim_io" "$io" "1: put takes bits 8, not 1#99999999999999999999" \\
            "tick clk put=1#99999999999999999999"
        check "$sim_io" "$io" "3: 256 does not fit in 8 bits" "" "tick clk" "tick clk put=256"
        check "$sim_io" "$io" "1: 1 does not fit in 0 bits" "tick clk get=1"
        check "$sim_io" "$io" \\
            "1: 0x1000000000000000000000000000000000 does not fit in 8 bits" \\
            "tick clk put=0x1000000000000000000000000000000000"
        check "$sim_io" "$io" \\
            "1: 999999999999999999999999999999999999999999#8 does not fit in 8 bits" \\
            "tick clk put=999999999999999999999999999999999999999999#8"
        check "$sim_io" "$io" "1: async takes one reset" "async"
        check "$sim_two" "$two" "1: no reset named nope" "async nope"
        check "$sim_two" "$two" "1: async takes one reset" "async rstB rstB"
        check "$sim_two" "$two" "1: rstA is synchronous; assert it on a tick of clkA" "async rstA"
        check "$sim_two" "$two" "1: rstB is on clock clkB, not clkA" "tick clkA rstB"
        check "$sim_two" "$two" "1: rstA given twice" "tick clkA rstA rstA"
        check "$sim_two" "$two" "1: rstA is a reset, asserted without a value" "tick clkA rstA=1"
        check "$sim_two" "$two" "1: no clock named clk; the clocks are clkA, clkB" "tick clk"
        check "$sim_calls" "$calls" "1: zplus is on clock clkB, not clk" "tick clk zplus=1"
        check "$sim_corners" "$corners" \\
            "1: 340282366920938463463374607431768211456 does not fit in 128 bits" \\
            "tick clk wget=340282366920938463463374607431768211456"
        check "$sim_corners" "$corners" \\
            "1: 0x100000000000000000000000000000000#128 does not fit in 128 bits" \\
            "tick clk wget=0x100000000000000000000000000000000#128"
        check "$sim_corners" "$corners" "1: 0x10000000000000000000000000 does not fit in 100 bits" \\
            "tick clk wset=0x10000000000000000000000000"
        check "$sim_wide" "$wide" \\
            "1: 1606938044258990275541962092341162602522202993782792835301376 does not fit in 200 bits" \\
            "tick clk put=1606938044258990275541962092341162602522202993782792835301376"
        check "$sim_wide" "$wide" \\
            "2: 0x100000000000000000000000000000000000000000000000000#200 does not fit in 200 bits" \\
            "tick clk" "tick clk get=0x100000000000000000000000000000000000000000000000000#200"
        check "$sim_wide" "$wide" "1: put takes bits 200, not 0x5#8" "tick clk put=0x5#8"
        check "$sim_wide" "$wide" "1: put takes bits 200, not 0b101" "tick clk put=0b101"
    """,
)

# `tuna run` with a stimulus file: the formatted trace shows what each tick
# drives and asserts, and an asynchronous reset; without a cycle count the run
# is the stimulus, with one it is that many cycles.
depot.command_test(
    name = "cli-stimulus",
    script = """
        tuna="$(exe :tuna)"
        dir="$(location :stimulus-files)/stimuli"
        tmp="`mktemp -d`"
        trap 'rm -rf "$tmp"' EXIT
        "$tuna" run io --stimulus "$dir/io.stim" > "$tmp/io.out"
        cat "$tmp/io.out"
        grep -qxF 'cycle 2 @clk [put=0x05#8]' "$tmp/io.out"
        grep -qxF '  outputs: get = 0x05#8, put ok' "$tmp/io.out"
        "$tuna" run --flatten twoClocks --stimulus "$dir/twoClocks.stim" > "$tmp/two.out"
        grep -qxF 'async rstB' "$tmp/two.out"
        "$tuna" run twoClocks 2 --stimulus "$dir/twoClocks.stim" > "$tmp/two2.out"
        grep -qxF 'twoClocks: 4 events of a stimulus on clkA, clkB, mode fjfj' "$tmp/two2.out"
        grep -qxF 'final: { a := 0x02#8, s1 := 0x02#8, s2 := 0x02#8 }' "$tmp/two2.out"
    """,
)
