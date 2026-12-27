<!-- SPDX-FileCopyrightText: © 2026 Austin Seipp -->
<!-- SPDX-License-Identifier: Apache-2.0 -->

# The self-hosted compiler

comp has since grown a direction of its own, as the start of a live,
image-based system built on a compiled core ([system.md](system.md)); the
plan below stands for what the core and the compiler must do.

T1 was meant to be compiled, in the end, by a compiler written in T1. This
is the plan for T1K's. The Lean implementation is not replaced by it: both
are maintained, run the same kernel, and must agree on every program
(design.md, section 1).

## What has to be written

A T1K compiler *interprets* its input before compiling it, so the
self-hosted compiler contains a T1K interpreter as well as the analysis and
the code generators. Concretely, it is a T1K program, `t1kc`, in
[`comp/`](../comp), whose entry point (`t1kc.t1`) reads source files and
writes C, structured module for module like the Lean implementation
(spec), though not translated line for line: where spec is written to be
easy to prove, t1kc is written to be fast, compiled and interpreted alike,
and only what programs observe must agree:

| Lean module | T1K source | Notes |
| --- | --- | --- |
| `T1k.Name`, `T1k.Lexer` | `comp/lex.t1` | pure byte processing; the most direct port |
| `T1k.Value`, `T1k.Arith`, `T1k.Literal` | `comp/value.t1` | a value is a kind, a payload and a reference, never boxed; arithmetic through the kernel's natives on i64 and u64 |
| `T1k.Types`, `T1k.Heap`, `T1k.Dispatch` | `comp/types.t1`, `comp/heap.t1`, `comp/dispatch.t1` | registries as growable lists and hash maps; objects as host objects |
| `T1k.Code`, `T1k.Machine`, `T1k.Interp`, `T1k.Kernel` | `comp/code.t1`, `comp/machine.t1`, `comp/interp.t1`, `comp/boot.t1` | the transition system: `step` as a case on opcodes and primitives |
| `T1k.Dump` | `comp/dump.t1` | the canonical dumps |
| `T1k.Analysis.*` | `comp/domain.t1`, `comp/analysis.t1`, `comp/checks.t1` | worklist over the call graph, spec's step for step |
| `T1k.Gen.*` | `comp/layout.t1`, `comp/image.t1`, `comp/rcode.t1`, `comp/lower.t1`, `comp/opt.t1`, `comp/select.t1`, `comp/emit.t1` | layouts, static data, register code, its lowering and optimization, selection, C |
| `Main` | `comp/t1kc.t1` | the entry point |

Those files exist, and `comp/BUILD` already builds stage 0 (below) from
them.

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
  for basic types (they would merge). The machine keeps a value as a kind
  byte, a 64-bit payload and a reference, in parallel arrays, rather than
  as one allocated structure per value as the Lean `Value` would suggest.

## What the kernel needs first

The compiler needs library support that does not exist yet:

1. growable lists `(T list)` and byte buffers (string builders);
2. hash maps keyed by strings, and sorted maps (the registries; T1's own
   status page names "growable lists, and sorted maps" as the minimum);
3. a way to read its sources and write C that behaves the same whether
   t1kc runs interpreted or compiled.

Items 1 and 2 are kernel code, written in T1K and shared by both
implementations, and done. Item 3 is the ports: t1kc reads a bundle of
files on standard input and writes C on standard output, with two natives
added for standard error and the exit status ([bootstrap.md](bootstrap.md),
plan D), and no file or process natives, so that any interpreter can run
it.

## Bootstrapping

1. **Stage 0**: an interpreter (spec's, or any other) runs t1kc on
   t1kc's own sources, giving C (`comp:stage0-c`).
2. That C compiled is the `t1kc` binary (`comp:t1kc`), which compiles its
   own sources again (stage 1).
3. The C of stage 0 and stage 1 must be identical: one program, run
   interpreted and compiled on the same input. A difference is a bug in
   the interpreter, the compiler or the runtime.

No snapshot is involved, neither checked-in C nor a previous binary; what
stands in the way of that is [bootstrap.md](bootstrap.md). Until t1kc
works, `comp:stage0-c` compiles the sources with spec's compiler instead.

## Keeping the two in step

- **One kernel.** `kernel/` is shared; the natives it uses are the kernel
  ABI, which both implement, and which grows only through
  `docs/kernel-abi.md`.
- **One test suite.** Every test in `tests/`, and every example and
  benchmark, runs on both with the same expected output: a Buck test per
  implementation (BUILD's `IMPLEMENTATIONS`, `spec-tests` and then
  `comp-tests`), plus a differential test that runs both on every
  example and compares.
- **Golden output for the compiler.** For the compiler proper, both must
  emit identical C for the tests' programs and for t1kc itself.
- **Change order.** A language change lands in the Lean implementation
  first (it is the specification, and its semantics proofs constrain the
  change), then in `t1kc`, in the same series of commits.

## Moving the compiler into T1K

The compiler, the analysis and the code generators (`T1k.Analysis.*`,
`T1k.Gen.*`), is not verified, and may leave Lean altogether once comp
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
  the Lean version stays as its specification, and comp's must agree with
  it, which the tests check as they do for the interpreter.
- **Stage 0 needs only an interpreter.** Interpreting t1kc compiling
  itself is far slower than running spec's compiler, so the interpreter
  and the analysis must first be fast enough
  ([bootstrap.md](bootstrap.md)); then spec drops its compiler, and no
  stage-0 C is ever checked in.
- **Reflection.** A compiler written in T1K and run at compile time (T1's
  original model) would need natives that expose the interpreted program to
  it: functions and their opcodes, the type registry, the static objects.
  A separate t1kc, which interprets its input itself, needs none of that,
  which is why comp is planned as a whole interpreter and compiler.

## Order of work

1. Kernel libraries: lists, byte buffers, maps (needed by both, testable
   now in the interpreter). Done.
2. The Lean analysis and VM back end, so that a T1K program can be
   compiled at all. Done.
3. The roadblocks of [bootstrap.md](bootstrap.md): interpreter speed and
   memory, an analysis that scales, the ports-only interface, the tests.
4. `t1kc` module by module, in the table's order, each tested by running
   it under the Lean interpreter against the shared tests of its area in
   `tests/`, which hold what the Lean unit tests checked wherever a program
   can observe it.
5. Stage 0 and the fixed point; then spec without its compiler.
