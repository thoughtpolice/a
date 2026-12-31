# SPDX-FileCopyrightText: © 2026 Austin Seipp
# SPDX-License-Identifier: Apache-2.0

load("@root//buck/shims:package.bzl", "pkg")
load("@root//buck/shims:shims.bzl", "shims")

VERSION = pkg.version()

shims.http_archive(
    name = "src",
    sha256 = "90da509d3f0e5d4c6457ab1046a32c986a8e0785ab899086df1cffbcc2220954",
    strip_prefix = "lz4-{}".format(VERSION),
    sub_targets = [
        "lib/lz4.c",
        "lib/lz4.h",
        "lib/lz4file.c",
        "lib/lz4file.h",
        "lib/lz4frame.c",
        "lib/lz4frame.h",
        "lib/lz4frame_static.h",
        "lib/lz4hc.c",
        "lib/lz4hc.h",
        "lib/xxhash.c",
        "lib/xxhash.h",
    ],
    type = "tar.gz",
    urls = [
        "https://github.com/lz4/lz4/archive/refs/tags/v{}.tar.gz".format(VERSION),
    ],
)

shims.cxx_library(
    name = "lz4",
    srcs = [
        ":src[lib/lz4.c]",
        ":src[lib/lz4file.c]",
        ":src[lib/lz4frame.c]",
        ":src[lib/lz4hc.c]",
        ":src[lib/xxhash.c]",
    ],
    exported_headers = {
        "lz4.h": ":src[lib/lz4.h]",
        "lz4file.h": ":src[lib/lz4file.h]",
        "lz4frame.h": ":src[lib/lz4frame.h]",
        "lz4frame_static.h": ":src[lib/lz4frame_static.h]",
        "lz4hc.h": ":src[lib/lz4hc.h]",
    },
    header_namespace = "",
    # lz4hc.c includes lz4.c for its inline helpers.
    headers = {
        "lz4.c": ":src[lib/lz4.c]",
        "xxhash.h": ":src[lib/xxhash.h]",
    },
    preferred_linkage = "static",
)

shims.cxx_binary(
    name = "test-roundtrip-bin",
    srcs = ["test.c"],
    deps = [":lz4"],
)

shims.command_test(
    name = "test-roundtrip",
    cmd = ["$(exe :test-roundtrip-bin)"],
)
