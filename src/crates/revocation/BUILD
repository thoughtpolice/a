# SPDX-FileCopyrightText: © 2026 Austin Seipp
# SPDX-License-Identifier: Apache-2.0

load("@root//buck/shims:shims.bzl", depot = "shims")

# Firefox's revocation checks (OneCRL, then CRLite) for TLS clients'
# verified chains: rustls-transport's verifier and egress-http's connector.
# `revcheck`, a port of upstream's CRLite query tool, keeps the data up to date
# and checks chains from files or handshakes against both.

DEPS = [
    "root//src/crates/crlite:crlite",
    "root//src/crates/onecrl:onecrl",
]

depot.rust_library(
    name = "revocation",
    srcs = ["lib.rs"],
    crate_root = "lib.rs",
    # rust-analyzer merges a test target named `<library>-unittest` into the
    # library crate.
    tests = [
        ":cli-test",
        ":revocation-unittest",
    ],
    visibility = ["PUBLIC"],
    deps = DEPS,
)

depot.rust_test(
    name = "revocation-unittest",
    srcs = [
        "lib.rs",
        "tests.rs",
    ],
    crate_root = "lib.rs",
    run_env = {
        "ONECRL_TESTDATA": "$(location root//src/crates/onecrl:testdata)",
    },
    deps = DEPS + [
        "root//src/crates/crlite:fixture",
        "third-party//rust:clubcard-crlite",
        "third-party//rust:tempfile",
        "third-party//rust:x509-parser",
    ],
)

depot.rust_binary(
    name = "revcheck",
    srcs = ["revcheck.rs"],
    crate_root = "revcheck.rs",
    tests = [":cli-test"],
    visibility = ["PUBLIC"],
    deps = DEPS + [
        "third-party//by-name/mi/mimalloc:rust",
        "third-party//rust:clap",
        "third-party//rust:env_logger",
        "third-party//rust:log",
        "third-party//rust:openssl",
        "third-party//rust:reqwest",
        ":revocation",
    ],
)

depot.rust_test(
    name = "cli-test",
    srcs = ["cli_test.rs"],
    crate_root = "cli_test.rs",
    run_env = {
        "ONECRL_TESTDATA": "$(location root//src/crates/onecrl:testdata)",
        "REVCHECK": "$(location :revcheck)",
    },
    deps = [
        "root//src/crates/crlite:crlite",
        "root//src/crates/crlite:fixture",
        "third-party//rust:clubcard-crlite",
        "third-party//rust:openssl",
        "third-party//rust:tempfile",
    ],
)
