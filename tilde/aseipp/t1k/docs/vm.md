<!-- SPDX-FileCopyrightText: © 2026 Austin Seipp -->
<!-- SPDX-License-Identifier: Apache-2.0 -->

# The register VM

The instruction set of T1K's first back end, the contract between the
compilers (`spec/T1k/Gen/`, and later `t1kc`) and the C runtime
(`rt/t1k.h`, `rt/vm.c`). The design is in [design.md](design.md),
section 6.

## Machine

- Two arrays of **slots**: object slots, which hold references (or null),
  and word slots, of 64 bits. Each function has a **window** of each, whose
  sizes the compiler fixed, and an instruction names the slots of the
  current windows it reads and writes by number, 0 to 255.
- A word slot holds a value of any restricted class in one **canonical
  form**: zero-extended (the unsigned types, `bool` as 0 or 1) or
  sign-extended (the signed types and `std::int`) to 64 bits. Equality is
  equality of words, an instruction never wraps what it reads, and a
  conversion that widens is no instruction at all.
- A **return stack**: for each caller, where to resume, its windows and
  its frame (its own, or its nearest caller's with one). Which function
  runs is the one the code is in, which what needs it (the collectors, a
  failure's message) finds from the offset, so that neither a call nor a
  return keeps it.
- A **frame of bytes** for each function with local instances or local
  arrays (its locals are slots), zeroed when it is entered, after which the
  headers of its instances are written. Such functions are called with
  `CALLF` and return with `RETF`, which manage the frames; `CALL` and
  `RET` leave them alone.
- The input and output ports, and the pending output of `print`.

## Register code

Selection writes stack code (`Select.lean`), whose shape the analysis
knows at every instruction; lowering (`Reg.lean`) turns it into register
code by running it on a virtual stack whose entries are locations: a slot
(a local's, a parameter's, its position's own), or a constant. Locals and
literals push their locations, stack words permute locations and cost
nothing, and an instruction reads its operands where they are and writes
its result to the canonical slot of the position it leaves it at.

- A **window** is the function's locals of each class, then the
  canonical slots of the stack's positions, then scratch slots for moves
  that go round in a circle. The parameters arrive in the first slots,
  which the locals share, so that binding them (`->{ a b }`) moves
  nothing. A local has a slot in each window whose values it holds at
  some point: one word slot for whatever restricted types, as each holds
  a canonical 64-bit word, and one object slot for references; the
  analysis never lets it hold both at one point, so each read and write
  takes the slot of its value's class.
- Where paths meet (a label a jump reaches, a jump), every entry is moved
  to its canonical slot first, so that all paths into a point agree. A
  path that would reach a label or a return in another shape than the
  analysis found cannot run (the analysis found it stops first, as an index
  into an empty array does), and gets a `TRAP` instead.
- A **call**: the arguments in their canonical slots, the top ones; the
  callee's windows start at the first argument's slots, so that its
  parameters are where its caller left them, and it returns its results in
  its first slots, which are where its caller expects them. Nothing is
  copied either way, nor cleared: code never reads a slot it has not
  written, and the collectors keep every object slot null or an object
  (they clear those past the frames' windows when they collect). A word
  local that some path reads before writing (`local x u16 end`) starts
  at zero.
- Folded on the way: a comparison and the branch on it become one
  instruction (`JLT` and the like); a small literal becomes an immediate
  where an instruction has a form for one (`IADDI`, `ILTI`, `EQWI`, `JLTI`);
  a result that goes straight to a local is written there.

Then (`Opt.lean`) calls of small functions, of at most 16 instructions
without a frame of bytes, are replaced with their code: as a callee's
windows start at its first argument, its code runs in its caller's window
with each slot moved up to there, its parameters already in place and its
results left where the call would have left them; its returns jump past
it. Callees are compiled first, with their own calls inlined, and the call
graph is acyclic, so this ends. The listing marks each function's inlined
code. A cleanup follows, until nothing changes:

- moves **coalesce**: a value computed into one slot only to be moved to
  another is computed there, so that an inlined callee leaves its result
  where its caller wants it;
- **copy propagation**: an instruction reads the slot a move copied from,
  not the copy, so that, once a call is inlined, nothing reads the moves
  into its argument slots; and one that computes what a slot already
  holds copies it: the same constant, the same address of a part, the
  same arithmetic on the same slots, the same load while no store, call or
  allocation came between;
- a constant in a slot becomes an immediate where the instruction that
  reads it has a form for one, whichever operand it is if the order does
  not matter or can be turned round (`IMULI`, `ILTI`, `EQWI`, a 16-bit
  `JLTI`); division and remainder by a power of two become a shift and a
  mask (`IDIVP`, `IMODP`);
- moves, constants and other instructions whose only effect is a result
  nothing reads go;
- an instruction whose result the next one moves elsewhere, its own slot
  read by nothing else, writes there instead, and a comparison whose
  result only the next branch reads becomes a compare-and-branch;
- jumps to jumps go where those go, a jump to a return returns, a branch
  over a jump becomes that jump with the opposite condition, a jump to the
  next instruction goes, and so does code nothing reaches.

Last, each window is sized by what the code that is left names: up to its
last slot, a call's arguments and results, or the function's own
parameters and results, whichever is further.

## Encoding

An instruction is one or more 32-bit words. The first holds the opcode in
its low byte, then operand bytes **A** (bits 8 to 15), **B** (16 to 23) and
**C** (24 to 31), or a 16-bit **D** over B and C; an operand that does not
fit follows in a word of its own (an offset, a 32-bit literal, a length, a
function's index, a displacement). A displacement counts words from the
end of its instruction; a jump's is 16 bits, or a word of its own in its
long form (`JMPL`, `JZL`, `JNZL`), which the assembler picks only where it
must.

Opcodes are per program: the generated C defines `T1K_OP_name` for each
opcode the program uses, numbered from 0 in the order of `RO.all`
(`Reg.lean`), at most 256, and the runtime compiles only those
instructions; those of the families `vm.c` defines with a macro (one per
load or store kind, operation and modular kind) the program's file
instantiates, one line each (`T1K_DEF_WADD(u32)` and the like).

## Running

Each instruction is a C function of the runtime, `t1k_op_name`, which
runs it and ends by calling the function of the next instruction through
`t1k_ops`, the table by opcode that the generated C holds for the
instructions the program uses. Those calls are tail calls, which
`__attribute__((musttail))` guarantees (clang 13, GCC 15 and later): the C
stack never grows, every instruction has an indirect jump of its own, which
branch prediction tells apart, and the machine's registers stay in
registers: the code at the instruction and its first word, which the
previous instruction loaded with its opcode when it dispatched, the
windows of object and word slots, the top of the return stack, and the
steps the run may still take
([Haberman](https://blog.reverberate.org/2021/04/21/musttail-efficient-interpreters.html)).
With clang (x86-64, AArch64) they use `preserve_none`, which saves no
register, so that an instruction spends nothing on registers it does not
use. Its rare paths are tail calls too, so that its fast path calls
nothing and needs no stack frame, saves nothing and spills nothing: a
pause goes to `t1k_slow_poll`; an instruction that may fail, or must go
through a barrier of the concurrent collector, tests for the common case
(the reference set, the index in bounds, the sum within `std::int`, no
object moving) and otherwise goes to a cold function of its own,
`t1k_slow_name`, which runs it again in full. A conditional jump
dispatches once for each outcome, so that the next instruction is
fetched where branch prediction says, not once the condition's slot has
been loaded and compared, which would make every instruction after it
wait. The instructions' functions keep none of the toolchain's hardening
(zeroed registers, stack protectors), which the rest of the program
keeps.

The registers go back to the machine only when the program stops, at the
instruction to run when it resumes (the same one, for an instruction that
cannot proceed) or the one that failed; and before anything that may let a
collector look at the frames (an allocation, a pause). A C compiler
without `musttail` gets the same functions, each returning to a loop that
calls the next.

A call and a backward jump are each a **step**, at which the program
takes one of the steps its run may (`t1k_budget`) and looks for what other
threads ask of it (`t1k_interrupt`, the concurrent collector's pauses).

## Instructions

Operands: `rA` is object slot A, `wA` word slot A; `x` in a name is how a
value is loaded (`U8` `U16` `U32` `I8` `I16` `I32` `X64`, or `REF`) or
stored (`B8` `B16` `B32` `B64`, or `REF`); `k` is a modular kind (`U8` to
`I64`). A class, where an instruction takes one, is a storage class: 0 to 7
for `u8` `u16` `u32` `u64` `i8` `i16` `i32` `i64`, 8 for `bool`, 9 for
`int`, 10 for references. Operands after a comma are words of their own.

| Opcode | Operands | Effect |
| --- | --- | --- |
| `MOVR`, `MOVW` | A B | slot A gets slot B |
| `KR` | rA D | constant D: a static object or a type descriptor |
| `KW`, `KW32`, `KW64` | wA D; wA, lit; wA, lo, hi | a literal: 16 bits, 32, 64 |
| `LREF` | rA D | the local instance or array at offset D of the frame |
| `FGET_x` | A rB C | the field at offset C of the object; `REF` aborts if it is uninitialized |
| `FPUT_x` | A rB C | stores slot A in the field |
| `FCLR` | rA B C | the field at offset B back to zero, false or uninitialized; C its class |
| `FTEST` | wA rB C | whether a reference field is initialized |
| `EREF`, `EREFL` | rA rB C; rA rB, off | the embedded instance at offset C (or off) |
| `COPY` | rA rB, size | the instance's elements, after the header, over those of rA |
| `XGET_x`, `XPUT_x` | A rB wC, off, n | element wC of the n at offset off; aborts unless 0 ≤ wC < n, and on an uninitialized reference |
| `XCLR` | rA wB C, off, n | clears the element, of class C |
| `XTEST` | wA rB wC, off, n, class | whether the element is initialized (always, for restricted classes) |
| `XREF` | rA rB wC, off, n, size | the embedded instance |
| `XVIEW` | rA rB, off, n | the array in rA, a view of the n elements at off |
| `AGET_x`, `APUT_x` | A rB wC | element wC of the array; aborts if the array is uninitialized, wC out of bounds, or the element an uninitialized reference |
| `ACLR` | rA wB C | clears the element, of class C |
| `ATEST` | wA rB wC, class | whether the element is initialized |
| `AREF` | rA rB wC, size | the instance of the element |
| `ALEN`, `AINIT` | wA rB | the length (aborts if uninitialized); whether initialized |
| `ASUB` | rA rB wC, wlen, size | rA, a view of len elements of rB from wC |
| `ACOPY` | rA rB, size | the first elements of rB over those of rA (`memmove`) |
| `NEW`, `NEWK` | rA rB; rA D | a new instance of the type in rB, or constant D, on the heap |
| `AMAKE` | rA wB | the array in rA gets wB new elements; aborts if negative |
| `NEWIN`, `MAKEIN` | rA rB rC; rA wB rC | as `NEW` and `AMAKE`, in the arena in rC; abort if it has no room |
| `SCAT` | rA rB rC | a new string, rB's bytes then rC's |
| `TOSTR` | rA B C | a new string, what `print` writes for slot B, of class C |
| `IADD` `ISUB` `IMUL` `IDIV` `IMOD` `IAND` `IOR` `IXOR` `IEQV` `IMIN` `IMAX` | wA wB wC | on `std::int`; abort on overflow and division by zero |
| `IADDI` `ISUBI` `IMULI` `IDIVI` `IMODI` `IANDI`… | wA wB C | with the signed byte C |
| `IDIVP`, `IMODP` | wA wB C | the quotient and the remainder of division by 2^C, as `IDIV` and `IMOD` (rounded towards zero), with a shift and a mask |
| `INEG` `IINC` `IDEC` `INOT` | wA wB | |
| `ILT` `ILE` `IGT` `IGE`, `ILTI`… | wA wB wC (or C) | the comparison's bool |
| `ISHL`, `ISHR` | wA wB wC | abort on a negative count and on overflow |
| `IDIVMOD` | wA wB wC | wA and wA + 1, the quotient and the remainder |
| `WADD_k` `WSUB_k` `WMUL_k` `WDIV_k` `WMOD_k` `WAND_k` `WOR_k` `WXOR_k` `WEQV_k` `WMIN_k` `WMAX_k` | wA wB wC | modulo 2^width; division by zero aborts |
| `WNEG_k` `WINC_k` `WDEC_k` `WNOT_k` | wA wB | |
| `WLT_k` `WLE_k` `WGT_k` `WGE_k` | wA wB wC | |
| `WSHL_k` `WSHR_k` `WROTL_k` `WROTR_k` | wA wB wC | the count an `int`; a negative shift aborts |
| `WCOUNT` | wA wB C | popcount, clz or ctz (C % 4) of the class C / 4; an `int` |
| `WDIVMOD`, `MULX`, `MULHL` | wA wB wC, class | quotient and remainder; the product in the class of twice the width; its halves, high in wA, low in wA + 1 |
| `CONV` | wA wB C, class | wB, of class C, as one of the class after; to `int`, aborts if out of range |
| `EQR`, `EQW`, `EQWI` | wA B C | equality of references, of words, of a word and the signed byte C |
| `BNOT`, `BAND` `BOR` `BXOR` `BEQV` | wA wB (wC) | on booleans |
| `JMP`, `JMPL` | D; , disp | jumps |
| `JZ` `JNZ`, `JZL` `JNZL` | wA D; wA, disp | jumps if wA is false, true |
| `JEQ` `JNE` `JLT` `JLE` `JGT` `JGE` `JLTU` `JLEU` `JGTU` `JGEU` `JREQ` `JRNE`, and `JEQI`… | A B, disp | jumps if the comparison holds, of word slots (signed, or unsigned with U), or object slots (`JREQ`, `JRNE`), or with I of wA and the signed 16 bits D |
| `TCASE` | rA D, then D pairs of type and disp | jumps by the displacement of the type of rA; aborts if it has none |
| `CALL` | rA wB C, f | calls the function whose code starts at offset f, its windows from rA and wB, where its arguments are; its results come back there |
| `CALLF` | rA wB C, f | `CALL` of a function with a frame of bytes (C is 1), which starts zeroed, with the headers of its instances |
| `RET` | | returns; from the entry point, ends the program (`T1K_DONE`) |
| `RETF` | | `RET` from a function with a frame of bytes, which ends |
| `TYPEOF` | rA rB | the descriptor of the object |
| `SUBTYPE` | wA rB rC | whether the type in rB is rC's or under it |
| `PRINT`, `PRINTLN` | A B | writes slot A, of class B, as `print` does; suspends, after it, while the output is full |
| `FAIL` | rA | aborts with the string |
| `TRAP` | | aborts: where the analysis found that execution cannot go on, which reaching would be a compiler bug |
| `READB`, `EOF` | wA | the next input byte; whether the input has ended; suspend while there is none and it has not |
| `WRITEB`, `WRITEEB` | wA | to the output port (suspends while it is full), the error port (dropped if the host gave none) |
| `YIELD` | | suspends |
| `EXTERN` | rA wB, e | calls C function e, its arguments from rA and wB on, its results back to wB on |
| `EXIT` | wA | ends the program (`T1K_DONE`) with a status from 0 to 255, else aborts |

An instruction that suspends either has not run, and runs again when the
host resumes (`READB`, `EOF`, `WRITEB`, a step), or has, and the program
resumes after it (`PRINT`, `YIELD`).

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
| `t1k_error_function(vm)`, `t1k_error_offset(vm)` | where it failed: the function's name, the one whose code it was running as the program was written, though inlined in another (the C file's `t1k_origins` say, by offset, where inlined code starts and where its caller's goes on), and the offset in words of the instruction in the code, which the C file's listing shows |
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
(the code `t1k_code`, `t1k_notes`, `t1k_origins`, the functions `t1k_fns`, the type
descriptors `t1k_types`, its static objects, `t1k_consts`, its entry
points `t1k_entries`, and `t1k_ops`); `vm.c`; then what the host sees:
the context, the externs and the function that calls them
(`t1k_extern_call`), the names of its entry points, externs and
functions, and its descriptor.

Defining `T1K_COVERAGE` when compiling the file makes the program report
its coverage to a fuzzer ([fuzz/](../fuzz/README.md)), through variables
the host defines: each conditional jump's outcome, each case of a type
case and each call bumps a counter of `t1k_cov_edges` by the offset of its
code, as SanitizerCoverage's 8-bit counters do for C, and each
compare-and-branch and equality of words records what it compares in
`t1k_cov_cmps`, for the fuzzer's dictionary (`rt/vm.c` says the layout).
Without it the instructions are as they were.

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
- **Roots.** The object slots of every frame's window are roots: a
  callee's window starts in its caller's, so they cover the slots from the
  first to the furthest end of any, which the collectors visit once,
  clearing those past them, so that every object slot is null or an
  object and a call need not clear the window it enters.
  Word slots hold no references, and every function's entry lists the
  reference slots and instances of its frame of bytes, so the roots are
  exact. Static data is read-only and never points into the heap.
- **Barriers.** Every reference the VM stores in memory goes through one
  place (`T1K_OVERWRITE`), which marks the portable collector's cards and
  logs for the concurrent one's marking; every one it reads, through
  another (`t1k_load_ref`), the concurrent collector's load barrier.

An instruction that allocates keeps its operands in their slots until it
is done (a string's storage, while its instance is allocated, in
`vm->temp`), so that a collection in the middle sees them, and reads them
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
