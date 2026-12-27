<!-- SPDX-FileCopyrightText: © 2026 Austin Seipp -->
<!-- SPDX-License-Identifier: Apache-2.0 -->

# T1: design summary and review of the bootstrap

This is a reading of Thomas Pornin's T1 as it stood in 2019, and the
starting point for T1K. It has three parts: what T1 is (from the
specification, the NorthSec 2019 slides and the C# bootstrap), how the
bootstrap implements it, and what is wrong with or missing from that
implementation. T1K's departures from T1 are in [design.md](design.md).

Sources, all MIT licensed (see [LICENSE-T1.md](../LICENSE-T1.md)):

- `t1doc/spec/*.tex`, the specification with its rationale boxes
  (published as `t1spec.pdf`);
- `NorthSec-20190516.pdf`, "T1: Secure Programming for Embedded Systems";
- `t1bootstrap/src/*.cs` and `kern.t1`, the unfinished interpreter and
  compiler, about 20,000 lines of C# of which 4,000 are a big-integer
  library (`ZInt.cs`) and 4,500 are per-type arithmetic boilerplate.

## 1. What T1 is for

T1 grew out of T0, the Forth dialect that BearSSL uses for its TLS
handshake parser and X.509 validator. T0 code compiles to token-threaded
code run by a small C loop with two tiny stacks (128 bytes each in
BearSSL), so a parser can stop when it runs out of input and resume later:
a coroutine with a proven stack bound and no heap. T0 checks stack depth
at compile time but nothing else; array accesses are unchecked.

T1 keeps that execution model and adds what T0 lacks:

- memory safety (bounds checks, no use-after-free, no type punning, no
  writes to constant data, guaranteed stack bounds);
- a rich type system with structures, embedding, sub-typing and generics;
- multiple dispatch ("OOP" in which every argument counts);
- optional dynamic allocation with a GC, and a hard ban on it where it
  is not wanted;
- namespaces;
- predictable memory layouts so C code can read T1 objects;
- output as portable C.

The target in the slides is a 16/32-bit MCU with at most 64 kB of RAM,
256 kB of ROM, no MMU and no OS. On such a machine a null dereference or a
stack overflow is silent corruption, so recursion is banned and stacks
are sized at compile time. The design stance is "no magic": evaluation
order is source order, there are no automatic conversions, no implicit
optimisation, and no undefined behaviour.

## 2. The language

### 2.1 Execution model: interpretation, then compilation

A T1 program is a script. The engine *interprets* the source files from
the first token to the last; the source defines types and functions and
may run arbitrary code while doing so (that is how syntax extensions,
generics and constant tables are built). *Compilation* is an optional
final step: starting from some entry points (default `def::main`), the
compiler analyses everything reachable and serialises it, together with
every object reachable from it that interpretation created, which becomes
static ROM data.

The two phases have different rules. During interpretation everything is
dynamic: names are resolved when a call runs, types can be extended at
any time, and a failed call is a runtime error. Compiled code must pass a
whole-program flow analysis that proves the absence of a class of runtime
errors (see 2.8).

### 2.2 Lexing

The lexer works on bytes. Whitespace is any byte in 0x00 to 0x20;
`#` starts a comment to end of line. The single-character tokens are
`( ) [ ] { } '`. A *word* is a run of 0x21 to 0x7E bytes excluding
`()[]{}'"#` and the backquote. Words starting with a digit, or with a sign
and a digit, are number constants: decimal, `0x`, `0b`, optionally signed,
optionally suffixed with `i8 i16 i32 i64 u8 u16 u32 u64`. Without a
suffix the type is `std::int`. A word that looks like a number but does
not parse is an error, never a name. `` `c `` and `` `\n ``-style escapes
are `u8` character constants (ASCII only). `"..."` literals have C-like
escapes plus `\xHH` (a raw byte), `\uHHHH` and `\UHHHHHH` (UTF-8 encoded),
and a line-continuation escape (backslash, newline, optional indentation,
then `"`). `true` and `false` are the boolean constants. Everything else
is a *name*.

### 2.3 Names

A name containing `::` is qualified (`ns::raw`, split at the first `::`).
An unqualified name in code is looked up, in order, as a local-variable
accessor, then through the current aliases, then in the current namespace
(default `def`). `namespace foo` switches namespace and resets the aliases
to the export list of `std`. `alias` defines one alias; `import ns` copies
the current export list of `ns` into the aliases. There are no visibility
rules; exporting only documents intent. Collisions follow a small
provenance calculus: explicit aliases beat imported ones, two explicit
aliases to different targets are an error, and two imported aliases to
different targets make the name ambiguous, which is an error only when
the name is used.

### 2.4 Values and types

Every value is a reference to an instance. Booleans and integers are
formally references to immutable virtual instances; in practice they are
unboxed. There is no null: a field can be *uninitialized*, and reading it
is a runtime error. Fields of boolean and modular-integer type are never
uninitialized; they start at `false` / zero.

Basic types: `std::object` (root of sub-typing, no instances), `std::bool`,
`std::int` (checked signed integer with a target-dependent range, overflow
aborts), `std::u8..u64` and `std::i8..i64` (modular, wrap-around), and
`std::type` (the run-time representation of a type). There are no implicit
conversions; `^u8`, `^int` and friends convert explicitly.

*Structures* hold fields (references) and embedded sub-structures, plus
fixed-size arrays of either:

```
struct foo
    x   int          # field
    vx  12 u8        # embedded array of 12 u8 slots
    q   && bar       # embedded bar instance
        && qux       # extension: embeds a qux AND becomes a sub-type of qux
    b   && 5 bar     # embedded array of 5 bar instances
end
```

A structure starts *open*; elements can be added until it is *closed*,
which happens explicitly, when it is first instantiated, when an
embedding structure closes, or when compiled code uses it. Closing fixes
the layout and registers the *accessor functions*: `x` / `->x` (read /
write), `Z->x` (clear), `x?` (is initialized), `x&` (embedded reference),
`x@` / `->x@` / `Z->x@` / `x@?` (indexed), `x@&` (indexed embedded) and
`x*` (array view over an embedded array). All instance access goes
through accessors. A type `T` also defines a function `T` that pushes its
`std::type` value, and `std::new` instantiates it.

*Sub-typing* is a DAG of promises with no checking of the promises:
`bar` sub-type of `foo` only means that wherever a function dispatches on
`foo`, a `bar` is acceptable. Basic types cannot be sub-typed.
*Extension* is embedding plus sub-typing, so accessors of the extended
type work on the extension by following an embedding path. Multiple
extension is allowed; reaching the same base twice makes its accessors
ambiguous on the derived type (a runtime error, or a compile-time error
once analysed), and the programmer resolves it by defining a more precise
accessor.

*Arrays* are views: an array instance is (hidden chunk, offset, length),
like a Go slice without capacity. `(T array)` is the array-of-references
type and `(T array&)` the array-of-embedded-instances type, created on
demand by the functions `std::array` / `std::array&`, which also register
their accessors (`make`, `sub`, `subself`, `init?`, `length`, `@`, `->@`,
`Z->@`, `@?`, `@&`). `std::string` is `(std::u8 array)`. Strings are byte
arrays by convention immutable but not enforced (Pornin explicitly weighs
and rejects Rust-style borrowing for this; static instances, including
literals, are immutable in compiled code).

*Generics* are metaprogramming: `(u8 list)` is a nested-interpreter
expression that calls a function `list` on the `std::type` of `u8`, which
creates (once) and returns the type of growable byte arrays and registers
its functions. The flow analysis then makes every function "generic"
by analysing it once per call site.

### 2.5 Functions and dispatch

Functions are only ever called by name. A function is *registered* under
a name with a list of parameter types (top of stack last), and several
functions may share a name. A call looks at the run-time types of the
top stack values, keeps the registrations that match (each registered
type is a super-type of the corresponding value's type), and calls the
*most precise* one: `f` is more precise than `g` if it has at least as
many parameter types and each of `g`'s is a super-type of the
corresponding one of `f`. If no single match is more precise than all
others, the call fails. Registration types only route calls: they say
nothing about how many values the function consumes or returns.

Execution uses a data stack (values only) and per-call *activation
contexts* holding local variables and *local instances* (structures
allocated with the call, like C automatic variables). Locals live for
the whole call; there is no smaller scope.

*Immediate* functions take no parameters and run as soon as the
interpreter reads their name. All syntax beyond the lexer is immediate
functions.

### 2.6 The interpreter loop

The interpreter is always *building* a function. Building contexts nest.
Code is made of a dozen formal opcodes: `call name`, `const value`,
`getlocal`, `putlocal`, `reflocal` (and indexed variants with a run-time
bounds check), `ret`, `jump`, `jumpif`, `jumpifnot`. The loop reads a
token: a constant becomes `const`; a local accessor becomes the matching
opcode; a name is qualified, and if an immediate function has that name
it runs, otherwise a `call` is appended. An *automatic* context (the
top level, and the inside of parentheses) runs its accumulated code as
soon as it is non-empty and has no open control structure, so `if ...
then` works at top level, unlike Forth.

`( ... )` runs a nested automatic interpreter with a fresh data stack and
turns what it leaves into constants. `: name <export> <immediate> ( types
) body ;` defines a function, the parentheses being such a nested
interpreter whose result is the list of parameter types. Control flow is
Forth's control-flow stack of *origins* (unresolved forward jumps) and
*destinations* (targets of backward jumps), kept per building context:
`if`/`else`/`then`, `begin`/`again`/`while`/`repeat`, and `case`/`of`
in the kernel. Locals are declared with `{a b c}`, `->{a b c}`
(declare and pop), `local ... end` (typed, structure-like), and
accessed by `a` / `->a` / `a&` / `a@` and so on. `'name` compiles the
*interpreter action* for a name (so immediate functions can emit
immediate behaviour).

### 2.7 Errors

There are no exceptions. Any error aborts the whole *module*: T1 code is
meant to run as isolated coroutines exchanging serialized messages, and
error handling happens at module boundaries.

### 2.8 Compilation and flow analysis

The compiler builds a *call tree*, not a call graph: every call site of
every reachable function is a separate node, analysed with the abstract
stack it actually receives. Abstract values are sets of *(type,
allocation point)* pairs, where the allocation point is static (ROM),
heap, or a slot of a specific call-tree node (a local instance). Field
contents are tracked per (structure type, allocation point). Jumps merge
states, and conditional branches are independent (Java's rule for
definite assignment).

The constraints, any violation of which rejects the program:

1. the call tree is finite (no recursion; bounded nesting of the same
   function is tolerated);
2. stack depths agree at merge points;
3. booleans and each modular-integer type merge only with themselves, in
   stack slots, locals and fields (they have dedicated storage sizes);
4. no local is read while possibly uninitialized;
5. no field of a static instance is written;
6. a reference to a local instance of node N is stored only into objects
   allocated in N or a descendant of N, and is never returned from N;
7. every call resolves to exactly one most-precise function for every
   combination of types that can reach it;
8. every accessor finds its field unambiguously.

Code generation may then *merge* call-tree nodes of the same function
back together when their storage requirements agree, choosing between
code size (merge, with run-time dispatch) and speed (keep specialised).
Output is token-threaded code plus a C runtime; stack sizes come from the
analysis, which is what makes the coroutine model safe.

### 2.9 What the design gets right

- The interpretation/compilation split is unusually clean: there is one
  language, and "compile time" is just running the script. Constant
  tables, generics and DSLs need no separate macro language.
- Whole-program, per-call-site analysis removes the need for any type
  annotation and makes every function generic, at the cost of compile
  time. Banning recursion makes the call tree finite, which is what lets
  the analysis terminate.
- The allocation-point component of abstract types is a region system:
  local instances are borrows whose lifetime is a call-tree node, checked
  without annotations. T1K builds on this (see design.md).
- Embedding and views give value-type storage efficiency without value
  semantics, and predictable C layouts.
- Multiple dispatch on dynamic types only, with registration as routing,
  is simple to specify and easy to reason about.

### 2.10 Open questions in the design

- The spec never says how to declare plain sub-typing; the slides use
  `struct B <sub> A`. The bootstrap has no syntax for it at all.
- `std::int`'s range is target-dependent, and so is any constant computed
  at interpretation time. The bootstrap emits a C `#error` guard.
- Signed modular division by -1 of the minimum value: the spec promises
  "never overflow", the bootstrap traps.
- Shifts, rotations and bit counts are missing entirely.
- Per-call-site analysis can blow up exponentially (a function called
  from k sites that each call it m levels deep); the bootstrap has no
  memoisation of identical (function, entry state) nodes.
- `std::list`, maps, I/O and the GC are specified only by name.
- The dispatch semantics in compiled code needs run-time type tags on
  values whose static type set has more than one element; the layout of
  those tags is unspecified.

## 3. The bootstrap implementation

### 3.1 Structure

| File | Role |
| --- | --- |
| `T1Boot.cs` | CLI: `-c` compile, `-e` entry point, `-v`/`-vv` |
| `Lexer.cs` | tokens as C# strings (literal strings prefixed with `"`, characters with `` ` ``) |
| `Names.cs` | namespace splitting and decoration (`->x`, `x@`, ...) |
| `XValue.cs` | values: `(basicType, obj, ulong)`, with "markers" for nested stacks |
| `XType.cs` | types: state machine NAMED/OPEN/FULL/CLOSING/CLOSED, elements, closing, extension paths, accessor registration, array types |
| `XObject*.cs`, `XArray.cs`, `XBuffer.cs` | instances, array views, typed backing buffers |
| `Function.cs` | registrations, precision order (`Compare`), lookup and static resolution |
| `FunctionBuilder.cs` | building contexts, control-flow stack, local accessors (and "containers" for locals of automatic contexts) |
| `Opcode.cs`, `CPU.cs` | the opcodes, the virtual CPU (data stack, frames) |
| `Interpreter.cs` | the interpreter loop and the interpreter-facing natives |
| `Kernel.cs` | about 300 natives: stack words, arithmetic for every integer type, conversions, accessors |
| `kern.t1` | the kernel in T1: `case`, `(`, `struct`, `local`, type parsing |
| `CCType.cs`, `CCStack.cs`, `CCLocals.cs`, `CCStruct.cs`, `CCNode.cs` | the flow analysis |
| `GStack.cs`, `Dispatcher.cs`, `Generator.cs`, `GAlign.cs`, `CCValues.cs` | code generation: dispatch trees, function merging, layouts, static data |
| `ZInt.cs` | arbitrary precision integers, used only to parse literals |

### 3.2 Notable implementation ideas

- **The interpreter runs on the CPU.** An interpreter level is an opcode
  (`OpcodeSpecial` wrapping `InterpreterStep.Run`) followed by a jump back
  to it, executed as an ordinary frame. Immediate functions written in T1
  are therefore ordinary calls that push frames on the same CPU, and
  "continue after the nested interpreter returns" is a frame whose code
  is `[special(continuation), ret]`. T1K keeps this design and makes the
  continuations first-order data, so the whole interpreter is a single
  pure transition system.
- Locals of automatic contexts cannot live in a frame (each statement is
  a separate function), so they are *containers* captured by special
  opcodes and persist for the life of the context.
- Nested interpreters share the data stack and separate themselves with a
  marker value.
- Registration types double as the write filter of `->x`: the write
  accessor is registered with `(fieldtype owner)`, so dispatch rejects a
  badly typed write without a separate check.
- The analysis is a worklist over nodes. A node is re-walked whenever the
  stack or locals merged into it grow; call nodes enumerate every
  combination of possible stack types (`ComboEnumerator`) and resolve
  each statically.
- Code generation re-merges call-tree nodes per function when the frame
  layouts and call targets agree (`GFunctionInterpreted.Merge`), and
  builds per-call dispatch trees over the remaining type uncertainty
  (`Dispatcher`).

### 3.3 Status

Interpretation and analysis mostly work; function merging and static
data emission exist; the threaded-code generator is `NYI` throughout
(`Generator.cs`: every `GOp` except jumps throws on `UpdateLength`/`ToC`),
there is no C runtime, no object layout descriptors for a GC, no GC, no
`x*` accessors (all `// FIXME`), no lists, maps or file I/O.

## 4. Defects found in the bootstrap

Line numbers are from the 2019 initial commit. Each is either fixed in
T1K's port or made moot by a different design; the T1K test suite has a
regression test for each behavioural one.

### Lexing and literals

1. `Lexer.cs:255` reads `\U` with four hex digits; the spec says six.
2. `Lexer.cs:212` builds literal strings as UTF-16 and they are later
   re-encoded as UTF-8 (`XValue(string)`), so `"\xff"` becomes the two
   bytes C3 BF instead of the byte FF that the spec promises, and
   characters above U+FFFF are truncated by `(char)x`.
3. `Lexer.cs:147` checks `x > 0xDFFF` where it means `y`, so unmatched
   surrogates are not detected.
4. Character constants accept any code point in the lexer and 0x7F in
   `ParseConst`; the spec allows 0 to 126.
5. Integer suffixes are accepted in upper case (`U8`), which the spec
   does not list.

### Names

6. `Interpreter.cs:91`: redefining an explicit alias identically compares
   the old destination with the *raw* name, so it errors instead of being
   a no-op.
7. `Interpreter.cs:168`: an ambiguous alias (two imports colliding) has a
   null destination, which `CompleteName` returns instead of raising the
   error the spec requires; the failure surfaces later as a null
   dereference.

### Run-time semantics

8. `XArray.cs:54` tests whether the *array* type is restricted instead of
   its element type, so every array gets a generic buffer: a fresh `(u8
   array)` reads as uninitialized instead of zero.
9. `XArray.cs:132` ignores the view offset when testing element
   initialization, so `@?` is wrong on sub-views.
10. `XType.cs:246` registers `std::Z->@` with the *write* accessor, so
    clearing a slot pops a third value and stores it.
11. `Kernel.cs:4614` and its siblings: `and`, `or`, `xor`, `eqv`, `not` on
    `std::int` push a C# `int`, which converts implicitly to `std::i32`,
    so bitwise operations on `int` change the type of the result.
12. `Kernel.cs:2698` and siblings: signed modular `/` and `%` trap on
    `MIN / -1`, contradicting the wrap-around rule. T1K wraps (`MIN / -1 =
    MIN`, remainder 0), as Java does.
13. `Interpreter.cs:495`: `run-interpreter` pops its end token and then
    ignores it, always stopping at `)`.

### Flow analysis

14. `CCStruct.cs:66`: `Merge` computes the merged field type and never
    stores it, and no accessor node ever calls `Register`, so field types
    are never tracked. A read of a reference-typed field yields no type,
    the node after it never receives a stack, and everything after it is
    treated as unreachable, so the analysis accepts whatever follows.
15. `CCStruct.cs:74`: the escape check runs only when the *container* is a
    local instance; storing a reference to a local instance into a heap
    or static object is accepted, which is exactly the escape the analysis
    exists to prevent.
16. Writes to static (constant) instances are never rejected, although
    the spec lists it as a constraint.
17. `CCLocals.cs:43`: writing one element of a local array strongly
    updates the single coalesced slot for the whole array, so after `x@`
    is written at index 0, reading index 1 passes the uninitialized-local
    check and fails at run time.
18. `CCNode.cs` `CCNodeNativeArrayMakeRef/MakeEmbed` pop the array and the
    length and push nothing, while the run-time `make` pushes the array
    back, so the abstract and concrete stacks disagree after `make`.
19. `CCType.cs:337` formats `"expecting {0}, but may get:"` without an
    argument, so every type mismatch report throws `FormatException`
    instead of printing the error.

### Code generation

20. `Dispatcher.cs:91`: when the first call site examined has a restricted
    type at the inspected depth, the empty accumulated set never equals it,
    so any dispatch that has to look at a restricted-type slot fails
    spuriously. Unsolvable children are not detected either.
21. `Generator.cs:717`: `GOpCall` never stores its function name.
22. `XTypeSet.Intersect` (`XType.cs:1433`) computes a set difference
    (unused, but wrong).

### Missing

`x*` accessors, the threaded-code generator, the runtime, GC layout
descriptors, sub-typing syntax, shifts and bit operations, I/O beyond
`print`/`println`, growable lists and maps.
