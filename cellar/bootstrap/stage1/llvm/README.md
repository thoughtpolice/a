<!-- SPDX-FileCopyrightText: 2026 Austin Seipp -->
<!-- SPDX-License-Identifier: Apache-2.0 -->

# LLVM 23.1

This package builds LLVM from its 23.1.8 release tarball with the final [GCC 13.5 stage](../gcc13/README.md), its
[C++ library](../libstdcxx13/README.md), binutils 2.41 and musl 1.2.5. The
`gcc` stage delivers Clang, LLD, llvm-ar and the TableGen generators they
need, with the AArch64, WebAssembly and X86 back ends, statically linked for x86_64 Linux.
That Clang then builds musl and Clang's own runtimes, and with them LLVM
again, twice. The third build reproduces the second byte for byte, and
`:toolchain` installs it: a Clang toolchain that built itself and needs
nothing from GCC.

```sh
buck2 test @mode//sandbox -c buck2.local_sandbox_read_paths=/proc/self \
  cellar//bootstrap/stage1/llvm:
```

## Sources

The tarball is extracted twice, into two trees. `:compiler-source` holds
the projects the compiler is built from and the Bazel overlay describing
them, without their test suites and manuals. `:runtimes-source` holds
compiler-rt's builtins, libunwind, libc++abi and libc++. A change to the
runtimes' files leaves the compiler's tree, and so every compiled LLVM
object, as it is.

## Inventory

LLVM's own Bazel build files, under `utils/bazel/llvm-project-overlay` in
the tarball, describe every library: its sources, include directories,
defines and TableGen invocations. [inventory.py](inventory.py) evaluates them
for one configuration, x86_64 Linux with musl and GCC, the AArch64, WebAssembly
and X86 targets, and neither zlib nor zstd, and writes the closure of the requested
tools to [inventory.bzl](inventory.bzl). No build runs it. `buck2 run` runs it with
the [bootstrapped Python](../python/README.md) and rewrites the inventory
from the extracted trees for the tools it already names, and for any more
given after `--`:

```sh
buck2 run cellar//bootstrap/stage1/llvm:inventory
buck2 run cellar//bootstrap/stage1/llvm:inventory -- //llvm:llvm-cov
```

LLVM's smaller tools are one program, `llvm`, as in a CMake build with
`LLVM_TOOL_LLVM_DRIVER_BUILD`: `DRIVER_TOOLS` in inventory.py lists the ones it
holds, and the name it runs under picks one.

From inside `cellar/`, which is a project of its own, the same command
extracts the tarball again into `cellar/buck-out`.

To move to another release, change `LLVM_VERSION` in [defs.bzl](defs.bzl) and
the hash and size in [BUILD](BUILD), then make both inventories again, this one
first, since AArch64's holds what differs from it:

```sh
buck2 run cellar//bootstrap/stage1/llvm:inventory
buck2 run cellar//bootstrap/stage2/aarch64/llvm:inventory
```

The evaluation follows Bazel's rules. Globs stay within their package,
selects resolve against the configuration, and a library's `defines` and
`includes` also reach every library that depends on it. TableGen receives
the include directories of its `td_library` dependencies, the workspace root
and the directory of its input. Headers that exist only in the overlay, such
as `llvm/Config/config.h`, are taken from it.

The runtimes have no Bazel overlay. The inventory instead records the
literal source and header lists their CMake files assign, such as the headers
libc++ installs and the generic compiler-rt builtins, and
[runtimes.bzl](runtimes.bzl) makes the configuration's choices among them.

The inventory holds no LLVM source text. Files the overlay writes from
templates are recorded as recipes, which [defs.bzl](defs.bzl) applies to the
tarball with sed and catm. A file the overlay makes with one of LLVM's
Python scripts, such as the HTML logger's page bundled into Clang, is
recorded as that script and its arguments, and the build runs it with the
bootstrapped Python. Only the few lines the overlay writes itself, such as
`VCSRevision.h`, are inline.

## Configuration

[defs.bzl](defs.bzl) instantiates the inventory for one compiler stage.
Every library becomes an archive of per-source objects, and every TableGen
invocation an action that runs the stage's own generator. Generated headers
form one tree per generator: a library compiles against the tree of the
latest generator it needs, so `llvm-min-tblgen` and `llvm-tblgen` never wait
on their own outputs. Files made by Python scripts join only the
`clang-tblgen` tree, so only Clang's libraries wait for Python.

The flags are those of an LLVM release build, at the `-O2` of Bazel's opt
mode where CMake's release builds use `-O3`: `-DNDEBUG`, without assertions,
ABI-breaking checks, exceptions or RTTI, with `-ffunction-sections` and
`-fdata-sections`, and programs linked with `--gc-sections`. The overlay's
host and default triples name glibc; this build uses
`x86_64-unknown-linux-musl`. Binaries link with an 8 MiB `PT_GNU_STACK`
size, because musl's 128 KiB default thread stack is too small for LLVM's
recursive passes and musl takes new threads' stack size from that header.
They allocate through [mimalloc](../mimalloc/README.md), like GCC 13's
compilers.

## Runtimes

[runtimes.bzl](runtimes.bzl) builds, with one stage's Clang and llvm-ar, the
C library and runtimes that a static program links against. Each follows
what its upstream build does for static x86_64 Linux with musl, at `-O2` and
without warning flags. Its macros take a config, here `X86_64`; the
[AArch64](../../stage2/aarch64/llvm/README.md) and [glibc](../llvm-gnu/README.md)
packages use them with their own.

- musl 1.2.5, from the sources and generated tables of
  [the GCC-built musl](../musl12/README.md), with the flags musl's configure
  picks for Clang: freestanding C99, `-O2` with `-O3` for its string,
  allocation and internal code, and no unwind tables.
- compiler-rt's builtins, `clang_rt.crtbegin.o` and `clang_rt.crtend.o`. The
  builtins are the generic, 128-bit float, bfloat16 and x87 sources, with the
  x86_64 versions replacing generic ones as `filter_builtin_sources` does,
  compiled position independent and hidden as a runtimes build does.
- libunwind, libc++abi and libc++, with libc++'s `__config_site` written from
  its template as CMake's `configure_file` would: the stable ABI, musl,
  threads, every optional library feature, the time zone database in
  `libc++experimental.a`, and no hardening by default. `libc++.a` also holds
  libc++abi, as `LIBCXX_ENABLE_STATIC_ABI_LIBRARY` arranges, because a static
  link names only `-lc++`. libunwind and libc++abi keep their assertions, as
  upstream builds them by default. libc++'s own script writes `libcxx.imp`,
  the include-what-you-use mapping of its private headers to public ones.
- mimalloc, compiled as for GCC 13.

Clang compiles them against musl's headers and the
[Linux UAPI headers](../linux-headers/README.md); libc++'s atomics wait with
futexes from `<linux/futex.h>`. libc++ also reads LLVM libc's shared
headers, and the builtins SipHash, from the compiler's tree. Upstream's
CMake would also give libunwind, libc++abi and libc++ pragmas asking the
linker for `-ldl` and `-lpthread`; musl's `libc.a` holds those functions, so
this build leaves them out. Clang enables no stack protector by default, so
musl's startup code needs no exceptions either.

A stage's compilers are the previous stage's Clang, LLD and llvm-ar: the
`stage2-` compilers come from the `gcc` stage, and the `stage3-` compilers
from `stage2`. They link with LLD directly and ask it for the
`PT_GNU_EH_FRAME` header libunwind reads, as Clang's driver does. A stage's
runtimes are what its compilers build, and `stage2-link-runtime` and
`stage3-link-runtime` link a program against them. `libcxx-headers` holds
the headers libc++ and libc++abi install, with the generated configuration,
and `libunwind-headers` those of libunwind.

## Self-build

The `gcc` stage is the first of three. Each later stage is the whole
inventory again, compiled by the previous stage's Clang, archived by its
llvm-ar and linked by its LLD against the runtimes that Clang built, with
mimalloc compiled by the same Clang. Both use the `gcc` stage's flags.
`clang_stage` in [stages.bzl](stages.bzl) makes such a stage, for AArch64 too.

- `stage2` is compiled by the `gcc` stage's Clang.
- `stage3` is compiled by `stage2`'s Clang.

The `gcc` stage's Clang and `stage2`'s Clang come from the same source, so
they should translate alike even though GCC compiled one and Clang the other.
Then `stage3` comes out the same as `stage2`, and the `compare-` tests check
that byte for byte for every program, runtime library and startup file.

## Installation

`:toolchain` installs `stage3` and its runtimes as a native installation
that is its own sysroot.

- `bin/clang`, `bin/ld.lld` and `bin/llvm`, which binutils 2.41's
  `strip` copies without their symbol tables; the `compare-` tests check
  the programs as linked. Every other program is a small launcher, built from
  [alias.c](alias.c), that runs one of those three under its own name, since
  Buck keeps no links inside an installation. `ALIASES` in
  [defs.bzl](defs.bzl) lists them: `clang++` and the other driver modes,
  LLD's `wasm-ld`, `ld64.lld` and `lld-link`, and `llvm-ar`, `llvm-nm`,
  `llvm-objcopy`, `llvm-strip`, `llvm-dwp`, `llvm-symbolizer` and the rest.
- `bin/x86_64-unknown-linux-musl.cfg`, described below.
- Clang's resource headers and compiler-rt under `lib/clang/23`.
- libc++, libc++abi, libc++experimental and libunwind under
  `lib/x86_64-unknown-linux-musl`, and libc++'s headers and `libcxx.imp`
  under `include/c++/v1` and `include/x86_64-unknown-linux-musl/c++/v1`.
- musl's headers, libraries and startup files under `include` and `lib`,
  with the Linux UAPI headers and `libunwind.h` beside musl's. Clang
  searches a musl sysroot's headers before its own, so libunwind's
  `unwind.h`, which lacks GCC's `_Unwind_Ptr` and kin, stays out in favor
  of Clang's. [headers.sh](headers.sh) copies these header trees into one
  `include` directory, since musl and the kernel share directories such as
  `scsi`, and fails if two trees hold the same file.
- The notices of every project it holds, under `share/licenses`.

Clang reads the configuration file named for its default target from its
own directory. The file names the installation as the sysroot and selects
compiler-rt, libunwind, libc++, LLD and static linking, so `bin/clang` and
`bin/clang++` build static programs from nothing outside the installation.

## Tests

`gcc-clang` compiles the installation's C and C++ acceptance programs with
Clang, against musl and libstdc++ 13, links them statically with LLD and GCC
13's runtime, and runs them: threads, TLS, varargs, iconv, setjmp, the STL,
RTTI and exceptions. It also checks both versions, the musl default target,
and that `--target=aarch64-unknown-linux-musl` emits an AArch64 object.

For `stage2` and `stage3`, `-native-c-test`, `-native-cxx-test` and
`-runtimes-test` link the installation's acceptance programs and
[tests/runtimes.cc](tests/runtimes.cc) with LLD against only that stage's
runtimes, and compare their output: exceptions unwound by libunwind,
`thread_local` destructors, futex waits, LLVM libc's float parsing inside
libc++, `std::filesystem` and `std::format`, and compiler-rt's 128-bit, half,
bfloat16 and x87 conversions and CPU detection.

`toolchain-test` uses only `:toolchain`, with no `PATH`. `clang` and
`clang++` build and run the same programs through the configuration file, a
C program walks its stack through `libunwind.h`, and a program links a
library that `llvm-ar` and `llvm-ranlib` made. The other tools read, strip,
symbolize and package split debug information from what Clang wrote, and
`wasm-ld` links a WebAssembly module. Every musl and Linux header
must lie in the installation unchanged, and the stripped programs must keep
their 8 MiB stack size. Every absolute path the driver gives
the compiler and linker must lie in the installation, the installed tools
and the programs they link must hold no code GCC compiled, and
`--target=aarch64-unknown-linux-musl` must still emit an AArch64 object.

`gcc-tblgen` checks both generators' versions and optimized, assertion-free
builds. `llvm-tblgen` must reproduce the value type table that the build took
from `llvm-min-tblgen`, emit the intrinsic enumeration, and reject an
undefined class. `inventory-test` reruns inventory.py on the extracted
trees with the binaries the inventory names, and fails if the result
differs from the committed file.
