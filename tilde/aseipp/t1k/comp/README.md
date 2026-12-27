<!-- SPDX-FileCopyrightText: © 2026 Austin Seipp -->
<!-- SPDX-License-Identifier: Apache-2.0 -->

# comp

comp is T1K's self-hosted compiler, `t1kc`: a T1K program that spec, the
Lean implementation ([`../spec`](../spec)), compiles to C. It runs the
same kernel and runtime, and must agree with spec on every program. The
plan, its constraints and the bootstrapping are in
[docs/selfhost.md](../docs/selfhost.md).

It is being written, as the core of a live system
([docs/system.md](../docs/system.md)), module by module, each checked
against spec before the next:

| File | Holds |
| --- | --- |
| [`lex.t1`](lex.t1) | the lexer: tokens and their positions, and their dump |
| [`bundle.t1`](bundle.t1) | reading a bundle (below) |
| [`value.t1`](value.t1) | values (a kind, a payload, a reference), the arithmetic of every integer kind, literal constants |
| [`types.t1`](types.t1) | the type registry: structures, closing, extension paths, sub-typing, arrays, arenas, the sizes arenas charge |
| [`heap.t1`](heap.t1) | the interpreter's objects, which are host objects: instances, array views, chunks, arenas |
| [`dispatch.t1`](dispatch.t1) | registrations, the precision order, resolution |
| [`code.t1`](code.t1) | opcodes and primitives, function bodies, builders |
| [`machine.t1`](machine.t1) | a world (one interpreter's state) and the run-time primitives |
| [`interp.t1`](interp.t1) | the interpreter loop, the natives the kernel builds the syntax with, the step |
| [`boot.t1`](boot.t1) | registering the natives, in spec's order |
| [`dump.t1`](dump.t1) | the code dump |
| [`domain.t1`](domain.t1) | the analysis's abstract values, sets, stacks and states |
| [`analysis.t1`](analysis.t1) | the flow analysis: the abstract heap, the call graph, the worklist |
| [`checks.t1`](checks.t1) | on its fixed point: the call graph's order, exclusivity, freeze; analysing an entry point; the analysis dump |
| [`layout.t1`](layout.t1) | storage classes, and the layouts of structures, arrays and frames on a target |
| [`image.t1`](image.t1) | static data: the objects compiled code refers to, and where each lives in C |
| [`rcode.t1`](rcode.t1) | the VM's register code: opcodes, operands, their encoding, assembling |
| [`lower.t1`](lower.t1) | stack code to register code, over a virtual stack |
| [`opt.t1`](opt.t1) | inlining, copy propagation, immediates, coalescing, jumps |
| [`select.t1`](select.t1) | from the call graph to code: a function per node, frames, dispatch trees, bounds |
| [`emit.t1`](emit.t1) | the C file: the runtime, types, static objects, code, tables, the host interface |
| [`t1kc.t1`](t1kc.t1) | the entry point: `--dump tokens\|code\|analysis`, `--run`, `--check`, `--analyze NAME`, `-o FILE.c`, `-c`, `--prefix P` |

The code generator (`layout.t1` to `emit.t1`) is spec's `T1k.Gen`, and
writes the same C byte for byte. Each module is checked against spec
before the next:

- `:tokens`, `:code`, `:analysis` and `:check` compare t1kc with spec
  ([`compare.sh`](compare.sh)), on every source of the tests and the
  kernel, and on every test: the same tokens; the same code and objects;
  the same call graph (docs/dumps.md); the same verdict of `--check`;
  with the same warnings and errors;
- `:c`, `:c-p32` and `:c-embedded` compare the C of every test that spec
  compiles ([`compare-c.sh`](compare-c.sh)), for this machine, for
  32-bit pointers, and for i386 with a 16-bit `std::int` and no `main`;
- `:t1k` is t1kc with spec's command line ([`t1k.sh`](t1k.sh)), which
  the parent package's `comp-tests` runs the whole suite with, as the
  implementation `comp`, which can `run` and `analyze`.

The analysis is spec's step for step, its worklist in the same order, so
that it makes the same nodes and finds the same first error; spec writes
its messages so that another implementation can (the opcode as the code
dump writes it, the checks on the fixed point going over the abstract
heap in the order it was made). `--stats` prints what the analysis cost,
and `--progress` what it has done, every 20000 opcode visits, and each
source as it is read.

```
buck2 build depot-tilde//aseipp/t1k/comp:t1kc
```

builds t1kc with spec's compiler for now. spec interprets the kernel and
then t1kc's sources, in the order `BUILD` lists them, and compiles `main`
to one C file (`:stage0-c`), which the C++ toolchain compiles. t1kc's
`std::int` is 64 bits, and its heap sizes itself
([docs/gc.md](../docs/gc.md)): the world of the kernel alone takes 8 MB.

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

The `.t1` sources are interpreted in order: the kernel's (those in the
directory of `--kernel`, by default `kernel`), then the program's. The
runtime's sources (`rt/t1k.h`, `rt/gc_portable.c`, `rt/gc_c4.c`,
`rt/vm.c`, which the C embeds) are recognized by name, and `-o` needs
them: t1kc writes the C on its standard output, after what the program
printed while it was interpreted, and `-o` names the file only for the C's
banner. With `--run`, t1kc interprets the program
rather than compiling it, and what follows `@@` is the program's standard
input; t1kc's default target is a 64-bit machine, where spec's is the one
it runs on. An error ends the run as it ends spec's: reported with where
the source was read and the functions being run, then exit status 1. A
Buck rule makes bundles from files; a C host on the embedding API can give
the usual `t1kc FILE... -o FILE` later.
