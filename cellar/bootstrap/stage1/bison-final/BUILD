# SPDX-FileCopyrightText: 2026 Austin Seipp
# SPDX-License-Identifier: Apache-2.0

load("@cellar//bootstrap:actions.bzl", "command_test", "compare_test", "configured_tool", "exit_test", "generate")
load("@cellar//bootstrap:defs.bzl", "export_file", "filegroup")
load("@cellar//bootstrap:source.bzl", "write_file")
load("@cellar//bootstrap/stage1:defs.bzl", "c_binary", "c_library", "c_object")
load("@cellar//bootstrap/stage1/bison:sources.bzl", "CONFIG_ON", "CONFIG_VALUES", "CORE", "DATA", "FILES", "LIB", "SCANNERS")

GCC = "cellar//bootstrap/stage1/gcc47"

MUSL = "cellar//bootstrap/stage1/musl12"

CC = GCC + ":stage3-gcc"

# The early Bison's configuration, with what TCC and GCC need differently.
write_file(
    name = "config.h",
    content = "\n".join([
        "#define {} 1".format(name)
        for name in CONFIG_ON
        if name != "HAVE_CANONICALIZE_FILE_NAME"
    ] + [
        "#define {} {}".format(name, value)
        for name, value in ({name: value for name, value in CONFIG_VALUES.items() if name != "_Noreturn"} | {
            "O_BINARY": "0",
            "O_TEXT": "0",
            "restrict": "__restrict",
        }).items()
    ]) + "\n",
)

write_file(
    name = "configmake.h",
    content = '#define LOCALEDIR "/nonexistent-bootstrap-locales"\n#define PKGDATADIR "/nonexistent-bootstrap-bison"\n',
)

filegroup(
    name = "source",
    srcs = {path: "cellar//bootstrap/stage1/bison:source[" + path + "]" for path in FILES} | {
        "config.h": ":config.h",
        "native-declarations.h": "cellar//bootstrap/stage1/bison:source[native-declarations.h]",
        "lib/configmake.h": ":configmake.h",
        "lib/textstyle.h": "cellar//bootstrap/stage1/bison:source[lib/textstyle.in.h]",
    },
)

filegroup(
    name = "data",
    srcs = {path: ":source[data/" + path + "]" for path in DATA},
)

[
    generate(
        name = name,
        args = [
            "-L",
            "-t",
            "src/" + name + ".l",
        ],
        capture = True,
        output = name + ".c",
        tool = "cellar//bootstrap/stage1/flex-final:flex",
        working_directory = ":source",
    )
    for name in SCANNERS
]

[
    c_object(
        name = "lib-{}.o".format(i),
        src = ":source[lib/" + name + ".c]",
        flags = [
            "-O2",
            "-std=gnu99",
            "-Werror",
            "-include",
            "native-declarations.h",
        ],
        headers = [
            ":source",
            MUSL + ":headers",
        ],
        logical_includes = [
            ".",
            "lib",
            "src",
        ],
        logical_source = "lib/" + name + ".c",
        object_name = "l{}.o".format(i),
        source_tree = ":source",
        toolchain = CC,
    )
    for i, name in enumerate(LIB)
]

c_library(
    name = "libbison.a",
    objects = [":lib-{}.o".format(i) for i in range(len(LIB))],
    output = "libbison.a",
    toolchain = CC,
)

# The early Bison runs the handwritten and simplified grammar passes and
# generates the full parser that this Bison is built from.
generate(
    name = "full-parser",
    args = [
        "--no-lines",
        "--defines=parse-gram.h",
        "-o",
        "parse-gram.c",
        "source/src/parse-gram.y",
    ],
    chdir = True,
    directory = True,
    env = {
        "TMPDIR": ".",
        "LC_ALL": "C.UTF-8",
    },
    files = [
        "parse-gram.c",
        "parse-gram.h",
    ],
    source_tree = ":source",
    tool = "cellar//bootstrap/stage1/bison:bison",
)

filegroup(
    name = "full-source",
    srcs = {path: ":source[" + path + "]" for path in FILES + [
        "native-declarations.h",
        "config.h",
        "lib/configmake.h",
        "lib/textstyle.h",
    ]} | {
        "src/parse-gram.c": ":full-parser[parse-gram.c]",
        "src/parse-gram.h": ":full-parser[parse-gram.h]",
    } | {"src/" + name + ".c": ":" + name for name in SCANNERS},
)

[
    c_object(
        name = "full-{}.o".format(i),
        src = ":full-source[src/" + name + ".c]",
        flags = [
            "-O2",
            "-std=gnu99",
            "-Werror",
            "-include",
            "native-declarations.h",
        ],
        headers = [
            ":full-source",
            MUSL + ":headers",
        ],
        logical_includes = [
            ".",
            "lib",
            "src",
        ],
        logical_source = "src/" + name + ".c",
        object_name = "c{}.o".format(i),
        source_tree = ":full-source",
        toolchain = CC,
    )
    for i, name in enumerate(CORE + ["parse-gram"] + [name + "-c" for name in SCANNERS])
]

c_binary(
    name = "bison-full-bin",
    libraries = [":libbison.a"],
    objects = [":full-{}.o".format(i) for i in range(len(CORE) + 4)],
    output = "bison",
    runtime = GCC + ":stage3-link-runtime",
    toolchain = CC,
)

configured_tool(
    name = "bison-full",
    env = {
        "M4": "$(exe cellar//bootstrap/stage1/m4-final:m4-bin)",
        "BOOTSTRAP_SHELL": "$(exe cellar//bootstrap/stage1/bash:bash)",
        "CELLAR_BOOTSTRAP_IDENTITY": "1",
        "BISON_PKGDATADIR": "$(location :data)",
    },
    tool = ":bison-full-bin",
)

generate(
    name = "full-calculator",
    args = [
        "--no-lines",
        "--defines=calculator.h",
        "-o",
        "calculator.c",
        "$(location cellar//bootstrap/stage1/bison:calculator.y)",
    ],
    chdir = True,
    directory = True,
    env = {
        "TMPDIR": ".",
        "LC_ALL": "C.UTF-8",
    },
    files = [
        "calculator.c",
        "calculator.h",
    ],
    tool = ":bison-full",
)

c_object(
    name = "full-calculator.o",
    src = ":full-calculator[calculator.c]",
    flags = [
        "-O2",
        "-std=gnu99",
        "-Werror",
    ],
    headers = [
        ":full-calculator",
        MUSL + ":headers",
    ],
    includes = [":full-calculator"],
    object_name = "calc.o",
    toolchain = CC,
)

c_binary(
    name = "full-calculator-bin",
    objects = [":full-calculator.o"],
    runtime = GCC + ":stage3-link-runtime",
    toolchain = CC,
)

command_test(
    name = "full-version",
    args = ["--version"],
    tool = ":bison-full",
)

[
    command_test(
        name = "full-" + name,
        args = [
            input,
            output,
        ],
        tool = ":full-calculator-bin",
    )
    for name, input, output in [
        ("precedence", "4+7*3", "25"),
        ("parentheses", "(4+7)*3", "33"),
        ("native-values", "4294967296+17", "4294967313"),
    ]
]

command_test(
    name = "full-syntax-error",
    args = [
        "2",
        "$(exe :full-calculator-bin)",
        "3+)",
        "0",
    ],
    tool = "cellar//bootstrap/stage1/tools:expect-exit",
)

configured_tool(
    name = "bison",
    tool = ":bison-full",
)

generate(
    name = "full-parser-again",
    args = [
        "--no-lines",
        "--defines=parse-gram.h",
        "-o",
        "parse-gram.c",
        "source/src/parse-gram.y",
    ],
    chdir = True,
    directory = True,
    env = {
        "TMPDIR": ".",
        "LC_ALL": "C.UTF-8",
    },
    files = [
        "parse-gram.c",
        "parse-gram.h",
    ],
    source_tree = ":source",
    tool = ":bison",
)

[
    compare_test(
        name = "regenerated-" + extension,
        actual = ":full-parser[parse-gram." + extension + "]",
        expected = ":full-parser-again[parse-gram." + extension + "]",
    )
    for extension in [
        "c",
        "h",
    ]
]

[
    [
        generate(
            name = name + "-parser",
            args = [
                "--no-lines",
                "-o",
                "parser.c",
                "$(location cellar//bootstrap/stage1/bison:" + name + ".y)",
            ],
            chdir = True,
            directory = True,
            env = {"TMPDIR": "."},
            files = ["parser.c"],
            tool = ":bison",
        ),
        c_object(
            name = name + "-test.o",
            src = ":" + name + "-parser[parser.c]",
            flags = [
                "-O2",
                "-std=gnu99",
                "-Werror",
            ],
            headers = [MUSL + ":headers"],
            object_name = "test.o",
            toolchain = CC,
        ),
        c_binary(
            name = name + "-test-bin",
            objects = [
                ":" + name + "-test.o",
            ],
            runtime = GCC + ":stage3-link-runtime",
            toolchain = CC,
        ),
    ]
    for name in [
        "glr",
        "cleanup",
    ]
]

[
    command_test(
        name = "glr-" + input,
        args = [
            input,
            answer,
        ],
        tool = ":glr-test-bin",
    )
    for input, answer in [
        ("acd", "1"),
        ("bce", "2"),
        ("ace", "3"),
        ("bcd", "4"),
    ]
]

command_test(
    name = "glr-syntax-error",
    args = [
        "2",
        "$(exe :glr-test-bin)",
        "abc",
        "0",
    ],
    tool = "cellar//bootstrap/stage1/tools:expect-exit",
)

[command_test(
    name = "cleanup-" + input,
    args = [input],
    tool = ":cleanup-test-bin",
) for input in [
    "valid",
    "invalid",
]]

export_file(name = "cpp.y")

generate(
    name = "cpp-parser",
    args = [
        "--no-lines",
        "--defines=parser.hh",
        "-o",
        "parser.cc",
        "$(location :cpp.y)",
    ],
    chdir = True,
    directory = True,
    env = {"TMPDIR": "."},
    files = [
        "parser.cc",
        "parser.hh",
        "stack.hh",
    ],
    tool = ":bison",
)

generate(
    name = "cpp-program",
    args = [
        "-O2",
        "-g0",
        "-frandom-seed=bootstrap",
        "-std=gnu++11",
        "-Werror",
        "-Isource",
        "source/parser.cc",
        "-o",
        "program",
    ],
    chdir = True,
    directory = True,
    files = ["program"],
    source_tree = ":cpp-parser",
    tool = "cellar//bootstrap/stage1/libstdcxx:stage3-g++",
)

[command_test(
    name = "cpp-" + name,
    args = [
        status,
        "$(location :cpp-program[program])",
        input,
        answer,
    ],
    tool = "cellar//bootstrap/stage1/tools:expect-exit",
) for name, status, input, answer in [
    ("values", "0", "4294967296+7*3", "4294967317"),
    ("precedence", "0", "(4+7)*3", "33"),
    ("syntax-error", "2", "(4+)", "0"),
]]

exit_test(
    name = "missing-m4",
    args = [
        "1",
        "$(exe :bison-full-bin)",
        "-o",
        "out",
        "$(location cellar//bootstrap/stage1/bison:calculator.y)",
    ],
    env = {
        "M4": "",
        "BISON_PKGDATADIR": "$(location :data)",
    },
)

filegroup(
    name = "installation",
    srcs = {"share/bison/" + path: ":data[" + path + "]" for path in DATA} | {
        "bin/bison": ":bison-full-bin",
        "share/licenses/bison/COPYING": ":source[COPYING]",
    },
)
