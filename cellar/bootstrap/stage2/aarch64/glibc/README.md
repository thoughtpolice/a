<!-- SPDX-FileCopyrightText: © 2026 Austin Seipp -->
<!-- SPDX-License-Identifier: Apache-2.0 -->

# glibc 2.44 for AArch64

[The x86_64 port](../../../stage1/glibc/README.md) with another inventory: its
macros, scripts and sources build this one, and its README explains them. The
x86_64 Clang and LLD do all the work, so nothing here needs an ARM machine.

```sh
buck2 build cellar//bootstrap/stage2/aarch64/glibc:installation
buck2 test cellar//bootstrap/stage2/aarch64/glibc:
```

- The tests hold it to what upstream's configure script and Makefiles
  cross-build, byte for byte.
- The loader is `lib/ld-linux-aarch64.so.1`, as programs name it. The other
  libraries are in `lib64`.
- The builtins are those of the [AArch64 LLVM](../llvm/README.md)'s musl target,
  which its `stage0` cross-builds.
- `:installation-2.34` has no `libmvec`, which came to AArch64 with 2.38.
- The code is not compiled for branch target identification or pointer
  authentication, since Clang leaves both off unless told otherwise.

[inventory.bzl](inventory.bzl) and [release-headers.bzl](release-headers.bzl) are
regenerated as x86_64's are, from `:reference` and `:release-headers-VERSION` in
this package.
