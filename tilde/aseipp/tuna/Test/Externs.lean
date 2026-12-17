-- SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
-- SPDX-License-Identifier: Apache-2.0

module

public import Tuna.Driver
public import Tuna.Examples
-- Lets `#guard` run the specifications and the program while this module
-- elaborates.
meta import Tuna.Driver
meta import Tuna.Examples

/-!
# The library of externs

The specifications of `Tuna.Externs`, checked while this module
elaborates: each method of each extern on states, the latency of the
memory controller and its queues' refusals, and in the cycle semantics the
order of a cycle's calls and readiness on the state the cycle started in.
Then binding by name: `tuna externs`, whose declarations elaborate to the
library's interfaces, what `tuna check` says of the externs the library
does not cover, and the C++ that `tuna cpp` binds to the providers. The
library's externs are generic in their clock: a design puts each instance
on a clock of its own, and the specification and the provider count the
ticks of that clock only, and is reset by the resets of that clock only,
in the semantics, the C++ and the SystemVerilog alike. The `sim-dma` and
`sim-clockDomains` targets of `BUILD` compare the providers with these
specifications cycle by cycle.
-/

-- Exposed so that the code generator sees the definitions here as other
-- modules would, which it insists on for code whose types mention them.
@[expose] public section

open Tuna Tuna.Examples Tuna.Driver Tuna.Externs

namespace Tuna.ExternsTest

/-- Whether `sub` occurs in `s`. -/
def has (s sub : String) : Bool := (s.splitOn sub).length > 1

/-- `n` ticks of `clk` of an extern with meaning `d`. -/
def ticks {I : Interface} (d : Denot I) (n : Nat) (s : d.State) : d.State :=
  n.iterate (d.tick "clk") s

/-! ## `tick` -/

/-- `tick` on `c`. -/
abbrev tickOn (c : String) : Denot (Tick.iface c) := Tick.denot c

/-- `tick` on `clk`, as the tests below take every extern. -/
abbrev tickD : Denot (Tick.iface "clk") := tickOn "clk"

/-- `tick`'s `count`, on `c`. -/
def countM (c : String) : Fin (Tick.iface c).values.length := ⟨0, by simp [Tick.iface]⟩

/-- What `count` of `tick` on `c` reads. -/
def countOn (c : String) (s : (tickOn c).State) : Nat :=
  match (tickOn c).value (countM c) s 0 with
  | .ok v => v.toNat
  | .error _ => 0

/-- What `count` reads, on `clk`. -/
def count (s : tickD.State) : Nat := countOn "clk" s

-- Counts the ticks of `clk`, and only those; a reset clears it.
#guard count (ticks tickD 5 tickD.init) == 5
#guard count (tickD.tick "clkB" (ticks tickD 2 tickD.init)) == 2
#guard count (tickD.reset "rst" (ticks tickD 3 tickD.init)) == 0
#guard count (ticks tickD 1 (0xffffffff : BitVec 32)) == 0
#guard toString (tickD.format (ticks tickD 42 tickD.init)) == "0x0000002a#32"
-- On any clock: a `tick` on `a` counts the ticks of `a` and ignores those
-- of `b`, and one on `b` the other way round.
#guard countOn "a" ([ "a", "b", "b", "a", "b", "a"].foldl (fun s c => (tickOn "a").tick c s)
  (tickOn "a").init) == 3
#guard countOn "b" ([ "a", "b", "b", "a", "b", "a"].foldl (fun s c => (tickOn "b").tick c s)
  (tickOn "b").init) == 3
#guard countOn "a" ((tickOn "a").tick "b" ((tickOn "a").tick "a" (tickOn "a").init)) == 1
#guard countOn "a" ((tickOn "a").tick "clk" (tickOn "a").init) == 0
-- A reset of any name clears it, as the cycle semantics presents it.
#guard countOn "a" ((tickOn "a").reset "rstB" ((tickOn "a").tick "a" (tickOn "a").init)) == 0

/-! ## `random` -/

/-- `random` on `clk`. -/
abbrev randomD : Denot (Random.iface "clk") := Random.denot "clk"

/-- `random`'s `value`. -/
def valueM : Fin (Random.iface "clk").values.length := ⟨0, by decide⟩

/-- What `value` reads. -/
def value (s : randomD.State) : Nat :=
  match randomD.value valueM s 0 with
  | .ok v => v.toNat
  | .error _ => 0

/-- The state after `seed v`. -/
def seed (v : BitVec 32) (s : randomD.State) : randomD.State :=
  (randomD.action ⟨0, by decide⟩ s v).toOption.getD s

-- Marsaglia's xorshift32 from 0x12345678, as the C++ provider computes it
-- with `uint32_t` shifts.
#guard [0, 1, 2, 3].map (fun n => value (ticks randomD n randomD.init)) ==
  [0x12345678, 0x87985aa5, 0x155b24a3, 0x4820f4c4]
-- `seed v` makes the next cycle read `xorshift32 v`; `seed 0` restarts from
-- the initial seed, and so does a reset.
#guard value (randomD.tick "clk" (seed 0x87985aa5 (ticks randomD 7 randomD.init))) == 0x155b24a3
#guard value (seed 0 (ticks randomD 7 randomD.init)) == 0x12345678
#guard value (randomD.reset "rst" (ticks randomD 7 randomD.init)) == 0x12345678
#guard value (randomD.tick "clkB" randomD.init) == 0x12345678
/-- The state of `random` on `fast` after a tick of `c`, from the start. -/
def fastAfter (c : String) : BitVec 32 := (Random.denot "fast").tick c (Random.denot "fast").init

-- On another clock, the ticks of that clock step it, and those of `clk` not.
#guard fastAfter "clk" == Random.seed0 && fastAfter "fast" == Random.xorshift32 Random.seed0

/-! ## `ddr` -/

/-- `ddr` on `clk`. -/
abbrev ddrD : Denot (Ddr.iface "clk") := Ddr.denot "clk"

/-- The state after action method `m` of the controller (0 `deq`, 1
`read`, 2 `write`) with the argument `v`, or none if it refuses. -/
def act (m : Nat) (v : Nat) (s : Ddr.State) : Option Ddr.State :=
  match m with
  | 0 => (ddrD.action ⟨0, by decide⟩ s 0).toOption
  | 1 => (ddrD.action ⟨1, by decide⟩ s (BitVec.ofNat _ v)).toOption
  | _ => (ddrD.action ⟨2, by decide⟩ s (BitVec.ofNat _ v)).toOption

/-- `read a`. -/
def read (a : Nat) (s : Ddr.State) : Option Ddr.State := act 1 a s

/-- `write (a ++ d)`. -/
def write (a d : Nat) (s : Ddr.State) : Option Ddr.State := act 2 (a * 2 ^ 32 + d) s

/-- `deq`. -/
def deq (s : Ddr.State) : Option Ddr.State := act 0 0 s

/-- `ddr`'s `valid`. -/
def validM : Fin (Ddr.iface "clk").values.length := ⟨0, by decide⟩

/-- `ddr`'s `data`. -/
def dataM : Fin (Ddr.iface "clk").values.length := ⟨1, by decide⟩

/-- What `valid` and `data` read. -/
def response (s : Ddr.State) : Nat × Nat :=
  match ddrD.value validM s 0, ddrD.value dataM s 0 with
  | .ok v, .ok d => (v.toNat, d.toNat)
  | _, _ => (2, 0)

/-- `n` ticks of `clk`. -/
def tk (n : Nat) (s : Ddr.State) : Ddr.State := ticks ddrD n s

/-- The initial state. -/
def s₀ : Ddr.State := ddrD.init

/-- A state with `0x2a` at address 5 and `0x2b` at 6, and the write queue
drained. -/
def written : Ddr.State :=
  tk 4 ((write 5 0x2a s₀ >>= write 6 0x2b).getD s₀)

-- Latency: a read is ready 4 ticks after its call (the first is the tick of
-- its own cycle), with the data at its address when it was called.
#guard [0, 1, 2, 3, 4, 5].map (fun n => response (tk n ((read 5 written).getD s₀))) ==
  [(0, 0), (0, 0), (0, 0), (0, 0), (1, 0x2a), (1, 0x2a)]
-- A write changes the memory at once, for the reads that come after it,
-- and leaves its queue after 4 ticks.
#guard (write 5 0x2a s₀).map (·.lookup 5) == some 0x2a
#guard (write 5 0x2a s₀).map (fun s => (tk 3 s).writes) == some [1]
#guard (write 5 0x2a s₀).map (fun s => (tk 4 s).writes) == some []
-- Responses come in the order of the reads, and `deq` takes the oldest.
#guard ((read 5 written >>= read 6 >>= fun s => some (tk 4 s)) >>= deq).map response == some (1, 0x2b)
-- Full queues refuse: a fifth read, a third write, and a `deq` with no
-- response ready.
#guard ((read 0 s₀ >>= read 1 >>= read 2 >>= read 3).map (·.reads.length)) == some 4
#guard (read 0 s₀ >>= read 1 >>= read 2 >>= read 3 >>= read 4).isNone
#guard (write 0 1 s₀ >>= write 1 2 >>= write 2 3).isNone
#guard (deq s₀).isNone && ((read 0 s₀).map (tk 3) >>= deq).isNone
-- A response waiting at the head holds its place until it is dequeued.
#guard ((read 0 s₀ >>= read 1 >>= read 2 >>= read 3).map (tk 10) >>= read 4).isNone
#guard ((read 0 s₀ >>= read 1 >>= read 2 >>= read 3).map (tk 10) >>= deq >>= read 4).isSome
-- Ordered readiness: `deq` and `read` leave later methods accepted, on
-- every clock.
example (c : String) : ∀ (m' m : Fin (Ddr.iface c).actions.length), m' < m →
    ∀ (s s' : (Ddr.denot c).State)
    (a' : (Ddr.iface c).actions[m'].arg.denote) (a : (Ddr.iface c).actions[m].arg.denote),
    (Ddr.denot c).action m' s a' = .ok s' → (∃ t, (Ddr.denot c).action m s a = .ok t) →
    ∃ t, (Ddr.denot c).action m s' a = .ok t :=
  Ddr.ready_ordered c
-- A reset empties everything; another clock changes nothing.
/-- The state after a reset. -/
def reset (s : Ddr.State) : Ddr.State := ddrD.reset "rst" s

/-- The state after a tick of another clock. -/
def tickB (s : Ddr.State) : Ddr.State := ddrD.tick "clkB" s

#guard reset written == s₀ && tickB written == written
/-- A tick of `c` of `ddr` on `slow`. -/
def slowTick (c : String) (s : Ddr.State) : Ddr.State := (Ddr.denot "slow").tick c s

-- On the clock `slow`, the latency counts the ticks of `slow` only.
#guard ((read 5 written).map fun s => (slowTick "clk" s).reads) == some [(0x2a, 4)]
#guard ((read 5 written).map fun s => (slowTick "slow" s).reads) == some [(0x2a, 3)]
-- The state on one line, at most 8 entries of the memory.
#guard ((read 5 written).map fun s => ddrD.format (tk 1 s) |>.pretty) ==
  some ("(reads [0x0000002a#32 in 3], writes [], " ++
    "mem [0x0005#16: 0x0000002a#32, 0x0006#16: 0x0000002b#32])")
#guard (ddrD.format ((List.range 9).foldl (fun s a => (write a a (tk 4 s)).getD s) s₀)).pretty ==
  "(reads [], writes [in 4], mem [0x0000#16: 0x00000000#32, 0x0001#16: 0x00000001#32, " ++
    "0x0002#16: 0x00000002#32, 0x0003#16: 0x00000003#32, 0x0004#16: 0x00000004#32, " ++
    "0x0005#16: 0x00000005#32, 0x0006#16: 0x00000006#32, 0x0007#16: 0x00000007#32, ...])"

/-! ## The controller in the cycle semantics -/

/-- The declaration of an instance `mem` of the library's `ddr` on `clk`. -/
def ddrDecl : String := (Module.externLine "mem" "ddr" (Ddr.iface "clk")).pretty 1000

/-- A design over a controller `mem` and a register `x`, with the rules
`rules` scheduled as `sched`. -/
def withDdr (rules sched : String) : String :=
  s!"design order\nclock clk\nmodule top : \{}\n  reg x : bits 32 @clk = 0\n  {ddrDecl}\n" ++
    rules ++ s!"  schedule clk = [{sched}]\n"

/-- The lines of `tuna run --plain` on the design `text`, for `n` cycles. -/
def plain (text : String) (n : Nat) : List String :=
  (exec ["run", "--plain", "o.tuna", toString n] [("o.tuna", .ok text)]).out.splitOn "\n"

/-- A rule `name` with the body `body`, one line. -/
def rule (name body : String) : String := s!"  rule {name} @clk =\n    {body}\n"

/-- A read of address 5, and a write of `0x2a` there. -/
def rd : String := rule "rd" "mem.read(0x0005#16)"
def wr : String := rule "wr" "mem.write(0x0005#16, 0x0000002a#32)"

-- In method order a read and a write of one cycle both fire, and the read
-- does not see the write: the commit applies `read`, then `write`. The read
-- of the next cycle does.
#guard (plain (withDdr (rd ++ wr) "rd; wr") 2).drop 3 ==
  ["tick 1 clk: fired rd wr",
   "  x = 0x00000000#32",
   "  mem = (reads [0x00000000#32 in 3], writes [in 3], mem [0x0005#16: 0x0000002a#32])",
   "tick 2 clk: fired rd wr",
   "  x = 0x00000000#32",
   "  mem = (reads [0x00000000#32 in 2, 0x0000002a#32 in 3], writes [in 2, in 3], " ++
     "mem [0x0005#16: 0x0000002a#32])", ""]
-- Out of method order, the read aborts.
#guard (plain (withDdr (rd ++ wr) "wr; rd") 1).contains
  "tick 1 clk: fired wr; failed rd (mem.read after mem.write in the cycle)"
-- A value call after an action call of an earlier rule of the cycle
-- aborts; in the same rule, after the value call, the action call is fine.
#guard (plain (withDdr (rd ++ rule "look" "x.wr0(mem.data)") "rd; look") 1).contains
  "tick 1 clk: fired rd; failed look (mem.data after an action call earlier in the cycle)"
#guard (plain (withDdr (rule "take" "x.wr0(mem.data); mem.deq()" ++ rd) "take; rd") 6).contains
  "tick 6 clk: fired take rd"
-- Readiness is asked of the state the cycle started in: with the read
-- queue full, a read refuses in the cycle that dequeues, and is accepted in
-- the next.
#guard ((plain (withDdr (rule "take" "x.wr0(mem.data); mem.deq()" ++ rd) "take; rd") 6).filter
    (·.startsWith "tick")) ==
  ["tick 1 clk: fired rd; failed take (in mem.deq: abort)",
   "tick 2 clk: fired rd; failed take (in mem.deq: abort)",
   "tick 3 clk: fired rd; failed take (in mem.deq: abort)",
   "tick 4 clk: fired rd; failed take (in mem.deq: abort)",
   "tick 5 clk: fired take; failed rd (in mem.read: abort)",
   "tick 6 clk: fired take rd"]

/-! ## Binding by name -/

-- The library, by name and interface on one clock, any one.
#guard Externs.all.map (·.name) == ["tick", "random", "ddr"]
#guard (Externs.find? "ddr" (Ddr.iface "clk")).map (fun (e, c) => (e.name, c)) == some ("ddr", "clk")
#guard (Externs.find? "ddr" (Ddr.iface "sys")).map (fun (e, c) => (e.name, c)) == some ("ddr", "sys")
#guard (Externs.find? "ddr" (Tick.iface "clk")).isNone && (Externs.find? "dram" (Ddr.iface "clk")).isNone
-- Every method of a library extern's interface on `c` is on `c`.
#guard Externs.all.all fun e => ["clk", "sys", "a"].all fun c => clocks (e.iface c) == [c]
-- An interface on two clocks is no library extern's.
#guard (Externs.find? "random"
  ⟨(Random.iface "a").values, (Random.iface "b").actions⟩).isNone
#guard soleClock? (Ddr.iface "x") == some "x" && soleClock? ⟨[], []⟩ == none

-- The oracle gives an instance the specification on its clock: `t` on
-- `slow` counts the ticks of `slow`.
/-- What `count` of the oracle's `tick` on `c` reads after the ticks `cs`. -/
def oracleCount (c : String) (cs : List String) : Nat :=
  let d := oracle.denot "tick" (Tick.iface c)
  match d.value (countM c) (cs.foldl (fun s c' => d.tick c' s) d.init) 0 with
  | .ok v => v.toNat
  | .error _ => 99
#guard oracleCount "slow" ["fast", "slow", "fast", "fast", "slow"] == 2
#guard oracleCount "fast" ["fast", "slow", "fast", "fast", "slow"] == 3

-- `tuna externs` prints each with the declaration a design makes to use it,
-- on the placeholder clock, and says that the clock is the design's.
#guard exec ["externs"] == { out := listing width }
#guard ((exec ["externs"]).out.splitOn "\n").take 8 ==
  ["// The library's externs, each with the declaration a design makes to use it.",
   "// The methods of an extern are on one clock, the design's to choose: @c",
   "// stands for it, so `extern t = tick : { value count : unit -> bits 32 @sys }`",
   "// counts the ticks of sys.", "",
   "// tick: the number of ticks of its clock so far, modulo 2^32; a reset clears it",
   "extern tick : { value count : unit -> bits 32 @c }", ""]
-- And the declarations elaborate to the library's interfaces on that clock.
#guard Externs.all.all fun e =>
  let decl := (Module.externLine e.name e.name (e.iface placeholder)).pretty width
  match Design.parse s!"design x\nclock {placeholder}\nmodule top : \{}\n  {decl}\n" with
  | .ok D => D.externs == [([e.name], e.name, e.iface placeholder)]
  | .error _ => false

-- `tuna check` holds the externs of a design to the library's, and an
-- example's to its own first: `dma` and `clockDomains` use the library's,
-- `pipeline` its own.
#guard exec ["check", "dma"] == { out := "dma: well formed, 0 lints\n" }
#guard unbound [] dma.design == [] && unbound [] clockDomains.design == []
#guard ((find "pipeline").map fun e => unbound e.externs e.design) == some []
-- A file has only the library: the pipeline's externs are unbound there.
#guard exec ["check", "p.tuna"] [("p.tuna", .ok pipeline.design.toString)] ==
  { out := "pipeline: well formed, 3 unbound externs, 1 lint\n" ++
      "  unbound extern: input_stream: no extern named input_stream; the library has tick, " ++
      "random, ddr (tuna externs)\n" ++
      "  unbound extern: f1: no extern named f1; the library has tick, random, ddr (tuna externs)\n" ++
      "  unbound extern: f2: no extern named f2; the library has tick, random, ddr (tuna externs)\n" ++
      "  lint: (top): register out is never read\n",
    code := 1 }

/-- `ddr`'s interface on `clk` with `f` applied to its value and action
methods. -/
def ddrWith (f : List ValueSig → List ValueSig) (g : List ActionSig → List ActionSig) :
    Interface :=
  ⟨f (Ddr.iface "clk").values, g (Ddr.iface "clk").actions⟩

-- An interface that differs from the library's says how.
#guard unboundOne [] ["q", "mem"] "ddr" (ddrWith id List.reverse) ==
  some "q.mem = ddr: not the interface of ddr: the action methods must come in the order deq, read, write"
#guard unboundOne [] ["mem"] "ddr" (ddrWith id List.tail) ==
  some "mem = ddr: not the interface of ddr: no action method deq"
#guard unboundOne [] ["mem"] "ddr" (ddrWith (· ++ [⟨"busy", .unit, .bool, "clk"⟩]) id) ==
  some "mem = ddr: not the interface of ddr: ddr has no value method busy"
#guard unboundOne [] ["mem"] "ddr"
    (ddrWith (·.map fun s => if s.name == "data" then { s with ret := .bits 64 } else s)
      (·.map fun s => if s.name == "read" then { s with arg := .bits 8 } else s)) ==
  some ("mem = ddr: not the interface of ddr: value data must return bits 32, not bits 64; " ++
    "action read must take bits 16, not bits 8")
-- Methods on two clocks: said once, and the rest compared on the clock of
-- the first method.
#guard unboundOne [] ["mem"] "ddr"
    (ddrWith id (·.map fun s => if s.name == "read" then { s with clock := "sys" } else s)) ==
  some "mem = ddr: not the interface of ddr: methods on more than one clock, clk, sys, where ddr's are on one"
#guard unboundOne [] ["mem"] "ddr"
    (ddrWith (·.map fun s => if s.name == "data" then { s with ret := .bits 64 } else s)
      (·.map fun s => if s.name == "write" then { s with clock := "b" } else s)) ==
  some ("mem = ddr: not the interface of ddr: methods on more than one clock, clk, b, where " ++
    "ddr's are on one; value data must return bits 32, not bits 64")
#guard unboundOne [] ["t"] "tick" ⟨[], [⟨"count", .unit, "clk"⟩]⟩ ==
  some "t = tick: not the interface of tick: no value method count; tick has no action method count"
-- On any one clock, it is the library's.
#guard unboundOne [] ["tick"] "tick" (Tick.iface "clk") == none
#guard unboundOne [] ["t"] "tick" (Tick.iface "sys") == none
-- An example's own extern of a library name comes first.
#guard unboundOne [("tick", Tick.iface "x")] ["t"] "tick" (Tick.iface "y") == none
#guard unboundOne [("ddr", Tick.iface "x")] ["m"] "ddr" (Tick.iface "x") == none
#guard unboundOne [("ddr", Tick.iface "x")] ["m"] "ddr" (Random.iface "x") ==
  some ("m = ddr: not the interface of ddr: no value method count; ddr has no value method value; " ++
    "ddr has no action method seed")

/-! ## The C++ providers -/

/-- The C++ program of `D` with the library `lib`, or nothing. -/
def cpp (D : Design) (lib : List Extern := Externs.all) : String :=
  (Cpp.program D lib).toOption.getD ""

-- `dma`'s instances are bound to the providers, whose header the program
-- includes; every method calls the provider, `tick` at the ticks of the
-- instance's clock, `sys`.
#guard (cpp dma.design).splitOn "\n" |>.take 8 |>.contains "#include \"tuna_externs.hpp\""
#guard ["  ::tuna::ext::ddr mem_impl;", "  ::tuna::ext::tick t_impl;",
    "  ::tuna::ext::random rng_impl;",
    "  // The library's ddr on sys, by its provider tuna::ext::ddr.",
    "  virtual bool mem_data(uint64_t arg, uint64_t& ret) { return mem_impl.data(arg, ret); }",
    "  virtual bool mem_read_ready(uint64_t arg) { return mem_impl.read_ready(arg); }",
    "  virtual bool mem_write(uint64_t arg) { return mem_impl.write(arg); }",
    "  virtual void mem_tick(clock_id c) { if (c == clock_id::sys) mem_impl.on_tick(); }",
    "  virtual void mem_reset(reset_id) { mem_impl.on_reset(); }",
    "  virtual std::string rng_show() { return rng_impl.show(); }"].all
  fun l => ((cpp dma.design).splitOn "\n").contains l
-- On two clocks, each instance's provider ticks with its own: `st` and
-- `mem` with `slow`, `ft` and `rng` with `fast`.
#guard ["  virtual void mem_tick(clock_id c) { if (c == clock_id::slow) mem_impl.on_tick(); }",
    "  virtual void st_tick(clock_id c) { if (c == clock_id::slow) st_impl.on_tick(); }",
    "  virtual void ft_tick(clock_id c) { if (c == clock_id::fast) ft_impl.on_tick(); }",
    "  virtual void rng_tick(clock_id c) { if (c == clock_id::fast) rng_impl.on_tick(); }",
    "  // The library's tick on fast, by its provider tuna::ext::tick."].all
  fun l => ((cpp clockDomains.design).splitOn "\n").contains l
-- Without the library they are stubs, and nothing is included; nor is
-- anything for a design whose externs are not the library's.
#guard !has (cpp dma.design []) "tuna_externs.hpp" && !has (cpp dma.design []) "_impl"
#guard !has (cpp pipeline.design) "tuna_externs.hpp" && !has (cpp collatz.design) "tuna_externs.hpp"
-- The program the driver prints is this one.
#guard exec ["cpp", "dma"] == { out := cpp dma.design }

/-! ## A reset reaches the externs of its own clock

In `clockDomains`, `mem` and `st` are on `slow` and `ft` and `rng` on
`fast`. The synchronous reset `rstSlow` puts `mem` and `st` back to their
initial states and leaves `ft` and `rng` as they are, through the kernel's
`Design.reset` and through a tick of `slow` that asserts it; the
asynchronous reset `rstFast`, as an event, puts `ft`, `rng` and `seen`
back and leaves `mem` and `st` alone. The simulator's commit and
`async_reset`, and the instances of the library's modules, present them
alike. -/

/-- `clockDomains` after `n` ticks of each clock, `fast` first, from its
initial state. -/
def domains (n : Nat) : clockDomains.design.State oracle :=
  (List.range n).foldl
    (fun s _ =>
      let s := (clockDomains.design.tick .fjfj oracle "fast" (.silent _) s).1
      (clockDomains.design.tick .fjfj oracle "slow" (.silent _) s).1)
    (clockDomains.design.init oracle)

/-- A state of `clockDomains`, printed. -/
def shown (s : clockDomains.design.State oracle) : String :=
  toString (clockDomains.design.formatState oracle s)

/-- What the printed state `s` shows for the instance `name`, up to the
next comma, space or brace: the whole state of a `tick` or a `random`,
`ft := 0x00000005#32`, and the start of a `ddr`'s. -/
def field (s name : String) : String :=
  (((s.splitOn s!" {name} := ").getD 1 "").takeWhile fun c =>
    c != ',' && c != ' ' && c != '\n' && c != '}').toString

/-- The fields of `tick` and `random` instances and of `seen`, and `mem`'s
read queue, of a state of `clockDomains`. -/
def fields (s : clockDomains.design.State oracle) : List (String × String) :=
  ["seen", "st", "ft", "rng"].map (fun n => (n, field (shown s) n)) ++
    [("mem", ((((shown s).splitOn "mem := (reads [").getD 1 "").takeWhile (· != ']')).toString)]

-- After five ticks of each clock, nothing is at its initial state.
#guard fields (domains 5) ==
  [("seen", "0x00000004#32"), ("st", "0x00000005#32"), ("ft", "0x00000005#32"),
   ("rng", "0x703a0788#32"),
   ("mem", "0x00000000#32, 0x00000000#32 in 1, 0x00000000#32 in 2")]
-- The kernel's `rstSlow` resets `mem` and `st`, on `slow`, and not `ft` and
-- `rng`, on `fast`, nor `seen`.
#guard fields (clockDomains.design.reset oracle "rstSlow" (domains 5)) ==
  [("seen", "0x00000004#32"), ("st", "0x00000000#32"), ("ft", "0x00000005#32"),
   ("rng", "0x703a0788#32"), ("mem", "")]
-- A tick of `slow` with `rstSlow` asserted: the same, after the tick.
#guard fields (clockDomains.design.tick .fjfj oracle "slow" (.silent _) (domains 5)
    (· == "rstSlow")).1 ==
  [("seen", "0x00000004#32"), ("st", "0x00000000#32"), ("ft", "0x00000005#32"),
   ("rng", "0x703a0788#32"), ("mem", "")]
-- A tick of `fast` does not sample `rstSlow`: `ft` and `rng` move on.
#guard fields (clockDomains.design.tick .fjfj oracle "fast" (.silent _) (domains 5)
    (· == "rstSlow")).1 ==
  fields (clockDomains.design.tick .fjfj oracle "fast" (.silent _) (domains 5)).1
-- `rstFast` between ticks: `seen`, `ft` and `rng` back, `mem` and `st` not;
-- the kernel's reset is the same.
#guard fields (clockDomains.design.asyncReset oracle "rstFast" (domains 5)) ==
  [("seen", "0x00000000#32"), ("st", "0x00000005#32"), ("ft", "0x00000000#32"),
   ("rng", "0x12345678#32"),
   ("mem", "0x00000000#32, 0x00000000#32 in 1, 0x00000000#32 in 2")]
#guard shown (clockDomains.design.reset oracle "rstFast" (domains 5)) ==
  shown (clockDomains.design.asyncReset oracle "rstFast" (domains 5))
-- `rstSlow` is synchronous: no event between ticks.
#guard shown (clockDomains.design.asyncReset oracle "rstSlow" (domains 5)) == shown (domains 5)
-- The simulator presents them alike: the commit of `slow` resets `mem` and
-- `st` with `rstSlow`, that of `fast` `ft` and `rng` with `rstFast`, and
-- `async_reset` the externs of `fast`.
#guard ["    if (rs.rstSlow) ext.mem_reset(reset_id::rstSlow);",
    "    if (rs.rstSlow) ext.st_reset(reset_id::rstSlow);",
    "    if (rs.rstFast) ext.ft_reset(reset_id::rstFast);",
    "    if (rs.rstFast) ext.rng_reset(reset_id::rstFast);",
    "      ext.ft_reset(r);", "      ext.rng_reset(r);"].all
  fun l => ((cpp clockDomains.design).splitOn "\n").contains l
#guard !has (cpp clockDomains.design) "ext.ft_reset(reset_id::rstSlow)" &&
  !has (cpp clockDomains.design) "ext.rng_reset(reset_id::rstSlow)" &&
  !has (cpp clockDomains.design) "ext.mem_reset(reset_id::rstFast)" &&
  !has (cpp clockDomains.design) "ext.st_reset(reset_id::rstFast)" &&
  !has (cpp clockDomains.design) "      ext.mem_reset(r);" &&
  !has (cpp clockDomains.design) "      ext.st_reset(r);"
-- And so do the library's modules: `rst` of the instances on `slow` is
-- `rstSlow`, `arst` of those on `fast` is `rstFast`, and no other.
#guard match clockDomains.design.toVerilog with
  | .ok v =>
    let ls := v.splitOn "\n"
    let ports (inst : String) : List String :=
      ((ls.dropWhile (!·.endsWith s!" {inst} (")).drop 1).takeWhile (· != "  );") |>.filter
        fun l => l.startsWith "    .rst(" || l.startsWith "    .arst("
    ports "mem" == ["    .rst(rstSlow),", "    .arst(1'b0),"] &&
      ports "st" == ["    .rst(rstSlow),", "    .arst(1'b0),"] &&
      ports "ft" == ["    .rst(1'b0),", "    .arst(rstFast),"] &&
      ports "rng" == ["    .rst(1'b0),", "    .arst(rstFast),"]
  | .error _ => false

end Tuna.ExternsTest
