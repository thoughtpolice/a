# SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
# SPDX-License-Identifier: Apache-2.0

load("@root//buck/shims:shims.bzl", depot = "shims")

# Tuna, the core IR of a rule-based hardware language. See notes/design.md.

depot.lean.library(
    name = "tuna-lib",
    srcs = [
        "Tuna.lean",
        "Tuna/Circuit.lean",
        "Tuna/Compile.lean",
        "Tuna/Cpp.lean",
        "Tuna/Cycle.lean",
        "Tuna/Elab.lean",
        "Tuna/Externs.lean",
        "Tuna/Flat.lean",
        "Tuna/Flatten.lean",
        "Tuna/Kernel.lean",
        "Tuna/Lint.lean",
        "Tuna/Parse.lean",
        "Tuna/Pretty.lean",
        "Tuna/Prims.lean",
        "Tuna/Proofs/Compile.lean",
        "Tuna/Proofs/Flatten.lean",
        "Tuna/Proofs/FlattenCycle.lean",
        "Tuna/Proofs/FlattenKernel.lean",
        "Tuna/Proofs/Oraat.lean",
        "Tuna/Proofs/OraatTree.lean",
        "Tuna/Proofs/Refinement.lean",
        "Tuna/Proofs/Spec.lean",
        "Tuna/Spec.lean",
        "Tuna/State.lean",
        "Tuna/Stimulus.lean",
        "Tuna/Surface.lean",
        "Tuna/Syntax.lean",
        "Tuna/Theorems.lean",
        "Tuna/Types.lean",
        "Tuna/Verilog.lean",
        "Tuna/WellFormed.lean",
    ],
    options = {"autoImplicit": False},
    package = "tuna",
    visibility = ["PUBLIC"],
    warnings_as_errors = True,
)

# The programs of the Kôika paper and a few more, as designs. Tests and later
# steps use them; the library stays free of examples.
depot.lean.library(
    name = "tuna-examples",
    srcs = ["Tuna/Examples.lean"],
    options = {"autoImplicit": False},
    package = "tuna_examples",
    visibility = ["PUBLIC"],
    warnings_as_errors = True,
    deps = [":tuna-lib"],
)

# What the `tuna` program does, as a function from its arguments to its
# output, so tests can run it while they elaborate.
depot.lean.library(
    name = "tuna-driver",
    srcs = ["Tuna/Driver.lean"],
    options = {"autoImplicit": False},
    package = "tuna_driver",
    visibility = ["PUBLIC"],
    warnings_as_errors = True,
    deps = [
        ":tuna-examples",
        ":tuna-lib",
    ],
)

depot.lean.binary(
    name = "tuna",
    srcs = ["Main.lean"],
    options = {"autoImplicit": False},
    warnings_as_errors = True,
    deps = [":tuna-driver"],
)

depot.lean.test(
    name = "types",
    srcs = ["Test/Types.lean"],
    options = {"autoImplicit": False},
    warnings_as_errors = True,
    deps = [":tuna-lib"],
)

depot.lean.test(
    name = "prims",
    srcs = ["Test/Prims.lean"],
    options = {"autoImplicit": False},
    warnings_as_errors = True,
    deps = [":tuna-lib"],
)

depot.lean.test(
    name = "syntax",
    srcs = ["Test/Syntax.lean"],
    options = {"autoImplicit": False},
    warnings_as_errors = True,
    deps = [":tuna-lib"],
)

depot.lean.test(
    name = "examples",
    srcs = ["Test/Examples.lean"],
    options = {"autoImplicit": False},
    warnings_as_errors = True,
    deps = [
        ":tuna-examples",
        ":tuna-lib",
    ],
)

depot.lean.test(
    name = "kernel",
    srcs = ["Test/Kernel.lean"],
    options = {"autoImplicit": False},
    warnings_as_errors = True,
    deps = [
        ":tuna-examples",
        ":tuna-lib",
    ],
)

depot.lean.test(
    name = "cycle",
    srcs = ["Test/Cycle.lean"],
    options = {"autoImplicit": False},
    warnings_as_errors = True,
    deps = [
        ":tuna-examples",
        ":tuna-lib",
    ],
)

depot.lean.test(
    name = "wellformed",
    srcs = ["Test/WellFormed.lean"],
    options = {"autoImplicit": False},
    warnings_as_errors = True,
    deps = [
        ":tuna-examples",
        ":tuna-lib",
    ],
)

depot.lean.test(
    name = "oraat",
    srcs = ["Test/Oraat.lean"],
    options = {"autoImplicit": False},
    warnings_as_errors = True,
    deps = [
        ":tuna-examples",
        ":tuna-lib",
    ],
)

depot.lean.test(
    name = "refinement",
    srcs = ["Test/Refinement.lean"],
    options = {"autoImplicit": False},
    warnings_as_errors = True,
    deps = [
        ":tuna-examples",
        ":tuna-lib",
    ],
)

depot.lean.test(
    name = "circuit",
    srcs = ["Test/Circuit.lean"],
    options = {"autoImplicit": False},
    warnings_as_errors = True,
    deps = [":tuna-lib"],
)

depot.lean.test(
    name = "compile",
    srcs = ["Test/Compile.lean"],
    options = {"autoImplicit": False},
    warnings_as_errors = True,
    deps = [
        ":tuna-examples",
        ":tuna-lib",
    ],
)

depot.lean.test(
    name = "verilog",
    srcs = ["Test/Verilog.lean"],
    options = {"autoImplicit": False},
    warnings_as_errors = True,
    deps = [
        ":tuna-driver",
        ":tuna-examples",
        ":tuna-lib",
    ],
)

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
    options = {"autoImplicit": False},
    warnings_as_errors = True,
    deps = [":tuna-lib"],
)

depot.lean.test(
    name = "theorems",
    srcs = ["Test/Theorems.lean"],
    options = {"autoImplicit": False},
    warnings_as_errors = True,
    deps = [":tuna-lib"],
)

depot.lean.test(
    name = "pretty",
    srcs = ["Test/Pretty.lean"],
    options = {"autoImplicit": False},
    warnings_as_errors = True,
    deps = [
        ":tuna-examples",
        ":tuna-lib",
    ],
)

depot.lean.test(
    name = "flatten",
    srcs = ["Test/Flatten.lean"],
    options = {"autoImplicit": False},
    warnings_as_errors = True,
    deps = [
        ":tuna-examples",
        ":tuna-lib",
    ],
)

depot.lean.test(
    name = "driver",
    srcs = ["Test/Driver.lean"],
    options = {"autoImplicit": False},
    warnings_as_errors = True,
    deps = [
        ":tuna-driver",
        ":tuna-examples",
        ":tuna-lib",
    ],
)

# The concrete syntax read back: round trips, layout, errors, design files.
depot.lean.test(
    name = "parse",
    srcs = ["Test/Parse.lean"],
    options = {"autoImplicit": False},
    warnings_as_errors = True,
    deps = [
        ":tuna-driver",
        ":tuna-examples",
        ":tuna-lib",
    ],
)

# Stimuli: the parser's words, values, events and errors, runs of cycles, and
# `tuna run --stimulus`.
depot.lean.test(
    name = "stimulus",
    srcs = ["Test/Stimulus.lean"],
    options = {"autoImplicit": False},
    warnings_as_errors = True,
    deps = [
        ":tuna-driver",
        ":tuna-examples",
        ":tuna-lib",
    ],
)

# The library of externs: their specifications (latency, refusal, the order
# of calls in a cycle), `tuna externs` and what `tuna check` says of externs
# the library does not cover.
depot.lean.test(
    name = "externs",
    srcs = ["Test/Externs.lean"],
    options = {"autoImplicit": False},
    warnings_as_errors = True,
    deps = [
        ":tuna-driver",
        ":tuna-examples",
        ":tuna-lib",
    ],
)

# The SystemVerilog modules of the library's externs, sv/tuna_externs.sv.
depot.filegroup(
    name = "sv-files",
    srcs = glob(["sv/*.sv"]),
)

# The library's modules against the emitter: sv/tuna_externs.sv is
# `Externs.verilogFile`, every module declares the ports the emitter connects,
# and every library instance it prints connects exactly those. No
# SystemVerilog tool is in the build graph, so nothing here elaborates them.
# `:verilog-externs--bin -- print` prints the file.
depot.lean.test(
    name = "verilog-externs",
    srcs = ["Test/VerilogExterns.lean"],
    args = [
        "check",
        "$(location :sv-files)/sv/tuna_externs.sv",
    ],
    executable = True,
    options = {"autoImplicit": False},
    warnings_as_errors = True,
    deps = [
        ":tuna-driver",
        ":tuna-examples",
        ":tuna-lib",
    ],
)

# The C++ simulator: names, the plain trace, goldens of the generated code,
# and designs for the `sim-*` targets below, which `:cpp--bin` prints.
depot.lean.test(
    name = "cpp",
    srcs = ["Test/Cpp.lean"],
    args = ["list"],
    executable = True,
    options = {"autoImplicit": False},
    warnings_as_errors = True,
    deps = [
        ":tuna-driver",
        ":tuna-examples",
        ":tuna-lib",
    ],
)

# The program itself, run with each command line, named after the command;
# each passes if it exits 0.
[
    depot.lean.test(
        name = "cli-" + command.split(" ")[0],
        srcs = ["Main.lean"],
        args = command.split(" "),
        executable = True,
        options = {"autoImplicit": False},
        warnings_as_errors = True,
        deps = [":tuna-driver"],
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

# An unknown example or rule is an error: a message on standard error and
# exit code 2. Backticks because `$(` is buck2's own macro syntax here.
depot.command_test(
    name = "cli-errors",
    script = """
        tuna="$(exe :tuna)"
        expect_error() {
            status=0
            err="`"$tuna" "$@" 2>&1 >/dev/null`" || status=$?
            printf 'tuna %s: exit %s: %s\n' "$*" "$status" "$err"
            if [ "$status" -ne 2 ]; then
                echo "expected exit code 2" >&2
                exit 1
            fi
        }
        expect_error print noSuchExample
        case "$err" in
            *"no example named noSuchExample"*) ;;
            *) echo "unexpected message" >&2; exit 1 ;;
        esac
        expect_error fire oraat incr noSuchRule
        case "$err" in
            *"oraat has no rule named noSuchRule"*) ;;
            *) echo "unexpected message" >&2; exit 1 ;;
        esac
    """,
)

# The design files of examples/, in the concrete syntax.
depot.filegroup(
    name = "example-files",
    srcs = glob(["examples/*.tuna"]),
)

# The program on the design files: each parses, prints and runs as the example
# it is written after does, and every other command takes it. `dma`, whose
# externs are the library's, also runs its stimulus as the example does, and
# compiles to the same simulator.
depot.command_test(
    name = "cli-files",
    script = """
        tuna="$(exe :tuna)"
        dir="$(location :example-files)/examples"
        for example in collatz fifoPipe memSum dma; do
            file="$dir/$example.tuna"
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
    """,
)

# A design file that does not elaborate (an unknown instance, a memory larger
# than the backends support), or cannot be read, is an error: a message on
# standard error and exit code 2. Backticks as in `cli-errors`.
depot.command_test(
    name = "cli-file-errors",
    script = """
        tuna="$(exe :tuna)"
        tmp="`mktemp -d`"
        trap 'rm -rf "$tmp"' EXIT
        printf 'design bad\\nclock clk\\nmodule top : {}\\n  rule r @clk =\\n    nope.rd0\\n' \
            > "$tmp/bad.tuna"
        expect_error() {
            status=0
            err="`"$tuna" "$@" 2>&1 >/dev/null`" || status=$?
            printf 'tuna %s: exit %s: %s\\n' "$*" "$status" "$err"
            if [ "$status" -ne 2 ]; then
                echo "expected exit code 2" >&2
                exit 1
            fi
        }
        expect_error print "$tmp/bad.tuna"
        case "$err" in
            *"bad.tuna:5:5: unknown instance nope; the module has no instances"*) ;;
            *) echo "unexpected message" >&2; exit 1 ;;
        esac
        expect_error run "$tmp/missing.tuna"
        case "$err" in
            *"cannot read $tmp/missing.tuna"*) ;;
            *) echo "unexpected message" >&2; exit 1 ;;
        esac
        # A memory larger than the backends support, refused with their message.
        printf 'design big\\nclock clk\\nmodule top : {}\\n  mem m : [bits 21] bits 8 @clk\\n' \
            > "$tmp/big.tuna"
        expect_error check "$tmp/big.tuna"
        case "$err" in
            *"big.tuna:4:3: memory m has 2 ^ 21 entries (up to 2 ^ 20 are supported)"*) ;;
            *) echo "unexpected message" >&2; exit 1 ;;
        esac
    """,
)

# A design file whose externs the library does not cover: `tuna check` reports
# each, an unknown name or an interface that differs from the library's and
# how (methods on more than one clock among others), and exits with 1, as for
# a problem. A library extern on a clock of the design's choosing is bound.
depot.command_test(
    name = "cli-extern-errors",
    script = """
        tuna="$(exe :tuna)"
        tmp="`mktemp -d`"
        trap 'rm -rf "$tmp"' EXIT
        cat > "$tmp/bad.tuna" <<'END'
design bad
clock clk
clock sys
module top : {}
  reg r : bits 32 @clk = 0
  extern mem = dram : { value data : unit -> bits 32 @clk }
  extern m2 = ddr : { value valid : unit -> bool @clk; value data : unit -> bits 16 @clk; action deq : unit @clk; action write : bits 48 @clk; action read : bits 16 @clk }
  extern t = tick : { value count : unit -> bits 32 @sys }
  extern rng = random : { value value : unit -> bits 32 @clk; action seed : bits 32 @sys }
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
        expect "  unbound extern: mem = dram: no extern named dram; the library has tick, random, ddr (tuna externs)"
        expect "  unbound extern: m2 = ddr: not the interface of ddr: value data must return bits 32, not bits 16; the action methods must come in the order deq, read, write"
        expect "  unbound extern: rng = random: not the interface of random: methods on more than one clock, clk, sys, where random's are on one"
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
    "fjfjViolation",
    "twoClocks",
    "io",
    "memSum",
    "memFwd",
    "memConflict",
]

SIM_DESIGNS = [
    "ops",
    "ports",
    "methods",
    "corners",
    "bigMem",
    "wideOps",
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

[
    depot.genrule(
        name = "cpp-" + example,
        out = example + ".cpp",
        cmd = "$(exe :tuna) cpp --flatten " + example + " > $OUT",
    )
    for example in SIM_EXAMPLES + SIM_LIBRARY + [
        "pipeline",
        "resetDomains",
    ]
]

[
    depot.genrule(
        name = "cpp-" + design,
        out = design + ".cpp",
        cmd = "$(exe :cpp--bin) cpp " + design + " > $OUT",
    )
    for design in SIM_DESIGNS + [
        "calls",
        "wideState",
    ]
]

[
    depot.cxx_binary(
        name = "sim-" + name,
        srcs = [":cpp-" + name],
        compiler_flags = SIM_FLAGS,
        deps = [":tuna-externs"],
    )
    for name in SIM_EXAMPLES + SIM_LIBRARY + SIM_DESIGNS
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
    for (name, externs) in [
        ("pipeline", "PipelineExterns.cpp"),
        ("resetDomains", "ResetDomainsExterns.cpp"),
        ("calls", "CallsExterns.cpp"),
        ("wideState", "WideExterns.cpp"),
    ]
]

# Backticks because `$(` is buck2's own macro syntax here.
[
    depot.command_test(
        name = "sim-" + name + "-trace",
        script = """
            tmp="`mktemp -d`"
            trap 'rm -rf "$tmp"' EXIT
            """ + expected + """ > "$tmp/expected"
            "$(exe :sim-""" + name + """)" """ + cycles + """ > "$tmp/actual"
            diff -u "$tmp/expected" "$tmp/actual"
            head -n 3 "$tmp/actual"
        """,
    )
    for (name, expected, cycles) in [
        (
            example,
            '"$(exe :tuna)" run --plain --flatten ' + example + " 8",
            "8",
        )
        for example in SIM_EXAMPLES + [
            "pipeline",
            "resetDomains",
        ]
    ] + [
        (
            example,
            '"$(exe :tuna)" run --plain --flatten ' + example + " 80",
            "80",
        )
        for example in SIM_LIBRARY
    ] + [
        (
            design,
            '"$(exe :cpp--bin)" run ' + design + " 32",
            "32",
        )
        for design in SIM_DESIGNS + [
            "calls",
            "wideState",
        ]
    ]
]

# The stimuli of stimuli/, which drive inputs and assert resets (see
# notes/design.md, "Simulator (C++)").
depot.filegroup(
    name = "stimulus-files",
    srcs = glob(["stimuli/*.stim"]),
)

# Each stimulus run by the cycle semantics (`tuna run --plain --flatten`, or
# `cpp--bin run` for the designs of Test/Cpp.lean) and by the simulator, as it
# is, cut to 3 cycles and padded to 12: the traces are the same. Backticks as
# in the `sim-*-trace` tests.
[
    depot.command_test(
        name = "sim-" + name + "-stim",
        script = """
            tmp="`mktemp -d`"
            trap 'rm -rf "$tmp"' EXIT
            stim="$(location :stimulus-files)/stimuli/""" + name + """.stim"
            for n in "" 3 12; do
                """ + expected + """ $n --stimulus "$stim" > "$tmp/expected"
                "$(exe :sim-""" + name + """)" $n --stimulus "$stim" > "$tmp/actual"
                diff -u "$tmp/expected" "$tmp/actual"
                echo "same trace for $n cycles: `wc -l < "$tmp/actual"` lines"
            done
        """,
    )
    for (name, expected) in [
        ("io", '"$(exe :tuna)" run --plain --flatten io'),
        ("twoClocks", '"$(exe :tuna)" run --plain --flatten twoClocks'),
        ("calls", '"$(exe :cpp--bin)" run calls'),
        ("methods", '"$(exe :cpp--bin)" run methods'),
        ("corners", '"$(exe :cpp--bin)" run corners'),
        ("wideState", '"$(exe :cpp--bin)" run wideState'),
        ("dma", '"$(exe :tuna)" run --plain --flatten dma'),
        ("clockDomains", '"$(exe :tuna)" run --plain --flatten clockDomains'),
        ("resetDomains", '"$(exe :tuna)" run --plain --flatten resetDomains'),
    ]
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
        calls="$cpp_bin run calls"
        corners="$cpp_bin run corners"
        wide="$cpp_bin run wideState"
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
