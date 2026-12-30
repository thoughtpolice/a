# SPDX-FileCopyrightText: © 2017-2023 Meta Platforms, Inc. and affiliates.
# SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
# SPDX-License-Identifier: Apache-2.0

load("@root//buck/shims:package.bzl", "pkg")
load("@root//buck/shims:shims.bzl", "shims")

VERSION = pkg.version()

HEADERS = [
    "rseq/abi.h",
    "rseq/arch.h",
    "rseq/arch/aarch64.h",
    "rseq/arch/aarch64/bits.h",
    "rseq/arch/arm.h",
    "rseq/arch/arm/bits.h",
    "rseq/arch/generic/common.h",
    "rseq/arch/generic/thread-pointer.h",
    "rseq/arch/loongarch.h",
    "rseq/arch/loongarch/bits.h",
    "rseq/arch/loongarch/thread-pointer.h",
    "rseq/arch/mips.h",
    "rseq/arch/mips/bits.h",
    "rseq/arch/ppc.h",
    "rseq/arch/ppc/bits.h",
    "rseq/arch/ppc/thread-pointer.h",
    "rseq/arch/riscv.h",
    "rseq/arch/riscv/bits.h",
    "rseq/arch/riscv/thread-pointer.h",
    "rseq/arch/s390.h",
    "rseq/arch/s390/bits.h",
    "rseq/arch/templates/bits-reset.h",
    "rseq/arch/templates/bits.h",
    "rseq/arch/x86.h",
    "rseq/arch/x86/bits.h",
    "rseq/arch/x86/thread-pointer.h",
    "rseq/compiler.h",
    "rseq/inject.h",
    "rseq/mempool.h",
    "rseq/pseudocode.h",
    "rseq/rseq.h",
    "rseq/thread-pointer.h",
    "rseq/utils.h",
]

PRIVATE_HEADERS = [
    "list.h",
    "rseq-utils.h",
    "smp.h",
]

SRCS = [
    "src/rseq-mempool.c",
    "src/rseq.c",
    "src/smp.c",
]

shims.http_archive(
    name = "src",
    sha256 = "940a3e4755b862b50f396d0cd64558404bc4ad931dac055d7fcf1456d526ccd1",
    strip_prefix = "librseq-5d2eef6a4b2e36a8e22d567a8484202eb2db037b",
    sub_targets = SRCS +
                  ["include/" + h for h in HEADERS] +
                  ["src/" + h for h in PRIVATE_HEADERS],
    type = "tar.gz",
    urls = [
        "https://github.com/compudj/librseq/archive/{}.tar.gz".format(VERSION.split("g", 1)[1]),
    ],
)

# Built as with --disable-numa: without HAVE_LIBNUMA, the memory pool's
# rseq_mempool_range_init_numa() fails with ENOSYS.
shims.cxx_library(
    name = "librseq",
    srcs = [":src[{}]".format(f) for f in SRCS],
    exported_headers = {h: ":src[include/{}]".format(h) for h in HEADERS},
    header_namespace = "",
    headers = {h: ":src[src/{}]".format(h) for h in PRIVATE_HEADERS},
    # configure's AC_USE_SYSTEM_EXTENSIONS, for memfd_create() and others.
    preprocessor_flags = ["-D_GNU_SOURCE=1"],
    target_compatible_with = [
        "config//os:linux",
    ],
    visibility = ["PUBLIC"],
)
