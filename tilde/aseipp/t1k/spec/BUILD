# SPDX-FileCopyrightText: © 2026 Austin Seipp
# SPDX-License-Identifier: Apache-2.0

load("@root//buck/shims:shims.bzl", depot = "shims")

# spec, the Lean implementation of T1K: the interpreter, which is also the
# formal semantics, the flow analysis and the code generators. See
# ../README.md. The kernel, the runtime and the tests it must pass are the
# parent package's, shared with comp.
depot.lean.library(
    name = "t1k-lib",
    srcs = [
        "T1k.lean",
        "T1k/Analysis/Domain.lean",
        "T1k/Analysis/Flow.lean",
        "T1k/Arith.lean",
        "T1k/Code.lean",
        "T1k/Collect.lean",
        "T1k/Dispatch.lean",
        "T1k/Dump.lean",
        "T1k/Gen/Asm.lean",
        "T1k/Gen/Emit.lean",
        "T1k/Gen/Image.lean",
        "T1k/Gen/Layout.lean",
        "T1k/Gen/Opt.lean",
        "T1k/Gen/Reg.lean",
        "T1k/Gen/Select.lean",
        "T1k/Heap.lean",
        "T1k/Interp.lean",
        "T1k/Kernel.lean",
        "T1k/Lexer.lean",
        "T1k/Literal.lean",
        "T1k/Machine.lean",
        "T1k/Name.lean",
        "T1k/Semantics/Basic.lean",
        "T1k/Semantics/Core.lean",
        "T1k/Types.lean",
        "T1k/Value.lean",
    ],
    options = {"autoImplicit": False},
    package = "t1k",
    visibility = ["PUBLIC"],
    warnings_as_errors = True,
)

# The t1k command, which needs the kernel and the runtime: :spec runs it
# with both.
depot.lean.binary(
    name = "t1k-bin",
    srcs = ["Main.lean"],
    options = {"autoImplicit": False},
    visibility = ["PUBLIC"],
    warnings_as_errors = True,
    deps = [":t1k-lib"],
)

# t1k built in release mode wherever it is reached from: what the tests,
# the benchmarks and stage 0 run, three times as fast as a debug build.
# PACKAGE makes release the default for the targets here named on the
# command line; this covers the targets that depend on them.
depot.mode_binary(
    name = "t1k-release",
    actual = ":t1k-bin",
    mode = "release",
)

# The specification, runnable: t1k with the parent package's kernel and
# runtime, the package's default target (`buck2 run
# depot-tilde//aseipp/t1k/spec -- ARGS`); --kernel and --runtime still win.
depot.command_alias(
    name = "spec",
    exe = ":t1k-release",
    env = {
        "T1K_KERNEL": "$(location //aseipp/t1k:kernel)/kernel",
        "T1K_RUNTIME": "$(location //aseipp/t1k:rt)/rt",
    },
    visibility = ["PUBLIC"],
)

# Unit tests, `#guard`s checked while the modules elaborate, for what no
# program can observe; the shared tests (../tests/) test the rest.
depot.lean.test(
    name = "unit",
    srcs = [
        "Tests/Asm.lean",
        "Tests/Dispatch.lean",
        "Tests/Domain.lean",
        "Tests/Emit.lean",
        "Tests/Layout.lean",
        "Tests/Opt.lean",
        "Tests/Types.lean",
        "Tests/Value.lean",
    ],
    options = {"autoImplicit": False},
    warnings_as_errors = True,
    deps = [":t1k-lib"],
)
