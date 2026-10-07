# SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
# SPDX-License-Identifier: Apache-2.0

load("@root//buck/shims:shims.bzl", depot = "shims")

depot.lean.library(
    name = "tuna-lib",
    srcs = ["Tuna.lean"],
    options = {"autoImplicit": False},
    package = "tuna",
    warnings_as_errors = True,
)

depot.lean.binary(
    name = "tuna",
    srcs = ["Main.lean"],
    warnings_as_errors = True,
    deps = [":tuna-lib"],
)

depot.lean.test(
    name = "test",
    srcs = ["Test.lean"],
    options = {"autoImplicit": False},
    warnings_as_errors = True,
    deps = [":tuna-lib"],
)
