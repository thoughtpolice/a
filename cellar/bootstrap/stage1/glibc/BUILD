# SPDX-FileCopyrightText: © 2026 Austin Seipp
# SPDX-License-Identifier: Apache-2.0

load("@cellar//bootstrap:defs.bzl", "export_file")
load("@cellar//bootstrap:source.bzl", "download_file", "untar")
load(":defs.bzl", "VERSION", "glibc", "glibc_reference", "glibc_tests", "glibc_tools")
load(":inventory-x86_64.bzl", "INVENTORY")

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
]]

glibc_tools("x86_64")

glibc_reference("x86_64")

glibc("x86_64", INVENTORY)

# --- Tests ---

glibc_tests(
    "x86_64",
    inventory = ":inventory-x86_64.bzl",
)
