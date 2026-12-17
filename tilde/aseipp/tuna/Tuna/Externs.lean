-- SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
-- SPDX-License-Identifier: Apache-2.0

module

public import Tuna.Pretty

/-!
# The library of externs

An extern (`Module.extern name I`) is an instance whose behaviour the
design does not define. Tuna binds it **by name**: a design, from Lean or
from a `.tuna` file (`extern mem = ddr : {…}`), names the extern it means
and the interface it expects, and whoever runs the design supplies a
meaning for that name. An extern has three targets, as in the Kôika
prototype's `Koika.Std.Extern`:

- a **Lean specification**, a hand-written `Denot` that `tuna run` and
  `tuna fire` interpret (the oracle, `Externs.oracle`);
- a **C++ provider**, a class of `cpp/tuna_externs.hpp` with the same
  state and the same results, which the simulator of `tuna cpp` calls
  (`Tuna.Cpp`), so that the two traces can be compared cycle by cycle;
- a **Verilog module** of the extern's name, which the SystemVerilog of
  `tuna verilog` instantiates (`Tuna.Verilog`): for a library extern, the
  module of `Extern.verilog`, which `tuna verilog --externs` appends and
  `sv/tuna_externs.sv` collects (`verilogFile`); for any other, one the
  synthesis or RTL simulation flow supplies.

This file is the library: each extern a name, which is also its C++
provider's, an interface and its Lean specification on each clock, and its
SystemVerilog module (`Extern`).
The externs here are blessed: `Externs.oracle` is the oracle of every
design file and, after an example's own externs, of every example
(`Tuna.Examples`), and `tuna cpp` implements an instance with a provider
whenever its name is the library's and its interface the library's on its
clock.

- `tick`: a free-running counter of the ticks of its clock.
- `random`: a seeded 32-bit pseudo-random source (Marsaglia's xorshift32).
- `ddr`: a simulated DDR-style memory controller with a fixed latency, a
  bounded read queue and a bounded write queue.

**Clocks.** A library extern is generic in its clock: its interface and
its specification are functions of a clock name `c` (`Extern.iface`,
`Extern.denot`), every method on `c`, and the specification counts the
ticks of `c` and ignores the others. A design chooses the clock by the
interface it declares, which must have every method on one clock, any
one (`soleClock?`): `extern t = tick : { value count : unit -> bits 32
@sys }` is the library's `tick` on `sys` (`Extern.clockOf?`, `findIn`).
`tuna externs` writes the declarations with the placeholder clock `c`
(`placeholder`). A reset puts an extern back in its initial state,
whatever the reset's name. Which resets reach it is the design's to say,
not the specification's: the resets declared on the extern's clock, and
no other (`Module.reset`), at the commit of a tick of that clock in which
one is asserted (`Module.commitExtern`) and, for an asynchronous one, at
once too (`Design.asyncReset`). So in a design with resets on several
clocks a library extern is reset by those of its own clock only, in the
semantics, the simulator and the modules alike.

Value methods never fail (`Oracle.TotalOn`, which the compiler's
correctness needs, holds of designs that use only library externs); an
action method may refuse, which makes the rule that calls it abort. The
externs keep state across cycles that `tick` changes, so they are not
`Denot.CallDriven` and one rule at a time does not explain their cycles;
their readiness is ordered (`Ddr.ready_ordered`), so a call accepted on the
state the cycle started in is never skipped at the commit.

**Modules.** Each extern's SystemVerilog module (`Extern.verilog`) is a
direct transcription of its `Denot` on the clock of its `clk` port: the
same state (a list as an array and a length), results and readiness as
functions of the state the cycle started in, and at the edge the cycle's
calls in method order, each skipped if the state the one before left
refuses it (`ExternLog.apply`), then the tick, then a reset to the
initial state, which wins: `rst`, the design's synchronous resets on the
instance's clock, at an edge, and `arst`, its asynchronous ones, at once
and at every edge while it is high. The ports are those
`Verilog.libraryPorts` derives from the interface, which
`Test/VerilogExterns.lean` checks. They are simulated with Verilator
against the specifications cycle by cycle on `dma` and `clockDomains`, by
the `rtl-*` targets (notes/design.md, "Externs").

**Adding an extern.** A specification here (an interface and a `Denot`
on any clock `c`, whose value methods never fail, whose `tick c'` acts
only when `c'` is `c`, and whose `format` prints its state on one line),
its module (`verilog`, with the ports `Verilog.libraryPorts` gives), its
entry in `all`, `sv/tuna_externs.sv` printed again (`buck2 run
:verilog-externs--bin -- print`), a provider of the same name in
`cpp/tuna_externs.hpp` with the methods `Tuna.Cpp` calls
(`Cpp.providerNames`) and a `show()` that prints exactly what `format`
prints, and an example that uses it with a `sim-*` test comparing `tuna
run --plain` with the simulator. `tuna externs` lists the library, and
`tuna check` reports every extern of a design that the library (or an
example's own oracle) does not cover, with how its interface differs
(`Externs.unbound`).
-/

@[expose] public section

namespace Tuna.Externs

/-- The clock `tuna externs` writes in the declarations of the library's
externs, which a design replaces with a clock of its own. -/
def placeholder : String := "c"

/-- The clocks of the methods of `I` (`Interface.clocks`). -/
def clocks (I : Interface) : List String := I.clocks

/-- The clock of every method of `I`, if they are all on one: none if `I`
has no method or methods on several clocks. -/
def soleClock? (I : Interface) : Option String :=
  match clocks I with
  | [c] => some c
  | _ => none

/-- `I` with every method on the clock `c`. -/
def onClock (c : String) (I : Interface) : Interface :=
  ⟨I.values.map ({ · with clock := c }), I.actions.map ({ · with clock := c })⟩

/-- A value as the traces print it (`Tuna.showBits`). -/
def showBits {w : Nat} (v : BitVec w) : String := Tuna.showBits v

/-- A failure of an action method that refuses: `abort`, which the cycle
semantics reports as `in e.m: abort`. -/
def accept {α : Type} : Option α → Except Failure α
  | some a => .ok a
  | none => .error .abort

/-- The header of the C++ providers of the library's externs,
`cpp/tuna_externs.hpp`, as a generated simulator includes it. -/
def cppHeader : String := "tuna_externs.hpp"

/-- An extern of the library: the name designs refer to it by, a line that
says what it is, its interface and its Lean specification on each clock
`c`, and its SystemVerilog module. Its C++ provider is the class of its
name in namespace `tuna::ext` of `cppHeader`. -/
structure Extern where
  name : String
  summary : String
  /-- The interface on the clock `c`: every method is on `c`. -/
  iface : String → Interface
  /-- The specification on the clock `c`: it counts the ticks of `c` and
  ignores those of other clocks. -/
  denot : (c : String) → Denot (iface c)
  /-- The module `tuna verilog` instantiates for an instance, named as the
  extern, with the ports `Verilog.libraryPorts` lists, from its comment to
  `endmodule` and a newline: a transcription of `denot`, its state, its
  results and its commit (`verilogFile`). -/
  verilog : String

/-! ## `tick`: a cycle counter -/

namespace Tick

/-- `count`, the number of ticks of `c` so far. -/
def iface (c : String) : Interface where
  values := [⟨"count", .unit, .bits 32, c⟩]
  actions := []

/-- The number of ticks of `c` since the start or the last reset, modulo
`2 ^ 32`: `count` reads 0 in the first cycle of `c` and `n` in cycle
`n + 1`, as the pipeline example's `clock` register does. A tick of
another clock changes nothing. A reset clears it at the end of its cycle,
so the cycle after the one that asserts it reads 0. -/
def denot (c : String) : Denot (iface c) where
  State := BitVec 32
  init := 0
  rules := []
  value
    | ⟨0, _⟩, s, _ => .ok s
    | ⟨_ + 1, h⟩, _, _ => absurd h (by simp [iface])
  action m := absurd m.isLt (by simp [iface])
  reset _ _ := 0
  tick c' s := if c' = c then s + 1 else s
  format s := showBits s

/-- `tick`'s module: `Tick.denot` on `clk`, the clock of the instance. -/
def verilog : String := r#"// tick (Externs.Tick.denot): the number of ticks of clk since the start or
// the last reset, modulo 2^32.
module tick (
  input  logic        clk,
  input  logic        rst,
  input  logic        arst,
  output logic [31:0] count_ret
);
  // The state: the count, 0 at the start.
  logic [31:0] ticks = 32'h00000000;

  // count: the state.
  assign count_ret = ticks;

  // The commit: no calls to apply; the tick adds one, modulo 2^32; a reset
  // puts the initial state back, and wins: the asynchronous one at once and
  // at every edge while it is high, the synchronous one at an edge.
  always_ff @(posedge clk or posedge arst)
    if (arst) ticks <= 32'h00000000;
    else if (rst) ticks <= 32'h00000000;
    else ticks <= ticks + 32'h00000001;
endmodule
"#

end Tick

/-- A free-running counter of the ticks of its clock (`Tick.denot`). -/
def tick : Extern where
  name := "tick"
  summary := "the number of ticks of its clock so far, modulo 2^32; a reset clears it"
  iface := Tick.iface
  denot := Tick.denot
  verilog := Tick.verilog

/-! ## `random`: xorshift32 -/

namespace Random

/-- The state the generator starts in, after a reset, and after `seed 0`
(xorshift32 stays at 0 from 0). The prototype's `randomBits` seed. -/
def seed0 : BitVec 32 := 0x12345678

/-- Marsaglia's xorshift32 step, on 32 bits: the shifts drop the bits that
leave the word, as `uint32_t` shifts do in C++. -/
def xorshift32 (s : BitVec 32) : BitVec 32 :=
  let s := s ^^^ (s <<< 13)
  let s := s ^^^ (s >>> 17)
  s ^^^ (s <<< 5)

/-- `value`, the current number, and `seed`, which restarts the sequence,
on the clock `c`. -/
def iface (c : String) : Interface where
  values := [⟨"value", .unit, .bits 32, c⟩]
  actions := [⟨"seed", .bits 32, c⟩]

/-- A seeded pseudo-random source on the clock `c`. `value` reads the
state, which starts at `seed0` and advances by `xorshift32` at every tick
of `c` (and not at those of other clocks), so cycle `n + 1` of `c` reads
`xorshift32^[n] seed0`. `seed v` replaces the state with `v`
(with `seed0` if `v` is 0) at the commit, before the tick advances it, so
the cycle after the call reads `xorshift32 v`: the call makes `v` the
value of the cycle it is made in, as far as the sequence goes. A reset
puts `seed0` back after the tick, so the cycle after it reads `seed0`. -/
def denot (c : String) : Denot (iface c) where
  State := BitVec 32
  init := seed0
  rules := []
  value
    | ⟨0, _⟩, s, _ => .ok s
    | ⟨_ + 1, h⟩, _, _ => absurd h (by simp [iface])
  action
    | ⟨0, _⟩, _, v => .ok (if v = 0 then seed0 else v)
    | ⟨_ + 1, h⟩, _, _ => absurd h (by simp [iface])
  reset _ _ := seed0
  tick c' s := if c' = c then xorshift32 s else s
  format s := showBits s

/-- `random`'s module: `Random.denot` on `clk`, the clock of the
instance. -/
def verilog : String := r#"// random (Externs.Random.denot): Marsaglia's xorshift32 from 0x12345678, a
// step at every tick of clk. seed v replaces the state with v (with
// 0x12345678 if v is 0) before the tick of its cycle advances it.
module random (
  input  logic        clk,
  input  logic        rst,
  input  logic        arst,
  output logic [31:0] value_ret,
  input  logic [31:0] seed_rdy_arg,
  output logic        seed_rdy,
  input  logic        seed_en,
  input  logic [31:0] seed_arg
);
  // Random.seed0: the state at the start, after a reset, and after seed 0.
  localparam logic [31:0] SEED0 = 32'h12345678;

  // Random.xorshift32: the shifts drop the bits that leave the word. The
  // result is assigned to the function's name, which Yosys reads, and not
  // returned, which it does not.
  function automatic logic [31:0] xorshift32(input logic [31:0] s);
    logic [31:0] t;
    t = s ^ (s << 13);
    t = t ^ (t >> 17);
    xorshift32 = t ^ (t << 5);
  endfunction

  // The state: the current number.
  logic [31:0] state = SEED0;

  // value: the state. seed accepts every argument, so its readiness does
  // not depend on seed_rdy_arg.
  assign value_ret = state;
  assign seed_rdy = 1'b1;

  // The commit: the cycle's seed, if called (ExternLog.apply), then the
  // tick, then the reset, which wins: the asynchronous one at once and at
  // every edge while it is high, the synchronous one at an edge.
  logic [31:0] seeded;
  assign seeded = seed_en ? (seed_arg == 32'h00000000 ? SEED0 : seed_arg) : state;
  always_ff @(posedge clk or posedge arst)
    if (arst) state <= SEED0;
    else if (rst) state <= SEED0;
    else state <= xorshift32(seeded);
endmodule
"#

end Random

/-- A seeded 32-bit pseudo-random source (`Random.denot`). -/
def random : Extern where
  name := "random"
  summary := "xorshift32 from 0x12345678, a step per tick of its clock; seed restarts it"
  iface := Random.iface
  denot := Random.denot
  verilog := Random.verilog

/-! ## `ddr`: a memory controller with latency and queues -/

namespace Ddr

/-- How many cycles after the cycle of its call a request completes: a
read issued in cycle `t` is ready in cycle `t + latency`, and a write
issued in cycle `t` leaves the write queue at the end of cycle
`t + latency - 1`. -/
def latency : Nat := 4

/-- How many reads the controller holds, in flight or ready and not yet
dequeued. -/
def readDepth : Nat := 4

/-- How many writes the controller holds in flight. -/
def writeDepth : Nat := 2

/-- Value methods `valid` (a response is ready) and `data` (the oldest
response's data, 0 if none is ready); action methods `deq` (drop the
ready response), `read` (an address of 16 bits) and `write` (an address
of 16 bits above 32 bits of data, as a memory's write). In this order: a
cycle's calls take effect in method order, so a response dequeued frees
its place before a read of the same cycle takes one, and a read of the
same cycle as a write does not see it. Every method is on the clock
`c`. -/
def iface (c : String) : Interface where
  values := [⟨"valid", .unit, .bool, c⟩, ⟨"data", .unit, .bits 32, c⟩]
  actions := [⟨"deq", .unit, c⟩, ⟨"read", .bits 16, c⟩, ⟨"write", .bits 48, c⟩]

/-- The controller's state: the entries written so far, in address order
(an entry never written holds 0); the read queue, oldest first, each
read's data and how many ticks are left before it is ready (0 when it
is); and the write queue, how many ticks each write has left before it
leaves. -/
structure State where
  mem : List (BitVec 16 × BitVec 32) := []
  reads : List (BitVec 32 × Nat) := []
  writes : List Nat := []
  deriving DecidableEq, Repr

namespace State

/-- The entry at `a`. -/
def lookup (s : State) (a : BitVec 16) : BitVec 32 := (s.mem.lookup a).getD 0

/-- The entries `mem` with `d` at `a`, in address order. -/
def store (a : BitVec 16) (d : BitVec 32) : List (BitVec 16 × BitVec 32) →
    List (BitVec 16 × BitVec 32)
  | [] => [(a, d)]
  | (b, e) :: rest =>
    if a = b then (a, d) :: rest
    else if a.toNat < b.toNat then (a, d) :: (b, e) :: rest
    else (b, e) :: store a d rest

/-- The data of the oldest read, if it is ready. -/
def response? (s : State) : Option (BitVec 32) :=
  match s.reads with
  | (d, 0) :: _ => some d
  | _ => none

/-- `deq`: the read queue without its oldest read, if that is ready. -/
def deq (s : State) : Option State :=
  match s.reads with
  | (_, 0) :: rest => some { s with reads := rest }
  | _ => none

/-- `read a`, if the read queue has room: the entry at `a` now, ready
`latency` ticks later. -/
def read (s : State) (a : BitVec 16) : Option State :=
  if s.reads.length < readDepth then some { s with reads := s.reads ++ [(s.lookup a, latency)] }
  else none

/-- `write a d`, if the write queue has room: the entry at `a` holds `d`
from now on, and the write takes a place in the queue for `latency`
ticks. -/
def write (s : State) (a : BitVec 16) (d : BitVec 32) : Option State :=
  if s.writes.length < writeDepth then
    some { s with mem := store a d s.mem, writes := s.writes ++ [latency] }
  else none

/-- A tick of the controller's clock: every read and every write is a
tick closer; a read
whose count reaches 0 is ready, and a write whose count reaches 0 has
completed and leaves the queue. -/
def tick (s : State) : State :=
  { s with
    reads := s.reads.map fun (d, n) => (d, n - 1)
    writes := s.writes.filterMap fun n => if n ≤ 1 then none else some (n - 1) }

/-- How many entries `format` shows. -/
def shown : Nat := 8

/-- The state on one line, as the traces print it and the C++ provider
too: `(reads [0x0000002a#32, 0x00000000#32 in 3], writes [in 2], mem
[0x0001#16: 0x0000002a#32])`, a read's data then, if it is not ready,
how many ticks it has left, a write's ticks left, and the entries
written, at most `shown` of them, then `...`. -/
def format (s : State) : String :=
  let reads := s.reads.map fun (d, n) => showBits d ++ if n = 0 then "" else s!" in {n}"
  let writes := s.writes.map fun n => s!"in {n}"
  let mem := (s.mem.take shown).map (fun (a, d) => s!"{showBits a}: {showBits d}") ++
    if shown < s.mem.length then ["..."] else []
  s!"(reads [{", ".intercalate reads}], writes [{", ".intercalate writes}], " ++
    s!"mem [{", ".intercalate mem}])"

end State

/-- A memory controller in the style of a DDR interface, on the clock `c`:
reads and writes are requests that complete `latency` cycles of `c` after
their call, through bounded queues. Ticks of other clocks change nothing.

- `read a` takes a place in the read queue (it refuses if all
  `readDepth` are taken, by reads in flight or ready) and gets the entry
  at `a` as it is at the commit of its cycle; the response is ready
  `latency` cycles later and stays at the head of the queue, `valid` and
  its `data` visible, until `deq` drops it. Responses come in the order
  of the reads.
- `write (a ++ d)` writes `d` at `a` at the commit of its cycle, so that
  every read of a later cycle sees it, and takes a place in the write
  queue for `latency` cycles (it refuses if all `writeDepth` are taken).
- `deq` refuses if no response is ready; `valid` is 1 when one is, and
  `data` is its data, or 0.
- A reset empties the queues and the memory.

**Rule orders.** In a cycle, a rule may call `valid` and `data` only if no
earlier rule of the cycle called an action method of the controller
(`externValueAfterAction`); it may then call one of `deq`, `read` and
`write` itself. Across the rules of a cycle the action methods are
called in the order `deq`, `read`, `write`, each at most once
(`externActionOrder`, `externActionTwice`). So the legal orders of the
rules of a cycle that use one controller are: the rules that read the
response, the last of which may dequeue it, then the rule that issues a
read, then the rule that issues a write; a rule that reads the response
after a `read` or `write` of an earlier rule aborts, and so does a `read`
after a `write`. Readiness is checked on the state the cycle started in,
and is ordered (`ready_ordered`): the commit applies `deq`, `read`, then
`write` and each still accepts. -/
def denot (c : String) : Denot (iface c) where
  State := State
  init := {}
  rules := []
  value
    | ⟨0, _⟩, s, _ => .ok (if s.response?.isSome then 1 else 0)
    | ⟨1, _⟩, s, _ => .ok (s.response?.getD 0)
    | ⟨_ + 2, h⟩, _, _ => absurd h (by simp [iface])
  action
    | ⟨0, _⟩, s, _ => accept s.deq
    | ⟨1, _⟩, s, a => accept (s.read a)
    | ⟨2, _⟩, s, v => accept (s.write (v.extractLsb' 32 16) (v.setWidth 32))
    | ⟨_ + 3, h⟩, _, _ => absurd h (by simp [iface])
  reset _ _ := {}
  tick c' s := if c' = c then s.tick else s
  format s := s.format

/-- `accept` succeeds exactly when its option has a value. -/
theorem accept_eq_ok {α : Type} {o : Option α} {a : α} : accept o = .ok a ↔ o = some a := by
  cases o <;> simp [accept]

/-- A `read` accepted on a state is accepted after a `deq`, which only
frees a place in the read queue. -/
theorem State.deq_read {s s' t : State} {a : BitVec 16} (h : s.deq = some s')
    (hr : s.read a = some t) : ∃ t', s'.read a = some t' := by
  unfold State.deq at h
  split at h
  · rename_i rest heq
    cases h
    unfold State.read at hr ⊢
    rw [heq] at hr
    split at hr
    · rename_i hlt
      exact ⟨_, ite_eq_left (by simp at hlt ⊢; omega)⟩
    · cases hr
  · cases h

/-- A `write` accepted on a state is accepted after a `deq`, which does
not touch the write queue. -/
theorem State.deq_write {s s' t : State} {a : BitVec 16} {d : BitVec 32} (h : s.deq = some s')
    (hw : s.write a d = some t) : ∃ t', s'.write a d = some t' := by
  unfold State.deq at h
  split at h
  · cases h
    unfold State.write at hw ⊢
    split at hw
    · exact ⟨_, ite_eq_left ‹_›⟩
    · cases hw
  · cases h

/-- A `write` accepted on a state is accepted after a `read`, which does
not touch the write queue. -/
theorem State.read_write {s s' t : State} {a b : BitVec 16} {d : BitVec 32}
    (h : s.read a = some s') (hw : s.write b d = some t) : ∃ t', s'.write b d = some t' := by
  unfold State.read at h
  split at h
  · cases h
    unfold State.write at hw ⊢
    split at hw
    · exact ⟨_, ite_eq_left ‹_›⟩
    · cases hw
  · cases h

/-- Ordered readiness (`Denot.CallDriven.ready`): a call of a later
action method that the controller accepts on a state, it still accepts
after a successful call of an earlier one (`State.deq_read`,
`State.deq_write`, `State.read_write`). So a cycle's calls, each accepted
on the state the cycle started in, are all applied at its commit. -/
theorem ready_ordered (c : String) : ∀ (m' m : Fin (iface c).actions.length), m' < m →
    ∀ (s s' : (denot c).State)
    (a' : (iface c).actions[m'].arg.denote) (a : (iface c).actions[m].arg.denote),
    (denot c).action m' s a' = .ok s' → (∃ t, (denot c).action m s a = .ok t) →
    ∃ t, (denot c).action m s' a = .ok t := by
  intro m' m hlt s s' a' a h₁ ⟨t, ht⟩
  rcases m' with ⟨_ | _ | _ | i, hi⟩ <;> rcases m with ⟨_ | _ | _ | j, hj⟩
  all_goals try (exfalso; simp [iface] at hi <;> omega)
  all_goals try (exfalso; simp [iface] at hj <;> omega)
  all_goals try (exfalso; simp [Fin.lt_def] at hlt <;> omega)
  all_goals simp only [denot] at h₁ ht ⊢
  · obtain ⟨u, hu⟩ := State.deq_read (accept_eq_ok.mp h₁) (accept_eq_ok.mp ht)
    exact ⟨u, accept_eq_ok.mpr hu⟩
  · obtain ⟨u, hu⟩ := State.deq_write (accept_eq_ok.mp h₁) (accept_eq_ok.mp ht)
    exact ⟨u, accept_eq_ok.mpr hu⟩
  · obtain ⟨u, hu⟩ := State.read_write (accept_eq_ok.mp h₁) (accept_eq_ok.mp ht)
    exact ⟨u, accept_eq_ok.mpr hu⟩

/-- `ddr`'s module: `Ddr.denot` on `clk`, the clock of the instance, its
lists as arrays and lengths. -/
def verilog : String := r#"// ddr (Externs.Ddr.denot): a memory of 2^16 words of 32 bits behind a read
// queue of 4 and a write queue of 2, with a latency of 4 ticks of clk.
module ddr (
  input  logic        clk,
  input  logic        rst,
  input  logic        arst,
  output logic        valid_ret,
  output logic [31:0] data_ret,
  output logic        deq_rdy,
  input  logic        deq_en,
  input  logic [15:0] read_rdy_arg,
  output logic        read_rdy,
  input  logic        read_en,
  input  logic [15:0] read_arg,
  input  logic [47:0] write_rdy_arg,
  output logic        write_rdy,
  input  logic        write_en,
  input  logic [47:0] write_arg
);
  // Ddr.latency, Ddr.readDepth and Ddr.writeDepth.
  localparam logic [2:0] LATENCY = 3'd4;
  localparam logic [2:0] READ_DEPTH = 3'd4;
  localparam logic [1:0] WRITE_DEPTH = 2'd2;

  // The state, Ddr.State with its lists as arrays and lengths: mem, every
  // entry (0 where none was written, as State.lookup reads it); the read
  // queue, oldest first, each read's data (rdata) and the ticks it has left
  // before it is ready (rleft, 0 when it is), rlen of them; the write queue,
  // the ticks each write has left (wleft), wlen of them. The places of a
  // queue at and above its length hold 0. At the start, as after a reset,
  // everything is 0: the memory and the queues are empty.
  logic [31:0] mem [0:65535] = '{default: 32'h00000000};
  logic [31:0] rdata [0:3] = '{default: 32'h00000000};
  logic [2:0] rleft [0:3] = '{default: 3'd0};
  logic [2:0] rlen = 3'd0;
  logic [2:0] wleft [0:1] = '{default: 3'd0};
  logic [1:0] wlen = 2'd0;

  // The results, of the state the cycle started in. State.response?: the
  // oldest read, if it is ready; valid says whether there is one, data is
  // its data or 0. The readiness of the action methods (State.deq,
  // State.read, State.write) depends on the queues only, not on the
  // arguments.
  logic response;
  assign response = rlen != 3'd0 && rleft[0] == 3'd0;
  assign valid_ret = response;
  assign data_ret = response ? rdata[0] : 32'h00000000;
  assign deq_rdy = response;
  assign read_rdy = rlen < READ_DEPTH;
  assign write_rdy = wlen < WRITE_DEPTH;

  // The commit (ExternLog.apply, then Ddr.denot's tick): the cycle's calls
  // in method order, deq, read, write, each applied to the state the one
  // before it left and skipped if that state refuses it, then the tick. The
  // n* variables are the state after each step; the memory is written at
  // the edge, which nothing after the write reads.
  logic [31:0] nrdata [0:3];
  logic [2:0] nrleft [0:3];
  logic [2:0] nrlen;
  logic [2:0] nwleft [0:1];
  logic [1:0] nwlen;
  logic mem_we;
  always_comb begin
    nrdata = rdata;
    nrleft = rleft;
    nrlen = rlen;
    nwleft = wleft;
    nwlen = wlen;
    mem_we = 1'b0;
    // deq (State.deq): drops the oldest read, if it is ready.
    if (deq_en && nrlen != 3'd0 && nrleft[0] == 3'd0) begin
      nrdata = '{nrdata[1], nrdata[2], nrdata[3], 32'h00000000};
      nrleft = '{nrleft[1], nrleft[2], nrleft[3], 3'd0};
      nrlen = nrlen - 3'd1;
    end
    // read a (State.read): if the read queue has room, the word at a as the
    // memory holds it before this cycle's write, ready LATENCY ticks later.
    if (read_en && nrlen < READ_DEPTH) begin
      nrdata[nrlen[1:0]] = mem[read_arg];
      nrleft[nrlen[1:0]] = LATENCY;
      nrlen = nrlen + 3'd1;
    end
    // write (a ++ d) (State.write): if the write queue has room, d at a (the
    // memory's write below), and the write in the queue for LATENCY ticks.
    if (write_en && nwlen < WRITE_DEPTH) begin
      mem_we = 1'b1;
      nwleft[nwlen[0]] = LATENCY;
      nwlen = nwlen + 2'd1;
    end
    // The tick (State.tick): every read a tick closer, down to 0, when it
    // is ready; every write a tick closer, and out of the queue if it had
    // one tick left (or none).
    for (int i = 0; i < 4; i++)
      if (nrleft[i] != 3'd0) nrleft[i] = nrleft[i] - 3'd1;
    begin : writes
      logic [2:0] kept [0:1];
      logic [1:0] k;
      kept = '{default: 3'd0};
      k = 2'd0;
      for (int i = 0; i < 2; i++)
        if (i < int'(nwlen) && nwleft[i] > 3'd1) begin
          kept[k[0]] = nwleft[i] - 3'd1;
          k = k + 2'd1;
        end
      nwleft = kept;
      nwlen = k;
    end
  end

  // The edge: the commit, then the reset, which puts the initial state back
  // (Ddr.denot's reset: the queues and the memory empty) and wins: the
  // asynchronous one at once and at every edge while it is high, the
  // synchronous one at an edge.
  always_ff @(posedge clk or posedge arst)
    if (arst) begin
      for (int a = 0; a < 65536; a++) mem[a] <= 32'h00000000;
      rdata <= '{default: 32'h00000000};
      rleft <= '{default: 3'd0};
      rlen <= 3'd0;
      wleft <= '{default: 3'd0};
      wlen <= 2'd0;
    end else if (rst) begin
      for (int a = 0; a < 65536; a++) mem[a] <= 32'h00000000;
      rdata <= '{default: 32'h00000000};
      rleft <= '{default: 3'd0};
      rlen <= 3'd0;
      wleft <= '{default: 3'd0};
      wlen <= 2'd0;
    end else begin
      if (mem_we) mem[write_arg[47:32]] <= write_arg[31:0];
      rdata <= nrdata;
      rleft <= nrleft;
      rlen <= nrlen;
      wleft <= nwleft;
      wlen <= nwlen;
    end
endmodule
"#

end Ddr

/-- A simulated DDR-style memory controller (`Ddr.denot`). -/
def ddr : Extern where
  name := "ddr"
  summary := "a 2^16 x 32-bit memory behind queues of 4 reads and 2 writes, latency 4"
  iface := Ddr.iface
  denot := Ddr.denot
  verilog := Ddr.verilog

/-! ## The library -/

/-- Every extern of the library, in the order `tuna externs` lists them. -/
def all : List Extern := [tick, random, ddr]

/-- The clock on which `e` has the interface `I`, if it has it on one:
the clock of `I`'s methods, if they are all on one and `I` is `e`'s
interface on it. -/
def Extern.clockOf? (e : Extern) (I : Interface) : Option String :=
  (soleClock? I).filter fun c => e.iface c == I

/-- The extern of `lib` that an instance of `name` at interface `I` is,
with its clock: the first of that name whose interface is `I` on the
clock of `I`'s methods. -/
def findIn (lib : List Extern) (name : String) (I : Interface) : Option (Extern × String) :=
  lib.findSome? fun e => if e.name == name then (e.clockOf? I).map (e, ·) else none

/-- The library's extern for an instance of `name` at interface `I`, if
there is one, with its clock (`findIn`). -/
def find? (name : String) (I : Interface) : Option (Extern × String) := findIn all name I

/-- The library on the clock `c`, as `Oracle.ofList` takes it: each
extern's name, interface and specification on `c`. -/
def table (c : String) : List (String × (Σ I : Interface, Denot I)) :=
  all.map fun e => (e.name, ⟨e.iface c, e.denot c⟩)

/-- The oracle of `own`, a table of externs of fixed interfaces such as an
example's own, then of the library: an instance takes the first entry of
`own` of its name and interface, and otherwise the library's extern of
its name on the clock of its methods if its interface is that extern's
there (`table`), and `Denot.stuck` if there is none: `Oracle.ofList` of
`own` and then `table` on that clock, which is searched as it would be
without being built, so that a lookup builds the interface of the library's
externs of the name only and the specification of the one it finds. -/
def oracleWith (own : List (String × (Σ I : Interface, Denot I))) : Oracle :=
  ⟨fun name I =>
    match find? name I own with
    | some d => d
    | none =>
      match soleClock? I with
      | some c => library c name I all
      | none => Denot.stuck I⟩
where
  /-- The first entry of `own` for `name` at `I`, as `Oracle.ofList.find`
  takes it. -/
  find? (name : String) (I : Interface) :
      List (String × (Σ I : Interface, Denot I)) → Option (Denot I)
    | [] => none
    | (n, ⟨J, d⟩) :: rest => if h : n = name ∧ J = I then some (h.2 ▸ d) else find? name I rest
  /-- The specification on `c` of the first extern of `lib` called `name`
  whose interface on `c` is `I`, as `Oracle.ofList.find` takes it from
  `table c`. -/
  library (c name : String) (I : Interface) : List Extern → Denot I
    | [] => Denot.stuck I
    | e :: es => if h : e.name = name ∧ e.iface c = I then h.2 ▸ e.denot c else library c name I es

/-- `oracleWith` is `Oracle.ofList` of `own` and then of the library on the
clock of the instance's methods (`table`). -/
theorem oracleWith_denot (own : List (String × (Σ I : Interface, Denot I))) (name : String)
    (I : Interface) :
    (oracleWith own).denot name I =
      Oracle.ofList.find name I (own ++ ((soleClock? I).map table).getD []) := by
  have lib : ∀ (c : String) (es : List Extern), oracleWith.library c name I es =
      Oracle.ofList.find name I (es.map fun e => (e.name, ⟨e.iface c, e.denot c⟩)) := by
    intro c es
    induction es with
    | nil => rfl
    | cons e es ih => simp only [oracleWith.library, List.map_cons, Oracle.ofList.find, ih]
  induction own with
  | nil =>
    simp only [oracleWith, oracleWith.find?, List.nil_append]
    cases h : soleClock? I with
    | none => rfl
    | some c => exact lib c all
  | cons x own ih =>
    obtain ⟨n, J, d⟩ := x
    simp only [oracleWith, oracleWith.find?, List.cons_append, Oracle.ofList.find] at ih ⊢
    by_cases h : n = name ∧ J = I
    · rw [dite_eq_left h, dite_eq_left h]
    · rw [dite_eq_right h, dite_eq_right h]
      exact ih

/-- The oracle of the library: the specification of a library extern, on
the clock of the instance's methods, for an instance of its name and
interface (`find?`), and `Denot.stuck` for any other. -/
def oracle : Oracle := oracleWith []

/-! ## The SystemVerilog modules -/

/-- `sv/tuna_externs.sv`: the modules of the library's externs, in the
order of `all`, after a header that says what they are, their ports and
how they are checked. The file is this text; the `verilog-externs` test
checks it, and prints it (`print`) when it has to change. -/
def verilogFile : String :=
  "// SPDX-FileCopyrightText: © 2024-2026 Austin Seipp\n" ++
  "// SPDX-License-Identifier: Apache-2.0\n\n" ++
  "// The SystemVerilog modules of the library's externs (Tuna/Externs.lean), one\n" ++
  "// per extern and named as it, which `tuna verilog` instantiates for every\n" ++
  "// instance of a library extern and appends with `--externs`. Each is a direct\n" ++
  "// transcription of the extern's Lean specification, its `Denot`: the same\n" ++
  "// state, the same results, the commit in the same order.\n" ++
  "//\n" ++
  "// The ports (`Tuna.Verilog.libraryPorts`): `clk`, the instance's clock; `rst`,\n" ++
  "// synchronous and active high, the OR of the design's synchronous resets on\n" ++
  "// that clock, and `arst`, asynchronous and active high, the OR of its\n" ++
  "// asynchronous ones, since a reset reaches an instance only if it is declared\n" ++
  "// on the instance's clock, as in the semantics; per value method `m`, `m_arg`\n" ++
  "// (left out when `m` takes unit) and `m_ret`; per action method `m`,\n" ++
  "// `m_rdy_arg` (left out for unit) and `m_rdy`, whether `m` would accept that\n" ++
  "// argument, then `m_en` and `m_arg` (left out for unit), the call the cycle\n" ++
  "// commits. Results and readiness are functions of the state the cycle started\n" ++
  "// in, never of the cycle's calls. At a rising edge of `clk` a module applies\n" ++
  "// the cycle's calls in method order, each to the state the one before left, a\n" ++
  "// call that state refuses skipped (`ExternLog.apply`), then the extern's tick,\n" ++
  "// then the reset if `rst` or `arst` is high, which puts the initial state back\n" ++
  "// and so wins; `arst` also does so at once.\n" ++
  "//\n" ++
  "// This file is `Tuna.Externs.verilogFile`, which the `verilog-externs` test\n" ++
  "// checks it against, with every module's ports. To change it, change that, and\n" ++
  "// from the root of the repository print it again into this file, F:\n" ++
  "//\n" ++
  "//   buck2 run depot-tilde//aseipp/tuna:verilog-externs--bin -- print > F\n" ++
  "//\n" ++
  "// The modules are simulated with Verilator, cycle by cycle against the\n" ++
  "// specifications, by the `rtl-dma-*` and `rtl-clockDomains-*` targets\n" ++
  "// (notes/design.md, \"Externs\").\n" ++
  String.join (all.map ("\n" ++ ·.verilog))

/-! ## What `tuna check` says of an extern -/

/-- How the methods `here` of one kind (`what`, "value" or "action"),
which a design declares, differ from `want`, which the extern `ext` has:
the methods missing, the methods `ext` does not have, the order, and per
method its argument, its result (`ret`, for value methods) and its clock,
each as `must ..., not ...`. -/
def methodsDiff (ext what : String) (want here : List (String × Ty × Option Ty × String)) :
    List String :=
  let wantNames := want.map (·.1)
  let hereNames := here.map (·.1)
  let missing := (wantNames.filter (!hereNames.contains ·)).map fun n => s!"no {what} method {n}"
  let extra := (hereNames.filter (!wantNames.contains ·)).map
    fun n => s!"{ext} has no {what} method {n}"
  let order :=
    if wantNames.filter hereNames.contains != hereNames.filter wantNames.contains then
      [s!"the {what} methods must come in the order {", ".intercalate wantNames}"]
    else []
  let sigs := here.flatMap fun (n, arg, ret, clk) =>
    match want.find? (·.1 == n) with
    | none => []
    | some (_, arg', ret', clk') =>
      (if arg = arg' then [] else
        [s!"{what} {n} must take {arg'.name}, not {arg.name}"]) ++
      (match ret, ret' with
        | some r, some r' =>
          if r = r' then [] else [s!"{what} {n} must return {r'.name}, not {r.name}"]
        | _, _ => []) ++
      (if clk = clk' then [] else [s!"{what} {n} must be on clock {clk'}, not {clk}"])
  missing ++ extra ++ order ++ sigs

/-- How the interface `here` of an instance of the extern `ext` differs
from `want`, the interface it has: `methodsDiff` for its value methods,
then for its action methods. Empty only if they are equal. -/
def ifaceDiff (ext : String) (want here : Interface) : List String :=
  let values (I : Interface) := I.values.map fun s => (s.name, s.arg, some s.ret, s.clock)
  let actions (I : Interface) := I.actions.map fun s => (s.name, s.arg, none, s.clock)
  let diff := methodsDiff ext "value" (values want) (values here) ++
    methodsDiff ext "action" (actions want) (actions here)
  -- Methods can differ only in ways the cases above do not name (a value
  -- method's result type that is equal by name but not by position, say);
  -- say at least that they differ.
  if diff.isEmpty && want != here then [s!"its interface is not {ext}'s"] else diff

/-- How the interface `here` of an instance of the library's extern `e`
differs from `e`'s on one clock: that its methods are on more than one
clock, if they are, then `ifaceDiff` against `e`'s interface on the clock
of its first method, every method of `here` taken on that clock, so that
only the methods, their order, arguments and results are compared. Empty
only if `here` is `e`'s interface on a clock. -/
def Extern.ifaceDiff (e : Extern) (here : Interface) : List String :=
  let cs := clocks here
  let c := cs.head?.getD placeholder
  let several := if cs.length ≤ 1 then []
    else [s!"methods on more than one clock, {", ".intercalate cs}, where {e.name}'s are on one"]
  several ++ Externs.ifaceDiff e.name (e.iface c) (onClock c here)

/-- The instance `p = e` as `tuna check` names it: its path joined by
dots, then `= e` if it calls the extern by another name. -/
def instanceName (p : List String) (e : String) : String :=
  let path := ".".intercalate p
  if p.getLast? = some e then path else s!"{path} = {e}"

/-- What is wrong with the extern instance at path `p` of the extern `e`
at interface `I`, given the externs of fixed interfaces that have a
meaning besides the library's (`own`, by name and interface, such as an
example's own): nothing if one of them is `e` at `I` or the library has
`e` at `I` on some clock (`find?`); otherwise how `I` differs from the
interface of the first of `own` of that name, or else from the library's
extern of that name (`Extern.ifaceDiff`), or that there is no extern of
that name. -/
def unboundOne (own : List (String × Interface)) (p : List String) (e : String)
    (I : Interface) : Option String :=
  if own.any (· == (e, I)) || (find? e I).isSome then none
  else
    let inst := instanceName p e
    match own.find? (·.1 == e), all.find? (·.name == e) with
    | some (_, J), _ =>
      some s!"{inst}: not the interface of {e}: {"; ".intercalate (ifaceDiff e J I)}"
    | none, some x =>
      some s!"{inst}: not the interface of {e}: {"; ".intercalate (x.ifaceDiff I)}"
    | none, none =>
      some (s!"{inst}: no extern named {e}; the library has " ++
        s!"{", ".intercalate (all.map (·.name))} (tuna externs)")

/-- Every extern of `D` that neither `own` nor the library gives a
meaning, with why (`unboundOne`), in the order of `Design.externs`. Such a
design cannot run: its calls of the extern abort, in `tuna run` and in the
simulator alike, which supplies stubs. -/
def unbound (own : List (String × Interface)) (D : Design) : List String :=
  D.externs.filterMap fun (p, e, I) => unboundOne own p e I

/-- The library as `tuna externs` prints it: a comment that says how to
choose an extern's clock, then for each extern a comment that says what it
is and the declaration a design file makes to use it, `extern name :
{…}`, on the clock `placeholder`, rendered at `width`. -/
def listing (width : Nat) : String :=
  "// The library's externs, each with the declaration a design makes to use it.\n" ++
  s!"// The methods of an extern are on one clock, the design's to choose: @{placeholder}\n" ++
  "// stands for it, so `extern t = tick : { value count : unit -> bits 32 @sys }`\n" ++
  "// counts the ticks of sys.\n\n" ++
  "\n".intercalate (all.map fun e =>
    s!"// {e.name}: {e.summary}\n" ++
      (Module.externLine e.name e.name (e.iface placeholder)).pretty width ++ "\n")

end Tuna.Externs
