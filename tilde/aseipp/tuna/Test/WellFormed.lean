-- SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
-- SPDX-License-Identifier: Apache-2.0

module

public import Tuna.Check.WellFormed
public import Tuna.Proofs.WellFormed
public import Tuna.Check.Lint
public import Tuna.Examples
-- Lets `#guard` run the checks on the designs while this module elaborates.
meta import Tuna.Check.WellFormed
meta import Tuna.Check.Lint
meta import Tuna.Examples

/-!
# Well-formedness and lints

Every example design is well formed, including `fjfjViolation`, whose
fault only shows when it runs. Then one broken design per check, each
with exactly the problem it is built to have, the static β check on its
own, and the lints of the examples and of a few designs built for them.
-/

-- Exposed so that the code generator sees the designs defined here as other
-- modules would, which it insists on for code whose types mention them.
@[expose] public section

open Tuna Tuna.Examples

/-! ## The examples are well formed -/

#guard increment.design.problems == []
#guard swap.design.problems == []
#guard aborts.design.problems == []
#guard conditionalAbort.design.problems == []
#guard collatz.design.problems == []
#guard collatzEhr.design.problems == []
#guard fwd.design.problems == []
#guard blocked.design.problems == []
#guard parallel.design.problems == []
#guard oraat.design.problems == []
#guard pipeline.design.problems == []
#guard fifoPipe.design.problems == []
#guard fifoPipe2.design.problems == []
-- Two action calls on one instance are a dynamic failure (Fjfj's α), not
-- a static one: the rule is well formed and aborts whenever it runs.
#guard fjfjViolation.design.problems == []
#guard twoClocks.design.problems == []
#guard io.design.problems == []
#guard memSum.design.problems == []
#guard memFwd.design.problems == []
-- Two rules writing one memory in a cycle conflict when they run, which is
-- no static problem either.
#guard memConflict.design.problems == []

#guard swap.design.wf && twoClocks.design.wf

-- The `Decidable` instance computes in the kernel.
example : swap.design.WF := by decide
example : io.design.WF := by decide
example : memFwd.design.WF := by decide

/-! ## Static β: the table of value calls -/

/-- An 8-bit register. -/
def r8 : Reg := .mk' (.bits 8) 0

/-- A register `r` and an external function `f` on bytes. -/
abbrev Sβ : Scope := [("r", r8.iface), ("f", byteFunction)]

/-- `r.wr0(f(r.rd0) + f(3))`: two calls of `f`, which takes an argument,
on one path. -/
def twoApplies : Action Sβ [] .unit :=
  .wr .p0 0 (.binop .add (.call 1 0 (.rd .p0 0)) (.call 1 0 (.const 3)))

/-- `if r.rd0 == 0 then r.wr0(f(1)) else r.wr0(f(2))`: one call of `f` on
each path. -/
def bothBranches : Action Sβ [] .unit :=
  .ite (.binop .eq (.rd .p0 0) (.const 0)) (.wr .p0 0 (.call 1 0 (.const 1)))
    (.wr .p0 0 (.call 1 0 (.const 2)))

/-- `r.wr0(r.rd0 + r.rd0)`: two reads of one register, which take no
argument. -/
def readTwice : Action Sβ [] .unit := .wr .p0 0 (.binop .add (.rd .p0 0) (.rd .p0 0))

/-- `if f(0) == 0 then r.wr0(f(1))`: a call of `f` in the condition and
another in a branch, two on the path that takes the branch. -/
def condAndBranch : Action Sβ [] .unit :=
  .ifThen (.binop .eq (.call 1 0 (.const 0)) (.const 0)) (.wr .p0 0 (.call 1 0 (.const 1)))

/-- The table as (instance, method, count) numbers. -/
def counts {S : Scope} {Γ : Ctx} {τ : Ty} (a : Action S Γ τ) : List (Nat × Nat × Nat) :=
  a.valueCallCounts.map fun ((i, m), n) => (i.val, m, n)

#guard counts twoApplies == [(0, 0, 1), (1, 0, 2)]
#guard counts bothBranches == [(0, 0, 1), (1, 0, 1)]
#guard counts readTwice == [(0, 0, 2)]
#guard counts condAndBranch == [(1, 0, 2)]
#guard twoApplies.valueCallCounts.get (⟨1, by decide⟩, 0) == 2
#guard twoApplies.valueCallCounts.get (⟨1, by decide⟩, 1) == 0

-- Without an `ite` the table counts every value call: its total is the
-- length of `valueCalls`. A choice between branches counts only the
-- larger one.
#guard twoApplies.valueCallCounts.total == twoApplies.valueCalls.length
#guard readTwice.valueCallCounts.total == readTwice.valueCalls.length
#guard increment.increment.body.valueCallCounts.total ==
  increment.increment.body.valueCalls.length
#guard pipeline.feed_pipeline.body.valueCallCounts.total ==
  pipeline.feed_pipeline.body.valueCalls.length
#guard bothBranches.valueCallCounts.total == 2 && bothBranches.valueCalls.length == 3
example : twoApplies.valueCallCounts.total = 3 := by decide
example : bothBranches.valueCallCounts.total ≤ bothBranches.valueCalls.length :=
  Action.valueCallCounts_total_le _

/-- `a` as the one rule of a design over `r` and `f`. -/
def betaDesign (a : Action Sβ [] .unit) : Design where
  name := "beta"
  iface := .onClocks ["clk"]
  top :=
    .node' (S := Sβ)
      (.noMethods [⟨"rule", "clk", a⟩] (Body.singleClock "clk" [.ruleAt 0 Nat.zero_lt_one]))
      (.cons "r" (.reg r8) (.cons "f" (.extern "f" byteFunction []) .nil))

#guard (betaDesign twoApplies).problems == [.repeatedValueCall [] "rule" "f" "apply"]
#guard (betaDesign bothBranches).problems == []
#guard (betaDesign readTwice).problems == []
#guard (betaDesign condAndBranch).problems == [.repeatedValueCall [] "rule" "f" "apply"]

/-! ## Clock discipline -/

/-- An 8-bit register on `clkA`. -/
def regA : Reg := .mk' (.bits 8) 0 (clock := "clkA")

/-- A rule on `clkB` writing a register on `clkA`. -/
def crossWrite : Design where
  name := "crossWrite"
  iface := .onClocks ["clkA", "clkB"]
  top :=
    .node' (S := [("r", regA.iface)])
      (.noMethodsOn ["clkA", "clkB"] [] [⟨"w", "clkB", .wr .p0 0 (.const 1)⟩]
        (Body.singleClock "clkB" [.ruleAt 0]))
      (.cons "r" (.reg regA) .nil)

#guard crossWrite.problems == [.actionOnOtherClock [] "w" "r" "wr0" "clkB" "clkA"]

/-- One output, `peek`. -/
def peekIface : Interface := ⟨["clk"], [], [⟨"peek", .unit, .bits 8, "clk"⟩], []⟩

/-- `peek() = r.wr0(0); r.rd0`: a value method that writes. -/
def valueWrites : Design where
  name := "valueWrites"
  iface := peekIface
  top :=
    .node' (S := [("r", r8.iface)])
      { iface := peekIface
        rules := []
        values := (ValueBodies.cons (.seq (.wr .p0 0 (.const 0)) (.rd .p0 0)) .nil :
          ValueBodies _ peekIface.values).get
        actions := (ActionBodies.nil : ActionBodies _ peekIface.actions).get
        schedule := fun _ => [] }
      (.cons "r" (.reg r8) .nil)

#guard valueWrites.problems == [.valueMethodWrites [] "peek" "r"]

/-! ## Schedules -/

/-- `increment` on the clocks `clocks` with the schedule `sched`. -/
def incrementWith (clocks : List String)
    (sched : String → List (SchedItem increment.scope (.onClocks clocks) 1)) : Design where
  name := "increment"
  iface := .onClocks clocks
  top := .node' (.noMethodsOn clocks [] [increment.increment] sched)
    (.cons "r" (.reg increment.r) .nil)

-- The rule is in no schedule.
#guard (incrementWith ["clk"] fun _ => []).problems == [.ruleNotScheduled [] "increment" "clk"]
-- In its own clock's schedule and in another.
#guard (incrementWith ["clk", "clk2"]
    (Body.perClock [("clk", [.ruleAt 0]), ("clk2", [.ruleAt 0])])).problems ==
  [.ruleOnOtherSchedule [] "increment" "clk2"]
-- In the wrong clock's schedule only: missing from its own, and present in
-- another.
#guard (incrementWith ["clk", "clk2"] (Body.perClock [("clk2", [.ruleAt 0])])).problems ==
  [.ruleNotScheduled [] "increment" "clk", .ruleOnOtherSchedule [] "increment" "clk2"]
-- Twice in its own.
#guard (incrementWith ["clk"] (Body.singleClock "clk" [.ruleAt 0, .ruleAt 0])).problems ==
  [.ruleScheduledTwice [] "increment" "clk"]
-- A schedule of a clock the design does not declare is never looked at.
#guard (incrementWith ["clk"]
    (Body.perClock [("clk", [.ruleAt 0]), ("other", [.ruleAt 0])])).problems == []

example : ¬ (incrementWith ["clk"] fun _ => []).WF := by decide

/-- A node whose only child, `c`, is the module `child`, with the
schedule `sched`. -/
def nested (child : Module (.onClocks ["clk"]))
    (sched : String → List (SchedItem [("c", .onClocks ["clk"])] (.onClocks ["clk"]) 0)) :
    Design where
  name := "nested"
  iface := .onClocks ["clk"]
  top := .node' (.noMethods [] sched) (.cons "c" child .nil)

-- `increment` has a rule on `clk`, so its parent must run its schedule.
#guard (nested increment.module fun _ => []).problems == [.instNotScheduled [] "c" "clk"]
#guard (nested increment.module (Body.singleClock "clk" [.instAt 0])).problems == []
#guard (nested increment.module (Body.singleClock "clk" [.instAt 0, .instAt 0])).problems ==
  [.instScheduledTwice [] "c" "clk"]
-- A child's problems carry its path.
#guard (nested (incrementWith ["clk"] fun _ => []).top
    (Body.singleClock "clk" [.instAt 0])).problems == [.ruleNotScheduled ["c"] "increment" "clk"]
-- A child without rules may be left out.
#guard (nested (.node' (.noMethods [] fun _ => []) (.cons "r" (.reg r8) .nil))
    fun _ => []).problems == []

/-- `io`'s interface on the clocks `clocks`. -/
def ioOn (clocks : List String) : Interface := { io.iface with clocks }

/-- `io` on the clocks `clocks` with the schedule `sched`. -/
def ioWith (clocks : List String) (sched : String → List (SchedItem io.scope (ioOn clocks) 1)) :
    Design where
  name := "io"
  iface := ioOn clocks
  top :=
    .node' (S := io.scope)
      { iface := ioOn clocks
        rules := [io.bump]
        values := (ValueBodies.cons io.get .nil : ValueBodies io.scope io.iface.values).get
        actions := (ActionBodies.cons io.put .nil : ActionBodies io.scope io.iface.actions).get
        schedule := sched }
      (.cons "v" (.reg io.v) .nil)

#guard (ioWith ["clk"] (Body.singleClock "clk" [.actionAt 0, .valueAt 0, .ruleAt 0])).problems ==
  []
#guard (ioWith ["clk"]
    (Body.singleClock "clk" [.actionAt 0, .valueAt 0, .valueAt 0, .ruleAt 0])).problems ==
  [.methodScheduledTwice [] "get" "clk"]
#guard (ioWith ["clk", "clk2"]
    (Body.perClock [("clk", [.actionAt 0, .ruleAt 0]), ("clk2", [.valueAt 0])])).problems ==
  [.methodOnOtherSchedule [] "get" "clk2"]

/-! ## Ports

The ports of a module's interface share one namespace, and each reset port
is on a clock port of the same interface; a register names a reset port
of its module on its clock. -/

/-- An 8-bit register on `clk` with the reset `rstB`. -/
def rstReg : Reg := .mk' (.bits 8) 0 (reset := some "rstB")

/-- A rule incrementing `rstReg`, on the ports given. -/
def withReset (clocks : List String) (resets : List ResetPort) : Design where
  name := "withReset"
  iface := .onClocks clocks resets
  top :=
    .node' (S := [("r", rstReg.iface)])
      (.noMethodsOn clocks resets [⟨"bump", "clk", .wr .p0 0 (inc (.rd .p0 0))⟩]
        (Body.singleClock "clk" [.ruleAt 0]))
      (.cons "r" (.reg rstReg) .nil)

#guard (withReset ["clk"] [⟨"rstB", "clk", .async, .high⟩]).problems == []
#guard (withReset ["clk", "clkB"] [⟨"rstB", "clkB", .sync, .high⟩]).problems ==
  [.resetOnOtherClock [] "r" "rstB"]
#guard (withReset ["clk"] []).problems == [.undeclaredReset [] "r" "rstB"]
-- A port named more than once, a reset on two clocks or of two kinds, a
-- clock twice, a clock and a reset alike, is a problem once whatever the
-- count: a name means one port.
#guard (withReset ["clk", "clkB"] [⟨"rstB", "clk", .sync, .high⟩, ⟨"rstB", "clkB", .async, .high⟩]).problems ==
  [.portDeclaredTwice [] "rstB"]
#guard (withReset ["clk"]
    [⟨"rstB", "clk", .sync, .high⟩, ⟨"rstB", "clk", .async, .high⟩, ⟨"rstB", "clk", .sync, .high⟩]).problems ==
  [.portDeclaredTwice [] "rstB"]
#guard (withReset ["clk", "clk"] [⟨"rstB", "clk", .sync, .high⟩, ⟨"rstC", "clk", .sync, .high⟩]).problems ==
  [.portDeclaredTwice [] "clk"]
#guard (withReset ["clk", "rstB"] [⟨"rstB", "clk", .sync, .high⟩]).problems ==
  [.portDeclaredTwice [] "rstB"]
-- A reset on a clock the interface does not have.
#guard (withReset ["clk"] [⟨"rstB", "clk", .sync, .high⟩, ⟨"rstC", "slow", .sync, .high⟩]).problems ==
  [.resetOnUndeclaredClock [] "rstC" "slow"]
#guard !(withReset ["clk", "clkB"] [⟨"rstB", "clk", .sync, .high⟩, ⟨"rstB", "clkB", .sync, .high⟩]).WF
#guard toString (Problem.portDeclaredTwice [] "rstB").format ==
  "(top): the port rstB is declared more than once"
#guard toString (Problem.resetOnUndeclaredClock ["q"] "rstC" "slow").format ==
  "q: the reset port rstC is on slow, which is not a clock of this module"
#guard toString (Problem.undeclaredReset [] "r" "rstB").format ==
  "(top): r names rstB, which is not a reset of this module"
#guard toString (Problem.resetOnOtherClock [] "r" "rstB").format ==
  "(top): r has the reset rstB, which is on another clock"

/-- An 8-bit register on the clock `fast`, which the design below does not
declare. -/
def fastReg : Reg := .mk' (.bits 8) 0 (clock := "fast")

/-- A rule incrementing `r`, beside a register `x` on an undeclared clock
that nothing uses. -/
def undeclared : Design where
  name := "undeclared"
  iface := .onClocks ["clk"]
  top :=
    .node' (S := [("r", r8.iface), ("x", fastReg.iface)])
      (.noMethods [⟨"bump", "clk", .wr .p0 0 (inc (.rd .p0 0))⟩]
        (Body.singleClock "clk" [.ruleAt 0]))
      (.cons "r" (.reg r8) (.cons "x" (.reg fastReg) .nil))

#guard undeclared.problems == [.undeclaredClock [] "x" "fast"]
#guard toString (Problem.undeclaredClock [] "x" "fast").format ==
  "(top): x names fast, which is not a clock of this module"

-- A design without clocks: the rule's and the register's clocks are
-- undeclared, and no schedule is looked at.
#guard (incrementWith [] (Body.singleClock "clk" [.ruleAt 0])).problems ==
  [.undeclaredClock [] "r" "clk", .undeclaredClock [] "increment" "clk"]

/-! ## Reset levels

A level names a reset port of its module, on that port's clock, which is
a clock port. Several levels of one reset in one module are not a problem:
the semantics sets them all alike. -/

/-- A rule that copies the level `lv` of the reset `rs` on `clock` into a
register, on the ports given. -/
def withLevel (clocks : List String) (resets : List ResetPort) (rs clock : String) : Design where
  name := "withLevel"
  iface := .onClocks clocks resets
  top :=
    .node' (S := [("r", (Reg.mk' .bool 0).iface), ("lv", Interface.resetLevel clock)])
      (.noMethodsOn clocks resets
        [⟨"copy", "clk", .wr .p0 0 (.call 1 0 .skip (by simp) (by simp [Interface.resetLevel]))
          (by simp) (by simp [Reg.iface])⟩]
        (Body.singleClock "clk" [.ruleAt 0 (by simp)]))
      (.cons "r" (.reg (.mk' .bool 0)) (.cons "lv" (.rst rs clock) .nil))

#guard (withLevel ["clk"] [⟨"rst", "clk", .sync, .high⟩] "rst" "clk").problems == []
#guard (withLevel ["clk"] [] "rst" "clk").problems == [.undeclaredReset [] "lv" "rst"]
#guard (withLevel ["clk", "slow"] [⟨"rst", "slow", .async, .high⟩] "rst" "clk").problems ==
  [.resetOnOtherClock [] "lv" "rst"]
#guard (withLevel ["clk"] [⟨"rst", "slow", .async, .high⟩] "rst" "slow").problems ==
  [.resetOnUndeclaredClock [] "rst" "slow", .undeclaredClock [] "lv" "slow"]
#guard resetLevels.design.problems == []
-- A read of a level from another clock is a clock crossing, a lint.
#guard (withLevel ["clk", "slow"] [⟨"rst", "slow", .async, .high⟩] "rst" "slow").lints ==
  [.clockCrossing [] "copy" "lv" "asserted" "slow" "clk", .registerNeverRead [] "r"]
#guard resetLevels.design.lints.filter (fun | .clockCrossing .. => true | _ => false) ==
  [.clockCrossing [] "hold" "arst" "asserted" "clk" "slow"]

/-! ## Externs and sub-modules

An extern names its parent's ports: its clock ports are the parent's, its
reset ports the parent's, of the same clock and kind, and its methods are
on its own clock ports. A sub-module's ports are connected to its
parent's of their names: a clock to a clock, a reset to a reset of the
same clock and kind. -/

/-- One output, `peek`, on `c`, with the ports given. -/
def peekOn (clocks : List String) (resets : List ResetPort) (c : String) : Interface :=
  ⟨clocks, resets, [⟨"peek", .unit, .bits 8, c⟩], []⟩

/-- An extern `e` with the interface `I` in a design with the ports given. -/
def withExtern (clocks : List String) (resets : List ResetPort) (I : Interface) : Design where
  name := "withExtern"
  iface := .onClocks clocks resets
  top := .node' (S := [("e", I)]) (.noMethodsOn clocks resets [] fun _ => [])
    (.cons "e" (.extern "e" I []) .nil)

#guard (withExtern ["clk"] [⟨"rst", "clk", .sync, .high⟩]
  (peekOn ["clk"] [⟨"rst", "clk", .sync, .high⟩] "clk")).problems == []
-- Its clock is not the design's.
#guard (withExtern ["clk"] [] (peekOn ["fast"] [] "fast")).problems ==
  [.undeclaredClock [] "e" "fast"]
-- Its method is on a clock it does not have.
#guard (withExtern ["clk", "fast"] [] (peekOn ["clk"] [] "fast")).problems ==
  [.undeclaredClock ["e"] "peek" "fast"]
-- Its reset is not the design's.
#guard (withExtern ["clk"] [] (peekOn ["clk"] [⟨"rst", "clk", .sync, .high⟩] "clk")).problems ==
  [.undeclaredReset [] "e" "rst"]
-- Its reset is the design's, of another kind.
#guard (withExtern ["clk"] [⟨"rst", "clk", .sync, .high⟩]
    (peekOn ["clk"] [⟨"rst", "clk", .async, .high⟩] "clk")).problems ==
  [.resetPortMismatch [] "e" "rst"]
-- Its reset is on a clock it does not have.
#guard (withExtern ["clk", "slow"] [⟨"rst", "slow", .sync, .high⟩]
    (peekOn ["clk"] [⟨"rst", "slow", .sync, .high⟩] "clk")).problems ==
  [.resetOnUndeclaredClock ["e"] "rst" "slow"]
#guard toString (Problem.resetPortMismatch [] "e" "rst").format ==
  "(top): extern e has the reset port rst on another clock or of another kind than this module's"

/-- A sub-module `c` without rules on the ports `cs` and `rs`, in a design
with the ports given, its ports connected by `σ` (by name unless told
otherwise). -/
def withChild (clocks : List String) (resets : List ResetPort) (cs : List String)
    (rs : List ResetPort) (σ : Binding := .id) : Design where
  name := "withChild"
  iface := .onClocks clocks resets
  top := .node' (S := [("c", .onClocks cs rs)])
    { (Body.noMethodsOn clocks resets [] fun _ => []) with binds := fun _ => σ }
    (.cons "c" (.node' (S := []) (.noMethodsOn cs rs [] fun _ => []) .nil) .nil)

#guard (withChild ["clk"] [⟨"rst", "clk", .sync, .high⟩] ["clk"] [⟨"rst", "clk", .sync, .high⟩]).problems == []
-- A clock the design does not have.
#guard (withChild ["clk"] [] ["fast"] []).problems == [.unboundPort [] "c" "fast" "fast"]
-- A reset the design does not have, and one that is the design's clock.
#guard (withChild ["clk"] [] ["clk"] [⟨"rst", "clk", .sync, .high⟩]).problems ==
  [.unboundPort [] "c" "rst" "rst"]
#guard (withChild ["clk"] [⟨"rst", "clk", .sync, .high⟩] ["clk", "rst"] []).problems ==
  [.unboundPort [] "c" "rst" "rst"]
-- A reset the design has of another kind.
#guard (withChild ["clk"] [⟨"rst", "clk", .sync, .high⟩] ["clk"] [⟨"rst", "clk", .async, .high⟩]).problems ==
  [.boundResetMismatch [] "c" "rst" "rst"]
-- Its ports named otherwise, bound to the design's: `c` to `clk`, `r` to `rst`.
#guard (withChild ["clk"] [⟨"rst", "clk", .sync, .high⟩] ["c"] [⟨"r", "c", .sync, .high⟩]
  (.ofLists [("c", "clk")] [("r", "rst")])).problems == []
-- Without the binding, its ports are none of the design's.
#guard (withChild ["clk"] [⟨"rst", "clk", .sync, .high⟩] ["c"] [⟨"r", "c", .sync, .high⟩]).problems ==
  [.unboundPort [] "c" "c" "c", .unboundPort [] "c" "r" "r"]
-- A clock bound to what is not a clock of the design, a reset to a clock.
#guard (withChild ["clk"] [⟨"rst", "clk", .sync, .high⟩] ["c"] [⟨"r", "c", .sync, .high⟩]
  (.ofLists [("c", "fast")] [("r", "clk")])).problems ==
  [.unboundPort [] "c" "c" "fast", .unboundPort [] "c" "r" "clk"]
-- A reset bound to one of another kind, and to one on another clock than
-- its clock is bound to.
#guard (withChild ["clk"] [⟨"rst", "clk", .async, .high⟩] ["c"] [⟨"r", "c", .sync, .high⟩]
  (.ofLists [("c", "clk")] [("r", "rst")])).problems == [.boundResetMismatch [] "c" "r" "rst"]
#guard (withChild ["clk", "slow"] [⟨"rst", "slow", .sync, .high⟩] ["c"] [⟨"r", "c", .sync, .high⟩]
  (.ofLists [("c", "clk")] [("r", "rst")])).problems == [.boundResetMismatch [] "c" "r" "rst"]
-- Two clock ports bound to one clock, and two resets to one reset.
#guard (withChild ["clk"] [⟨"rst", "clk", .sync, .high⟩] ["p", "q"]
    [⟨"r", "p", .sync, .high⟩, ⟨"s", "q", .sync, .high⟩]
  (.ofLists [("p", "clk"), ("q", "clk")] [("r", "rst"), ("s", "rst")])).problems == []
#guard toString (Problem.unboundPort [] "c" "fast" "fast").format ==
  "(top): instance c connects its port fast to fast, which is not a port of this module of its sort"
-- And of another polarity: a sub-module's port is the wire of the reset it
-- is bound to.
#guard (withChild ["clk"] [⟨"rst", "clk", .sync, .low⟩] ["c"] [⟨"r", "c", .sync, .high⟩]
  (.ofLists [("c", "clk")] [("r", "rst")])).problems == [.boundResetMismatch [] "c" "r" "rst"]
#guard (withChild ["clk"] [⟨"rst", "clk", .sync, .low⟩] ["c"] [⟨"r", "c", .sync, .low⟩]
  (.ofLists [("c", "clk")] [("r", "rst")])).problems == []
#guard toString (Problem.boundResetMismatch [] "c" "rst" "rst").format ==
  "(top): instance c connects its reset rst to rst, which is on another clock, of another kind " ++
    "or of another polarity"

/-! ## Memories -/

/-- A memory of four bytes on the clock `fast`, which the designs below do
not declare. -/
def fastMem : Mem := .mk' 2 8 0 (clock := "fast")

/-- A rule on `clk` writing entry 0 of the memory `m`. The bounds are
proved by hand, since `decide` cannot see through a variable `m`. -/
def memWith (clocks : List String) (m : Mem) : Design where
  name := "memWith"
  iface := .onClocks clocks
  top :=
    .node' (S := [("m", m.iface)])
      (.noMethodsOn clocks []
        [⟨"fill", "clk", .act 0 0 (.const 0) Nat.zero_lt_one (by simp [Mem.iface])⟩]
        (Body.singleClock "clk" [.ruleAt 0 Nat.zero_lt_one]))
      (.cons "m" (.mem m) .nil)

#guard (memWith ["clk"] (.mk' 2 8 0)).problems == []
-- The memory's clock is undeclared, and the rule's write crosses clocks.
#guard (memWith ["clk"] fastMem).problems ==
  [.undeclaredClock [] "m" "fast", .actionOnOtherClock [] "fill" "m" "wr0" "clk" "fast"]
#guard (memWith ["clk", "fast"] fastMem).problems ==
  [.actionOnOtherClock [] "fill" "m" "wr0" "clk" "fast"]
-- A design that is a leaf has its problems under the design's name: its
-- ports are the leaf's, a register's clock and no reset.
#guard ({ name := "bare", iface := _, top := .mem fastMem } : Design).problems == []
#guard ({ name := "bare", iface := _, top := .reg rstReg } : Design).problems ==
  [.undeclaredReset [] "bare" "rstB"]

/-- `rule reader = y.wr0(rf.rd1(0)); z.wr0(rf.rd1(1))`: two port-1 reads of
one memory in one rule, at different addresses. -/
def twoReads : Design where
  name := "twoReads"
  iface := .onClocks ["clk"]
  top :=
    .node' (S := memFwd.scope)
      (.noMethods
        [⟨"reader", "clk",
          .seq (.wr .p0 2 (.memRd .p1 0 (.const 0))) (.wr .p0 3 (.memRd .p1 0 (.const 1)))⟩]
        (Body.singleClock "clk" [.ruleAt 0]))
      (.cons "rf" (.mem memFwd.rf) (.cons "x" (.reg memFwd.x)
        (.cons "y" (.reg memFwd.y) (.cons "z" (.reg memFwd.z) .nil))))

-- A read takes an address, so a rule reads one address per port: the
-- static β check rejects the second read, which is why `memFwd` reads
-- through two rules.
#guard twoReads.problems == [.repeatedValueCall [] "reader" "rf" "rd1"]

/-! ## Printing -/

#guard toString (Problem.ruleNotScheduled [] "increment" "clk").format ==
  "(top): rule increment is not in the schedule of its clock clk"
#guard toString (Problem.actionOnOtherClock ["q", "inner"] "w" "r" "wr0" "clkB" "clkA").format ==
  "q.inner: w, on clkB, calls action method r.wr0, on clkA"
#guard toString (Problem.repeatedValueCall [] "rule" "f" "apply").format ==
  "(top): rule may call f.apply more than once on one path"

/-! ## Lints -/

-- `sync1` reads `a` across clocks, and nothing reads the synchronizer's
-- last stage.
#guard twoClocks.design.lints ==
  [.clockCrossing [] "sync1" "a" "rd0" "clkA" "clkB", .registerNeverRead [] "s2"]
#guard (twoClocks.design.lints.filter fun | .clockCrossing .. => true | _ => false).length == 1

-- Every register of `pipeline` and `fifoPipe` is written. Each has one
-- register that nothing reads: its result, which the paper's simulator
-- observes and Tuna's environment cannot, since neither design has methods.
#guard pipeline.design.lints == [.registerNeverRead [] "out"]
#guard fifoPipe.design.lints == [.registerNeverRead [] "sink"]
#guard fifoPipe2.design.lints == [.registerNeverRead [] "sink"]
#guard io.design.lints == []
#guard swap.design.lints == []
-- `memSum`'s memory is a ROM, which nothing writes.
#guard memSum.design.lints == [.memoryNeverWritten [] "rf"]
-- Nothing writes `x` and nothing reads `y` and `z`, `memFwd`'s input and
-- results; nothing reads the memories of `memConflict` and `memWith`, and
-- nothing writes that of `twoReads`.
#guard memFwd.design.lints ==
  [.registerNeverWritten [] "x", .registerNeverRead [] "y", .registerNeverRead [] "z"]
#guard memConflict.design.lints == [.memoryNeverRead [] "rf"]
#guard (memWith ["clk"] (.mk' 2 8 0)).lints == [.memoryNeverRead [] "m"]
#guard twoReads.lints ==
  [.memoryNeverWritten [] "rf", .registerNeverWritten [] "x", .registerNeverRead [] "x",
   .registerNeverRead [] "y", .registerNeverRead [] "z"]
#guard toString (Lint.memoryNeverWritten [] "rf").format == "(top): memory rf is never written"

/-- `bump` increments `r`, `copy` copies it to `u`, which nothing reads,
and `idle` only looks at `r`. -/
def idle : Design where
  name := "idle"
  iface := .onClocks ["clk"]
  top :=
    .node' (S := [("r", r8.iface), ("u", r8.iface)])
      (.noMethods
        [⟨"bump", "clk", .wr .p0 0 (inc (.rd .p0 0))⟩,
         ⟨"copy", "clk", .wr .p0 1 (.rd .p0 0)⟩,
         ⟨"idle", "clk", .ifThen (.binop .eq (.rd .p0 0) (.const 0)) .skip⟩]
        (Body.singleClock "clk" [.ruleAt 0, .ruleAt 1, .ruleAt 2]))
      (.cons "r" (.reg r8) (.cons "u" (.reg r8) .nil))

#guard idle.problems == []
#guard idle.lints == [.ruleWithoutEffect [] "idle", .registerNeverRead [] "u"]

-- The register on the undeclared clock is used by nothing.
#guard undeclared.lints == [.registerNeverWritten [] "x", .registerNeverRead [] "x"]

/-- `bump` increments `r`, beside an extern `e` that offers nothing. -/
def mute : Design where
  name := "mute"
  iface := .onClocks ["clk"]
  top :=
    .node' (S := [("r", r8.iface), ("e", .empty)])
      (.noMethods [⟨"bump", "clk", .wr .p0 0 (inc (.rd .p0 0))⟩]
        (Body.singleClock "clk" [.ruleAt 0]))
      (.cons "r" (.reg r8) (.cons "e" (.extern "e" .empty []) .nil))

#guard mute.problems == []
#guard mute.lints == [.externWithoutMethods [] "e"]

/-- `fifo1` with `value first` and `action enq` items in its schedule. -/
def fifoItems : Module fifo1.iface :=
  .node' (S := fifo1.scope)
    { fifo1.body with
      schedule := Body.singleClock "clk" [.valueAt 0, .actionAt 1] }
    (.cons "valid" (.reg fifo1.valid) (.cons "data" (.reg fifo1.data) .nil))

/-- `fifoPipe` with `fifoItems` for its FIFO. -/
def fifoPipeItems : Design where
  name := "fifoPipeItems"
  iface := .onClocks ["clk"]
  top :=
    .node' fifoPipe.body
      (.cons "q" fifoItems (.cons "counter" (.reg fifoPipe.counter)
        (.cons "sink" (.reg fifoPipe.sink) .nil)))

/-- `fifoItems` as a design of its own, whose I/O is the FIFO's. -/
def fifoTop : Design where
  name := "fifoTop"
  iface := fifo1.iface
  top := fifoItems

-- Below the top the items are ignored; at the top they are the design's
-- I/O. Both designs are well formed.
#guard fifoPipeItems.problems == [] && fifoTop.problems == []
#guard fifoPipeItems.lints ==
  [.registerNeverRead [] "sink", .methodItemsIgnored ["q"] "clk"]
#guard fifoTop.lints == []
-- Without items, nothing is ignored.
#guard !(fifoPipe.design.lints.any fun | .methodItemsIgnored .. => true | _ => false)

#guard toString (Lint.clockCrossing [] "sync1" "a" "rd0" "clkA" "clkB").format ==
  "(top): sync1, on clkB, reads a.rd0, on clkA"
#guard toString (Lint.methodItemsIgnored ["q"] "clk").format ==
  "q: the schedule of clk has method items, which only the top runs"
