# SPDX-FileCopyrightText: © 2026 Austin Seipp
# SPDX-License-Identifier: Apache-2.0

load("@cellar//bootstrap:actions.bzl", "command_test", "compare_test", "configured_tool", "generate")
load("@cellar//bootstrap:defs.bzl", "export_file", "filegroup")
load("@cellar//bootstrap:source.bzl", "download_file", "exact_patch", "untar", "write_file")
load("@cellar//bootstrap/stage1:defs.bzl", "c_binary", "c_library", "c_object")
load(":defs.bzl", "bison_pass")
load(":sources.bzl", "CONFIG_ON", "CONFIG_VALUES", "DATA", "FILES", "LIB", "SCANNERS")

MUSL = "cellar//bootstrap/stage1/musl"

write_file(
    name = "config.h",
    content = "\n".join(["#define " + name + " 1" for name in CONFIG_ON]) + "\n" + "\n".join(["#define " + name + " " + value for name, value in CONFIG_VALUES.items()]) + "\n",
)

write_file(
    name = "configmake.h",
    content = '#define LOCALEDIR "/nonexistent-bootstrap-locales"\n#define PKGDATADIR "/nonexistent-bootstrap-bison"\n',
)

[export_file(name = path) for path in glob([
    "seed/*",
    "patches/*.patch",
])]

download_file(
    name = "bison-3.4.1.tar.xz",
    hash = "27159ac5ebf736dffd5636fd2cd625767c9e437de65baa63cb0de83570bd820d",
    urls = ["https://mirrors.kernel.org/gnu/bison/bison-3.4.1.tar.xz"],
)

generate(
    name = "bison.tar",
    args = [
        "--file",
        "$(location :bison-3.4.1.tar.xz)",
        "--output",
    ],
    tool = "cellar//bootstrap/stage0-posix/mescc-tools-extra:unxz",
)

untar(
    name = "bison-3.4.1",
    files = FILES,
    input = ":bison.tar",
    untar = "cellar//bootstrap/stage0-posix/mescc-tools-extra:untar",
)

[
    exact_patch(
        name = name + "-source",
        src = ":bison-3.4.1[" + path + "]",
        patch = ":patches/" + name + ".patch",
    )
    for name, path in [
        ("m4", "src/output.c"),
    ]
]

filegroup(
    name = "source",
    srcs = {path: ":bison-3.4.1[" + path + "]" for path in FILES} | {
        "config.h": ":config.h",
        "native-declarations.h": "native-declarations.h",
        "lib/configmake.h": ":configmake.h",
        "lib/textstyle.h": ":bison-3.4.1[lib/textstyle.in.h]",
        "src/output.c": ":m4-source",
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
            "$(location :source[src/" + name + ".l])",
        ],
        capture = True,
        tool = "cellar//bootstrap/stage1/flex:flex",
    )
    for name in SCANNERS
]

[
    c_object(
        name = "lib-{}.o".format(i),
        src = ":source[lib/" + name + ".c]",
        flags = [
            "-Werror",
            "-include",
            "native-declarations.h",
        ],
        headers = [
            ":source",
            MUSL + ":headers",
        ],
        includes = [
            ":source",
            ":source[lib]",
            ":source[src]",
        ],
        object_name = "l{}.o".format(i),
        toolchain = MUSL + ":tcc",
    )
    for i, name in enumerate(LIB)
]

c_library(
    name = "libbison.a",
    objects = [":lib-{}.o".format(i) for i in range(len(LIB))],
    output = "libbison.a",
    toolchain = MUSL + ":tcc",
)

# Everything a pass compiles, except its parser and scanners.
PASS_FILES = FILES + [
    "native-declarations.h",
    "config.h",
    "lib/configmake.h",
    "lib/textstyle.h",
]

# The seed pass compiles the handwritten parser.
bison_pass(
    name = "seed",
    files = PASS_FILES,
    parser = {
        "src/parse-gram.c": ":seed/parse-gram.c",
        "src/parse-gram.h": ":seed/parse-gram.h",
    },
)

export_file(name = "calculator.y")

# Each later pass compiles the parser that its predecessor generated from the
# pinned recipe's simplified grammar, then from the upstream grammar.
PARSER_STAGES = [
    ("simple", ":bison-seed", ":seed/parse-gram.y"),
    ("full", ":bison-simple", ":source[src/parse-gram.y]"),
]

[
    [
        generate(
            name = stage + "-parser",
            args = [
                "--no-lines",
                "--defines=parse-gram.h",
                "-o",
                "parse-gram.c",
                "$(location " + grammar + ")",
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
            tool = predecessor,
        ),
        bison_pass(
            name = stage,
            files = PASS_FILES,
            parser = {
                "src/parse-gram.c": ":" + stage + "-parser[parse-gram.c]",
                "src/parse-gram.h": ":" + stage + "-parser[parse-gram.h]",
            },
        ),
    ]
    for stage, predecessor, grammar in PARSER_STAGES
]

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
        "$(location :source[src/parse-gram.y])",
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
    tool = ":bison",
)

[
    compare_test(
        name = "regenerated-" + extension,
        actual = ":full-parser-again[parse-gram." + extension + "]",
        expected = ":full-parser[parse-gram." + extension + "]",
    )
    for extension in [
        "c",
        "h",
    ]
]

[export_file(name = name + ".y") for name in [
    "glr",
    "cleanup",
]]

[
    [
        generate(
            name = name + "-parser",
            args = [
                "--no-lines",
                "-o",
                "parser.c",
                "$(location :" + name + ".y)",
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
            flags = ["-Werror"],
            headers = [MUSL + ":headers"],
            object_name = "test.o",
            toolchain = MUSL + ":tcc",
        ),
        c_binary(
            name = name + "-test-bin",
            objects = [":" + name + "-test.o"],
            runtime = MUSL + ":tcc-link-runtime",
            toolchain = MUSL + ":tcc",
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
