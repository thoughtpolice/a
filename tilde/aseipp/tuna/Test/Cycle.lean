-- SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
-- SPDX-License-Identifier: Apache-2.0

module

public import Tuna.Semantics.Kernel
public import Tuna.Proofs.Semantics
public import Tuna.Semantics.Force
public import Tuna.Examples
public import Test.Common
-- Lets `#guard` run both semantics on the examples while this module elaborates.
meta import Tuna.Semantics.Kernel
meta import Tuna.Semantics.Force
meta import Tuna.Examples
meta import Test.Common

/-!
# The cycle semantics

Kôika's cycle semantics on the example designs, each check citing the
claim of the paper (Bourgeat et al., *The Essence of Bluespec*, PLDI 2020)
it reproduces: which rules of a schedule fire together in a cycle, which
abort and why, how values forward between rules through the ports, and
what the registers hold after the cycle. Also: modules with methods,
externs, inputs and outputs, two clocks with their resets, externs
sampling resets, externs on two clocks that the resets of their own clock
reach and those of the other do not (`resetDomains`), resets read as values
(`resetLevels`), the modes, the printed log, and a few facts proved for
every state.
-/

-- Exposed so that the code generator sees the designs defined here as other
-- modules would, which it insists on for code whose types mention them.
@[expose] public section

open Tuna Tuna.Examples Tuna.Test

/-! ## Helpers -/

/-- `n` ticks of `clk` without inputs or resets from `s`: after each, the
registers and the rules that fired and failed. -/
def ticks (O : Oracle) (D : Design) (n : Nat) (s : D.State O) (mode : Mode := .fjfj) :
    List (List (String × Nat) × Fired) :=
  (D.runCycles mode O (List.replicate n .silent) s).2.map fun step =>
    (regs O D step.state, (step.result.map (·.fired)).getD .empty)

/-- One tick of `clk` without inputs or resets from `s`: the registers after
it and the rules that fired and failed. -/
def tick₁ (O : Oracle) (D : Design) (s : D.State O) (mode : Mode := .fjfj) :
    List (String × Nat) × Fired :=
  match D.tick mode O "clk" (.silent _) s with
  | (s', r) => (regs O D s', r.fired)

/-- The log of one tick of `clk` without inputs or resets from `s`,
printed. -/
def tickLog (O : Oracle) (D : Design) (s : D.State O) (mode : Mode := .fjfj) : String :=
  toString (D.formatLog (D.tick mode O "clk" (.silent _) s).2.log)

/-- `Fired` from the names of the rules that fired and those that failed. -/
def fired (ok : List String) (failed : List (String × Failure) := []) : Fired := ⟨ok, failed⟩

/-! ## Kôika §2.1: `collatz` with port 0 only

From 7: odd, so `multiply` writes 22 (`divide` reads 7 and writes
nothing). From 22: `divide` writes 11, and `multiply`, which reads `r`
through port 0 after `divide` wrote it, aborts (Kôika's Read0): the two
rules never both write in a cycle. From 11: 34. -/

#guard ticks O₀ collatz.design 3 (collatz.design.init O₀) ==
  [([("r", 22)], fired ["divide", "multiply"]),
   ([("r", 11)], fired ["divide"] [("multiply", .read0AfterWrite "r")]),
   ([("r", 34)], fired ["divide", "multiply"])]

-- `Design.cycles` gets to the same state.
#guard regs O₀ collatz.design (collatz.design.cycles .fjfj O₀ 3 (collatz.design.init O₀)).1 ==
  [("r", 34)]
#guard ((collatz.design.cycles .fjfj O₀ 3 (collatz.design.init O₀)).2.map (·.fired)) ==
  (ticks O₀ collatz.design 3 (collatz.design.init O₀)).map (·.2)

/-! ## Kôika §2.3: `collatzEhr`

The paper's three bullets. A rule that writes nothing still succeeds,
and the paper counts it as not firing ("there is no difference between a
rule that fails and an empty rule", §3.2), so what fired is read off the
log: `divide` writes port 0 and `multiply` port 1. -/

/-- `r` of `collatzEhr`. -/
def ehrR : Fin collatzEhr.scope.length := ⟨0, by decide⟩

/-- `collatzEhr` holding `v`. -/
def ehrFrom (v : BitVec 8) : collatzEhr.design.State O₀ :=
  updateAt (collatzEhr.design.init O₀) ehrR v

-- "If the value in r is even but not a multiple of 4, both rules fire:
-- the circuit writes 3 · (r/2) + 1 in r."
#guard (tick₁ O₀ collatzEhr.design (ehrFrom 6)).1 == [("r", 10)]
#guard tickLog O₀ collatzEhr.design (ehrFrom 6) == "r: rd0, rd1, wr0 := 0x03#8, wr1 := 0x0a#8"
-- "If the value in r is a multiple of 4, only the first rule fires: the
-- circuit writes r/2 in r."
#guard (tick₁ O₀ collatzEhr.design (ehrFrom 8)).1 == [("r", 4)]
#guard tickLog O₀ collatzEhr.design (ehrFrom 8) == "r: rd0, rd1, wr0 := 0x04#8"
-- "If the value in r is odd, only the second rule fires: the circuit
-- writes 3 · r + 1 in r."
#guard (tick₁ O₀ collatzEhr.design (ehrFrom 7)).1 == [("r", 22)]
#guard tickLog O₀ collatzEhr.design (ehrFrom 7) == "r: rd0, rd1, wr1 := 0x16#8"
-- Neither rule aborts in any of the three.
#guard [6, 7, 8].all fun v =>
  (tick₁ O₀ collatzEhr.design (ehrFrom v)).2 == fired ["divide", "multiply"]

/-! ## Kôika §2.3: `fwd`

"[`check_r`] may read register `r` using `rd1`. Doing so, it observes the
value written by `inc_r`, if any, or the initial value of `r` otherwise."
"If `check_r` attempted to read register `r` by `rd0`, it would abort." -/

/-- `r` of `fwd`. -/
def fwdR : Fin fwd.scope.length := ⟨0, by decide⟩

/-- `fwd` with `r` holding `v`. -/
def fwdFrom (v : BitVec 3) : fwd.design.State O₀ := updateAt (fwd.design.init O₀) fwdR v

-- `inc_r` writes 4 and `check_r` sees it through port 1.
#guard tick₁ O₀ fwd.design (fwdFrom 3) == ([("r", 4), ("s", 4)], fired ["inc_r", "check_r"])
-- `inc_r` writes nothing, and `check_r` reads 5, odd, and writes nothing.
#guard tick₁ O₀ fwd.design (fwdFrom 5) == ([("r", 5), ("s", 0)], fired ["inc_r", "check_r"])
#guard tickLog O₀ fwd.design (fwdFrom 5) == "r: rd0, rd1"

namespace fwdRd0

/-- `rule check_r = let v = r.rd0 in if even(v) then s.wr0(v)`: `fwd`'s
`check_r` reading through port 0. -/
def check_r : Rule fwd.scope where
  name := "check_r"
  clock := "clk"
  body := .let_ "v" (.rd .p0 0) (.ifThen (isEven (.var .here)) (.wr .p0 1 (.var .here)))

/-- `fwd` with that `check_r`. -/
def design : Design where
  name := "fwdRd0"
  iface := .onClocks ["clk"]
  top := .node' (.noMethods [fwd.inc_r, check_r] (Body.singleClock "clk" [.ruleAt 0, .ruleAt 1]))
    (.cons "r" (.reg fwd.r) (.cons "s" (.reg fwd.s) .nil))

end fwdRd0

#guard tick₁ O₀ fwdRd0.design (updateAt (fwdRd0.design.init O₀) fwdR 3#3) ==
  ([("r", 4), ("s", 0)], fired ["inc_r"] [("check_r", .read0AfterWrite "r")])
-- When `inc_r` does not write, the port-0 read is fine.
#guard tick₁ O₀ fwdRd0.design (updateAt (fwdRd0.design.init O₀) fwdR 6#3) ==
  ([("r", 6), ("s", 6)], fired ["inc_r", "check_r"])

/-! ## Kôika §2.2: `blocked` and `parallel`

"In the blocked schedule, `read_r` will never actually be performed
because it will be preempted by `write_r` each cycle." In `parallel`, "it
is safe to run both rules in the same cycle: the effect will be just the
same as if we had executed `read_r`, waited until the next cycle, and
executed `write_r`". -/

#guard ticks O₀ blocked.design 3 (blocked.design.init O₀) ==
  List.replicate 3 ([("r", 2), ("s", 0)], fired ["write_r"] [("read_r", .read0AfterWrite "r")])

-- `s` gets `inc` of the `r` the cycle started with, and `r` gets 2.
#guard ticks O₀ parallel.design 2 (parallel.design.init O₀) ==
  [([("r", 2), ("s", 1)], fired ["read_r", "write_r"]),
   ([("r", 2), ("s", 3)], fired ["read_r", "write_r"])]

/-! ## Kôika §2.1: `aborts` and `conditionalAbort`

"The whole rule is canceled atomically (in the example above, this
implies that the write to `r` will not be performed either)." The second
action call on `s` aborts the rule (α) before the register's port is
asked, as in the kernel; the paper's Write0 would abort it too. -/

#guard [Mode.fjfj, .strict].all fun mode =>
  tick₁ O₀ aborts.design (aborts.design.init O₀) mode ==
    ([("r", 0), ("s", 0)], fired [] [("aborts", .repeatedActionCall "s")])

/-- `r` of `conditionalAbort`. -/
def condR : Fin conditionalAbort.scope.length := ⟨0, by decide⟩

/-- `s` of `conditionalAbort`. -/
def condS : Fin conditionalAbort.scope.length := ⟨1, by decide⟩

/-- `conditionalAbort` with `r` and `s` set; `t` is 0. -/
def condState (r s : BitVec 8) : conditionalAbort.design.State O₀ :=
  updateAt (updateAt (conditionalAbort.design.init O₀) condR r) condS s

-- "A double write happens conditionally when `r` and `s` both hold the
-- value 0, in which case the rule aborts, though otherwise it succeeds."
#guard tick₁ O₀ conditionalAbort.design (condState 0 0) ==
  ([("r", 0), ("s", 0), ("t", 0)], fired [] [("conditional_abort", .repeatedActionCall "t")])
#guard [Mode.fjfj, .strict].all fun mode =>
  tick₁ O₀ conditionalAbort.design (condState 0 1) mode ==
    ([("r", 0), ("s", 1), ("t", 1)], fired ["conditional_abort"])

/-! ## Kôika §4: `oraat`

"This program assigns (x + 1) − 1 to register x and x + 1 to register y.
This result (obtained by running multiple rules in a single cycle)
respects one-rule-at-a-time semantics, because the same result can be
obtained by running one rule per cycle, in the order specified by the
scheduler." The kernel run of `incr; copy; decr` is that sequence: an
instance of Theorem 1. -/

/-- `x` of `oraat`. -/
def oraatX : Fin oraat.scope.length := ⟨0, by decide⟩

/-- `oraat` with `x = 5`. -/
def oraat5 : oraat.design.State O₀ := updateAt (oraat.design.init O₀) oraatX 5#8

#guard tick₁ O₀ oraat.design oraat5 == ([("x", 5), ("y", 6)], fired ["incr", "copy", "decr"])
#guard .ok (tick₁ O₀ oraat.design oraat5).1 ==
  after O₀ oraat.design (oraat.design.run .fjfj O₀ [.fire "incr", .fire "copy", .fire "decr"] oraat5)
#guard tickLog O₀ oraat.design oraat5 ==
  "x: rd0, rd1, wr0 := 0x06#8, wr1 := 0x05#8\ny: wr0 := 0x06#8"

/-! ## Kôika §5: `pipeline`

"From the second cycle on, the circuit simultaneously performs `do_f1` and
`do_f2` on each cycle (on the first cycle, only `do_f1` can fire, since
there is no value in the pipeline for `do_f2` to dequeue and process)."

With `input_stream` the identity, `f1 = (· + 1)` and `f2 = (· * 2)`: in
cycle `n` (from 1), `feed_pipeline` reads `clock = n - 1`, so it writes
`clock := n` and `input := n - 1` through port 0; `do_f1` reads that
`input` through port 1, the value forwarded, and writes `r := n`. In cycle
`n ≥ 2`, `do_f2` reads `r = n - 1`, the value `do_f1` wrote in cycle
`n - 1`, and writes `out := 2 · (n - 1)`. So after cycle `k + 1`,
`out = 2 · k`. -/

/-- The pipeline's externs, `pipeline.oracle`: the input stream is the
identity on the cycle count, `f1` adds one and `f2` doubles. -/
abbrev pipeO : Oracle := pipeline.oracle

#guard ticks pipeO pipeline.design 4 (pipeline.design.init pipeO) ==
  [([("clock", 1), ("input", 0), ("r", 1), ("empty", 0), ("out", 0)],
     fired ["feed_pipeline", "do_f1"] [("do_f2", .abort)]),
   ([("clock", 2), ("input", 1), ("r", 2), ("empty", 0), ("out", 2)],
     fired ["feed_pipeline", "do_f2", "do_f1"]),
   ([("clock", 3), ("input", 2), ("r", 3), ("empty", 0), ("out", 4)],
     fired ["feed_pipeline", "do_f2", "do_f1"]),
   ([("clock", 4), ("input", 3), ("r", 4), ("empty", 0), ("out", 6)],
     fired ["feed_pipeline", "do_f2", "do_f1"])]

-- The kernel sequence of the first two cycles, one rule at a time, ends in
-- the same state.
#guard .ok (ticks pipeO pipeline.design 2 (pipeline.design.init pipeO)).getLast!.1 ==
  after pipeO pipeline.design (pipeline.design.run .fjfj pipeO
    [.fire "feed_pipeline", .fire "do_f1", .fire "feed_pipeline", .fire "do_f2", .fire "do_f1"]
    (pipeline.design.init pipeO))

-- Without an oracle the externs abort, and the failure names the call.
#guard (tick₁ O₀ pipeline.design (pipeline.design.init O₀)).2 ==
  fired [] [("feed_pipeline", .inMethod "input_stream" "apply" .abort), ("do_f2", .abort),
    ("do_f1", .inMethod "f1" "apply" .abort)]

/-! ## A module with methods: `fifoPipe`

The FIFO's `deq` and `first` use port 0 and `enq` port 1, so in a cycle
that dequeues first an enqueue can still happen (the queue of Kôika §5 as
a module). In cycle 1 the queue is empty, so only `produce` fires; from
cycle 2 on, `consume` takes what `produce` put in the cycle before and
`produce` refills the queue. `sink` after cycle `k ≥ 2` is `k - 2`. -/

#guard ticks O₀ fifoPipe.design 4 (fifoPipe.design.init O₀) ==
  [([("q.valid", 1), ("q.data", 0), ("counter", 1), ("sink", 0)],
     fired ["produce"] [("consume", .inMethod "q" "first" .abort)]),
   ([("q.valid", 1), ("q.data", 1), ("counter", 2), ("sink", 0)], fired ["consume", "produce"]),
   ([("q.valid", 1), ("q.data", 2), ("counter", 3), ("sink", 1)], fired ["consume", "produce"]),
   ([("q.valid", 1), ("q.data", 3), ("counter", 4), ("sink", 2)], fired ["consume", "produce"])]

-- The log of the second cycle, as a simulator would show it: `deq` wrote
-- `valid` through port 0, and `enq` read it through port 1, saw the
-- forwarded 0, and wrote it through port 1.
#guard tickLog O₀ fifoPipe.design (fifoPipe.design.cycles .fjfj O₀ 1 (fifoPipe.design.init O₀)).1 ==
  "q.valid: rd0, rd1, wr0 := 0x0#1, wr1 := 0x1#1\nq.data: rd0, wr0 := 0x01#8\n" ++
    "counter: rd0, wr0 := 0x02#8\nsink: wr0 := 0x00#8"

/-! ## Two FIFOs in series: `fifoPipe2`

`move` is scheduled between `consume` and `produce`: in cycle 1 only
`produce` fires, in cycle 2 `move` carries its element on, and from cycle
3 on all three fire every cycle, `sink` two cycles behind `counter`. -/

#guard ticks O₀ fifoPipe2.design 4 (fifoPipe2.design.init O₀) ==
  [([("q.q1.valid", 1), ("q.q1.data", 0), ("q.q2.valid", 0), ("q.q2.data", 0), ("counter", 1),
     ("sink", 0)],
    fired ["produce"]
      [("consume", .inMethod "q" "first" (.inMethod "q2" "first" .abort)),
       ("q.move", .inMethod "q1" "first" .abort)]),
   ([("q.q1.valid", 1), ("q.q1.data", 1), ("q.q2.valid", 1), ("q.q2.data", 0), ("counter", 2),
     ("sink", 0)],
    fired ["q.move", "produce"] [("consume", .inMethod "q" "first" (.inMethod "q2" "first" .abort))]),
   ([("q.q1.valid", 1), ("q.q1.data", 2), ("q.q2.valid", 1), ("q.q2.data", 1), ("counter", 3),
     ("sink", 0)],
    fired ["consume", "q.move", "produce"]),
   ([("q.q1.valid", 1), ("q.q1.data", 3), ("q.q2.valid", 1), ("q.q2.data", 2), ("counter", 4),
     ("sink", 1)],
    fired ["consume", "q.move", "produce"])]

/-! ## Fjfj's restriction: `fjfjViolation`

A rule may call at most one action method of an instance, in every
mode. -/

#guard [Mode.fjfj, .strict].all fun mode =>
  (tick₁ O₀ fjfjViolation.design (fjfjViolation.design.init O₀) mode).2 ==
    fired [] [("enq_deq", .repeatedActionCall "q")]

/-! ## Rules of sub-instances

A child's rules run where the parent's schedule has `inst`, and are named
with the child's path. -/

namespace nested

/-- The child's register. -/
def c : Reg := .mk' (.bits 8) 0

/-- `c`. -/
def childScope : Scope := [("c", c.iface)]

/-- `rule child_rule = c.wr0(c.rd0 + 1)` -/
def childBody : Body childScope :=
  .noMethods [⟨"child_rule", "clk", .wr .p0 0 (inc (.rd .p0 0))⟩]
    (Body.singleClock "clk" [.ruleAt 0])

/-- A module without methods that runs its own rule. -/
def child : Module (.onClocks ["clk"]) := .node' childBody (.cons "c" (.reg c) .nil)

/-- The parent's register. -/
def x : Reg := .mk' (.bits 8) 10

/-- `child`, `x`. -/
def scope : Scope := [("child", .onClocks ["clk"]), ("x", x.iface)]

/-- `rule parent_rule = x.wr0(x.rd0 + 1)` -/
def parentBody : Body scope :=
  .noMethods [⟨"parent_rule", "clk", .wr .p0 1 (inc (.rd .p0 1))⟩]
    (Body.singleClock "clk" [.ruleAt 0, .instAt 0])

/-- The parent over the child and its register. -/
def design : Design where
  name := "nested"
  iface := .onClocks ["clk"]
  top := .node' parentBody (.cons "child" child (.cons "x" (.reg x) .nil))

end nested

#guard ticks O₀ nested.design 2 (nested.design.init O₀) ==
  [([("child.c", 1), ("x", 11)], fired ["parent_rule", "child.child_rule"]),
   ([("child.c", 2), ("x", 12)], fired ["parent_rule", "child.child_rule"])]

/-! ## Externs with actions

An extern's action method may be called once per cycle; the call must be
enabled on the state the cycle started in, and takes effect at the end of
the cycle. Its value methods read the state the cycle started in. The log
shows the value methods called, then the action calls. -/

namespace accum

/-- An accumulator: `peek` reads it and `add` adds to it. -/
def iface : Interface := ⟨["clk"], [], [⟨"peek", .unit, .bits 8, "clk"⟩], [⟨"add", .bits 8, "clk"⟩]⟩

/-- What the accumulator means: a byte, read by `peek` and added to by
`add`. -/
def denot : Denot iface where
  State := BitVec 8
  init := 0
  rules := []
  value
    | ⟨0, _⟩, s, _ => .ok s
    | ⟨_ + 1, h⟩, _, _ => absurd h (by simp [iface])
  action
    | ⟨0, _⟩, s, v => .ok (BitVec.add s v)
    | ⟨_ + 1, h⟩, _, _ => absurd h (by simp [iface])
  reset _ _ := 0
  tick _ s := s
  format s := repr s

/-- The oracle with the accumulator. -/
def O : Oracle := .ofList [("accum", ⟨iface, denot⟩)]

/-- Where `look` copies the accumulator. -/
def seen : Reg := .mk' (.bits 8) 0

/-- `acc`, `seen`. -/
def scope : Scope := [("acc", iface), ("seen", seen.iface)]

/-- `[look; add_one; add_two]`: `look` is `seen.wr0(acc.peek())`, `add_one`
is `acc.add(1)` and `add_two` is `acc.add(2)`. -/
def body : Body scope :=
  .noMethods
    [⟨"look", "clk", .wr .p0 1 (.call 0 0 .skip)⟩, ⟨"add_one", "clk", .act 0 0 (.const 1)⟩,
     ⟨"add_two", "clk", .act 0 0 (.const 2)⟩]
    (Body.singleClock "clk" [.ruleAt 0, .ruleAt 1, .ruleAt 2])

/-- The rules over the accumulator and a register. -/
def design : Design where
  name := "accum"
  iface := .onClocks ["clk"]
  top := .node' body (.cons "acc" (.extern "accum" iface []) (.cons "seen" (.reg seen) .nil))

end accum

/-- The states of `accum` after `n` ticks. -/
def accumStates (n : Nat) : List String :=
  (accum.design.runCycles .fjfj accum.O (List.replicate n .silent) (accum.design.init accum.O)).2.map
    fun step => toString (accum.design.formatState accum.O step.state)

#guard accumStates 2 == ["{ acc := 0x01#8, seen := 0x00#8 }", "{ acc := 0x02#8, seen := 0x01#8 }"]
#guard (tick₁ accum.O accum.design (accum.design.init accum.O)).2 ==
  fired ["look", "add_one"] [("add_two", .externActionTwice "acc" "add")]
#guard tickLog accum.O accum.design (accum.design.init accum.O) ==
  "acc: peek, add(0x01#8)\nseen: wr0 := 0x00#8"

/-! ### The order of an extern's ports

An extern's methods are ports in the order of its interface: its value
methods before its action methods, as a register's `rd0` before its
writes, and its action methods in the order they are declared, as `wr0`
before `wr1`. A value call aborts after an action call of an earlier rule
of the cycle (Kôika's Read0), and an action call after a call of a later
action method (Write0): the commit applies a cycle's action calls in
method order, so they must have been made in that order, the order in
which running the rules one at a time applies them. -/

namespace ports

/-- A byte: `peek` reads it, `add` adds to it and `double` doubles it, in
that order. `add` and `double` do not commute. -/
def iface : Interface :=
  ⟨["clk"], [], [⟨"peek", .unit, .bits 8, "clk"⟩], [⟨"add", .bits 8, "clk"⟩, ⟨"double", .unit, "clk"⟩]⟩

/-- What the byte means; it starts at 3. -/
def denot : Denot iface where
  State := BitVec 8
  init := 3
  rules := []
  value
    | ⟨0, _⟩, s, _ => .ok s
    | ⟨_ + 1, h⟩, _, _ => absurd h (by simp [iface])
  action
    | ⟨0, _⟩, s, v => .ok (BitVec.add s v)
    | ⟨1, _⟩, s, _ => .ok (BitVec.add s s)
    | ⟨_ + 2, h⟩, _, _ => absurd h (by simp [iface])
  reset _ s := s
  tick _ s := s
  format s := repr s

/-- The oracle with the byte. -/
def O : Oracle := .ofList [("byte", ⟨iface, denot⟩)]

/-- Where `look` copies the byte. -/
def seen : Reg := .mk' (.bits 8) 0

/-- `x`, `seen`. -/
def scope : Scope := [("x", iface), ("seen", seen.iface)]

/-- `seen.wr0(x.peek())` -/
def look : Rule scope := ⟨"look", "clk", .wr .p0 1 (.call 0 0 .skip)⟩

/-- `x.add(1)` -/
def add : Rule scope := ⟨"add", "clk", .act 0 0 (.const 1)⟩

/-- `x.double()` -/
def double : Rule scope := ⟨"double", "clk", .act 0 1 .skip⟩

/-- `x.add(1); seen.wr0(x.peek())`: a value call after an action call in
one rule, which reads the state the rule started in. -/
def addLook : Rule scope :=
  ⟨"addLook", "clk", .seq (.act 0 0 (.const 1)) (.wr .p0 1 (.call 0 0 .skip))⟩

/-- The rules `rules`, scheduled in order. -/
def design (rules : List (Rule scope)) : Design where
  name := "ports"
  iface := .onClocks ["clk"]
  top :=
    .node' (.noMethods rules (Body.singleClock "clk" ((List.finRange rules.length).map .rule)))
    (.cons "x" (.extern "byte" iface []) (.cons "seen" (.reg seen) .nil))

/-- One tick of the rules from the initial state: the state after it,
printed, and the rules that fired and failed. -/
def run (rules : List (Rule scope)) : String × Fired :=
  match (design rules).tick .fjfj O "clk" (.silent _) ((design rules).init O) with
  | (s, r) => (toString ((design rules).formatState O s), r.fired)

/-- The kernel firing `names` in order from the initial state: the state
after them, printed. -/
def kernel (rules : List (Rule scope)) (names : List String) : Except Failure String :=
  ((design rules).run .fjfj O (names.map .fire) ((design rules).init O)).map fun s =>
    toString ((design rules).formatState O s)

end ports

open ports in
-- A value call after an action call of an earlier rule aborts: in the
-- kernel, `look` would see 4, the state `add` left, but in the cycle it
-- reads 3, the state the cycle started in.
#guard run [add, look] ==
  ("{ x := 0x04#8, seen := 0x00#8 }", fired ["add"] [("look", .externValueAfterAction "x" "peek")])
open ports in
-- Before the action call it reads the state the cycle started in, as
-- the kernel does.
#guard run [look, add] == ("{ x := 0x04#8, seen := 0x03#8 }", fired ["look", "add"])
open ports in
#guard kernel [look, add] ["look", "add"] == .ok "{ x := 0x04#8, seen := 0x03#8 }"
open ports in
-- After an action call of the same rule it reads the state the rule
-- started in, in both semantics.
#guard run [addLook] == ("{ x := 0x04#8, seen := 0x03#8 }", fired ["addLook"])
open ports in
#guard kernel [addLook] ["addLook"] == .ok "{ x := 0x04#8, seen := 0x03#8 }"
open ports in
-- Action calls in method order take effect in that order: (3 + 1) · 2,
-- as in the kernel.
#guard run [add, double] == ("{ x := 0x08#8, seen := 0x00#8 }", fired ["add", "double"])
open ports in
#guard kernel [add, double] ["add", "double"] == .ok "{ x := 0x08#8, seen := 0x00#8 }"
open ports in
-- Out of method order, the later call aborts: the commit would apply
-- `add` first, (3 + 1) · 2, where the kernel gives 3 · 2 + 1.
#guard run [double, add] ==
  ("{ x := 0x06#8, seen := 0x00#8 }",
    fired ["double"] [("add", .externActionOrder "x" "add" "double")])
open ports in
#guard kernel [double, add] ["double", "add"] == .ok "{ x := 0x07#8, seen := 0x00#8 }"
open ports in
-- All of it in one cycle, and the log: value calls first, then the action
-- calls in method order.
#guard run [look, add, double] ==
  ("{ x := 0x08#8, seen := 0x03#8 }", fired ["look", "add", "double"])
open ports in
#guard tickLog O (design [look, add, double]) ((design [look, add, double]).init O) ==
  "x: peek, add(0x01#8), double(0x0#0)\nseen: wr0 := 0x03#8"
open ports in
-- A second call of one method aborts as before.
#guard (run [add, add]).2 == fired ["add"] [("add", .externActionTwice "x" "add")]

/-- The byte changes only through its calls, which it always accepts: it is
what one rule at a time with externs asks of an extern
(`Design.oraat_externs`). -/
theorem ports_callDriven : ports.denot.CallDriven where
  tick _ _ := rfl
  ready _ m _ _ _ _ _ _ _ := by
    match m with
    | ⟨0, _⟩ => exact ⟨_, rfl⟩
    | ⟨1, _⟩ => exact ⟨_, rfl⟩
    | ⟨_ + 2, h⟩ => exact absurd h (by simp [ports.iface])

/-! ## Inputs and outputs: `io`

The schedule `[action put; value get; rule bump]`: the environment drives
`put` (a port-0 write), reads `get` (a port-1 read, which sees what `put`
wrote), then `bump` adds one through port 1. -/

/-- `put`, the input of `io`. -/
def put : Fin io.design.iface.actions.length := ⟨0, by decide⟩

/-- `get`, the output of `io`. -/
def get : Fin io.design.iface.values.length := ⟨0, by decide⟩

/-- The environment driving `put` with `v`, if any. -/
def ioEnv (v : Option (BitVec 8)) : TickEnv io.design.iface :=
  { TickEnv.silent _ with actions := updateAt (TickEnv.silent _).actions put v }

/-- A tick of `io` with `put` driven with `v`: `get`, whether `put` was
called and succeeded, and the registers after. -/
def ioTick (v : Option (BitVec 8)) (s : io.design.State O₀) :
    Option (Except Failure Nat) × Option (Except Failure Unit) × List (String × Nat) :=
  match io.design.tick .fjfj O₀ "clk" (ioEnv v) s with
  | (s', r) => ((r.out.values get).map (·.map BitVec.toNat), r.out.actions put, regs O₀ io.design s')

#guard ioTick (some 5) (io.design.init O₀) == (some (.ok 5), some (.ok ()), [("v", 6)])
#guard ioTick none (io.design.tick .fjfj O₀ "clk" (ioEnv (some 5)) (io.design.init O₀)).1 ==
  (some (.ok 6), none, [("v", 7)])
-- Silent ticks still read the output.
#guard ((io.design.cycles .fjfj O₀ 2 (io.design.init O₀)).2.map fun r =>
    (r.out.values get).map (·.map BitVec.toNat)) == [some (.ok 0), some (.ok 1)]

/-! ## Clocks and resets: `twoClocks`

A tick of one clock runs that clock's schedule and commits that clock's
registers only. A synchronous reset takes effect when a tick of its clock
samples it; an asynchronous one also takes effect on its own, between
ticks. -/

/-- The registers of `twoClocks` after each event, from the initial state. -/
def twoRun (events : List (Design.CycleEvent twoClocks.design)) : List (List (String × Nat)) :=
  (twoClocks.design.runCycles .fjfj O₀ events (twoClocks.design.init O₀)).2.map fun step =>
    regs O₀ twoClocks.design step.state

/-- Asserts the resets in `rs`. -/
def asserted (rs : List String) : String → Bool := fun r => rs.contains r

#guard twoRun
    [.silent "clkA", .silent "clkA", .silent "clkB", .silent "clkB", .asyncReset "rstA",
     .tick "clkB" (.silent _) (asserted ["rstA"]), .tick "clkA" (.silent _) (asserted ["rstA"]),
     .asyncReset "rstB"] ==
  [[("a", 1), ("s1", 0), ("s2", 0)],
   [("a", 2), ("s1", 0), ("s2", 0)],
   -- `sync2` shifts `s1` into `s2`, then `sync1` reads `a` across clock
   -- domains into `s1`.
   [("a", 2), ("s1", 2), ("s2", 0)],
   [("a", 2), ("s1", 2), ("s2", 2)],
   -- `rstA` is synchronous: nothing happens between ticks.
   [("a", 2), ("s1", 2), ("s2", 2)],
   -- A tick of `clkB` does not sample `rstA`, which is on `clkA`.
   [("a", 2), ("s1", 2), ("s2", 2)],
   -- A tick of `clkA` does: `countA` fires, and the reset wins.
   [("a", 0), ("s1", 2), ("s2", 2)],
   -- `rstB` is asynchronous.
   [("a", 0), ("s1", 0), ("s2", 0)]]

-- An asynchronous reset is also sampled at a tick of its clock, and wins
-- over the writes of the tick.
#guard twoRun [.silent "clkA", .silent "clkA", .silent "clkB",
    .tick "clkB" (.silent _) (asserted ["rstB"])] ==
  [[("a", 1), ("s1", 0), ("s2", 0)], [("a", 2), ("s1", 0), ("s2", 0)],
   [("a", 2), ("s1", 2), ("s2", 0)], [("a", 2), ("s1", 0), ("s2", 0)]]
#guard (twoClocks.design.runCycles .fjfj O₀ [.silent "clkA", .silent "clkB"]
    (twoClocks.design.init O₀)).2.map (fun step => step.result.map (·.fired)) ==
  [some (fired ["countA"]), some (fired ["sync2", "sync1"])]
-- An asynchronous reset is no tick.
#guard (twoClocks.design.runCycles .fjfj O₀ [.asyncReset "rstB"]
    (twoClocks.design.init O₀)).2.map (fun step => (step.result.map (·.fired)).isNone) == [true]

/-! ### Externs sample resets

A tick of clock `c` presents the asserted resets of `c` to every extern
connected to them, its reset ports, after its action calls and its tick
(`Module.commitExtern`), so a reset wins over the cycle's calls, as a
register's reset wins over its writes; an extern not connected to a reset
is not presented it. What a reset means to an extern it reaches is the
oracle's business: this accumulator goes to 16 at every reset it is
presented, and is connected to `rst` and not to `rst2`, a reset of
`clk2`. -/

namespace resetAcc

/-- An accumulator: `peek` reads it and `add` adds to it. -/
def iface : Interface :=
  ⟨["clk"], [⟨"rst", "clk", .sync, .high⟩], [⟨"peek", .unit, .bits 8, "clk"⟩], [⟨"add", .bits 8, "clk"⟩]⟩

/-- The accumulator, from 0; any reset it is presented sets it to 16. -/
def denot : Denot iface where
  State := BitVec 8
  init := 0
  rules := []
  value
    | ⟨0, _⟩, s, _ => .ok s
    | ⟨_ + 1, h⟩, _, _ => absurd h (by simp [iface])
  action
    | ⟨0, _⟩, s, v => .ok (BitVec.add s v)
    | ⟨_ + 1, h⟩, _, _ => absurd h (by simp [iface])
  reset _ _ := 16
  tick _ s := s
  format s := repr s

/-- The oracle with the accumulator. -/
def O : Oracle := .ofList [("accum", ⟨iface, denot⟩)]

/-- Where `look` copies the accumulator; it has no reset. -/
def seen : Reg := .mk' (.bits 8) 0

/-- `acc`, `seen`. -/
def scope : Scope := [("acc", iface), ("seen", seen.iface)]

/-- `[look; add_one]` on `clk`: `look` is `seen.wr0(acc.peek())` and
`add_one` is `acc.add(1)`. -/
def body : Body scope :=
  .noMethodsOn ["clk", "clk2"] [⟨"rst", "clk", .sync, .high⟩, ⟨"rst2", "clk2", .sync, .high⟩]
    [⟨"look", "clk", .wr .p0 1 (.call 0 0 .skip)⟩, ⟨"add_one", "clk", .act 0 0 (.const 1)⟩]
    (Body.singleClock "clk" [.ruleAt 0, .ruleAt 1])

/-- The rules over the accumulator and a register, with the synchronous
resets `rst` on `clk` and `rst2` on `clk2`, a clock without rules. -/
def design : Design where
  name := "resetAcc"
  iface := .onClocks ["clk", "clk2"] [⟨"rst", "clk", .sync, .high⟩, ⟨"rst2", "clk2", .sync, .high⟩]
  top := .node' body (.cons "acc" (.extern "accum" iface []) (.cons "seen" (.reg seen) .nil))

/-- The states after each event, from the initial state, printed. -/
def run (events : List (Design.CycleEvent design)) : List String :=
  (design.runCycles .fjfj O events (design.init O)).2.map fun step =>
    toString (design.formatState O step.state)

end resetAcc

#guard resetAcc.run
    [.silent "clk", .tick "clk" (.silent _) (asserted ["rst"]),
     .tick "clk" (.silent _) (asserted ["rst2"]), .tick "clk2" (.silent _) (asserted ["rst"]),
     .silent "clk", .tick "clk2" (.silent _) (asserted ["rst2"]), .asyncReset "rst",
     .silent "clk"] ==
  ["{ acc := 0x01#8, seen := 0x00#8 }",
   -- `rst` is sampled after the cycle's calls: `look` read 1 and `add_one`
   -- added 1, then the reset wins.
   "{ acc := 0x10#8, seen := 0x01#8 }",
   -- A tick of `clk` does not present `rst2`, a reset of `clk2`.
   "{ acc := 0x11#8, seen := 0x10#8 }",
   -- A tick of `clk2` does not present `rst`, a reset of `clk`.
   "{ acc := 0x11#8, seen := 0x10#8 }",
   -- Nothing asserted: the calls only.
   "{ acc := 0x12#8, seen := 0x11#8 }",
   -- A tick of `clk2` presents `rst2` only to the externs connected to it,
   -- and this one is not.
   "{ acc := 0x12#8, seen := 0x11#8 }",
   -- `rst` is synchronous: nothing happens between ticks.
   "{ acc := 0x12#8, seen := 0x11#8 }",
   "{ acc := 0x13#8, seen := 0x12#8 }"]
-- Both rules fire in a tick with the reset asserted: the reset does not
-- stop the extern's calls, it follows them.
#guard (resetAcc.design.tick .fjfj resetAcc.O "clk" (.silent _) (resetAcc.design.init resetAcc.O)
    (asserted ["rst"])).2.fired == fired ["look", "add_one"]
-- The kernel's reset reaches the same externs: `rst` the accumulator,
-- `rst2` nothing.
#guard toString (resetAcc.design.formatState resetAcc.O
    (resetAcc.design.reset resetAcc.O (· == "rst") (resetAcc.design.init resetAcc.O))) ==
  "{ acc := 0x10#8, seen := 0x00#8 }"
#guard toString (resetAcc.design.formatState resetAcc.O
    (resetAcc.design.reset resetAcc.O (· == "rst2") (resetAcc.design.init resetAcc.O))) ==
  "{ acc := 0x00#8, seen := 0x00#8 }"

/-! ### A reset reaches the externs of its own clock: `resetDomains`

`resetDomains` (`Tuna.Examples`) has an accumulator on each of two clocks,
`accA` on `clkA` and `accB` on `clkB`, and on each clock a synchronous and
an asynchronous reset. A tick with a reset of its clock asserted, of
either kind, and an asynchronous reset as an event of its own, reset the
accumulator of that clock and the registers with that reset, and nothing
else; a reset declared on the other clock reaches neither at a tick, and
the kernel's reset (`Design.reset`) reaches what the asynchronous event
does. The state is `{ accA, accB, seenA, seenB }`, `seenA` on `clkA` with
the reset `rstA`, `seenB` on `clkB` with `arstB`. -/

namespace resetDomainsRun

open resetDomains

/-- The state after the events, from the initial state, printed. -/
def stateAfter (events : List (Design.CycleEvent design)) : String :=
  toString (design.formatState oracle (design.runCycles .fjfj oracle events (design.init oracle)).1)

/-- Two ticks of each clock, interleaved: every accumulator and register
holds something other than its initial value. -/
def warm : List (Design.CycleEvent design) :=
  [.silent "clkA", .silent "clkB", .silent "clkA", .silent "clkB"]

/-- `warm`, then a tick of `c` with the resets `rs` asserted. -/
def tickWith (c : String) (rs : List String) : String :=
  stateAfter (warm ++ [.tick c (.silent _) (asserted rs)])

end resetDomainsRun

open resetDomainsRun in
#guard stateAfter warm == "{ accA := 0x02#8, accB := 0x04#8, seenA := 0x02#8, seenB := 0x02#8 }"
open resetDomainsRun in
-- Without resets, a tick of each clock moves its accumulator and its
-- register only.
#guard tickWith "clkA" [] == "{ accA := 0x03#8, accB := 0x04#8, seenA := 0x04#8, seenB := 0x02#8 }"
open resetDomainsRun in
#guard tickWith "clkB" [] == "{ accA := 0x02#8, accB := 0x06#8, seenA := 0x02#8, seenB := 0x02#8 }"
open resetDomainsRun in
-- The synchronous reset of `clkA` at a tick of `clkA`: `accA` back to 0
-- after `bumpA`, and `seenA`, whose reset it is, after `lookA`; `accB` and
-- `seenB` untouched.
#guard tickWith "clkA" ["rstA"] ==
  "{ accA := 0x00#8, accB := 0x04#8, seenA := 0x00#8, seenB := 0x02#8 }"
open resetDomainsRun in
-- The asynchronous one, sampled at a tick: `accA` back to 0, `seenA` not
-- (its reset is `rstA`).
#guard tickWith "clkA" ["arstA"] ==
  "{ accA := 0x00#8, accB := 0x04#8, seenA := 0x04#8, seenB := 0x02#8 }"
open resetDomainsRun in
-- Likewise on `clkB`: `rstB` resets `accB` only, `arstB` `accB` and `seenB`.
#guard tickWith "clkB" ["rstB"] ==
  "{ accA := 0x02#8, accB := 0x00#8, seenA := 0x02#8, seenB := 0x02#8 }"
open resetDomainsRun in
#guard tickWith "clkB" ["arstB"] ==
  "{ accA := 0x02#8, accB := 0x00#8, seenA := 0x02#8, seenB := 0x00#8 }"
open resetDomainsRun in
-- A tick samples the resets of its own clock only: the resets of `clkB`
-- asserted at a tick of `clkA` reach nothing, `accB` included.
#guard tickWith "clkA" ["rstB", "arstB"] == tickWith "clkA" []
open resetDomainsRun in
#guard tickWith "clkB" ["rstA", "arstA"] == tickWith "clkB" []
open resetDomainsRun in
-- An asynchronous reset as an event: `arstA` resets `accA` at once and
-- nothing else; `arstB` resets `accB` and `seenB`.
#guard stateAfter (warm ++ [.asyncReset "arstA"]) ==
  "{ accA := 0x00#8, accB := 0x04#8, seenA := 0x02#8, seenB := 0x02#8 }"
open resetDomainsRun in
#guard stateAfter (warm ++ [.asyncReset "arstB"]) ==
  "{ accA := 0x02#8, accB := 0x00#8, seenA := 0x02#8, seenB := 0x00#8 }"
open resetDomainsRun in
-- A synchronous reset is no event between ticks.
#guard stateAfter (warm ++ [.asyncReset "rstA"]) == stateAfter warm
open resetDomainsRun in
#guard stateAfter (warm ++ [.asyncReset "rstB"]) == stateAfter warm
open resetDomainsRun resetDomains in
-- The kernel's reset of each reset reaches the externs of its clock: the
-- asynchronous ones as `asyncReset` does, and the synchronous ones what
-- the tick of their clock resets.
#guard ["rstA", "arstA", "rstB", "arstB"].map (fun rs =>
    toString (design.formatState oracle
      (design.reset oracle (· == rs)
        (design.runCycles .fjfj oracle warm (design.init oracle)).1))) ==
  ["{ accA := 0x00#8, accB := 0x04#8, seenA := 0x00#8, seenB := 0x02#8 }",
   "{ accA := 0x00#8, accB := 0x04#8, seenA := 0x02#8, seenB := 0x02#8 }",
   "{ accA := 0x02#8, accB := 0x00#8, seenA := 0x02#8, seenB := 0x02#8 }",
   "{ accA := 0x02#8, accB := 0x00#8, seenA := 0x02#8, seenB := 0x00#8 }"]
open resetDomainsRun in
-- The rules fire in a tick with resets asserted: the resets follow them.
#guard (resetDomains.design.tick .fjfj resetDomains.oracle "clkA" (.silent _)
    (resetDomains.design.init resetDomains.oracle) (asserted ["rstA", "arstA"])).2.fired ==
  fired ["lookA", "bumpA"]

/-! ## Departures from the paper

Kôika lets one rule write a register through both ports, and forwards a
rule's own port-0 write to its port-1 reads. Tuna does neither, in every
mode, so that a rule means the same in both semantics: a second action
call on one instance aborts (Fjfj's α), and a port-1 read forwards only
what earlier rules wrote. The modes differ only in the β check. -/

namespace modes

/-- The register written twice. -/
def r : Reg := .mk' (.bits 8) 3

/-- Where `own_write` copies `r`. -/
def s : Reg := .mk' (.bits 8) 0

/-- `r`, `s`. -/
def scope : Scope := [("r", r.iface), ("s", s.iface)]

/-- `rule both_ports = r.wr0(1); r.wr1(2)` -/
def bothPorts : Rule scope := ⟨"both_ports", "clk", .seq (.wr .p0 0 (.const 1)) (.wr .p1 0 (.const 2))⟩

/-- `rule own_write = let _ = r.wr0(5) in s.wr0(r.rd1)` -/
def ownWrite : Rule scope :=
  ⟨"own_write", "clk", .let_ "_" (.wr .p0 0 (.const 5)) (.wr .p0 1 (.rd .p1 0))⟩

/-- A design with the one rule `rule`. -/
def design (rule : Rule scope) : Design where
  name := "modes"
  iface := .onClocks ["clk"]
  top := .node' (.noMethods [rule] (Body.singleClock "clk" [.ruleAt 0 (by simp)]))
    (.cons "r" (.reg r) (.cons "s" (.reg s) .nil))

end modes

-- `wr0` then `wr1` on one register is two action calls on it.
#guard [Mode.fjfj, .strict].all fun mode =>
  tick₁ O₀ (modes.design modes.bothPorts) ((modes.design modes.bothPorts).init O₀) mode ==
    ([("r", 3), ("s", 0)], fired [] [("both_ports", .repeatedActionCall "r")])
-- `r.rd1` sees the 3 the cycle started with, not the rule's own 5.
#guard [Mode.fjfj, .strict].all fun mode =>
  tick₁ O₀ (modes.design modes.ownWrite) ((modes.design modes.ownWrite).init O₀) mode ==
    ([("r", 5), ("s", 3)], fired ["own_write"])
-- The kernel agrees.
#guard after O₀ (modes.design modes.ownWrite)
    ((modes.design modes.ownWrite).fire .fjfj O₀ "own_write"
      ((modes.design modes.ownWrite).init O₀)) == .ok [("r", 5), ("s", 3)]
-- In the strict mode `feed_pipeline`'s second `clock.rd0` aborts it (β), as
-- in the kernel.
#guard (tick₁ pipeO pipeline.design (pipeline.design.init pipeO) .strict).2.failed.head? ==
  some ("feed_pipeline", .repeatedValueCall "clock" "rd0")

/-! ## Memories

A memory follows Kôika's rules with the memory as the register: one
port-0 and one port-1 write per cycle, whatever the addresses, a port-0
read only before any write, and a port-1 read only before a port-1 write.
What a memory adds is the address: a port-1 read forwards the cycle's
port-0 write only if it is at the read's address, and the commit writes
each port's entry, the port-1 write winning at the same address. -/

-- `memSum` reads one entry per cycle.
#guard ticks O₀ memSum.design 4 (memSum.design.init O₀) ==
  [([("rf[0]", 0), ("rf[1]", 3), ("rf[2]", 6), ("rf[3]", 9), ("idx", 1), ("acc", 0)],
     fired ["step"]),
   ([("rf[0]", 0), ("rf[1]", 3), ("rf[2]", 6), ("rf[3]", 9), ("idx", 2), ("acc", 3)],
     fired ["step"]),
   ([("rf[0]", 0), ("rf[1]", 3), ("rf[2]", 6), ("rf[3]", 9), ("idx", 3), ("acc", 9)],
     fired ["step"]),
   ([("rf[0]", 0), ("rf[1]", 3), ("rf[2]", 6), ("rf[3]", 9), ("idx", 0), ("acc", 18)],
     fired ["step"])]
-- The kernel agrees, one rule per cycle.
#guard .ok (ticks O₀ memSum.design 4 (memSum.design.init O₀)).getLast!.1 ==
  after O₀ memSum.design
    (memSum.design.run .fjfj O₀ (List.replicate 4 (.fire "step")) (memSum.design.init O₀))
#guard tickLog O₀ memSum.design (memSum.design.init O₀) ==
  "rf: rd0\nidx: rd0, wr0 := 0x1#2\nacc: rd0, wr0 := 0x00#8"

-- `memFwd`: in one cycle `readSame` sees `writer`'s write to address 0
-- through port 1, and `readOther` reads address 1, which nothing wrote: `y`
-- gets `x` and `z` gets `init 1`. All three rules fire, as running them
-- one at a time would explain.
#guard tick₁ O₀ memFwd.design (memFwd.design.init O₀) ==
  ([("rf[0]", 0x2a), ("rf[1]", 0xa1), ("rf[2]", 0xa2), ("rf[3]", 0xa3), ("x", 0x2a),
    ("y", 0x2a), ("z", 0xa1)], fired ["writer", "readSame", "readOther"])
#guard .ok (tick₁ O₀ memFwd.design (memFwd.design.init O₀)).1 ==
  after O₀ memFwd.design (memFwd.design.run .fjfj O₀
    [.fire "writer", .fire "readSame", .fire "readOther"] (memFwd.design.init O₀))
#guard tickLog O₀ memFwd.design (memFwd.design.init O₀) ==
  "rf: rd1, wr0[0x0#2] := 0x2a#8\nx: rd0\ny: wr0 := 0x2a#8\nz: wr0 := 0xa1#8"

-- `memConflict`: `second` writes another address than `first`, but through
-- the same port of the same memory, so it aborts, in every cycle.
#guard ticks O₀ memConflict.design 2 (memConflict.design.init O₀) ==
  List.replicate 2 ([("rf[0]", 0x11), ("rf[1]", 0), ("rf[2]", 0), ("rf[3]", 0)],
    fired ["first"] [("second", .write0Conflict "rf")])

namespace memPorts

/-- Four bytes, all zero. -/
def rf : Mem := .mk' 2 8 0

/-- Where reads are copied. -/
def t : Reg := .mk' (.bits 8) 0

/-- `rf`, `t`. -/
def scope : Scope := [("rf", rf.iface), ("t", t.iface)]

/-- `rf.wr0(0, 1)` -/
def w0 : Rule scope := ⟨"w0", "clk", .memWr .p0 0 (.const 0) (.const 1)⟩

/-- `rf.wr1(0, 2)`: the address `w0` writes. -/
def w1Same : Rule scope := ⟨"w1Same", "clk", .memWr .p1 0 (.const 0) (.const 2)⟩

/-- `rf.wr1(3, 3)`: another address. -/
def w1Other : Rule scope := ⟨"w1Other", "clk", .memWr .p1 0 (.const 3) (.const 3)⟩

/-- `t.wr0(rf.rd0(2))`: an address nothing writes. -/
def r0 : Rule scope := ⟨"r0", "clk", .wr .p0 1 (.memRd .p0 0 (.const 2))⟩

/-- `t.wr0(rf.rd1(0))` -/
def r1 : Rule scope := ⟨"r1", "clk", .wr .p0 1 (.memRd .p1 0 (.const 0))⟩

/-- `let _ = rf.wr0(0, 5) in t.wr0(rf.rd1(0))`: reads what it wrote itself. -/
def own : Rule scope :=
  ⟨"own", "clk",
    .let_ "_" (.memWr .p0 0 (.const 0) (.const 5)) (.wr .p0 1 (.memRd .p1 0 (.const 0)))⟩

/-- The rules `rules`, scheduled in order. -/
def design (rules : List (Rule scope)) : Design where
  name := "memPorts"
  iface := .onClocks ["clk"]
  top :=
    .node' (.noMethods rules (Body.singleClock "clk" ((List.finRange rules.length).map .rule)))
    (.cons "rf" (.mem rf) (.cons "t" (.reg t) .nil))

/-- One tick of the rules from the initial state. -/
def run (rules : List (Rule scope)) : List (String × Nat) × Fired :=
  tick₁ O₀ (design rules) ((design rules).init O₀)

end memPorts

open memPorts in
-- Both writes take effect at different addresses; at the same one, port 1's
-- wins.
#guard run [w0, w1Other] ==
  ([("rf[0]", 1), ("rf[1]", 0), ("rf[2]", 0), ("rf[3]", 3), ("t", 0)], fired ["w0", "w1Other"])
open memPorts in
#guard run [w0, w1Same] ==
  ([("rf[0]", 2), ("rf[1]", 0), ("rf[2]", 0), ("rf[3]", 0), ("t", 0)], fired ["w0", "w1Same"])
open memPorts in
-- A port-0 read after any write aborts, even at an address nothing wrote.
#guard (run [w0, r0]).2 == fired ["w0"] [("r0", .read0AfterWrite "rf")]
open memPorts in
#guard (run [r0, w0]).2 == fired ["r0", "w0"]
open memPorts in
-- A port-1 read after a port-1 write aborts; after a port-0 write it
-- forwards.
#guard (run [w1Other, r1]).2 == fired ["w1Other"] [("r1", .read1AfterWrite1 "rf")]
open memPorts in
#guard run [w0, r1] ==
  ([("rf[0]", 1), ("rf[1]", 0), ("rf[2]", 0), ("rf[3]", 0), ("t", 1)], fired ["w0", "r1"])
open memPorts in
-- A port-0 write after a port-1 read aborts (Kôika's Write0), and so does a
-- second port-1 write.
#guard (run [r1, w0]).2 == fired ["r1"] [("w0", .write0Conflict "rf")]
open memPorts in
#guard (run [w1Same, w1Other]).2 == fired ["w1Same"] [("w1Other", .write1Conflict "rf")]
open memPorts in
-- A rule's own write is not forwarded to its reads.
#guard run [own] ==
  ([("rf[0]", 5), ("rf[1]", 0), ("rf[2]", 0), ("rf[3]", 0), ("t", 0)], fired ["own"])

-- A tick of another clock leaves a memory alone.
#guard (regs O₀ memFwd.design
    (memFwd.design.tick .fjfj O₀ "other" (.silent _) (memFwd.design.init O₀)).1).take 4 ==
  [("rf[0]", 0xa0), ("rf[1]", 0xa1), ("rf[2]", 0xa2), ("rf[3]", 0xa3)]

/-! ## Value methods may not write -/

namespace writer

/-- The register the bad value method writes. -/
def v : Reg := .mk' (.bits 8) 0

/-- `v`. -/
def scope : Scope := [("v", v.iface)]

/-- One value method, `peek`. -/
def iface : Interface where
  clocks := ["clk"]
  resets := []
  values := [⟨"peek", .unit, .bits 8, "clk"⟩]
  actions := []

/-- `peek() = v.wr0(1); v.rd0`: well typed, but it writes. -/
def peek : Action scope [("arg", .unit)] (.bits 8) := .seq (.wr .p0 0 (.const 1)) (.rd .p0 0)

/-- The body with the bad method, and no rules. -/
def innerBody : Body scope where
  iface := iface
  rules := []
  values := (ValueBodies.cons peek .nil : ValueBodies scope iface.values).get
  actions := fun m => m.elim0
  schedule := fun _ => []

/-- `rule look = out.wr0(w.peek())` -/
def design : Design where
  name := "writer"
  iface := .onClocks ["clk"]
  top := .node' (S := [("w", iface), ("out", v.iface)])
    (.noMethods [⟨"look", "clk", .wr .p0 1 (.call 0 0 .skip)⟩]
      (Body.singleClock "clk" [.ruleAt 0]))
    (.cons "w" (.node' innerBody (.cons "v" (.reg v) .nil)) (.cons "out" (.reg v) .nil))

end writer

#guard (tick₁ O₀ writer.design (writer.design.init O₀)).2 ==
  fired [] [("look", .inMethod "w" "peek" (.valueMethodWrites "v" "peek"))]

/-! ## Resets read as values: `resetLevels`

The levels of `rst` (synchronous) and `arst` (asynchronous), both on `clk`,
as `record` copies them into `inReset` and `inAsync` and `hold`, on `slow`,
copies `arst`'s into `held`, along the run of `stimuli/resetLevels.stim`. A
tick of `clk` sets the levels of its resets before its schedule: `rst`'s to
whether the tick asserts it, so `record` reads it in the asserting tick and
not in the tick after; `arst`'s to `false` unless the tick asserts it, and
one the tick asserts rises at the edge, after the schedule, so `record`
reads `0` in the first tick that asserts it and `1` in the next, and `hold`
reads `1` between the two. An asynchronous reset raises the level at once,
and it stays raised until the next tick of `clk`. The states list the
registers, then the levels (`q.rst`, `rst`, `arst`), and `count`, which
`rst` resets, counts the ticks of `clk`. -/

namespace levels

/-- A tick of `c` asserting the resets `rss`. -/
def tick (c : String) (rss : List String) : Design.CycleEvent resetLevels.design :=
  .tick c (.silent _) fun rs => rss.contains rs

/-- The events of `stimuli/resetLevels.stim`. -/
def events : List (Design.CycleEvent resetLevels.design) :=
  [tick "clk" [], tick "clk" ["rst"], tick "clk" [], tick "clk" ["arst"], tick "slow" [],
   tick "clk" ["arst"], tick "clk" [], tick "slow" [], .asyncReset "arst", tick "slow" [],
   tick "clk" ["rst", "arst"], tick "clk" [], tick "slow" []]

/-- The registers and levels after each event, as numbers, in the order
`count`, `inReset`, `inAsync`, `held`, `q.rst`, `rst`, `arst`. -/
def states : List (List Nat) :=
  (resetLevels.design.runCycles .fjfj O₀ events (resetLevels.design.init O₀)).2.map fun st =>
    (regs O₀ resetLevels.design st.state).map (·.2)

/-- What the output `levels` (`q.busy ++ arst.asserted`) returned in each
tick of `clk`. -/
def outputs : List (Option (Except Failure (BitVec 2))) :=
  (resetLevels.design.runCycles .fjfj O₀ events (resetLevels.design.init O₀)).2.filterMap
    fun st => st.result.map fun r => r.out.values ⟨0, by decide⟩

end levels

#guard levels.states ==
  [[1, 0, 0, 0, 0, 0, 0],   -- tick clk: nothing asserted
   [0, 1, 0, 0, 1, 1, 0],   -- tick clk rst: read asserted, count reset
   [1, 0, 0, 0, 0, 0, 0],   -- tick clk: released
   [2, 0, 0, 0, 0, 0, 1],   -- tick clk arst: read before its edge, raised at it
   [2, 0, 0, 1, 0, 0, 1],   -- tick slow: still raised
   [3, 0, 1, 1, 0, 0, 1],   -- tick clk arst: read raised
   [4, 0, 0, 1, 0, 0, 0],   -- tick clk: released
   [4, 0, 0, 0, 0, 0, 0],   -- tick slow
   [4, 0, 0, 0, 0, 0, 1],   -- async arst: raised at once
   [4, 0, 0, 1, 0, 0, 1],   -- tick slow: read raised
   [0, 1, 1, 1, 1, 1, 1],   -- tick clk rst arst: both read raised
   [1, 0, 0, 1, 0, 0, 0],   -- tick clk: both released
   [1, 0, 0, 0, 0, 0, 0]]   -- tick slow
#guard levels.outputs ==
  [some (.ok 0#2), some (.ok 2#2), some (.ok 0#2), some (.ok 0#2), none, some (.ok 1#2),
   some (.ok 0#2), none, none, some (.ok 3#2), some (.ok 0#2), none]

-- The levels the tick of `clk` sets before its schedule and raises after it.
#guard resetLevels.design.sampledLevels "clk" (fun rs => rs == "rst") ==
  [("rst", true), ("arst", false)]
#guard resetLevels.design.sampledLevels "clk" (fun rs => rs == "arst") == [("rst", false)]
#guard resetLevels.design.raisedLevels "clk" (fun rs => rs == "arst") == [("arst", true)]
#guard resetLevels.design.raisedLevels "clk" (fun rs => rs == "rst") == []
#guard resetLevels.design.sampledLevels "slow" (fun _ => true) == []
-- A reset level reads its state and records nothing in the log.
#guard tickLog O₀ resetLevels.design (resetLevels.design.init O₀) ==
  "count: rd0, wr0 := 0x01#8\ninReset: wr0 := 0x0#1\ninAsync: wr0 := 0x0#1"
-- An asynchronous reset raises the levels of its name everywhere, a
-- synchronous one does nothing between ticks.
#guard regs O₀ resetLevels.design
    (resetLevels.design.asyncReset O₀ "arst" (resetLevels.design.init O₀)) ==
  [("count", 0), ("inReset", 0), ("inAsync", 0), ("held", 0), ("q.rst", 0), ("rst", 0),
   ("arst", 1)]
#guard regs O₀ resetLevels.design
    (resetLevels.design.asyncReset O₀ "rst" (resetLevels.design.init O₀)) ==
  regs O₀ resetLevels.design (resetLevels.design.init O₀)

/-! ## Printing -/

/--
info: q.valid: rd1, wr1 := 0x1#1
q.data: wr0 := 0x00#8
counter: rd0, wr0 := 0x01#8
-/
#guard_msgs in
#eval fifoPipe.design.formatLog (fifoPipe.design.tick .fjfj O₀ "clk" (.silent _)
  (fifoPipe.design.init O₀)).2.log

#guard toString (blocked.design.formatLog (Module.Log.empty blocked.design.top)) ==
  "nothing read or written"

/-! ## Facts -/

-- Appending the empty log changes nothing, at a register and for every
-- module.
example {τ : Ty} (L : RegLog τ) : L.append .empty = L := RegLog.append_empty L
example {τ : Ty} (ℓ : RegLog τ) : RegLog.empty.append ℓ = ℓ := RegLog.empty_append ℓ
example {I : Interface} (M : Module I) (L : M.Log) : L.append (Module.Log.empty M) = L :=
  Module.Log.append_empty M L
example {I : Interface} (M : Module I) (ℓ : M.Log) : (Module.Log.empty M).append ℓ = ℓ :=
  Module.Log.empty_append M ℓ
example (m : Mem) (L : MemLog m) : L.append .empty = L := MemLog.append_empty L
example (m : Mem) (ℓ : MemLog m) : MemLog.empty.append ℓ = ℓ := MemLog.empty_append ℓ

-- Committing a memory's empty log changes nothing, on every clock and
-- whatever the resets.
example (O : Oracle) (cs resets : String → Bool) (m : Mem)
    (R : m.Contents) : (Module.mem m).commit O cs resets R (Module.Log.empty _) = R :=
  Module.commit_mem_empty O cs resets m R

/-- A port-1 read forwards a port-0 write at its address, for every memory,
contents, address and entry. -/
theorem forward_same (m : Mem) (R : m.Contents) (a : BitVec m.addr) (d : BitVec m.data) :
    MemLog.forward R a { (MemLog.empty : MemLog m) with wr0 := some (a, d) } = d := by
  simp [MemLog.forward]

/-- And reads the contents at any other address. -/
theorem forward_other (m : Mem) (R : m.Contents) {a a' : BitVec m.addr} (d : BitVec m.data)
    (h : a' ≠ a) :
    MemLog.forward R a { (MemLog.empty : MemLog m) with wr0 := some (a', d) } = R a := by
  simp [MemLog.forward, h]

/-- The commit applies both writes, port 1's last. -/
theorem apply_both (m : Mem) (R : m.Contents) (a₀ a₁ : BitVec m.addr) (d₀ d₁ : BitVec m.data) :
    MemLog.apply { (MemLog.empty : MemLog m) with wr0 := some (a₀, d₀), wr1 := some (a₁, d₁) } R =
      Mem.update (Mem.update R a₀ d₀) a₁ d₁ := rfl

/-- `r` of `swap`. -/
def swapR : Fin swap.scope.length := ⟨0, by decide⟩

/-- `s` of `swap`. -/
def swapS : Fin swap.scope.length := ⟨1, by decide⟩

/-- A tick of `swap` swaps, from every state, in every mode and under every
oracle: the cycle semantics unfolds to the swap by definition, as the
kernel does (Kôika §2.1: "All read operations of registers, i.e., `rd`s,
refer to the values found in the registers at the beginning of the
cycle"). -/
theorem swap_tick (mode : Mode) (O : Oracle) (st : swap.design.State O) :
    (swap.design.tick mode O "clk" (.silent _) st).1 =
      updateAt (updateAt st swapR (st swapS)) swapS (st swapR) := by
  funext k
  match k with
  | ⟨0, _⟩ => cases mode <;> rfl
  | ⟨1, _⟩ => cases mode <;> rfl

/-- `r` of `increment`. -/
def incrementR : Fin increment.scope.length := ⟨0, by decide⟩

/-- A tick of `increment` increments, from every state. (`BitVec.add`
rather than `+`, which would look for an addition on the state type
before unfolding it to `BitVec 8`.) -/
theorem increment_tick (mode : Mode) (O : Oracle) (st : increment.design.State O) :
    (increment.design.tick mode O "clk" (.silent _) st).1 incrementR =
      BitVec.add (st incrementR) 1 := by
  cases mode <;> rfl

namespace idle

/-- A register no rule touches. -/
def r : Reg := .mk' (.bits 8) 0 (reset := some "rst")

/-- A design with a register and no rules. -/
def design : Design where
  name := "idle"
  iface := .onClocks ["clk"] [⟨"rst", "clk", .sync, .high⟩]
  top := .node' (.noMethodsOn (S := [("r", r.iface)]) ["clk"] [⟨"rst", "clk", .sync, .high⟩] [] fun _ => [])
    (.cons "r" (.reg r) .nil)

end idle

/-- A tick of a design without rules changes nothing, from every state, for
every mode, clock and environment, when no reset is asserted. -/
theorem idle_tick (mode : Mode) (O : Oracle) (c : String) (env : TickEnv idle.design.iface)
    (st : idle.design.State O) :
    (idle.design.tick mode O c env st).1 = st := by
  -- The design reads no reset, so the levels the tick sets change nothing.
  have hlev : ∀ rs b (s : idle.design.State O), idle.design.level O rs b s = s := by
    intro rs b s
    exact funext fun k => match k with
    | ⟨0, _⟩ => rfl
  have hl : ∀ (ls : List (String × Bool)) (s : idle.design.State O),
      idle.design.setLevels O ls s = s := by
    intro ls
    induction ls with
    | nil => intro s; rfl
    | cons l ls ih =>
      intro s
      show idle.design.setLevels O ls (idle.design.level O l.1 l.2 s) = s
      rw [hlev]
      exact ih s
  -- Nor has it derived resets, so its settles make no passes.
  show idle.design.setLevels O _ (idle.design.tickCore mode O c env
    (idle.design.setLevels O _ st)).1 = st
  rw [hl, hl]
  funext k
  match k with
  | ⟨0, h⟩ =>
    -- No reset is asserted, so none is sampled.
    have hs : idle.design.sampledPred c (fun _ => false) = fun _ => false := by
      funext x
      simp [Design.sampledPred, Design.sampledResets]
    show Module.commitReg idle.r (· == c) (idle.design.sampledPred c fun _ => false)
      RegLog.empty (st ⟨0, h⟩) = st ⟨0, h⟩
    rw [hs]
    exact Module.commitReg_empty idle.r (· == c) (st ⟨0, h⟩)

-- On its own clock it is the identity by definition.
example (mode : Mode) (O : Oracle) (env : TickEnv idle.design.iface) (st : idle.design.State O) :
    (idle.design.tick mode O "clk" env st).1 = st := by
  funext k
  match k with
  | ⟨0, _⟩ => rfl

end
