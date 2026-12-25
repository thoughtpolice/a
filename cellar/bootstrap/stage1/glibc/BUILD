# SPDX-FileCopyrightText: © 2026 Austin Seipp
# SPDX-License-Identifier: Apache-2.0

load("@cellar//bootstrap:actions.bzl", "generate")
load("@cellar//bootstrap:defs.bzl", "export_file")
load("@cellar//bootstrap:source.bzl", "download_file", "exact_patch", "untar")
load(":defs.bzl", "SCRIPTS", "VERSION", "glibc", "glibc_reference", "glibc_releases", "glibc_tests", "glibc_tools")
load(":inventory-x86_64.bzl", "INVENTORY")
load(":release-headers.bzl", "RELEASE_FILES", "RELEASE_HEADERS")

download_file(
    name = "glibc-{}.tar.xz".format(VERSION),
    hash = "37f600f2bef3c5e8300147059568b2a2e40a7ad6ccc65ce942556d49429cc667",
    size_bytes = 20620544,
    urls = ["https://ftp.gnu.org/gnu/glibc/glibc-{}.tar.xz".format(VERSION)],
)

# The source with the change below, which upstream's own build here has too.
_VECMATH_CONFIG = "sysdeps/aarch64/fpu/vecmath_config.h"

untar(
    name = "glibc-{}-release".format(VERSION),
    decompress = "cellar//bootstrap/stage0-posix/mescc-tools-extra:unxz",
    directory = "glibc-" + VERSION,
    files = [_VECMATH_CONFIG],
    flags = ["-x"],
    input = ":glibc-{}.tar.xz".format(VERSION),
    untar = "cellar//bootstrap/stage1/pax:untar",
)

export_file(name = "patches/variant-pcs.patch")

exact_patch(
    name = "vecmath_config.h",
    src = ":glibc-{}-release[{}]".format(VERSION, _VECMATH_CONFIG),
    patch = ":patches/variant-pcs.patch",
)

export_file(name = "patch-tree.sh")

generate(
    name = "glibc-" + VERSION,
    args = [
        "--noprofile",
        "--norc",
        "$(location :patch-tree.sh)",
        "$(exe cellar//bootstrap/stage1/coreutils-final:cp)",
        "$(location :glibc-{}-release)".format(VERSION),
        _VECMATH_CONFIG,
        "$(location :vecmath_config.h)",
    ],
    chdir = True,
    directory = True,
    output = "glibc-" + VERSION,
    tool = "cellar//bootstrap/stage1/bash:bash",
)

[export_file(name = name) for name in SCRIPTS + ["inventory-x86_64.bzl"]]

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
