# SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
# SPDX-License-Identifier: Apache-2.0

"""Helpers for Rust targets that shims.bzl's rules don't cover."""

# The target to give bindgen, which otherwise parses headers for the machine it
# runs on. C types differ between targets (va_list, wchar_t, long), so bindings
# made without it are wrong in a cross-build, and nothing says so. Pass it to
# clang, after bindgen's `--`:
#
#   cmd = "bindgen wrapper.h -o $OUT -- -I. " + rust.bindgen_target
_BINDGEN_TARGET = "--target=" + select({
    # Rust's UEFI targets use Windows COFF/ABI LLVM targets. Clang does not
    # recognize aarch64-unknown-uefi, so use the llvm-target values from the
    # corresponding Rust target specifications for both architectures.
    "toolchains//cfg/target:target[x86_64-unknown-uefi]": "x86_64-unknown-windows",
    "toolchains//cfg/target:target[x86_64-unknown-linux-gnu]": "x86_64-unknown-linux-gnu",
    "toolchains//cfg/target:target[x86_64-apple-darwin]": "x86_64-apple-darwin",
    "toolchains//cfg/target:target[x86_64-pc-windows-msvc]": "x86_64-pc-windows-msvc",
    "toolchains//cfg/target:target[aarch64-unknown-uefi]": "aarch64-unknown-windows",
    "toolchains//cfg/target:target[aarch64-unknown-linux-gnu]": "aarch64-unknown-linux-gnu",
    "toolchains//cfg/target:target[aarch64-apple-darwin]": "aarch64-apple-darwin",
    "toolchains//cfg/target:target[aarch64-pc-windows-msvc]": "aarch64-pc-windows-msvc",
    "toolchains//cfg/target:target[wasm32-unknown-unknown]": "wasm32-unknown-unknown",
})

rust = struct(
    bindgen_target = _BINDGEN_TARGET,
)
