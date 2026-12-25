<!-- SPDX-FileCopyrightText: © 2026 Austin Seipp -->
<!-- SPDX-License-Identifier: Apache-2.0 -->

# LLVM for glibc

`:toolchain` is the [LLVM installation](../llvm/README.md) for programs that use
[glibc](../glibc/README.md): the same `clang`, `ld.lld` and LLVM tools, with a
glibc sysroot and LLVM's runtimes compiled for it. The programs themselves are
still static musl ones, so they run on any x86_64 Linux. The
[AArch64 toolchains](../../stage2/aarch64/llvm-gnu/README.md) come from the same
macros.

```sh
buck2 build cellar//bootstrap/stage1/llvm-gnu:toolchain
buck2 test cellar//bootstrap/stage1/llvm-gnu:
```

- `sysroot` holds glibc, the Linux headers, `libunwind.h` and `libgcc_s`.
- `lib/x86_64-unknown-linux-gnu` holds libc++, libc++abi, libc++experimental and
  libunwind as static, position-independent libraries. Programs link glibc
  dynamically and these statically; `-static` and `-static-pie` work too.
- `bin/x86_64-unknown-linux-gnu.cfg` selects all of this, and the file named for
  Clang's built-in musl target makes glibc the default. Other targets, such as
  WebAssembly, read neither. Naming that musl target finds the glibc sysroot too,
  so programs for musl need the [musl installation](../llvm/README.md).

`libgcc_s.so.1` is LLVM's libunwind under GCC's name and
[symbol versions](libgcc_s.map). glibc opens it for `pthread_exit`,
`pthread_cancel` and `backtrace`, and Rust links it. It lacks the
`__register_frame_info` family and GCC's arithmetic functions, which the static
builtins supply, so it is not a replacement for a distribution's own copy.

A program linked here needs a glibc at least as new as the newest symbol version
it uses, which can be as late as 2.44. `:toolchain-2.34` and `:toolchain-2.39` are
the same toolchain for programs that also run with that release and any later
one. They have its headers, [libraries that only link](../glibc/README.md#older-releases),
and LLVM's runtimes compiled against both. `-static` programs hold glibc 2.44
whichever toolchain links them. With `-z pack-relative-relocs` a program needs
glibc 2.36, and the linker does not refuse it for 2.34.

`toolchain-test`, and one like it for each older release, builds the installation's
acceptance programs. It checks that they need only glibc and no symbol version
newer than the release, that the driver looks nowhere outside the installation,
and that no library holds code GCC compiled. It runs none of them.
`toolchain-PROGRAM-test` runs each with glibc 2.44's loader and compares what it
prints. Together they cover threads and their cancellation, thread-local storage,
`iconv`, locales, C++23, static and static-PIE programs, and exceptions thrown
between a program and a library it loads.
