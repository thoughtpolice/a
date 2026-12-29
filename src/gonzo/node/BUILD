# SPDX-FileCopyrightText: © 2026 Austin Seipp
# SPDX-License-Identifier: Apache-2.0

load("@root//buck/shims:shims.bzl", depot = "shims")

DEPS = [
    "//src/crates/iroh-dial",
    "//src/crates/reapi-cas",
    "//src/crates/reapi-client",
    "//src/crates/reapi-protos:protos",
    "//src/crates/slatedb-utils",
    "//src/gonzo/blob-pack",
    "//src/gonzo/cold-tier",
    "//src/gonzo/index",
    "//src/gonzo/mesh",
    "//src/gonzo/peer",
    "//src/gonzo/protos:gonzo-protos",
    "//src/gonzo/reapi-exec",
    "//src/gonzo/reflink-cache",
    "//src/gonzo/storage",
    "third-party//rust:anyhow",
    "third-party//rust:async-trait",
    "third-party//rust:bytes",
    "third-party//rust:futures",
    "third-party//rust:hex",
    "third-party//rust:prost",
    "third-party//rust:rand",
    "third-party//rust:slatedb",
    "third-party//rust:tokio",
    "third-party//rust:tokio-stream",
    "third-party//rust:tonic",
    "third-party//rust:tracing",
]

depot.rust_library(
    name = "node",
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
        "third-party//rust:dial9",
        "third-party//rust:hegeltest",
        "third-party//rust:iroh",
        "third-party//rust:tempfile",
        "//src/crates/dial9-tonic",
        "//src/crates/iroh-utils",
    ],
)
