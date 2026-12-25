<!-- SPDX-FileCopyrightText: © 2026 Austin Seipp -->
<!-- SPDX-License-Identifier: Apache-2.0 -->

# LLVM for AArch64 glibc

Toolchains whose programs use [AArch64's glibc](../glibc/README.md), laid out as
[x86_64's](../../../stage1/llvm-gnu/README.md) are and made by the same macros.

| Target | Runs on | Needs to build |
|---|---|---|
| `:cross-toolchain` | x86_64 | x86_64 alone |
| `:toolchain` | AArch64 | an AArch64 executor, for [its Clang](../llvm/README.md) |

Each also exists for programs that run with an older glibc, as `-2.34` and
`-2.39`. The two kinds differ only in the programs in `bin`: the sysroot and the
runtimes are the same files, built on x86_64. AArch64 glibc is the default target
of both.

```sh
buck2 build cellar//bootstrap/stage2/aarch64/llvm-gnu:cross-toolchain
buck2 test cellar//bootstrap/stage2/aarch64/llvm-gnu:
```

`toolchain-test` builds the test programs with `:cross-toolchain` and checks them
without running any, so it passes on x86_64. `toolchain-PROGRAM-test` runs each
program, and `toolchain-native-test` checks that `:toolchain` builds the same
bytes as `:cross-toolchain`. Those need an AArch64 executor, and an x86_64 machine
without one skips them.

Under QEMU's user mode, `native-c` fails with any glibc: QEMU gives a dynamic
program no room for `brk`, and `malloc` then changes `errno`, which that program
checks.
