# SPDX-FileCopyrightText: © 2026 Austin Seipp
# SPDX-License-Identifier: Apache-2.0

load("@cellar//bootstrap:defs.bzl", "export_file")

# The generators and test programs that the GCC ports share.
[export_file(name = path) for path in glob([
    "generators/*",
    "tests/*",
    "tests/libstdcxx/*",
])]
