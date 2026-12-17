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

The pieces of `Tuna.Opt.Basic` on small inputs (the equality of actions,
the footprints and the static conflict analysis), the passes of
`Tuna.Opt.Local` on them, and every example flattened and optimized, or
reordered, compared with the flattened example tick by tick: the same
registers, the same printed state and log, the same rules fired (in some
order, after a reordering), the same results for the environment up to
failures (what `Design.applyTop_tick` says), and still well formed. The
failed rules are not compared, since `Opt.dropDeadRules` drops the rules
that always fail. Then the same of the program: `tuna run --plain --opt`
against `tuna run --plain --flatten`.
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

/-! ## Equality of actions -/

-- Terms compare equal to themselves and not to others, across types.
#guard onePlusTwo == onePlusTwo
#guard !(onePlusTwo == .binop .add (.const 2#8) (.const 1#8))
#guard (Action.rd .p0 0 : Action scope2 [] _).beqHet (Action.rd .p0 0 : Action scope2 [] _)
#guard !(Action.rd .p0 0 : Action scope2 [] _).beqHet (Action.rd .p0 1 : Action scope2 [] _)
#guard !(Action.rd .p0 0 : Action scope2 [] _).beqHet (Action.rd .p1 0 : Action scope2 [] _)
#guard !(Action.const 1#8 : Action scope2 [] _).beqHet (Action.const 1#4 : Action scope2 [] _)
#guard (Action.let_ "v" (.rd .p0 0) (.var .here) : Action scope2 [] _) ==
  .let_ "v" (.rd .p0 0) (.var .here)
#guard !((Action.let_ "v" (.rd .p0 0) (.var .here) : Action scope2 [] _) ==
  .let_ "w" (.rd .p0 0) (.var .here))

/-! ## The static conflict analysis -/

/-- `x.rd0 == v`. -/
def gx (v : BitVec 8) : Action scope2 [] .bool := .binop .eq (.rd .p0 0) (.const v)

/-- `y.rd0 == v`. -/
def gy (v : BitVec 8) : Action scope2 [] .bool := .binop .eq (.rd .p0 1) (.const v)

/-- `x.rd1 == v`. -/
def gx1 (v : BitVec 8) : Action scope2 [] .bool := .binop .eq (.rd .p1 0) (.const v)

/-- A rule guarded by `x.rd0 == v` (`when`): `if g then body else abort`. -/
def whenX (name : String) (v : BitVec 8) (body : Action scope2 [] .unit) : Rule scope2 :=
  ⟨name, "clk", .ite (gx v) body .abort⟩

/-- Two rules that both read `x` and write `y`, under guards that cannot
both hold. -/
def exA : Rule scope2 := whenX "exA" 0 (.wr .p0 1 (.const 1#8))
def exB : Rule scope2 := whenX "exB" 1 (.wr .p0 1 (.const 2#8))

/-- A rule under `exA`'s guard that writes `y` too: it conflicts with `exA`. -/
def exC : Rule scope2 := whenX "exC" 0 (.wr .p0 1 (.const 3#8))

/-- A rule that reads `x` and `y` and writes nothing. -/
def readsXY (name : String) : Rule scope2 :=
  ⟨name, "clk", .ifThen (.binop .eq (.rd .p0 0) (.rd .p0 1)) .skip⟩

-- What a rule reads and writes.
#guard (writesX "a").writes.map (·.val) == [0]
#guard (writesX "a").footprint.map (·.val) == [0]
#guard exA.writes.map (·.val) == [1]
#guard exA.footprint.map (·.val) == [0, 1]
#guard (readsXY "r").writes.isEmpty

-- Disjoint rules are independent; rules that share an instance are
-- independent only when neither writes it.
#guard (writesX "a").Independent (writesY "b")
#guard !(writesX "a").Independent (writesX "c")
#guard (readsXY "r").Independent (readsXY "s")
#guard !(readsXY "r").Independent (writesX "a")
#guard !exA.Independent exB

-- A guard is `if g then body else abort`; `ifThen` goes on, so it is none.
#guard exA.body.guard?.isSome
#guard (writesX "a").body.guard?.isNone
#guard (readsXY "r").body.guard?.isNone

-- Conditions that cannot both hold: one expression against two constants,
-- a condition and its negation, a conjunction with such a conjunct, on
-- either side; not two different expressions, and not the same constant.
#guard (gx 0).disjoint (gx 1)
#guard !(gx 0).disjoint (gx 0)
#guard (gx 0).disjoint (.unop .not (gx 0))
#guard (Action.unop .not (gx 0)).disjoint (gx 0)
#guard (Action.binop .and (gx 0) (gy 1)).disjoint (gx 1)
#guard (gx 1).disjoint (.binop .and (gy 1) (gx 0))
#guard !(gx 0).disjoint (gy 1)
#guard !(gx1 0).disjoint (gx 1)
#guard !(Action.binop .and (gx 0) (gy 1)).disjoint (gy 1)

-- Exclusive guards make two rules that write one register conflict-free.
#guard exA.ExclusiveGuards exB
#guard exB.ExclusiveGuards exA
#guard !exA.ExclusiveGuards exC
#guard !(writesX "a").ExclusiveGuards exA
#guard exA.ConflictFree exB
#guard !exA.ConflictFree exC
#guard (writesX "a").ConflictFree (writesY "b")
#guard !(writesX "a").ConflictFree (writesX "c")

-- A guard that writes is not a guard the analysis trusts.
#guard !(Rule.mk "w" "clk" (.ite (.seq (.wr .p0 1 (.const 0)) (gx 0)) .skip .abort)).ExclusiveGuards
  exB

/-! ## Reordering -/

-- `sortBy` is a stable insertion toward the order that only passes what
-- `ok` allows: everything, nothing, or everything but one item.
#guard Opt.sortBy (fun _ _ => true) (· < ·) [3, 1, 2] == [1, 2, 3]
#guard Opt.sortBy (fun _ _ => false) (· < ·) [3, 1, 2] == [3, 1, 2]
#guard Opt.sortBy (fun y _ => y != 2) (· < ·) [3, 2, 1] == [2, 1, 3]
#guard Opt.sortBy (fun _ _ => true) (· < ·) [2, 2, 1, 1] == [1, 1, 2, 2]

/-- Two rules writing `x` and `y`, scheduled `[a; b]`. -/
def partsXY : Body.Parts scope2 .empty where
  rules := [writesX "a", writesY "b"]
  values := fun m => m.elim0
  actions := fun m => m.elim0
  schedule := Body.singleClock "clk" [.ruleAt 0, .ruleAt 1]

/-- The two exclusive rules, scheduled `[exA; exB]`. -/
def partsEx : Body.Parts scope2 .empty where
  rules := [exA, exB]
  values := fun m => m.elim0
  actions := fun m => m.elim0
  schedule := Body.singleClock "clk" [.ruleAt 0, .ruleAt 1]

-- `reorder` swaps conflict-free rules and not conflicting ones; a dead
-- rule calls nothing, so it passes everything, and a rule scheduled twice
-- does not pass itself. Other clocks are kept.
#guard ruleOrder ((Opt.reorder "clk" [1, 0] partsXY).schedule "clk") == [1, 0]
#guard ruleOrder ((Opt.reorder "clk" [1, 0] partsEx).schedule "clk") == [1, 0]
#guard ruleOrder ((Opt.reorder "clk" [1, 0] parts2).schedule "clk") == [0, 1]
#guard ruleOrder ((Opt.reorder "clk" [3, 2, 1, 0] parts3).schedule "clk") == [2, 1, 0, 0]
#guard ruleOrder ((Opt.reorder "clk" [0, 1] partsXY).schedule "clk") == [0, 1]
#guard ruleOrder ((Opt.reorder "slow" [1, 0] partsXY).schedule "clk") == [0, 1]
#guard ((Opt.reorder "clk" [1, 0] partsXY).schedule "slow").isEmpty

/-! ## Every example, flattened and optimized -/

/-- Runs `n` silent ticks of `clk` on `D` and on `D'` from their initial
states and checks after each tick that the registers, the printed state
and log, the rules fired (in order if `ordered`, else as sets) and the
environment's results up to failures agree. -/
def agreeWith (O : Oracle) (D D' : Design) (n : Nat) (ordered : Bool := true) : Bool :=
  regs O D (D.init O) == regs O D' (D'.init O) && go n (D.init O) (D'.init O)
where
  go : Nat → D.State O → D'.State O → Bool
    | 0, _, _ => true
    | k + 1, s, s' =>
      match D.tick .fjfj O "clk" (TickEnv.silent D.iface) s,
          D'.tick .fjfj O "clk" (TickEnv.silent D'.iface) s' with
      | (t, r), (t', r') =>
        let fired (f : Fired) := if ordered then f.fired else f.fired.mergeSort
        regs O D t == regs O D' t' &&
          toString (D.formatState O t) == toString (D'.formatState O t') &&
          toString (D.formatLog r.log) == toString (D'.formatLog r'.log) &&
          fired r.fired == fired r'.fired &&
          r.out.forget.format.map toString == r'.out.forget.format.map toString &&
          go k t t'

#guard all.all fun e => agreeWith e.oracle e.design.flatten e.design.flatten.optimize 6
#guard all.all fun e => e.design.flatten.optimize.wf

/-- The schedule of `clk` reversed as far as conflict freedom allows: what
the static analysis lets a scheduler do without changing a tick. -/
def reverseClk : BodyOpt := Opt.reorder "clk" (List.range 64).reverse

-- Every example reversed ticks as it did, the rules reported in another
-- order; the reversal changes some example, so this checks something.
#guard all.all fun e =>
  agreeWith e.oracle e.design.flatten (e.design.flatten.applyTop reverseClk) 6 false
#guard all.any fun e =>
  (e.design.flatten.applyTop reverseClk).toString != e.design.flatten.toString
#guard all.all fun e => (e.design.flatten.applyTop reverseClk).wf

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
