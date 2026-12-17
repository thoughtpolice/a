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
  clocks := ["clk"]
  resets := []
  iface := .empty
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
  clocks := ["clkA", "clkB"]
  resets := []
  iface := .empty
  top :=
    .node' (S := [("r", regA.iface)])
      (.noMethods [⟨"w", "clkB", .wr .p0 0 (.const 1)⟩] (Body.singleClock "clkB" [.ruleAt 0]))
      (.cons "r" (.reg regA) .nil)

#guard crossWrite.problems == [.actionOnOtherClock [] "w" "r" "wr0" "clkB" "clkA"]

/-- One output, `peek`. -/
def peekIface : Interface := ⟨[⟨"peek", .unit, .bits 8, "clk"⟩], []⟩

/-- `peek() = r.wr0(0); r.rd0`: a value method that writes. -/
def valueWrites : Design where
  name := "valueWrites"
  clocks := ["clk"]
  resets := []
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
    (sched : String → List (SchedItem increment.scope .empty 1)) : Design where
  name := "increment"
  clocks := clocks
  resets := []
  iface := .empty
  top := .node' (.noMethods [increment.increment] sched) (.cons "r" (.reg increment.r) .nil)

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
def nested (child : Module .empty) (sched : String → List (SchedItem [("c", .empty)] .empty 0)) :
    Design where
  name := "nested"
  clocks := ["clk"]
  resets := []
  iface := .empty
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

/-- `io` on the clocks `clocks` with the schedule `sched`. -/
def ioWith (clocks : List String) (sched : String → List (SchedItem io.scope io.iface 1)) :
    Design where
  name := "io"
  clocks := clocks
  resets := []
  iface := io.iface
  top :=
    .node' (S := io.scope)
      { iface := io.iface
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

/-! ## Declarations -/

/-- An 8-bit register on `clk` with the reset `rstB`. -/
def rstReg : Reg := .mk' (.bits 8) 0 (reset := some "rstB")

/-- A rule incrementing `rstReg`, with the clocks and resets given. -/
def withReset (clocks : List String) (resets : List ResetDecl) : Design where
  name := "withReset"
  clocks := clocks
  resets := resets
  iface := .empty
  top :=
    .node' (S := [("r", rstReg.iface)])
      (.noMethods [⟨"bump", "clk", .wr .p0 0 (inc (.rd .p0 0))⟩]
        (Body.singleClock "clk" [.ruleAt 0]))
      (.cons "r" (.reg rstReg) .nil)

#guard (withReset ["clk"] [⟨"rstB", "clk", .async⟩]).problems == []
#guard (withReset ["clk", "clkB"] [⟨"rstB", "clkB", .sync⟩]).problems ==
  [.resetOnOtherClock [] "r" "rstB"]
#guard (withReset ["clk"] []).problems == [.undeclaredReset [] "r" "rstB"]
-- A reset name declared more than once, on two clocks or as two kinds, is
-- a problem of the design's declarations, once whatever the count; so is a
-- clock declared twice.
#guard (withReset ["clk", "clkB"] [⟨"rstB", "clk", .sync⟩, ⟨"rstB", "clkB", .async⟩]).problems ==
  [.resetDeclaredTwice "rstB"]
#guard (withReset ["clk"]
    [⟨"rstB", "clk", .sync⟩, ⟨"rstB", "clk", .async⟩, ⟨"rstB", "clk", .sync⟩]).problems ==
  [.resetDeclaredTwice "rstB"]
#guard (withReset ["clk", "clk"] [⟨"rstB", "clk", .sync⟩, ⟨"rstC", "clk", .sync⟩]).problems ==
  [.clockDeclaredTwice "clk"]
#guard !(withReset ["clk", "clkB"] [⟨"rstB", "clk", .sync⟩, ⟨"rstB", "clkB", .sync⟩]).WF
#guard toString (Problem.resetDeclaredTwice "rstB").format ==
  "the design declares reset rstB more than once"
#guard toString (Problem.clockDeclaredTwice "clk").format ==
  "the design declares clock clk more than once"

/-- An 8-bit register on the clock `fast`, which the design below does not
declare. -/
def fastReg : Reg := .mk' (.bits 8) 0 (clock := "fast")

/-- A rule incrementing `r`, beside a register `x` on an undeclared clock
that nothing uses. -/
def undeclared : Design where
  name := "undeclared"
  clocks := ["clk"]
  resets := []
  iface := .empty
  top :=
    .node' (S := [("r", r8.iface), ("x", fastReg.iface)])
      (.noMethods [⟨"bump", "clk", .wr .p0 0 (inc (.rd .p0 0))⟩]
        (Body.singleClock "clk" [.ruleAt 0]))
      (.cons "r" (.reg r8) (.cons "x" (.reg fastReg) .nil))

#guard undeclared.problems == [.undeclaredClock [] "x" "fast"]

-- A design without clocks: the rule's and the register's clocks are
-- undeclared, and no schedule is looked at.
#guard (incrementWith [] (Body.singleClock "clk" [.ruleAt 0])).problems ==
  [.undeclaredClock [] "r" "clk", .undeclaredClock [] "increment" "clk"]

/-! ## Memories -/

/-- A memory of four bytes on the clock `fast`, which the designs below do
not declare. -/
def fastMem : Mem := .mk' 2 8 0 (clock := "fast")

/-- A rule on `clk` writing entry 0 of the memory `m`. The bounds are
proved by hand, since `decide` cannot see through a variable `m`. -/
def memWith (clocks : List String) (m : Mem) : Design where
  name := "memWith"
  clocks := clocks
  resets := []
  iface := .empty
  top :=
    .node' (S := [("m", m.iface)])
      (.noMethods [⟨"fill", "clk", .act 0 0 (.const 0) Nat.zero_lt_one (by simp [Mem.iface])⟩]
        (Body.singleClock "clk" [.ruleAt 0 Nat.zero_lt_one]))
      (.cons "m" (.mem m) .nil)

#guard (memWith ["clk"] (.mk' 2 8 0)).problems == []
-- The memory's clock is undeclared, and the rule's write crosses clocks.
#guard (memWith ["clk"] fastMem).problems ==
  [.undeclaredClock [] "m" "fast", .actionOnOtherClock [] "fill" "m" "wr0" "clk" "fast"]
#guard (memWith ["clk", "fast"] fastMem).problems ==
  [.actionOnOtherClock [] "fill" "m" "wr0" "clk" "fast"]
-- A design that is a memory has its problems under the design's name.
#guard ({ name := "bare", clocks := ["clk"], resets := [], iface := _, top := .mem fastMem } :
    Design).problems == [.undeclaredClock [] "bare" "fast"]

/-- `rule reader = y.wr0(rf.rd1(0)); z.wr0(rf.rd1(1))`: two port-1 reads of
one memory in one rule, at different addresses. -/
def twoReads : Design where
  name := "twoReads"
  clocks := ["clk"]
  resets := []
  iface := .empty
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
  clocks := ["clk"]
  resets := []
  iface := .empty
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
  clocks := ["clk"]
  resets := []
  iface := .empty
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
  clocks := ["clk"]
  resets := []
  iface := .empty
  top :=
    .node' fifoPipe.body
      (.cons "q" fifoItems (.cons "counter" (.reg fifoPipe.counter)
        (.cons "sink" (.reg fifoPipe.sink) .nil)))

/-- `fifoItems` as a design of its own, whose I/O is the FIFO's. -/
def fifoTop : Design where
  name := "fifoTop"
  clocks := ["clk"]
  resets := []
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
