# SPDX-FileCopyrightText: 2026 Austin Seipp
# SPDX-License-Identifier: Apache-2.0

load("@cellar//bootstrap:defs.bzl", "amd64_dep", "export_file")
load("@cellar//bootstrap/stage1/llvm:defs.bzl", "LINK_FLAGS", "llvm_files")
load("@cellar//bootstrap/stage1/llvm:runtimes.bzl", "runtime_headers")
load("@cellar//bootstrap/stage1/llvm:stages.bzl", "clang_stage", "inventory_targets")
load(":config.bzl", "AARCH64")

X86 = "cellar//bootstrap/stage1/llvm"

# Explicit transitions share every seed-chain artifact with the x86 build,
# regardless of the target/CLI modifiers of this package's callers.
[amd64_dep(
    name = name,
    actual = X86 + ":" + name,
) for name in [
    "compiler-source",
    "headers.sh",
    "inventory.py",
    "runtimes-source",
]]

amd64_dep(
    name = "bootstrap-tools",
    actual = X86 + ":toolchain",
)

amd64_dep(
    name = "mimalloc-source",
    actual = "cellar//bootstrap/stage1/mimalloc:mimalloc-3.5.3",
)

llvm_files(AARCH64.cpu)

runtime_headers(AARCH64)

# LLD strips during the link; no architecture-specific host strip is needed.
STRIP_FLAGS = LINK_FLAGS + ["--strip-all"]

# Host generators remain x86 executables during the cross-build.
clang_stage(
    archiver = X86 + ":stage3-llvm-llvm-ar",
    config = AARCH64,
    generators = X86 + ":stage3",
    link_flags = STRIP_FLAGS,
    stage = "stage0",
    tree = ":bootstrap-tools",
)

export_file(name = "inventory.bzl")

amd64_dep(
    name = "base-inventory",
    actual = X86 + ":inventory.bzl",
)

# The inventory holds what differs from x86's.
inventory_targets(
    flags = [
        "--cpu",
        "aarch64",
        "--compiler",
        "clang",
        "--base",
        "$(location :base-inventory)",
    ],
    target_cpu = AARCH64.cpu,
)
