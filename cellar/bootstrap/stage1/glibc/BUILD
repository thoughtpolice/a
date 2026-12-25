# SPDX-FileCopyrightText: © 2026 Austin Seipp
# SPDX-License-Identifier: Apache-2.0

load("@cellar//bootstrap:defs.bzl", "export_file")
load("@cellar//bootstrap:source.bzl", "download_file", "untar")
load(":defs.bzl", "VERSION", "glibc", "glibc_reference", "glibc_releases", "glibc_tests", "glibc_tools")
load(":inventory-x86_64.bzl", "INVENTORY")
load(":release-headers.bzl", "RELEASE_FILES", "RELEASE_HEADERS")

download_file(
    name = "glibc-{}.tar.xz".format(VERSION),
    hash = "37f600f2bef3c5e8300147059568b2a2e40a7ad6ccc65ce942556d49429cc667",
    size_bytes = 20620544,
    urls = ["https://ftp.gnu.org/gnu/glibc/glibc-{}.tar.xz".format(VERSION)],
)

untar(
    name = "glibc-" + VERSION,
    decompress = "cellar//bootstrap/stage0-posix/mescc-tools-extra:unxz",
    flags = ["-x"],
    input = ":glibc-{}.tar.xz".format(VERSION),
    untar = "cellar//bootstrap/stage1/pax:untar",
)

[export_file(name = name) for name in [
    "as-const.py",
    "compare.py",
    "inventory.py",
    "inventory-x86_64.bzl",
    "reference.sh",
    "release-headers.sh",
    "stub.py",
]]

glibc_tools("x86_64")

glibc_reference("x86_64")

glibc("x86_64", INVENTORY)

# --- Older releases ---

[
    [
        download_file(
            name = "glibc-{}.tar.xz".format(version),
            hash = hash,
            size_bytes = size_bytes,
            urls = ["https://ftp.gnu.org/gnu/glibc/glibc-{}.tar.xz".format(version)],
        ),
        untar(
            name = "glibc-" + version,
            decompress = "cellar//bootstrap/stage0-posix/mescc-tools-extra:unxz",
            flags = ["-x"],
            input = ":glibc-{}.tar.xz".format(version),
            untar = "cellar//bootstrap/stage1/pax:untar",
        ),
    ]
    for version, hash, size_bytes in [
        ("2.34", "44d26a1fe20b8853a48f470ead01e4279e869ac149b195dda4e44a195d981ab2", 17301232),
        ("2.39", "f77bd47cf8170c57365ae7bf86696c118adb3b120d3259c64c502d3dc1e2d926", 18520988),
    ]
]

glibc_releases(
    "x86_64",
    files = RELEASE_FILES,
    headers = RELEASE_HEADERS,
    inventory = INVENTORY,
)

# --- Tests ---

glibc_tests(
    "x86_64",
    inventory = ":inventory-x86_64.bzl",
)
