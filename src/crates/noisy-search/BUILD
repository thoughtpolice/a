# SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
# SPDX-License-Identifier: Apache-2.0

load("@root//buck/shims:shims.bzl", depot = "shims")

LIB_SRCS = glob(
    ["*.rs"],
    exclude = ["demo.rs"],
)

depot.rust_library(
    name = "noisy-search",
    srcs = LIB_SRCS,
    crate_root = "lib.rs",
    doctests = True,
    tests = [":tests"],
    visibility = ["PUBLIC"],
)

depot.rust_test(
    name = "tests",
    srcs = LIB_SRCS,
    crate_root = "lib.rs",
)

# A tour of every search the model subsumes, on simulated tests.
depot.rust_binary(
    name = "demo",
    srcs = ["demo.rs"],
    deps = [
        "third-party//by-name/mi/mimalloc:rust",
        ":noisy-search",
    ],
)
