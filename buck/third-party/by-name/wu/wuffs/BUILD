# SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
# SPDX-License-Identifier: Apache-2.0

load("@root//buck/shims:package.bzl", "pkg")
load("@root//buck/shims:shims.bzl", "shims")

shims.http_file(
    name = "wuffs.c",
    sha256 = "8295f8cc851c6bc8bf6bd1720623372c6983a8c6dbd2875c5aace259d4b3c5d3",
    urls = [
        "https://raw.githubusercontent.com/google/wuffs/v{fullver}/release/c/wuffs-v{shortver}.c"
            .format(
            fullver = pkg.version(),
            shortver = pkg.version().rsplit(".", 1)[0],
        ),
    ],
)

shims.cxx_library(
    name = "wuffs",
    srcs = [":wuffs.c"],
    exported_headers = {
        "wuffs.h": ":wuffs.c",
    },
    header_namespace = "wuffs",
    preprocessor_flags = [
        "-DWUFFS_IMPLEMENTATION=1",
    ],
    tests = [
        ":toy-genlib-test",
    ],
    visibility = ["PUBLIC"],
)

shims.cxx_binary(
    name = "toy-genlib",
    srcs = ["toy-genlib.c"],
    deps = [":wuffs"],
)

shims.cxx_binary(
    name = "wcat",
    srcs = ["wcat.c"],
    visibility = ["PUBLIC"],
    deps = [":wuffs"],
)

shims.command_test(
    name = "toy-genlib-test",
    cmd = ["$(exe :toy-genlib)"],
)
