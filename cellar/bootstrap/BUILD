# SPDX-FileCopyrightText: © 2026 Austin Seipp
# SPDX-License-Identifier: Apache-2.0

load("@cellar//bootstrap:actions.bzl", "command_test")
load("@cellar//bootstrap:defs.bzl", "cpu_aliases", "export_file")
load("@cellar//bootstrap:source.bzl", "write_file")

# The delivered toolchain, for anything in the repository to use. :toolchain is
# the client's own, and :toolchain-amd64 and :toolchain-arm64 name one.
cpu_aliases(
    name = "toolchain",
    actual = {
        "amd64": "cellar//bootstrap/stage1/llvm:toolchain",
        "arm64": "cellar//bootstrap/stage2/aarch64/llvm:toolchain",
    },
    visibility = ["PUBLIC"],
)

# What a checking action writes once every check passes; see result_test.
write_file(
    name = "passed",
    content = "passed\n",
)

# The audit scripts' tests run with the bootstrapped Python, as build
# actions do, so they need nothing from the host.
[
    [
        export_file(name = "test-{}.py".format(name)),
        command_test(
            name = name + "-test",
            args = ["$(location :test-{}.py)".format(name)],
            inputs = [name + ".py"],
            tool = "cellar//bootstrap/stage1/python:python3",
        ),
    ]
    for name in [
        "audit-trace",
        "audit-installation",
    ]
]
