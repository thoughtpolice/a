# SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
# SPDX-License-Identifier: Apache-2.0

load("@root//buck/shims:shims.bzl", depot = "shims")

depot.export_file(
    name = "tdutil-pre-commit-script",
    src = "hooks/pre-commit-test.py",
)

depot.export_file(
    name = "tdutil-script-tests",
    src = "tests/test_tdutil_scripts.py",
)

depot.command_test(
    name = "test-tdutil-scripts",
    cmd = [
        "python3",
        "$(location :tdutil-script-tests)",
        "$(location :tdutil-pre-commit-script)",
    ],
)

depot.export_file(
    name = "session-env",
    src = "hooks/session-env.sh",
)

depot.export_file(
    name = "session-env-tests",
    src = "tests/test_session_env.py",
)

depot.command_test(
    name = "test-session-env",
    cmd = [
        "python3",
        "$(location :session-env-tests)",
        "$(location :session-env)",
    ],
)

depot.test_suite(
    name = "tests",
    tests = [
        ":test-session-env",
        ":test-tdutil-scripts",
    ],
)

# The hooks Claude Code runs itself.
depot.lint_files(
    name = "hooks",
    srcs = glob(["hooks/*.py"]),
)
