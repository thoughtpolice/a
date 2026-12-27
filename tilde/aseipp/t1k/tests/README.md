<!-- SPDX-FileCopyrightText: © 2026 Austin Seipp -->
<!-- SPDX-License-Identifier: Apache-2.0 -->

# Tests

The tests every implementation of T1K must pass. Each is a T1K program
that is also a [lit] test: `RUN:` lines in its comments say how it runs,
and [FileCheck] directives what it must print, both read by the
repository's [filecheck](../../../../buck/tools/filecheck); the examples
and benchmarks are among them. BUILD runs them all with each
implementation it lists:

```
buck2 test depot-tilde//aseipp/t1k:spec-tests
```

## Implementations

Not every implementation does everything spec does. What one can do is a
set of capabilities, each a lit feature, and each a part of spec's command
line that the implementation must accept:

| Capability | Command line |
| --- | --- |
| `run` | `t1k [--int-bits N] [--target T] [--no-heap] FILE...`: interprets the files |
| `analyze` | also `--analyze NAME` (interpret, then analyse from NAME and report) and `--check` (interpret as compiling would, analyse the entry points, report) |
| `compile` | also `-o FILE`, `--compile NAME`, `-c`, `--header FILE`, `--prefix P`, `--cc CC` |
| `dump` | also `--dump tokens`, `--dump code` and `--dump analysis`, the canonical forms of [docs/dumps.md](../docs/dumps.md) |

Every implementation can run; an interpreter written to bootstrap T1K
(docs/bootstrap.md) can do nothing else, and must still pass every test
that does not say otherwise. A test that needs more says so with
`REQUIRES: analyze` or `REQUIRES: compile` (a compiler analyses too), and
holds nothing an interpreter alone could check: a program the analysis
rejects is in `memory/` with the abort the interpreter reports, and again
in `analysis/` with the analysis's message (`%t1k --check
%S/../memory/NAME.t1`). A test that compiles a program and runs it
(`%{exe}`) needs nothing: where the implementation cannot compile,
`%{exe}` writes an executable that interprets the program instead
([interp-exe.sh](interp-exe.sh)), and the test checks the interpreter
twice. `spec-run` is spec tested as such an interpreter would be, which
keeps the suite usable by one.

## The fuzzer's findings

Whatever the fuzzer ([../fuzz](../fuzz/README.md)) finds becomes a test
here at once, in `fuzz/`, reduced, in the commit that fixes it.

## Coverage

`buck2 test depot-tilde//aseipp/t1k:coverage` runs every test with spec
counting the calls of each function the kernel registers (natives,
primitives for each type, kernel words), and fails if one that no test
calls is missing from [coverage-gaps.txt](coverage-gaps.txt), or one listed
there is now called: the list of gaps only shrinks. `buck2 run` instead of
`buck2 test` prints the whole report ([coverage.sh](coverage.sh)), with the
aborts and the analysis's rejections the tests saw. A test that closes a
gap removes its line.

## Substitutions

| Name | Meaning |
| --- | --- |
| `%t1k` | the implementation, with the kernel and runtime; it takes spec's `t1k` arguments, as its capabilities allow |
| `%{exe}` | `%t1k` compiling to the executable `%t` with the C++ toolchain's C compiler, its warnings errors: `%{exe} --compile main %s && %t` |
| `%{exe-san}` | the same with AddressSanitizer and UndefinedBehaviorSanitizer; run with `env T1K_GC_STRESS=1 %t`, the program collects at every allocation and checks its heap ([docs/gc.md](../docs/gc.md)), and again with `T1K_GC_MODE=portable`, with the portable collector |
| `%{exe-tsan}` | the same with ThreadSanitizer, for races between the program and the collector's thread |
| `%{cc}` | that C compiler, with the same warnings, for a C host |
| `%s` `%S` `%t` `%T` | lit's: the test, its directory, a temporary file, a temporary directory |

Each implementation is also a feature (`spec`, `spec-run`, `comp`), as
is each of its capabilities, for `REQUIRES:`, `UNSUPPORTED:` and
`XFAIL:`.

## Writing a test

A test runs interpreted, and compiled too when its program can be:

```
# RUN: %t1k %s | FileCheck %s --match-full-lines
# RUN: %{exe} --compile main %s && %t | FileCheck %s --match-full-lines

: main ()
    0x1F println        # CHECK: 31
    -7 2 / println      # CHECK-NEXT: -3
    ;
main
```

- **Output** is checked line for line: `--match-full-lines`, `CHECK:` for
  the first line and `CHECK-NEXT:` for each after it, `CHECK-EMPTY:` for
  an empty one, written next to the code that prints it where that reads
  well. FileCheck ignores differences in spacing; where spacing is what is
  tested, add `--strict-whitespace` and leave out the space after the
  colon (`# CHECK:[   ab]`), which FileCheck then takes as part of the
  line.
- **Errors**: `not %t1k %s 2>&1 >/dev/null | FileCheck %s`, and a `CHECK:`
  with the message. t1k reports `error: FILE:LINE:COL: message`, so a
  position is checked with `[[#@LINE]]`, the line of the directive:
  `nope  # CHECK: :[[#@LINE]]:1: no such function`. An error ends the run,
  so each error is a test of its own. A program whose compiled form must
  fail too ends with `start main`, which runs `main` when the file is
  interpreted and makes it the entry point when it is compiled:
  `%{exe} %s && not %t 2>&1 >/dev/null | FileCheck %s`.
- **Warnings**: `%t1k %s 2>&1 >/dev/null | FileCheck %s --check-prefix=WARN`.
- **The analysis report** that `--analyze main` prints after the output is
  not printed by compiled code: check it with another prefix,
  `--check-prefixes=CHECK,ANALYZE`, after the `CHECK` lines, and add
  `REQUIRES: analyze`.
- **A program the analysis rejects**: `not %t1k --check %s 2>&1 >/dev/null
  | FileCheck %s`, and `REQUIRES: analyze`. `--check` interprets the file
  as compiling it would (`start main` does not run `main`), then analyses
  the entry points.
- **Input** comes from `NAME.in` beside the test: `%t1k %s < %S/NAME.in`.
- **Long output** (`basics/`, `bench/`) stays in `NAME.out`,
  compared exactly: `%t1k %s < %S/NAME.in | diff %S/NAME.out -`.

The interpreter is the specification, and compiled code must agree with
it: compile every program that can be (`%{exe}`), and those that allocate
with the sanitizers too (`%{exe-san}`), collecting at every allocation
with each collector;
those that stress the collector, with ThreadSanitizer as well
(`%{exe-tsan}`).

## Layout

| Directory | Contents |
| --- | --- |
| `basics/` | the examples: commented programs, the place to start |
| `bench/` | programs that measure the implementation: the interpreter (`interp-*.t1`, `search.t1`) and the analysis (`callgraph.t1` writes call graphs of a given shape, `nodes.t1` pins the size of their call trees); `buck2 run depot-tilde//aseipp/t1k:bench` times them all ([run.sh](bench/run.sh)) |
| `lex/` | tokens, constants, names |
| `arith/` | integer kinds and arithmetic |
| `types/` | structures, embedding, extension, sub-typing, array types |
| `dispatch/` | multiple dispatch |
| `heap/` | instances, arrays and views |
| `memory/` | the memory model: read-only references, `copy`, arenas, `freeze` |
| `interp/` | the interpreter: definitions, control structures, locals, immediate functions, namespaces, the stack |
| `kernel/` | the kernel's library: strings, lists, maps, formatting |
| `analysis/` | the flow analysis (`--analyze`) |
| `vm/` | programs written for the VM, which use each of its features |
| `c/` | the C file that `t1k -o` writes: layouts, bytecode, data |
| `dump/` | the dumps (`--dump`) |

[lit]: https://llvm.org/docs/CommandGuide/lit.html
[FileCheck]: https://llvm.org/docs/CommandGuide/FileCheck.html
