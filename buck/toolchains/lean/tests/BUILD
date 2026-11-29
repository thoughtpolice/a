# SPDX-FileCopyrightText: © 2026 Austin Seipp
# SPDX-License-Identifier: Apache-2.0

load("@root//buck/shims:shims.bzl", depot = "shims")

# Two Lean libraries (one with its @[extern] function in C), a Lean program
# using both, proofs, and a C++ program calling into Lean.

depot.lean.library(
    name = "greeting",
    srcs = [
        "Greeting.lean",
        "Greeting/Basic.lean",
    ],
)

depot.cxx_library(
    name = "native-c",
    srcs = ["native.c"],
    deps = ["toolchains//lean:headers"],
)

# Precompiled, so :native-eval can run mulAdd while it elaborates; the
# interpreter cannot run an @[extern] function on its own.
depot.lean.library(
    name = "native",
    srcs = ["Native.lean"],
    precompile = True,
    deps = [
        ":greeting",
        ":native-c",
    ],
)

# One precompiled library whose modules run each other's native code.
depot.lean.library(
    name = "native-local",
    srcs = [
        "NativeLocal/Eval.lean",
        "NativeLocal/Ffi.lean",
    ],
    precompile = True,
    deps = [
        ":greeting",
        ":native-c",
    ],
)

depot.lean.test(
    name = "native-eval",
    srcs = ["NativeEval.lean"],
    deps = [":native"],
)

depot.lean.binary(
    name = "hello",
    srcs = ["Main.lean"],
    deps = [
        ":greeting",
        ":native",
    ],
)

# Backticks because `$(` is buck2's own macro syntax here.
depot.command_test(
    name = "hello-output",
    script = """
        out="`$(exe :hello)`"
        printf '%s\\n' "$out"
        case "$out" in
            *"hello, lean (42)"*"mulAdd 6 7 0 = 42"*) ;;
            *) echo "unexpected output" >&2; exit 1 ;;
        esac
    """,
)

# The same program as a test, which passes because it exits 0 without
# arguments.
depot.lean.test(
    name = "hello-test",
    srcs = ["Main.lean"],
    executable = True,
    deps = [
        ":greeting",
        ":native",
    ],
)

# split_codegen, kept to a program whose every module takes it, and whose
# code needs nothing from the standard library's code generator data. The
# toolchain's README says why it goes no further.
depot.lean.test(
    name = "split-codegen",
    srcs = [
        "Split/Main.lean",
        "Split/Shapes.lean",
    ],
    executable = True,
    split_codegen = True,
)

depot.lean.test(
    name = "proofs",
    srcs = ["Proofs.lean"],
    deps = [":greeting"],
)

# Two libraries for granular_test.py: building the one module of
# :granular-lib must compile Granular.Xyz and never ask for Granular.Unused.
depot.lean.library(
    name = "granular-other",
    srcs = [
        "Granular/Unused.lean",
        "Granular/Xyz.lean",
    ],
)

depot.lean.library(
    name = "granular-lib",
    srcs = ["Granular/Abc.lean"],
    deps = [":granular-other"],
)

depot.python_binary(
    name = "granular-test",
    main = "granular_test.py",
)

# Queries the action graph behind Granular.Abc through the shared Buck daemon
# (like lsp:smoke), so it needs the checkout rather than declared inputs. The
# query runs the actions that parse each library's import headers, so
# `prebuild` builds the two libraries, and with them the toolchain and the
# action helper, before the test starts.
depot.run_test(
    name = "granular",
    ci_srcs = ["buck/toolchains/lean/**"],
    dep = ":granular-test",
    env = depot.shared_daemon_env,
    prebuild = [
        ":granular-lib",
        ":granular-other",
    ],
)

depot.python_binary(
    name = "build-mode-test",
    main = "build_mode_test.py",
)

# Queries how the generated C is configured in debug and release mode,
# through the shared Buck daemon (like :granular).
depot.run_test(
    name = "build-mode",
    ci_srcs = ["buck/toolchains/lean/**"],
    dep = ":build-mode-test",
    env = depot.shared_daemon_env,
)

depot.cxx_binary(
    name = "interop",
    srcs = ["interop.cpp"],
    deps = [":greeting"],
)

depot.run_test(
    name = "interop-test",
    dep = ":interop",
)
