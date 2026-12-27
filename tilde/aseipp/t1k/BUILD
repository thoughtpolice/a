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
        "T1k/Gen/Asm.lean",
        "T1k/Gen/Emit.lean",
        "T1k/Gen/Image.lean",
        "T1k/Gen/Layout.lean",
        "T1k/Gen/Select.lean",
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
    name = "t1k-bin",
    srcs = ["Main.lean"],
    options = {"autoImplicit": False},
    warnings_as_errors = True,
    deps = [":t1k-lib"],
)

# t1k with the kernel and runtime from this package, for `buck2 run :t1k --
# ARGS`; --kernel and --runtime still win. The rules below use t1k-bin and
# pass both explicitly.
depot.command_alias(
    name = "t1k",
    exe = ":t1k-bin",
    env = {
        "T1K_KERNEL": "$(location :kern)",
        "T1K_RUNTIME": "$(location :runtime-files)/runtime",
    },
    visibility = ["PUBLIC"],
)

# Unit tests: `#guard`s and theorems checked while the modules elaborate.
depot.lean.test(
    name = "unit",
    srcs = [
        "Tests/Arith.lean",
        "Tests/Asm.lean",
        "Tests/Code.lean",
        "Tests/Dispatch.lean",
        "Tests/Domain.lean",
        "Tests/Emit.lean",
        "Tests/Heap.lean",
        "Tests/Interp.lean",
        "Tests/Layout.lean",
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
        "bench/*",
        "conformance/*",
        "examples/*",
    ]),
)

# The language, end to end: each conformance/NAME.t1, examples/NAME.t1 and
# bench/NAME.t1 run by t1k with the kernel, its output compared with
# NAME.out (or its error with NAME.err).
depot.command_test(
    name = "conformance",
    script = """
        files="$(location :conformance-files)"
        "$files/conformance/run.sh" "$(exe :t1k-bin)" "$(location :kern)" \\
            "$files/conformance" "$files/examples" "$files/bench"
    """,
)

# The VM's runtime, which t1k makes part of every C file it writes.
depot.filegroup(
    name = "runtime-files",
    srcs = glob(["runtime/*"]),
    visibility = ["PUBLIC"],
)

# What every compilation by t1k in this file starts with.
T1K = "$(exe :t1k-bin) --kernel $(location :kern) --runtime $(location :runtime-files)/runtime "

# Programs compiled for the VM and run, whose output must be the
# interpreter's: the .out file next to each, less the analysis report.
VM_PROGRAMS = [
    "bench/search",
    "conformance/vm-arith",
    "conformance/vm-collections",
    "conformance/vm-control",
    "conformance/vm-dispatch",
    "conformance/vm-format",
    "conformance/vm-gc",
    "conformance/vm-heap",
    "conformance/vm-int64",
    "conformance/vm-memory",
    "conformance/vm-ports",
    "conformance/vm-strings",
    "examples/checksum",
    "examples/jsonfmt",
    "examples/ring",
    "examples/routes",
    "examples/wordfreq",
]

[
    (
        # The options in the program's .args file apply, as in the
        # interpreter's conformance run.
        depot.genrule(
            name = "vm-c-" + p.split("/")[-1],
            srcs = [p + ".t1"] + glob([p + ".args"]),
            out = p.split("/")[-1] + ".c",
            cmd = T1K + "--target p64 " +
                  ("`cat $SRCDIR/{}.args` ".format(p) if glob([p + ".args"]) else "") +
                  "--compile main -o $OUT $SRCDIR/{}.t1 >/dev/null".format(p),
        ),
        # One standalone C file: nothing else to compile or link.
        depot.cxx_binary(
            name = "vm-" + p.split("/")[-1],
            srcs = [":vm-c-" + p.split("/")[-1]],
            compiler_flags = ["-std=c11", "-Wall", "-Wextra", "-Werror"],
        ),
    )
    for p in VM_PROGRAMS
]

# The programs that allocate, again with the sanitizers: the collector must
# never let them touch freed or foreign memory.
SANITIZE = ["-fsanitize=address,undefined", "-fno-sanitize-recover=all", "-fno-omit-frame-pointer"]

SANITIZED = [
    "bench/search",
    "conformance/vm-collections",
    "conformance/vm-format",
    "conformance/vm-gc",
    "conformance/vm-heap",
    "conformance/vm-strings",
    "examples/jsonfmt",
    "examples/routes",
    "examples/wordfreq",
]

[
    depot.cxx_binary(
        name = "vm-" + p.split("/")[-1] + "-san",
        srcs = [":vm-c-" + p.split("/")[-1]],
        compiler_flags = ["-std=c11", "-Wall", "-Wextra", "-Werror", "-g"] + SANITIZE,
        linker_flags = SANITIZE,
    )
    for p in SANITIZED
]

depot.command_test(
    name = "vm-san",
    script = """
        files="$(location :conformance-files)"
        "$files/conformance/vm.sh" """ + " ".join([
        "$(exe :vm-{}-san) \"$files/{}.out\"".format(p.split("/")[-1], p)
        for p in SANITIZED
    ]),
)

depot.command_test(
    name = "vm",
    script = """
        files="$(location :conformance-files)"
        "$files/conformance/vm.sh" """ + " ".join([
        "$(exe :vm-{}) \"$files/{}.out\"".format(p.split("/")[-1], p)
        for p in VM_PROGRAMS
    ]),
)

# Embedding: examples/sensor.t1 compiled without a main (-c) to an object
# file and its header, both standalone, linked with a C host that supplies
# its C functions and drives its ports.
depot.cxx_genrule(
    name = "sensor-o",
    srcs = ["examples/sensor.t1"],
    outs = {
        "h": ["sensor.h"],
        "o": ["sensor.o"],
    },
    cmd = T1K + "--cc '$(cc)' -c --prefix sensor -o $OUT/sensor.o --header $OUT/sensor.h $SRCS",
)

depot.cxx_binary(
    name = "sensor-host",
    srcs = ["examples/sensor-host.c"],
    headers = {"sensor.h": ":sensor-o[h]"},
    header_namespace = "",
    compiler_flags = ["-std=c11", "-Wall", "-Wextra", "-Werror"],
    # The object file goes straight to the linker.
    linker_flags = ["$(location :sensor-o[o])"],
)

depot.command_test(
    name = "embed",
    script = """
        files="$(location :conformance-files)"
        diff -u "$files/examples/sensor-host.out" <("$(exe :sensor-host)")
    """,
)

# Executables in one step, t1k -o FILE, with the C compiler of the C++
# toolchain, for examples that end with start main.

EXE_PROGRAMS = [
    "examples/checksum",
    "examples/routes",
    "examples/wordfreq",
]

[
    depot.cxx_genrule(
        name = "exe-" + p.split("/")[-1],
        srcs = [p + ".t1"] + glob([p + ".args"]),
        out = p.split("/")[-1],
        cmd = T1K + "--cc '$(cc)' " +
              ("`cat $SRCDIR/{}.args` ".format(p) if glob([p + ".args"]) else "") +
              "-o $OUT $SRCDIR/{}.t1 >/dev/null".format(p),
    )
    for p in EXE_PROGRAMS
]

depot.command_test(
    name = "exe",
    script = """
        files="$(location :conformance-files)"
        "$files/conformance/vm.sh" """ + " ".join([
        "$(location :exe-{}) \"$files/{}.out\"".format(p.split("/")[-1], p)
        for p in EXE_PROGRAMS
    ]),
)
