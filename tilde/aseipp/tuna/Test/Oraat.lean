-- SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
-- SPDX-License-Identifier: Apache-2.0

module

public import Tuna.Proofs.Oraat
public import Tuna.Proofs.OraatTree
public import Tuna.Opt.Schedule
public import Tuna.Examples
public import Test.Common
-- Lets `#guard` run both semantics on the examples while this module elaborates.
meta import Tuna.Proofs.Oraat
meta import Tuna.Proofs.OraatTree
meta import Tuna.Opt.Schedule
meta import Tuna.Examples
meta import Test.Common

/-!
# One rule at a time

`Design.oraat` on the examples of Kôika §2-§4 and on the designs with
memories, inputs, outputs and resets: each instance is the theorem
applied, its hypotheses discharged by `decide`, and the `#guard`s compute
both sides on a concrete state, the kernel run of the tick's events and the
tick itself, and the events the tick stands for. Then `Design.oraat_tree`
on the designs with sub-modules, `fifoPipe`, `fjfjViolation` and a design
two levels deep, whose steps include their sub-modules' rules; and
`Design.oraat_externs` and `Design.oraat_tree_externs` on designs with a
stateful extern, whose port conflicts make rules abort, and
`Design.oraat_externs` on externs on two clocks with resets of both
kinds asserted (`resetDomains`), which reach the extern of their clock
only, in the kernel as in the tick. Last, every example scheduled
(`Design.schedule`): each tick of the scheduled design is replayed by the
kernel of the design as written (`Theorems.oraat_opt_externs`,
`Theorems.oraat_opt`).
-/

-- Exposed so that the code generator sees the designs defined here as other
-- modules would, which it insists on for code whose types mention them.
@[expose] public section

open Tuna Tuna.Examples Tuna.Test

/-! ## Helpers -/

/-- Both sides of the theorem on a state, as registers: the kernel run of
the tick's events from `s`, and the state the tick commits. -/
def bothSides (D : Design) (c : String) (env : TickEnv D.iface) (s : D.State O₀)
    (resets : String → Bool := fun _ => false) :
    Except Failure (List (String × Nat)) × List (String × Nat) :=
  ((D.run .fjfj O₀ (D.tickEvents .fjfj O₀ c env s resets) s).map (regValues O₀ D.top),
    regValues O₀ D.top (D.tick .fjfj O₀ c env s resets).1)

/-- A step, printed. -/
def describe {D : Design} : TickStep D.iface → String
  | .fire name => s!"fire {name}"
  | .action m arg => s!"action {D.iface.actions[m].name}({arg.toNat})"
  | .value m arg r => s!"value {D.iface.values[m].name}({arg.toNat}) = {r.toNat}"
  | .reset rs ds => s!"reset {", ".intercalate (rs ++ ds)}"
  | .level rs b => s!"level {rs} {b}"
  | .settle => "settle"

/-- The steps a tick stands for, printed. -/
def steps (D : Design) (c : String) (env : TickEnv D.iface) (s : D.State O₀)
    (resets : String → Bool := fun _ => false) : List String :=
  (D.tickSteps .fjfj O₀ c env s resets).map describe

/-! ## Kôika §4: `oraat`

"The same result can be obtained by running one rule per cycle, in the
order specified by the scheduler": for every state, environment, mode and
oracle. -/

theorem oraat_oraat (mode : Mode) (O : Oracle) (env : TickEnv oraat.design.iface)
    (R : oraat.design.State O) :
    oraat.design.run mode O (oraat.design.tickEvents mode O "clk" env R) R =
      .ok (oraat.design.tick mode O "clk" env R).1 :=
  Design.oraat_run mode O oraat.design (by decide) (by decide) (by decide) (by decide)
    env R

/-- `x` of `oraat`. -/
def oraatX : Fin oraat.scope.length := ⟨0, by decide⟩

/-- `oraat` with `x = 5`. -/
def oraat5 : oraat.design.State O₀ := updateAt (oraat.design.init O₀) oraatX 5#8

#guard steps oraat.design "clk" (.silent _) oraat5 == ["fire incr", "fire copy", "fire decr"]
#guard bothSides oraat.design "clk" (.silent _) oraat5 ==
  (.ok [("x", 5), ("y", 6)], [("x", 5), ("y", 6)])

/-! ## Kôika §2.3: `collatzEhr`

From 6 both rules fire; from 7 only `multiply` writes, but `divide`, which
writes nothing, still fires, and so is an event. -/

theorem oraat_collatzEhr (mode : Mode) (O : Oracle) (env : TickEnv collatzEhr.design.iface)
    (R : collatzEhr.design.State O) :
    collatzEhr.design.run mode O (collatzEhr.design.tickEvents mode O "clk" env R) R =
      .ok (collatzEhr.design.tick mode O "clk" env R).1 :=
  Design.oraat_run mode O collatzEhr.design (by decide) (by decide) (by decide) (by decide)
    env R

/-- `r` of `collatzEhr`. -/
def ehrR : Fin collatzEhr.scope.length := ⟨0, by decide⟩

/-- `collatzEhr` holding `v`. -/
def ehrFrom (v : BitVec 8) : collatzEhr.design.State O₀ :=
  updateAt (collatzEhr.design.init O₀) ehrR v

#guard steps collatzEhr.design "clk" (.silent _) (ehrFrom 6) == ["fire divide", "fire multiply"]
#guard bothSides collatzEhr.design "clk" (.silent _) (ehrFrom 6) == (.ok [("r", 10)], [("r", 10)])
#guard bothSides collatzEhr.design "clk" (.silent _) (ehrFrom 7) == (.ok [("r", 22)], [("r", 22)])
#guard bothSides collatzEhr.design "clk" (.silent _) (ehrFrom 8) == (.ok [("r", 4)], [("r", 4)])

/-! ## Forwarding through port 1: `fwd` -/

theorem oraat_fwd (mode : Mode) (O : Oracle) (env : TickEnv fwd.design.iface)
    (R : fwd.design.State O) :
    fwd.design.run mode O (fwd.design.tickEvents mode O "clk" env R) R =
      .ok (fwd.design.tick mode O "clk" env R).1 :=
  Design.oraat_run mode O fwd.design (by decide) (by decide) (by decide) (by decide)
    env R

/-- `r` of `fwd`. -/
def fwdR : Fin fwd.scope.length := ⟨0, by decide⟩

/-- `fwd` with `r` holding `v`. -/
def fwdFrom (v : BitVec 3) : fwd.design.State O₀ := updateAt (fwd.design.init O₀) fwdR v

#guard steps fwd.design "clk" (.silent _) (fwdFrom 3) == ["fire inc_r", "fire check_r"]
#guard bothSides fwd.design "clk" (.silent _) (fwdFrom 3) ==
  (.ok [("r", 4), ("s", 4)], [("r", 4), ("s", 4)])
#guard bothSides fwd.design "clk" (.silent _) (fwdFrom 5) ==
  (.ok [("r", 5), ("s", 0)], [("r", 5), ("s", 0)])

/-! ## A memory: `memFwd`

`readSame` sees `writer`'s port-0 write forwarded through port 1 within the
cycle, which in the kernel is a read after the write. -/

theorem oraat_memFwd (mode : Mode) (O : Oracle) (env : TickEnv memFwd.design.iface)
    (R : memFwd.design.State O) :
    memFwd.design.run mode O (memFwd.design.tickEvents mode O "clk" env R) R =
      .ok (memFwd.design.tick mode O "clk" env R).1 :=
  Design.oraat_run mode O memFwd.design (by decide) (by decide) (by decide) (by decide)
    env R

#guard steps memFwd.design "clk" (.silent _) (memFwd.design.init O₀) ==
  ["fire writer", "fire readSame", "fire readOther"]
#guard (bothSides memFwd.design "clk" (.silent _) (memFwd.design.init O₀)).1 ==
  .ok (bothSides memFwd.design "clk" (.silent _) (memFwd.design.init O₀)).2
#guard ((bothSides memFwd.design "clk" (.silent _) (memFwd.design.init O₀)).2.drop 4) ==
  [("x", 0x2a), ("y", 0x2a), ("z", 0xa1)]

/-! ## Inputs and outputs: `io`

The environment's input `put` is an action event at its place in the
schedule, and its output `get` returns in the kernel, after the events
before it, what it returns in the tick. -/

theorem oraat_io (mode : Mode) (O : Oracle) (env : TickEnv io.design.iface)
    (R : io.design.State O) :
    io.design.run mode O (io.design.tickEvents mode O "clk" env R) R =
      .ok (io.design.tick mode O "clk" env R).1 :=
  Design.oraat_run mode O io.design (by decide) (by decide) (by decide) (by decide)
    env R

/-- `get`, the output of `io`. -/
def get : Fin io.design.iface.values.length := ⟨0, by decide⟩

/-- `put`, the input of `io`. -/
def put : Fin io.design.iface.actions.length := ⟨0, by decide⟩

theorem oraat_io_get (mode : Mode) (O : Oracle) (env : TickEnv io.design.iface)
    (R : io.design.State O) {v : io.design.iface.values[get].ret.denote}
    (h : (io.design.tick mode O "clk" env R).2.out.values get = some (.ok v)) :
    ∃ pre post s,
      io.design.tickSteps mode O "clk" env R = pre ++ .value get (env.values get) v :: post ∧
      io.design.run mode O (pre.filterMap io.design.stepEvent) R = .ok s ∧
      io.design.callValue mode O get (env.values get) s = .ok v :=
  Design.oraat_value mode O io.design (by decide) (by decide) (by decide) (by decide)
    env R h

/-- The environment driving `put` with `v`, if any. -/
def ioEnv (v : Option (BitVec 8)) : TickEnv io.design.iface :=
  { TickEnv.silent _ with actions := updateAt (TickEnv.silent _).actions put v }

#guard steps io.design "clk" (ioEnv (some 5)) (io.design.init O₀) ==
  ["action put(5)", "value get(0) = 5", "fire bump"]
#guard bothSides io.design "clk" (ioEnv (some 5)) (io.design.init O₀) ==
  (.ok [("v", 6)], [("v", 6)])
#guard steps io.design "clk" (ioEnv none) (io.design.init O₀) == ["value get(0) = 0", "fire bump"]

-- The read, replayed: the kernel's `get` after the events before it.
#guard ((io.design.run .fjfj O₀ [.action put 5] (io.design.init O₀)).bind
    (io.design.callValue .fjfj O₀ get 0)).map BitVec.toNat == .ok 5

/-! ## Resets: `twoClocks`

A tick of `clkA` with `rstA` asserted: the reset is the last event. `rstB`
is a reset of the other clock, so it may not be asserted in this tick. -/

theorem oraat_twoClocks (mode : Mode) (O : Oracle) (env : TickEnv twoClocks.design.iface)
    (R : twoClocks.design.State O) :
    twoClocks.design.run mode O
        (twoClocks.design.tickEvents mode O "clkA" env R (· == "rstA")) R =
      .ok (twoClocks.design.tick mode O "clkA" env R (· == "rstA")).1 :=
  Design.oraat_run mode O twoClocks.design (by decide) (by decide) (by decide) (by decide)
    env R

/-- `twoClocks` after three ticks of `clkA`: `a` is 3. -/
def threeA : twoClocks.design.State O₀ :=
  (twoClocks.design.runCycles .fjfj O₀ (List.replicate 3 (.silent "clkA"))
    (twoClocks.design.init O₀)).1

#guard steps twoClocks.design "clkA" (.silent _) threeA (· == "rstA") ==
  ["level rstA true", "fire countA", "reset rstA"]
#guard bothSides twoClocks.design "clkA" (.silent _) threeA (· == "rstA") ==
  (.ok [("a", 0), ("s1", 0), ("s2", 0)], [("a", 0), ("s1", 0), ("s2", 0)])
#guard bothSides twoClocks.design "clkA" (.silent _) threeA ==
  (.ok [("a", 4), ("s1", 0), ("s2", 0)], [("a", 4), ("s1", 0), ("s2", 0)])

/-! ## The fired rules are the tick's

The rules the steps fire are the ones the tick reports as fired, in
order. -/

example (mode : Mode) (O : Oracle) (env : TickEnv oraat.design.iface) (R : oraat.design.State O) :
    (oraat.design.tickSteps mode O "clk" env R).filterMap TickStep.rule? =
      (oraat.design.tick mode O "clk" env R).2.fired.fired :=
  Design.tickSteps_fired mode O oraat.design (by decide) "clk" env R _

/-! ## Module trees: `oraat_tree`

Kôika's Theorem 1 for designs with sub-modules, in `Mode.fjfj`: the steps
of a tick are read off the tick, so they include the rules of the
sub-modules wherever their parents' schedules run them, named with their
paths, and the kernel fires them by those names. The hypotheses are the
flat theorem's without flatness: no externs, well-formedness and distinct
rule names (by `decide`). -/

/-- The names the kernel gives a design's rules, `Design.ruleNames`, are
distinct if they are, spelled out from the design's rules: `decide` cannot
run `String.intercalate`, so a design's names are computed by `simp` and
compared as literals. -/
theorem ruleNames_nodup (D : Design) (rules : List (List String × String × String))
    (h : D.rules = rules)
    (hn : (rules.map fun x => String.intercalate "." (x.1 ++ [x.2.1])).Nodup) :
    D.ruleNames.Nodup := by
  have e : D.ruleNames = rules.map fun x => String.intercalate "." (x.1 ++ [x.2.1]) := by
    rw [Design.ruleNames, h]
  rw [e]; exact hn

/-- The steps of a tick of a design's flattening from the flattened state,
printed: they are the design's (`Module.flatten_tickSteps`). -/
def flatSteps (D : Design) (c : String) (env : TickEnv D.iface) (s : D.State O₀) : List String :=
  (D.flatten.tickSteps .fjfj O₀ c env (D.flatState O₀ s)).map (describe (D := D.flatten))

theorem oraat_tree_fifoPipe (O : Oracle) (env : TickEnv fifoPipe.design.iface)
    (R : fifoPipe.design.State O) :
    fifoPipe.design.Replays .fjfj O (fifoPipe.design.tickSteps .fjfj O "clk" env R) R
      (fifoPipe.design.tick .fjfj O "clk" env R).1 :=
  Design.oraat_tree O fifoPipe.design rfl (by decide)
    (ruleNames_nodup _ [([], "produce", "clk"), ([], "consume", "clk")] (by decide)
      (by simp only [List.map_cons, List.map_nil, List.nil_append, String.intercalate_singleton]
          decide))
    (by decide) env R

/-- `fifoPipe` after one cycle, with a full FIFO. -/
def fullFifo : fifoPipe.design.State O₀ :=
  (fifoPipe.design.cycles .fjfj O₀ 1 (fifoPipe.design.init O₀)).1

-- From the start only `produce` fires (`consume` finds the FIFO empty); then
-- both, `consume` first, through the FIFO's methods.
#guard steps fifoPipe.design "clk" (.silent _) (fifoPipe.design.init O₀) == ["fire produce"]
#guard bothSides fifoPipe.design "clk" (.silent _) (fifoPipe.design.init O₀) ==
  (.ok [("q.valid", 1), ("q.data", 0), ("counter", 1), ("sink", 0)],
    [("q.valid", 1), ("q.data", 0), ("counter", 1), ("sink", 0)])
#guard steps fifoPipe.design "clk" (.silent _) fullFifo == ["fire consume", "fire produce"]
#guard bothSides fifoPipe.design "clk" (.silent _) fullFifo ==
  (.ok [("q.valid", 1), ("q.data", 1), ("counter", 2), ("sink", 0)],
    [("q.valid", 1), ("q.data", 1), ("counter", 2), ("sink", 0)])
#guard flatSteps fifoPipe.design "clk" (.silent _) fullFifo ==
  steps fifoPipe.design "clk" (.silent _) fullFifo
-- Four cycles, each explained by the kernel.
#guard (List.range 4).all fun n =>
  let s := (fifoPipe.design.cycles .fjfj O₀ n (fifoPipe.design.init O₀)).1
  (bothSides fifoPipe.design "clk" (.silent _) s).1 ==
    .ok (bothSides fifoPipe.design "clk" (.silent _) s).2

/-! `fjfjViolation`: `enq_deq` calls two action methods of `q` and fails,
in the tick and in the kernel; it is simply not among the steps, and the
tick changes nothing. -/

theorem oraat_tree_fjfjViolation (O : Oracle) (env : TickEnv fjfjViolation.design.iface)
    (R : fjfjViolation.design.State O) :
    fjfjViolation.design.Replays .fjfj O (fjfjViolation.design.tickSteps .fjfj O "clk" env R) R
      (fjfjViolation.design.tick .fjfj O "clk" env R).1 :=
  Design.oraat_tree O fjfjViolation.design rfl (by decide) (by decide) (by decide) env R

#guard steps fjfjViolation.design "clk" (.silent _) (fjfjViolation.design.init O₀) == []
#guard ((fjfjViolation.design.tick .fjfj O₀ "clk" (.silent _)
    (fjfjViolation.design.init O₀)).2.fired.failed.map (·.1)) == ["enq_deq"]
#guard bothSides fjfjViolation.design "clk" (.silent _) (fjfjViolation.design.init O₀) ==
  (.ok [("q.valid", 0), ("q.data", 0)], [("q.valid", 0), ("q.data", 0)])

/-! A design two levels deep, as in `Test/Flatten.lean`: `top` has a
sub-module `q`, which has a sub-module `p`, a counter with a rule of its
own. `q`'s methods call `p`'s, and `top`'s rule calls `q`'s. -/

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

theorem oraat_tree_twoLevel (O : Oracle) (env : TickEnv twoLevel.design.iface)
    (R : twoLevel.design.State O) :
    twoLevel.design.Replays .fjfj O (twoLevel.design.tickSteps .fjfj O "clk" env R) R
      (twoLevel.design.tick .fjfj O "clk" env R).1 :=
  Design.oraat_tree O twoLevel.design rfl (by decide)
    (ruleNames_nodup _ [([], "tick", "clk"), (["q"], "step", "clk"), (["q", "p"], "double", "clk")]
      (by decide)
      (by simp only [List.map_cons, List.map_nil, List.nil_append, List.cons_append,
            String.intercalate_singleton, String.intercalate_cons_cons]
          decide))
    (by decide) env R

/-- `twoLevel` after `n` cycles. -/
def twoLevelAfter (n : Nat) : twoLevel.design.State O₀ :=
  (twoLevel.design.cycles .fjfj O₀ n (twoLevel.design.init O₀)).1

-- Every cycle fires `tick`, then `q`'s `step`, then `p`'s `double`, which the
-- kernel fires by their paths; `c` goes 1, 4, 10, 22.
#guard steps twoLevel.design "clk" (.silent _) (twoLevelAfter 0) ==
  ["fire tick", "fire q.step", "fire q.p.double"]
#guard flatSteps twoLevel.design "clk" (.silent _) (twoLevelAfter 0) ==
  steps twoLevel.design "clk" (.silent _) (twoLevelAfter 0)
#guard (List.range 3).map
    (fun n => bothSides twoLevel.design "clk" (.silent _) (twoLevelAfter n)) ==
  [(.ok [("q.p.c", 4), ("q.x", 1), ("out", 1)], [("q.p.c", 4), ("q.x", 1), ("out", 1)]),
   (.ok [("q.p.c", 10), ("q.x", 2), ("out", 5)], [("q.p.c", 10), ("q.x", 2), ("out", 5)]),
   (.ok [("q.p.c", 22), ("q.x", 6), ("out", 12)], [("q.p.c", 22), ("q.x", 6), ("out", 12)])]
-- The kernel's events, by name, are the rules the tick reports as fired, as
-- `Design.tickSteps_fired_tree` says of every tick.
#guard (twoLevel.design.tickEvents .fjfj O₀ "clk" (.silent _) (twoLevelAfter 1)).map
    (fun | .fire r => r | _ => "") == ["tick", "q.step", "q.p.double"]
#guard (twoLevel.design.tick .fjfj O₀ "clk" (.silent _) (twoLevelAfter 1)).2.fired.fired ==
  ["tick", "q.step", "q.p.double"]

example (O : Oracle) (env : TickEnv twoLevel.design.iface) (R : twoLevel.design.State O) :
    (twoLevel.design.tickSteps .fjfj O "clk" env R).filterMap TickStep.rule? =
      (twoLevel.design.tick .fjfj O "clk" env R).2.fired.fired :=
  Design.tickSteps_fired_tree O twoLevel.design "clk" env R _ (by decide)

/-! ## Why `flatExt` rather than `IsFlat`

`Module.IsFlat` allows a childless node with rules, whose rule `r` the
kernel fires by its path, `q.r`; with only the rules' own names distinct,
as the flat theorem asks, a rule of the top may be called `q.r` too. Here
the top's `q.r` aborts and `q`'s `r` fires, so the tick's step is `fire
q.r`, which the kernel looks up among the top's rules first, and fails.
`Module.flatExt` excludes such nodes (`Module.flatExt_of_isFlat`); for
trees, the hypothesis is on the names with their paths. -/

namespace shadow

/-- A childless node with a rule `r` that does nothing. -/
def q : Module (.onClocks ["clk"]) :=
  .node' (.noMethods [⟨"r", "clk", .skip⟩] (Body.singleClock "clk" [.ruleAt 0]) : Body []) .nil

/-- `q`. -/
def scope : Scope := [("q", .onClocks ["clk"])]

/-- A rule `q.r` that aborts, then `q`'s schedule. -/
def design : Design where
  name := "shadow"
  iface := .onClocks ["clk"]
  top := .node' (.noMethods [⟨"q.r", "clk", .abort⟩]
    (Body.singleClock "clk" [.ruleAt 0, .instAt 0]) : Body scope) (.cons "q" q .nil)

end shadow

#guard shadow.design.wf && decide shadow.design.top.IsFlat && !shadow.design.top.flatExt &&
  decide (shadow.design.rules.map (·.2.1)).Nodup
#guard steps shadow.design "clk" (.silent _) (shadow.design.init O₀) == ["fire q.r"]
#guard match (bothSides shadow.design "clk" (.silent _) (shadow.design.init O₀)).1 with
  | .error .abort => true
  | _ => false

/-! ## Externs: `byte`

One rule at a time with externs (`Design.oraat_externs`): a byte `x` with a
value method `peek` and the action methods `add` and `double`, in that
order, which do not commute, and a register `seen`. In a tick a value call
after an action call of an earlier rule aborts (`externValueAfterAction`),
and so does an action call after an earlier call of a later method
(`externActionOrder`); the rules that fire, fired one at a time in the
kernel, reach the state the tick commits. The design declares a reset
`rst` on `clk`, which puts the byte back to 3: a tick with `rst` asserted
applies it after the byte's calls, and the kernel after the rules. -/

namespace byte

/-- `peek`, then `add`, then `double`. -/
def iface : Interface :=
  ⟨["clk"], [⟨"rst", "clk", .sync, .high⟩], [⟨"peek", .unit, .bits 8, "clk"⟩],
    [⟨"add", .bits 8, "clk"⟩, ⟨"double", .unit, "clk"⟩]⟩

/-- The byte, starting at 3, and back to 3 at every reset. `add` refuses
to add nothing, whatever the state, so it is ready after a `double` as
before it. -/
def denot : Denot iface where
  State := BitVec 8
  init := 3
  rules := []
  value
    | ⟨0, _⟩, s, _ => .ok s
    | ⟨_ + 1, h⟩, _, _ => absurd h (by simp [iface])
  action
    | ⟨0, _⟩, s, v => if v = 0 then .error .abort else .ok (BitVec.add s v)
    | ⟨1, _⟩, s, _ => .ok (BitVec.add s s)
    | ⟨_ + 2, h⟩, _, _ => absurd h (by simp [iface])
  reset _ _ := 3
  tick _ s := s
  format s := repr s

/-- The byte changes between resets only through its calls, and a
`double` it accepts it still accepts after an `add` (it accepts every
one). -/
theorem denot_callDriven : denot.CallDriven where
  tick _ _ := rfl
  ready m' m hlt _ _ _ _ _ _ := by
    match m', m with
    | _, ⟨0, _⟩ => exact (Nat.not_lt_zero _ hlt).elim
    | _, ⟨1, _⟩ => exact ⟨_, rfl⟩
    | _, ⟨_ + 2, h⟩ => exact absurd h (by simp [iface])

/-- The oracle with the byte. -/
def O : Oracle := .ofList [("byte", ⟨iface, denot⟩)]

theorem O_byte : O.denot "byte" iface [] = denot := by
  show Oracle.ofList.find "byte" iface [("byte", ⟨iface, denot⟩)] = denot
  unfold Oracle.ofList.find
  split
  · rfl
  · rename_i h
    exact absurd ⟨rfl, rfl⟩ h

/-- Where `look` copies the byte. -/
def seen : Reg := .mk' (.bits 8) 0

/-- `x`, `seen`. -/
def scope : Scope := [("x", iface), ("seen", seen.iface)]

/-- `seen.wr0(x.peek())` -/
def look : Rule scope := ⟨"look", "clk", .wr .p0 1 (.call 0 0 .skip)⟩

/-- `x.add(1)` -/
def add : Rule scope := ⟨"add", "clk", .act 0 0 (.const 1)⟩

/-- `x.add(0)`, which the byte refuses. -/
def addZero : Rule scope := ⟨"addZero", "clk", .act 0 0 (.const 0)⟩

/-- `x.double()` -/
def double : Rule scope := ⟨"double", "clk", .act 0 1 .skip⟩

/-- `x.add(1); seen.wr0(x.peek())`: the read sees the state the rule
started in. -/
def addLook : Rule scope :=
  ⟨"addLook", "clk", .seq (.act 0 0 (.const 1)) (.wr .p0 1 (.call 0 0 .skip))⟩

/-- The rules `rules`, scheduled in order, with a synchronous reset `rst`
that only the byte samples. -/
def design (rules : List (Rule scope)) : Design where
  name := "byte"
  iface := .onClocks ["clk"] [⟨"rst", "clk", .sync, .high⟩]
  top :=
    .node' (.noMethodsOn ["clk"] [⟨"rst", "clk", .sync, .high⟩] rules
      (Body.singleClock "clk" ((List.finRange rules.length).map .rule)))
    (.cons "x" (.extern "byte" iface []) (.cons "seen" (.reg seen) .nil))

/-- The design's one extern is the byte, which is call-driven. -/
theorem callDrivenOn (rules : List (Rule scope)) : O.CallDrivenOn (design rules) := by
  intro p name I args h
  have he : (design rules).externs = [(["x"], "byte", iface, [])] := rfl
  rw [he, List.mem_singleton] at h
  cases h
  rw [O_byte]
  exact denot_callDriven

/-- Both sides of the theorem from `s`, with the resets `resets`
asserted, printed: the kernel run of the tick's events, and the state the
tick commits. -/
def sides (rules : List (Rule scope)) (s : (design rules).State O)
    (resets : String → Bool := fun _ => false) : Except Failure String × String :=
  (((design rules).run .fjfj O ((design rules).tickEvents .fjfj O "clk" (.silent _) s resets)
        s).map
      fun s' => toString ((design rules).formatState O s'),
    toString ((design rules).formatState O
      ((design rules).tick .fjfj O "clk" (.silent _) s resets).1))

/-- The steps of a tick from `s`, with the resets `resets` asserted,
printed. -/
def steps (rules : List (Rule scope)) (s : (design rules).State O)
    (resets : String → Bool := fun _ => false) : List String :=
  ((design rules).tickSteps .fjfj O "clk" (.silent _) s resets).map describe

/-- The rules that failed in a tick from `s`, and why. -/
def failed (rules : List (Rule scope)) (s : (design rules).State O) :
    List (String × Failure) :=
  ((design rules).tick .fjfj O "clk" (.silent _) s).2.fired.failed

end byte

/-- `Design.oraat_externs_run` for every list of rules over the byte that
satisfies the theorem's hypotheses on the design, which `decide` checks. -/
theorem oraat_byte (rules : List (Rule byte.scope)) (hflat : (byte.design rules).top.flatExt)
    (hwf : (byte.design rules).WF) (hnames : ((byte.design rules).rules.map (·.2.1)).Nodup)
    (mode : Mode) (env : TickEnv (byte.design rules).iface)
    (R : (byte.design rules).State byte.O) :
    (byte.design rules).run mode byte.O ((byte.design rules).tickEvents mode byte.O "clk" env R) R =
      .ok ((byte.design rules).tick mode byte.O "clk" env R).1 :=
  Design.oraat_externs_run mode byte.O _ hflat hwf hnames (byte.callDrivenOn rules)
    (List.mem_singleton_self _) env R

open byte in
example (mode : Mode) (env : TickEnv (design [look, add, double]).iface)
    (R : (design [look, add, double]).State O) :
    (design [look, add, double]).run mode O
        ((design [look, add, double]).tickEvents mode O "clk" env R) R =
      .ok ((design [look, add, double]).tick mode O "clk" env R).1 :=
  oraat_byte _ (by decide) (by decide) (by decide) mode env R

/-- `Design.oraat_externs` with the reset `rst` asserted, for every list of
rules over the byte that satisfies the theorem's hypotheses on the design:
the kernel's reset step after the rules resets the byte as the tick does
after its calls. -/
theorem oraat_byte_reset (rules : List (Rule byte.scope)) (hflat : (byte.design rules).top.flatExt)
    (hwf : (byte.design rules).WF) (hnames : ((byte.design rules).rules.map (·.2.1)).Nodup)
    (mode : Mode) (env : TickEnv (byte.design rules).iface)
    (R : (byte.design rules).State byte.O) :
    (byte.design rules).Replays mode byte.O
      ((byte.design rules).tickSteps mode byte.O "clk" env R (· == "rst")) R
      ((byte.design rules).tick mode byte.O "clk" env R (· == "rst")).1 :=
  Design.oraat_externs mode byte.O _ hflat hwf hnames (byte.callDrivenOn rules)
    (List.mem_singleton_self _) env R

open byte in
example (mode : Mode) (env : TickEnv (design [look, add, double]).iface)
    (R : (design [look, add, double]).State O) :
    (design [look, add, double]).run mode O
        ((design [look, add, double]).tickEvents mode O "clk" env R (· == "rst")) R =
      .ok ((design [look, add, double]).tick mode O "clk" env R (· == "rst")).1 :=
  (oraat_byte_reset _ (by decide) (by decide) (by decide) mode env R).run

open byte in
example (mode : Mode) (env : TickEnv (design [double, add, look]).iface)
    (R : (design [double, add, look]).State O) :
    (design [double, add, look]).run mode O
        ((design [double, add, look]).tickEvents mode O "clk" env R) R =
      .ok ((design [double, add, look]).tick mode O "clk" env R).1 :=
  oraat_byte _ (by decide) (by decide) (by decide) mode env R

open byte in
-- In method order every rule fires: `look` reads 3, then (3 + 1) · 2.
#guard steps [look, add, double] ((design _).init O) ==
  ["level rst false", "fire look", "fire add", "fire double"]
open byte in
#guard sides [look, add, double] ((design _).init O) ==
  (.ok "{ x := 0x08#8, seen := 0x03#8 }", "{ x := 0x08#8, seen := 0x03#8 }")
open byte in
-- `look` after `add` aborts: the tick would read 3 where the kernel reads 4.
#guard steps [add, look] ((design _).init O) == ["level rst false", "fire add"]
open byte in
#guard failed [add, look] ((design _).init O) == [("look", .externValueAfterAction "x" "peek")]
open byte in
#guard sides [add, look] ((design _).init O) ==
  (.ok "{ x := 0x04#8, seen := 0x00#8 }", "{ x := 0x04#8, seen := 0x00#8 }")
open byte in
-- `add` after `double` aborts: the commit would apply it first, (3 + 1) · 2,
-- where the kernel, firing both, gives 3 · 2 + 1.
#guard steps [double, add] ((design _).init O) == ["level rst false", "fire double"]
open byte in
#guard failed [double, add] ((design _).init O) ==
  [("add", .externActionOrder "x" "add" "double")]
open byte in
#guard sides [double, add] ((design _).init O) ==
  (.ok "{ x := 0x06#8, seen := 0x00#8 }", "{ x := 0x06#8, seen := 0x00#8 }")
open byte in
#guard ((design [double, add]).run .fjfj O [.fire "double", .fire "add"] ((design _).init O)).map
    (fun s => toString ((design [double, add]).formatState O s)) ==
  .ok "{ x := 0x07#8, seen := 0x00#8 }"
open byte in
-- Both conflicts in one tick.
#guard steps [double, add, look] ((design _).init O) == ["level rst false", "fire double"]
open byte in
#guard failed [double, add, look] ((design _).init O) ==
  [("add", .externActionOrder "x" "add" "double"), ("look", .externValueAfterAction "x" "peek")]
open byte in
#guard sides [double, add, look] ((design _).init O) ==
  (.ok "{ x := 0x06#8, seen := 0x00#8 }", "{ x := 0x06#8, seen := 0x00#8 }")
open byte in
-- A call the byte refuses aborts its rule in both semantics, and leaves no
-- call behind for the rules after it.
#guard steps [addZero, look, double] ((design _).init O) ==
  ["level rst false", "fire look", "fire double"]
open byte in
#guard failed [addZero, look, double] ((design _).init O) ==
  [("addZero", .inMethod "x" "add" .abort)]
open byte in
#guard sides [addZero, look, double] ((design _).init O) ==
  (.ok "{ x := 0x06#8, seen := 0x03#8 }", "{ x := 0x06#8, seen := 0x03#8 }")
open byte in
-- A read after an action call of the same rule sees the state the rule
-- started in, in both semantics.
#guard sides [addLook, double] ((design _).init O) ==
  (.ok "{ x := 0x08#8, seen := 0x03#8 }", "{ x := 0x08#8, seen := 0x03#8 }")
open byte in
-- With `rst` asserted, the byte is reset after its calls: `look` read 3 and
-- the calls made 8, then the reset wins, in the tick and in the kernel,
-- whose reset step comes after the rules.
#guard steps [look, add, double] ((design _).init O) (· == "rst") ==
  ["level rst true", "fire look", "fire add", "fire double", "reset rst"]
open byte in
#guard sides [look, add, double] ((design _).init O) (· == "rst") ==
  (.ok "{ x := 0x03#8, seen := 0x03#8 }", "{ x := 0x03#8, seen := 0x03#8 }")
open byte in
#guard sides [double, add, look] (((design _).cycles .fjfj O 2 ((design _).init O)).1)
    (· == "rst") ==
  (.ok "{ x := 0x03#8, seen := 0x00#8 }", "{ x := 0x03#8, seen := 0x00#8 }")
open byte in
-- Four cycles of every schedule above, each explained by the kernel, with
-- and without `rst`.
#guard [[look, add, double], [add, look], [double, add], [double, add, look],
    [addZero, look, double], [addLook, double]].all fun rules =>
  (List.range 4).all fun n =>
    let s := ((design rules).cycles .fjfj O n ((design rules).init O)).1
    (sides rules s).1 == .ok (sides rules s).2 &&
      (sides rules s (· == "rst")).1 == .ok (sides rules s (· == "rst")).2

/-! ## Externs on two clocks: `resetDomains`

`Design.oraat_externs` on `resetDomains` (`Tuna.Examples`): an accumulator
on each of two clocks, and a synchronous and an asynchronous reset on
each. A tick of `clkA` with the resets of `clkA` asserted is explained by
the kernel: the rules, then one reset step of the asserted resets, which
in the kernel reaches the accumulator of `clkA`, connected to them, and
not that of `clkB`, as the tick's commit does (`Module.commit_leaf`). -/

namespace resetDomainsOraat

open resetDomains

/-- The accumulator changes between resets only through its calls, on
every clock; with one action method, readiness is ordered trivially. -/
theorem accDenot_callDriven (c : String) (rs : List ResetPort) : (accDenot c rs).CallDriven where
  tick _ _ := rfl
  ready m' m hlt _ _ _ _ _ _ := by
    have hm : m.val < 1 := m.isLt
    have : m'.val < m.val := hlt
    omega

/-- Every extern of the oracle of a table is call-driven when every entry
of the table is: an extern the table does not cover is `Denot.stuck`,
whose calls all fail. -/
theorem ofList_callDriven (table : List (String × (Σ I : Interface, Denot I)))
    (h : ∀ x ∈ table, x.2.2.CallDriven) (name : String) (I : Interface) (args : ExternArgs) :
    ((Oracle.ofList table).denot name I args).CallDriven := by
  show (Oracle.ofList.find name I table).CallDriven
  induction table with
  | nil =>
    unfold Oracle.ofList.find
    exact ⟨fun _ _ => rfl, fun _ _ _ _ _ _ _ h' _ => by simp [Denot.stuck] at h'⟩
  | cons x rest ih =>
    obtain ⟨n, J, d⟩ := x
    unfold Oracle.ofList.find
    split
    · rename_i hc
      obtain ⟨rfl, rfl⟩ := hc
      exact h ⟨n, J, d⟩ List.mem_cons_self
    · exact ih fun y hy => h y (List.mem_cons_of_mem _ hy)

/-- Both accumulators are call-driven. -/
theorem callDrivenOn : oracle.CallDrivenOn design := fun _ name I args _ =>
  ofList_callDriven table (fun x hx => by
    simp only [table, List.mem_cons, List.not_mem_nil, or_false] at hx
    rcases hx with rfl | rfl <;> exact accDenot_callDriven _ _) name I args

/-- The resets of `clkA`, both kinds, asserted. -/
def assertA : String → Bool := fun r => r == "rstA" || r == "arstA"

/-- The resets of `clkB`, both kinds, asserted. -/
def assertB : String → Bool := fun r => r == "rstB" || r == "arstB"

/-- Two ticks of each clock from the initial state, interleaved. -/
def warm : design.State oracle :=
  (design.runCycles .fjfj oracle [.silent "clkA", .silent "clkB", .silent "clkA", .silent "clkB"]
    (design.init oracle)).1

/-- Both sides of the theorem for a tick of `c` from `s` with the resets
`resets` asserted, printed: the kernel run of the tick's events, and the
state the tick commits. -/
def sides (c : String) (s : design.State oracle) (resets : String → Bool) :
    Except Failure String × String :=
  ((design.run .fjfj oracle (design.tickEvents .fjfj oracle c (.silent _) s resets) s).map
      fun s' => toString (design.formatState oracle s'),
    toString (design.formatState oracle (design.tick .fjfj oracle c (.silent _) s resets).1))

/-- The steps of a tick of `c` from `s` with `resets` asserted, printed. -/
def steps (c : String) (s : design.State oracle) (resets : String → Bool) : List String :=
  (design.tickSteps .fjfj oracle c (.silent _) s resets).map describe

end resetDomainsOraat

/-- `Design.oraat_externs` on `resetDomains`, for every clock, every
assertion of resets of that clock, every environment and every state. -/
theorem oraat_resetDomains (mode : Mode) {c : String} (hc : c ∈ resetDomains.design.clocks)
    {resets : String → Bool} (env : TickEnv resetDomains.design.iface)
    (R : resetDomains.design.State resetDomains.oracle) :
    resetDomains.design.Replays mode resetDomains.oracle
      (resetDomains.design.tickSteps mode resetDomains.oracle c env R resets) R
      (resetDomains.design.tick mode resetDomains.oracle c env R resets).1 :=
  Design.oraat_externs mode _ _ (by decide) (by decide) (by decide)
    resetDomainsOraat.callDrivenOn hc env R

open resetDomains resetDomainsOraat in
-- Both resets of `clkA` asserted at a tick of `clkA`.
example (mode : Mode) (env : TickEnv design.iface) (R : design.State oracle) :
    design.run mode oracle (design.tickEvents mode oracle "clkA" env R assertA) R =
      .ok (design.tick mode oracle "clkA" env R assertA).1 :=
  (oraat_resetDomains mode (by decide) env R).run

open resetDomains resetDomainsOraat in
-- Both resets of `clkB` asserted at a tick of `clkB`.
example (mode : Mode) (env : TickEnv design.iface) (R : design.State oracle) :
    design.run mode oracle (design.tickEvents mode oracle "clkB" env R assertB) R =
      .ok (design.tick mode oracle "clkB" env R assertB).1 :=
  (oraat_resetDomains mode (by decide) env R).run

open resetDomains resetDomainsOraat in
-- Only the synchronous reset of `clkB`.
example (mode : Mode) (env : TickEnv design.iface) (R : design.State oracle) :
    design.run mode oracle (design.tickEvents mode oracle "clkB" env R (· == "rstB")) R =
      .ok (design.tick mode oracle "clkB" env R (· == "rstB")).1 :=
  (oraat_resetDomains mode (by decide) env R).run

open resetDomainsOraat in
-- The steps: the level of the synchronous reset, the output, the rules,
-- then the resets, together, which the kernel applies to the accumulator of
-- `clkA` and to `seenA` (for `rstA`), leaving `accB` and `seenB` as they
-- were, as the tick does, and the level of the asynchronous one raised.
#guard steps "clkA" warm assertA ==
  ["level rstA true", "value outA(0) = 2", "fire lookA", "fire bumpA", "reset rstA, arstA",
    "level arstA true"]
open resetDomainsOraat in
#guard sides "clkA" warm assertA ==
  (.ok "{ accA := 0x00#8, accB := 0x04#8, seenA := 0x00#8, seenB := 0x02#8 }",
    "{ accA := 0x00#8, accB := 0x04#8, seenA := 0x00#8, seenB := 0x02#8 }")
open resetDomainsOraat in
#guard steps "clkB" warm assertB ==
  ["level rstB true", "value outB(0) = 2", "fire lookB", "fire bumpB", "reset rstB, arstB",
    "level arstB true"]
open resetDomainsOraat in
#guard sides "clkB" warm assertB ==
  (.ok "{ accA := 0x02#8, accB := 0x00#8, seenA := 0x02#8, seenB := 0x00#8 }",
    "{ accA := 0x02#8, accB := 0x00#8, seenA := 0x02#8, seenB := 0x00#8 }")
open resetDomainsOraat in
-- Each reset alone, at a tick of its clock, and none, from the first four
-- states of a run: the kernel run of the tick's events is the tick.
#guard [("clkA", ["rstA"]), ("clkA", ["arstA"]), ("clkA", []), ("clkB", ["rstB"]),
    ("clkB", ["arstB"]), ("clkB", [])].all fun (c, rs) =>
  (List.range 4).all fun n =>
    let s := (resetDomains.design.cycles .fjfj resetDomains.oracle n
      (resetDomains.design.init resetDomains.oracle) c).1
    (sides c s (rs.contains ·)).1 == .ok (sides c s (rs.contains ·)).2

/-! The byte below a sub-module, `Design.oraat_tree_externs`: `q` owns the
byte and offers `peek` and `bump` (`x.add(1)`), and has a rule `dbl` of its
own (`x.double()`); the top's `look` copies `q.peek()` into `seen` and its
`bump` calls `q.bump()`. In the schedule `[look, bump, q]` all three fire;
in `[q, bump, look]`, `bump` and `look` abort after `q.dbl`
(`externActionOrder`, `externValueAfterAction`, from inside `q`'s
methods). -/

namespace wrapped

/-- `q`'s interface. -/
def qIface : Interface :=
  ⟨["clk"], [⟨"rst", "clk", .sync, .high⟩], [⟨"peek", .unit, .bits 8, "clk"⟩], [⟨"bump", .unit, "clk"⟩]⟩

/-- The byte. -/
def qScope : Scope := [("x", byte.iface)]

/-- `peek() = x.peek()`, `bump() = x.add(1)`, `rule dbl = x.double()`. -/
def qBody : Body qScope where
  iface := qIface
  rules := [⟨"dbl", "clk", .act 0 1 .skip⟩]
  values := (ValueBodies.cons (.call 0 0 .skip) .nil : ValueBodies qScope qIface.values).get
  actions := (ActionBodies.cons (.act 0 0 (.const 1)) .nil :
    ActionBodies qScope qIface.actions).get
  schedule := Body.singleClock "clk" [.ruleAt 0]

/-- `q`. -/
def q : Module qIface := .node' qBody (.cons "x" (.extern "byte" byte.iface []) .nil)

/-- `q`, `seen`. -/
def scope : Scope := [("q", qIface), ("seen", byte.seen.iface)]

/-- `rule look = seen.wr0(q.peek())`, `rule bump = q.bump()`, scheduled
with `q` as `items` says. -/
def design (items : List (SchedItem scope (.onClocks ["clk"] [⟨"rst", "clk", .sync, .high⟩]) 2)) : Design where
  name := "wrapped"
  iface := .onClocks ["clk"] [⟨"rst", "clk", .sync, .high⟩]
  top := .node' (.noMethodsOn ["clk"] [⟨"rst", "clk", .sync, .high⟩]
      [⟨"look", "clk", .wr .p0 1 (.call 0 0 .skip)⟩, ⟨"bump", "clk", .act 0 0 .skip⟩]
      (Body.singleClock "clk" items))
    (.cons "q" q (.cons "seen" (.reg byte.seen) .nil))

/-- `look`, `bump`, then `q`'s schedule. -/
def inOrder : List (SchedItem scope (.onClocks ["clk"] [⟨"rst", "clk", .sync, .high⟩]) 2) := [.ruleAt 0, .ruleAt 1, .instAt 0]

/-- `q`'s schedule, then `bump`, then `look`. -/
def outOfOrder : List (SchedItem scope (.onClocks ["clk"] [⟨"rst", "clk", .sync, .high⟩]) 2) := [.instAt 0, .ruleAt 1, .ruleAt 0]

theorem callDrivenOn (items : List (SchedItem scope (.onClocks ["clk"] [⟨"rst", "clk", .sync, .high⟩]) 2)) :
    byte.O.CallDrivenOn (design items) ∧
      ∀ p e J args, (p, e, J, args) ∈ (design items).externs →
        (byte.O.denot e J args).rules = [] := by
  have he : (design items).externs = [(["q", "x"], "byte", byte.iface, [])] := rfl
  refine ⟨fun p name I args h => ?_, fun p name I args h => ?_⟩
  all_goals
    rw [he, List.mem_singleton] at h
    cases h
    rw [byte.O_byte]
  · exact byte.denot_callDriven
  · rfl

/-- Both sides of the theorem from `s`, printed. -/
def sides (items : List (SchedItem scope (.onClocks ["clk"] [⟨"rst", "clk", .sync, .high⟩]) 2)) (s : (design items).State byte.O) :
    Except Failure String × String :=
  (((design items).run .fjfj byte.O ((design items).tickEvents .fjfj byte.O "clk" (.silent _) s)
      s).map fun s' => toString ((design items).formatState byte.O s'),
    toString ((design items).formatState byte.O
      ((design items).tick .fjfj byte.O "clk" (.silent _) s).1))

/-- The steps of a tick from `s`, printed. -/
def steps (items : List (SchedItem scope (.onClocks ["clk"] [⟨"rst", "clk", .sync, .high⟩]) 2)) (s : (design items).State byte.O) :
    List String :=
  ((design items).tickSteps .fjfj byte.O "clk" (.silent _) s).map describe

end wrapped

theorem oraat_tree_wrapped (env : TickEnv (wrapped.design wrapped.outOfOrder).iface)
    (R : (wrapped.design wrapped.outOfOrder).State byte.O) :
    (wrapped.design wrapped.outOfOrder).Replays .fjfj byte.O
      ((wrapped.design wrapped.outOfOrder).tickSteps .fjfj byte.O "clk" env R) R
      ((wrapped.design wrapped.outOfOrder).tick .fjfj byte.O "clk" env R).1 :=
  Design.oraat_tree_externs byte.O _ (wrapped.callDrivenOn _).1 (wrapped.callDrivenOn _).2
    (by decide)
    (ruleNames_nodup _ [([], "look", "clk"), ([], "bump", "clk"), (["q"], "dbl", "clk")]
      (by decide)
      (by simp only [List.map_cons, List.map_nil, List.nil_append, List.cons_append,
            String.intercalate_singleton, String.intercalate_cons_cons]
          decide))
    (by decide) env R

open wrapped in
#guard steps inOrder ((design inOrder).init byte.O) ==
  ["level rst false", "fire look", "fire bump", "fire q.dbl"]
open wrapped in
#guard sides inOrder ((design inOrder).init byte.O) ==
  (.ok "{ q := { x := 0x08#8 }, seen := 0x03#8 }", "{ q := { x := 0x08#8 }, seen := 0x03#8 }")
open wrapped in
#guard steps outOfOrder ((design outOfOrder).init byte.O) == ["level rst false", "fire q.dbl"]
open wrapped in
#guard ((design outOfOrder).tick .fjfj byte.O "clk" (.silent _)
    ((design outOfOrder).init byte.O)).2.fired.failed ==
  [("bump", .inMethod "q" "bump" (.externActionOrder "x" "add" "double")),
   ("look", .inMethod "q" "peek" (.externValueAfterAction "x" "peek"))]
open wrapped in
#guard sides outOfOrder ((design outOfOrder).init byte.O) ==
  (.ok "{ q := { x := 0x06#8 }, seen := 0x00#8 }", "{ q := { x := 0x06#8 }, seen := 0x00#8 }")

/-! ## Resets read as values: `resetLevels`

A tick of `clk` stands for the levels it sets first (`rst`'s to whether
the tick asserts it, `arst`'s to `false` unless the tick asserts it), then
the output and the rules, which read them, then the resets, then the level
of `arst` raised if the tick asserts it. `resetLevels` has a sub-module, so
the tree theorem applies (`Design.oraat_tree_run`), for every clock and
every assertion of its resets. -/

theorem oraat_resetLevels (O : Oracle) {c : String} (hc : c ∈ resetLevels.design.clocks)
    {resets : String → Bool} (env : TickEnv resetLevels.design.iface) (R : resetLevels.design.State O) :
    resetLevels.design.run .fjfj O (resetLevels.design.tickEvents .fjfj O c env R resets) R =
      .ok (resetLevels.design.tick .fjfj O c env R resets).1 :=
  Design.oraat_tree_run O resetLevels.design (by decide) (by decide)
    (ruleNames_nodup _ [([], "tally", "clk"), ([], "record", "clk"), ([], "hold", "slow")]
      (by decide)
      (by simp only [List.map_cons, List.map_nil, List.nil_append,
            String.intercalate_singleton]
          decide))
    hc env R

/-- `resetLevels` after the events `es` from its initial state. -/
def levelsAfter (es : List (Design.CycleEvent resetLevels.design)) : resetLevels.design.State O₀ :=
  (resetLevels.design.runCycles .fjfj O₀ es (resetLevels.design.init O₀)).1

#guard steps resetLevels.design "clk" (.silent _) (resetLevels.design.init O₀) (· == "rst") ==
  ["level rst true", "level arst false", "value levels(0) = 2", "fire tally", "fire record",
    "reset rst"]
#guard steps resetLevels.design "clk" (.silent _) (resetLevels.design.init O₀) (· == "arst") ==
  ["level rst false", "value levels(0) = 0", "fire tally", "fire record", "reset arst",
    "level arst true"]
#guard steps resetLevels.design "slow" (.silent _) (resetLevels.design.init O₀) == ["fire hold"]
-- Both sides agree from states with levels raised and not, with every
-- assertion of the resets of `clk`, and on `slow`, which reads `arst`
-- across the domains.
#guard [levelsAfter [], levelsAfter [.asyncReset "arst"],
    levelsAfter [.tick "clk" (.silent _) (· == "arst")],
    levelsAfter [.tick "clk" (.silent _) (· == "rst")]].all fun s =>
  [("clk", []), ("clk", ["rst"]), ("clk", ["arst"]), ("clk", ["rst", "arst"]), ("slow", [])].all
    fun (c, rs) =>
      (bothSides resetLevels.design c (.silent _) s (rs.contains ·)).1 ==
        .ok (bothSides resetLevels.design c (.silent _) s (rs.contains ·)).2

/-! ## A schedule changed: the scheduler

`Design.oraat_externs_applyTop` (`Theorems.oraat_opt_externs`), and
`Design.oraat_tree_applyTop` without externs, on every example flattened
and scheduled (`Design.schedule`): over a few silent ticks of every clock
from the initial state, the events of each tick of the scheduled design run
in the kernel of the flattened design as written, which never sees the
schedule, from the state the tick starts in to the state it commits. Not
tick for tick against the unscheduled design: the scheduler changes which
rules fire together (`blocked`, written with its writer first, fires both
rules in a tick once scheduled). -/

/-- Whether `n` silent ticks of each clock of `D` flattened and scheduled
(as written, unless `sched`), from its initial state, are each replayed by
the kernel of `D` flattened, under `O`: the kernel run of the tick's events
ends in the state the tick commits, as printed. -/
def scheduleReplays (O : Oracle) (D : Design) (n : Nat) (sched : Bool := true) : Bool :=
  match D.flatten with
  | ⟨name, _, @Module.node S b cs⟩ =>
    let F : Design := ⟨name, b.iface, .node b cs⟩
    let o : BodyOpt := if sched then Opt.schedule (Module.node b cs).childKinds else BodyOpt.id
    let G : Design := ⟨name, b.iface, .node (b.apply o) cs⟩
    b.iface.clocks.all fun c =>
      ((List.range n).foldl
        (fun (acc : Bool × ((j : Fin S.length) → (cs j).State O)) _ =>
          let s := acc.2
          let t := (G.tick .fjfj O c (.silent _) s fun _ => false).1
          let steps := G.tickSteps .fjfj O c (.silent _) s fun _ => false
          let replayed := match F.run .fjfj O (steps.filterMap F.stepEvent) s with
            | .ok s' => toString (F.formatState O s') == toString (G.formatState O t)
            | .error _ => false
          (acc.1 && replayed, t))
        (true, F.init O)).1
  | _ => true

-- Wherever the design as written is replayed by its kernel, so is the
-- design scheduled. `dma` and `clockDomains` are not, either way: their
-- externs (`tick`, `random`, `ddr`) change state with the clock, not only
-- through their calls, which `oraat_externs` assumes (`Oracle.CallDrivenOn`).
#guard all.all fun e =>
  !scheduleReplays e.oracle e.design 4 false || scheduleReplays e.oracle e.design 4
#guard (all.filter fun e => !scheduleReplays e.oracle e.design 4 false).map (·.name) ==
  ["dma", "clockDomains"]
#guard (all.filter fun e => !scheduleReplays e.oracle e.design 4).map (·.name) ==
  ["dma", "clockDomains"]

-- The scheduler changes `blocked`: both its rules fire in the first tick.
#guard (blocked.design.flatten.schedule.tick .fjfj O₀ "clk" (.silent _)
  (blocked.design.flatten.schedule.init O₀)).2.fired.fired == ["read_r", "write_r"]
#guard (blocked.design.flatten.tick .fjfj O₀ "clk" (.silent _)
  (blocked.design.flatten.init O₀)).2.fired.fired == ["write_r"]

end
