# SPDX-FileCopyrightText: © 2026 Austin Seipp
# SPDX-License-Identifier: Apache-2.0

load("@root//buck/shims:shims.bzl", depot = "shims")

DEPS = [
    "//src/crates/slatedb-utils:slatedb-utils",
    "//src/crates/write-admission:write-admission",
    "//src/gonzo/blob-pack:blob-pack",
    "third-party//rust:bytes",
    "third-party//rust:futures",
    "third-party//rust:rand",
    "third-party//rust:slatedb",
    "third-party//rust:thiserror",
    "third-party//rust:tokio",
    "third-party//rust:tracing",
]

depot.rust_library(
    name = "index",
    srcs = glob(
        ["*.rs"],
        exclude = ["test_*.rs"],
    ),
    crate_root = "lib.rs",
    tests = [":tests"],
    visibility = ["//src/gonzo/..."],
    deps = DEPS,
)

depot.rust_test(
    name = "tests",
    srcs = glob(["*.rs"]),
    crate_root = "lib.rs",
    deps = DEPS + [
        "third-party//rust:hegeltest",
        "third-party//rust:tempfile",
    ],
)

# How many index operations a second a disk and a CPU manage; see bench/main.rs.
depot.rust_binary(
    name = "bench",
    srcs = ["bench/main.rs"],
    crate_root = "bench/main.rs",
    deps = [
        "third-party//by-name/mi/mimalloc:rust",
        "third-party//rust:anyhow",
        "third-party//rust:bytes",
        "third-party//rust:clap",
        "third-party//rust:tokio",
        ":index",
        "//src/crates/loadgen",
        "//src/crates/slatedb-utils",
        "//src/gonzo/blob-pack",
    ],
)
