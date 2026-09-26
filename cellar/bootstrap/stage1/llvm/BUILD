# SPDX-FileCopyrightText: © 2026 Austin Seipp
# SPDX-License-Identifier: Apache-2.0

load("@cellar//bootstrap:actions.bzl", "compare_test", "generate", "result_test")
load("@cellar//bootstrap:defs.bzl", "export_file")
load("@cellar//bootstrap:source.bzl", "download_file", "untar")
load("@cellar//bootstrap/stage1:defs.bzl", "compiler")
load("@cellar//bootstrap/stage1/mimalloc:defs.bzl", "mimalloc_object")
load(":defs.bzl", "LICENSED_PROJECTS", "LLVM_VERSION", "SOURCE", "llvm_files", "llvm_stage", "source_files")
load(":inventory.bzl", "ROOTS")
load(":runtimes.bzl", "MUSL", "REPRODUCIBLE_FLAGS", "RUNTIMES_SOURCE", "RUNTIME_PATHS", "X86_64", "runtime_headers", "runtime_source_files")
load(":stages.bzl", "clang_stage", "compared_outputs", "compiler_tree", "inventory_targets", "musl_toolchain", "runtime_tests")

GCC = "cellar//bootstrap/stage1/gcc13"

LIBSTDCXX = "cellar//bootstrap/stage1/libstdcxx13"

BINUTILS = "cellar//bootstrap/stage1/binutils241"

ACCEPTANCE_SOURCE = "cellar//bootstrap/stage1/installation:acceptance-source"

# The projects the compiler is built from, with the overlay describing them.
LLVM_PROJECTS = [
    "clang",
    "cmake",
    "libc",
    "libunwind",
    "lld",
    "llvm",
    "third-party",
    "utils/bazel",
]

# Each later stage is compiled, archived and linked by the previous stage's
# Clang, llvm-ar and LLD, against the C library and runtimes that Clang builds.
PREDECESSOR = {
    "stage2": "gcc",
    "stage3": "stage2",
}

# --- Source ---

RELEASE = "llvm-project-{}.src".format(LLVM_VERSION)

TARBALL = RELEASE + ".tar.xz"

download_file(
    name = TARBALL,
    hash = "3c29e3e3f31b01df916fabbbf3590bb1901e6e88f96daa1891f9722a33916433",
    size_bytes = 179149036,
    urls = ["https://github.com/llvm/llvm-project/releases/download/llvmorg-{}/{}".format(
        LLVM_VERSION,
        TARBALL,
    )],
)

untar(
    name = SOURCE[1:],
    decompress = "cellar//bootstrap/stage0-posix/mescc-tools-extra:unxz",
    directory = RELEASE,
    files = source_files() + [project + "/LICENSE.TXT" for project in LICENSED_PROJECTS],
    flags = ["-x"],
    input = ":" + TARBALL,
    # Without the test suites and manuals.
    only = LLVM_PROJECTS,
    skip = [
        project + "/" + directory
        for project in LLVM_PROJECTS
        for directory in [
            "docs",
            "test",
            "unittests",
        ]
    ],
    untar = "cellar//bootstrap/stage1/pax:untar",
)

# The runtimes' part of the same archive, kept apart so the compiler tree
# that every LLVM object depends on does not change with it.
untar(
    name = RUNTIMES_SOURCE[1:],
    decompress = "cellar//bootstrap/stage0-posix/mescc-tools-extra:unxz",
    directory = RELEASE,
    files = runtime_source_files(),
    flags = ["-x"],
    input = ":" + TARBALL,
    only = RUNTIME_PATHS,
    untar = "cellar//bootstrap/stage1/pax:untar",
)

# --- The stage GCC 13 builds ---

# The final GCC 13 stage and its C++ library compile the first LLVM stage.
# gcc13 defines this compiler as <stage>-host-g++ only for the stages that
# build another GCC, which stage3 does not.
compiler(
    name = "gcc13-g++",
    abi = "x86_64-sysv",
    archive_flags = ["crsD"],
    archive_format = "ar",
    archiver = BINUTILS + ":ar",
    cflags = ["-frandom-seed=bootstrap"] + REPRODUCIBLE_FLAGS,
    compiler = LIBSTDCXX + ":stage3-g++",
    execution_runtime = MUSL + ":runtime",
    family = "gcc",
    ldflags = ["-static"],
    linker = BINUTILS + ":ld",
    object_format = "elf64-x86-64",
    sysroot = GCC + ":stage3-runtime",
)

llvm_files()

# The programs link libstdc++ and GCC 13's runtime, with mimalloc in place
# of musl's malloc, as GCC 13's compilers do. Each stage's mimalloc comes
# from the compiler that builds that stage.
mimalloc_object(
    name = "gcc-mimalloc.o",
    toolchain = GCC + ":stage3-gcc",
)

llvm_stage(
    config = X86_64,
    link_libraries = [LIBSTDCXX + ":stage3-libstdc++.a"],
    link_objects = [":gcc-mimalloc.o"],
    runtime = GCC + ":stage3-link-runtime",
    stage = "gcc",
    toolchains = {
        "c": GCC + ":stage3-gcc",
        "c++": ":gcc13-g++",
    },
)

compiler_tree("gcc")

export_file(name = "tests/tblgen.sh")

generate(
    name = "gcc-tblgen-result",
    args = [
        "--noprofile",
        "--norc",
        "$(location :tests/tblgen.sh)",
        "$(exe :gcc-llvm-llvm-min-tblgen)",
        "$(exe :gcc-llvm-llvm-tblgen)",
        "$(location {})".format(SOURCE),
        "$(location :gcc-tblgen-llvm-vt_gen-0[GenVT.inc])",
        LLVM_VERSION,
    ],
    chdir = True,
    directory = True,
    env = {
        "PATH": "/nonexistent-bootstrap-path",
        "LC_ALL": "C",
    },
    files = ["passed"],
    tool = "cellar//bootstrap/stage1/bash:bash",
)

result_test(
    name = "gcc-tblgen",
    result = ":gcc-tblgen-result[passed]",
)

export_file(name = "tests/clang.sh")

generate(
    name = "gcc-clang-result",
    args = [
        "--noprofile",
        "--norc",
        "$(location :tests/clang.sh)",
        "$(location :gcc-toolchain)",
        "$(location {}:headers)".format(MUSL),
        "$(location {}:headers)".format(LIBSTDCXX),
        "$(location {}:stage3-runtime)".format(GCC),
        "$(location {}:stage3-libstdc++.a)".format(LIBSTDCXX),
        "$(location {})".format(ACCEPTANCE_SOURCE),
        "$(exe cellar//bootstrap/stage1/coreutils-final:od)",
        LLVM_VERSION,
    ],
    chdir = True,
    directory = True,
    env = {
        "PATH": "/nonexistent-bootstrap-path",
        "LC_ALL": "C",
    },
    files = ["passed"],
    tool = "cellar//bootstrap/stage1/bash:bash",
)

result_test(
    name = "gcc-clang",
    result = ":gcc-clang-result[passed]",
)

# --- The stages Clang builds ---

export_file(name = "headers.sh")

runtime_headers(X86_64)

[clang_stage(
    archiver = ":{}-llvm-llvm-ar".format(previous),
    config = X86_64,
    stage = stage,
    tree = ":{}-toolchain".format(previous),
) for stage, previous in PREDECESSOR.items()]

# stage2's Clang compiles as the GCC-built one does, so stage3 reproduces
# stage2 byte for byte.
[compare_test(
    name = "compare-" + name,
    actual = ":stage3-" + name,
    expected = ":stage2-" + name,
) for name in compared_outputs("stage3", X86_64)]

export_file(name = "tests/runtimes.cc")

[runtime_tests(
    acceptance_source = ACCEPTANCE_SOURCE,
    config = X86_64,
    stage = stage,
) for stage in PREDECESSOR]

# --- Installation ---

# The installed programs are stage3's without their symbol tables, which a
# static program never reads. The compare tests check the programs as linked.
INSTALLED_PROGRAMS = {
    "clang": ":stage3-clang-clang",
    "ld.lld": ":stage3-lld-lld",
    "llvm": ":stage3-llvm-llvm",
}

[generate(
    name = "installed-" + program,
    args = [
        "--strip-all",
        "$(location {})".format(target),
    ],
    output = program,
    output_flags = ["-o"],
    tool = BINUTILS + ":strip",
) for program, target in INSTALLED_PROGRAMS.items()]

export_file(name = "alias.c")

musl_toolchain(
    config = X86_64,
    programs = {program: ":installed-" + program for program in INSTALLED_PROGRAMS},
    stage = "stage3",
)

export_file(name = "tests/toolchain.sh")

generate(
    name = "toolchain-result",
    args = [
        "--noprofile",
        "--norc",
        "$(location :tests/toolchain.sh)",
        "$(location :toolchain)",
        "$(location {})".format(ACCEPTANCE_SOURCE),
        "$(location :tests/runtimes.cc)",
        "$(exe cellar//bootstrap/stage1/coreutils-final:od)",
        "$(exe cellar//bootstrap/stage1/grep:grep)",
        "$(location {}:headers)".format(MUSL),
        "$(location {}:headers)".format(X86_64.linux),
        "$(exe cellar//bootstrap/stage1/diffutils:cmp)",
        "$(exe {}:readelf)".format(BINUTILS),
        LLVM_VERSION,
    ],
    chdir = True,
    directory = True,
    env = {
        "PATH": "/nonexistent-bootstrap-path",
        "TMPDIR": ".",
        "LC_ALL": "C",
    },
    files = ["passed"],
    tool = "cellar//bootstrap/stage1/bash:bash",
)

result_test(
    name = "toolchain-test",
    result = ":toolchain-result[passed]",
)

# --- Inventory ---

export_file(name = "inventory.bzl")

export_file(name = "inventory.py")

inventory_targets(roots = ROOTS)
