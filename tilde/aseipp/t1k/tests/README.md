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
buck2 test depot-tilde//aseipp/t1k:comp0-tests
```

## Substitutions

| Name | Meaning |
| --- | --- |
| `%t1k` | the implementation, with the kernel and runtime; it takes comp0's `t1k` arguments |
| `%{exe}` | `%t1k` compiling to the executable `%t` with the C++ toolchain's C compiler, its warnings errors: `%{exe} --compile main %s && %t` |
| `%{exe-san}` | the same with AddressSanitizer and UndefinedBehaviorSanitizer |
| `%{cc}` | that C compiler, with the same warnings, for a C host |
| `%s` `%S` `%t` `%T` | lit's: the test, its directory, a temporary file, a temporary directory |

Each implementation is also a feature (`comp0`), for `REQUIRES:`,
`UNSUPPORTED:` and `XFAIL:`.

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
  `--check-prefixes=CHECK,ANALYZE`, after the `CHECK` lines.
- **Input** comes from `NAME.in` beside the test: `%t1k %s < %S/NAME.in`.
- **Long output** (`basics/`, `bench/`) stays in `NAME.out`,
  compared exactly: `%t1k %s < %S/NAME.in | diff %S/NAME.out -`.

The interpreter is the specification, and compiled code must agree with
it: compile every program that can be (`%{exe}`), and those that allocate
with the sanitizers too (`%{exe-san}`).

## Layout

| Directory | Contents |
| --- | --- |
| `basics/` | the examples: commented programs, the place to start |
| `bench/` | programs that measure the implementation |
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

[lit]: https://llvm.org/docs/CommandGuide/lit.html
[FileCheck]: https://llvm.org/docs/CommandGuide/FileCheck.html
