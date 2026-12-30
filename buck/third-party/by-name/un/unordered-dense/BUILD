# SPDX-FileCopyrightText: © 2026 Austin Seipp
# SPDX-License-Identifier: Apache-2.0

load("@root//buck/shims:package.bzl", "pkg")
load("@root//buck/shims:shims.bzl", "shims")

VERSION = pkg.version()

# unordered_dense.h includes stl.h; the others are optional value containers,
# allocators and views.
HEADERS = [
    "huge_page_allocator.h",
    "mapped_view.h",
    "realloc_vector.h",
    "stl.h",
    "unordered_dense.h",
]

shims.http_archive(
    name = "src",
    sha256 = "12ce4229a1efd4cac2c542ad85c3d67b611bfdbdee7a66be289ca688d94d734f",
    strip_prefix = "unordered_dense-{}".format(VERSION),
    sub_targets = ["include/ankerl/{}".format(h) for h in HEADERS],
    type = "tar.gz",
    urls = [
        "https://github.com/martinus/unordered_dense/archive/refs/tags/v{}.tar.gz".format(VERSION),
    ],
)

shims.cxx_library(
    name = "unordered-dense",
    exported_headers = {
        "ankerl/{}".format(h): ":src[include/ankerl/{}]".format(h)
        for h in HEADERS
    },
    header_namespace = "",
)

shims.cxx_binary(
    name = "test-map-bin",
    srcs = ["test.cpp"],
    deps = [":unordered-dense"],
)

shims.command_test(
    name = "test-map",
    cmd = ["$(exe :test-map-bin)"],
)
