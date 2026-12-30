# SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
# SPDX-License-Identifier: Apache-2.0

load("@prelude//:paths.bzl", "paths")
load("@root//buck/shims:package.bzl", "pkg")
load("@root//buck/shims:rust.bzl", "rust")
load("@root//buck/shims:shims.bzl", "shims")

VERSION = pkg.version()

shims.http_archive(
    name = "src",
    sha256 = "c588f4c202a6e009258125f163b4964a435aa2c9abc0f158de2a7c8d2682e684",
    strip_prefix = "mimalloc-{VERSION}".format(VERSION = VERSION),
    sub_targets = [
        "include/mimalloc.h",
        "include/mimalloc-new-delete.h",
        "include/mimalloc-override.h",
        "include/mimalloc-profile.h",
        "include/mimalloc-stats.h",
        "src/alloc/alloc-aligned.c",
        "src/alloc/alloc-generic.c",
        "src/alloc/alloc-posix.c",
        "src/alloc/alloc.c",
        "src/alloc/page-queue.c",
        "src/alloc/page.c",
        "src/arena/arena-alloc.c",
        "src/arena/arena-heap.c",
        "src/arena/arena-page-alloc.c",
        "src/arena/arena-page.c",
        "src/arena/arena.c",
        "src/arena/bitmap-chunk.c",
        "src/arena/bitmap.c",
        "src/heap/heap.c",
        "src/heap/page-map.c",
        "src/heap/process.c",
        "src/heap/subproc.c",
        "src/heap/theap.c",
        "src/prim/os.c",
        "src/prim/osx/alloc-override-zone.c",
        "src/prim/prim-tls.c",
        "src/prim/prim.c",
        "src/profile/pprof-os.c",
        "src/profile/pprof-write.c",
        "src/profile/pprof.c",
        "src/profile/sample-guarded.c",
        "src/profile/sample-profile.c",
        "src/profile/usdt.c",
        "src/util/libc.c",
        "src/util/memid.c",
        "src/util/options.c",
        "src/util/random.c",
        "src/util/stats.c",
        "src/util/threadlocal.c",
    ],
    type = "tar.gz",
    urls = [
        "https://github.com/microsoft/mimalloc/archive/refs/tags/v{VERSION}.tar.gz".format(VERSION = VERSION),
    ],
)

# MARK: C/C++ library

EXPORTED_HEADERS = {
    "mimalloc.h": ":src[include/mimalloc.h]",
    "mimalloc-new-delete.h": ":src[include/mimalloc-new-delete.h]",
    "mimalloc-override.h": ":src[include/mimalloc-override.h]",
    "mimalloc-profile.h": ":src[include/mimalloc-profile.h]",
    "mimalloc-stats.h": ":src[include/mimalloc-stats.h]",
}

# CMake's mi_sources. prim/prim.c includes the platform's own prim.c, and
# alloc/alloc.c includes free.c and alloc-override.c; compiling any of those
# as well would define their symbols twice.
MIMALLOC_SRCS = [
    ":src[src/alloc/alloc-aligned.c]",
    ":src[src/alloc/alloc-generic.c]",
    ":src[src/alloc/alloc-posix.c]",
    ":src[src/alloc/alloc.c]",
    ":src[src/alloc/page-queue.c]",
    ":src[src/alloc/page.c]",
    ":src[src/arena/arena-alloc.c]",
    ":src[src/arena/arena-heap.c]",
    ":src[src/arena/arena-page-alloc.c]",
    ":src[src/arena/arena-page.c]",
    ":src[src/arena/arena.c]",
    ":src[src/arena/bitmap-chunk.c]",
    ":src[src/arena/bitmap.c]",
    ":src[src/heap/heap.c]",
    ":src[src/heap/page-map.c]",
    ":src[src/heap/process.c]",
    ":src[src/heap/subproc.c]",
    ":src[src/heap/theap.c]",
    ":src[src/prim/os.c]",
    ":src[src/prim/prim-tls.c]",
    ":src[src/prim/prim.c]",
    ":src[src/profile/pprof-os.c]",
    ":src[src/profile/pprof-write.c]",
    ":src[src/profile/pprof.c]",
    ":src[src/profile/sample-guarded.c]",
    ":src[src/profile/sample-profile.c]",
    ":src[src/profile/usdt.c]",
    ":src[src/util/libc.c]",
    ":src[src/util/memid.c]",
    ":src[src/util/options.c]",
    ":src[src/util/random.c]",
    ":src[src/util/stats.c]",
    ":src[src/util/threadlocal.c]",
] + shims.select({
    "config//os:macos": [":src[src/prim/osx/alloc-override-zone.c]"],
    "DEFAULT": [],
})

# Fozzie's fuzz builds give every C library in a target SanitizerCoverage,
# but the allocator is not code under test. Its paths depend on the heap's
# history rather than the input, so one input run twice covers different
# allocator code, and its comparisons would crowd the fuzzer's dictionary.
MIMALLOC_COMPILER_FLAGS = shims.select({
    "toolchains//cfg/instrumentation:instrumentation[none]": [],
    "DEFAULT": ["-fno-sanitize-coverage=inline-8bit-counters,pc-table,trace-cmp"],
})

# The sources find the internal headers through include/ and each other by
# relative path ("../arena/bitmap.h"); naming the tree makes it an input of
# every compile.
MIMALLOC_PREPROCESSOR_FLAGS = [
    "-I$(location :src)/include",
    "-DMI_SECURE=0",
    "-DMI_DEBUG=0",
    "-DMI_STATS=1",
]

shims.cxx_library(
    name = "mimalloc",
    srcs = MIMALLOC_SRCS,
    compiler_flags = MIMALLOC_COMPILER_FLAGS,
    exported_headers = EXPORTED_HEADERS,
    header_namespace = "",
    preferred_linkage = "static",
    preprocessor_flags = MIMALLOC_PREPROCESSOR_FLAGS,
    visibility = ["PUBLIC"],
)

# Static allocator override for final executables. link_whole is required so
# constructor-only platform support (notably the macOS malloc zone) is kept.
#
# Not on Windows: there the C runtime that every object links (the dynamic
# UCRT, /MD, as rustc's) owns malloc, and a static library cannot replace
# it (alloc-override.c is compiled out under _DLL); mimalloc overrides it
# only as a DLL, patched in by its prebuilt mimalloc-redirect.dll. On
# Windows this is mimalloc alone, for what calls mi_malloc by name.
shims.cxx_library(
    name = "mimalloc-override",
    srcs = MIMALLOC_SRCS,
    compiler_flags = MIMALLOC_COMPILER_FLAGS + shims.select({
        "config//os:windows": [],
        "DEFAULT": ["-fno-builtin-malloc"],
    }),
    exported_headers = EXPORTED_HEADERS,
    exported_linker_flags = shims.select({
        "config//os:linux": [
            "-pthread",
            "-lrt",
        ],
        "config//os:macos": ["-pthread"],
        "config//os:windows": [
            "bcrypt.lib",
            "psapi.lib",
        ],
    }),
    header_namespace = "",
    link_whole = True,
    preferred_linkage = "static",
    preprocessor_flags = MIMALLOC_PREPROCESSOR_FLAGS + [
        "-DMI_MALLOC_OVERRIDE=1",
    ],
    visibility = ["PUBLIC"],
)

# MARK: C/C++ tests

CXX_TESTS = map(
    lambda f:
    # (source file, test name)
    (
        f,
        paths.basename(f).replace(".c", ""),
    ),
    glob(["test-*.c"]),
)

# Standalone binary to test statistics API and print sizes
shims.cxx_binary(
    name = "test-stats-debug",
    srcs = ["test-stats.c"],
    link_style = "static",
    deps = [":mimalloc"],
)

[
    shims.cxx_binary(
        name = "{}-exe".format(t),
        srcs = [src],
        link_style = "static",
        deps = [":mimalloc"],
    )
    for (src, t) in CXX_TESTS
]

[
    shims.command_test(
        name = "{}".format(t),
        cmd = ["$(exe :{}-exe)".format(t)],
    )
    for (_, t) in CXX_TESTS
]

# MARK: Rust bindings

shims.write_file(
    name = "bindgen-wrapper.h",
    contents = [
        '#include "mimalloc.h"',
        '#include "mimalloc-stats.h"',
    ],
)

shims.cxx_genrule(
    name = "mimalloc_ffi.rs",
    srcs = EXPORTED_HEADERS | {
        "bindgen-wrapper.h": ":bindgen-wrapper.h",
    },
    out = "mimalloc_ffi.rs",
    cmd = "bindgen bindgen-wrapper.h -o $OUT -- -I. " + rust.bindgen_target,
)

shims.write_file(
    name = "ffi_lib.rs",
    contents = [
        "mod mimalloc_ffi;",
        "pub use mimalloc_ffi::*;",
    ],
)

# layer this into a filegroup so that rust-project and rust-analyzer can
# more easily find the source code for this crate
shims.filegroup(
    name = "mimalloc-ffi-lib-src",
    srcs = {
        "lib.rs": ":ffi_lib.rs",
        "mimalloc_ffi.rs": ":mimalloc_ffi.rs",
    },
)

shims.rust_library(
    name = "mimalloc-ffi-rs",
    srcs = [":mimalloc-ffi-lib-src"],
    crate = "mimalloc_ffi",
    crate_root = "mimalloc-ffi-lib-src/lib.rs",
    tests = [":rust-test"],
    deps = [":mimalloc"],
)

shims.rust_library(
    name = "rust",
    srcs = ["lib.rs"],
    crate = "mimalloc",
    tests = [":rust-test"],
    deps = [":mimalloc-ffi-rs"],
)

# MARK: Rust tests

shims.rust_test(
    name = "rust-test",
    srcs = ["lib.rs"],
    deps = [":mimalloc-ffi-rs"],
)

# Standalone test binary to print JSON statistics
shims.rust_binary(
    name = "test-stats-print",
    srcs = ["test-stats-print.rs"],
    crate_root = "test-stats-print.rs",
    deps = [":rust"],
)

# Test that prints JSON statistics (also runnable as a test)
shims.rust_test(
    name = "test-stats-print-test",
    srcs = ["test-stats-print.rs"],
    crate_root = "test-stats-print.rs",
    deps = [":rust"],
)
