# SPDX-FileCopyrightText: 2026 Austin Seipp
# SPDX-License-Identifier: Apache-2.0

load("@cellar//bootstrap:actions.bzl", "command_test", "concatenate", "configured_tool", "generate")
load("@cellar//bootstrap:defs.bzl", "export_file", "filegroup")
load("@cellar//bootstrap:source.bzl", "write_file")
load("@cellar//bootstrap/stage1:defs.bzl", "c_binary", "c_object")
load("@cellar//bootstrap/stage1/flex:defs.bzl", "flex_tests")
load("@cellar//bootstrap/stage1/flex:sources.bzl", "BASE", "CONFIG", "FILES")

GCC = "cellar//bootstrap/stage1/gcc47"

MUSL = "cellar//bootstrap/stage1/musl12"

CC = GCC + ":stage3-gcc"

BASH = "cellar//bootstrap/stage1/bash:bash"

M4 = "cellar//bootstrap/stage1/m4-final:m4-bin"

write_file(
    name = "config.h",
    content = "\n".join(["#define " + name + " 1" for name in CONFIG]) + "\n",
)

filegroup(
    name = "source",
    srcs = {path: "cellar//bootstrap/stage1/flex:source[" + path + "]" for path in FILES} | {
        "COPYING": "cellar//bootstrap/stage1/flex:source[COPYING]",
        "config.h": ":config.h",
    },
)

filegroup(
    name = "generator-path",
    srcs = {"sed": "cellar//bootstrap/stage1/sed-final:sed-bin"},
)

configured_tool(
    name = "skeleton-command",
    args = [
        "skel.c",
        "$(exe " + BASH + ")",
        "--noprofile",
        "--norc",
        "-e",
        "source/mkskel.sh",
        "source",
        "$(exe " + M4 + ")",
        "2.6.4",
    ],
    env = {
        "PATH": "$(location :generator-path)",
        "BOOTSTRAP_SHELL": "$(exe " + BASH + ")",
        "CELLAR_BOOTSTRAP_IDENTITY": "1",
    },
    tool = "cellar//bootstrap/stage1/tools:capture",
)

generate(
    name = "skeleton",
    chdir = True,
    directory = True,
    env = {"TMPDIR": "."},
    files = ["skel.c"],
    source_tree = ":source",
    tool = ":skeleton-command",
)

generate(
    name = "parser",
    args = [
        "-d",
        "-l",
        "-o",
        "parse.c",
        "source/parse.y",
    ],
    chdir = True,
    directory = True,
    env = {"TMPDIR": "."},
    files = [
        "parse.c",
        "parse.h",
    ],
    source_tree = ":source",
    tool = "cellar//bootstrap/stage1/oyacc:oyacc",
)

write_file(
    name = "yylval.h",
    content = "\nextern int yylval;\n",
)

concatenate(
    name = "parse.h",
    inputs = [
        ":parser[parse.h]",
        ":yylval.h",
    ],
    tool = "cellar//bootstrap/stage0-posix/mescc-tools-extra:catm",
)

filegroup(
    name = "prepared",
    srcs = {path: ":source[" + path + "]" for path in FILES + [
        "config.h",
        "COPYING",
    ]} | {
        "parse.c": ":parser[parse.c]",
        "parse.h": ":parse.h",
        "skel.c": ":skeleton[skel.c]",
    },
)

[
    c_object(
        name = name + ".o",
        src = ":prepared[" + name + ".c]",
        defines = [
            "HAVE_CONFIG_H=1",
            "_GNU_SOURCE=1",
            'VERSION="2.6.4"',
        ],
        flags = [
            "-O2",
            "-Werror",
            "-x",
            "c",
        ],
        headers = [
            ":prepared",
            MUSL + ":headers",
        ],
        logical_includes = ["."],
        logical_source = name + ".c",
        object_name = "f{}.o".format(i),
        source_tree = ":prepared",
        toolchain = CC,
    )
    for i, name in enumerate(BASE + [
        "parse",
        "skel",
        "libmain",
        "libyywrap",
    ])
]

[
    [
        filegroup(
            name = stage + "-source",
            srcs = {
                "scan.c": ":" + stage + "-scanner",
                "include": ":prepared",
            },
        ),
        c_object(
            name = stage + "-scan.o",
            src = ":" + stage + "-scanner",
            defines = [
                "HAVE_CONFIG_H=1",
                "_GNU_SOURCE=1",
            ],
            flags = [
                "-O2",
                "-Werror",
                "-x",
                "c",
            ],
            headers = [
                ":prepared",
                MUSL + ":headers",
            ],
            logical_includes = ["include"],
            logical_source = "scan.c",
            object_name = "scan.o",
            source_tree = ":" + stage + "-source",
            toolchain = CC,
        ),
        c_binary(
            name = "flex-" + stage + "-bin",
            objects = [":" + name + ".o" for name in BASE + [
                "parse",
                "skel",
            ]] + [
                ":" + stage + "-scan.o",
            ],
            output = "flex",
            runtime = GCC + ":stage3-link-runtime",
            toolchain = CC,
        ),
        configured_tool(
            name = "flex-" + stage,
            env = {
                "M4": "$(exe " + M4 + ")",
                "BOOTSTRAP_SHELL": "$(exe " + BASH + ")",
                "CELLAR_BOOTSTRAP_IDENTITY": "1",
            },
            tool = ":flex-" + stage + "-bin",
        ),
    ]
    for stage in [
        "initial",
        "regenerated",
    ]
]

[
    generate(
        name = stage + "-scanner",
        args = [
            "-L",
            "-t",
            "scan.l",
        ],
        capture = True,
        output = "scan.c",
        tool = predecessor,
        working_directory = ":source",
    )
    for stage, predecessor in [
        ("initial", "cellar//bootstrap/stage1/flex:flex"),
        ("regenerated", ":flex-initial"),
        ("again", ":flex-regenerated"),
    ]
]

configured_tool(
    name = "flex",
    tool = ":flex-regenerated",
)

flex_tests(
    cflags = [
        "-O2",
        "-Werror",
        "-x",
        "c",
    ],
    headers = MUSL + ":headers",
    m4 = M4,
    runtime = GCC + ":stage3-link-runtime",
    toolchain = CC,
)

export_file(name = "cpp.l")

generate(
    name = "cpp-scanner",
    args = [
        "-L",
        "-+",
        "-o",
        "scanner.cc",
        "$(location :cpp.l)",
    ],
    chdir = True,
    directory = True,
    files = ["scanner.cc"],
    tool = ":flex",
)

filegroup(
    name = "cpp-source",
    srcs = {
        "scanner.cc": ":cpp-scanner[scanner.cc]",
        "FlexLexer.h": ":source[FlexLexer.h]",
    },
)

generate(
    name = "cpp-program",
    args = [
        "-O2",
        "-g0",
        "-frandom-seed=bootstrap",
        "-Werror",
        "-Isource",
        "source/scanner.cc",
        "-o",
        "program",
    ],
    chdir = True,
    directory = True,
    files = ["program"],
    source_tree = ":cpp-source",
    tool = "cellar//bootstrap/stage1/libstdcxx:stage3-g++",
)

command_test(
    name = "cpp-scanner-runtime",
    args = [
        "0",
        "$(location :cpp-program[program])",
    ],
    tool = "cellar//bootstrap/stage1/tools:expect-exit",
)

filegroup(
    name = "installation",
    srcs = {
        "bin/flex": ":flex-regenerated-bin",
        "lib/libfl.a": ":libfl.a",
        "include/FlexLexer.h": ":source[FlexLexer.h]",
        "share/licenses/flex/COPYING": ":source[COPYING]",
    },
)
