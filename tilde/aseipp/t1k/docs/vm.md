<!-- SPDX-FileCopyrightText: © 2026 Austin Seipp -->
<!-- SPDX-License-Identifier: Apache-2.0 -->

# The threaded VM

The instruction set of T1K's first back end, the contract between the
compilers (`spec/T1k/Gen/`, and later `t1kc`) and the C runtime
(`rt/t1k.h`). The design is in [design.md](design.md), section 6.

## Encoding

An instruction is an opcode byte followed by its operands, each an
unsigned varint: 7-bit groups, most significant first, all but the last
with the high bit set. Literal values and jump displacements are signed and
zigzag-encoded (0, −1, 1, −2, ... as 0, 1, 2, 3, ...). A displacement is
relative to the end of its instruction.

Opcode numbers are per program: the generated C defines `T1K_OP_name` for
each opcode the program uses, numbered from 0 in the order of the table
below, and the runtime compiles only those instructions.

## Running

Each instruction is a C function of the runtime, `t1k_op_name`, which
runs it and ends by calling the function of the next instruction through
`t1k_ops`, the table by opcode that the generated C holds for the
instructions the program uses. Those calls are tail calls, which
`__attribute__((musttail))` guarantees (clang 13, GCC 15 and later): the C
stack never grows, every instruction has an indirect jump of its own, which
branch prediction tells apart, and what each needs stays in registers, the
instruction pointer and the stacks, as the functions' arguments
([Haberman](https://blog.reverberate.org/2021/04/21/musttail-efficient-interpreters.html)).
`vm->pc` is written only when the program stops: when it suspends, at the
instruction to run when it resumes (the same one, for an instruction that
cannot proceed); when it fails, at the instruction that failed. A C
compiler without `musttail` gets the same functions, each returning to a
loop that calls the next.

## State

- the **object stack** of references, and the **word stack** of 32-bit
  cells: a 64-bit value takes two cells, any other restricted value one
  (zero-extended, or sign-extended for signed types and `int`);
- the **return stack** of return addresses and frame pointers, and the
  **frame stack**: each compiled function's frame is a fixed block,
  zeroed on entry, after which the headers of its local instances are
  written;
- the input and output ports, and the pending output of `print`.

## Operands

- `s`, a **storage class**: 0 to 7 for `u8` `u16` `u32` `u64` `i8` `i16`
  `i32` `i64`, 8 for `bool`, 9 for `int`, 10 for references. A value of
  class 10 is on the object stack, any other on the word stack.
- `k`, a **modular type**: 0 to 7 as above.
- `off`, a byte offset; `n`, an element count; `size`, an element size.
- `t`, a type, by its index in the program's descriptor table; `f`, a
  function, by its index in the function table; `c`, an index in the
  constant table (static objects and descriptors).
- `op`, an operation, by constructor order: for `IBIN` and `WBIN`, `+` `-`
  `*` `/` `%` `and` `or` `xor` `eqv` `min` `max`; for `IUN` and `WUN`, `neg`
  `++` `--` `not`; for `ICMP` and `WCMP`, `<` `<=` `>` `>=`; for `ISHIFT` and
  `WSHIFT`, `<<` `>>` `rotl` `rotr`; for `WCOUNT`, `popcount` `clz` `ctz`;
  for `BOOL`, `not` `and` `or` `xor` `eqv`.

## Instructions

Stack effects are written as in T1K, `( before -- after )`, top last, with
values of both stacks in one picture: `i` is an `int` index, `o` an object,
`a` an array instance, `v` a value of the instruction's class `s`.

| Opcode | Operands | Effect |
| --- | --- | --- |
| `OPERM` | `n m p1 ... pm` | pops `n` references, then pushes the `m` popped ones numbered `p1` ... `pm` (0 is the deepest) |
| `WPERM` | `n m p1 ... pm` | the same, on word cells |
| `CONST` | `c` | `( -- o )` constant `c` |
| `LIT` | `z` | `( -- x )` a one-cell value, whose 32 bits read as a signed number are `z` |
| `LIT2` | `z` | `( -- x )` a two-cell value, whose 64 bits read as a signed number are `z` |
| `LGET` | `s off` | `( -- v )` the local at frame offset `off` |
| `LPUT` | `s off` | `( v -- )` |
| `LREF` | `off` | `( -- o )` the address of a local instance or local array |
| `FGET` | `s off` | `( o -- v )` the field at offset `off`; an uninitialized reference aborts |
| `FPUT` | `s off` | `( v o -- )` |
| `FCLR` | `s off` | `( o -- )` back to zero, false or uninitialized |
| `FTEST` | `off` | `( o -- bool )` whether a reference field is initialized |
| `EREF` | `off` | `( o -- o' )` the embedded instance at `off` |
| `COPY` | `size` | `( o o' -- )` copies the elements of `o'` over those of `o`, both instances of `size` bytes: everything after the header |
| `XGET` | `s off n` | `( i o -- v )` element `i` of the `n` at `off`; aborts unless `0 <= i < n`, and on an uninitialized reference |
| `XPUT` | `s off n` | `( v i o -- )` |
| `XCLR` | `s off n` | `( i o -- )` |
| `XTEST` | `s off n` | `( i o -- bool )` whether element `i` is initialized (always, for restricted classes) |
| `XREF` | `size off n` | `( i o -- o' )` the embedded instance `i` |
| `XVIEW` | `size off n` | `( a o -- )` makes `a` a view of the `n` elements at `off` |
| `AGET` | `s` | `( i a -- v )` aborts if `a` is uninitialized, `i` out of bounds, or the element an uninitialized reference |
| `APUT` | `s` | `( v i a -- )` |
| `ACLR` | `s` | `( i a -- )` |
| `ATEST` | `s` | `( i a -- bool )` |
| `AREF` | `size` | `( i a -- o )` |
| `ALEN` | | `( a -- i )` aborts if `a` is uninitialized |
| `AINIT` | | `( a -- bool )` |
| `ASUB` | `size` | `( off len a b -- )` makes `b` a view of elements `off` to `off+len` of `a` |
| `ACOPY` | `size` | `( a b -- )` copies the first elements of `a` over those of `b`, as many as the shorter has (`memmove`) |
| `NEW` | | `( t -- o )` a new instance of the type, on the heap: a structure with its fields at zero, false or uninitialized, or an uninitialized array view |
| `AMAKE` | | `( n a -- a )` points `a` to `n` new elements on the heap; aborts if `n` is negative |
| `NEWIN` | | `( t r -- o )` as `NEW`, in the arena `r`; aborts if it has no room |
| `MAKEIN` | | `( n a r -- a )` as `AMAKE`, in the arena `r` |
| `SCAT` | | `( s s' -- s'' )` a new string, the concatenation |
| `TOSTR` | `s` | `( v -- string )` a new string, what `PRINT` writes |
| `IBIN` | `op` | `( x y -- z )` on `int`; aborts on overflow and division by zero |
| `IUN` | `op` | `( x -- y )` |
| `ICMP` | `op` | `( x y -- bool )` |
| `ISHIFT` | `op` | `( x n -- y )` `<<` and `>>` only |
| `IDIVMOD` | | `( x y -- q r )` |
| `WBIN` | `k op` | `( x y -- z )` modulo 2^width; division by zero aborts |
| `WUN` | `k op` | `( x -- y )` |
| `WCMP` | `k op` | `( x y -- bool )` |
| `WSHIFT` | `k op` | `( x n -- y )` `n` is an `int` |
| `WCOUNT` | `k op` | `( x -- n )` |
| `WDIVMOD` | `k` | `( x y -- q r )` |
| `MULX` | `k` | `( x y -- z )` the product in the type of twice the width |
| `MULHL` | `k` | `( x y -- hi lo )` |
| `CONV` | `s s'` | `( x -- y )` between integer classes, as `^T`; to `int`, aborts if out of range |
| `EQ` | `s` | `( v v -- bool )` same value, or same reference |
| `BOOL` | `op` | on booleans |
| `JMP` | `d` | jumps by `d` |
| `JZ` | `d` | `( bool -- )` jumps if false |
| `JNZ` | `d` | `( bool -- )` jumps if true |
| `CALL` | `f` | calls function `f` |
| `RET` | | returns; from the entry point, ends the program |
| `TCASE` | `depth n t1 d1 ... tn dn` | jumps by `dj` when the reference `depth` entries below the top of the object stack has type `tj` |
| `TYPEOF` | | `( o -- t )` the descriptor of an object |
| `SUBTYPE` | | `( t t' -- bool )` |
| `PRINT` | `s` | `( v -- )` writes a value as `print` does |
| `PRINTLN` | `s` | `( v -- )` then a newline |
| `FAIL` | | `( string -- )` aborts with the message |
| `TRAP` | | aborts: where the analysis found that execution cannot go on, which reaching would be a compiler bug |
| `READB` | | `( -- u8 )` the next input byte; suspends while there is none, aborts once the input has ended |
| `EOF` | | `( -- bool )` whether the input has ended; suspends while there is no input and it has not |
| `WRITEB` | | `( u8 -- )` suspends while the output is full |
| `YIELD` | | suspends |
| `EXTERN` | `e` | calls C function `e` |
| `WRITEEB` | | `( u8 -- )` writes to the error port; suspends while it is full, drops the byte if the host gave none |
| `EXIT` | | `( int -- )` ends the program (`T1K_DONE`) with a status from 0 to 255, else aborts |

An instruction that suspends leaves the machine as it found it, and runs
again when the host resumes.

## The host interface

`rt/t1k.h` declares it. Every C file t1k writes holds that, `rt/vm.c`
and, for a program that allocates, the collectors (`rt/gc_portable.c`
and `rt/gc_c4.c`), all static. A program compiled with the prefix
`prog` exports one thing, its descriptor `prog_program`, and its header
(`--header`, for a host in another C file) adds three types: the
context `prog_ctx`, all the memory the program needs but its heap, which
starts with a `t1k_vm`; `prog_externs`, the C functions it calls; and the
indices of its entry points, `PROG_ENTRY_NAME`. Every call takes the
machine (`&ctx.vm`) and goes through the descriptor, so that one host
can run any number of programs, of any kind, the same way, each in a
context of its own; the header's `#if T1K_ABI` and `t1k_init` check that
they were compiled with the same runtime.

```c
static prog_ctx ctx;                          /* or program->ctx_size bytes */
static const prog_externs ext = { .tick = my_tick };
t1k_config c = { .user = me, .externs = &ext,
                 .heap = { .kind = T1K_HEAP_SYSTEM } };

t1k_init(&ctx.vm, &prog_program, &c);         /* once: user, externs, heap */
t1k_start(&ctx.vm, PROG_ENTRY_MAIN);          /* as often as the host likes */
t1k_output(&ctx.vm, out, sizeof out);
switch (t1k_run(&ctx.vm)) { ... }              /* T1K_DONE, T1K_YIELD, T1K_ERROR */
t1k_fini(&ctx.vm);                            /* the heap ends */
```

Nothing is hidden: the runtime reads no environment and keeps no global
state, and everything it chooses by itself, the host may choose instead.

| Call | |
| --- | --- |
| `t1k_init(vm, program, &config)` | makes the context `program`'s, whatever it held (it need not be zeroed), with what the host chooses once: `.user`, a pointer passed to every extern; `.externs`, its `prog_externs` (below); `.heap` (below). A null `config` chooses nothing. Returns `T1K_OK`, or why not: `T1K_HEAP_UNAVAILABLE`, `T1K_HEAP_TOO_SMALL`, `T1K_BAD_ABI` |
| `t1k_start(vm, entry)` | makes the program ready to run the entry point `entry` from the start: an index in `program->entries`, `PROG_ENTRY_NAME` or `t1k_entry(program, "name")`. It resets the machine (stacks, status, exit status, error, steps, a pending interrupt) and nothing the host set (ports, budget, heap). Returns `T1K_OK`, `T1K_BAD_ENTRY`, or `T1K_BAD_STATE` after `t1k_fini` |
| `t1k_run(vm)` | runs until the program ends (`T1K_DONE`), fails (`T1K_ERROR`) or suspends (`T1K_YIELD`). Before `t1k_start`, or after `t1k_fini`, it fails with `T1K_ERR_STATE` |
| `t1k_wait(vm)` | after `T1K_YIELD`, why: `T1K_WAIT_INPUT`, `T1K_WAIT_OUTPUT` (either output port is full), `T1K_WAIT_YIELD` (`yield`), `T1K_WAIT_INTERRUPT`, `T1K_WAIT_BUDGET` |
| `t1k_input(vm, buf, len)` | the bytes `read-byte` reads next; the buffer must stay until they are read |
| `t1k_input_end(vm)` | no more input: `eof?` becomes true once the input is read |
| `t1k_output(vm, buf, cap)` | where output goes next; `t1k_output_len` says how much was written |
| `t1k_error_output(vm, buf, cap)` | the same for the error port (`write-error-byte`), which the hosted `main` writes to standard error; with none, what goes there is dropped |
| `t1k_budget(vm, steps)` | the most steps each run takes before it yields with `T1K_WAIT_BUDGET` (0: no limit). A step is a call or a backward jump, of which every loop takes one per turn, so that a budget bounds any run. A program takes the same steps whatever its budget, and does the same: only where it stops changes |
| `t1k_steps(vm)` | the steps it has taken since it started |
| `t1k_interrupt(vm)` | from any thread, or a signal handler: the program stops at its next step, and `t1k_run` returns `T1K_YIELD` with `T1K_WAIT_INTERRUPT`; if it is not running, at its next run's first step |
| `t1k_exit_status(vm)` | after `T1K_DONE`: the status the program gave `exit`, else 0; the hosted `main` exits with it |
| `t1k_error_code(vm)`, `t1k_error(vm)` | after `T1K_ERROR`: why (`T1K_ERR_FAIL`, its own `fail`; `T1K_ERR_BOUNDS`, `T1K_ERR_UNINIT`, `T1K_ERR_ARITH`, `T1K_ERR_LENGTH`, `T1K_ERR_CASE`, `T1K_ERR_ARENA`, `T1K_ERR_MEMORY`, `T1K_ERR_NO_HEAP`, `T1K_ERR_INPUT`, `T1K_ERR_EXIT`, `T1K_ERR_EXTERN`, `T1K_ERR_BUG`, `T1K_ERR_STATE`), and the message, the interpreter's for the same failure (the C file's `t1k_notes` say, by offset, what each instruction that may read a missing reference reads) |
| `t1k_error_function(vm)`, `t1k_error_offset(vm)` | where it failed: the function's name, and the offset in the bytecode of the instruction, which the C file's listing shows |
| `t1k_stats(vm, &stats)` | what the heap has been through (`t1k_heap_stats`: collections and how many of the young generation alone, bytes live, in use and moved, the limit, pauses and their time, stalls, the collector's threads, and what the concurrent collector found the system allows: memory, processors, the address space it reserved) |
| `t1k_fini(vm)` | ends the heap: the concurrent collector's threads end and its memory goes back, and the host has its region back. The context may be initialized again, for this program or another |

The heap (`t1k_heap_config`) is one of:

- `T1K_HEAP_NONE`: none, which a program that never allocates may have;
  one that does fails when it allocates, with `T1K_ERR_NO_HEAP`.
- `T1K_HEAP_REGION`: a region of memory the host gives, `.buf` and
  `.size`, which the portable collector manages until `t1k_fini`.
  `.flags` `T1K_HEAP_ZEROED` says it is zero already, as from `calloc`,
  which spares clearing the collector's tables, some 5% of it.
- `T1K_HEAP_SYSTEM`: the system's memory, which the concurrent collector
  maps (Linux), with each choice 0 for what the system allows: `.limit`,
  the most bytes it may hold (seven eighths of the memory the process may
  use, from its cgroup); `.reserve`, the address space it reserves (eight
  times that memory, 64 GiB to 64 TiB, and twice the limit at least);
  `.workers`, its threads (a quarter of the processors the process may
  use, 1 to 16); `.mode`, when it moves objects (`T1K_HEAP_CONCURRENT`, or
  for tests `T1K_HEAP_MARKING` or `T1K_HEAP_STOPPED`).

For tests, with either collector, `.flags` `T1K_HEAP_VERIFY` checks the
heap after every collection, and `.stress` collects every so many
allocations.

A failed program stays failed until it is started again. With the
portable collector, nothing in the runtime allocates or calls the C
library beyond `memcpy`, `memset` and `strlen`.

The `main` of a program compiled without `-c` is a host like any other:
it runs the first entry point with standard input and output as its
ports, and gives a program that allocates the system's memory with the
concurrent collector on Linux, else a region of the C library's. It, and
nothing else, reads the environment, for tests: `T1K_GC_MODE=portable`
asks for the region (of `T1K_GC_LIMIT` bytes, or 256 MiB), `marking` or
`stopped` for those modes; `T1K_GC_LIMIT` is the system heap's limit;
`T1K_GC_STRESS=N` collects every N allocations and checks the heap, as
`T1K_GC_VERIFY` does; with `T1K_STATS`, it reports on the heap when the
program ends.

An `extern` function is a field of `prog_externs`, named by its C name.
It receives the user pointer, then its parameters in order: `uint8_t`
for `bool`, the `intN_t` of the target's `int` width for `int`, the
exact-width types for the modular ones, and `void *` for a reference (a
structure as laid out in the generated C, an array as a `t1k_array`). It
returns its result, or `void` without one, or stores several through
pointers after the parameters. One the host leaves null, or every one
without `.externs`, fails the program when it calls it
(`T1K_ERR_EXTERN`). It runs while the program runs: it must not block,
and may interrupt the program (`t1k_interrupt`, with the machine as the
user pointer, say), which then stops when the function returns.

[tests/vm/host.t1](../tests/vm/host.t1) links two programs into one host
and drives them through all of it: entry points by name, budgets,
interrupts (from an extern, before a run, from another thread), failures
and their codes, and the states before `t1k_start` and after `t1k_fini`;
[tests/basics/sensor.t1](../tests/basics/sensor.t1) is a host with
externs.

## The compiled code

What t1k writes for a program is data for the runtime, in one order
(`rt/vm.c` lists it): the configuration, every macro the runtime reads
(`T1K_RUNTIME`, `T1K_INT_BITS`, `T1K_STRING_TYPE`, and `T1K_ALLOCATES`,
`T1K_HOSTED` and `T1K_C4` where they apply; defining `T1K_NO_C4` when
compiling the file leaves the concurrent collector out); the runtime's
`t1k.h` and collectors; the opcodes it uses (`T1K_OP_name`); its tables
(the bytecode `t1k_code`, `t1k_notes`, the functions `t1k_fns`, the type
descriptors `t1k_types`, its static objects, `t1k_consts`, its entry
points `t1k_entries`, and `t1k_ops`); `vm.c`; then what the host sees:
the context, the externs and the function that calls them
(`t1k_extern_call`), the names of its entry points, externs and
functions, and its descriptor.

## The heap

A program that allocates (`NEW`, `AMAKE`, `SCAT`, `TOSTR`) has the heap
its host chose ([gc.md](gc.md) describes both collectors):

- **A region the host gives**, managed by the portable collector
  (`rt/gc_portable.c`), which needs nothing of the system, no threads and
  no C library, and runs in the allocation that needs it: generational, a
  copying young generation and an old one compacted by sliding, as Java's
  serial collector.
- **The system's memory**, managed by the concurrent collector
  (`rt/gc_c4.c`, Linux): regions of address space it maps, sized from the
  cgroup, marked and compacted by threads of its own while the program
  runs, with pauses of well under a millisecond.

Both are precise, and both move objects:

- **Blocks.** A block is a 16-byte header (its size in granules of 8
  bytes, its flags and element count, and its descriptor) and its
  contents, one instance or the storage of an array's elements, laid out
  as `t1k.h` says for both. A bitmap with a bit per granule says where
  blocks start, so that a pointer anywhere into a block, as a view's data
  or an embedded instance is, finds it and moves with it.
- **Roots.** Every cell of the object stack is a reference, the word stack
  holds none, and every function's entry lists its frame's reference slots
  and instances, so the roots are exact. Static data is read-only and
  never points into the heap.
- **Barriers.** Every reference the VM stores in memory goes through one
  place (`T1K_OVERWRITE`), which marks the portable collector's cards and
  logs for the concurrent one's marking; every one it reads, through
  another (`t1k_load_ref`), the concurrent collector's load barrier.

An instruction that allocates keeps its operands on the object stack until
it is done, so that a collection in the middle sees them, and reads them
from there again after the allocation, since a collection may move them.
Allocation that fails even after a collection aborts the program with
"out of memory".

**Arenas.** An arena is a local instance of a frame: a header, the number
of bytes it has handed out (32 bits), then its bytes from
`T1K_ARENA_DATA` on, the next multiple of 8. `NEWIN` and `MAKEIN` take a
block from them laid out as the heap's, the 16-byte header then the
contents rounded up to 8 bytes, and the interpreter charges the same, so
that both run out at the same point. An arena is never collected: its
blocks die with the frame. But they may hold references to the heap, so
the collectors walk the blocks of every arena in the frames they scan
(their descriptors have the kind `T1K_KIND_ARENA`), as roots.

[tests/vm/gc-host.t1](../tests/vm/gc-host.t1) runs a program in a host
that gives it a small region, and
[tests/vm/gc-embed.t1](../tests/vm/gc-embed.t1) two at once with the
system's memory.
