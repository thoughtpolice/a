<!-- SPDX-FileCopyrightText: © 2026 Austin Seipp -->
<!-- SPDX-License-Identifier: Apache-2.0 -->

# glibc 2.44

The GNU C library for x86_64 Linux, compiled and linked by the bootstrapped
[Clang and LLD](../llvm/README.md) with no GCC or binutils.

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

```sh
buck2 build cellar//bootstrap/stage1/glibc:installation
buck2 test cellar//bootstrap/stage1/glibc:
```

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
record into the inventory. Nothing but the two tests depends on `:reference`:

- `inventory-test` fails if the record no longer gives the committed inventory.
- `reference-test` fails unless every library, startup file and header in
  `:installation` is byte for byte what upstream's `make install` wrote.

To change the version, edit `VERSION` in [defs.bzl](defs.bzl) and the archive's
hash and size in `BUILD`; the flags are in [reference.sh](reference.sh). Then, as
after a change of compiler:

```sh
reference=$(buck2 build --show-full-simple-output \
  cellar//bootstrap/stage1/glibc:reference)
python3 cellar/bootstrap/stage1/glibc/inventory.py "$reference" \
  cellar/bootstrap/stage1/glibc/inventory-x86_64.bzl
```