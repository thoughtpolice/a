# SPDX-FileCopyrightText: 2026 Austin Seipp
# SPDX-License-Identifier: Apache-2.0

load("@cellar//bootstrap:actions.bzl", "command_test", "compare_test", "configured_tool", "generate")
load("@cellar//bootstrap:defs.bzl", "filegroup")
load("@cellar//bootstrap:source.bzl", "exact_patch", "write_file")
load("@cellar//bootstrap/stage1:defs.bzl", "c_binary", "c_object")
load("@cellar//bootstrap/stage1/gawk:sources.bzl", "CONFIG_ON", "CONFIG_VALUES", "DATA", "FILES", "SOURCES")

GCC = "cellar//bootstrap/stage1/gcc47"

MUSL = "cellar//bootstrap/stage1/musl12"

CC = GCC + ":stage3-gcc"

write_file(
    name = "config.h",
    content = "#ifndef _GNU_SOURCE\n#define _GNU_SOURCE 1\n#endif\n" + "\n".join(["#define " + name + " 1" for name in CONFIG_ON]) + "\n" + "\n".join(["#define " + name + " " + value for name, value in (CONFIG_VALUES | {"DEFPATH": "\"/bootstrap/share/awk\""}).items()]) + '\n#include "custom.h"\n',
)

filegroup(
    name = "source",
    srcs = {path: "cellar//bootstrap/stage1/gawk:source[" + path + "]" for path in FILES} | {
        "config.h": ":config.h",
        "io.c": ":io-source",
    },
)

exact_patch(
    name = "io-source",
    src = "cellar//bootstrap/stage1/gawk:io-source",
    after = 'if (!shell) shell = "/bin/sh";\n\tif (!*shell)',
    before = "if (!shell || !*shell)",
)

filegroup(
    name = "data",
    srcs = {name: ":source[awklib/eg/lib/" + name + "]" for name in DATA},
)

generate(
    name = "parser",
    args = [
        "--no-lines",
        "-o",
        "awktab.c",
        "source/awk.y",
    ],
    chdir = True,
    directory = True,
    env = {"TMPDIR": "."},
    files = ["awktab.c"],
    source_tree = ":source",
    tool = "cellar//bootstrap/stage1/bison:bison",
)

filegroup(
    name = "compile-source",
    srcs = {p: ":source[" + p + "]" for p in FILES + ["config.h"]} | {"awktab.c": ":parser[awktab.c]"},
)

[
    c_object(
        name = name + ".o",
        src = ":compile-source[" + name + ".c]",
        defines = [
            "HAVE_CONFIG_H=1",
            "GAWK=1",
        ] + (["system=bootstrap_system"] if name == "builtin" else []) + (["popen=bootstrap_popen"] if name == "io" else []),
        flags = [
            "-O2",
            "-Werror",
        ] + ([
            "-include",
            "string.h",
        ] if name == "getopt" else []),
        logical_includes = ["."],
        logical_source = name + ".c",
        object_name = "g{}.o".format(i),
        source_tree = ":compile-source",
        toolchain = CC,
    )
    for i, name in enumerate(SOURCES + ["awktab"])
]

c_binary(
    name = "gawk-bin",
    libraries = ["cellar//bootstrap/stage1/tools-final:libshell.a"],
    objects = [":" + name + ".o" for name in SOURCES + ["awktab"]],
    output = "gawk",
    runtime = GCC + ":stage3-link-runtime",
    toolchain = CC,
)

configured_tool(
    name = "gawk",
    env = {
        "CELLAR_BOOTSTRAP_IDENTITY": "1",
        "BOOTSTRAP_SHELL": "$(exe cellar//bootstrap/stage1/bash:bash)",
        "AWKPATH": "$(location :data)",
    },
    tool = ":gawk-bin",
)

command_test(
    name = "version",
    args = ["--version"],
    tool = ":gawk",
)

configured_tool(
    name = "capture-gawk",
    args = [
        "result",
        "$(exe :gawk-bin)",
    ],
    env = {
        "CELLAR_BOOTSTRAP_IDENTITY": "1",
        "BOOTSTRAP_SHELL": "$(exe cellar//bootstrap/stage1/bash:bash)",
        "AWKPATH": "$(location :data)",
    },
    tool = "cellar//bootstrap/stage1/tools:capture",
)

[
    [
        generate(
            name = name + "-output",
            args = extra + [
                "-f",
                "$(location cellar//bootstrap/stage1/gawk:tests/" + name + ".awk)",
            ] + (["$(location cellar//bootstrap/stage1/gawk:tests/records)"] if name == "fields" else []),
            chdir = True,
            directory = True,
            env = {
                "TMPDIR": ".",
                "TZ": "UTC0",
                "LC_ALL": "C",
                "PATH": "/nonexistent-bootstrap-tools",
            },
            files = ["result"],
            tool = ":capture-gawk",
        ),
        compare_test(
            name = name,
            actual = ":" + name + "-output[result]",
            expected = "cellar//bootstrap/stage1/gawk:tests/" + name + ".expected",
        ),
    ]
    for name, extra in [
        ("fields", []),
        ("language", []),
        ("math", []),
        ("io", []),
        (
            "library",
            [
                "-f",
                "join.awk",
            ],
        ),
    ]
]

command_test(
    name = "diagnostic",
    args = [
        "2",
        "$(exe :gawk-bin)",
        "BEGIN { x = /(/ }",
    ],
    tool = "cellar//bootstrap/stage1/tools:expect-exit",
)

command_test(
    name = "missing-shell",
    args = [
        "2",
        "$(exe :gawk-bin)",
        'BEGIN { "printf host" | getline x }',
    ],
    env = {
        "CELLAR_BOOTSTRAP_IDENTITY": "1",
        "BOOTSTRAP_SHELL": "",
    },
    tool = "cellar//bootstrap/stage1/tools:expect-exit",
)

filegroup(
    name = "installation",
    srcs = {
        "bin/gawk": ":gawk-bin",
        "bin/awk": ":gawk-bin",
        "share/licenses/gawk/COPYING": ":source[COPYING]",
        "share/licenses/gawk/musl-COPYRIGHT": MUSL + ":source[COPYRIGHT]",
    } | {"share/awk/" + n: ":data[" + n + "]" for n in DATA},
)
