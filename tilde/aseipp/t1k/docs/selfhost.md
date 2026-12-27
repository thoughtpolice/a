<!-- SPDX-FileCopyrightText: © 2026 Austin Seipp -->
<!-- SPDX-License-Identifier: Apache-2.0 -->

# The self-hosted compiler

T1 was meant to be compiled, in the end, by a compiler written in T1. This
is the plan for T1K's. The Lean implementation is not replaced by it: both
are maintained, run the same `kern.t1`, and must agree on every program
(design.md, section 1).

## What has to be written

A T1K compiler *interprets* its input before compiling it, so the
self-hosted compiler contains a T1K interpreter as well as the analysis and
the code generators. Concretely, it is a T1K program, `t1kc`, in
[`comp1/`](../comp1), whose entry point (`t1kc.t1`) reads source files and
writes C, structured module for module like the Lean implementation
(comp0):

| Lean module | T1K source | Notes |
| --- | --- | --- |
| `T1k.Name`, `T1k.Lexer`, `T1k.Literal` | `comp1/lex.t1` | pure byte processing; the most direct port |
| `T1k.Value`, `T1k.Arith` | `comp1/value.t1` | values as a tagged structure; arithmetic through the kernel's natives |
| `T1k.Types`, `T1k.Heap`, `T1k.Dispatch` | `comp1/types.t1`, `comp1/heap.t1`, `comp1/dispatch.t1` | registries as growable lists and hash maps |
| `T1k.Code`, `T1k.Machine`, `T1k.Kernel`, `T1k.Interp` | `comp1/machine.t1` | the transition system: `step` as a `case` on opcodes and primitives |
| `T1k.Analysis.*` | `comp1/analysis.t1` | worklist over the call tree |
| `T1k.Gen.*` | `comp1/gen.t1` | layouts, static data, threaded code, C |
| `Main` | `comp1/t1kc.t1` | the entry point |

Those files exist, each saying what it will hold, and `comp1/BUILD`
already builds stage 0 (below) from them.

The Lean side was written with this port in mind, which is why it has no
closures, no higher-order effects and no recursion that is not over a
bounded structure: the machine's continuations are first-order `Prim`
constructors, frames are plain records, the heap is an array, and the
worklist is explicit. Each of those translates to T1K data and loops.

## Constraints from compiled T1K

The self-hosted compiler is itself compiled T1K, so it must satisfy the
analysis:

- **No recursion.** Every recursive Lean function becomes a loop with an
  explicit stack: closing types (embedding depth), sub-typing (DFS with a
  visited set), instance creation (embedded instances), the interpreter
  (already iterative). The Lean code bounds each of these with fuel or
  structural recursion today; the T1K versions use work lists sized by the
  same bounds.
- **Dynamic allocation.** A compiler allocates without a static bound, so
  it targets a hosted configuration with the garbage-collected heap
  (design.md, section 4.1), not the embedded one. Phases that allocate a
  lot of short-lived data (lexing a file, analysing one entry point) use
  arenas owned by the function running the phase, which reclaims them for
  free when it returns.
- **Values of several kinds in one slot.** The interpreter's stack holds
  booleans, integers and references together, which the analysis forbids
  for basic types (they would merge). The machine's values are therefore a
  structure (`value` with a kind tag and a payload), exactly as in the Lean
  `Value` inductive.

## What the kernel needs first

The compiler needs library support that does not exist yet:

1. growable lists `(T list)` and byte buffers (string builders);
2. hash maps keyed by strings, and sorted maps (the registries; T1's own
   status page names "growable lists, and sorted maps" as the minimum);
3. natives for files and processes: read a file, write a file, the command
   line arguments, exit status;
4. the compile-time natives that let a program read files while it is
   interpreted, so that `t1kc` can embed `kern.t1` as a static string when
   it is compiled: compile-time execution makes self-containment free.

Items 1 and 2 are kernel code, written in T1K and shared by both
implementations. Items 3 and 4 are natives, added to the kernel ABI.

## Bootstrapping

1. **Stage 0**: comp0's `t1k` interprets t1kc's sources and compiles them
   to C (`comp1:stage0-c`), giving the `t1kc` binary (`comp1:t1kc`).
2. **Stage 1**: `t1kc` compiles its own sources again.
3. The C of stage 0 and stage 1 must be identical (both implementations
   generate the same code for the same program). A difference is a bug in
   one of them, found by the same diff.

Stage 0 runs the analysis of the whole compiler in the Lean interpreter,
which is slow; it happens once per change of the compiler, and the result is
cached by Buck like any other build step.

## Keeping the two in step

- **One kernel.** `kern.t1` is shared; the natives it uses are the kernel
  ABI, which both implement, and which grows only through
  `docs/kernel-abi.md`.
- **One test suite.** Every test in `tests/`, and every example and
  benchmark, runs on both with the same expected output: a Buck test per
  implementation (BUILD's `IMPLEMENTATIONS`, `comp0-tests` and then
  `comp1-tests`), plus a differential test that runs both on every
  example and compares.
- **Golden output for the compiler.** For the compiler proper, both must
  emit identical C for the tests' programs and for t1kc itself.
- **Change order.** A language change lands in the Lean implementation
  first (it is the specification, and its semantics proofs constrain the
  change), then in `t1kc`, in the same series of commits.

## Moving the compiler into T1K

The compiler, the analysis and the code generators (`T1k.Analysis.*`,
`T1k.Gen.*`), is not verified, and may leave Lean altogether once comp1
can do its job, as T1 intended: a T1 program compiled by a compiler
written in T1. What stays in Lean is what the proofs are about: the
machine, which is the operational semantics, the denotation and its
adequacy, and the specification of the analysis that its soundness theorem
will be stated against (design.md, section 5).

- **The code generators** can move first: they are unverified, and are
  data transformations (layouts, instruction selection, C text) that
  translate to T1K directly. Both implementations would then share one
  generator, and the requirement that they emit identical C would hold by
  construction rather than by testing.
- **The analysis** is what the soundness theorem is about. If it moves,
  the Lean version stays as its specification, and comp1's must agree with
  it, which the tests check as they do for the interpreter.
- **Stage 0 needs a compiler.** If comp0 had none, it would have to
  interpret t1kc compiling itself, inside the Lean machine; the analysis
  of `tests/bench/search.t1` takes six seconds compiled from Lean, and
  interpreting the same work would be orders of magnitude slower. So comp0
  keeps its compiler until a compiled t1kc exists, and drops it after, the
  stage-0 C then checked in or built from a previous t1kc.
- **Reflection.** A compiler written in T1K and run at compile time (T1's
  original model) would need natives that expose the interpreted program to
  it: functions and their opcodes, the type registry, the static objects.
  A separate t1kc, which interprets its input itself, needs none of that,
  which is why comp1 is planned as a whole interpreter and compiler.

## Order of work

1. Kernel libraries: lists, byte buffers, maps (needed by both, testable
   now in the interpreter).
2. The Lean analysis and VM back end, so that a T1K program can be
   compiled at all.
3. File and process natives in both implementations.
4. `t1kc` module by module, in the table's order, each tested by running
   it under the Lean interpreter against the shared tests of its area in
   `tests/`, which hold what the Lean unit tests checked wherever a program
   can observe it.
5. Stage 0 and the fixed point.
