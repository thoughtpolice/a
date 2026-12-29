# SPDX-FileCopyrightText: © 2026 Austin Seipp
# SPDX-License-Identifier: Apache-2.0

load("@root//buck/shims:shims.bzl", depot = "shims")

DEPS = [
    "//src/crates/accept",
    "//src/crates/reapi-cas",
    "//src/gonzo/mesh",
    "//src/gonzo/storage",
    "third-party//rust:anyhow",
    "third-party//rust:async-trait",
    "third-party//rust:futures",
    "third-party//rust:iroh",
    "third-party//rust:tokio",
    "third-party//rust:tracing",
    "third-party//rust:zstd",
]

depot.rust_library(
    name = "peer",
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
        "third-party//rust:bytes",
        "third-party//rust:hegeltest",
        "third-party//rust:tempfile",
        "//src/crates/iroh-dial",
        "//src/crates/iroh-utils",
    ],
)
