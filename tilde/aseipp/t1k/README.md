<!-- SPDX-FileCopyrightText: © 2026 Austin Seipp -->
<!-- SPDX-License-Identifier: Apache-2.0 -->

# T1K

T1K ("T1000") is an implementation of [T1], Thomas Pornin's language for
small embedded systems: a Forth-like, statically analysed, memory-safe
language whose compiled code runs as a coroutine with stack bounds proved at
compile time, with no heap required. T1 was specified in 2019 and never
finished; T1K picks it up.

```
struct point
    x int
    y int
end

: norm2 (point)
    ->{ p }
    p x p x *  p y p y *  + ;

point new ->{ p }
3 p ->x  4 p ->y
p norm2 println          # 25
```

A T1K program is a script: interpreting it defines types and functions, and
may run arbitrary code while doing so, which is how syntax, generics and
constant tables are built. Compiling it analyses everything reachable from
the entry points and emits C for a small threaded VM: a coroutine whose
memory is one context of fixed size, which suspends when it waits for
input or output and resumes where it stopped.

## Documents

- [docs/t1-review.md](docs/t1-review.md): what T1 is, and a review of the
  C# bootstrap with the defects found in it.
- [docs/design.md](docs/design.md): T1K's design, the decisions made, how
  it departs from T1, the memory model (regions and exclusivity), the plan
  for its formal semantics and code generation.
- [docs/kernel-abi.md](docs/kernel-abi.md): the natives the kernel is built
  on, the contract between the implementations.
- [docs/kernel-review.md](docs/kernel-review.md): whether the kernel can be
  simpler, natives and kernel both.
- [docs/vm.md](docs/vm.md): the threaded VM's instructions and its host
  interface.
- [docs/selfhost.md](docs/selfhost.md): the plan for the self-hosted
  compiler, in [comp](comp).
- [docs/bootstrap.md](docs/bootstrap.md): what stands between T1K and a
  compiler bootstrapped by interpretation alone, and the plans to remove
  it.
- [docs/system.md](docs/system.md): where comp is going: a live,
  image-based system on a compiled core, built by itself.
- [docs/dumps.md](docs/dumps.md): the canonical forms of tokens, code and
  the analysis that implementations are compared on.
- [kernel/](kernel): the kernel, in T1K: every word a program
  sees, with its documentation.

## Using it

```
buck2 run depot-tilde//aseipp/t1k/spec -- program.t1
```

`spec`, the spec package's default target (`:t1k` at the top is an alias of
it), runs the specification, with the kernel and runtime. Built on its own
(`spec:t1k-bin`), `t1k` finds the kernel through `--kernel`, `$T1K_KERNEL`, or
beside the executable (a directory, whose `.t1` files it interprets in the
order of their names), and the runtime through `--runtime`, `$T1K_RUNTIME`,
or in `rt/` beside the kernel. `--int-bits N` sets the width of `std::int` (default 32).
`--analyze NAME` runs the compiler's flow analysis from the function NAME
after interpretation, and `--no-heap` analyses for a target without a
heap. The examples start with [tests/basics/hello.t1](tests/basics/hello.t1).

Compiling works like a C compiler, `-o` choosing what to write by its
extension:

```
t1k -o wordfreq tests/basics/wordfreq.t1    # an executable
./wordfreq < tests/basics/wordfreq.in

t1k -o wordfreq.c tests/basics/wordfreq.t1  # one C file, standalone
cc wordfreq.c -o wordfreq                   # nothing else to compile

t1k -c -o sensor.o --header sensor.h tests/basics/sensor.t1   # no main
cc host.c sensor.o -o host                  # a C program that drives it
```

The entry point is the one the script names (it ends with `start main`,
which runs `main` when the script is only interpreted), or `--compile`'s.
Every C file holds the runtime (`rt/t1k.h`, `vm.c`, and for a program
that allocates, the collectors `gc_portable.c` and `gc_c4.c`), all of it
static, so it needs nothing else and links with anything; objects and
executables come from it through the C compiler (`--cc`, else `$CC`, else
`cc`). Without `-c`, the program has a `main` that runs it on standard
input and output; with it, `--header` and `--prefix` give the interface a
C host uses to drive the coroutine itself, as
[tests/basics/sensor-host.c](tests/basics/sensor-host.c) does. The target is this
machine unless `--target` names another (its pointer size and alignments
must be the C compiler's, which static assertions check).

The examples, in [tests/basics](tests/basics/), run both ways, with the
same output:

| Example | |
| --- | --- |
| [hello](tests/basics/hello.t1), [shapes](tests/basics/shapes.t1), [syntax](tests/basics/syntax.t1) | first steps, multiple dispatch, new syntax from the kernel's words |
| [ring](tests/basics/ring.t1), [checksum](tests/basics/checksum.t1) | no heap: a ring buffer in a local instance, Fletcher-16 |
| [wordfreq](tests/basics/wordfreq.t1) | counts the words of its input: buffers, a hash map, sorting by a `<` of its own |
| [jsonfmt](tests/basics/jsonfmt.t1) | a streaming JSON formatter that never holds the document: a coroutine over its input |
| [routes](tests/basics/routes.t1) | shortest routes by Dijkstra's algorithm: structures embedding lists, a hash map, a binary heap |
| [sensor](tests/basics/sensor.t1) | a coroutine embedded in a C program ([sensor-host.c](tests/basics/sensor-host.c)), with `extern` |

[tests/bench/search.t1](tests/bench/search.t1) is a larger program,
written to measure the implementation: a line searcher in the manner of
grep and ripgrep, with its own regular expression engine (a Pike VM),
Boyer-Moore-Horspool for fixed strings, globs, file types, and ripgrep's
output formats, over a source tree held in memory. Its test input covers
each option; on real text it agrees with ripgrep.

Tests:

```
buck2 test depot-tilde//aseipp/t1k/...
```

runs the shared tests with spec (`:spec-tests`): the programs in
[tests/](tests/README.md), the examples and benchmarks among them, each a
lit test whose `RUN:` lines run it with `t1k`, interpreted and, where it can
be, compiled to an executable by `t1k -o` (also with AddressSanitizer,
which traps on any use of what the collector freed, for those that
allocate), and whose FileCheck directives give its output. It also runs
spec's Lean unit tests (`spec/Tests/`, checked while elaborating), for
what no program can observe, and comp's stage 0.

## Status

| Part | State |
| --- | --- |
| Lexer, literals, names | done |
| Values and arithmetic (`int` checked at the target's width, modular types as bit vectors) | done |
| Types: structures, embedding, extension, arrays as views, sub-typing | done |
| Multiple dispatch | done |
| Interpreter (a pure transition system), native kernel, the kernel's T1K with lists, byte buffers, hash and sorted maps, sorting, formatting | done |
| Flow analysis: dispatch, initialization, regions and escapes, read-only constants, exclusivity (`t1k --analyze main`) | done |
| Threaded VM: C runtime, run-time dispatch, static data, ports, `extern`, the heap and a precise collector | done |
| Direct C back end | next |
| Formal semantics: first theorems (`spec/T1k/Semantics/`); denotation and adequacy | started |
| Self-hosted compiler (`comp/`): the interpreter, which passes the suite and dumps the same tokens and code as spec | started |
| Differential fuzzer (`fuzz/`) | started |

## Layout

T1K has two implementations, which run the same kernel and runtime and
must agree on every program: spec, in Lean, and comp, the self-hosted
compiler. Everything else here is shared by both.

| Path | Contents |
| --- | --- |
| `spec/` | the Lean implementation: `T1k/`, one module per concern (see design.md, section 2.2); `Main.lean`, the `t1k` command; `Tests/`, its unit tests |
| `comp/` | the self-hosted compiler, `t1kc`, compiled by spec: it interprets so far, and passes the suite as an implementation that can run (see its README) |
| `fuzz/` | the differential fuzzer: a generator of programs, in T1K, and a harness comparing the implementations on them (see its README) |
| `kernel/` | the kernel, which both implementations run before every program, in T1K: its files are interpreted in the order of their names (see its README) |
| `rt/` | the C runtime, which t1k makes part of every C file it writes: `t1k.h` (types and host interface), `gc_portable.c` (the collector of a region a host gives: generational, needing nothing of the system), `gc_c4.c` (the concurrent collector of the system's memory, on Linux: [docs/gc.md](docs/gc.md)), `vm.c` (the VM loop); it moves under `comp/` once comp compiles itself |
| `tests/` | the tests both implementations must pass, T1K programs with their expected output; among them `basics/`, the commented examples, and `bench/`, programs that measure the implementation |
| `docs/` | design documents |

Parts of T1K are derived from the T1 bootstrap and kernel, © 2019 Thomas
Pornin, under the MIT license ([LICENSE-T1.md](LICENSE-T1.md)); the rest is
Apache-2.0.

[T1]: https://t1lang.github.io/
