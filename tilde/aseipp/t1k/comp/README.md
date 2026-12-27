<!-- SPDX-FileCopyrightText: © 2026 Austin Seipp -->
<!-- SPDX-License-Identifier: Apache-2.0 -->

# comp

comp is T1K's self-hosted compiler, `t1kc`: a T1K program that spec, the
Lean implementation ([`../spec`](../spec)), compiles to C. It runs the
same kernel and runtime, and must agree with spec on every program. The
plan, its constraints and the bootstrapping are in
[docs/selfhost.md](../docs/selfhost.md).

It is not written yet. Each module is a file, one per row of selfhost.md's
table, saying what it will hold; [`t1kc.t1`](t1kc.t1), the entry point,
only prints that t1kc is not written.

```
buck2 build depot-tilde//aseipp/t1k/comp:t1kc
```

is stage 0: spec's `t1k` interprets the kernel and then t1kc's sources, in
the order `BUILD` lists them, and compiles `main` to one C file
(`:stage0-c`), which the C++ toolchain compiles. `buck2 test
depot-tilde//aseipp/t1k/comp:stage0` builds and runs it.

## Input and output

t1kc runs the same interpreted (stage 0, by any implementation of T1K) and
compiled, so it uses only what every implementation has: the ports. It
reads a *bundle* on standard input and writes C on standard output; it
reports errors and warnings on standard error (`write-error-byte`) as
spec does, and ends with `exit`, with status 1 after an error. An
interpreter able to run it needs standard input, standard output, standard
error and an exit status, nothing more ([docs/bootstrap.md](../docs/bootstrap.md),
plan D).

A bundle is a line of options, as t1kc's command line would take them, then
each source as a header line and its bytes, then a line `@@`:

```
--target p64 --int-bits 64 -o prog.c
@ 1234 kernel/00-control.t1
<exactly 1234 bytes>
@ 567 prog.t1
<exactly 567 bytes>
@@
```

The sources are interpreted in order: the kernel's, then the program's,
then the runtime's (`rt/t1k.h`, `rt/heap.c`, `rt/vm.c`, which the C embeds),
recognized by name. With `--run`, t1kc interprets the program rather than
compiling it, and what follows `@@` is the program's standard input. A
Buck rule makes bundles from files; a C host on the embedding API can give
the usual `t1kc FILE... -o FILE` later.
