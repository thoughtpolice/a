# SPDX-FileCopyrightText: © 2026 Austin Seipp
# SPDX-License-Identifier: Apache-2.0

load("@cellar//bootstrap:actions.bzl", "command_test", "compare_test", "generate")
load("@cellar//bootstrap:source.bzl", "write_file")
load("@cellar//bootstrap/stage1:defs.bzl", "c_binary", "c_library", "c_object")

def flex_tests(toolchain, runtime, headers, m4, cflags):
    """libfl.a, and tests of :flex, which is flex-regenerated-bin with its
    environment, by programs that the scanners it writes are part of.

    Args:
        toolchain: the C compiler.
        runtime: what a program links.
        headers: the C library's.
        m4: the program flex runs.
        cflags: flags for the scanners and test programs.
    """
    c_library(
        name = "libfl.a",
        objects = [
            ":libmain.o",
            ":libyywrap.o",
        ],
        output = "libfl.a",
        toolchain = toolchain,
    )

    command_test(
        name = "version",
        args = ["--version"],
        tool = ":flex",
    )

    compare_test(
        name = "scanner-regeneration",
        actual = ":again-scanner",
        expected = ":regenerated-scanner",
    )

    [
        [
            generate(
                name = name + ".c",
                args = [
                    "-L",
                    "-t",
                ] + flags + ["$(location cellar//bootstrap/stage1/flex-bootstrap:" + input + ".l)"],
                capture = True,
                tool = ":flex",
            ),
            c_object(
                name = name + "-test.o",
                src = ":" + name + ".c",
                flags = cflags,
                headers = [headers],
                object_name = "test.o",
                toolchain = toolchain,
            ),
            c_binary(
                name = name + "-test-bin",
                libraries = [":libfl.a"],
                objects = [":" + name + "-test.o"],
                runtime = runtime,
                toolchain = toolchain,
            ),
        ]
        for name, input, flags in [
            ("compressed", "scanner", []),
            (
                "full",
                "scanner",
                ["-Cf"],
            ),
            (
                "fast",
                "scanner",
                ["-CF"],
            ),
            ("reentrant", "reentrant", []),
            ("runtime", "runtime", []),
        ]
    ]

    [command_test(
        name = name,
        tool = ":" + name + "-test-bin",
    ) for name in [
        "compressed",
        "full",
        "fast",
        "reentrant",
    ]]

    write_file(
        name = "runtime-input",
        content = "alpha 123 beta 42\n",
    )

    write_file(
        name = "runtime-expected",
        content = "word:alpha\nnumber:123\nword:beta\nnumber:42\n",
    )

    generate(
        name = "runtime-output",
        capture = True,
        stdin = ":runtime-input",
        tool = ":runtime-test-bin",
    )

    compare_test(
        name = "runtime",
        actual = ":runtime-output",
        expected = ":runtime-expected",
    )

    command_test(
        name = "diagnostic",
        args = [
            "1",
            "$(exe cellar//bootstrap/stage1/tools:withenv)",
            "M4=$(exe " + m4 + ")",
            "--",
            "$(exe :flex-regenerated-bin)",
            "-t",
            "$(location cellar//bootstrap/stage1/flex-bootstrap:malformed.l)",
        ],
        tool = "cellar//bootstrap/stage1/tools:expect-exit",
    )

    command_test(
        name = "missing-m4",
        args = [
            "1",
            "$(exe :flex-regenerated-bin)",
            "-t",
            "$(location cellar//bootstrap/stage1/flex-bootstrap:scanner.l)",
        ],
        env = {"M4": ""},
        tool = "cellar//bootstrap/stage1/tools:expect-exit",
    )

    generate(
        name = "api",
        args = [
            "-L",
            "-o",
            "api.c",
            "--header-file=api.h",
            "--tables-file=api.tables",
            "$(location cellar//bootstrap/stage1/flex:api.l)",
        ],
        chdir = True,
        directory = True,
        env = {"TMPDIR": "."},
        files = [
            "api.c",
            "api.h",
            "api.tables",
        ],
        tool = ":flex",
    )

    [
        c_object(
            name = name + ".o",
            src = src,
            flags = cflags,
            headers = [
                ":api",
                headers,
            ],
            includes = [":api"],
            object_name = name + ".o",
            toolchain = toolchain,
        )
        for name, src in [
            ("api", ":api[api.c]"),
            ("api-test", "cellar//bootstrap/stage1/flex:api-test.c"),
        ]
    ]

    c_binary(
        name = "api-test-bin",
        objects = [
            ":api.o",
            ":api-test.o",
        ],
        runtime = runtime,
        toolchain = toolchain,
    )

    command_test(
        name = "header-and-external-tables",
        args = ["$(location :api[api.tables])"],
        tool = ":api-test-bin",
    )
