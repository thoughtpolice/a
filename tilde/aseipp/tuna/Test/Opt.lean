-- SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
-- SPDX-License-Identifier: Apache-2.0

module

public import Tuna.Opt.Local
public import Tuna.Flat.Flatten
public import Tuna.Concrete.Pretty
public import Tuna.Check.WellFormed
public import Tuna.Examples
public import Test.Common
public import Tuna.Driver

meta import Tuna.IR.Syntax
meta import Tuna.Opt.Basic
meta import Tuna.Opt.Local
meta import Tuna.Flat.Flatten
meta import Tuna.Concrete.Pretty
meta import Tuna.Check.WellFormed
meta import Tuna.Examples
meta import Test.Common
meta import Tuna.Driver

/-!
# Tests of the optimizations

The pieces of `Tuna.Opt.Basic` on small inputs, the passes of
`Tuna.Opt.Local` on them, and every example flattened and optimized
compared with the flattened example tick by tick: the same registers,
the same printed state and log, the same rules fired, the same results
for the environment up to failures (what `Design.applyTop_tick` says),
and still well formed. The failed rules are not compared, since
`Opt.dropDeadRules` drops the rules that always fail. Then the same of the
program: `tuna run --plain --opt` against `tuna run --plain --flatten`.
-/

open Tuna Tuna.Examples Tuna.Test

/-! ## Rewriting actions -/

/-- The scope of two byte registers. -/
def scope2 : Scope := [("x", (Reg.mk' (.bits 8) 0).iface), ("y", (Reg.mk' (.bits 8) 0).iface)]

/-- `1 + 2`, as an action. -/
def onePlusTwo : Action scope2 [] (.bits 8) := .binop .add (.const 1#8) (.const 2#8)

-- `rewrite` folds inside out: `(1 + 2) + x.rd0` folds its left operand to a
-- constant and keeps the read.
#guard onePlusTwo.size == 3
#guard (Action.rewrite Opt.foldStep onePlusTwo).size == 1
#guard (Action.rewrite Opt.foldStep (.binop .add onePlusTwo (.rd .p0 0) : Action scope2 [] _)).size
  == 4

-- A conditional on a constant is the branch taken; `skip` before an action
-- is that action.
#guard (Action.rewrite Opt.foldStep
    (.ite (.const 1#1) (.wr .p0 0 (.const 5#8)) (.wr .p0 1 (.const 6#8)) :
      Action scope2 [] .unit)).actionCalls.map (·.1.val) == [0]
#guard (Action.rewrite Opt.foldStep
  (.seq .skip (.wr .p0 1 (.const 6#8)) : Action scope2 [] .unit)).size == 2

-- What always fails: `abort` and anything every run evaluates it in; a
-- conditional fails always only if both branches do.
#guard (Action.abort : Action scope2 [] .unit).alwaysFails
#guard (Action.seq (.wr .p0 0 (.const 1#8)) .abort : Action scope2 [] .unit).alwaysFails
#guard !(Action.ite (.const 1#1) .abort .skip : Action scope2 [] .unit).alwaysFails
#guard (Action.ite (.binop .eq (.rd .p0 0) (.const 0#8)) .abort .abort :
  Action scope2 [] .unit).alwaysFails

/-! ## Rules and schedules -/

/-- A rule writing `x`. -/
def writesX (name : String) : Rule scope2 := ⟨name, "clk", .wr .p0 0 (.const 7#8)⟩

/-- A rule writing `y`. -/
def writesY (name : String) : Rule scope2 := ⟨name, "clk", .wr .p0 1 (.const 7#8)⟩

/-- A rule that always aborts. -/
def dead : Rule scope2 := ⟨"dead", "clk", .abort⟩

/-- Three rules, the second dead, scheduled `[a; dead; b; a]`. -/
def parts3 : Body.Parts scope2 .empty where
  rules := [writesX "a", dead, writesY "b"]
  values := fun m => m.elim0
  actions := fun m => m.elim0
  schedule := Body.singleClock "clk" [.ruleAt 0, .ruleAt 1, .ruleAt 2, .ruleAt 0]

/-- The rule items of a schedule, by position. -/
def ruleOrder {S : Scope} {I : Interface} {n : Nat} (items : List (SchedItem S I n)) :
    List Nat :=
  items.filterMap fun | .rule i => some i.val | _ => none

-- `filterRules` keeps the order and remaps the schedule by position; a
-- dropped rule's items go.
#guard (parts3.filterRules fun i => i.val != 1).rules.map (·.name) == ["a", "b"]
#guard ruleOrder ((parts3.filterRules fun i => i.val != 1).schedule "clk") == [0, 1, 0]
#guard ruleOrder ((Opt.dropDeadRules parts3).schedule "clk") == [0, 1, 0]
#guard (Opt.dropDeadRules parts3).rules.map (·.name) == ["a", "b"]

-- A position past the end is dropped, not an error.
#guard ruleOrder (SchedItem.mapRules (S := scope2) (I := .empty) 2 (fun i => [i.val + 1])
  (.ruleAt (n := 3) 1)) == []

/-- Two rules writing `x`, scheduled `[a; c]`. -/
def parts2 : Body.Parts scope2 .empty where
  rules := [writesX "a", writesX "c"]
  values := fun m => m.elim0
  actions := fun m => m.elim0
  schedule := Body.singleClock "clk" [.ruleAt 0, .ruleAt 1]

-- `swapDisjoint` swaps two rules on different registers (a dead rule calls
-- nothing, so it commutes with any), and not two on the same one.
#guard ruleOrder ((Opt.swapDisjoint "clk" 1 (Opt.dropDeadRules parts3)).schedule "clk") == [0, 0, 1]
#guard ruleOrder ((Opt.swapDisjoint "clk" 0 parts3).schedule "clk") == [1, 0, 2, 0]
#guard ruleOrder ((Opt.swapDisjoint "clk" 0 parts2).schedule "clk") == [0, 1]
#guard ruleOrder ((Opt.swapDisjoint "clk" 1 parts2).schedule "clk") == [0, 1]
#guard !(writesX "a").Disjoint (writesX "c")
#guard (writesX "a").Disjoint (writesY "b")

/-! ## Every example, flattened and optimized -/

/-- Runs `n` silent ticks of `clk` on `D` and on `D.optimize` from their
initial states and checks after each tick that the registers, the printed
state and log, the rules fired and the environment's results up to
failures agree. -/
def agreeOpt (O : Oracle) (D : Design) (n : Nat) : Bool :=
  regs O D (D.init O) == regs O D.optimize (D.optimize.init O) && go n (D.init O) (D.optimize.init O)
where
  go : Nat → D.State O → D.optimize.State O → Bool
    | 0, _, _ => true
    | k + 1, s, s' =>
      let env := TickEnv.silent D.iface
      match D.tick .fjfj O "clk" env s, D.optimize.tick .fjfj O "clk" env s' with
      | (t, r), (t', r') =>
        regs O D t == regs O D.optimize t' &&
          toString (D.formatState O t) == toString (D.optimize.formatState O t') &&
          toString (D.formatLog r.log) == toString (D.optimize.formatLog r'.log) &&
          r.fired.fired == r'.fired.fired &&
          r.out.forget.format.map toString == r'.out.forget.format.map toString &&
          go k t t'

#guard all.all fun e => agreeOpt e.oracle e.design.flatten 6
#guard all.all fun e => e.design.flatten.optimize.wf

-- Optimizing twice is optimizing once, on the examples.
#guard all.all fun e =>
  e.design.flatten.optimize.optimize.toString == e.design.flatten.optimize.toString

/-! ## The program: `run --plain --opt` against `run --plain --flatten`

The plain trace (`Cpp.runEvents`) is `initial`, then per tick a line
`tick k clk: fired a b; failed c (why); get = v` and the state after it.
What the optimizations keep (`Design.applyTop_tick`, `Body.SameFired`) is
the state, the rules fired and what the environment got up to the reasons
of failures; the rules that failed lose those that `Opt.dropDeadRules`
drops, which fail in every tick. So the two traces are compared as that:
every line but the ticks' equal; each tick line equal once its failed rules
are left out and its failed outputs' reasons too; and each tick's failed
rules of the optimized design, as `--rtl` lists them without reasons, a
sublist of the flattened design's. On the examples nothing is dropped and
the traces are equal, but that is not what the theorems promise. -/

/-- A part of a tick line, `get failed: why`, without the reason. -/
def forgetWhy (part : String) : String :=
  match part.splitOn " failed: " with
  | [name, _] => name ++ " failed"
  | _ => part

/-- The lines of a plain trace, each tick's without its failed rules and
its outputs' reasons for failing. -/
def upToFailures (trace : String) : List String :=
  (trace.splitOn "\n").map fun l =>
    if l.startsWith "tick " then
      "; ".intercalate ((l.splitOn "; ").filterMap fun part =>
        if part.startsWith "failed " then none else some (forgetWhy part))
    else l

/-- The rules each tick of an RTL trace (`--rtl`, `failed c d`) lists as
failed. -/
def failedRules (trace : String) : List (List String) :=
  ((trace.splitOn "\n").filter (·.startsWith "tick ")).map fun l =>
    ((l.splitOn "; ").find? (·.startsWith "failed ")).elim [] fun part =>
      ((part.splitOn " ").drop 1)

/-- Whether `tuna run --plain --opt name n` traces as `tuna run --plain
--flatten name n` does, as the section says, with the design files
`files`. -/
def optTracesAgree (name : String) (n : Nat) (files : Driver.Files := []) : Bool :=
  let run (opt : String) (rtl : List String) :=
    Driver.exec (["run", "--plain", opt, name, toString n] ++ rtl) files
  let flat := run "--flatten" []
  let opt := run "--opt" []
  let flatRtl := failedRules (run "--flatten" ["--rtl"]).out
  let optRtl := failedRules (run "--opt" ["--rtl"]).out
  flat.code == 0 && opt.code == 0 && upToFailures flat.out == upToFailures opt.out &&
    flatRtl.length == optRtl.length &&
    (optRtl.zip flatRtl).all fun (o, f) => o.isSublist f

#guard all.all fun e => optTracesAgree e.name 6

-- A design whose rule `never` always aborts, and is dropped: the traces
-- differ in its failures only.
#guard optTracesAgree "dead.tuna" 3 [("dead.tuna", .ok <|
  "design dead\nclock clk\nmodule top : {}\n  reg r : bits 8 @clk = 0\n" ++
  "  rule bump @clk = r.wr0(r.rd0 + 1)\n  rule never @clk = r.wr0(2); abort\n" ++
  "  schedule clk = [bump; never]\n")]
