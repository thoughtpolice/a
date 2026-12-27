# SPDX-FileCopyrightText: © 2026 Austin Seipp
# SPDX-License-Identifier: Apache-2.0

load("@root//buck/shims:shims.bzl", depot = "shims")

# The T1K implementation: the interpreter, which is also the formal
# semantics, and (later) the analysis and code generators. See README.md.
depot.lean.library(
    name = "t1k-lib",
    srcs = [
        "T1k.lean",
        "T1k/Analysis/Domain.lean",
        "T1k/Analysis/Flow.lean",
        "T1k/Arith.lean",
        "T1k/Code.lean",
        "T1k/Dispatch.lean",
        "T1k/Heap.lean",
        "T1k/Interp.lean",
        "T1k/Kernel.lean",
        "T1k/Lexer.lean",
        "T1k/Literal.lean",
        "T1k/Machine.lean",
        "T1k/Name.lean",
        "T1k/Semantics/Basic.lean",
        "T1k/Types.lean",
        "T1k/Value.lean",
    ],
    options = {"autoImplicit": False},
    package = "t1k",
    visibility = ["PUBLIC"],
    warnings_as_errors = True,
)

depot.lean.binary(
    name = "t1k",
    srcs = ["Main.lean"],
    options = {"autoImplicit": False},
    warnings_as_errors = True,
    deps = [":t1k-lib"],
)

# Unit tests: `#guard`s and theorems checked while the modules elaborate.
depot.lean.test(
    name = "unit",
    srcs = [
        "Tests/Arith.lean",
        "Tests/Code.lean",
        "Tests/Dispatch.lean",
        "Tests/Domain.lean",
        "Tests/Heap.lean",
        "Tests/Interp.lean",
        "Tests/Lexer.lean",
        "Tests/Literal.lean",
        "Tests/Machine.lean",
        "Tests/Name.lean",
        "Tests/Types.lean",
        "Tests/Value.lean",
    ],
    options = {"autoImplicit": False},
    warnings_as_errors = True,
    deps = [":t1k-lib"],
)

depot.export_file(
    name = "kern",
    src = "kern.t1",
    visibility = ["PUBLIC"],
)

depot.filegroup(
    name = "conformance-files",
    srcs = glob([
        "conformance/*",
        "examples/*",
    ]),
)

# The language, end to end: each conformance/NAME.t1 and examples/NAME.t1
# run by t1k with the kernel, its output compared with NAME.out (or its
# error with NAME.err).
depot.command_test(
    name = "conformance",
    script = """
        files="$(location :conformance-files)"
        "$files/conformance/run.sh" "$(exe :t1k)" "$(location :kern)" \\
            "$files/conformance" "$files/examples"
    """,
)
