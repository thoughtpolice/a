# SPDX-FileCopyrightText: © 2026 Austin Seipp
# SPDX-License-Identifier: Apache-2.0

load("@root//buck/shims:shims.bzl", depot = "shims")

# What is shared by T1K's implementations: the kernel, the C runtime, and
# the tests. spec/ is the Lean implementation, which the tests below run;
# comp/ is the self-hosted compiler, to come. See README.md.

# What both implementations share: the kernel, whose files they interpret
# in the order of their names before every program, and the VM's runtime,
# which t1k makes part of every C file it writes.
depot.filegroup(
    name = "kernel",
    srcs = glob(["kernel/*.t1"]),
    visibility = ["PUBLIC"],
)

depot.filegroup(
    name = "rt",
    srcs = glob(["rt/*"]),
    visibility = ["PUBLIC"],
)

# t1k, for `buck2 run :t1k -- ARGS`: the specification's command, with
# this package's kernel and runtime (spec:spec).
depot.alias(
    name = "t1k",
    actual = "//aseipp/t1k/spec:spec",
    visibility = ["PUBLIC"],
)

# The C compiler of the C++ toolchain, as a command for the tests.
depot.cxx_genrule(
    name = "cc",
    out = "cc",
    cmd = "echo '#!/bin/sh' >$OUT && echo 'exec $(cc) \"$@\"' >>$OUT && chmod +x $OUT",
)

SANITIZE = ["-fsanitize=address,undefined", "-fno-sanitize-recover=all", "-fno-omit-frame-pointer"]

# The implementations the shared tests run with, by name: each name is a
# feature for REQUIRES: and UNSUPPORTED:, and its t1k takes spec's
# arguments. comp joins when t1kc can run them.
# The implementations the tests run on, with what each can do, as lit
# features: run (interpret a script), analyze (--analyze, --check), compile
# (-o and the rest), dump (--dump, docs/dumps.md). A test that needs more
# than run says so (REQUIRES:); one that compiles a program and runs it
# (%{exe}) runs everywhere, the program interpreted where it cannot be
# compiled (tests/interp-exe.sh).
# spec-run is spec as an interpreter alone would be tested, which keeps the
# suite usable by one.
IMPLEMENTATIONS = {
    "spec": (":t1k", ["run", "analyze", "compile", "dump"]),
    "spec-run": (":t1k", ["run"]),
}

depot.export_file(
    name = "interp-exe",
    src = "tests/interp-exe.sh",
)

# coverage: what the tests cover of the kernel. It runs every test with spec
# collecting calls (T1K_COVERAGE), prints the report of tests/coverage.sh,
# and fails if a function no test calls is not among the known gaps,
# tests/coverage-gaps.txt, or one listed there is now called.
depot.export_file(
    name = "coverage-sh",
    src = "tests/coverage.sh",
)

depot.export_file(
    name = "coverage-gaps",
    src = "tests/coverage-gaps.txt",
)

depot.command_test(
    name = "coverage",
    script = """
        dir=`mktemp -d`
        trap 'rm -rf "$dir"' EXIT
        T1K_COVERAGE="$dir" $(exe :spec-tests) >/dev/null
        sh "$(location :coverage-sh)" "$dir" "$(location :coverage-gaps)"
    """,
)

# bench, for `buck2 run :bench`: times the benchmarks with spec
# (tests/bench/run.sh).
depot.genrule(
    name = "bench-sh",
    srcs = ["tests/bench/run.sh"],
    out = "run.sh",
    cmd = "cp $SRCS $OUT && chmod +x $OUT",
    executable = True,
)

depot.filegroup(
    name = "bench-files",
    srcs = glob(["tests/bench/*.t1", "tests/bench/*.in"]),
)

depot.command_alias(
    name = "bench",
    exe = ":bench-sh",
    args = ["$(exe :t1k)", "$(location :bench-files)/tests/bench"],
)

INTERP_EXE = "sh $(location :interp-exe) %t1k -o %t"

# The shared tests, examples and benchmarks among them: each file in tests/
# is a lit test whose RUN: lines say how it runs and FileCheck directives
# what it prints (see tests/README.md). %t1k is the implementation; %{exe}
# compiles the test to the executable %t, and %{exe-san} does too with the
# sanitizers, which also trap on any use of what the collector freed.
[
    depot.filecheck.lit(
        name = impl + "-tests",
        srcs = glob(["tests/**/*.t1"]),
        data = glob([
            "tests/**/*.c",
            "tests/**/*.in",
            "tests/**/*.out",
        ]),
        defines = {
            "cc": "$(location :cc) -Wall -Wextra -Werror",
            "exe": "%t1k --cc '%{cc}' -o %t" if "compile" in features else INTERP_EXE,
            "exe-san": "%t1k --cc '%{cc} -g " + " ".join(SANITIZE) + "' -o %t" if "compile" in features else INTERP_EXE,
        },
        features = [impl] + features,
        # A source that ends inside a string, without a final newline.
        srclint = {"whitespace_exclude": ["tests/lex/string-unfinished.t1"]},
        tools = {"t1k": t1k},
    )
    for impl, (t1k, features) in IMPLEMENTATIONS.items()
]
