# SPDX-FileCopyrightText: © 2026 Austin Seipp
# SPDX-License-Identifier: Apache-2.0

load("@cellar//bootstrap:actions.bzl", "concatenate", "configured_tool", "generate")
load("@cellar//bootstrap:defs.bzl", "export_file", "filegroup")
load("@cellar//bootstrap:source.bzl", "download_file", "exact_patch", "untar", "write_file")
load("@cellar//bootstrap/stage1:defs.bzl", "c_binary", "c_object")
load(":defs.bzl", "flex_tests")
load(":sources.bzl", "BASE", "CONFIG", "FILES")

MUSL = "cellar//bootstrap/stage1/musl"

BASH = "cellar//bootstrap/stage1/bash-bootstrap:bash"

M4 = "cellar//bootstrap/stage1/m4:m4-bin"

[export_file(name = path) for path in glob([
    "patches/*.patch",
])]

download_file(
    name = "flex-2.6.4.tar.gz",
    hash = "e87aae032bf07c26f85ac0ed3250998c37621d95f8bd748b31f15b33c45ee995",
    urls = ["https://github.com/westes/flex/releases/download/v2.6.4/flex-2.6.4.tar.gz"],
)

generate(
    name = "flex.tar",
    args = [
        "--file",
        "$(location :flex-2.6.4.tar.gz)",
        "--output",
    ],
    tool = "cellar//bootstrap/stage0-posix/mescc-tools-extra:ungz",
)

untar(
    name = "flex-2.6.4",
    files = ["src/" + path for path in FILES] + ["COPYING"],
    input = ":flex.tar",
    untar = "cellar//bootstrap/stage0-posix/mescc-tools-extra:untar",
)

exact_patch(
    name = "main-source",
    src = ":flex-2.6.4[src/main.c]",
    patch = ":patches/m4.patch",
)

write_file(
    name = "config.h",
    content = "\n".join(["#define " + name + " 1" for name in CONFIG]) + "\n",
)

filegroup(
    name = "source",
    srcs = {path: ":flex-2.6.4[src/" + path + "]" for path in FILES} | {
        "COPYING": ":flex-2.6.4[COPYING]",
        "config.h": ":config.h",
        "main.c": ":main-source",
    },
)

filegroup(
    name = "generator-path",
    srcs = {"sed": "cellar//bootstrap/stage1/sed:sed"},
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
        "$(location :source[parse.y])",
    ],
    chdir = True,
    directory = True,
    env = {"TMPDIR": "."},
    files = [
        "parse.c",
        "parse.h",
    ],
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
        flags = ["-Werror"],
        headers = [
            ":prepared",
            MUSL + ":headers",
        ],
        includes = [":prepared"],
        object_name = "f{}.o".format(i),
        toolchain = MUSL + ":tcc",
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
        c_object(
            name = stage + "-scan.o",
            src = ":" + stage + "-scanner",
            defines = [
                "HAVE_CONFIG_H=1",
                "_GNU_SOURCE=1",
            ],
            flags = ["-Werror"],
            headers = [
                ":prepared",
                MUSL + ":headers",
            ],
            includes = [":prepared"],
            object_name = "scan.o",
            toolchain = MUSL + ":tcc",
        ),
        c_binary(
            name = "flex-" + stage + "-bin",
            objects = [":" + name + ".o" for name in BASE + [
                "parse",
                "skel",
            ]] + [":" + stage + "-scan.o"],
            output = "flex",
            runtime = MUSL + ":tcc-link-runtime",
            toolchain = MUSL + ":tcc",
        ),
        configured_tool(
            name = "flex-" + stage,
            env = {
                "M4": "$(exe " + M4 + ")",
                "BOOTSTRAP_SHELL": "$(exe " + BASH + ")",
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
            "$(location :source[scan.l])",
        ],
        capture = True,
        tool = predecessor,
    )
    for stage, predecessor in [
        ("initial", "cellar//bootstrap/stage1/flex-bootstrap:flex"),
        ("regenerated", ":flex-initial"),
        ("again", ":flex-regenerated"),
    ]
]

configured_tool(
    name = "flex",
    tool = ":flex-regenerated",
)

flex_tests(
    cflags = ["-Werror"],
    headers = MUSL + ":headers",
    m4 = M4,
    runtime = MUSL + ":tcc-link-runtime",
    toolchain = MUSL + ":tcc",
)

[export_file(name = name) for name in [
    "api-test.c",
    "api.l",
]]
