# SPDX-FileCopyrightText: © 2026 Austin Seipp
# SPDX-License-Identifier: Apache-2.0

load("@cellar//bootstrap:defs.bzl", "export_file")
load(":defs.bzl", "gnu_tests", "gnu_toolchains")

# Used for AArch64's toolchains too.
[export_file(name = name) for name in [
    "libgcc_s.map",
    "tests/gnu.c",
    "tests/gnu.sh",
    "tests/plugin.cc",
    "tests/throw.cc",
]]

gnu_toolchains("x86_64")

gnu_tests("x86_64")
