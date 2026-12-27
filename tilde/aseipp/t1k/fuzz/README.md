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

**What the fuzzer finds becomes a regression test at once.** For each seed
that disagrees, fuzz.sh writes `regression.t1` beside the program it
keeps: a test of the shared suite that checks what spec printed, its
status and its message. Then:

1. decide which implementation is right;
2. reduce the program;
3. correct the expectations if spec was wrong;
4. add the test to `tests/fuzz/` in the commit that fixes the bug.
