<!-- SPDX-FileCopyrightText: © 2026 Austin Seipp -->
<!-- SPDX-License-Identifier: Apache-2.0 -->

# T1K design

T1K ("T1000") is an implementation of Thomas Pornin's T1 that keeps T1's
model (interpret a script, then compile what it defined, with a
whole-program analysis that proves the compiled part safe) and changes
details where the specification is silent, wrong, or dated. Read
[t1-review.md](t1-review.md) first for what T1 is.

There are, and will stay, two implementations that agree exactly:

1. **The Lean implementation** ([`spec/`](../spec)), which is also the
   language's formal semantics.
2. **The self-hosted implementation** ([`comp/`](../comp)), written in
   T1K and compiled by the first one ([selfhost.md](selfhost.md),
   planned).

Both run the same kernel, [`kernel/`](../kernel), and pass the same
tests ([`tests/`](../tests)). Whatever can be written in T1K belongs in
the kernel, so that the native part each implementation must provide (the
*kernel ABI*) stays small.

## 1. Decisions

These were settled with the user on 2026-10-30, the last two rows when the
VM was started. Changing them needs a new discussion, not a quiet edit.

| Question | Decision |
| --- | --- |
| Memory model | T1's allocation points become **inferred regions**, with arenas, a read-only capability and copyable plain-data structures, **plus a law of exclusivity** for borrows of places (section 4) |
| Code generation | **Both** a token-threaded C VM and direct C, **the VM first**; both consume the same analysis |
| `std::int` | **Target width, checked**: the width is a parameter of the semantics (default 32); every operation aborts on overflow; interpretation uses the target's width. **Stored like the modular types** (a full-width machine integer, never in the same slot as an object), not as T1's tagged reference |
| Embedding the VM | **`yield`, `extern` and ports**: a kernel word suspends the coroutine; C functions are declared from T1K and called without blocking; byte ports read and write buffers the host supplies, suspending when they are empty or full. **The host owns the context**, whose size the analysis fixes |
| Proofs | **Executable specification plus key theorems**: the pure machine is the interpreter; a denotational semantics of the compiled core with an adequacy proof; dispatch, sub-typing, lattice and termination lemmas; analysis soundness proved incrementally |

## 2. Architecture

### 2.1 One transition system

The whole interpreter, the meta level included, is one pure function

```
step : Machine → Step        -- Step = running Machine | halted Machine | failed Error
```

over a first-order `Machine`: the data stack, the frames, the heap, the
type and function registries, the open function builders, the token
streams and the name environment. Nothing in it is a closure or an `IO`
action. The C# bootstrap ran each interpreter level as an opcode on its
virtual CPU, with continuations as C# lambdas; T1K keeps the shape and
*defunctionalises* the lambdas into constructors of `Prim`, so that a
frame such as "after the parameter list, start the function body" is
plain data.

Consequences:

- The interpreter *is* the operational semantics. There is no second
  formal model to keep in sync with it, and determinism holds by
  construction.
- Every Lean definition is total and safe (no `partial`, no `unsafe`, no
  `IO.Ref`) except the outermost driver loop, which iterates `step` in
  `IO` and flushes output.
- The heap is an explicit array of objects indexed by address, updated in
  place thanks to Lean's reference counting. Interpretation never frees;
  the scripts that run at compile time are small, and a pure collector
  can be added later without changing the semantics.

### 2.2 Layers

| Module | Contents | Bootstrap counterpart |
| --- | --- | --- |
| `T1k.Name` | qualified names | `Names.cs` |
| `T1k.Lexer` | byte-level tokens with positions | `Lexer.cs` |
| `T1k.Literal` | numeric, character, boolean constants | `Interpreter.ParseConst`, `ZInt.cs` |
| `T1k.Value` | values, integer kinds, target configuration | `XValue.cs` |
| `T1k.Arith` | arithmetic of every integer kind, written once | 4,500 lines of `Kernel.cs` |
| `T1k.Types` | type registry, structures, closing, extension paths, sub-typing | `XType.cs` |
| `T1k.Heap` | instances, array views, chunks | `XObject*.cs`, `XArray.cs`, `XBuffer.cs` |
| `T1k.Dispatch` | registrations, precision order, resolution | `Function.cs` |
| `T1k.Code` | opcodes, function builders, control-flow stack | `Opcode.cs`, `FunctionBuilder.cs` |
| `T1k.Machine` | machine state and opcode semantics | `CPU.cs` |
| `T1k.Prim` | the kernel ABI: every native | `Kernel.cs`, `Interpreter.cs` |
| `T1k.Interp` | the interpreter loop | `Interpreter.cs` |
| `T1k.Analysis.*` | flow analysis, regions, exclusivity | `CC*.cs` |
| `T1k.Gen.*` | layouts, static data, threaded code, C runtime, direct C | `G*.cs`, `CCValues.cs` |
| `T1k.Semantics.*` | denotational semantics and theorems | (none) |

### 2.3 The kernel and its ABI

The bootstrap implemented `:`, `{`, `->`, `'`, `if`, `else`, `then`,
`begin`, `again`, `while`, `repeat`, `namespace` and `import` natively,
and only `case`, `(`, `struct` and `local` in T1. T1K moves everything
above the builder into the kernel. The natives that remain are
the operations on interpreter state that T1 code cannot express:

- tokens: `next-token`, `pushback-token`, `complete-name`;
- builders: append a constant or a call, push and resolve origins and
  destinations, roll and pick the control-flow stack, define locals and
  look up local accessors, begin and end a function;
- registries: open, extend and close structures, add sub-types, register
  and export;
- names: set the namespace, add an alias, import an export list;
- a nested interpreter loop that returns what it left on its stack;
- the run-time natives: stack shuffles, arithmetic, conversions,
  accessors, arrays, output.

`:` and `;` stay native, since the kernel itself is written with them, but
they are thin wrappers over the builder operations. Function bodies are
built on a *stack of builders* driven by the one interpreter loop (`:`
pushes, `;` pops and registers), as in Forth, instead of the bootstrap's
nested loop per body; only `( ... )` runs a nested loop, because it needs
its own data stack.

[`kernel-abi.md`](kernel-abi.md), written along with the natives, lists
every native with its stack effect. It is the contract between the two implementations.

## 3. Language changes from T1

T1K is T1 with the following changes. Each one has a test in `tests/`.

### Lexical

- Lexing is on bytes throughout: `"\xff"` is the single byte FF, and
  literal strings may hold any byte sequence (bootstrap defects 1 to 4).
- `\U` takes six hexadecimal digits; character constants are 0 to 126;
  integer suffixes are lower case.

### Integers

- `std::int` has the target's width `w` (`--int-bits`, default 32): its
  range is −2^(w−1) to 2^(w−1)−1, and every operation that leaves it
  aborts. Interpretation uses the same `w`, so a constant computed at
  compile time fits the target by construction.
- `std::int` is a *restricted* type, like `bool` and the modular types:
  compiled code stores it as a machine integer of `w` bits, so it never
  shares a slot with objects (the analysis rejects the merge), and `int`
  fields, locals and array elements start at 0 instead of uninitialized.
  T1 stored it as a tagged reference, which merges freely with objects
  but cannot be 32 bits wide with 32-bit pointers, and gives C a shifted
  word in every `int` field.
- Modular integers are bit vectors (`BitVec` in the semantics). Signed
  `/` and `%` truncate toward zero and wrap: `MIN -1 /` is `MIN` and
  `MIN -1 %` is 0. Division by zero aborts.
- New words on every integer type: `<<`, `>>` (logical on unsigned,
  arithmetic on signed), `rotl`, `rotr`, `popcount`, `clz`, `ctz`, `min`,
  `max`. A shift count is an `int`; counts of at least the width give 0
  (or the sign fill), and negative counts abort.
- Bitwise words on `int` return `int` (bootstrap defect 11).

### Names and syntax

- An ambiguous alias aborts when used; redefining an explicit alias
  identically is a no-op (defects 6, 7).
- Sub-typing has syntax: `struct B <sub> A ... end` (as on the NorthSec
  slides) and the word `subtype ( sub super -- )`.
- The `x*` accessors (array view over an embedded array, or over a local
  array) exist.
- Each accessor's name is completed where its structure is defined, as if
  written there. The bootstrap completed the element's name and decorated
  that, so a field named like an imported word (`length`) put `->length`
  and `length?` in the imported namespace, unexported and unreachable. Now
  `length` is an overload of `std::length` on the structure, and
  `->length`, `length?` and `Z->length` are in the current namespace.
- Locals still hide functions, accessors included, as in T1, but the
  interpreter warns when a local's accessors hide a structure's: with a
  local `km`, `v e ->km` sets the local rather than the field of `e`.
- `case`/`of`/`endof`/`endcase` keep the bootstrap's semantics (including
  the implicit `drop` in `endcase`), and the kernel adds `until`,
  `ifnot`, `do`-style counted loops, `tuck`, `nip`, `2dup` and the like.

### Library

- Growable lists `(T list)` are created by `list`, in the kernel. They are
  not sub-types of `(T array)` as T1 planned: making them so would make
  every array and list function ambiguous on lists. They are sub-types of
  `any-list`, the operations are written once on it, and `items` gives an
  array view of the elements. A list reads and writes its elements through
  a view of exactly them, which checks indices without building a message
  on the heap. `(T arena-list)`, made by `new-list-in`, allocates in an
  arena instead (section 4.1): only the two words that allocate differ.
- The kernel's other collections follow the same pattern, in T1K and so
  shared by both implementations: `buffer` (a `(u8 list)` with `append`),
  hash maps `(K V map)` and sorted maps `(K V sorted-map)`, which use the
  words of arrays (`@`, `->@`, `@?` for presence, `Z->@` for removal).
  Generic code calls words that dispatch on the elements, where other
  languages would take closures: maps call `hash` and `=` on keys, sorted
  maps and `sort` call `<`, and a program extends them to its own types by
  defining those words.
- Formatting is `hex`, `pad-left`, `pad-right` and `format "...{}..."`, an
  immediate word that reads its string when the code is built and expands
  into appends to a buffer, so that the number of values it takes is
  fixed and compiled code accepts it; a run-time `printf` could not be
  analysed.
- `x*` checks that the array it initializes has the element type of the
  storage it is made to view.

### Semantics fixes

All run-time defects of the bootstrap are fixed (review section 4): typed
buffers start at zero, `Z->@` clears, `@?` honours view offsets,
`run-interpreter` stops at its argument.

### The analysis

- Local *variables* are proved initialized before they are read, as in T1.
  Elements of local *arrays* are checked when read, like array elements
  and fields: the bootstrap's attempt to prove them initialized was unsound
  (defect 17), and a sound proof would have to reason about indices.
- `pick` and `roll` need a constant depth in compiled code (the analysis
  tracks integer constants), since the shape of the stack must be known.

## 4. Memory model: regions and exclusivity

T1's analysis attaches an *allocation point* to every abstract value:
static, heap, or slot k of call-tree node N. It forbids storing a
reference to a local instance of N into anything that outlives N, and
returning one from N. That is a region system with lifetimes inferred
from the call tree, which is finite because there is no recursion. T1K
makes it explicit, completes it, and adds exclusivity. Its analysis
analyses a function once per *context* it is called in (the abstract
values of the slots on top of the stack it reaches), not once per call
path: the call tree becomes a call graph, acyclic because there is no
recursion, which grows with the program rather than with its paths, and is
as precise, since a node is only shared by calls that give it the same
values. While the analysis runs, a call's values grow, and it enters a new
node each time; the node it left, which no call enters any more, is dead
and no longer analysed, as the new one covers all it did.

### 4.1 Regions

Every object lives in a region:

| Region | Allocated by | Lives until |
| --- | --- | --- |
| `static` | anything created during interpretation and reachable from compiled code | forever (ROM) |
| `heap` | `new`, `make` in compiled code | unreachable (GC); absent when the target has no heap |
| `frame(N)` | local instances of call-graph node N | N returns |
| `arena(N, k)` | `new-in`/`make-in` on arena k, itself a local instance of N | N returns |

The analysis tells heap objects apart by *allocation site*, the function
and opcode that allocate them, and puts the elements `make` gives a heap
array where the array is, so that a list's buffer goes with the list. Sites
are per function rather than per node: values carrying a region per node
made the analysis quadratic in a program of thousands of nodes.

`R1` *outlives* `R2` if R1 is `static` or `heap`, or R1 is `frame(N)` /
`arena(N, k)` and R2 is `frame(M)` / `arena(M, j)` with M equal to or a
descendant of N. The rules:

1. Storing a reference to an object of region Rv into an object of region
   Ro requires Rv to outlive Ro.
2. When node N returns, nothing it leaves on the stack is in `frame(N)` or
   `arena(N, _)`.
3. Objects in `static` are read-only (rule 5 of T1).

These are Rust's outlives constraints with every lifetime inferred:
each call site is analysed separately, so a function needs no lifetime
parameters to accept borrows of different ages. Arenas give dynamic
allocation without a GC, with the same guarantee: an arena is a local
instance with a compile-time capacity, and everything allocated in it
dies with its owner's frame. There is no reset; reuse an arena by calling
the function that owns it again.

An arena of `n` bytes (a positive multiple of 8) is the type `(n arena)`,
a sub-type of `any-arena`, and is only ever a single local instance,
`local scratch && (4096 arena) end`: no structure or array embeds one,
and `new` refuses to make one. `new-in ( type arena -- obj )` and `make-in
( n arr arena -- arr )` allocate in it, as `new` and `make` do on the heap;
a function given an arena allocates in its caller's frame, and may return
what it made there. Each allocation takes a block laid out as the heap's
(a 16-byte header, then the contents rounded up to 8 bytes), so that the
collector can walk the arenas of the frames it scans: what an arena holds
may refer to the heap. When an arena has no room, the program aborts
(`arena of N bytes exhausted`).

The interpreter does not enforce region rules (T1's interpretation is
dynamic), but it does enforce arena capacity, using the target's layout,
so that what runs at compile time fails the same way it would on the
target.

### 4.2 Read-only references

References carry a capability, `rw` or `ro`, which belongs to the
reference, not to the object. `readonly ( obj -- obj' )` returns a
read-only reference to the same object, and `freeze` (below) one for
which no read-write reference remains. The capability is deep: a
reference read through a read-only one (a field, an element, an embedded
instance) is read-only, and an array view made from a read-only one
(`sub`, `x*`) has read-only storage, so that nothing reached from an `ro`
reference can be written. Writing through one is rejected by the
analysis, which tracks capabilities in abstract values and in the storage
of abstract views, and aborts in the interpreter, whose references and
views carry the flag. Compiled code does not represent it. Static objects
are `ro` in compiled code.

### 4.3 Plain-data structures

A structure whose elements are all booleans, integers and embedded
plain-data structures is *plain data*. `copy ( src dst -- )` copies the
elements of one instance of a structure over those of another (the parts
of type `S` of both, for the `copy` registered on `S`): fields, embedded
arrays and embedded instances, recursively. On plain data this gives
embedded and local instances value-like assignment without making them
values; on other structures it copies the references, shallowly, read-only
if the source was, and the analysis checks them like any other write. A
copy of an instance onto itself changes nothing.

### 4.4 The law of exclusivity

A *place* is a frame object (a local instance or local array of a call),
or an object embedded in one. Arena objects are not places, though places
may be reached through them: an arena's objects share one abstract region,
so treating them as places would reject any call taking two objects of
one arena, and an arena never frees, so what the law protects against (a
write through one argument invalidating what another designates) cannot
make one unsafe. (This departs from the first version of this section,
decided with the user on 2026-10-30.) A
*borrow* of a place is any reference to it, wherever it is held: on the
stack, in a local, or in a field of another place. The analysis already
knows the region of every abstract value, and the abstract contents of
every field per (type, region), which together form a points-to graph
over places.

The law: **at every call, if the callee may write a place P, then P is
reachable from exactly one of the stack slots the callee consumes**
(reachability following the points-to graph, and treating a place as
overlapping the places embedded in it). Callers are suspended during a
call, so borrows held further down the stack or in the caller's locals
do not conflict. Heap and static objects are exempt: heap objects are
shared as in Java, and static ones cannot be written at all.

Every call is analysed with the stack it actually receives, so the
callee's write set and consumed depth are known per call site and the
law costs no annotations. It rejects exactly the aliasing hazards: `x x
copy`, passing a buffer together with a view into it to a function that
appends, or two paths to one object into a function that writes through
one of them.

What it buys:

- **Value semantics for places.** The target theorem is a copy-in /
  copy-out equivalence: for programs that satisfy the law, running a call
  with references to places gives the same result as copying each written
  place in before the call and back out after. Mutable value semantics
  (Hylo, Swift `inout`) and T1's reference semantics then coincide on
  places, and local reasoning about a function's mutable arguments is
  sound.
- **Safe `freeze`.** `freeze ( obj -- obj' )` returns an `ro` reference
  that the analysis proves to be the only way left to write what it
  reaches, so that the object is immutable from then on, at no cost at
  run time: building a string in a buffer and freezing it gives a truly
  immutable string. The check is not the law itself, whose callers'
  borrows outlive the call: at each `freeze`, on the analysis's fixed
  point, nothing that the frozen slot reaches (through references of any
  capability, static data apart) may be reachable through read-write
  references from anything else live, which is the rest of the stack and
  the locals and local instances that the node, and each caller at its
  call, may still use (a liveness pass over each function). A reference
  made later can only be copied from those, and what is read through the
  frozen one is read-only. Heap objects being told apart by allocation
  site, two buffers made at one site look alike to it. The interpreter,
  which does not enforce region rules, treats `freeze` as `readonly`.
  (The first version of this section required the object "to be
  reachable from the one consumed slot only", which the caller's own
  locals defeat; decided with the user on 2026-10-30.)
- **Growable containers stay safe without the law's help.** An append
  that reallocates leaves a view taken before it designating the old
  storage, which the collector or the arena keeps: stale, never freed.

### 4.5 Order of implementation

The region and capability checks extend T1's analysis directly and come
with the analysis port. The exclusivity check needs per-node write sets
and comes right after it. Arenas, `readonly`, `freeze` and `copy` are
kernel and runtime work alongside.

## 5. Semantics and proofs

Three layers, each built on the one before:

1. **Operational** (`T1k.Machine`): the `step` function above. It covers
   everything, including the meta level and reflection. Determinism is by
   construction; multi-step execution is an inductive relation (`Steps`),
   and the fuel-bounded runner is proved to agree with it both ways
   (`runFor_iff_steps`, in `T1k.Semantics.Basic`).
2. **Denotational** (`T1k.Semantics.Core`): the meaning of running code is
   what its frame comes to, the machine once the frame has returned, an
   abort with its message, or nothing when it runs forever, defined with
   `partial_fixpoint` in the option monad as the least fixed point of the
   equations a step gives: a call is the callee's meaning then the
   caller's, a loop a fixed point, and each opcode means what one step of
   the machine makes of it, so that every feature, the memory model's
   included, has a meaning by construction (`den`, and `denCode` for a
   function). The adequacy theorems state that the denotation and the
   machine agree, on returns (`den_ok_iff`), aborts (`den_error_iff`) and
   non-termination (`den_none_iff`): soundness by fixed-point induction,
   completeness by induction on the length of a run, cut where a call
   returns. The compiler is not verified: the C it writes is checked by
   the tests, against the interpreter.
3. **Static** (`T1k.Analysis`): the abstract domain (sets of (type,
   region, capability) per stack slot, local and field) with its
   concretisation, and the soundness theorem: a program the analysis
   accepts never aborts with a dispatch failure, an uninitialized local
   read, a basic-type merge, a write to a read-only object, a region
   violation or an exclusivity violation. The aborts that remain possible
   are the ones T1 checks at run time: bounds, uninitialized fields,
   `int` overflow, division by zero, arena exhaustion, explicit `fail`.

Proved early, because the rest depends on them:

- sub-typing stays acyclic under `addSuper`, and `isSubtype` is a partial
  order;
- the precision order on registrations is a partial order, and dispatch
  returns the unique most precise match when one exists;
- type sets with the basic-type restriction form a join-semilattice, and
  the abstract stack, locals and fields lift it pointwise;
- the worklist terminates (finite height: finitely many types, regions
  and nodes, with the call-tree depth bounded).

## 6. Code generation

Both back ends start from the analysed call graph. Generated code needs no
run-time library beyond one C header, and nothing from the host but the
memory it is given.

### 6.1 Representation

Every abstract slot (stack entry, local, field, element) has a *storage
class*, fixed by the analysis: one restricted type (`bool`, `int`, `u8`
... `i64`), or *reference*. Restricted values are machine integers of
their width (`bool` is a byte, 0 or 1; `int` the smallest of 8, 16, 32 or
64 bits that holds `w`). References are pointers.

An object starts with a header word, a pointer to its type descriptor,
followed by its elements in declaration order, each at its natural
alignment: fields, embedded instances (inline, with their own header, so
that a reference to one is an ordinary reference), and embedded arrays
(inline elements). An array instance is a view: header, pointer to the
first element, length; the pointer is null while the view is
uninitialized. An uninitialized reference field or element is a null
pointer, which T1K code never sees: reading one aborts. Type descriptors
are objects too (of type `std::type`), so a `std::type` value is a
pointer like any other.

Layouts are computed by the compiler from the `Target` record and checked
by the C compiler with static assertions, so a `Target` that does not match
the C ABI is a compile-time error rather than a corrupted heap. Objects
created at interpretation time and reachable from compiled code become
`const` C initializers of those layouts (ROM).

### 6.2 The register VM

The VM runs register code (vm.md): 32-bit instructions, an opcode byte
and operand bytes that name slots, with words after them for what does not
fit, relative jumps, and calls by function index through a table that
gives each compiled function's entry point, window and frame. Each
instruction is a C function that ends with a guaranteed tail call of the
next instruction's (`musttail`, with clang's `preserve_none`), so that the
machine's registers stay in registers (vm.md, "Running"). Its state:

- **Two arrays of slots.** Object slots hold references, word slots
  64-bit integers, each restricted class in one canonical form, zero- or
  sign-extended. Each function has a window of each: its locals, then a
  slot for each position of its stack. The generator knows the storage
  class of every slot, and where each value of the stack is, so a stack
  word such as `swap` costs nothing, a local is read where it is, and a
  garbage collector finds every reference in the object windows without
  stack maps. A callee's windows start at its first argument, and it
  returns its results in its first slots, so a call copies nothing.
- **A return stack** of return addresses, windows and frames, and a
  **frame of bytes** for each function with local instances or local
  arrays, zeroed when it is entered, after which the headers of its
  instances are written.
- The **sizes** of all four are bounds computed from the call graph, along
  the longest path to each function: where its windows start at most and
  their sizes, the length of the path, and the largest sum of frame sizes
  along it. A compiled program therefore needs a context of fixed size,
  known when it is compiled.

The register code comes from the stack code that selection writes, which
lowering runs on a virtual stack of locations (vm.md, "Register code");
the stack code remains the generator's intermediate form.

The call graph has a node per function and context; **merging** turns it
back into functions. Nodes of the same function whose generated code is identical
(same storage classes, same callees, same offsets) share one compiled
function. T1 also merged nodes at the price of new run-time dispatch;
T1K does not, for now, so merging never makes code slower.

**Run-time dispatch** remains where the analysis found several object
types for one slot: a call with several targets, or an accessor whose
offset depends on the type (extension). Both compile to a *type case* on
the object's header, nested when several arguments matter. The analysis
tracks exact run-time types, so a type case compares descriptors and never
walks the sub-type graph.

**Run-time checks** are the ones section 5 leaves: bounds, uninitialized
fields and elements, `int` overflow, division by zero, arena exhaustion,
`fail`. A failed check stops the coroutine for good with a message; the
host may start it again.

### 6.3 Embedding

The compiler writes one standalone C file per program, which holds the
runtime: `rt/t1k.h` (types and host interface), `rt/gc_portable.c`
(the collector of a region the host gives), `rt/gc_c4.c` (the concurrent
collector of the system's memory) and `rt/vm.c` (the VM loop), shared by
both implementations like
the kernel, all static, so that the file needs
nothing else and links with anything, two programs included. The file is
meant to be read: names come from the program, strings are literals,
tables use designated initializers, and the bytecode is a commented
listing. The generated part is only data
(bytecode, descriptors, static objects, tables) and the context's sizes.
`t1k -o` works like a C compiler: `prog.c` is that file, `prog.o` its
object, any other name an executable, with a `main` that runs the program
on standard input and output unless `-c` leaves it out for a C host. A
script names its entry point with `start`, which also runs it when the
script is interpreted rather than compiled.

For an entry point `main` and the prefix `prog`, the host sees one
descriptor, `prog_program`, and drives it, as any other program, through
the calls of `t1k.h` ([vm.md](vm.md), "The host interface"):

```c
prog_ctx ctx;                         /* fixed size; anywhere */
t1k_init(&ctx.vm, &prog_program, &config);  /* user pointer, externs, heap */
t1k_start(&ctx.vm, PROG_ENTRY_MAIN);  /* or another entry point */
t1k_input(&ctx.vm, buf, len);         /* the bytes read-byte will see */
t1k_output(&ctx.vm, out, cap);        /* where write-byte and print go */
switch (t1k_run(&ctx.vm)) {           /* T1K_DONE, T1K_YIELD, T1K_ERROR */
...
}
t1k_fini(&ctx.vm);
```

The coroutine suspends at instruction boundaries only, when it runs:

- `yield`, which returns `T1K_YIELD` to the host;
- a call or a backward jump, a step, when the host interrupted it, or its
  run has taken the steps the host's budget allows;
- `read-byte` on an empty input, or `write-byte` on a full output: the
  instruction runs again when the host resumes, after supplying input or
  draining output;
- `print`, whose bytes drain through the output, suspending while it is
  full.

C functions are declared from T1K with `extern`, giving the C name and a
signature of restricted types and references; the host gives them per
context, in a structure of pointers its header declares (`prog_externs`),
and they must not block (they return a status for T1K code to wait on with
`yield`), and do not exist during interpretation. In the interpreter, the
ports are standard input and output, so a program that only uses ports
runs unchanged in both.

A program that allocates on the heap (`new`, `make`, string
concatenation in compiled code) has the heap its host chose: a region it
gives, which a generational portable collector manages without needing
anything of the system (`rt/gc_portable.c`), or the system's memory,
which a concurrent collector maps and compacts with threads of its own
while the program runs (`rt/gc_c4.c`, Linux), sized from its cgroup. Both
take exact roots from the two data stacks and per-function frame maps,
and exact object maps from descriptors, and move objects, updating every
pointer into one, interior ones (a view's data, an embedded instance)
included (`docs/gc.md`, `docs/vm.md` "The heap").

### 6.4 Direct C

Later, and not in spec (decided with the user on 2026-10-30, since the
compiler may move into T1K with comp): one C function per merged node,
with stack slots as C locals.
Faster and larger; coroutines need a state-machine transform, so this back
end is for code that does not suspend. It shares everything above but the
bytecode.

Target parameters (pointer size and alignment, `int` width, heap on or
off, stack limits) are one `Target` record, shared by the analysis, the
layout computation and the arena accounting in the interpreter.

## 7. Roadmap

Each step is a series of small commits with tests.

| Step | State |
| --- | --- |
| 1. Documents (this one, the review, the kernel ABI, the self-hosting plan) | done |
| 2. Lean core: names, lexer, literals, values, arithmetic, types, heap, dispatch, code, machine, natives, interpreter loop, driver | done |
| 3. The kernel (`kernel/`): the bootstrap kernel, the syntax moved out of the natives, stack words, counted loops, strings, lists, byte buffers, hash and sorted maps, sorting, formatting | done |
| 4. Examples and a conformance suite run by Buck | done (`tests/`) |
| 5. Flow analysis with regions, then exclusivity (`t1k --analyze`), read-only references, `copy`, arenas, `freeze` | done |
| 6. Threaded VM back end and C runtime, then direct C | VM done, with the heap, its collector and arenas (`docs/vm.md`); direct C left for comp |
| 7. Semantics: first lemmas (`T1k.Semantics.Basic`), then denotation, adequacy, the rest of section 5, soundness | first lemmas, the runner's agreement with `Steps`, the denotation and its adequacy done; the lattice, dispatch and termination lemmas and the analysis's soundness to come |
| 8. The self-hosted compiler ([selfhost.md](selfhost.md)) | planned |
