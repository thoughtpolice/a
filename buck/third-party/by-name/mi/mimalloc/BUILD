# SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
# SPDX-License-Identifier: Apache-2.0

load("@prelude//:paths.bzl", "paths")
load("@root//buck/shims:package.bzl", "pkg")
load("@root//buck/shims:rust.bzl", "rust")
load("@root//buck/shims:shims.bzl", "shims")

VERSION = pkg.version()

shims.http_archive(
    name = "src",
    sha256 = "3b4a15153a59905995f7070296ed604bb5ccc00cabb8b93446931aff77224d47",
    strip_prefix = "mimalloc-{VERSION}".format(VERSION = VERSION),
    sub_targets = [
        "include/mimalloc-override.h",
        "include/mimalloc.h",
        "include/mimalloc/internal.h",
        "include/mimalloc/prim.h",
        "include/mimalloc/types.h",
        "include/mimalloc/track.h",
        "include/mimalloc/atomic.h",
        "include/mimalloc/bits.h",
        "include/mimalloc-new-delete.h",
        "include/mimalloc-stats.h",
        "include/mimalloc-profile.h",
        "include/mimalloc/prim-tls.h",
        "src/page.c",
        "src/page-map.c",
        "src/free.c",
        "src/os.c",
        "src/libc.c",
        "src/bitmap.h",
        "src/prim/prim.c",
        "src/prim/prim-tls.c",
        "src/prim/unix/prim.c",
        "src/prim/wasi/prim.c",
        "src/prim/osx/alloc-override-zone.c",
        "src/prim/osx/prim.c",
        "src/prim/windows/prim.c",
        "src/random.c",
        "src/stats.c",
        "src/options.c",
        "src/alloc.c",
        "src/bitmap.c",
        "src/heap.c",
        "src/alloc-aligned.c",
        "src/alloc-override.c",
        "src/static.c",
        "src/arena.c",
        "src/page-queue.c",
        "src/init.c",
        "src/sample-guarded.c",
        "src/sample-profile.c",
        "src/subproc.c",
        "src/alloc-posix.c",
        "src/theap.c",
        "src/threadlocal.c",
    ],
    type = "tar.gz",
    urls = [
        "https://github.com/microsoft/mimalloc/archive/refs/tags/v{VERSION}.tar.gz".format(VERSION = VERSION),
    ],
)

# MARK: C/C++ library

EXPORTED_HEADERS = {
    "mimalloc.h": ":src[include/mimalloc.h]",
    "mimalloc-override.h": ":src[include/mimalloc-override.h]",
    "mimalloc/internal.h": ":src[include/mimalloc/internal.h]",
    "mimalloc/prim.h": ":src[include/mimalloc/prim.h]",
    "mimalloc/types.h": ":src[include/mimalloc/types.h]",
    "mimalloc/track.h": ":src[include/mimalloc/track.h]",
    "mimalloc/atomic.h": ":src[include/mimalloc/atomic.h]",
    "mimalloc/bits.h": ":src[include/mimalloc/bits.h]",
    "mimalloc-new-delete.h": ":src[include/mimalloc-new-delete.h]",
    "mimalloc-stats.h": ":src[include/mimalloc-stats.h]",
    "mimalloc-profile.h": ":src[include/mimalloc-profile.h]",
    "mimalloc/prim-tls.h": ":src[include/mimalloc/prim-tls.h]",
}

MIMALLOC_CORE_SRCS = [
    ":src[src/alloc.c]",
    ":src[src/alloc-aligned.c]",
    ":src[src/alloc-posix.c]",
    ":src[src/arena.c]",
    ":src[src/bitmap.c]",
    ":src[src/heap.c]",
    ":src[src/init.c]",
    ":src[src/libc.c]",
    ":src[src/options.c]",
    ":src[src/os.c]",
    ":src[src/page.c]",
    ":src[src/page-map.c]",
    ":src[src/prim/prim.c]",
    ":src[src/prim/prim-tls.c]",
    ":src[src/random.c]",
    ":src[src/sample-guarded.c]",
    ":src[src/sample-profile.c]",
    ":src[src/stats.c]",
    ":src[src/subproc.c]",
    ":src[src/theap.c]",
    ":src[src/threadlocal.c]",
]

MIMALLOC_SRCS = MIMALLOC_CORE_SRCS + shims.select(
    {
        "config//os:linux": [":src[src/prim/unix/prim.c]"],
        # prim/prim.c includes windows/prim.c, whose /INCLUDE pragmas pull
        # its object into every link: a second copy would be defined twice.
        "config//os:windows": [],
        "config//os:macos": [
            ":src[src/prim/osx/alloc-override-zone.c]",
            ":src[src/prim/unix/prim.c]",
        ],
    },
)

# prim/prim.c includes its selected platform implementation directly. The
# existing archive can tolerate the redundant platform object because it is
# loaded lazily, but a whole-archive override must not contain both copies.
MIMALLOC_OVERRIDE_SRCS = MIMALLOC_CORE_SRCS + shims.select({
    "config//os:macos": [":src[src/prim/osx/alloc-override-zone.c]"],
    "DEFAULT": [],
})

MIMALLOC_HEADERS = {
    "bitmap.h": ":src[src/bitmap.h]",
    "page-queue.c": ":src[src/page-queue.c]",
    "alloc-override.c": ":src[src/alloc-override.c]",
    "unix/prim.c": ":src[src/prim/unix/prim.c]",
    "windows/prim.c": ":src[src/prim/windows/prim.c]",
    "free.c": ":src[src/free.c]",
}

# Fozzie's fuzz builds give every C library in a target SanitizerCoverage,
# but the allocator is not code under test. Its paths depend on the heap's
# history rather than the input, so one input run twice covers different
# allocator code, and its comparisons would crowd the fuzzer's dictionary.
MIMALLOC_COMPILER_FLAGS = shims.select({
    "toolchains//cfg/instrumentation:instrumentation[none]": [],
    "DEFAULT": ["-fno-sanitize-coverage=inline-8bit-counters,pc-table,trace-cmp"],
})

MIMALLOC_PREPROCESSOR_FLAGS = [
    "-DMI_SECURE=0",
    "-DMI_DEBUG=0",
    "-DMI_STAT=2",
]

shims.cxx_library(
    name = "mimalloc",
    srcs = MIMALLOC_SRCS,
    compiler_flags = MIMALLOC_COMPILER_FLAGS,
    exported_headers = EXPORTED_HEADERS,
    header_namespace = "",
    headers = MIMALLOC_HEADERS,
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
    srcs = MIMALLOC_OVERRIDE_SRCS,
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
    headers = MIMALLOC_HEADERS,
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
