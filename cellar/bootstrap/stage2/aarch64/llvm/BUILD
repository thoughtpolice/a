# SPDX-FileCopyrightText: 2026 Austin Seipp
# SPDX-License-Identifier: Apache-2.0

load("@cellar//bootstrap:actions.bzl", "generate", "result_test")
load("@cellar//bootstrap:defs.bzl", "amd64_dep", "export_file")
load("@cellar//bootstrap/stage1:defs.bzl", "c_binary", "c_object")
load("@cellar//bootstrap/stage1/llvm:defs.bzl", "LINK_FLAGS", "LLVM_VERSION", "llvm_files")
load("@cellar//bootstrap/stage1/llvm:runtimes.bzl", "runtime_headers")
load("@cellar//bootstrap/stage1/llvm:stages.bzl", "clang_stage", "compared_outputs", "inventory_targets", "musl_toolchain", "runtime_tests")
load(":config.bzl", "AARCH64")

X86 = "cellar//bootstrap/stage1/llvm"

# Explicit transitions share every seed-chain artifact with the x86 build,
# regardless of the target/CLI modifiers of this package's callers.
[amd64_dep(
    name = name,
    actual = X86 + ":" + name,
) for name in [
    "alias.c",
    "compiler-source",
    "headers.sh",
    "inventory.py",
    "runtimes-source",
    "tests/runtimes.cc",
]]

amd64_dep(
    name = "bootstrap-tools",
    actual = X86 + ":toolchain",
)

amd64_dep(
    name = "mimalloc-source",
    actual = "cellar//bootstrap/stage1/mimalloc:mimalloc-3.5.3",
)

amd64_dep(
    name = "acceptance-source",
    actual = "cellar//bootstrap/stage1/installation:acceptance-source",
)

llvm_files(AARCH64.cpu)

runtime_headers(AARCH64)

# LLD strips during the link; no architecture-specific host strip is needed.
STRIP_FLAGS = LINK_FLAGS + ["--strip-all"]

# Host generators remain x86 executables during the cross-build. The ARM
# TableGen programs this stage produces are used by the following self-build.
clang_stage(
    archiver = X86 + ":stage3-llvm-llvm-ar",
    config = AARCH64,
    generators = X86 + ":stage3",
    link_flags = STRIP_FLAGS,
    stage = "stage0",
    tree = ":bootstrap-tools",
)

# Each native stage rebuilds the complete compiler and runtime closure. Tools
# inside its toolchain_dep select ARM execution, while source generators such
# as Python and sed independently retain their x86 execution dependencies.
[clang_stage(
    archiver = ":{}-llvm-llvm-ar".format(previous),
    chdir = ":chdir",
    config = AARCH64,
    link_flags = STRIP_FLAGS,
    stage = stage,
    tool_cpu = AARCH64.cpu,
    tree = ":{}-toolchain".format(previous),
) for stage, previous in [
    ("stage1", "stage0"),
    ("stage2", "stage1"),
]]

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

# Cross-built helpers are the first programs executed on the ARM platform.
# Their compiler runs on x86, so no helper depends on its own executable.
[
    [
        export_file(name = name + ".c"),
        c_object(
            name = name + ".o",
            src = ":{}.c".format(name),
            flags = [
                "-std=c11",
                "-O2",
                "-Wall",
                "-Wextra",
                "-Werror",
            ],
            target_cpu = AARCH64.cpu,
            toolchain = ":stage0-cc",
        ),
        c_binary(
            name = name,
            objects = [":{}.o".format(name)],
            output = name,
            runtime = ":stage0-link-runtime",
            target_cpu = AARCH64.cpu,
            toolchain = ":stage0-cc",
        ),
    ]
    for name in [
        "capture",
        "chdir",
        "compare",
        "toolchain-check",
    ]
]

[runtime_tests(
    acceptance_source = ":acceptance-source",
    capture = ":capture",
    config = AARCH64,
    stage = stage,
) for stage in [
    "stage0",
    "stage1",
    "stage2",
]]

# The third ARM build must reproduce the second before an installation can be
# published. This is a build action as well as a test, so `build ...` verifies
# the fixed point without relying on a separately invoked test sweep.
generate(
    name = "fixed-point",
    args = [
        "$(location :{}-{})".format(stage, name)
        for name in compared_outputs("stage2", AARCH64)
        for stage in [
            "stage1",
            "stage2",
        ]
    ],
    exec_cpu = AARCH64.cpu,
    output = "passed",
    target_cpu = AARCH64.cpu,
    tool = ":compare",
)

result_test(
    name = "fixed-point-test",
    result = ":fixed-point",
    target_cpu = AARCH64.cpu,
)

musl_toolchain(
    config = AARCH64,
    extra = {"share/bootstrap/fixed-point": ":fixed-point"},
    programs = {
        "clang": ":stage2-clang-clang",
        "ld.lld": ":stage2-lld-lld",
        "llvm": ":stage2-llvm-llvm",
    },
    stage = "stage2",
)

generate(
    name = "toolchain-result",
    args = [
        "$(location :toolchain)",
        "$(location :acceptance-source)",
        "$(location :tests/runtimes.cc)",
        LLVM_VERSION,
    ],
    chdir = ":chdir",
    directory = True,
    env = {
        "PATH": "/nonexistent-bootstrap-path",
        "LC_ALL": "C",
        "TMPDIR": ".",
    },
    exec_cpu = AARCH64.cpu,
    files = ["passed"],
    inputs = [
        ":toolchain",
        ":acceptance-source",
    ],
    target_cpu = AARCH64.cpu,
    tool = ":toolchain-check",
)

result_test(
    name = "toolchain-test",
    result = ":toolchain-result[passed]",
    target_cpu = AARCH64.cpu,
)
