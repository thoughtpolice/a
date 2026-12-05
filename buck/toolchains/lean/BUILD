# SPDX-FileCopyrightText: © 2026 Austin Seipp
# SPDX-License-Identifier: Apache-2.0

load("@root//buck/shims:shims.bzl", "shims")
load(":defs.bzl", "cxx_toolchain_for_exec", "lean_toolchain", "lean_toolchain_check")

# Lean comes from the Nix dev shell (buck/nix/lean4.nix), like the C++
# and Rust compilers, so all three link with the same Nix linker wrapper.

# Composes every lean, leanir, leanexport and leanchecker invocation; see
# tool.py.
shims.python_binary(
    name = "tool",
    main = "tool.py",
    visibility = ["PUBLIC"],
)

# Checks that the lean on PATH is the one lean4.nix builds, and writes the
# include and link flags of its runtime. It reruns whenever the Nix
# expression or the flake lock changes, and its output is an input of every
# Lean action, so a new Lean rebuilds everything Lean.
lean_toolchain_check(
    name = "check",
    nix_expr = "root//buck/nix:lean4.nix",
    nix_lock = "root//buck/nix:flake.lock",
    tool = ":tool",
)

# lean.h, for C and C++ code implementing @[extern] functions. That code
# depends on this rather than :runtime, so that a precompiled library's
# shared object can include it without Lean's static runtime. A shared
# object of such code leaves the Lean symbols to the process loading it,
# which Mach-O allows only when told.
shims.cxx_library(
    name = "headers",
    exported_linker_flags = shims.select({
        "config//os:macos": ["-Wl,-undefined,dynamic_lookup"],
        "DEFAULT": [],
    }),
    exported_preprocessor_flags = ["@$(location :check[cflags])"],
    visibility = ["PUBLIC"],
)

# lean.h and Lean's runtime and standard library, for the generated C and
# for programs that call Lean code. It does not take :headers, whose
# linker flag would let a macOS program link with symbols missing.
shims.cxx_library(
    name = "runtime",
    exported_post_linker_flags = ["@$(location :check[ldflags])"],
    exported_preprocessor_flags = ["@$(location :check[cflags])"],
    preferred_linkage = "static",
    visibility = ["PUBLIC"],
)

# Builds the shared objects of precompiled modules, which load into lean.
cxx_toolchain_for_exec(
    name = "exec-cxx",
    visibility = ["PUBLIC"],
)

lean_toolchain(
    name = "lean",
    check = ":check",
    tool = ":tool",
    visibility = ["PUBLIC"],
)
