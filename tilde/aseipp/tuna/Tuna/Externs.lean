-- SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
-- SPDX-License-Identifier: Apache-2.0

module

public import Tuna.Concrete.Pretty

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
- `bram`: a synchronous block RAM, or a ROM without its write, generic in
  its widths, its words from the instance's image: the read registered and
  read-first, no reset; its module, `tuna_bram`, is what synthesis maps to a
  device's block RAM.

**Widths.** An extern may be generic in its widths too: its `fit` says
whether a declared interface has the extern's shape and with which
parameters (`Params`), and its interface, specification, module and
provider are those of the parameters, as `bram`'s are of its address and
word widths. The externs of fixed widths (`tick`, `random`, `ddr`) have no
parameters. An instance's arguments (`ExternArgs`, `bram`'s image) go to
its specification and provider, and `tuna check` holds them to what the
extern takes (`Extern.checkArgs`).

**Clocks and resets.** A library extern is generic in its clock and its
resets: its interface and its specification are functions of a clock port
`c` and of reset ports `rs` (`Extern.iface`, `Extern.denot`), every method
on `c`, and the specification counts the ticks of `c` and ignores the
others. A design chooses them by the interface it declares, whose ports it
binds to its own (the instance's `I.clocks` and `I.resets`), which must
have one clock port, any one (`soleClock?`), every method on it, and any
reset ports: `extern t = tick : { value count : unit -> bits 32 @sys }
@(sys, rst)` is the library's `tick` on `sys` reset by `rst`
(`Extern.clockOf?`, `findIn`). `tuna externs` writes the declarations with
the placeholder clock `c` and no reset (`placeholder`). A reset puts an
extern back in its initial state, whatever the reset's name, and only a
reset port of the instance reaches it (`Module.reset`), at the commit of a
tick in which it is asserted (`Module.commitExtern`) and, for an
asynchronous one, at once too (`Design.asyncReset`): which resets reach
an instance is the design's to say, by its reset ports, in the semantics,
the simulator and the modules alike.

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
initial state, which wins: `rst`, the instance's synchronous reset ports,
at an edge, and `arst`, its asynchronous ones, at once and at every edge
while it is high. The ports are those
`Verilog.libraryPorts` derives from the interface, which
`Test/VerilogExterns.lean` checks. They are simulated with Verilator
against the specifications cycle by cycle on `dma` and `clockDomains`, by
the `rtl-*` targets (notes/design.md, "Externs").

**Adding an extern.** A specification here (an interface and a `Denot`
on any clock `c` and reset ports `rs`, whose value methods never fail,
whose `tick q` acts only when `q c` holds, whose `reset q` acts only when
`q` holds of one of `rs`, and whose `format` prints its state on one line),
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

/-- The clock ports of `I`. -/
def clocks (I : Interface) : List String := I.clocks

/-- The clock port of `I`, if it has exactly one: none if it has none or
several. A library extern is on one clock. -/
def soleClock? (I : Interface) : Option String :=
  match clocks I with
  | [c] => some c
  | _ => none

/-- `I` with every method on the clock `c`. -/
def onClock (c : String) (I : Interface) : Interface :=
  { I with values := I.values.map ({ · with clock := c })
           actions := I.actions.map ({ · with clock := c }) }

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

/-- The parameters of an instance of a library extern that is generic in
its widths, by name: `[("ADDR", 9), ("DATA", 8), ("WRITE", 1)]` for a
`bram`; none for the externs of fixed widths. -/
abbrev Params := List (String × Nat)

/-- The parameter `k` of `p`, 0 if it has none. -/
def Params.get (p : Params) (k : String) : Nat := (p.lookup k).getD 0

/-- An extern of the library: the name designs refer to it by, a line that
says what it is, its shape, its interface and its Lean specification for
each parameters and clock `c`, and its SystemVerilog module. Its C++
provider is the class of its name in namespace `tuna::ext` of `cppHeader`,
a template of the parameters `cppParams` gives.

An extern of fixed widths (`tick`, `random`, `ddr`) has no parameters: its
`fit` accepts every interface with `[]`, and its `iface` does not look at
them. An extern generic in its widths (`bram`) has a `fit` that says
whether an interface has its shape, and with which parameters, which a
design chooses by the widths it declares, as it chooses the clock. -/
structure Extern where
  name : String
  summary : String
  /-- Lines that say what interfaces the extern has, for `tuna externs`:
  none for an extern of fixed widths, whose declaration says it all. -/
  shape : List String := []
  /-- The parameters of the instance `tuna externs` declares. -/
  sample : Params := []
  /-- The parameters of the instances whose interface has the extern's
  shape, if `I` does: then `iface (fit I) c I.resets` must still be `I`
  on its clock port `c` (`Extern.clockOf?`). -/
  fit : Interface → Option Params := fun _ => some []
  /-- The interface with the parameters `p` on the clock port `c` with the
  reset ports `rs`: every method is on `c`. -/
  iface : Params → String → List ResetPort → Interface
  /-- The specification of an instance with the parameters `p` and the
  arguments `args` on the clock port `c` with the reset ports `rs`: it
  counts the ticks of `c` and ignores those of other clocks, and a reset
  of one of `rs` puts its initial state back. -/
  denot : (p : Params) → (c : String) → (rs : List ResetPort) → ExternArgs →
    Denot (iface p c rs)
  /-- The module `tuna verilog` instantiates for an instance, with the ports
  `Verilog.libraryPorts` lists for `iface (moduleParams p)`, from its comment
  to `endmodule` and a newline: a transcription of `denot`, its state, its
  results and its commit (`verilogFile`). -/
  verilog : String
  /-- The name of the module, the extern's unless it says otherwise. -/
  module : String := name
  /-- The parameters whose interface the module's ports are, for an
  instance with the parameters `p`: `p` itself, but for a ROM, whose module
  is the RAM's with its write port idle. -/
  moduleParams : Params → Params := id
  /-- The module's parameters an instance with the parameters `p` sets,
  `#(.ADDR(9), .DATA(8))`, as `(name, value)`: none for an extern of fixed
  widths. -/
  verilogParams : Params → List (String × Nat) := fun _ => []
  /-- The template arguments of the provider's class for the parameters
  `p`, `bram<9, 8>`: none for an extern of fixed widths. -/
  cppParams : Params → List Nat := fun _ => []
  /-- What is wrong with the arguments of an instance with the parameters
  `p` (`Module.extern`), if anything: by default, that it has some, since
  most externs take none. An instance with arguments its extern does not
  take is unbound (`unbound`, `tuna check`). -/
  checkArgs : Params → ExternArgs → Option String := fun _ args =>
    if args.isEmpty then none
    else some s!"takes no arguments, and is given {", ".intercalate (args.map (·.1))}"
  /-- The widths of the addresses and of the words of the memory an
  instance with the parameters `p` keeps, if it keeps one that an image
  initializes: what the elaborator reads an image for (`imageWidths?`). -/
  imageWidths : Params → Option (Nat × Nat) := fun _ => none
  /-- Whether every action method accepts every call on every state, so that
  the readiness a design asks of an instance is `1`, whatever its argument:
  the emitter then needs no `m_rdy_arg` for it, and a design may ask it of
  several arguments (`Verilog.LibraryModule.alwaysReady`). -/
  alwaysReady : Bool := false

/-! ## `tick`: a cycle counter -/

namespace Tick

/-- `count`, the number of ticks of `c` so far. -/
def iface (c : String) (rs : List ResetPort) : Interface where
  clocks := [c]
  resets := rs
  values := [⟨"count", .unit, .bits 32, c⟩]
  actions := []

/-- The number of ticks of `c` since the start or the last reset, modulo
`2 ^ 32`: `count` reads 0 in the first cycle of `c` and `n` in cycle
`n + 1`, as the pipeline example's `clock` register does. A tick of
another clock changes nothing. A reset clears it at the end of its cycle,
so the cycle after the one that asserts it reads 0. -/
def denot (c : String) (rs : List ResetPort) : Denot (iface c rs) where
  State := BitVec 32
  init := 0
  rules := []
  value
    | ⟨0, _⟩, s, _ => .ok s
    | ⟨_ + 1, h⟩, _, _ => absurd h (by simp [iface])
  action m := absurd m.isLt (by simp [iface])
  reset q s := if rs.any (q ·.name) then 0 else s
  tick q s := if q c then s + 1 else s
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
  iface _ := Tick.iface
  denot _ c rs _ := Tick.denot c rs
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
def iface (c : String) (rs : List ResetPort) : Interface where
  clocks := [c]
  resets := rs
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
def denot (c : String) (rs : List ResetPort) : Denot (iface c rs) where
  State := BitVec 32
  init := seed0
  rules := []
  value
    | ⟨0, _⟩, s, _ => .ok s
    | ⟨_ + 1, h⟩, _, _ => absurd h (by simp [iface])
  action
    | ⟨0, _⟩, _, v => .ok (if v = 0 then seed0 else v)
    | ⟨_ + 1, h⟩, _, _ => absurd h (by simp [iface])
  reset q s := if rs.any (q ·.name) then seed0 else s
  tick q s := if q c then xorshift32 s else s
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
  iface _ := Random.iface
  denot _ c rs _ := Random.denot c rs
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
def iface (c : String) (rs : List ResetPort) : Interface where
  clocks := [c]
  resets := rs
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
def denot (c : String) (rs : List ResetPort) : Denot (iface c rs) where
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
  reset q s := if rs.any (q ·.name) then {} else s
  tick q s := if q c then s.tick else s
  format s := s.format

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
  iface _ := Ddr.iface
  denot _ c rs _ := Ddr.denot c rs
  verilog := Ddr.verilog

/-! ## Digests -/

/-- The 64-bit FNV-1a hash `h` after the word `v` of `data` bits: the
`(data + 7) / 8` bytes of `v`, the least significant first (none at 0
bits), each XORed into the hash, which is then multiplied by the prime
`0x100000001b3`, modulo `2 ^ 64`. The plain trace digests a memory's
contents word by word from the offset basis `fnvBasis` (`Cpp.memDigest`),
and a `bram`'s alike (`Bram.State.digest`), as the C++ program's `entries`
and the provider's `show()` do. -/
def fnvWord (h : UInt64) (data v : Nat) : UInt64 := Id.run do
  let mut h := h
  -- 64 bits at a time, the least significant first, so that a wide word is
  -- shifted once per 64 bits rather than once per byte.
  let mut v := v
  let mut left := (data + 7) / 8
  while 0 < left do
    let word := v.toUInt64
    for k in [0:min left 8] do
      h := (h ^^^ ((word >>> (8 * k).toUInt64) &&& 0xff)) * 0x100000001b3
    v := v >>> 64
    left := left - min left 8
  return h

/-- The offset basis of 64-bit FNV-1a, the hash of nothing. -/
def fnvBasis : UInt64 := 0xcbf29ce484222325

/-- A digest as the trace prints it: `0x` and sixteen hexadecimal
digits. -/
def showDigest (h : UInt64) : String := "0x" ++ h.toBitVec.toHex

/-! ## `bram`: a block RAM, or a ROM -/

namespace Bram

/-- The address width of an instance's parameters: `2 ^ addrOf p`
words. -/
def addrOf (p : Params) : Nat := p.get "ADDR"

/-- The word width of an instance's parameters. -/
def dataOf (p : Params) : Nat := p.get "DATA"

/-- Whether the instance has a write port: a RAM, and otherwise a ROM. -/
def writable (p : Params) : Bool := p.get "WRITE" != 0

/-- The parameters of a RAM of `2 ^ a` words of `d` bits, or a ROM if not
`write`. -/
def params (a d : Nat) (write : Bool := true) : Params :=
  [("ADDR", a), ("DATA", d), ("WRITE", if write then 1 else 0)]

/-- The widest word: the C++ provider holds a word in a `uint64_t`. -/
def maxData : Nat := 64

/-- `read_resp`, the output register; `read_req`, an address of `addrOf p`
bits, a read; and, for a RAM, `write`, an address above a word, as a
memory's write. In this order: a cycle's calls take effect in method
order, so a read and a write of one cycle read the word the write
replaces. Every method is on the clock `c`. -/
def iface (p : Params) (c : String) (rs : List ResetPort) : Interface where
  clocks := [c]
  resets := rs
  values := [⟨"read_resp", .unit, .bits (dataOf p), c⟩]
  actions := ⟨"read_req", .bits (addrOf p), c⟩ ::
    if writable p then [⟨"write", .bits (addrOf p + dataOf p), c⟩] else []

/-- The parameters of the instances whose interface `I` has `bram`'s
shape: a value method `read_resp` of a word of `D` bits, an action
method `read_req` of an address of `A` bits, and optionally an action
method `write`; `A` from 1 to `Mem.maxAddr` bits and `D` from 1 to
`maxData`. That `I` is then `iface` of them (the arguments, unit and
`A + D` bits, and one clock) is `Extern.clockOf?`'s to check. -/
def fit (I : Interface) : Option Params :=
  match I.values, I.actions with
  | [v], r :: rest =>
    let a := r.arg.width
    let d := v.ret.width
    let ok := v.name == "read_resp" && r.name == "read_req" && 1 ≤ a && a ≤ Mem.maxAddr &&
      1 ≤ d && d ≤ maxData
    match rest with
    | [] => if ok then some (params a d false) else none
    | [w] => if ok && w.name == "write" then some (params a d) else none
    | _ => none
  | _, _ => none

/-- The image an instance's arguments give, its argument `image`, or none:
the entries that do not hold 0. -/
def imageOf (args : ExternArgs) : List (Nat × Nat) :=
  match args.lookup "image" with
  | some (.image es) => es
  | _ => []

/-- A RAM's state with words of `d` bits: its words that are not 0, by
address, in address order, each once (every other word is 0), and the
output register, the word the last read got. -/
structure State (d : Nat) where
  mem : List (Nat × BitVec d) := []
  out : BitVec d := 0
  deriving DecidableEq, Repr

namespace State

variable {d : Nat}

/-- The word at `a`. -/
def lookup (s : State d) (a : Nat) : BitVec d := (s.mem.lookup a).getD 0

/-- The words `mem` with `v` at `a`, in address order, without the 0s. -/
def store (a : Nat) (v : BitVec d) : List (Nat × BitVec d) → List (Nat × BitVec d)
  | [] => if v = 0 then [] else [(a, v)]
  | (b, w) :: rest =>
    if a = b then (if v = 0 then rest else (a, v) :: rest)
    else if a < b then (if v = 0 then (b, w) :: rest else (a, v) :: (b, w) :: rest)
    else (b, w) :: store a v rest

/-- The state at the start of a RAM of `2 ^ a` words of `d` bits whose
image is `img`: its words those of the image, those at addresses past the
last dropped and each cut to `d` bits (a design whose image does not fit
is unbound, `Extern.checkArgs`), every other word 0, and the output
register 0. -/
def ofImage (a d : Nat) (img : List (Nat × Nat)) : State d :=
  { mem := img.foldl (fun m (k, v) => if k < 2 ^ a then store k (BitVec.ofNat d v) m else m) [] }

/-- The digest of the `2 ^ a` words, as the plain trace digests a memory
(`fnvWord`, `Cpp.memDigest`): word by word in address order, 0 where none
is written. -/
def digest (a : Nat) (s : State d) : UInt64 := Id.run do
  let mut h := fnvBasis
  let mut rest := s.mem
  for k in [0:2 ^ a] do
    match rest with
    | (b, w) :: more =>
      if b = k then
        h := fnvWord h d w.toNat
        rest := more
      else h := fnvWord h d 0
    | [] => h := fnvWord h d 0
  return h

/-- The state on one line, as the traces print it and the C++ provider
too: the output register and the digest of the `2 ^ a` words, `(out
0x13#8, mem #fnv64 0x…)`, so that a trace says every word without listing
them every cycle. -/
def format (a : Nat) (s : State d) : String :=
  s!"(out {showBits s.out}, mem #fnv64 {showDigest (s.digest a)})"

end State

/-- A synchronous block RAM of `2 ^ A` words of `D` bits, `A = addrOf p`
and `D = dataOf p`, on the clock `c`, as an FPGA's block RAM is: one read
port whose output is a register, and one write port (a ROM has none).

| method | when | what |
| --- | --- | --- |
| `read_resp` | the cycle's start | the output register, 0 until the first read |
| `read_req a` | the commit | the output register takes the word at `a` |
| `write (a ++ w)` | the commit, after `read_req` | the word at `a` becomes `w` |

So a read of one cycle is seen by `read_resp` from the next cycle on, and
holds until the next read; a read and a write of one address in one cycle
read the word the write replaces (read-first), since the calls take effect
in method order; neither ever refuses. The words start as the image of
the instance's argument `image` (`imageOf`), every word it does not give
0. **No reset**: a reset changes neither the words nor the output
register, as a block RAM has none; the registers of the design keep the
state that a reset must clear, and a design that needs its memory cleared
writes it. Ticks change nothing (the state changes only through the
calls), so `bram` is call-driven (`Bram.callDriven`) and one rule at a
time explains its cycles. -/
def denot (p : Params) (c : String) (rs : List ResetPort) (args : ExternArgs) :
    Denot (iface p c rs) where
  State := State (dataOf p)
  init := State.ofImage (addrOf p) (dataOf p) (imageOf args)
  rules := []
  value
    | ⟨0, _⟩, s, _ => .ok s.out
    | ⟨_ + 1, h⟩, _, _ => absurd h (by simp [iface])
  action
    | ⟨0, _⟩, s, a => .ok { s with out := s.lookup a.toNat }
    | ⟨1, _⟩, s, v =>
      .ok { s with
        mem := State.store ((v.toNat >>> dataOf p) % 2 ^ addrOf p)
          (BitVec.ofNat (dataOf p) v.toNat) s.mem }
    | ⟨_ + 2, h⟩, _, _ => absurd h (by simp only [iface]; split <;> simp)
  reset _ s := s
  tick _ s := s
  format s := s.format (addrOf p)

/-- What is wrong with the arguments of an instance with the parameters
`p`: anything but an image, an entry of the image at an address past the
last word, or a word of more than its bits. -/
def checkArgs (p : Params) (args : ExternArgs) : Option String :=
  match args.filter (·.1 != "image"), args.lookup "image" with
  | (k, _) :: _, _ => some s!"takes an image only, and is given {k}"
  | [], some (.nat _) => some "takes an image, and is given a number"
  | [], some (.image es) =>
    let a := addrOf p
    let d := dataOf p
    match es.find? (2 ^ a ≤ ·.1), es.find? (2 ^ d ≤ ·.2) with
    | some (k, _), _ => some s!"its image has an entry at {k}, past its {2 ^ a} words"
    | none, some (k, v) =>
      some s!"its image has the word 0x{MemFile.hexDigits 1 v} at {k}, wider than its {d} bits"
    | none, none => none
  | [], none => none

/-- `bram`'s module: `Bram.denot` on `clk`, the clock of the instance, in
the form synthesis maps to a block RAM: an array, its initial contents from
a `$readmemh` file if `INIT_FILE` names one (`tuna images`), a read
registered at the clock's edge and a write. -/
def verilog : String := r#"// tuna_bram (Externs.Bram.denot): a block RAM of 2^ADDR words of DATA bits on
// clk, read-first: at an edge the output register takes the word at the
// address read, then the write, if any, replaces the word at its address. No
// reset reaches it: rst and arst are not read, as a block RAM has none. The
// words start as INIT_FILE says, a $readmemh file of every word (tuna images
// writes them so), or 0 without one; a ROM is an instance whose write_en is
// 1'b0.
module tuna_bram #(parameter int ADDR = 8, parameter int DATA = 32, parameter INIT_FILE = "") (
  input  logic                 clk,
  input  logic                 rst,
  input  logic                 arst,
  output logic [DATA-1:0]      read_resp_ret,
  input  logic [ADDR-1:0]      read_req_rdy_arg,
  output logic                 read_req_rdy,
  input  logic                 read_req_en,
  input  logic [ADDR-1:0]      read_req_arg,
  input  logic [ADDR+DATA-1:0] write_rdy_arg,
  output logic                 write_rdy,
  input  logic                 write_en,
  input  logic [ADDR+DATA-1:0] write_arg
);
  // The state: the words, and the output register, 0 at the start. The
  // initial block writes the words too, so the edge's block is an always,
  // not an always_ff, whose variables no other process may write. The file
  // gives every word: Yosys does not see words that a $readmemh after the
  // loop would write.
  logic [DATA-1:0] mem [0:(1<<ADDR)-1];
  logic [DATA-1:0] out = '0;
  initial
    if (INIT_FILE != "") $readmemh(INIT_FILE, mem);
    else for (int a = 0; a < (1 << ADDR); a++) mem[a] = '0;

  // read_resp: the output register. Neither action refuses.
  assign read_resp_ret = out;
  assign read_req_rdy = 1'b1;
  assign write_rdy = 1'b1;

  // The edge: the read takes the word before the write replaces it.
  always @(posedge clk) begin
    if (read_req_en) out <= mem[read_req_arg];
    if (write_en) mem[write_arg[ADDR+DATA-1:DATA]] <= write_arg[DATA-1:0];
  end
endmodule
"#

end Bram

/-- A synchronous block RAM, or a ROM, generic in its widths
(`Bram.denot`). -/
def bram : Extern where
  name := "bram"
  summary := "a block RAM of 2^A words of D bits, read registered, read-first; no reset"
  shape :=
    ["generic in its widths: A, the address's, from 1 to 20 bits, and D, the word's,",
     "from 1 to 64; write takes the address above the word; without it, a ROM; an",
     "image after the interface (= file \"rom.hex\", or the contents of a memory) gives",
     "the words at the start, every other 0; this declaration is A = 8, D = 32"]
  sample := Bram.params 8 32
  fit := Bram.fit
  iface := Bram.iface
  denot := Bram.denot
  verilog := Bram.verilog
  module := "tuna_bram"
  moduleParams p := Bram.params (Bram.addrOf p) (Bram.dataOf p)
  verilogParams p := [("ADDR", Bram.addrOf p), ("DATA", Bram.dataOf p)]
  cppParams p := [Bram.addrOf p, Bram.dataOf p]
  checkArgs := Bram.checkArgs
  imageWidths p := some (Bram.addrOf p, Bram.dataOf p)
  alwaysReady := true

/-! ## The library -/

/-- Every extern of the library, in the order `tuna externs` lists them. -/
def all : List Extern := [tick, random, ddr, bram]

/-- The parameters and the clock with which `e` has the interface `I`, if
it has it: `I`'s clock port, if it has one, and the parameters `e.fit`
finds in `I`, if `I` is `e`'s interface with them on that clock and with
`I`'s reset ports. -/
def Extern.clockOf? (e : Extern) (I : Interface) : Option (Params × String) := do
  let c ← soleClock? I
  let p ← e.fit I
  if e.iface p c I.resets == I then some (p, c) else none

/-- The extern of `lib` that an instance of `name` at interface `I` is,
with its parameters and its clock: the first of that name that has the
interface `I` (`Extern.clockOf?`). The arguments of the instance do not
take part, so that the oracle and the backends bind it alike whatever they
are; whether the extern takes them is `unbound`'s to say. -/
def findIn (lib : List Extern) (name : String) (I : Interface) :
    Option (Extern × Params × String) :=
  lib.findSome? fun e => if e.name == name then (e.clockOf? I).map (e, ·) else none

/-- The library's extern for an instance of `name` at interface `I`, if
there is one, with its parameters and clock (`findIn`). -/
def find? (name : String) (I : Interface) : Option (Extern × Params × String) :=
  findIn all name I

/-- The widths of the addresses and words of the memory that an instance
of the library's extern `name` at interface `I` keeps, if it is one whose
image initializes it (`Extern.imageWidths`): what the elaborator reads an
image written on the instance's declaration for. -/
def imageWidths? (name : String) (I : Interface) : Option (Nat × Nat) :=
  (find? name I).bind fun (e, p, _) => e.imageWidths p

/-- The oracle of `own`, a table of externs of fixed interfaces such as an
example's own, then of the library: an instance takes the first entry of
`own` of its name and interface, and otherwise the library's extern of its
name that has its interface, with the parameters and on the clock of its
methods (`Extern.clockOf?`), and its arguments, and `Denot.stuck` if there
is none: `Oracle.ofList` of `own`, then the library searched as `findIn`
searches it, building the specification of the one it finds only. -/
def oracleWith (own : List (String × (Σ I : Interface, Denot I))) : Oracle :=
  ⟨fun name I args =>
    match find? name I own with
    | some d => d
    | none =>
      match soleClock? I with
      | some c => library c name I args all
      | none => Denot.stuck I⟩
where
  /-- The first entry of `own` for `name` at `I`, as `Oracle.ofList.find`
  takes it. -/
  find? (name : String) (I : Interface) :
      List (String × (Σ I : Interface, Denot I)) → Option (Denot I)
    | [] => none
    | (n, ⟨J, d⟩) :: rest => if h : n = name ∧ J = I then some (h.2 ▸ d) else find? name I rest
  /-- The specification on `c`, with `I`'s reset ports and `args`, of the
  first extern of `lib` called `name` that has the interface `I` on `c`
  with the parameters its `fit` finds. -/
  library (c name : String) (I : Interface) (args : ExternArgs) : List Extern → Denot I
    | [] => Denot.stuck I
    | e :: es =>
      if e.name = name then
        match e.fit I with
        | some p =>
          if h : e.iface p c I.resets = I then h ▸ e.denot p c I.resets args
          else library c name I args es
        | none => library c name I args es
      else library c name I args es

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
  "// per extern and named as it (`bram`'s `tuna_bram`), which `tuna verilog`\n" ++
  "// instantiates for every instance of a library extern and appends with\n" ++
  "// `--externs`. Each is a direct transcription of the extern's Lean\n" ++
  "// specification, its `Denot`: the same state, the same results, the commit in\n" ++
  "// the same order. A module of an extern generic in its widths has them as\n" ++
  "// parameters, which an instance sets (`#(.ADDR(9), .DATA(8))`), and a block\n" ++
  "// RAM's has the `$readmemh` file of its image (`INIT_FILE`, `tuna images`).\n" ++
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
  "// specifications, by the `rtl-dma-*`, `rtl-clockDomains-*`, `rtl-bramTest-*`\n" ++
  "// and `rtl-bram-*` targets (notes/design.md, \"Externs\").\n" ++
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
from `want`, the interface it has: its clock ports, its reset ports, then
`methodsDiff` for its value methods, then for its action methods. Empty
only if they are equal. -/
def ifaceDiff (ext : String) (want here : Interface) : List String :=
  let values (I : Interface) := I.values.map fun s => (s.name, s.arg, some s.ret, s.clock)
  let actions (I : Interface) := I.actions.map fun s => (s.name, s.arg, none, s.clock)
  let resetsOf (I : Interface) : List String := I.resets.map fun r =>
    s!"{r.name} : {match r.kind with | .sync => "sync" | .async => "async"} @{r.clock}"
  let ports :=
    (if want.clocks = here.clocks then []
     else [s!"its clock ports must be {", ".intercalate want.clocks}, " ++
       s!"not {", ".intercalate here.clocks}"]) ++
    (if want.resets = here.resets then []
     else [s!"its reset ports must be {Surface.listing (resetsOf want)}, " ++
       s!"not {Surface.listing (resetsOf here)}"])
  let diff := ports ++ methodsDiff ext "value" (values want) (values here) ++
    methodsDiff ext "action" (actions want) (actions here)
  -- Methods can differ only in ways the cases above do not name (a value
  -- method's result type that is equal by name but not by position, say);
  -- say at least that they differ.
  if diff.isEmpty && want != here then [s!"its interface is not {ext}'s"] else diff

/-- How the interface `here` of an instance of the library's extern `e`
differs from `e`'s on one clock: that it has no clock port, if it has
none, and otherwise `ifaceDiff` against `e`'s interface on its first clock
port with its reset ports, so that its clock ports, its methods, their
order, arguments, results and clocks are compared. Empty only if `here` is
`e`'s interface on a clock. -/
def Extern.ifaceDiff (e : Extern) (here : Interface) : List String :=
  match clocks here with
  | [] => [s!"no clock port, where {e.name} has one"]
  | c :: _ =>
  match e.fit here with
  | some p => Externs.ifaceDiff e.name (e.iface p c here.resets) here
  | none =>
    if e.shape.isEmpty then Externs.ifaceDiff e.name (e.iface e.sample c here.resets) here
    else
      -- A generic extern: the shape, which has no one interface to compare
      -- with.
      [s!"not one of {e.name}'s interfaces, which tuna externs describes"]

/-- The instance `p = e` as `tuna check` names it: its path joined by
dots, then `= e` if it calls the extern by another name. -/
def instanceName (p : List String) (e : String) : String :=
  let path := ".".intercalate p
  if p.getLast? = some e then path else s!"{path} = {e}"

/-- What is wrong with the extern instance at path `p` of the extern `e`
at interface `I` with the arguments `args`, given the externs of fixed
interfaces that have a meaning besides the library's (`own`, by name and
interface, such as an example's own): nothing if one of them is `e` at `I`
and `args` is empty, since they take none, or the library has `e` at `I`
on some clock (`find?`) and it takes `args` (`Extern.checkArgs`), and
otherwise why not; if neither has `e` at `I`, how `I` differs from the
interface of the first of `own` of that name, or else from the library's
extern of that name (`Extern.ifaceDiff`), or that there is no extern of
that name. The oracle and the backends bind an instance by its name and
interface alone, so that arguments an extern does not take are this
check's to report, as every other reason an instance is unbound is. -/
def unboundOne (own : List (String × Interface)) (p : List String) (e : String)
    (I : Interface) (args : ExternArgs := []) : Option String :=
  let inst := instanceName p e
  if own.any (· == (e, I)) then
    if args.isEmpty then none
    else some s!"{inst}: takes no arguments, and is given {", ".intercalate (args.map (·.1))}"
  else if let some (x, p, _) := find? e I then
    (x.checkArgs p args).map fun why => s!"{inst}: {why}"
  else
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
  D.externs.filterMap fun (p, e, I, args) => unboundOne own p e I args

/-- The library as `tuna externs` prints it: a comment that says how to
choose an extern's clock and resets, then for each extern a comment that
says what it is, for an extern generic in its widths what its interfaces
are (`shape`), and the declaration a design file makes to use it, `extern
name : {…} @(c)`, on the clock `placeholder` without resets (with the
parameters `sample`), rendered at `width`. -/
def listing (width : Nat) : String :=
  "// The library's externs, each with the declaration a design makes to use it.\n" ++
  "// An extern has one clock port, and any reset ports, which the declaration\n" ++
  s!"// binds to the design's: @{placeholder} and @({placeholder}) stand for its clock, so\n" ++
  "// `extern t = tick : { value count : unit -> bits 32 @sys } @(sys, rst)`\n" ++
  "// counts the ticks of sys, and starts again at 0 when rst is asserted.\n\n" ++
  "\n".intercalate (all.map fun e =>
    s!"// {e.name}: {e.summary}\n" ++ String.join (e.shape.map (s!"// " ++ · ++ "\n")) ++
      (Module.externLine e.name e.name (e.iface e.sample placeholder [])).pretty width ++ "\n")

end Tuna.Externs
