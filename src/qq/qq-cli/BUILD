# SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
# SPDX-License-Identifier: Apache-2.0

load("@root//buck/shims:shims.bzl", depot = "shims")

depot.rust_binary(
    name = "qq-cli",
    srcs = glob(["**/*.rs"]),
    crate = "qq",
    visibility = ["PUBLIC"],
    deps = [
        "//src/crates/noisy-search",
        "//src/qq/qq-capnp",
        "third-party//by-name/mi/mimalloc:rust",

        # rust dependencies
        "third-party//rust:anyhow",
        "third-party//rust:capnp",
        "third-party//rust:capnp-rpc",
        "third-party//rust:clap",
        "third-party//rust:futures",
        "third-party//rust:jj-lib",
        "third-party//rust:jj-cli",
        "third-party//rust:libc",
        "third-party//rust:openssl",
        "third-party//rust:thiserror",
        "third-party//rust:crossterm",
        "third-party//rust:ratatui",
        "third-party//rust:tempfile",
        "third-party//rust:tokio",
        "third-party//rust:tokio-openssl",
        "third-party//rust:tokio-util",
    ],
)

# The form `hunt run` asks its questions with, drawn on a screen in memory.
# The file is a crate of its own here, so the test builds without the rest
# of the program.
depot.rust_test(
    name = "hunt-form-test",
    srcs = ["commands/hunt/form.rs"],
    crate_root = "commands/hunt/form.rs",
    deps = [
        "third-party//by-name/mi/mimalloc:rust",
        "third-party//rust:crossterm",
        "third-party//rust:ratatui",
    ],
)

# Hunts in repositories it builds, with the culprit known in advance.
depot.command_test(
    name = "hunt-run-test",
    cmd = [
        "bash",
        "$(location :hunt-run.sh)",
        "$(exe :qq-cli)",
    ],
)

depot.export_file(
    name = "hunt-run.sh",
    src = "tests/hunt-run.sh",
    mode = "reference",
)
