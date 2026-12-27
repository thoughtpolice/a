<!-- SPDX-FileCopyrightText: © 2026 Austin Seipp -->
<!-- SPDX-License-Identifier: Apache-2.0 -->

# The fuzzer

Differential fuzzing of T1K's implementations
([docs/bootstrap.md](../docs/bootstrap.md), plan F). T1K has no undefined
behaviour, so any disagreement between implementations is a bug.

- [`gen.t1`](gen.t1), the generator, is a T1K program: it reads a seed and
  writes a program that terminates and that the analysis accepts by
  construction. Its programs have structures that extend one another,
  with field names they share, so that accessors dispatch; functions over
  typed parameters, some overloaded; and locals of every kind:
  - integers of every kind near their limits, with every operation and
    conversion;
  - arrays, views of them that alias, lists and maps;
  - `copy` of arrays and structures, and reads through `readonly`;
  - arenas;
  - constants computed while the program is read.

  It generates from a work stack rather than by recursion, so that it
  compiles too.
- [`fuzz.sh`](fuzz.sh) runs it for a range of seeds, and compares, on each
  program, spec interpreting, spec's compiled code (sanitized too, if
  asked, and then collecting at every allocation), and t1kc
  interpreting. They must print the same, end with the
  same status, and report the same error.

```
buck2 run depot-tilde//aseipp/t1k:fuzz -- FIRST COUNT
buck2 test depot-tilde//aseipp/t1k:fuzz-seeds
```

The first runs a campaign; the second runs a few fixed seeds, sanitized
too.

## Mutants

The generator writes valid programs only. `fuzz-mutate` makes the same
comparisons on mutants of T1K's own sources (the kernel and every test)
and of 64 of the generator's programs, which
[kermit](../../../../src/fozzie/kermit/README.md), the fozzie's
radamsa-style mutator, makes: it guesses at lines, numbers, bracketed
nodes and strings, splices one sample into another where they share
context, and inserts the tokens of [`t1k.dict`](t1k.dict), the kernel's
words, the primitives, the syntax and boundary literals.

```
buck2 run depot-tilde//aseipp/t1k:fuzz-mutate -- FIRST COUNT
```

A mutant need not be valid, nor end: the implementations must agree on
what it prints, on the error that stops it, and on its analysis, on
standard output and standard error apart. Each run has a minute; spec has
4 GiB of address space, compiled code a heap of 2 GiB. A mutant spec cannot
run within them, or that writes more than 10 MB, is skipped, and compiled
code that runs out of heap is not compared (spec represents values
otherwise, and may not). Spec's
compiled code runs where spec's analysis accepts the mutant, which must
then compile, and its output is compared where it must be the
interpreter's: the mutant ends with its one `start NAME` (inside a
definition, `start` runs it half-defined), compiling it prints nothing and
writes the executable (a script that exits while it is compiled stops the
compiler), and warnings, which only reading the program gives, do not
count.

## Coverage-guided fuzzing

`t1kc-fuzz` fuzzes t1kc itself with
[fozzie](../../../../src/fozzie/README.md): t1kc compiled to C, with its
runtime, under ASan and UBSan, by the harness
[`fozzie/t1kc_fuzz.c`](fozzie/t1kc_fuzz.c), which gives it each input as a
program to interpret and analyse, as `--check` does. Its seeds are the
shared tests, its dictionary `t1k.dict`.

```
buck2 run depot-tilde//aseipp/t1k:t1kc-fuzz -- --workdir DIR [--jobs N] [--duration SECONDS]
buck2 test depot-tilde//aseipp/t1k:t1kc-fuzz
```

- **Speed.** t1kc's `--fuzz` mode interprets the kernel, then yields; the
  harness forks for each input, and the child reads it as one program. So
  each run starts from the world the kernel leaves, for the price of a
  fork rather than of interpreting the kernel again (about 1 ms against
  25). The heap is the portable collector's, which a fork keeps whole.
- **Coverage of T1K code.** SanitizerCoverage sees the C code, which is
  the VM's handlers: which instructions ran, not which paths t1kc took.
  Built with `T1K_COVERAGE`, the VM bumps a counter for each conditional
  jump's outcome, each case of a type case and each call, by the offset of
  its code, in memory the child shares with the parent, which registers
  it with fozzie as SanitizerCoverage's own counters are; and it records
  the words each compare-and-branch and equality compares, which the
  parent hands fozzie as comparisons, for its dictionary (`docs/vm.md`).
- **The oracle.** A program's own errors end it with a message, as they
  should. A failure of t1kc's code (an index out of bounds, an
  uninitialized field, an overflow, a type case without a branch, a
  compiler bug the VM reaches) is a finding, the harness's result 16 plus
  the error's code; so are a crash and a sanitizer's report. A program out
  of steps or of heap is not.

Fozzie's findings are inputs on which t1kc fails: once reduced (`fozzie
minimize`), they become tests in `tests/fuzz/`, as the differential
fuzzer's do.

**What the fuzzer finds becomes a regression test at once.** For each seed
that disagrees, fuzz.sh writes `regression.t1` beside the program it
keeps: a test of the shared suite that checks what spec printed, its
status and its message. Then:

1. decide which implementation is right;
2. reduce the program;
3. correct the expectations if spec was wrong;
4. add the test to `tests/fuzz/` in the commit that fixes the bug.
