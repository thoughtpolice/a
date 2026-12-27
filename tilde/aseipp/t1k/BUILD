# SPDX-FileCopyrightText: © 2026 Austin Seipp
# SPDX-License-Identifier: Apache-2.0

load("@root//buck/shims:shims.bzl", depot = "shims")

# What is shared by T1K's implementations: the kernel, the C runtime, and
# the tests. comp0/ is the Lean implementation, which the tests below run;
# comp1/ is the self-hosted compiler, to come. See README.md.

# The core both implementations share: the kernel, kern.t1, and the VM's
# runtime, which t1k makes part of every C file it writes.
depot.filegroup(
    name = "core",
    srcs = glob(["core/*"]),
    visibility = ["PUBLIC"],
)

# t1k, comp0's command, with the kernel and runtime from this package, for
# `buck2 run :t1k -- ARGS`; --kernel and --runtime still win.
depot.command_alias(
    name = "t1k",
    exe = "//aseipp/t1k/comp0:t1k-bin",
    env = {
        "T1K_KERNEL": "$(location :core)/core/kern.t1",
        "T1K_RUNTIME": "$(location :core)/core",
    },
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
# feature for REQUIRES: and UNSUPPORTED:, and its t1k takes comp0's
# arguments. comp1 joins when t1kc can run them.
IMPLEMENTATIONS = {
    "comp0": ":t1k",
}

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
            "exe": "%t1k --cc '%{cc}' -o %t",
            "exe-san": "%t1k --cc '%{cc} -g " + " ".join(SANITIZE) + "' -o %t",
        },
        features = [impl],
        # A source that ends inside a string, without a final newline.
        srclint = {"whitespace_exclude": ["tests/lex/string-unfinished.t1"]},
        tools = {"t1k": t1k},
    )
    for impl, t1k in IMPLEMENTATIONS.items()
]
