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
        "Tests/Asm.lean",
        "Tests/Code.lean",
        "Tests/Dispatch.lean",
        "Tests/Domain.lean",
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

# The VM's runtime, which every compiled program includes.
depot.cxx_library(
    name = "runtime",
    srcs = ["runtime/t1k.c"],
    compiler_flags = ["-std=c11", "-Wall", "-Wextra", "-Werror"],
    exported_headers = {"t1k.h": "runtime/t1k.h"},
    header_namespace = "",
    visibility = ["PUBLIC"],
)

# Programs compiled for the VM and run, whose output must be the
# interpreter's: the .out file next to each, less the analysis report.
VM_PROGRAMS = [
    "conformance/vm-arith",
    "conformance/vm-control",
    "conformance/vm-dispatch",
    "conformance/vm-gc",
    "conformance/vm-heap",
    "conformance/vm-int64",
    "conformance/vm-memory",
    "conformance/vm-ports",
    "conformance/vm-strings",
    "examples/checksum",
    "examples/ring",
]

[
    (
        # The options in the program's .args file apply, as in the
        # interpreter's conformance run.
        depot.genrule(
            name = "vm-c-" + p.split("/")[-1],
            srcs = [p + ".t1"] + glob([p + ".args"]),
            out = p.split("/")[-1] + ".c",
            cmd = "$(exe :t1k) --kernel $(location :kern) --target p64 " +
                  ("`cat $SRCDIR/{}.args` ".format(p) if glob([p + ".args"]) else "") +
                  "--compile main --main -o $OUT $SRCDIR/{}.t1 >/dev/null".format(p),
        ),
        depot.cxx_binary(
            name = "vm-" + p.split("/")[-1],
            srcs = [":vm-c-" + p.split("/")[-1]],
            compiler_flags = ["-std=c11", "-Wall", "-Wextra", "-Werror"],
            deps = [":runtime"],
        ),
    )
    for p in VM_PROGRAMS
]

# The programs that allocate, again with the sanitizers: the collector must
# never let them touch freed or foreign memory.
SANITIZE = ["-fsanitize=address,undefined", "-fno-sanitize-recover=all", "-fno-omit-frame-pointer"]

[
    depot.cxx_binary(
        name = "vm-" + p.split("/")[-1] + "-san",
        srcs = [":vm-c-" + p.split("/")[-1], "runtime/t1k.c"],
        headers = {"t1k.h": "runtime/t1k.h"},
        header_namespace = "",
        compiler_flags = ["-std=c11", "-Wall", "-Wextra", "-Werror", "-g"] + SANITIZE,
        linker_flags = SANITIZE,
    )
    for p in ["conformance/vm-gc", "conformance/vm-heap", "conformance/vm-strings"]
]

depot.command_test(
    name = "vm-san",
    script = """
        files="$(location :conformance-files)"
        "$files/conformance/vm.sh" """ + " ".join([
        "$(exe :vm-{}-san) \"$files/conformance/{}.out\"".format(n, n)
        for n in ["vm-gc", "vm-heap", "vm-strings"]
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

# Embedding: examples/sensor.t1 compiled with a header, linked with a C
# host that supplies its C functions and drives its ports.
depot.genrule(
    name = "sensor-c",
    srcs = ["examples/sensor.t1"],
    outs = {
        "c": ["sensor.c"],
        "h": ["sensor.h"],
    },
    cmd = "$(exe :t1k) --kernel $(location :kern) --target p64 --compile main --prefix sensor " +
          "-o $OUT/sensor.c --header $OUT/sensor.h $SRCS",
)

depot.cxx_binary(
    name = "sensor-host",
    srcs = [
        "examples/sensor-host.c",
        ":sensor-c[c]",
    ],
    headers = {"sensor.h": ":sensor-c[h]"},
    header_namespace = "",
    compiler_flags = ["-std=c11", "-Wall", "-Wextra", "-Werror"],
    deps = [":runtime"],
)

depot.command_test(
    name = "embed",
    script = """
        files="$(location :conformance-files)"
        diff -u "$files/examples/sensor-host.out" <("$(exe :sensor-host)")
    """,
)
