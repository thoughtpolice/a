-- SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
-- SPDX-License-Identifier: Apache-2.0

module

public import Tuna.Semantics.Kernel
public import Tuna.Proofs.Semantics
public import Tuna.Examples
public import Test.Common
-- Lets `#guard` run the kernel on the examples while this module elaborates.
meta import Tuna.Semantics.Kernel
meta import Tuna.Examples
meta import Test.Common

/-!
# The kernel

The one-rule-at-a-time semantics on the example designs: what each rule
does to the registers, when it fails and why, how rules of sub-instances
are named and lifted, the strict mode, the design's inputs and outputs,
resets, and runs and traces of events. A few facts are also proved, and
the state of a module's denotation is checked to be `Module.State` by
definition.
-/

-- Exposed so that the code generator sees the designs defined here as other
-- modules would, which it insists on for code whose types mention them.
@[expose] public section

open Tuna Tuna.Examples Tuna.Test

/-! ## Helpers -/

/-- Fires one rule of a design without externs from its initial state. -/
def fire₀ (D : Design) (name : String) (mode : Mode := .fjfj) :
    Except Failure (List (String × Nat)) :=
  after O₀ D (D.fire mode O₀ name (D.init O₀))

/-- The names of a list of named things, such as a denotation's rules. -/
def names {α : Type} (l : List (String × α)) : List String := l.map (·.1)

/-- Fires rules of a design in order, stopping at the first failure. -/
def fires (O : Oracle) (D : Design) (rules : List String) (s : D.State O)
    (mode : Mode := .fjfj) : Except Failure (List (String × Nat)) :=
  after O D (D.run mode O (rules.map .fire) s)

/-! ## The state of the denotation is `Module.State` -/

example : (fifoPipe.design.denot .fjfj O₀).State = fifoPipe.design.State O₀ := rfl

example (O : Oracle) (mode : Mode) :
    (fifoPipe.design.denot mode O).State = fifoPipe.design.State O := rfl

-- For every module, by definition.
example (O : Oracle) (mode : Mode) {I : Interface} (M : Module I) :
    (M.denot mode O).State = M.State O := rfl

/-! A node's state is a function from its scope's positions to its
children's states, down to the registers' values, so a register is read by
applying the state to positions. Lean reduces the type of `s ⟨i, h⟩` to the
child's state type only once it has the proof `h`, and a `by decide` is
run at the end of the term; `(s ⟨i, by decide⟩ :)` runs it on the spot,
and so does naming the position. -/

/-- `valid` and `data` of the queue of `fifoPipe`, read by position. -/
def fifoQueue (s : fifoPipe.design.State O₀) : BitVec 1 × BitVec 8 :=
  (((s ⟨0, by decide⟩ :) ⟨0, by decide⟩ :), ((s ⟨0, by decide⟩ :) ⟨1, by decide⟩ :))

#guard fifoQueue (fifoPipe.design.init O₀) == (0#1, 0#8)

/-! ## Kôika §2.1 -/

/-- `r` of `increment`, read by position. -/
def incrementR (s : increment.design.State O₀) : BitVec 8 := (s ⟨0, by decide⟩ :)

#guard (increment.design.init O₀ |> incrementR) == 0#8
#guard (increment.design.fire .fjfj O₀ "increment" (increment.design.init O₀)).map incrementR ==
  .ok 1#8
#guard fire₀ increment.design "increment" == .ok [("r", 1)]
#guard fires O₀ increment.design ["increment", "increment", "increment"]
  (increment.design.init O₀) == .ok [("r", 3)]
#guard fire₀ increment.design "decrement" == .error (.noSuchRule "decrement")

/-- `r` and `s` of `swap`, read by position. -/
def swapRS {O : Oracle} (st : swap.design.State O) : BitVec 8 × BitVec 8 :=
  ((st ⟨0, by decide⟩ :), (st ⟨1, by decide⟩ :))

#guard fire₀ swap.design "swap" == .ok [("r", 1), ("s", 0)]
#guard fires O₀ swap.design ["swap", "swap"] (swap.design.init O₀) == .ok [("r", 0), ("s", 1)]

/-- `swap` swaps, from every state and under every oracle: the kernel
unfolds to the swap by definition. -/
theorem swap_swaps (O : Oracle) (st : swap.design.State O) :
    (swap.design.fire .fjfj O "swap" st).map swapRS = .ok ((swapRS st).2, (swapRS st).1) := by
  rfl

/-- `r` of `swap`. -/
def swapR : Fin swap.scope.length := ⟨0, by decide⟩

/-- `s` of `swap`. -/
def swapS : Fin swap.scope.length := ⟨1, by decide⟩

/-- The same for the whole state: `swap` is the state with `r` and `s`
exchanged. -/
theorem swap_state (O : Oracle) (st : swap.design.State O) :
    swap.design.fire .fjfj O "swap" st =
      .ok (updateAt (updateAt st swapR (st swapS)) swapS (st swapR)) := by
  refine congrArg Except.ok (funext fun k => ?_)
  match k with
  | ⟨0, _⟩ => rfl
  | ⟨1, _⟩ => rfl

-- The second write to `s` fails the rule, and the first write to `r` with it.
#guard fire₀ aborts.design "aborts" == .error (.repeatedActionCall "s")

/-- `r` of `conditionalAbort`. -/
def condR : Fin conditionalAbort.scope.length := ⟨0, by decide⟩

/-- `s` of `conditionalAbort`. -/
def condS : Fin conditionalAbort.scope.length := ⟨1, by decide⟩

/-- `conditionalAbort` with `r` and `s` set; `t` is 0. -/
def condState (r s : BitVec 8) : conditionalAbort.design.State O₀ :=
  updateAt (updateAt (conditionalAbort.design.init O₀) condR r) condS s

/-- Fires `conditional_abort` from `condState r s`. -/
def condFire (r s : BitVec 8) : Except Failure (List (String × Nat)) :=
  after O₀ conditionalAbort.design
    (conditionalAbort.design.fire .fjfj O₀ "conditional_abort" (condState r s))

-- Both tests hold: `t` is written twice.
#guard condFire 0 0 == .error (.repeatedActionCall "t")
-- One holds: `t` is written once.
#guard condFire 0 1 == .ok [("r", 0), ("s", 1), ("t", 1)]
#guard condFire 1 0 == .ok [("r", 1), ("s", 0), ("t", 1)]
-- The initial state is `r = 0`, `s = 1`.
#guard fire₀ conditionalAbort.design "conditional_abort" == .ok [("r", 0), ("s", 1), ("t", 1)]
-- Neither holds: nothing is written, and the rule still succeeds.
#guard condFire 1 1 == .ok [("r", 1), ("s", 1), ("t", 0)]

-- From 7: odd, so `multiply` gives 22 and `divide` does nothing; then
-- `divide` halves 22 to 11, and does nothing to 11.
#guard fire₀ collatz.design "multiply" == .ok [("r", 22)]
#guard fire₀ collatz.design "divide" == .ok [("r", 7)]
#guard fires O₀ collatz.design ["multiply", "divide"] (collatz.design.init O₀) == .ok [("r", 11)]
#guard fires O₀ collatz.design ["multiply", "divide", "divide"] (collatz.design.init O₀) ==
  .ok [("r", 11)]
#guard fires O₀ collatz.design ["multiply", "divide", "multiply"] (collatz.design.init O₀) ==
  .ok [("r", 34)]

-- Ports mean nothing to the kernel: the EHR version runs the same.
#guard fire₀ collatzEhr.design "multiply" == .ok [("r", 22)]
#guard fires O₀ collatzEhr.design ["multiply", "divide", "divide"] (collatzEhr.design.init O₀) ==
  .ok [("r", 11)]
#guard ["multiply", "divide", "divide", "multiply", "divide"].all fun last =>
  fires O₀ collatz.design ["multiply", "divide", last] (collatz.design.init O₀) ==
    fires O₀ collatzEhr.design ["multiply", "divide", last] (collatzEhr.design.init O₀)

/-! ## Kôika §4 -/

/-- `x` of `oraat`. -/
def oraatX : Fin oraat.scope.length := ⟨0, by decide⟩

/-- `oraat` with `x = 5`. -/
def oraat5 : oraat.design.State O₀ := updateAt (oraat.design.init O₀) oraatX 5#8

-- `incr` makes `x` 6, `copy` reads 6 into `y`, `decr` puts `x` back to 5:
-- what the cycle in which all three fire must also give.
#guard fires O₀ oraat.design ["incr"] oraat5 == .ok [("x", 6), ("y", 0)]
#guard fires O₀ oraat.design ["incr", "copy"] oraat5 == .ok [("x", 6), ("y", 6)]
#guard fires O₀ oraat.design ["incr", "copy", "decr"] oraat5 == .ok [("x", 5), ("y", 6)]

/-! ## Kôika §5 -/

/-- The pipeline's externs, `pipeline.oracle`: the input stream is the
identity on the cycle count, `f1` adds one and `f2` doubles. -/
abbrev pipeO : Oracle := pipeline.oracle

/- By hand, registers `clock, input, r, empty, out`, from `0, 0, 0, 1, 0`;
every read sees the state before the rule:

- `feed_pipeline`: `clock := 0 + 1`, `input := input_stream 0 = 0`:
  `1, 0, 0, 1, 0`.
- `do_f1`: `empty` is 1, so `empty := 0`, `r := f1 input = 1`:
  `1, 0, 1, 0, 0`.
- `feed_pipeline`: `clock := 2`, `input := input_stream 1 = 1`:
  `2, 1, 1, 0, 0`.
- `do_f2`: `empty` is 0, so `out := f2 r = 2`, `empty := 1`:
  `2, 1, 1, 1, 2`.
- `do_f1`: `empty` is 1, so `empty := 0`, `r := f1 input = 2`:
  `2, 1, 2, 0, 2`. -/
#guard fires pipeO pipeline.design
    ["feed_pipeline", "do_f1", "feed_pipeline", "do_f2", "do_f1"] (pipeline.design.init pipeO) ==
  .ok [("clock", 2), ("input", 1), ("r", 2), ("empty", 0), ("out", 2)]

-- `do_f2` on an empty pipeline aborts, and so does `do_f1` on a full one.
#guard after pipeO pipeline.design
    (pipeline.design.fire .fjfj pipeO "do_f2" (pipeline.design.init pipeO)) == .error .abort
#guard fires pipeO pipeline.design ["do_f1", "do_f1"] (pipeline.design.init pipeO) == .error .abort

-- With no oracle for them, the externs abort, and the failure names the call.
#guard after O₀ pipeline.design
    (pipeline.design.fire .fjfj O₀ "feed_pipeline" (pipeline.design.init O₀)) ==
  .error (.inMethod "input_stream" "apply" .abort)

-- `ofList` takes an entry only at the extern's interface.
#guard after (.ofList [("input_stream", ⟨.empty, .stuck .empty⟩),
      ("input_stream", ⟨byteFunction, .ofFunction (sig := byteApply) (· + 7)⟩)]) pipeline.design
    (pipeline.design.fire .fjfj _ "feed_pipeline" (pipeline.design.init _)) ==
  .ok [("clock", 1), ("input", 7), ("r", 0), ("empty", 1), ("out", 0)]

/-! ## Modules with methods -/

#guard fires O₀ fifoPipe.design ["produce", "consume"] (fifoPipe.design.init O₀) ==
  .ok [("q.valid", 0), ("q.data", 0), ("counter", 1), ("sink", 0)]
#guard fires O₀ fifoPipe.design ["produce", "consume", "produce", "consume"]
    (fifoPipe.design.init O₀) ==
  .ok [("q.valid", 0), ("q.data", 1), ("counter", 2), ("sink", 1)]
-- `first` aborts on an empty queue, `enq` on a full one; the failure names
-- the instance and the method.
#guard fire₀ fifoPipe.design "consume" == .error (.inMethod "q" "first" .abort)
#guard fires O₀ fifoPipe.design ["produce", "produce"] (fifoPipe.design.init O₀) ==
  .error (.inMethod "q" "enq" .abort)

-- `enq` then `deq` on one instance in one rule.
#guard fire₀ fjfjViolation.design "enq_deq" == .error (.repeatedActionCall "q")

/-! ## Lifted rules -/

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

#guard nested.design.ruleNames == ["parent_rule", "child.child_rule"]
#guard names (nested.design.denot .fjfj O₀).rules == ["parent_rule", "child.child_rule"]
#guard fire₀ nested.design "child.child_rule" == .ok [("child.c", 1), ("x", 10)]
#guard fire₀ nested.design "parent_rule" == .ok [("child.c", 0), ("x", 11)]
#guard fire₀ nested.design "child_rule" == .error (.noSuchRule "child_rule")

-- The names agree with the denotation's on every example.
#guard [increment.design, swap.design, aborts.design, conditionalAbort.design, collatz.design,
    collatzEhr.design, fwd.design, blocked.design, parallel.design, oraat.design,
    pipeline.design, fifoPipe.design, fifoPipe2.design, fjfjViolation.design, twoClocks.design,
    io.design, memSum.design, memFwd.design, memConflict.design].all
  fun D => D.ruleNames == names (D.denot .fjfj O₀).rules

/-! ## Modes -/

namespace twice

/-- Read twice. -/
def r : Reg := .mk' (.bits 8) 3

/-- Gets the sum of the reads. -/
def t : Reg := .mk' (.bits 8) 0

/-- `r`, `t`. -/
def scope : Scope := [("r", r.iface), ("t", t.iface)]

/-- `rule rd0_twice = t.wr0(r.rd0 + r.rd0)` -/
def rd0Twice : Rule scope :=
  ⟨"rd0_twice", "clk", .wr .p0 1 (.binop .add (.rd .p0 0) (.rd .p0 0))⟩

/-- `rule rd0_rd1 = t.wr0(r.rd0 + r.rd1)` -/
def rd0rd1 : Rule scope :=
  ⟨"rd0_rd1", "clk", .wr .p0 1 (.binop .add (.rd .p0 0) (.rd .p1 0))⟩

/-- The two rules over the registers. -/
def design : Design where
  name := "twice"
  iface := .onClocks ["clk"]
  top := .node' (.noMethods [rd0Twice, rd0rd1] (Body.singleClock "clk" [.ruleAt 0, .ruleAt 1]))
    (.cons "r" (.reg r) (.cons "t" (.reg t) .nil))

end twice

-- A repeated value call fails only in the strict mode.
#guard fire₀ twice.design "rd0_twice" .strict == .error (.repeatedValueCall "r" "rd0")
#guard fire₀ twice.design "rd0_twice" .fjfj == .ok [("r", 3), ("t", 6)]
-- Two different value methods of one instance are fine in every mode.
#guard [Mode.fjfj, .strict].all fun mode =>
  fire₀ twice.design "rd0_rd1" mode == .ok [("r", 3), ("t", 6)]
#guard (default : Mode) == .fjfj

/-! ## Inputs and outputs -/

/-- `put`, the input of `io`. -/
def put : Fin io.design.iface.actions.length := ⟨0, by decide⟩

/-- `get`, the output of `io`. -/
def get : Fin io.design.iface.values.length := ⟨0, by decide⟩

/-- Reads `get` after the events. -/
def ioGet (events : List (Design.Event io.design)) : Except Failure Nat :=
  match io.design.run .fjfj O₀ events (io.design.init O₀) with
  | .error f => .error f
  | .ok s => (io.design.callValue .fjfj O₀ get 0#0 s).map BitVec.toNat

#guard ioGet [] == .ok 0
#guard ioGet [.action put 5#8] == .ok 5
#guard ioGet [.action put 5#8, .fire "bump"] == .ok 6
#guard ioGet [.action put 5#8, .fire "bump", .action put 2#8] == .ok 2
#guard after O₀ io.design (io.design.callAction .fjfj O₀ put 5#8 (io.design.init O₀)) ==
  .ok [("v", 5)]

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

/-- The module with the bad method. -/
def inner : Module iface := .node' innerBody (.cons "v" (.reg v) .nil)

/-- `rule look = out.wr0(w.peek())` -/
def design : Design where
  name := "writer"
  iface := .onClocks ["clk"]
  top := .node' (S := [("w", iface), ("out", v.iface)])
    (.noMethods [⟨"look", "clk", .wr .p0 1 (.call 0 0 .skip)⟩]
      (Body.singleClock "clk" [.ruleAt 0]))
    (.cons "w" inner (.cons "out" (.reg v) .nil))

end writer

#guard fire₀ writer.design "look" == .error (.inMethod "w" "peek" (.valueMethodWrites "v" "peek"))

/-! ## Clocks and resets -/

/-- `twoClocks` after `countA` twice and the synchronizer once. -/
def synced : Except Failure (twoClocks.design.State O₀) :=
  twoClocks.design.run .fjfj O₀ [.fire "countA", .fire "countA", .fire "sync1", .fire "sync2"]
    (twoClocks.design.init O₀)

#guard after O₀ twoClocks.design synced == .ok [("a", 2), ("s1", 2), ("s2", 2)]
-- Each reset puts back the registers on it only; a name that is no reset
-- port puts back none.
#guard after O₀ twoClocks.design (synced.map (twoClocks.design.reset O₀ (· == "rstA"))) ==
  .ok [("a", 0), ("s1", 2), ("s2", 2)]
#guard after O₀ twoClocks.design (synced.map (twoClocks.design.reset O₀ (· == "rstB"))) ==
  .ok [("a", 2), ("s1", 0), ("s2", 0)]
#guard after O₀ twoClocks.design (synced.map (twoClocks.design.reset O₀ (· == "rstC"))) ==
  .ok [("a", 2), ("s1", 2), ("s2", 2)]
-- Resets are an event too, asserted together.
#guard after O₀ twoClocks.design (synced.bind
    (twoClocks.design.run .fjfj O₀ [.reset ["rstA"], .fire "sync1"])) ==
  .ok [("a", 0), ("s1", 0), ("s2", 2)]
#guard after O₀ twoClocks.design (synced.bind
    (twoClocks.design.run .fjfj O₀ [.reset ["rstA", "rstB"]])) ==
  .ok [("a", 0), ("s1", 0), ("s2", 0)]

/-! ## Reset levels

A reset's level is an event of its own (`Design.Event.level`): it sets
every level of that name, the top's and its sub-module's in
`resetLevels`, and nothing else, a reset changes no level, and a rule
reads it (`record`) as a value method of the level. -/

/-- `resetLevels`' registers and levels after the events `es` from its
initial state. -/
def levelRun (es : List resetLevels.design.Event) : Except Failure (List (String × Nat)) :=
  after O₀ resetLevels.design (resetLevels.design.run .fjfj O₀ es (resetLevels.design.init O₀))

#guard levelRun [.level "rst" true] ==
  .ok [("count", 0), ("inReset", 0), ("inAsync", 0), ("held", 0), ("q.rst", 1), ("rst", 1),
    ("arst", 0)]
#guard levelRun [.level "rst" true, .fire "record", .level "rst" false, .level "arst" true,
    .fire "hold", .fire "tally"] ==
  .ok [("count", 1), ("inReset", 1), ("inAsync", 0), ("held", 1), ("q.rst", 0), ("rst", 0),
    ("arst", 1)]
-- A reset puts `count` back and leaves the levels alone.
#guard levelRun [.level "rst" true, .fire "tally", .reset ["rst"]] ==
  .ok [("count", 0), ("inReset", 0), ("inAsync", 0), ("held", 0), ("q.rst", 1), ("rst", 1),
    ("arst", 0)]
-- The output reads `q.busy ++ arst.asserted` in the kernel too.
#guard (resetLevels.design.run .fjfj O₀ [.level "rst" true, .level "arst" true]
    (resetLevels.design.init O₀)).toOption.map
      (resetLevels.design.callValue .fjfj O₀ ⟨0, by decide⟩ 0 ·) ==
  some (Except.ok (3#2 : BitVec 2))
-- The kernel's denotation sets levels as `Module.level` does.
example (mode : Mode) (O : Oracle) {I : Interface} (M : Module I) :
    (M.denot mode O).level = M.level O :=
  Module.denot_level M

/-! ## Traces -/

/-- The outcome of every event of a trace of `fifoPipe`. -/
def fifoTrace (rules : List String) : List (Except Failure (List (String × Nat))) :=
  (fifoPipe.design.trace .fjfj O₀ (rules.map .fire) (fifoPipe.design.init O₀)).map
    fun (_, r) => after O₀ fifoPipe.design r

-- A failed event leaves the state alone, and the trace goes on.
#guard fifoTrace ["consume", "produce", "produce", "nope", "consume"] ==
  [.error (.inMethod "q" "first" .abort),
   .ok [("q.valid", 1), ("q.data", 0), ("counter", 1), ("sink", 0)],
   .error (.inMethod "q" "enq" .abort),
   .error (.noSuchRule "nope"),
   .ok [("q.valid", 0), ("q.data", 0), ("counter", 1), ("sink", 0)]]
-- `run` stops at the first failure instead.
#guard fires O₀ fifoPipe.design ["consume", "produce"] (fifoPipe.design.init O₀) ==
  .error (.inMethod "q" "first" .abort)
-- The trace names its events.
#guard (fifoPipe.design.trace .fjfj O₀ [.fire "produce", .reset ["r"]]
    (fifoPipe.design.init O₀)).map (fun
      | (.fire n, _) => n
      | (.reset rs ds, _) => ", ".intercalate (rs ++ ds)
      | (.level rs _, _) => rs
      | (.settle, _) => "settle"
      | (.action _ _, _) => "action") == ["produce", "r"]

/-! ## Printing -/

/--
info: { q := { valid := 0x1#1, data := 0x00#8 }, counter := 0x01#8, sink := 0x00#8 }
-/
#guard_msgs in
#eval match fifoPipe.design.fire .fjfj O₀ "produce" (fifoPipe.design.init O₀) with
  | .ok s => fifoPipe.design.formatState O₀ s
  | .error _ => "failed"

/--
info: { clock := 0x00#8, input := 0x00#8, r := 0x00#8, empty := 0x1#1, out := 0x00#8, input_stream := (), f1 := (), f2 := () }
-/
#guard_msgs in
#eval pipeline.design.formatState pipeO (pipeline.design.init pipeO)

-- The denotation prints as `Module.format` does.
#guard toString ((fifoPipe.design.denot .fjfj O₀).format (fifoPipe.design.init O₀)) ==
  toString (fifoPipe.design.formatState O₀ (fifoPipe.design.init O₀))

/-! ## Memories

In the kernel a memory is its contents: a read returns the entry at its
address, a write replaces the entry at its address, and ports and
conflicts mean nothing. -/

-- `step` adds the entry `idx` addresses to `acc`, then moves on: after four
-- fires `acc` is `0 + 3 + 6 + 9` and `idx` has wrapped around.
#guard fire₀ memSum.design "step" ==
  .ok [("rf[0]", 0), ("rf[1]", 3), ("rf[2]", 6), ("rf[3]", 9), ("idx", 1), ("acc", 0)]
#guard fires O₀ memSum.design ["step", "step"] (memSum.design.init O₀) ==
  .ok [("rf[0]", 0), ("rf[1]", 3), ("rf[2]", 6), ("rf[3]", 9), ("idx", 2), ("acc", 3)]
#guard fires O₀ memSum.design (List.replicate 4 "step") (memSum.design.init O₀) ==
  .ok [("rf[0]", 0), ("rf[1]", 3), ("rf[2]", 6), ("rf[3]", 9), ("idx", 0), ("acc", 18)]

-- After `writer`, address 0 holds `x`: `readSame` copies it to `y`, and
-- `readOther` copies address 1, still `init 1`, to `z`.
#guard fire₀ memFwd.design "writer" ==
  .ok [("rf[0]", 0x2a), ("rf[1]", 0xa1), ("rf[2]", 0xa2), ("rf[3]", 0xa3), ("x", 0x2a),
    ("y", 0), ("z", 0)]
#guard fires O₀ memFwd.design ["writer", "readSame", "readOther"] (memFwd.design.init O₀) ==
  .ok [("rf[0]", 0x2a), ("rf[1]", 0xa1), ("rf[2]", 0xa2), ("rf[3]", 0xa3), ("x", 0x2a),
    ("y", 0x2a), ("z", 0xa1)]
-- Before `writer`, `readSame` sees the initial entry.
#guard fires O₀ memFwd.design ["readSame", "writer"] (memFwd.design.init O₀) ==
  .ok [("rf[0]", 0x2a), ("rf[1]", 0xa1), ("rf[2]", 0xa2), ("rf[3]", 0xa3), ("x", 0x2a),
    ("y", 0xa0), ("z", 0)]

-- One at a time, two rules writing different addresses both take effect;
-- only the cycle semantics makes them conflict.
#guard fires O₀ memConflict.design ["first", "second"] (memConflict.design.init O₀) ==
  .ok [("rf[0]", 0x11), ("rf[1]", 0x22), ("rf[2]", 0), ("rf[3]", 0)]

namespace twoWrites

/-- `rule both = rf.wr0(0, 1); rf.wr1(1, 2)`: two action calls on one
memory. -/
def design : Design where
  name := "twoWrites"
  iface := .onClocks ["clk"]
  top := .node' (S := memConflict.scope)
    (.noMethods [⟨"both", "clk", .seq (.memWr .p0 0 (.const 0) (.const 1))
      (.memWr .p1 0 (.const 1) (.const 2))⟩] (Body.singleClock "clk" [.ruleAt 0]))
    (.cons "rf" (.mem memConflict.rf) .nil)

end twoWrites

-- A rule may write a memory once (Fjfj's α), whatever the addresses.
#guard fire₀ twoWrites.design "both" == .error (.repeatedActionCall "rf")

-- The memory's methods, for every memory, state, address and entry.
example (m : Mem) (s : m.Contents) (a : BitVec m.addr) (d : BitVec m.data) :
    m.denot.action (m.wr .p0) s (a ++ d) = .ok (Mem.update s a d) :=
  congrArg Except.ok (Mem.write_append s a d)
example (m : Mem) (s : m.Contents) (a : BitVec m.addr) (d : BitVec m.data) :
    m.denot.value (m.rd .p1) (Mem.update s a d) a = .ok d :=
  congrArg Except.ok (Mem.update_same s a d)
example (m : Mem) (s : m.Contents) (rs : String → Bool) : m.denot.reset rs s = s := rfl

/--
info: { rf := [0x00#8, 0x03#8, 0x06#8, 0x09#8], idx := 0x0#2, acc := 0x00#8 }
-/
#guard_msgs in
#eval memSum.design.formatState O₀ (memSum.design.init O₀)

/-! ## Agreement with the structural definitions -/

example (O : Oracle) (mode : Mode) {I : Interface} (M : Module I) :
    (M.denot mode O).init = M.init O :=
  Module.denot_init M

-- The kernel's denotation resets as `Module.reset` does, with no derived
-- reset asserted: an extern only through its reset ports.
example (O : Oracle) (mode : Mode) {I : Interface} (M : Module I) :
    (M.denot mode O).reset = fun rs => M.reset O rs (fun _ => false) :=
  Module.denot_reset M

end
