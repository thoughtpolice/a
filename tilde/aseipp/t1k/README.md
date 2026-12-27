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
- [docs/vm.md](docs/vm.md): the threaded VM's instructions and its host
  interface.
- [docs/selfhost.md](docs/selfhost.md): the plan for the self-hosted
  compiler.
- [kern.t1](kern.t1): the kernel, in T1K: every word a program sees, with
  its documentation.

## Using it

```
buck2 build depot-tilde//aseipp/t1k:t1k
t1k --kernel tilde/aseipp/t1k/kern.t1 program.t1
```

`t1k` finds the kernel through `--kernel`, `$T1K_KERNEL`, or beside the
executable. `--int-bits N` sets the width of `std::int` (default 32).
`--analyze NAME` runs the compiler's flow analysis from the function NAME
after interpretation, and `--no-heap` analyses for a target without a
heap. The examples start with [examples/hello.t1](examples/hello.t1).

```
t1k --target p64 --compile main --main -o ring.c examples/ring.t1
cc -std=c11 -I runtime ring.c runtime/t1k.c -o ring && ./ring
```

compiles `main` to C, here with a `main` function that runs it on standard
input and output. `--target` sets the pointer size and alignments, which
must be the C compiler's (static assertions check them); `--header` and
`--prefix` give the interface a C host uses to drive the coroutine itself,
as [examples/sensor-host.c](examples/sensor-host.c) does.

Tests:

```
buck2 test depot-tilde//aseipp/t1k/...
```

runs the Lean unit tests (`Tests/`, checked while elaborating), the
conformance suite (`conformance/`, programs run by `t1k` with their expected
output), the same programs compiled for the VM where they can be (the
`vm-*` ones and the examples, whose output must be the interpreter's), the
programs that allocate again under AddressSanitizer (which also traps on
any use of what the collector freed), and the embedding example.

## Status

| Part | State |
| --- | --- |
| Lexer, literals, names | done |
| Values and arithmetic (`int` checked at the target's width, modular types as bit vectors) | done |
| Types: structures, embedding, extension, arrays as views, sub-typing | done |
| Multiple dispatch | done |
| Interpreter (a pure transition system), native kernel, `kern.t1` with lists | done |
| Flow analysis: dispatch, initialization, regions and escapes, read-only constants, exclusivity (`t1k --analyze main`) | done |
| Threaded VM: C runtime, run-time dispatch, static data, ports, `extern`, the heap and a precise collector | done |
| Direct C back end | next |
| Formal semantics: first theorems (`T1k/Semantics/`); denotation and adequacy | started |
| Self-hosted compiler | planned |

## Layout

| Path | Contents |
| --- | --- |
| `T1k/` | the Lean implementation, one module per concern (see design.md, section 2.2) |
| `runtime/t1k.h` | the VM's C runtime, which every compiled program includes |
| `runtime/t1k.c` | the heap and its collector, for programs that allocate |
| `Main.lean` | the `t1k` command |
| `kern.t1` | the kernel |
| `Tests/` | Lean unit tests |
| `conformance/` | T1K programs and their expected output |
| `examples/` | commented example programs, also checked by the conformance test |
| `docs/` | design documents |

Parts of T1K are derived from the T1 bootstrap and kernel, © 2019 Thomas
Pornin, under the MIT license ([LICENSE-T1.md](LICENSE-T1.md)); the rest is
Apache-2.0.

[T1]: https://t1lang.github.io/
