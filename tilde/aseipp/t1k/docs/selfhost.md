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
the code generators. Concretely, it is a T1K program `t1kc.t1` whose entry
point reads source files and writes C, structured module for module like
the Lean implementation:

| Lean module | T1K source | Notes |
| --- | --- | --- |
| `T1k.Name`, `T1k.Lexer`, `T1k.Literal` | `t1kc/lex.t1` | pure byte processing; the most direct port |
| `T1k.Value`, `T1k.Arith` | `t1kc/value.t1` | values as a tagged structure; arithmetic through the kernel's natives |
| `T1k.Types`, `T1k.Heap`, `T1k.Dispatch` | `t1kc/types.t1`, `t1kc/heap.t1`, `t1kc/dispatch.t1` | registries as growable lists and hash maps |
| `T1k.Code`, `T1k.Machine`, `T1k.Interp` | `t1kc/machine.t1` | the transition system: `step` as a `case` on opcodes and primitives |
| `T1k.Analysis.*` | `t1kc/analysis.t1` | worklist over the call tree |
| `T1k.Gen.*` | `t1kc/gen.t1` | layouts, static data, threaded code, C |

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

1. **Stage 0**: the Lean `t1k` interprets `t1kc.t1` and compiles it to C,
   giving the `t1kc` binary.
2. **Stage 1**: `t1kc` compiles `t1kc.t1` again.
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
- **One conformance suite.** Every program in `conformance/` runs on both,
  with the same expected output. A Buck test per implementation, plus a
  differential test that runs both on every example and compares.
- **Golden output for the compiler.** For the compiler proper, both must
  emit identical C for the conformance programs and for `t1kc.t1` itself.
- **Change order.** A language change lands in the Lean implementation
  first (it is the specification, and its semantics proofs constrain the
  change), then in `t1kc`, in the same series of commits.

## Order of work

1. Kernel libraries: lists, byte buffers, maps (needed by both, testable
   now in the interpreter).
2. The Lean analysis and VM back end, so that a T1K program can be
   compiled at all.
3. File and process natives in both implementations.
4. `t1kc` module by module, in the table's order, each tested by running
   it under the Lean interpreter against the same test vectors as the Lean
   module (exported from the Lean unit tests as data).
5. Stage 0 and the fixed point.
