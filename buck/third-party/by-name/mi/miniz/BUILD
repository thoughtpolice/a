# SPDX-FileCopyrightText: © 2026 Austin Seipp
# SPDX-License-Identifier: Apache-2.0

load("@root//buck/shims:package.bzl", "pkg")
load("@root//buck/shims:shims.bzl", "shims")

VERSION = pkg.version()

SOURCES = [
    "miniz.c",
    "miniz_tdef.c",
    "miniz_tinfl.c",
    "miniz_zip.c",
]

HEADERS = [
    "miniz.h",
    "miniz_common.h",
    "miniz_tdef.h",
    "miniz_tinfl.h",
    "miniz_zip.h",
]

shims.http_archive(
    name = "src",
    sha256 = "98468f8924934b723276680f85238b6c78bf1f8b49b4459cc9b7214a20e2e9fb",
    strip_prefix = "miniz-{}".format(VERSION),
    sub_targets = SOURCES + HEADERS,
    type = "tar.gz",
    urls = [
        "https://github.com/richgel999/miniz/archive/refs/tags/{}.tar.gz".format(VERSION),
    ],
)

# The split sources, as miniz's CMakeLists.txt builds them when not
# amalgamating. miniz_export.h, which CMake generates, is written here for a
# static library.
shims.cxx_library(
    name = "miniz",
    srcs = [":src[{}]".format(f) for f in SOURCES],
    exported_headers = {
        f: ":src[{}]".format(f)
        for f in HEADERS
    } | {
        "miniz_export.h": "miniz_export.h",
    },
    header_namespace = "",
    preferred_linkage = "static",
)

shims.cxx_binary(
    name = "test-roundtrip-bin",
    srcs = ["test.c"],
    deps = [":miniz"],
)

shims.command_test(
    name = "test-roundtrip",
    cmd = ["$(exe :test-roundtrip-bin)"],
)
