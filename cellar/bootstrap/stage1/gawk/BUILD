# SPDX-FileCopyrightText: © 2026 Austin Seipp
# SPDX-License-Identifier: Apache-2.0

load("@cellar//bootstrap:actions.bzl", "command_test", "compare_test", "configured_tool", "generate")
load("@cellar//bootstrap:defs.bzl", "export_file", "filegroup")
load("@cellar//bootstrap:source.bzl", "download_file", "exact_patch", "untar", "write_file")
load("@cellar//bootstrap/stage1:defs.bzl", "c_binary", "c_object")
load(":sources.bzl", "CONFIG_ON", "CONFIG_VALUES", "DATA", "FILES", "SOURCES")

MUSL = "cellar//bootstrap/stage1/musl"

write_file(
    name = "config.h",
    content = "#ifndef _GNU_SOURCE\n#define _GNU_SOURCE 1\n#endif\n" + "\n".join(["#define " + name + " 1" for name in CONFIG_ON]) + "\n" + "\n".join(["#define " + name + " " + value for name, value in CONFIG_VALUES.items()]) + '\n#include "custom.h"\n',
)

[export_file(name = path) for path in glob([
    "patches/*.patch",
])]

download_file(
    name = "gawk-3.0.4.tar.gz",
    hash = "5cc35def1ff4375a8b9a98c2ff79e95e80987d24f0d42fdbb7b7039b3ddb3fb0",
    urls = ["https://mirrors.kernel.org/gnu/gawk/gawk-3.0.4.tar.gz"],
)

generate(
    name = "gawk.tar",
    args = [
        "--file",
        "$(location :gawk-3.0.4.tar.gz)",
        "--output",
    ],
    tool = "cellar//bootstrap/stage0-posix/mescc-tools-extra:ungz",
)

untar(
    name = "gawk-3.0.4",
    files = FILES,
    input = ":gawk.tar",
    untar = "cellar//bootstrap/stage0-posix/mescc-tools-extra:untar",
)

exact_patch(
    name = "guarded-io",
    src = ":gawk-3.0.4[io.c]",
    patch = ":patches/guard.patch",
)

exact_patch(
    name = "io-source",
    src = ":guarded-io",
    patch = ":patches/shell.patch",
)

filegroup(
    name = "source",
    srcs = {path: ":gawk-3.0.4[" + path + "]" for path in FILES} | {
        "config.h": ":config.h",
        "io.c": ":io-source",
    },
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
        "$(location :source[awk.y])",
    ],
    chdir = True,
    directory = True,
    env = {"TMPDIR": "."},
    files = ["awktab.c"],
    tool = "cellar//bootstrap/stage1/bison:bison",
)

[
    c_object(
        name = name + ".o",
        src = ":source[" + name + ".c]" if name != "awktab" else ":parser[awktab.c]",
        defines = [
            "HAVE_CONFIG_H=1",
            "GAWK=1",
        ] + (["system=bootstrap_system"] if name == "builtin" else []) + (["popen=bootstrap_popen"] if name == "io" else []),
        flags = ["-Werror"] + ([
            "-include",
            "string.h",
        ] if name == "getopt" else []),
        headers = [
            ":source",
            MUSL + ":headers",
        ],
        includes = [":source"],
        object_name = "g{}.o".format(i),
        toolchain = MUSL + ":tcc",
    )
    for i, name in enumerate(SOURCES + ["awktab"])
]

c_binary(
    name = "gawk-bin",
    libraries = ["cellar//bootstrap/stage1/tools:libshell.a"],
    objects = [":" + name + ".o" for name in SOURCES + ["awktab"]],
    output = "gawk",
    runtime = MUSL + ":tcc-link-runtime",
    toolchain = MUSL + ":tcc",
)

configured_tool(
    name = "gawk",
    env = {
        "BOOTSTRAP_SHELL": "$(exe cellar//bootstrap/stage1/bash-bootstrap:bash)",
        "AWKPATH": "$(location :data)",
    },
    tool = ":gawk-bin",
)

command_test(
    name = "version",
    args = ["--version"],
    tool = ":gawk",
)

[export_file(name = path) for path in glob(
    ["tests/*"],
    exclude = ["tests/*.license"],
)]

configured_tool(
    name = "capture-gawk",
    args = [
        "result",
        "$(exe :gawk-bin)",
    ],
    env = {
        "BOOTSTRAP_SHELL": "$(exe cellar//bootstrap/stage1/bash-bootstrap:bash)",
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
                "$(location :tests/" + name + ".awk)",
            ] + (["$(location :tests/records)"] if name == "fields" else []),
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
            expected = ":tests/" + name + ".expected",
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
    env = {"BOOTSTRAP_SHELL": ""},
    tool = "cellar//bootstrap/stage1/tools:expect-exit",
)
