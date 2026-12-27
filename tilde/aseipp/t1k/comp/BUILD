# SPDX-FileCopyrightText: © 2026 Austin Seipp
# SPDX-License-Identifier: Apache-2.0

load("@root//buck/shims:shims.bzl", depot = "shims")

# comp, the self-hosted T1K compiler: t1kc, a T1K program that spec
# compiles to C. See README.md.

# t1kc's sources, interpreted in this order after the kernel: the modules,
# in the order of docs/selfhost.md, then the entry point.
SRCS = [
    "lex.t1",
    "bundle.t1",
    "value.t1",
    "types.t1",
    "heap.t1",
    "dispatch.t1",
    "code.t1",
    "machine.t1",
    "interp.t1",
    "boot.t1",
    "dump.t1",
    "domain.t1",
    "analysis.t1",
    "checks.t1",
    "layout.t1",
    "image.t1",
    "rcode.t1",
    "lower.t1",
    "opt.t1",
    "select.t1",
    "emit.t1",
    "t1kc.t1",
]

# Stage 0: spec's t1k compiles t1kc to one C file. Stage 1, t1kc compiling
# the same sources, must write the same file (docs/selfhost.md,
# "Bootstrapping"). t1kc's std::int is 64 bits; its heap, which sizes
# itself (docs/gc.md), holds the world it interprets, which the kernel
# alone makes 8 MB.
depot.genrule(
    name = "stage0-c",
    srcs = SRCS,
    out = "t1kc.c",
    cmd = "$(exe //aseipp/t1k:t1k) --target p64 --int-bits 64 -o $OUT " +
          " ".join(["$SRCDIR/" + s for s in SRCS]) + " >/dev/null",
)

# t1kc for a C host, the fuzzer's (fuzz/fozzie): without a main, with the
# header that declares its descriptor and context.
depot.genrule(
    name = "t1kc-lib",
    srcs = SRCS,
    outs = {
        "c": ["t1kc.c"],
        "h": ["t1kc.h"],
    },
    cmd = "$(exe //aseipp/t1k:t1k) --target p64 --int-bits 64 -c --prefix t1kc " +
          "--header $OUT/t1kc.h -o $OUT/t1kc.c " +
          " ".join(["$SRCDIR/" + s for s in SRCS]) + " >/dev/null",
    visibility = ["PUBLIC"],
)

depot.cxx_binary(
    name = "t1kc",
    srcs = [":stage0-c"],
    # Optimized whatever the build mode: t1kc is the VM's largest program,
    # and what the tests and the benchmarks run.
    compiler_flags = ["-std=c11", "-O2", "-momit-leaf-frame-pointer", "-Wall", "-Wextra", "-Werror"],
    visibility = ["PUBLIC"],
)

# t1k, t1kc with spec's command line, as the tests run implementations
# (t1k.sh): it interprets the files after the kernel.
depot.genrule(
    name = "t1k-sh",
    srcs = ["t1k.sh"],
    out = "t1k.sh",
    cmd = "cp $SRCS $OUT && chmod +x $OUT",
    executable = True,
)

depot.command_alias(
    name = "t1k",
    exe = ":t1k-sh",
    args = ["$(exe :t1kc)", "$(location //aseipp/t1k:kernel)/kernel"],
    visibility = ["PUBLIC"],
)

# tokens: t1kc's lexer against spec's, on every source of the tests and
# the kernel (compare-tokens.sh).
depot.export_file(
    name = "compare-tokens",
    src = "compare-tokens.sh",
)

depot.command_test(
    name = "tokens",
    script = """
        sh "$(location :compare-tokens)" "$(exe //aseipp/t1k:t1k)" "$(exe :t1kc)" \
            "$(location //aseipp/t1k:sources)"
    """,
)

# code, analysis and check: t1kc against spec on every test (compare.sh):
# the code each builds, the call graph the analysis finds, what --check
# says, with the warnings and errors.
depot.export_file(
    name = "compare",
    src = "compare.sh",
)

[
    depot.command_test(
        name = name,
        script = """
            sh "$(location :compare)" "$(exe //aseipp/t1k:t1k)" "$(exe :t1kc)" \\
                "$(location //aseipp/t1k:sources)" {opts}
        """.format(opts = opts),
    )
    for name, opts in [
        ("code", "--dump code"),
        ("analysis", "--dump analysis"),
        ("check", "--check"),
    ]
]

# c: t1kc's code generator against spec's on every test (compare-c.sh), the
# same C byte for byte: for this machine, for 32-bit pointers, and for i386
# with a 16-bit std::int and no main.
depot.export_file(
    name = "compare-c",
    src = "compare-c.sh",
)

[
    depot.command_test(
        name = name,
        script = """
            sh "$(location :compare-c)" "$(exe //aseipp/t1k:t1k)" "$(exe :t1kc)" \\
                "$(location //aseipp/t1k:sources)" "$(location //aseipp/t1k:rt)/rt" {opts}
        """.format(opts = opts),
    )
    for name, opts in [
        ("c", ""),
        ("c-p32", "--target p32"),
        ("c-embedded", "--target i386 --int-bits 16 -c --prefix t"),
    ]
]
