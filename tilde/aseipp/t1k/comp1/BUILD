# SPDX-FileCopyrightText: © 2026 Austin Seipp
# SPDX-License-Identifier: Apache-2.0

load("@root//buck/shims:shims.bzl", depot = "shims")

# comp1, the self-hosted T1K compiler: t1kc, a T1K program that comp0
# compiles to C. Not written yet; see README.md.

# t1kc's sources, interpreted in this order after the kernel: the modules,
# in the order of docs/selfhost.md, then the entry point.
SRCS = [
    "lex.t1",
    "value.t1",
    "types.t1",
    "heap.t1",
    "dispatch.t1",
    "machine.t1",
    "analysis.t1",
    "gen.t1",
    "t1kc.t1",
]

# Stage 0: comp0's t1k compiles t1kc to one C file. Stage 1, t1kc compiling
# the same sources, must write the same file (docs/selfhost.md,
# "Bootstrapping").
depot.genrule(
    name = "stage0-c",
    srcs = SRCS,
    out = "t1kc.c",
    cmd = "$(exe //aseipp/t1k:t1k) --target p64 -o $OUT " +
          " ".join(["$SRCDIR/" + s for s in SRCS]) + " >/dev/null",
)

depot.cxx_binary(
    name = "t1kc",
    srcs = [":stage0-c"],
    compiler_flags = ["-std=c11", "-Wall", "-Wextra", "-Werror"],
    visibility = ["PUBLIC"],
)

# Until t1kc is written: stage 0 builds, and its result runs.
depot.command_test(
    name = "stage0",
    script = """
        diff -u <(echo "t1kc: not written yet; comp0's t1k is the T1K compiler") \\
            <("$(exe :t1kc)" </dev/null)
    """,
)
