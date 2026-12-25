<!-- SPDX-FileCopyrightText: © 2026 Austin Seipp -->
<!-- SPDX-License-Identifier: Apache-2.0 -->

# glibc 2.44

The GNU C library for x86_64 Linux, compiled and linked by the bootstrapped
[Clang and LLD](../llvm/README.md) with no GCC or binutils.
[llvm-gnu](../llvm-gnu/README.md) makes a toolchain of it. The macros, scripts and
sources here also build [AArch64's glibc](../../stage2/aarch64/glibc/README.md),
on x86_64.

`:installation` holds what a sysroot needs: the loader, every shared and static
library, the startup files, the linker scripts and the headers. It leaves out
glibc's programs (`ldconfig`, `locale`, `iconv` and the rest), the `gconv`
character set modules, the locales, the time zone tools and the translations.
Inside `libc.so.6` are the C locale and the conversions among ASCII, UTF-8, UCS-2
and UCS-4. Every other locale, C.UTF-8 included, and every other character set,
UTF-16 and ISO 8859 included, is a file that a program finds in the system it
runs on.
Where upstream installs a `.so` link, this has a copy of the library, since Buck
keeps no links inside an installation; its soname is the same.

The source has one change, [variant-pcs.patch](patches/variant-pcs.patch), which
touches only AArch64. The dynamic linker must know which functions preserve the
vector registers, and Clang marks such a function but not its aliases, by which
`libmvec` exports many of them.

```sh
buck2 build cellar//bootstrap/stage1/glibc:installation
buck2 test cellar//bootstrap/stage1/glibc:
```

## Older releases

`:installation-2.34` and `:installation-2.39` are sysroots for programs that must
also run on systems with those releases. They are only for linking: nothing runs
in them.

- The headers are the release's own, from its source.
- Each shared library is a stub that [stub.py](stub.py) derives from this
  version's. glibc never drops a symbol version, so its current library holds all
  of an older one's. The release's `.abilist` files say which those are and how
  large each variable was, and the build fails if one is missing. A function or
  version that came later does not link.
- The archives and startup files are 2.44's, since programs hold them.

RHEL 9 and its relatives have 2.34, and Ubuntu 24.04 has 2.39. To add a release,
extend `RELEASES` in [defs.bzl](defs.bzl), with `lacks` for a CPU on which it
has fewer libraries, name its archive in `BUILD` and regenerate
[release-headers.bzl](release-headers.bzl) as below. Nothing before 2.34 would
work, because 2.34 moved the symbols that `crt1.o` and `libc_nonshared.a` use.

Three obsolete symbols that no header declares, `_dl_mcount_wrapper`,
`__ivaliduser` and `_res_opcodes`, linked with the older releases and do not here:
2.44 keeps them for existing programs alone. Nor do the 2.34 sysroots have
`libcrypt` or `<crypt.h>`, which glibc could still build then and has since
dropped.

## How it is built

[defs.bzl](defs.bzl) declares an action for each generated file, object, archive
and link. The data is in [inventory-x86_64.bzl](inventory-x86_64.bzl): each
object's source and flags, each library's members and link arguments, the
system call stubs, the installed headers, and the short files that configure and
the Makefiles print, such as `config.h`. The rest of the generated files come
from glibc's own awk, Python and shell programs, run as single actions.

- Objects compile inside their source directory, as they do upstream, because
  `assert` records the source's path as the compiler was given it.
- Some of the awk programs sort through a pipe, and quietly print nothing without
  a shell. They need [gawk 5.3.2](../gawk53/README.md), and get Bash and
  `sort` from the userland.
- [as-const.py](as-const.py) runs glibc's `gen-as-const.py`, which passes the
  compiler its input through `/bin/sh` and temporary files, with pipes.
- The builtins are those of LLVM's musl target, which use no C library.

## Where the inventory comes from

`:reference` builds glibc the way upstream does, with its configure script and
Makefiles, and records every command. [inventory.py](inventory.py) turns the
record into the inventory. `:release-headers-VERSION` does so for an older release,
as far as installing its headers. Nothing but the tests depends on these:

- `inventory-test` fails if the record no longer gives the committed inventory.
- `reference-test` fails unless every library, startup file and header in
  `:installation` is byte for byte what upstream's `make install` wrote.
- `release-headers-VERSION-test` fails unless the headers in
  `:installation-VERSION` are those the release's `make install-headers` wrote. It
  leaves out `gnu/stubs.h` and `gnu/lib-names.h`, which need a finished library and
  are 2.44's here, less the libraries that the release lacks.

To change the version, edit `VERSION` in [defs.bzl](defs.bzl) and the archive's
hash and size in `BUILD`; the flags are in [reference.sh](reference.sh). Then, as
after a change of compiler:

```sh
reference=$(buck2 build --show-full-simple-output \
  cellar//bootstrap/stage1/glibc:reference)
python3 cellar/bootstrap/stage1/glibc/inventory.py "$reference" \
  cellar/bootstrap/stage1/glibc/inventory-x86_64.bzl
```

To add an older release, or after changing [release-headers.sh](release-headers.sh),
build each `:release-headers-VERSION` in the same way and name them all:

```sh
python3 cellar/bootstrap/stage1/glibc/release-headers.py \
  cellar/bootstrap/stage1/glibc/inventory-x86_64.bzl \
  cellar/bootstrap/stage1/glibc/release-headers.bzl \
  2.34="$headers_2_34" 2.39="$headers_2_39"
```
