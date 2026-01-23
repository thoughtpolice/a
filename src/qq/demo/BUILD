# SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
# SPDX-License-Identifier: Apache-2.0

load("@root//buck/shims:shims.bzl", depot = "shims")

# Export the demo script
depot.export_file(
    name = "create-hunt-demo",
    src = "create-hunt-demo.sh",
    visibility = ["PUBLIC"],
)

# Makes a demo repository and runs the hunt the script tells its user to run.
depot.command_test(
    name = "create-hunt-demo-test",
    cmd = [
        "bash",
        "$(location :test-hunt-demo.sh)",
        "$(location :create-hunt-demo)",
        "$(exe //src/qq/qq-cli:qq-cli)",
    ],
)

depot.export_file(
    name = "test-hunt-demo.sh",
    src = "test-hunt-demo.sh",
    mode = "reference",
)
