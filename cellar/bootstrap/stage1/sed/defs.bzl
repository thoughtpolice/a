# SPDX-FileCopyrightText: © 2026 Austin Seipp
# SPDX-License-Identifier: Apache-2.0

load("@cellar//bootstrap:actions.bzl", "command_test", "compare_test", "generate")
load("@cellar//bootstrap:source.bzl", "write_file")

def sed_tests(cases = [], env = {}, program = "sed"):
    """Compare what :sed writes for each script with what it should.

    Args:
        cases: more scripts, each with a name, an input, arguments and the
            expected output.
        env: the environment they run in.
        program: the target of the executable alone.
    """
    [
        [
            write_file(
                name = name + "-input",
                content = input,
            ),
            write_file(
                name = name + "-expected",
                content = expected,
            ),
            generate(
                name = name + "-output",
                args = args + ["$(location :" + name + "-input)"],
                capture = True,
                env = env,
                tool = ":sed",
            ),
            compare_test(
                name = name,
                actual = ":" + name + "-output",
                expected = ":" + name + "-expected",
            ),
        ]
        for name, input, args, expected in [
            (
                "backrefs",
                "alpha=12\nbeta=34\n",
                [
                    "-e",
                    "s/\\([a-z]*\\)=\\([0-9]*\\)/\\2: \\1/",
                ],
                "12: alpha\n34: beta\n",
            ),
            (
                "hold-space",
                "first\nsecond\nthird\n",
                [
                    "-n",
                    "1h; 2{G;s/\\n/:/;p;}",
                ],
                "second:first\n",
            ),
            (
                "branch",
                "aaaa\nbaaa\n",
                [
                    "-e",
                    ":again;s/aa/a/;t again",
                ],
                "a\nba\n",
            ),
            (
                "long-line",
                "a" * 8192 + "end\n",
                [
                    "-e",
                    "s/a//g;s/end/ok/",
                ],
                "ok\n",
            ),
            (
                "no-final-newline",
                "one\ntwo",
                [
                    "-e",
                    "s/two/three/",
                ],
                "one\nthree",
            ),
        ] + cases
    ]

    command_test(
        name = "malformed-script",
        args = [
            "1",
            "$(exe :{})".format(program),
            "-e",
            "s/missing/",
            "$(location :backrefs-input)",
        ],
        tool = "cellar//bootstrap/stage1/tools:expect-exit",
    )
