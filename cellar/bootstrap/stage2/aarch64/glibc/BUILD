# SPDX-FileCopyrightText: © 2026 Austin Seipp
# SPDX-License-Identifier: Apache-2.0

load("@cellar//bootstrap:defs.bzl", "export_file")
load("@cellar//bootstrap/stage1/glibc:defs.bzl", "glibc", "glibc_reference", "glibc_releases", "glibc_sources", "glibc_tests", "glibc_tools")
load(":inventory.bzl", "INVENTORY")
load(":release-headers.bzl", "RELEASE_FILES", "RELEASE_HEADERS")

# x86_64's package has the sources, the scripts and the macros.
glibc_sources()

glibc_tools("aarch64")

glibc_reference("aarch64")

glibc("aarch64", INVENTORY)

glibc_releases(
    "aarch64",
    files = RELEASE_FILES,
    headers = RELEASE_HEADERS,
    inventory = INVENTORY,
)

export_file(name = "inventory.bzl")

glibc_tests(
    "aarch64",
    inventory = ":inventory.bzl",
)
