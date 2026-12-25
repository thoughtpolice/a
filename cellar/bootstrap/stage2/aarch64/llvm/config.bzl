# SPDX-FileCopyrightText: 2026 Austin Seipp
# SPDX-License-Identifier: Apache-2.0

load("@cellar//bootstrap/stage1/llvm:inventory.bzl", X86_LIBRARIES = "LIBRARIES")
load("@cellar//bootstrap/stage1/llvm:runtimes.bzl", "AARCH64_BUILTINS")
load("@cellar//bootstrap/stage2/aarch64/musl:defs.bzl", "INCLUDE_DIRECTORIES", "LIBC_SOURCES")
load("@cellar//bootstrap/stage2/aarch64/musl:sources.bzl", "CRT_SOURCES")
load(":inventory.bzl", "DEFINES", "LIBRARIES")

MUSL = "cellar//bootstrap/stage2/aarch64/musl"

# AArch64 Linux with musl, as X86_64 in the LLVM package's runtimes.bzl
# describes x86_64.
AARCH64 = struct(
    abi = "aarch64-aapcs",
    builtins_flags = ["-DCOMPILER_RT_AARCH64_FMV_USES_GLOBAL_CONSTRUCTOR=1"],
    builtins_sources = AARCH64_BUILTINS,
    cpu = "arm64",
    crt_sources = CRT_SOURCES,
    defines = DEFINES,
    glibc = False,
    include_directories = INCLUDE_DIRECTORIES,
    libc = MUSL,
    libc_headers = MUSL + ":headers",
    libc_sources = LIBC_SOURCES,
    libraries = X86_LIBRARIES | LIBRARIES,
    linux = "cellar//bootstrap/stage2/aarch64/linux-headers",
    mimalloc = ":mimalloc-source",
    object_format = "elf64-aarch64",
    outline_atomics = True,
    triple = "aarch64-unknown-linux-musl",
)
