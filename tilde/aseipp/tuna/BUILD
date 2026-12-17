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
        "Tuna/Cycle.lean",
        "Tuna/Flat.lean",
        "Tuna/Flatten.lean",
        "Tuna/Kernel.lean",
        "Tuna/Lint.lean",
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
        "print fifoPipe",
        "flatten fifoPipe",
        "check twoClocks",
        "run collatzEhr 4",
        "fire oraat incr copy decr",
        "verilog memFwd",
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
