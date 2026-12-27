<!-- SPDX-FileCopyrightText: © 2026 Austin Seipp -->
<!-- SPDX-License-Identifier: Apache-2.0 -->

# Bootstrapping by interpretation

This is the plan for removing what stands between T1K today and a compiler
written in T1K that is bootstrapped only by interpreting it. It does not
cover the port itself; it covers what has to change first. Written on
2026-10-30. It replaces the part of [selfhost.md](selfhost.md) that kept
spec's compiler for stage 0.

## Where this ends

- **spec** (Lean) is the specification and nothing else: the lexer, the
  machine and its natives (the interpreter), the flow analysis, the
  semantics and the proofs. Its compiler back end (`T1k.Gen`) is gone,
  except the layout computation, which is semantics: arenas run out where
  the target's would.
- **t1kc** (T1K, in [comp](../comp)) is the compiler: an interpreter, the
  analysis and the code generator. It is close to spec in structure but is
  not a line-for-line translation: it is written to be fast, both compiled
  and interpreted, since stage 0 runs it under an interpreter.
- **The bootstrap** needs no snapshot, neither checked-in C nor a previous
  binary:
  1. **Stage 0:** an interpreter runs t1kc on t1kc's own sources, which
     gives C.
  2. A C compiler builds that C into the stage-1 binary.
  3. **Stage 1:** the stage-1 binary compiles t1kc's sources again.
  4. **The check:** stages 0 and 1 must write identical C. They are one
     program, run once interpreted and once compiled, on the same input,
     so any difference is a bug in the interpreter, the compiler, or the
     runtime.
- **Diverse interpreters.** Stage 0 needs only an interpreter. Writing one
  does not require the analysis or the code generator, because t1kc brings
  its own. A T1K interpreter in C, Python or JavaScript can therefore run
  stage 0, and each must produce byte-for-byte the same C as spec. This is
  Wheeler's *diverse double-compiling*: a bug, or a planted back door,
  would have to appear identically in implementations that share no code,
  and in different languages.

## Where things stand

Measured on this machine with spec built in Buck's default (optimized)
mode:

| Workload | Time | Peak memory |
| --- | --- | --- |
| kernel plus `hello` | 0.03 s | 21 MB |
| counted loop, 1M iterations, `int` arithmetic | 6.7 s (150k iterations/s) | 21 MB |
| 25k / 50k / 100k / 200k `new` with a field write | 1.3 / 4.9 / 16.6 / 61.8 s | 25 to 46 MB |
| 100k list `push` then 100k `@` | 13.8 s | 33 MB |
| `tests/bench/search.t1`, interpreted | 4.6 s | 27 MB |
| analysis and compilation of `search.t1` (1146 lines, 142 functions) | 3.4 s, 8217 call nodes | 66 MB |
| 1 map insert plus 1 lookup / 4 plus 3 / 16 calls of a helper doing 4 | 28 / 99 / 479 call nodes | |

The time for `new` grows with the square of the count. Sampling the
interpreter with gdb shows why: `lean_copy_expand_array` under
`Heap.alloc`, `lean_ensure_exclusive_array` under `setFields`, and
`lean_dec_ref_cold` freeing the old heap in `runFor`. Every step that
touches the heap copies the whole heap.

## Progress

Phase 1 is done (2026-10-30), and plan B with it:

- **A1:** the machine and the analysis are updated in place.
- **A4:** benchmarks in `tests/bench`, timed by `buck2 run :bench`.
- **C1:** `--check`, `--stats` and `--analysis-limit`; `callgraph.t1`
  writes call graphs, and `nodes.t1` pins node counts.
- **E1:** the tests are split by capability, and `spec-run` tests spec as
  a run-only implementation.
- **B:** the driver collects garbage.

| Workload | Before | After |
| --- | --- | --- |
| 200k `new` with a field write | 61.8 s | 2.0 s |
| 1M `new`, peak memory | (quadratic) | 10 s, 36 MB |
| 100k list `push` then `@` | 13.8 s | 4.3 s |
| `search.t1`, interpreted | 4.6 s | 2.3 s |
| `search.t1`, analysed and compiled | 3.4 s | 0.8 s, identical C |
| a function of 20k opcodes, defined | 0.78 s | 0.07 s |
| counted loop, 1M iterations | 6.7 s | 5.8 s |

Phase 2 is done too (2026-10-30), with all three decisions taken:

- **A2:** dispatch is cached (`M.resolve`, valid while `Machine.stamp`
  holds); `intFits` compiles to constant bounds (a `csimp` lemma); the
  stack and frame helpers are inlined; and the monads are `EStateM`.
- **A3:** arrays of `std::u8` are stored as bytes (`Obj.bytes`). `append`
  copies a string into a buffer at once rather than byte by byte, a kernel
  change that also helps compiled code.
- **D1, D2:** the ports-only interface is described in `comp/README.md`;
  `write-error-byte` and `exit` are natives, in the interpreter, the
  analysis and the VM.
- **E2:** `:coverage` runs the suite counting calls, against the gaps in
  `tests/coverage-gaps.txt`. 303 of the kernel's 731 functions were called
  by no test, mostly the primitives of each integer type and the accessors
  of each array type. That is phase 3's E3.
- **C2** (less state per node) moves into C3, which redoes nodes anyway.

| Benchmark (debug build) | Phase 1 | Phase 2 |
| --- | --- | --- |
| interp-loop | 1.06 s | 0.71 s |
| interp-alloc | 0.72 s | 0.52 s |
| interp-collections | 1.21 s | 0.71 s |
| interp-text | 1.38 s | 0.48 s |
| search, interpreted | 2.32 s | 1.43 s |
| a 1 MB buffer, 10 bytes at a time | 19.3 s | 2.4 s |

Two notes on building:

- **Release builds** (`-m release`) are 25 to 35% faster still: Buck's
  default mode compiles Lean's C at `-Og`.
- **`lean.h`'s assertions** are on in either mode, because the
  repository's Lean toolchain does not pass `-DNDEBUG` as Lake does in
  release. That is worth changing in `buck/toolchains/lean`, for every
  Lean project in the repository.

Stage 0 should run a release build.

Phase 3 is done (2026-10-30):

- **E4:** `--dump tokens`, `--dump code` and `--dump analysis` print the
  canonical forms of `docs/dumps.md`, which comp will print too.
- **C3 and C2:** the analysis makes a node per function and context, not
  per call path, and the per-path analysis is gone. Accept/reject is
  unchanged on every test, and a node holds only its own part of the
  stack. It found a bug the per-path analysis shared: the entry point's
  local instances were never recorded, so compiled code could stop where
  interpreted code ran.
- **E3:** the kernel functions no test calls went from 303 of 731 to 23,
  all internal. The modular arithmetic and hashing are checked against
  models written apart from the implementations, with cases worked out by
  hand. Every abort and refusal a program can reach has a test, as do
  arenas on each target and an 8-bit `int`.

| Analysis | Before | After |
| --- | --- | --- |
| `search.t1` | 8745 nodes, 351 ms | 455 nodes, 42 ms |
| call graph of depth 7, fan-out 3 | 8385 nodes | 28, a node per function |
| call graph of depth 10, fan-out 5 | about 2 million paths | 55 nodes |

Next is phase 4, the port, which no roadblock now stands in front of.

## Phase 4: the port, and the fuzzer

On the user's direction, comp is the start of a live, image-based system
([system.md](system.md)): a small compiled core, the interpreter, with
the compiler and tools interpreted on it and changeable. The port goes in
this order, each step checked against spec before the next:

1. **The core, as a library over worlds.** In comp/:
   - lexer and literals, against `--dump tokens` on every test file;
   - values, types, heap, dispatch, the builder and the machine, against
     `--dump code`, and against the `run` suite once the core runs whole
     programs.

   Its host is `t1kc`, reading a bundle, compiled by spec's back end for
   now. It joins BUILD's implementations as one that can run and dump.

   Done on 2026-10-30 (comp's README has the modules):
   - `comp:tokens` and `comp:code` compare t1kc's dumps with spec's on
     every test (277): the same tokens, the same code and objects, the
     same warnings and errors;
   - t1kc is BUILD's implementation `comp`, with the feature `run`, and
     passes the whole suite (`comp-tests`, 531 runs); what it skips needs
     the analysis or the compiler;
   - the analysis accepts it (377 functions, 1710 call nodes), and the
     compiled t1kc runs the benchmarks about 7 times slower than spec, in
     35 MB at most.
2. **The fuzzer (plan F)**, alongside: a generator written in T1K, and a
   harness comparing:
   - spec interpreting;
   - spec's compiled code;
   - the core interpreting.

   Started on 2026-10-30 ([fuzz/](../fuzz/README.md)): the generator,
   compilable itself, covers points 1 and 5 of plan F but for embedding
   without extension; `:fuzz` runs campaigns and `:fuzz-seeds` fixed
   seeds, sanitized too. 1100 seeds found no disagreement. On the user's
   direction, whatever it finds becomes a regression test in `tests/` at
   once. Mutation (point 2) and the reducer (point 4) are to come.
3. **The compiler, over worlds:** the analysis against `--dump analysis`,
   then the code generator.

   The analysis is done (2026-10-30): `comp:analysis` and `comp:check`
   find spec's call graph and verdict on every test, `comp` can `analyze`
   in the lit suite, and the fuzzer compares the analyses too (500 seeds,
   no disagreement). For that, spec now writes analysis errors in terms
   another implementation can repeat. t1kc also interprets itself: the
   compiled t1kc interpreting t1kc running a program gives the program's
   output (129 s for the kernel and a small program through both, 38 MB).
   t1kc's analysis of t1kc finds spec's call graph, node for node (2736
   call nodes, 10947 made, 878333 opcode visits), in 406 s and 347 MB,
   where spec takes 13.5 s: 30 times slower, 15 on small programs, after
   removing the two quadratic costs a profile of the compiled t1kc found
   (scanning a cell's readers on every read, and joining sets one value at
   a time).
4. **Stage 0 and the fixed point.** An interpreter runs the compiler,
   which compiles the core, and the result does the same: the minimum the
   bootstrap needs. Then spec drops its compiler.

   Measured on 2026-11-02, before t1kc has a code generator. Analysing
   t1kc is most of stage 0's work; every run below finds the same call
   graph (2750 call nodes, 10918 made, 881871 opcode visits):

   | Run | Time | Peak memory |
   | --- | --- | --- |
   | spec analysing t1kc | 13.6 s | 191 MB |
   | spec compiling t1kc to C | 15.9 s | 208 MB |
   | compiled t1kc analysing t1kc (406 s before the register VM and the new collectors) | 9.7 s | 336 MB |
   | compiled t1kc interpreting t1kc running `hello` (was 129 s) | 5.5 s | 26 MB |
   | spec interpreting t1kc running `hello` | 5.3 s | 41 MB |
   | compiled t1kc interpreting t1kc analysing t1kc | 2538 s | 1.6 GB |
   | spec interpreting t1kc analysing t1kc | 2588 s | 1.3 GB |

   - **Against the budget,** stage 0 needs 43 minutes for the analysis
     alone, where it has 15 in all; memory fits.
   - **Generator:** in spec, it takes about a fifth as long as the analysis.
     If t1kc's costs the same share, stage 0 needs about 50 minutes.
   - **A cheaper measure:** either interpreter runs t1kc about 260 times
     slower than t1kc runs compiled. Stage 0 fits the budget once the
     compiled t1kc compiles itself in about 3 seconds, which is quicker
     to measure.
   - **Where the time went:** in the compiled t1kc analysing itself,
     operations on sets of abstract values took more than half of the
     9.4 billion VM instructions. Most of those came from one place:
     `resolve-targets` narrowed each slot's set to a call target's types
     by inserting the values one at a time, and each insert compared
     against the set and copied it.

   Two rounds on t1kc's analysis followed the same day. They took out
   that insertion and three walks that went further than spec's, and
   they skip work on calls with one target:

   | Run | Before | After the rounds | With `=` on joins |
   | --- | --- | --- | --- |
   | compiled t1kc analysing t1kc | 9.7 s, 9.4 billion VM instructions | 5.5 s, 5.2 billion | 5.0 s, 4.5 billion |
   | spec interpreting t1kc analysing t1kc | 2588 s | 1350 s, 1.1 GB | 1200 s, 1.1 GB |

   The last column ends a join at once when both sets hold the same
   abstract values. Values are never changed, so they are shared, and
   `=` on arrays compares the elements, which on structures compares
   references. On `search.t1` that ends 77% of joins, and takes 7% of
   the interpreted steps. A kernel test of identity, which would compare
   the arrays themselves, would save at most another 2% there, and would
   let programs see whether literals and views are shared; it was left
   out.

   That left stage 0 at about 25 minutes with a generator, 1.6 times the
   budget. Spec's interpreter was then made faster, for every program it
   runs:

   | Run | Before | First round | Second round |
   | --- | --- | --- | --- |
   | spec interpreting t1kc checking `search.t1` | 23.4 s | 10.8 s | 7.5 s |
   | spec interpreting t1kc analysing t1kc (stage 0) | 1200 s, 1.1 GB | 561 s, 1.1 GB | 380 s, 1.1 GB |

   Its compiled code spent most of its time counting references and
   allocating, not interpreting. The first round:
   - **The machine** is split in two: the fields that steps write (the
     heap, the stack, the frames, and the running frame's code and
     instruction pointer), and the rest. Where Lean's compiled code reads
     a structure and then updates it, it counts a reference to every field
     and back: with 22 fields, 44 counts per update, several updates per
     step.
   - **Frames:** a step moved the instruction pointer by copying the top
     frame, and writing a local copied the locals too. The running frame's
     code and instruction pointer are now the machine's, saved in the frame
     when it calls, and a frame is taken out of its array before it is
     updated.
   - **Calls:** a call opcode carries its name's index, the dispatch cache
     is an array by that index, and the argument types are read off the
     stack into one integer key instead of a list hashed on every call.
   - **Accessors** read an instance once when it is of the accessor's own
     type, the usual case, and reading a byte of a string no longer
     computes 2^8.

   The second round:
   - **Calls the cache knows** allocate nothing: the cache is read by a
     pure, inlined function, with no result object, and the counting of
     calls for coverage, an update of the machine's base on every call even
     when off, is out of line.
   - **The loop** no longer builds an `Except` per step (`advance` is
     inlined into `runFor`).
   - **The frequent primitives** (stack words, `=`, arithmetic and
     comparisons, booleans, field and array reads) have fast paths
     (`Machine.fast`): their arguments are read in place and the result
     written in one update of the stack. As pops and pushes, they were
     several updates in a row, which the compiled code rebuilt the machine
     for.

   Changes the profile pointed at but the clock did not reward were left
   out: interning small integers, searching a name's first keys in order
   before its map, a single update for conditional jumps, inlining the
   opcode dispatch into the loop (slower). So were slots without an
   `Option` (a slot as its value, uninitialized as the null reference): a
   write then allocates nothing, but the run took 3% more instructions,
   and no less time.

   Stage 0 would now need about 8 minutes with a generator, the
   generator's share estimated as before: within the budget. What is left
   is spread out:
   - **Merging sets:** comparisons of abstract values and merges of
     sets remain a large part: the joins whose sets hold equal values
     that are distinct objects (another 11% of joins on `search.t1`),
     and the sets that grow.
   - **Maps:** map lookups, mostly a cell's key and its readers, for
     every array read.
   - **The interpreter itself:** it runs at about four instructions a
     cycle, so what is left is instructions, not memory. About a fifth of
     its time is still allocation and freeing, which starts with the result
     object of the state monad that each step returns. Reading the argument
     types for dispatch is another tenth.

   The code generator is ported too (2026-11-02): `comp/layout.t1` to
   `comp/emit.t1`, spec's `T1k.Gen` module for module. Spec's own
   generator stays for now.
   - **The same C:** t1kc writes spec's C byte for byte on every test that
     compiles (116 of 290, `comp:c`), with 32-bit pointers (`comp:c-p32`),
     and on i386 with a 16-bit `int` and no `main` (`comp:c-embedded`).
     The same holds on 40 programs from the fuzzer's generator, and on the
     generator itself.
   - **The fixed point:** the compiled t1kc compiling its own sources
     writes spec's stage-0 C exactly (5.7 MB), in 261 s and 1.6 GB.
   - **Not yet:** `--header` is not ported. t1kc writes the C after what
     the program prints while interpreted, which `t1k.sh` cannot split, so
     `comp` does not have the `compile` feature yet.

   The generator made analysing t1kc much more expensive. These changes
   brought the cost back down:

   | Analysis of t1kc | Before the generator | With it | Now |
   | --- | --- | --- | --- |
   | call nodes (made) | 2769 (11034) | 3745 (30745) | 3577 (7507) |
   | opcode visits | 0.92 million | 3.53 million | 0.80 million |
   | cells | 2238 | 4025 | 1884 |
   | spec, before the changes below | 13.4 s | over 417 s | |
   | spec | 2.0 s, 135 MB | 163 s, 1.4 GB | 3.7 s, 180 MB |
   | compiled t1kc | 5.1 s, 300 MB, before these changes | 261 s with compiling, 1.6 GB | 3.2 s, 260 MB |

   - **Spec's own costs:** a profile of spec on the larger t1kc found two.
     - A cell's readers were an array, searched on every read: 74% of the
       time. Readers now have a set beside the array, as t1kc's do.
     - A join inserted one value at a time, comparing it with every value
       of the other set. Joins now merge the two sorted arrays, after
       counting what the second adds, and allocate nothing when it adds
       nothing.
   - **Allocation sites:** the analysis tells heap objects apart by
     allocation site, and a function gets a node for each set of sites its
     arguments come from, as does everything it calls.
     - The generator allocates its collections through one helper per type
       (`new-int-list` and so on): from more than 8 million visits to 3.5
       million.
     - `+` on strings is a primitive, so each of t1kc's 1080 string joins
       was a site of its own. Every string flows into the same lists, so
       every set of strings held about 200 values, and every join and
       comparison of them walked all 200. t1kc now joins strings with
       `str+`, one site: half the visits, a fifth of the time. The analysis
       found which `+` were on strings: each `+` of the functions involved
       became a word of its own, overloaded for strings and for every
       integer kind, and the call graph showed which overload each one
       entered.
   - **Dead nodes:** a call whose stack grows enters a new node. The node
     it left was still revisited whenever a cell it read grew, and it made
     children of its own: 88% of the nodes made were dead by the end. Each
     node now counts the links from live nodes' children that enter it. A
     node with none lets go of its children and is not visited; one that
     gains a link back visits everything again. The live node covers all
     the dead one did, so verdicts, call graphs and every test's
     expectations are unchanged. Links in a cycle keep each other, which
     only leaves a dead cycle analysed as before.
   - **Entering a node** is constant time: a node's call sites have a set
     beside their array, and its children a map. A call that enters the
     node it entered before changes nothing, so children are in the order
     their calls last changed node, no longer the order of the last visit.
   - **The generator's optimizer** did work in proportion to the function
     for every register move it tried to coalesce: it counted the flow
     graph's edges, allocated an array the size of the code, and recomputed
     effects. That work is now done once per pass. Liveness is a work list
     instead of rounds over the code; it finds the same solution.

   | Stage | Before | Now |
   | --- | --- | --- |
   | stage 1: the compiled t1kc compiling itself | 261 s, 1.6 GB | 8.8 s, 370 MB |
   | stage 0: spec interpreting t1kc compiling itself | about 19 hours, estimated | 655 s, 1.2 GB |
   | building `comp:t1kc` (spec compiling t1kc, then the C compiler) | 169 s | 9 s |

   **Stage 0 fits the budget:** spec interpreting t1kc compiling its own
   sources takes 11 minutes, and writes exactly the C of stage 1 and of
   spec's own compiler. Interpreting costs about 75 times running
   compiled.
5. **Toward the image** ([system.md](system.md), "Images, step by step"):
   - the REPL and interactive worlds;
   - exported natives and their glue;
   - the compiler compiled in;
   - the embedded image, then saved images;
   - the host's externs, and the tools.

## Roadblocks

1. **The interpreter is slow, and quadratic in the heap.** Its machine is
   meant to be updated in place, but nothing in it ever is:
   - `Machine.step` keeps the machine from before the step, to restore it
     when the step waits for input and to report from it on an error.
     `runFor` keeps it too, to return it on an error. While that old
     machine is alive, every array in the new one is shared, so the
     stack, the frames and the heap are copied on every write.
   - Inside a step, the `get`-then-`set` patterns (`getHeap`/`setHeap`,
     `pop`) share the state the same way.
   - After those copies come per-call costs: every call looks its name up
     in a hash map keyed by string and runs dispatch from scratch
     (`Dispatch.maximal`, building a `List.range` each time), and every
     `int` operation computes `2^(w-1)` with `Int.pow` to check the range.
2. **The interpreter never frees memory.** "Interpretation never frees an
   object" (`Heap.lean`). An object costs about 120 bytes. Stage 0
   interprets a compiler that is itself interpreting and analysing a large
   program, so it allocates without bound, and a heap that only grows
   would exhaust memory long before stage 0 finished.
3. **The analysis grows with the number of call paths.** Each call path
   is a node with a state per opcode, about 5 KB each:
   - a map operation costs about 14 nodes;
   - every layer of helpers that calls k others multiplies the count below
     it by k;
   - `stepLimit` stops at 2M opcode visits.

   A compiler has many layers (step, primitive, heap helper, list or map
   word, `hash` and `=`) and wide `case`s. On search.t1's ratio of about
   58 nodes per function, t1kc's 1000 or more functions would already
   give 10⁵ nodes. The extra depth plausibly brings that to between 10⁶
   and 10⁷: gigabytes and hours even in native Lean. In stage 0 the
   analysis is t1kc's T1K copy running under the interpreter, so this is
   about the algorithm, not about Lean.
4. **Input and output.** t1kc must behave the same interpreted and
   compiled, and every bootstrap interpreter should need as little I/O as
   possible. `extern` cannot run in the interpreter, and there are no
   file natives. There is also no way to write to standard error, which
   the shared tests check for warnings, and no way to stop without the
   interpreter adding its own position and trace to the message.
5. **Writing the port so the analysis accepts it.** None of these blocks
   the port; they constrain it:
   - **No recursion.** The analysis rejects `walk` counting down from 3:
     it tolerates five levels, and only when the depth is bounded by
     types.
   - **No mixed slots.** Restricted types (`int`, `bool`, modular
     integers) never share a slot with objects.
   - **Dispatch cost.** Each subtype a dispatched call may receive adds a
     child node at that call site.

   What the language needs is there: the probes show that mutually
   referential structures, calls to functions defined later, 64-bit `int`
   and `*hl` on `u64` work both interpreted and compiled. Constants can
   be compiled in as literals by an immediate word (`literal`).
6. **Tests.** The suite assumes one implementation that does everything
   (`%t1k` interprets, analyses and compiles). Nothing measures which
   natives, primitives, aborts or analysis rules it covers. The port also
   has no way to compare its modules with spec's before the whole of it
   runs.
7. **Determinism across implementations.** Diverse double-compiling only
   works if t1kc's output depends on nothing an implementation may choose.
   That holds today, and must be kept and tested:
   - map order comes from the kernel's T1K;
   - `hash` never looks at addresses;
   - references compare by identity only;
   - garbage collection is not observable.

## Plan A: interpreter speed

The goal is for spec to be a usable baseline interpreter: the
micro-benchmarks above at least ten times faster, and allocation linear.

1. **Linearity.**
   - **The machine.** A step that waits for input must change nothing:
     `read-byte` and `eof?` check for input before they touch the
     machine. `step` then returns the new machine in every case. On an
     error it reports the frames of the machine after the failed step, and
     `runFor` returns that machine; the driver flushes its output.
   - **Inside a step.** Replace every read-then-write of a machine part
     with a take-and-put (`modifyGet`), and update the top frame in
     place.
   - **The analysis** has the same patterns, and gets the same changes:
     `node`/`setNode` around `propagate`, and the queue in the worklist
     loop.
   - **Proofs.** `den`, `Abort` and their theorems change only in which
     machine an error reports from.
2. **Hot paths.**
   - The `int` bounds are computed once per machine, not per operation.
   - Function names become indices when code is built, and the registry
     an array indexed by them.
   - Each name gets a dispatch cache: argument types to function, cleared
     whenever a registration is added or a type changes. Its invariant is
     that every entry equals `Dispatch.resolve`.
   - `applies` stops allocating.
3. **Representation, by measurement.**
   - `u8` chunks, which hold strings and buffers, the compiler's main
     data, become `ByteArray`s instead of `Array (Option Value)`, at
     about 24 bytes per byte.
   - Slots should not box each value in an `Option`.
4. **Benchmarks.** Interpreter benchmarks go in `tests/bench`: the loop,
   allocation, list and string workloads, and search. Later, stage 0's
   own time and memory join them, recorded as t1kc grows.

## Plan B: interpreter memory

- **Collection.** `Machine.collect` marks from the roots and puts
  unreachable addresses on a free list, which allocation reuses. The roots
  are:
  - the stack, and the frames' locals, arrays and embedded instances;
  - the interpreter state, including the control-flow stack and the
    builders' constants;
  - the static objects that function code refers to.
- **Where it runs.** The driver runs it between batches of steps, once the
  heap has grown by a set amount. `step` and the semantics never see it.
- **Correctness.** Addresses cannot be observed, so collection cannot be
  either. The theorem to state later: `collect` is a bisimulation up to
  renaming of addresses.

## Plan C: an analysis that scales

1. **Measure.** `--analyze` reports nodes, opcode visits, cells and time,
   and makes the opcode-visit limit an option. A generator of call graphs
   of a given depth and fan-out shows the growth, and node counts of the
   tests become regression checks.
2. **Constant factors.** Plan A's linearity changes, and less state stored
   per node.
3. **Share nodes by context instead of by path.** A call enters the node
   for (function, abstract values of the part of the stack it reaches,
   the frame regions they name), creating it if it is new. A node keeps
   the call sites it returns to. The library words, which are most of the
   tree, are then analysed once per argument shape rather than once per
   path. This changes the specification, so it starts as a design note
   with a prototype measured on the suite. Accept/reject must stay the
   same on every test. Four questions to settle:
   - **How deep a node reaches.** Discovered lazily: a node that reads
     deeper than its key is rekeyed.
   - **Outliving.** A frame outlives another if its node is on every path
     to the other's, which is what the key's frame regions record.
   - **Stack bounds.** The longest path through the graph.
   - **Recursion.** A cycle in the graph, kept bounded as today.

   It goes before the soundness proof, whose subject it changes. It also
   shrinks generated code: fewer nodes means fewer compiled functions.

## Plan D: the kernel, the ABI and the language

1. **Input and output through the ports.**
   - t1kc reads a *bundle* on standard input: a line of options, then each
     file as `@ SIZE PATH`, a newline and `SIZE` bytes (search.t1's
     archive format), then `@@`. It writes C on standard output.
   - With `--run`, the rest of the input belongs to the program.
   - A Buck rule makes bundles. Later, a C host on the embedding API gives
     the familiar `t1kc FILE... -o FILE`.
   - This replaces selfhost.md's file and process natives, and its
     compile-time file reading. Every interpreter then needs only standard
     input, standard output, standard error and an exit status.
2. **Two natives.**
   - `write-error-byte ( u8 -- )`: standard error in the interpreter and
     in the hosted `main`, and a third buffer for an embedding host.
   - `exit ( status -- )`, which halts without a message.

   With them, t1kc reports warnings and errors exactly as spec does,
   whether it runs interpreted or compiled.
3. **Arithmetic that reports overflow.** t1kc's interpreter does `int`
   arithmetic of any width on `i64`/`u64`, and must detect overflow rather
   than abort on it. Words returning a result and a flag do that in one
   operation, and natives would map to C's `__builtin_*_overflow`.
   Kernel words are enough at first; natives come only if measurement
   says so.
4. **Conveniences, in the kernel only.** An `enum` word gives named
   integer constants, compiled as literals, for opcodes, primitives and
   kinds. No other language change is needed.
5. **How the port is written.**
   - **Values.** The inner machine stores a value as a kind byte, a
     64-bit payload and an object reference, held in parallel arrays.
     Never one allocated structure per value.
   - **Large sums.** Opcodes, primitives and tokens are an integer and a
     `case`; subtypes are kept for small families.
   - **Iteration.** Explicit work lists, no recursion.
   - **Strings.** Names are interned, and text is built in byte buffers.
   - **Freedom from spec.** Whatever spec does only to be easy to prove,
     t1kc may do faster: inline caches for dispatch, threaded code for
     its interpreter. What programs can observe must be identical.

## Plan E: tests

1. **Split the suite by capability.** lit features `run`, `analyze` and
   `compile`, with substitutions `%run`, `%analyze` and `%{exe}`. Each
   implementation lists what it can do:
   - spec: `run` and `analyze`, and `compile` until Plan G;
   - t1kc: all three, `run` being `--run`;
   - another interpreter: `run`.
2. **Coverage.** `spec --coverage FILE` counts each primitive, native,
   opcode, abort message and analysis rejection. A Buck test sums the
   counts over the suite and fails on any zero.
3. **Fill the gaps it finds.** Known ones:
   - every native's aborts;
   - `int` at 8, 16, 32 and 64 bits, by more RUN lines;
   - arena accounting on p32, p64 and i386;
   - each analysis rule with an accepted program and a rejected one;
   - `cs-pick`, `cs-drop` and `pushback-token`;
   - determinism (roadblock 7).
4. **Observation points.** `spec --dump tokens|code|analysis` prints a
   canonical text, and t1kc prints the same. Each of the port's modules
   is then compared with spec's on every source in `tests/`. The lexer,
   for example, is checked on about 600 files before the machine exists.

## Plan F: differential fuzzing

T1K has no undefined behaviour: every error aborts, with a message, at a
known point. Any disagreement between implementations is therefore a bug,
which makes the oracle simpler than Csmith's.

1. **A generator written in T1K**, so that it runs everywhere. It takes a
   seed and writes a typed program that terminates (bounded loops, no
   recursion) and that the analysis accepts by construction. The programs
   cover:
   - integers at their limits, of every kind and width;
   - structures, embedding, sub-typing and dispatch;
   - arrays, views and `copy`;
   - lists and maps;
   - arenas and `readonly`;
   - code that runs while the program is interpreted.
2. **Mutation** of accepted programs (a frame reference stored in the
   heap, aliased writes, freezing something shared) compares spec's
   accept/reject with t1kc's.
3. **The oracle:** the same output, exit status and message from:
   - spec interpreting;
   - the compiled program, with and without sanitizers;
   - `t1kc --run`;
   - any other interpreter.
4. **A reducer** (delta debugging over definitions, lines, then tokens)
   keeps the disagreement and shrinks the program.
5. **Running it:** fixed seeds in a Buck test, and long campaigns from a
   script.

## Plan G: the bootstrap, and spec without a compiler

1. **The stages in Buck.**
   - `comp:stage0-c`: spec runs `t1kc.t1` with `--int-bits 64` on the
     bundle of comp, the kernel and the runtime.
   - `comp:t1kc`: that C, compiled.
   - `comp:stage1-c`: the binary run on the same bundle.
   - `comp:fixpoint`: the test that stage 0's C and stage 1's are
     identical.
2. **Retire `T1k.Gen`** once t1kc passes the `compile` suite:
   - `Layout` moves to `T1k/Layout.lean`, because the machine imports it
     for arena accounting.
   - Select, Asm, Image and Emit go, and so do spec's `-o`, `--compile`,
     `--header`, `--prefix`, `--cc` and `--runtime`.
   - `--target` and `--int-bits` stay, because they are semantics.
3. **`docs/interpreter.md`** says what a bootstrap interpreter implements:
   - the lexer, the machine and the natives;
   - the layout, for arenas;
   - not the analysis, nor the code generator.

   The `run` suite is its conformance test. Its stage-0 C must equal
   spec's.
4. **A second interpreter**, once the ABI stops moving, and the
   diverse-double-compiling check in CI.

## Order

| Phase | Work | Depends on |
| --- | --- | --- |
| 1 | A1 linearity (machine and analysis), A4 benchmarks, C1 measurement, E1 capability split | nothing |
| 2 | A2 and A3, B collection, C2, D1 and D2 natives, E2 coverage | 1 |
| 3 | C3 design note, prototype and decision; E3 gaps, E4 observation points | 2 |
| 4 | the port, module by module (lexer first), stage 0's cost measured as it grows; F in parallel | 3 for the analysis, 2 for the rest |
| 5 | G1 bootstrap, G2 retiring Gen, G3 and G4 other interpreters | 4 |

The interpreter (A, B) and the analysis (C) are independent and can go in
parallel.

**A budget for stage 0,** proposed so that the work has a target: at most
15 minutes and 4 GB on this machine. Each phase measures against it.

## Decisions

1. **C3: share analysis nodes by context.** This changes the analysis
   that the soundness theorem is about. The alternative, keeping one node
   per path and writing t1kc flat enough to fit, is fragile. Taken.
2. **B: a collector in spec's driver**, outside the semantics. Taken
   and done.
3. **D1 and D2: ports only for t1kc**, with a bundle on standard input,
   two new natives (`write-error-byte`, `exit`), and no file natives.
   Taken and done.
4. **A2 and A3: transparent performance machinery inside spec's
   machine** (the dispatch cache, interned names, byte chunks), each with
   its invariant. The alternative is to keep the machine naive and add a
   separate fast interpreter, tested or proved equivalent to it. Taken
   and done.
