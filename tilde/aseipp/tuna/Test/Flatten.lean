-- SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
-- SPDX-License-Identifier: Apache-2.0

module

public import Tuna.Flat.Flatten
public import Tuna.Proofs.Flatten
public import Tuna.Concrete.Pretty
public import Tuna.Check.WellFormed
public import Tuna.Examples
public import Test.Common
-- Lets `#guard` flatten and run the examples while this module elaborates.
meta import Tuna.Flat.Flatten
meta import Tuna.Concrete.Pretty
meta import Tuna.Check.WellFormed
meta import Tuna.Examples
meta import Test.Common

/-!
# Flattening

`Design.flatten` on the examples: the flattened designs are flat and well
formed, already-flat designs are left as they were, the names of the
flat module's instances and rules, its schedule and its printed form;
then instances of the two theorems (`Design.flatten_tick`,
`Design.flatten_denot`), cycle by cycle and event by event, on the
examples and on a design two levels deep; and why the theorems are about
`Mode.fjfj`.
-/

-- Exposed so that the code generator sees the designs defined here as other
-- modules would, which it insists on for code whose types mention them.
@[expose] public section

open Tuna Tuna.Examples Tuna.Test

/-! ## Helpers -/

/-- The registers of a state of a design's flattening, read back as a state
of the design. -/
def flatRegs (O : Oracle) (D : Design) (s : D.flatten.State O) : List (String × Nat) :=
  regs O D (D.unflatState O s)

/-- The names of a module's instances, as its scope lists them. -/
def scopeNames : {I : Interface} → Module I → List String
  | _, @Module.node S _ _ => S.map (·.1)
  | _, _ => []

/-- The environment's results as text, failures told as `abort`. -/
def outText {I : Interface} (out : TickOut I) : List String :=
  out.forget.format.map toString

/-- Runs the ticks `events` on a design and on its flattening, from the
initial state and the flattened initial state, and checks after each what
`Design.flatten_tick` says: the flattening's state is the flattened state
(compared through its registers, and printed), the logs print the same, the
same rules fired and failed, and the environment's results agree up to
failures. -/
def agreeRun (O : Oracle) (D : Design) (events : List (String × TickEnv D.iface × (String → Bool)))
    (mode : Mode := .fjfj) : Bool :=
  flatRegs O D (D.flatten.init O) == regs O D (D.init O) && go events (D.init O) (D.flatten.init O)
where
  /-- The check from the states `s` and `sf`. -/
  go : List (String × TickEnv D.iface × (String → Bool)) → D.State O → D.flatten.State O → Bool
    | [], _, _ => true
    | (c, env, resets) :: es, s, sf =>
      match D.tick mode O c env s resets, D.flatten.tick mode O c env sf resets with
      | (s', r), (sf', rf) =>
        flatRegs O D sf' == regs O D s' &&
          toString (D.flatten.formatState O sf') ==
            toString (D.flatten.formatState O (D.flatState O s')) &&
          toString (D.flatten.formatLog rf.log) == toString (D.formatLog r.log) &&
          rf.fired.fired == r.fired.fired &&
          rf.fired.failed.map (·.1) == r.fired.failed.map (·.1) &&
          outText rf.out == outText r.out &&
          go es s' sf'

/-- `n` silent ticks of `clk`. -/
def silent (D : Design) (n : Nat) : List (String × TickEnv D.iface × (String → Bool)) :=
  List.replicate n ("clk", TickEnv.silent D.iface, fun _ => false)

/-! ## Flat, and well formed -/

-- Every flattened example is flat, as `Module.flatten_isFlat` says of every
-- module, and well formed.
#guard all.all fun e => e.design.flatten.top.isFlat
example (D : Design) : D.flatten.top.IsFlat := D.top.flatten_isFlat
#guard all.all fun e => e.design.flatten.wf

-- Only `fifoPipe`, `fifoPipe2`, `fjfjViolation` and `resetLevels` have a
-- sub-module; flattening every other example changes nothing, not even how
-- it prints.
#guard (all.filter fun e => !e.design.top.isFlat).map (·.name) ==
  ["fifoPipe", "fifoPipe2", "fjfjViolation", "resetLevels"]
#guard (all.filter (·.design.top.isFlat)).all fun e =>
  e.design.flatten.toString == e.design.toString

-- The rules keep their names, in order.
#guard all.all fun e => e.design.flatten.ruleNames == e.design.ruleNames

/-! ## `fifoPipe`

The FIFO's registers come first, named after it, then its token, then the
other registers. `produce` and `consume` call the FIFO's methods inlined,
and `consume`'s `q.first` is read-only. -/

#guard scopeNames fifoPipe.design.flatten.top == ["q.valid", "q.data", "q.tok", "counter", "sink"]
#guard fifoPipe.design.flatten.ruleNames == ["produce", "consume"]
-- `fifoPipe2`, two levels deep: each FIFO's registers and token, then the
-- FIFO of FIFOs' token, and `move` as `q.move`.
#guard scopeNames fifoPipe2.design.flatten.top ==
  ["q.q1.valid", "q.q1.data", "q.q1.tok", "q.q2.valid", "q.q2.data", "q.q2.tok", "q.tok",
   "counter", "sink"]
#guard fifoPipe2.design.flatten.ruleNames == ["produce", "consume", "q.move"]

#guard fifoPipe.design.flatten.toString == r#"design fifoPipe
module top @(clk) : {}
  reg q.valid : bits 1 @clk = 0x0#1
  reg q.data : bits 8 @clk = 0x00#8
  inst q.tok =
    module q.tok @(clk) : {
        action deq : unit @clk;
        action enq : unit @clk } @(clk)
      method deq(arg) =
        skip
      method enq(arg) =
        skip
  reg counter : bits 8 @clk = 0x00#8
  reg sink : bits 8 @clk = 0x00#8
  rule produce @clk =
    (let arg = counter.rd0 in
     q.tok.enq();
     if q.valid.rd1 then abort
     else
       q.data.wr0(arg);
       q.valid.wr1(0x1#1));
    counter.wr0(counter.rd0 + 0x01#8)
  rule consume @clk =
    sink.wr0(let arg = skip in
      if q.valid.rd0 then q.data.rd0 else abort);
    let arg = skip in
    q.tok.deq();
    if q.valid.rd0 then q.valid.wr0(0x0#1) else abort
  schedule clk = [consume; produce]"#

-- Theorem 1 (`Design.flatten_tick`), four cycles: the FIFO is filled, then
-- both rules fire in every cycle.
#guard agreeRun O₀ fifoPipe.design (silent _ 4)
#guard agreeRun O₀ fifoPipe2.design (silent _ 4)
#guard (fifoPipe.design.flatten.cycles .fjfj O₀ 4 (fifoPipe.design.flatten.init O₀)).2.map
    (·.fired.fired) ==
  [["produce"], ["consume", "produce"], ["consume", "produce"], ["consume", "produce"]]

/-! ## `fjfjViolation`

`enq_deq` calls two action methods of `q`, which Fjfj forbids (α). In the
flattening the second is a second call of `q.tok`, so the rule fails
there too. -/

#guard scopeNames fjfjViolation.design.flatten.top == ["q.valid", "q.data", "q.tok"]
#guard toString (fjfjViolation.design.flatten.top.pretty "top") |>.splitOn "\n" |>.contains
  "    q.tok.deq();"
#guard agreeRun O₀ fjfjViolation.design (silent _ 2)
#guard ((fjfjViolation.design.flatten.tick .fjfj O₀ "clk" (.silent _)
    (fjfjViolation.design.flatten.init O₀)).2.fired) ==
  ⟨[], [("enq_deq", .repeatedActionCall "q.tok")]⟩
-- In the kernel too: the tree fails the rule on `q`, the flattening on its token.
#guard (fjfjViolation.design.fire .fjfj O₀ "enq_deq" (fjfjViolation.design.init O₀)).toOption.isNone
#guard (fjfjViolation.design.flatten.fire .fjfj O₀ "enq_deq"
  (fjfjViolation.design.flatten.init O₀)).toOption.isNone

/-! ## A design two levels deep

`top` has a sub-module `q`, which has a sub-module `p`, a counter with a
rule of its own. `q`'s methods call `p`'s, and `top`'s rule calls `q`'s. -/

namespace twoLevel

/-- `p`'s counter. -/
def c : Reg := .mk' (.bits 8) 1

/-- `c`. -/
def pScope : Scope := [("c", c.iface)]

/-- `p`'s interface: read the counter, bump it. -/
def pIface : Interface := ⟨["clk"], [], [⟨"get", .unit, .bits 8, "clk"⟩], [⟨"bump", .unit, "clk"⟩]⟩

/-- `get() = c.rd0`, `bump() = c.wr0(c.rd0 + 1)`, and `rule double =
c.wr1(c.rd1 + c.rd1)`, which sees `bump`'s write through port 1. -/
def pBody : Body pScope where
  iface := pIface
  rules := [⟨"double", "clk", .wr .p1 0 (.binop .add (.rd .p1 0) (.rd .p1 0))⟩]
  values := (ValueBodies.cons (.rd .p0 0) .nil : ValueBodies pScope pIface.values).get
  actions := (ActionBodies.cons (.wr .p0 0 (.binop .add (.rd .p0 0) (.const 1))) .nil :
    ActionBodies pScope pIface.actions).get
  schedule := Body.singleClock "clk" [.ruleAt 0]

/-- `p`. -/
def p : Module pIface := .node' pBody (.cons "c" (.reg c) .nil)

/-- `q`'s register. -/
def x : Reg := .mk' (.bits 8) 0

/-- `p`, `x`. -/
def qScope : Scope := [("p", pIface), ("x", x.iface)]

/-- `q`'s interface: peek at `p` and `x`, push a value. -/
def qIface : Interface := ⟨["clk"], [], [⟨"peek", .unit, .bits 8, "clk"⟩], [⟨"push", .bits 8, "clk"⟩]⟩

/-- `peek() = p.get() + x.rd0`, `push(v) = x.wr0(v); p.bump()`, and `rule
step = x.wr1(x.rd1 + 1)`; `p`'s schedule after `step`. -/
def qBody : Body qScope where
  iface := qIface
  rules := [⟨"step", "clk", .wr .p1 1 (.binop .add (.rd .p1 1) (.const 1))⟩]
  values := (ValueBodies.cons (.binop .add (.call 0 0 .skip) (.rd .p0 1)) .nil :
    ValueBodies qScope qIface.values).get
  actions := (ActionBodies.cons (.seq (.wr .p0 1 (.var .here)) (.act 0 0 .skip)) .nil :
    ActionBodies qScope qIface.actions).get
  schedule := Body.singleClock "clk" [.ruleAt 0, .instAt 0]

/-- `q`. -/
def q : Module qIface := .node' qBody (.cons "p" p (.cons "x" (.reg x) .nil))

/-- The top's register. -/
def out : Reg := .mk' (.bits 8) 0

/-- `q`, `out`. -/
def scope : Scope := [("q", qIface), ("out", out.iface)]

/-- `rule tick = out.wr0(q.peek()); q.push(out.rd0)`, then `q`'s schedule. -/
def body : Body scope :=
  .noMethods [⟨"tick", "clk", .seq (.wr .p0 1 (.call 0 0 .skip)) (.act 0 0 (.rd .p0 1))⟩]
    (Body.singleClock "clk" [.ruleAt 0, .instAt 0])

/-- The design. -/
def design : Design where
  name := "twoLevel"
  iface := .onClocks ["clk"]
  top := .node' body (.cons "q" q (.cons "out" (.reg out) .nil))

end twoLevel

#guard twoLevel.design.wf && twoLevel.design.flatten.wf
#guard scopeNames twoLevel.design.flatten.top == ["q.p.c", "q.p.tok", "q.x", "q.tok", "out"]
#guard twoLevel.design.flatten.ruleNames == ["tick", "q.step", "q.p.double"]
#guard twoLevel.design.ruleNames == ["tick", "q.step", "q.p.double"]
#guard (toString twoLevel.design.flatten.pretty).splitOn "\n" |>.contains
  "  schedule clk = [tick; q.step; q.p.double]"
#guard agreeRun O₀ twoLevel.design (silent _ 5)
-- What the cycles do: `tick` bumps `p` through `q` and `double` doubles it,
-- so `c` goes 1, 4, 10, 22; `out` gets `c + x`; `x` gets the old `out`, and
-- `step` adds one to it in the same cycle.
#guard (List.range 3).map (fun n =>
    flatRegs O₀ twoLevel.design (twoLevel.design.flatten.cycles .fjfj O₀ (n + 1)
      (twoLevel.design.flatten.init O₀)).1) ==
  [[("q.p.c", 4), ("q.x", 1), ("out", 1)], [("q.p.c", 10), ("q.x", 2), ("out", 5)],
   [("q.p.c", 22), ("q.x", 6), ("out", 12)]]

/-! ## Inputs, outputs, clocks, resets and memories -/

/-- Action method `put` of `io`. -/
def put : Fin io.design.iface.actions.length := ⟨0, by decide⟩

/-- Value method `get` of `io`. -/
def get : Fin io.design.iface.values.length := ⟨0, by decide⟩

/-- `io`'s environment with `put` driven with `v`. -/
def ioEnv (v : Option (BitVec 8)) : TickEnv io.design.iface :=
  { TickEnv.silent _ with actions := updateAt (TickEnv.silent _).actions put v }

#guard agreeRun O₀ io.design
  [("clk", ioEnv (some 5), fun _ => false), ("clk", ioEnv none, fun _ => false),
   ("clk", ioEnv (some 9), fun _ => false)]

/-- `twoClocks`' events: ticks of both clocks, with and without resets. -/
def twoEvents : List (String × TickEnv twoClocks.design.iface × (String → Bool)) :=
  [("clkA", .silent _, fun _ => false), ("clkB", .silent _, fun _ => false),
   ("clkA", .silent _, fun _ => false), ("clkB", .silent _, fun _ => false),
   ("clkA", .silent _, fun r => r == "rstA"), ("clkB", .silent _, fun r => r == "rstB"),
   ("clkB", .silent _, fun _ => false)]

#guard agreeRun O₀ twoClocks.design twoEvents
#guard agreeRun O₀ memFwd.design (silent _ 3)
#guard agreeRun O₀ memConflict.design (silent _ 2)
#guard agreeRun pipeline.oracle pipeline.design (silent _ 4)
-- Every example, five cycles.
#guard all.all fun e => agreeRun e.oracle e.design (List.replicate 5 (e.design.clocks.headD "clk",
  TickEnv.silent _, fun _ => false))

/-! ## Reset levels

A reset level is a leaf of the flattening at its path, `q.rst` for the one
of `resetLevels`' sub-module, beside the top's own; the tick sets the
levels of every leaf of a name in both, so the flattening ticks as the
design does through resets of both kinds, and setting a level and an
asynchronous reset commute with the flattening (`Design.flatten_level`). -/

#guard scopeNames resetLevels.design.flatten.top ==
  ["count", "inReset", "inAsync", "held", "q.rst", "q.tok", "rst", "arst"]
-- The parser would not give the flattening `q.rst`, so its levels print as
-- declared, where they are.
#guard (resetLevels.design.flatten.toString.splitOn "\n").filter (·.startsWith "  reset") ==
  ["  reset q.rst = rst", "  reset rst = rst", "  reset arst = arst"]
#guard agreeRun O₀ resetLevels.design
  [("clk", .silent _, fun _ => false), ("clk", .silent _, fun r => r == "rst"),
   ("clk", .silent _, fun _ => false), ("clk", .silent _, fun r => r == "arst"),
   ("slow", .silent _, fun _ => false), ("clk", .silent _, fun r => r == "arst"),
   ("clk", .silent _, fun r => r == "rst" || r == "arst"), ("slow", .silent _, fun _ => false)]
#guard [("rst", true), ("arst", true), ("rst", false), ("other", true)].all fun (rs, b) =>
  let D := resetLevels.design
  flatRegs O₀ D (D.flatten.level O₀ rs b (D.flatState O₀ (D.init O₀))) ==
    regs O₀ D (D.level O₀ rs b (D.init O₀))
#guard let D := resetLevels.design
  flatRegs O₀ D (D.flatten.asyncReset O₀ "arst" (D.flatState O₀ (D.init O₀))) ==
    regs O₀ D (D.asyncReset O₀ "arst" (D.init O₀))

/-! ## The kernel

Instances of `Design.flatten_denot`: firing rules and calling methods in
the flattening, from a flattened state, agree with the design's. -/

/-- Fires `rules` one at a time in a design and in its flattening, from the
initial state and its flattening, and checks that every outcome agrees:
both fail, or both succeed and the flattening's state is the flattened
state. -/
def agreeFire (O : Oracle) (D : Design) (rules : List String) : Bool :=
  go rules (D.init O) (D.flatten.init O)
where
  /-- The check from the states `s` and `sf`. -/
  go : List String → D.State O → D.flatten.State O → Bool
    | [], _, _ => true
    | n :: ns, s, sf =>
      match D.fire .fjfj O n s, D.flatten.fire .fjfj O n sf with
      | .ok s', .ok sf' => flatRegs O D sf' == regs O D s' && go ns s' sf'
      | .error _, .error _ => go ns s sf
      | _, _ => false

#guard agreeFire O₀ fifoPipe.design
  ["consume", "produce", "produce", "consume", "consume", "produce"]
#guard agreeFire O₀ twoLevel.design ["tick", "q.step", "q.p.double", "tick", "nope", "q.p.double"]
#guard agreeFire O₀ fjfjViolation.design ["enq_deq"]

-- `io`'s methods: driving `put` and reading `get`, from flattened states.
#guard [0, 7, 255].all fun (n : Nat) =>
  let s := io.design.callAction .fjfj O₀ put (BitVec.ofNat 8 n) (io.design.init O₀)
  let sf := io.design.flatten.callAction .fjfj O₀ put (BitVec.ofNat 8 n) (io.design.flatten.init O₀)
  match s, sf with
  | .ok s, .ok sf =>
    flatRegs O₀ io.design sf == regs O₀ io.design s &&
      io.design.callValue .fjfj O₀ get 0 s == io.design.flatten.callValue .fjfj O₀ get 0 sf
  | _, _ => false

-- `fifoPipe` has no methods, but its FIFO does: `q.enq` and `q.first` are
-- what `produce` and `consume` inline, and firing them agrees above.
#guard (fifoPipe.design.flatten.denot .fjfj O₀).rules.map (·.1) ==
  (fifoPipe.design.denot .fjfj O₀).rules.map (·.1)

/-! ## Why `Mode.fjfj`

An inlined method body shares its caller's β. In `Mode.strict`, which
fails a second call of one value method of one instance, a rule that
calls two methods of a child that both read one of its registers fails in
the flattening but not in the tree: so the theorems are about `Mode.fjfj`,
where β is not enforced dynamically and the well-formedness check enforces
it statically instead (`Action.valueCallCounts`). Here `consume` calls
`q.first` and `q.deq`, which both read `q.valid`, from a full FIFO. -/

/-- `fifoPipe` after one cycle, with a full FIFO. -/
def fullFifo : fifoPipe.design.State O₀ :=
  (fifoPipe.design.cycles .fjfj O₀ 1 (fifoPipe.design.init O₀)).1

#guard (fifoPipe.design.tick .strict O₀ "clk" (.silent _) fullFifo).2.fired.fired == ["consume"]
#guard (fifoPipe.design.flatten.tick .strict O₀ "clk" (.silent _)
    (fifoPipe.design.flatState O₀ fullFifo)).2.fired.fired == []
-- In `Mode.fjfj` they agree.
#guard (fifoPipe.design.flatten.tick .fjfj O₀ "clk" (.silent _)
    (fifoPipe.design.flatState O₀ fullFifo)).2.fired.fired ==
  (fifoPipe.design.tick .fjfj O₀ "clk" (.silent _) fullFifo).2.fired.fired
