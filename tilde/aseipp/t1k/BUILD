# SPDX-FileCopyrightText: © 2026 Austin Seipp
# SPDX-License-Identifier: Apache-2.0

load("@root//buck/shims:shims.bzl", depot = "shims")
load("@root//src/fozzie:defs.bzl", "cxx_fuzz_binary")

# What is shared by T1K's implementations: the kernel, the C runtime, and
# the tests. spec/ is the Lean implementation and comp/ the self-hosted
# compiler, and the tests below run on both. See README.md.

# What both implementations share: the kernel, whose files they interpret
# in the order of their names before every program, and the VM's runtime,
# which t1k makes part of every C file it writes.
depot.filegroup(
    name = "kernel",
    srcs = glob(["kernel/*.t1"]),
    visibility = ["PUBLIC"],
)

# Every T1K source here, for comparing implementations on them
# (comp:tokens).
depot.filegroup(
    name = "sources",
    srcs = glob(["kernel/*.t1", "tests/**/*.t1"]),
    # A source that ends inside a string, without a final newline.
    srclint = {"whitespace_exclude": ["tests/lex/string-unfinished.t1"]},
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

# ThreadSanitizer, for the collector's thread and the program (docs/gc.md).
TSAN = ["-O1", "-fsanitize=thread"]

# The implementations the tests run on, with what each can do, as lit
# features: run (interpret a script), analyze (--analyze, --check), compile
# (-o and the rest), dump (--dump, docs/dumps.md). A test that needs more
# than run says so (REQUIRES:); one that compiles a program and runs it
# (%{exe}) runs everywhere, the program interpreted where it cannot be
# compiled (tests/interp-exe.sh).
# spec-run is spec as an interpreter alone would be tested, which keeps the
# suite usable by one; comp is t1kc, which interprets and analyses so far.
IMPLEMENTATIONS = {
    "spec": (":t1k", ["run", "analyze", "compile", "dump"]),
    "spec-run": (":t1k", ["run"]),
    "comp": ("//aseipp/t1k/comp:t1k", ["run", "analyze"]),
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

# gcbench, the collectors' benchmark in C (bench/gcbench.c), and
# bench/gcbench.sh, which runs it over workloads and tabulates.
depot.cxx_binary(
    name = "gcbench",
    srcs = ["bench/gcbench.c"],
    headers = glob(["rt/*.h", "rt/*.c"]),
    header_namespace = "",
    compiler_flags = ["-std=c11", "-O2", "-Wall", "-Wextra", "-Werror"],
)

# fuzz, for `buck2 run :fuzz -- FIRST COUNT`: differential fuzzing of
# spec interpreting, spec's compiled code and t1kc, on the programs of
# fuzz/gen.t1 for COUNT seeds from FIRST (fuzz/fuzz.sh); the test
# fuzz-seeds runs a few fixed seeds, the compiled code sanitized too.
depot.genrule(
    name = "fuzz-sh",
    srcs = ["fuzz/fuzz.sh"],
    out = "fuzz.sh",
    cmd = "cp $SRCS $OUT && chmod +x $OUT",
    executable = True,
)

depot.export_file(
    name = "fuzz-gen",
    src = "fuzz/gen.t1",
)

FUZZ_CC = "$(location :cc) -Wall -Wextra -Werror"

depot.command_alias(
    name = "fuzz",
    exe = ":fuzz-sh",
    args = ["$(exe :t1k)", "$(exe //aseipp/t1k/comp:t1k)", FUZZ_CC, "$(location :fuzz-gen)"],
)

# fuzz-mutate, for `buck2 run :fuzz-mutate -- FIRST COUNT`: the same
# comparisons on mutants of T1K's own sources and of the generator's
# programs, which fozzie's kermit makes (fuzz/README.md).
depot.export_file(
    name = "fuzz-dict",
    src = "fuzz/t1k.dict",
    visibility = ["PUBLIC"],
)

depot.command_alias(
    name = "fuzz-mutate",
    exe = ":fuzz-sh",
    args = [
        "--mutate",
        "$(exe root//src/fozzie/kermit/cli:kermit)",
        "$(location :fuzz-dict)",
        "$(location :sources)",
        "$(exe :t1k)",
        "$(exe //aseipp/t1k/comp:t1k)",
        FUZZ_CC,
        "$(location :fuzz-gen)",
    ],
)

# t1kc-fuzz: coverage-guided fuzzing of t1kc with fozzie (fuzz/README.md):
# t1kc compiled to C with the VM's coverage hooks, under ASan and UBSan,
# on T1K programs from the shared tests. `buck2 run :t1kc-fuzz -- --workdir
# DIR` runs a campaign; `buck2 test :t1kc-fuzz` a short one.
depot.genrule(
    name = "fuzz-kernel-bundle",
    srcs = glob(["kernel/*.t1"]),
    out = "kernel.bundle",
    cmd = "cd $SRCDIR && { echo '--fuzz --kernel kernel'; " +
          "for f in kernel/*.t1; do echo \"@ `wc -c <$f` $f\"; cat $f; done; echo '@@'; } >$OUT",
)

cxx_fuzz_binary(
    name = "t1kc-fuzz",
    srcs = [
        "fuzz/fozzie/t1kc_fuzz.c",
        "//aseipp/t1k/comp:t1kc-lib[c]",
    ],
    headers = {"t1kc.h": "//aseipp/t1k/comp:t1kc-lib[h]"},
    header_namespace = "",
    compiler_flags = ["-std=c11", "-O1", "-DT1K_COVERAGE"],
    corpus = [":sources"],
    dictionaries = [":fuzz-dict"],
    resources = {"kernel": ":fuzz-kernel-bundle"},
    # A program may take a while: t1kc interprets it and analyses it, all
    # sanitized. Its comparisons are many, and feed the dictionary. The
    # test runs a fixed number of inputs, so that it is the same each time.
    timeout_ms = 10000,
    cmp_capacity = 65536,
    duration_seconds = 0,
    runs = 500,
    jobs = 1,
)

depot.command_test(
    name = "fuzz-seeds",
    script = """
        $(exe :fuzz-sh) "$(exe :t1k)" "$(exe //aseipp/t1k/comp:t1k)" "{cc}" \
            "$(location :fuzz-gen)" 1 16 "{cc} -g {san}"
    """.format(cc = FUZZ_CC, san = " ".join(SANITIZE)),
)

INTERP_EXE = "sh $(location :interp-exe) %t1k -o %t"

# The shared tests, examples and benchmarks among them: each file in tests/
# is a lit test whose RUN: lines say how it runs and FileCheck directives
# what it prints (see tests/README.md). %t1k is the implementation; %{exe}
# compiles the test to the executable %t, and %{exe-san} does too with the
# sanitizers, which also trap on any use of what the collector freed;
# %{exe-tsan} with ThreadSanitizer, which reports any race between the
# program and the collector's thread.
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
            "exe-tsan": "%t1k --cc '%{cc} -g " + " ".join(TSAN) + "' -o %t" if "compile" in features else INTERP_EXE,
        },
        features = [impl] + features,
        # A source that ends inside a string, without a final newline.
        srclint = {"whitespace_exclude": ["tests/lex/string-unfinished.t1"]},
        tools = {"t1k": t1k},
    )
    for impl, (t1k, features) in IMPLEMENTATIONS.items()
]
