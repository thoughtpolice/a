-- SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
-- SPDX-License-Identifier: Apache-2.0

module

public import Tuna.Opt.Local
public import Tuna.Opt.Schedule
public import Tuna.Flat.Flatten
public import Tuna.Concrete.Pretty
public import Tuna.Check.WellFormed
public import Tuna.Examples
public import Test.Common
public import Tuna.Driver

meta import Tuna.IR.Syntax
meta import Tuna.Opt.Basic
meta import Tuna.Opt.Local
meta import Tuna.Opt.Schedule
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
`Tuna.Opt.Local` on them, the scheduler of `Tuna.Opt.Schedule` on them
(the orders of ports and of an extern's methods, a cycle broken at its most
urgent item and reported, ties and orders already good kept, scheduling
twice the same as once), and
every example flattened and optimized, or reordered, compared with the
flattened example tick by tick: the same
registers, the same printed state and log, the same rules fired (in some
order, after a reordering), the same results for the environment up to
failures (what `Design.applyTop_tick` says), and still well formed. The
failed rules are not compared, since `Opt.dropDeadRules` drops the rules
that always fail. Then the same of the program: `tuna run --plain`, which
optimizes, against `tuna run --plain --no-opt --flatten`.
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

/-- `x.rd0 <u v`. -/
def ltX (v : BitVec 8) : Action scope2 [] .bool := .binop .ult (.rd .p0 0) (.const v)

/-- `x.rd0 ≤u v`. -/
def leX (v : BitVec 8) : Action scope2 [] .bool := .binop .ule (.rd .p0 0) (.const v)

/-- `v <u x.rd0`, that is `x.rd0 >u v`. -/
def gtX (v : BitVec 8) : Action scope2 [] .bool := .binop .ult (.const v) (.rd .p0 0)

/-- `v ≤u x.rd0`, that is `x.rd0 ≥u v`. -/
def geX (v : BitVec 8) : Action scope2 [] .bool := .binop .ule (.const v) (.rd .p0 0)

/-- `x.rd0 <s v`, signed. -/
def sltX (v : BitVec 8) : Action scope2 [] .bool := .binop .slt (.rd .p0 0) (.const v)

/-- The interval `Action.bound?` gives a condition, if any. -/
def boundOf (g : Action scope2 [] .bool) : Option (Nat × Nat) :=
  g.bound?.map fun ⟨_, _, lo, hi⟩ => (lo, hi)

/-- A rule guarded by `x.rd0 == v` (`when`): `if g then body else abort`. -/
def whenX (name : String) (v : BitVec 8) (body : Action scope2 [] .unit) : Rule scope2 :=
  ⟨name, "clk", .ite (gx v) body .abort⟩

/-- Two rules that both read `x` and write `y`, under guards that cannot
both hold. -/
def exA : Rule scope2 := whenX "exA" 0 (.wr .p0 1 (.const 1#8))
def exB : Rule scope2 := whenX "exB" 1 (.wr .p0 1 (.const 2#8))

/-- A rule under `exA`'s guard that writes `y` too: it conflicts with `exA`. -/
def exC : Rule scope2 := whenX "exC" 0 (.wr .p0 1 (.const 3#8))

/-- Two rules guarded by `x.rd0 <u 3` and `x.rd0 >u 5`, both writing `y`. -/
def whenLow : Rule scope2 := ⟨"low", "clk", .ite (ltX 3) (.wr .p0 1 (.const 4#8)) .abort⟩
def whenHigh : Rule scope2 := ⟨"high", "clk", .ite (gtX 5) (.wr .p0 1 (.const 5#8)) .abort⟩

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

-- The interval of an unsigned comparison with a constant, on either side,
-- or of its negation; `Nat` subtraction saturates at `x <u 0`. A negated
-- equality, a signed comparison and a comparison of two expressions have
-- none.
#guard boundOf (gx 3) == some (3, 3)
#guard boundOf (.binop .eq (.const 3) (.rd .p0 0)) == some (3, 3)
#guard boundOf (ltX 3) == some (0, 2)
#guard boundOf (ltX 0) == some (0, 0)
#guard boundOf (leX 3) == some (0, 3)
#guard boundOf (gtX 5) == some (6, 255)
#guard boundOf (geX 5) == some (5, 255)
#guard boundOf (.unop .not (ltX 4)) == some (4, 255)
#guard boundOf (.unop .not (leX 4)) == some (5, 255)
#guard boundOf (.unop .not (gtX 4)) == some (0, 4)
#guard boundOf (.unop .not (geX 4)) == some (0, 3)
#guard boundOf (.unop .not (gx 3)) == none
#guard boundOf (sltX 3) == none
#guard boundOf (.binop .ult (.rd .p0 0) (.rd .p0 1)) == none
#guard boundOf (.binop .and (gx 1) (gx 2)) == none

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
-- Comparisons with constants, as intervals, in either operand order and on
-- either side: `x <u 3` and `x >u 5`, `x == 3` and `x <u 3`, `x ≤u 1` and
-- `2 ≤u x`, a negated comparison against the same comparison and against
-- an equality outside it; not intervals that meet, nor one in the other.
#guard (ltX 3).disjoint (gtX 5)
#guard (gtX 5).disjoint (ltX 3)
#guard (gx 3).disjoint (ltX 3)
#guard (ltX 3).disjoint (gx 3)
#guard (Action.binop .eq (.const 3) (.rd .p0 0)).disjoint (ltX 3)
#guard (leX 1).disjoint (geX 2)
#guard (geX 2).disjoint (leX 1)
#guard (Action.unop .not (ltX 4)).disjoint (ltX 4)
#guard (ltX 4).disjoint (.unop .not (ltX 4))
#guard (Action.unop .not (ltX 4)).disjoint (gx 2)
#guard (Action.unop .not (geX 4)).disjoint (gtX 3)
#guard !(ltX 3).disjoint (leX 2)
#guard !(leX 3).disjoint (geX 3)
#guard !(ltX 3).disjoint (gx 2)
#guard !(gtX 5).disjoint (geX 6)
#guard !(ltX 0).disjoint (gx 0)
-- Signed comparisons have no interval, comparisons of two different
-- expressions are not told apart, and neither are two comparisons of two
-- expressions.
#guard !(sltX 3).disjoint (gtX 5)
#guard !(sltX 3).disjoint (.binop .slt (.const 5#8) (.rd .p0 0))
#guard !(ltX 3).disjoint (.binop .ult (.const 5#8) (.rd .p0 1))
#guard !(ltX 3).disjoint (.binop .ult (.const 5#8) (.rd .p1 0))
#guard !(Action.binop .ult (.rd .p0 0) (.rd .p0 1) : Action scope2 [] .bool).disjoint
  (.binop .ult (.rd .p0 1) (.rd .p0 0))
-- A disjunction is told apart when both disjuncts are, on either side.
#guard (Action.binop .or (gx 1) (gx 2)).disjoint (gx 3)
#guard (gx 3).disjoint (.binop .or (gx 1) (gx 2))
#guard (Action.binop .or (gx 1) (ltX 1)).disjoint (geX 2)
#guard !(Action.binop .or (gx 1) (gx 5)).disjoint (gx 5)
#guard !(gx 5).disjoint (.binop .or (gx 1) (gx 5))
-- Nested: a disjunction of conjunctions against a conjunction, either way.
#guard (Action.binop .or (.binop .and (gy 0) (gx 1)) (.binop .and (ltX 1) (gy 2))).disjoint
  (.binop .and (gy 7) (gtX 4))
#guard (Action.binop .and (gy 7) (gtX 4)).disjoint
  (.binop .or (.binop .and (gy 0) (gx 1)) (.binop .and (ltX 1) (gy 2)))
#guard !(Action.binop .or (.binop .and (gy 0) (gx 1)) (.binop .and (gy 7) (gx 5))).disjoint
  (.binop .and (gy 7) (gtX 4))

-- Exclusive guards make two rules that write one register conflict-free.
#guard exA.ExclusiveGuards exB
#guard exB.ExclusiveGuards exA
#guard !exA.ExclusiveGuards exC
#guard !(writesX "a").ExclusiveGuards exA
#guard exA.ConflictFree exB
#guard !exA.ConflictFree exC
#guard (writesX "a").ConflictFree (writesY "b")
#guard !(writesX "a").ConflictFree (writesX "c")
-- Guards told apart as intervals: `x <u 3` and `x >u 5`, and `x == 0`
-- against `x >u 5` but not against `x <u 3`.
#guard whenLow.ExclusiveGuards whenHigh
#guard whenHigh.ExclusiveGuards whenLow
#guard !whenLow.Independent whenHigh
#guard whenLow.ConflictFree whenHigh
#guard whenHigh.ConflictFree exA
#guard !whenLow.ConflictFree exA

-- A guard that writes is not a guard the analysis trusts.
#guard !(Rule.mk "w" "clk" (.ite (.seq (.wr .p0 1 (.const 0)) (gx 0)) .skip .abort)).ExclusiveGuards
  exB

/-! ### Certificates for the compiler

What the circuit compiler may leave out (`Body.skipCheck`, the static
certificate): a rule's check at an instance against the earlier items,
when each earlier item that calls the instance is a rule conflict-free with
it and, for a pair exclusive by guards that read through port 1, nothing
from the earlier rule on writes through port 0 what both guards read. -/

/-- `when x.rd1 == v = y.wr0(d)`: guarded through port 1. -/
def whenX1 (name : String) (v d : BitVec 8) : Rule scope2 :=
  ⟨name, "clk", .ite (gx1 v) (.wr .p0 1 (.const d)) .abort⟩

/-- Two rules exclusive by guards that read `x` through port 1, both
writing `y`. -/
def fA : Rule scope2 := whenX1 "fA" 0 1
def fB : Rule scope2 := whenX1 "fB" 1 2

/-- The rules `rules`, scheduled in order. -/
def certBody (rules : List (Rule scope2)) : Body scope2 :=
  .noMethods rules (Body.singleClock "clk" ((List.finRange rules.length).map .rule))

/-- Whether rule `i` of `certBody rules` needs no check at instance `k`
(`Body.skipCheck` after the items before it). -/
def skips (rules : List (Rule scope2)) (i k : Nat) : Bool :=
  let b := certBody rules
  match rules[i]?, (List.finRange scope2.length).find? (·.val == k) with
  | some r, some k => b.skipCheck ((b.schedule "clk").take i) r k
  | _, _ => false

/-- `peek() = y.rd0`, a value method of `[fA; peek; fB]`. -/
def peekIface : Interface := ⟨["clk"], [], [⟨"peek", .unit, .bits 8, "clk"⟩], []⟩

/-- `[fA; value peek; fB]`. -/
def peekBody : Body scope2 where
  iface := peekIface
  rules := [fA, fB]
  values := (ValueBodies.cons (.rd .p0 1) .nil : ValueBodies scope2 peekIface.values).get
  actions := (ActionBodies.nil : ActionBodies scope2 peekIface.actions).get
  schedule := Body.singleClock "clk" [.ruleAt 0, .valueAt 0, .ruleAt 1]

/-- `if x.rd0 == 0 then skip`: reads `x` only. -/
def readsX : Rule scope2 := ⟨"rx", "clk", .ifThen (.binop .eq (.rd .p0 0) (.const 0#8)) .skip⟩

/-- `if y.rd0 == 0 then skip`: reads `y` only. -/
def readsY : Rule scope2 := ⟨"ry", "clk", .ifThen (.binop .eq (.rd .p0 1) (.const 0#8)) .skip⟩

/-- A value method `peekY` and two action methods `setX` and `checkX`. -/
def envIface : Interface :=
  ⟨["clk"], [], [⟨"peekY", .unit, .bits 8, "clk"⟩], [⟨"setX", .unit, "clk"⟩, ⟨"checkX", .unit, "clk"⟩]⟩

/-- `peekY() = y.rd0`, `setX() = x.wr0(1)`, `checkX() = if x.rd0 == 0 then
skip else abort`, without rules; the schedule is what each test passes
`certifies` and `skipCheck`. -/
def envBody : Body scope2 where
  iface := envIface
  rules := []
  values := (ValueBodies.cons (.rd .p0 1) .nil : ValueBodies scope2 envIface.values).get
  actions := (ActionBodies.cons (.wr .p0 0 (.const 1#8))
    (ActionBodies.cons (.ite (.binop .eq (.rd .p0 0) (.const 0#8)) .skip .abort) .nil) :
      ActionBodies scope2 envIface.actions).get
  schedule := Body.singleClock "clk" [.valueAt 0, .actionAt 0, .actionAt 1]

-- The port-1 reads and the port-0 writes of an action, by instance.
#guard fA.body.readsPort1.map (·.val) == [0]
#guard exA.body.readsPort1.isEmpty
#guard fA.body.writesPort0.map (·.val) == [1]
#guard (Action.wr .p1 0 (.const 1#8) : Action scope2 [] .unit).writesPort0.isEmpty
-- What two guards both read through port 1: nothing unless both are
-- guarded and read so.
#guard (fA.sharedForwardReads fB).map (·.val) == [0]
#guard (exA.sharedForwardReads exB).isEmpty
#guard ((writesX "a").sharedForwardReads fA).isEmpty
-- What an item may call: a rule's footprint, a method's instances, nothing
-- for an `inst` item.
#guard (peekBody.itemInstances (.ruleAt 0)).map (·.val) == [0, 1]
#guard (peekBody.itemInstances (.valueAt 0)).map (·.val) == [1]
#guard (peekBody.itemInstances (.instAt 0)).isEmpty
#guard (peekBody.itemWritesPort0 (.ruleAt 1)).map (·.val) == [1]
-- An earlier rule exclusive with the later certifies it; the
-- environment's items do when independent of it, and `peek`, which reads
-- `y`, is not independent of `fB`, which writes it.
#guard (certBody [fA, fB]).certifies (.ruleAt 0) [] fB
#guard !(certBody [fA, fA]).certifies (.ruleAt 0) [] fA
#guard !peekBody.certifies (.valueAt 0) [.ruleAt 1] fB

-- Nothing before the rule: nothing to check.
#guard (certBody [fA]).skipCheck [] fA ⟨0, by decide⟩
#guard skips [fA] 0 0 && skips [fA] 0 1
-- A certified pair: `fB` is checked against `fA` at neither instance.
#guard skips [fA, fB] 1 0 && skips [fA, fB] 1 1
-- A port-0 write of `x` between them, which `fB`'s guard would see through
-- port 1: not certified at `x`, which `writesX` calls, nor at `y`, which it
-- does not.
#guard !skips [fA, writesX "w", fB] 2 0 && !skips [fA, writesX "w", fB] 2 1
-- The same write between guards that read `x` through port 0, which would
-- fail after it: still certified at `y`.
#guard skips [exA, writesX "w", exB] 2 1 && !skips [exA, writesX "w", exB] 2 0
-- After the write, through port 1, it holds again.
#guard skips [writesX "w", fA, fB] 2 1
-- A value method in between that reads `y`: not certified at `y`, still
-- at `x`, which it does not call.
#guard !peekBody.skipCheck [.ruleAt 0, .valueAt 0] fB ⟨1, by decide⟩
#guard peekBody.skipCheck [.ruleAt 0, .valueAt 0] fB ⟨0, by decide⟩
-- The environment's items, certified as rules are: when independent of
-- the rule. `envBody` has the value method `peekY() = y.rd0` and the
-- action methods `setX() = x.wr0(1)` and `checkX() = if x.rd0 == 0 then
-- skip else abort`, which reads `x` and writes nothing, as a pure method
-- body does.
#guard envBody.certifies (.valueAt 0) [] readsY
#guard (List.finRange 2).all (envBody.skipCheck [.valueAt 0] readsY)
#guard !envBody.certifies (.valueAt 0) [] (writesY "w")
#guard !envBody.skipCheck [.valueAt 0] (writesY "w") ⟨1, by decide⟩
-- An action that writes `x`, before a rule that reads `x`: not certified;
-- before one that touches only `y`, certified, and the leaf `x` needs no
-- check anyway, since the rule does not call it.
#guard !envBody.certifies (.actionAt 0) [] readsX
#guard !envBody.skipCheck [.actionAt 0] readsX ⟨0, by decide⟩
#guard envBody.certifies (.actionAt 0) [] (writesY "w")
#guard (List.finRange 2).all (envBody.skipCheck [.actionAt 0] (writesY "w"))
-- An action that only reads `x`, before a rule that reads `x`: certified.
#guard envBody.certifies (.actionAt 1) [] readsX
#guard (List.finRange 2).all (envBody.skipCheck [.actionAt 1] readsX)
-- A sub-instance's schedule is never certified, and calls nothing.
#guard !envBody.certifies (.instAt 0) [] readsX
#guard (List.finRange 2).all (envBody.skipCheck [.instAt 0] (writesY "w"))
-- Independent pairs: disjoint writes, shared reads.
#guard skips [writesX "a", writesY "b"] 1 0 && skips [writesX "a", writesY "b"] 1 1
#guard skips [readsXY "r", readsXY "s"] 1 0 && skips [readsXY "r", readsXY "s"] 1 1
-- A conflicting pair: checked where both call, not elsewhere.
#guard !skips [writesX "a", writesX "c"] 1 0 && skips [writesX "a", writesX "c"] 1 1
#guard !skips [exA, exC] 1 0 && !skips [exA, exC] 1 1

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

/-- Three exclusive rules, scheduled `[exA; exB; whenHigh]`. -/
def partsEx : Body.Parts scope2 .empty where
  rules := [exA, exB, whenHigh]
  values := fun m => m.elim0
  actions := fun m => m.elim0
  schedule := Body.singleClock "clk" [.ruleAt 0, .ruleAt 1, .ruleAt 2]

-- `reorder` swaps conflict-free rules and not conflicting ones; a dead
-- rule calls nothing, so it passes everything, and a rule scheduled twice
-- does not pass itself. Other clocks are kept.
#guard ruleOrder ((Opt.reorder "clk" [1, 0] partsXY).schedule "clk") == [1, 0]
#guard ruleOrder ((Opt.reorder "clk" [1, 0] partsEx).schedule "clk") == [1, 0, 2]
#guard ruleOrder ((Opt.reorder "clk" [2, 1, 0] partsEx).schedule "clk") == [2, 1, 0]
#guard ruleOrder ((Opt.reorder "clk" [1, 0] parts2).schedule "clk") == [0, 1]
#guard ruleOrder ((Opt.reorder "clk" [3, 2, 1, 0] parts3).schedule "clk") == [2, 1, 0, 0]
#guard ruleOrder ((Opt.reorder "clk" [0, 1] partsXY).schedule "clk") == [0, 1]
#guard ruleOrder ((Opt.reorder "slow" [1, 0] partsXY).schedule "clk") == [0, 1]
#guard ((Opt.reorder "clk" [1, 0] partsXY).schedule "slow").isEmpty

/-- `when x.rd0 == 0 = x.wr0(1)` and `when x.rd0 == 1 = skip`: exclusive by
their guards, so `reorder` swaps them, but after the first fires the
second's `x.rd0` comes after a port-0 write of `x` and fails there,
where before it it fails as its guard says. -/
def reasonDesign : Design :=
  ⟨"reason", .onClocks ["clk"],
    .node (Body.noMethods [whenX "set" 0 (.wr .p0 0 (.const 1#8)), whenX "one" 1 .skip]
        (Body.singleClock "clk" [.ruleAt 0, .ruleAt 1]))
      fun | ⟨0, _⟩ => .reg (Reg.mk' (.bits 8) 0) | ⟨1, _⟩ => .reg (Reg.mk' (.bits 8) 0)⟩

/-- The rules a tick of `D` from its initial state fired and failed. -/
def firstTick (D : Design) : Fired :=
  (D.tick .fjfj (.ofList []) "clk" (TickEnv.silent D.iface) (D.init (.ofList []))).2.fired

-- The reordered design fires and fails the same rules (`reorder_fired`),
-- here in the same order, but `one` fails for another reason: so the
-- failures are compared by name.
#guard (reasonDesign.applyTop (Opt.reorder "clk" [1, 0])).toString != reasonDesign.toString
#guard (firstTick reasonDesign).fired == ["set"]
#guard (firstTick (reasonDesign.applyTop (Opt.reorder "clk" [1, 0]))).fired == ["set"]
#guard (firstTick reasonDesign).failed.map (·.1) ==
  (firstTick (reasonDesign.applyTop (Opt.reorder "clk" [1, 0]))).failed.map (·.1)
#guard (firstTick reasonDesign).failed !=
  (firstTick (reasonDesign.applyTop (Opt.reorder "clk" [1, 0]))).failed

/-! ## The scheduler

`Opt.schedule` orders each clock's items by the ports they use: an item
before another when the other, first, would make it abort, and otherwise
as written. -/

/-- The parts with the rules `rules`, on the clock `clk`, scheduled in
the order `order`. -/
def onClk {S : Scope} (rules : List (Rule S)) (order : List Nat) :
    Body.Parts S (.onClocks ["clk"]) where
  rules := rules
  values := fun m => m.elim0
  actions := fun m => m.elim0
  schedule := Body.singleClock "clk" (SchedItem.rulesAt rules.length order)

/-- The rule items of the schedule of `clk` of `p` scheduled, the children
of the kinds `kind`, by name. -/
def scheduled {S : Scope} (kind : Nat → Opt.ChildKind) (p : Body.Parts S (.onClocks ["clk"])) :
    List String :=
  let q := Opt.schedule kind p
  (q.schedule "clk").map q.itemName

/-- The cycles the plan of the schedule of `clk` of `p` breaks, as the names
of their items in the order chosen and the orders dropped, by the name of
the item and the positions of the instances. -/
def cyclesOf {S : Scope} (kind : Nat → Opt.ChildKind) (p : Body.Parts S (.onClocks ["clk"])) :
    List (List String × List (String × List Nat)) :=
  let items := p.schedule "clk"
  let name (k : Nat) : Option String := (items[k]?).map p.itemName
  (p.schedulePlan kind items).cycles.map fun c =>
    (c.items.filterMap name, c.dropped.filterMap fun (x, js) => (name x).map (·, js))

/-- Registers and memories, as the scope's are. -/
def regs : Nat → Opt.ChildKind := fun _ => .ports

/-- A one-entry pipeline register, `x` its valid bit and `y` its value: the
producer fills it when it is empty, reading the valid bit at port 1 and
writing both at port 1; the consumer takes it when it is full, emptying it
at port 0. After the producer, the consumer's port-0 read aborts. -/
def produce : Rule scope2 :=
  ⟨"produce", "clk",
    .ite (.binop .eq (.rd .p1 0) (.const 0#8))
      (.seq (.wr .p1 1 (.const 7#8)) (.wr .p1 0 (.const 1#8))) .abort⟩

/-- The consumer of `produce`'s register. -/
def consume : Rule scope2 := ⟨"consume", "clk",
  .ite (.binop .eq (.rd .p0 0) (.const 1#8)) (.wr .p0 0 (.const 0#8)) .abort⟩

-- Written producer first, the consumer is put first; written so, it stays.
#guard scheduled regs (onClk [produce, consume] [0, 1]) == ["consume", "produce"]
#guard scheduled regs (onClk [produce, consume] [1, 0]) == ["consume", "produce"]
#guard cyclesOf regs (onClk [produce, consume] [0, 1]) == []

-- Ties keep the order written: rules on different registers, in either
-- order, and two writes of one register at port 0, which abort each other
-- in either order.
#guard scheduled regs (onClk [writesX "a", writesY "b"] [0, 1]) == ["a", "b"]
#guard scheduled regs (onClk [writesX "a", writesY "b"] [1, 0]) == ["b", "a"]
#guard scheduled regs (onClk [writesX "a", writesX "c"] [1, 0]) == ["c", "a"]

/-- `ping` reads `y` and writes `x`, `pong` reads `x` and writes `y`, both at
port 0: in either order the second aborts. -/
def ping : Rule scope2 := ⟨"ping", "clk", .wr .p0 0 (.binop .add (.rd .p0 1) (.const 1#8))⟩
def pong : Rule scope2 := ⟨"pong", "clk", .wr .p0 1 (.binop .add (.rd .p0 0) (.const 1#8))⟩

-- A cycle is broken at its most urgent item, the earliest written, which
-- goes first, and reported with the order dropped: `pong` before `ping`, for
-- `x`.
#guard scheduled regs (onClk [ping, pong] [0, 1]) == ["ping", "pong"]
#guard scheduled regs (onClk [ping, pong] [1, 0]) == ["pong", "ping"]
#guard cyclesOf regs (onClk [ping, pong] [0, 1]) == [(["ping", "pong"], [("pong", [0])])]
#guard cyclesOf regs (onClk [ping, pong] [1, 0]) == [(["pong", "ping"], [("ping", [1])])]
/-- Reads `x` at port 0: before `ping`, which writes it at port 0. -/
def early : Rule scope2 := ⟨"early", "clk", .ifThen (.binop .eq (.rd .p0 0) (.const 0#8)) .skip⟩

/-- Reads `y` at port 1: after `pong`, which writes it at port 0. -/
def late : Rule scope2 := ⟨"late", "clk", .ifThen (.binop .eq (.rd .p1 1) (.const 0#8)) .skip⟩

-- A cycle is placed whole once what must precede it is: here after `early`
-- and before `late`, whatever the order written.
#guard scheduled regs (onClk [ping, pong, early, late] [3, 0, 1, 2]) ==
  ["early", "ping", "pong", "late"]
#guard scheduled regs (onClk [ping, pong, early, late] [2, 0, 1, 3]) ==
  ["early", "ping", "pong", "late"]

/-- The scope of three byte registers. -/
def scope3 : Scope := scope2 ++ [("z", (Reg.mk' (.bits 8) 0).iface)]

/-- A loop of three one-register stages, each reading at port 0 what the one
before writes at port 0, as the ANY flag closes the eGPU's pipeline: `ring1`
reads `z` and writes `x`, `ring2` reads `x` and writes `y`, `ring3` reads `y`
and writes `z`. Each must come before the one before it, around the loop. -/
def ring1 : Rule scope3 := ⟨"ring1", "clk", .wr .p0 0 (.binop .add (.rd .p0 2) (.const 1#8))⟩
def ring2 : Rule scope3 := ⟨"ring2", "clk", .wr .p0 1 (.binop .add (.rd .p0 0) (.const 1#8))⟩
def ring3 : Rule scope3 := ⟨"ring3", "clk", .wr .p0 2 (.binop .add (.rd .p0 1) (.const 1#8))⟩

-- The loop is broken at its most urgent item, which goes first, the order of
-- its consumer before it dropped; the rest are put consumer first.
#guard scheduled regs (onClk [ring1, ring2, ring3] [0, 1, 2]) == ["ring1", "ring3", "ring2"]
#guard cyclesOf regs (onClk [ring1, ring2, ring3] [0, 1, 2]) ==
  [(["ring1", "ring3", "ring2"], [("ring2", [0])])]
#guard scheduled regs (onClk [ring1, ring2, ring3] [1, 2, 0]) == ["ring2", "ring1", "ring3"]
#guard cyclesOf regs (onClk [ring1, ring2, ring3] [1, 2, 0]) ==
  [(["ring2", "ring1", "ring3"], [("ring3", [1])])]

/-- Three stages each reading at port 0 what both others write at port 0:
`tri1` writes `x`, `tri2` `y`, `tri3` `z`. Every pair is a cycle. -/
def tri1 : Rule scope3 := ⟨"tri1", "clk", .wr .p0 0 (.binop .add (.rd .p0 1) (.rd .p0 2))⟩
def tri2 : Rule scope3 := ⟨"tri2", "clk", .wr .p0 1 (.binop .add (.rd .p0 0) (.rd .p0 2))⟩
def tri3 : Rule scope3 := ⟨"tri3", "clk", .wr .p0 2 (.binop .add (.rd .p0 0) (.rd .p0 1))⟩

-- A cycle left once the first item goes is broken the same way, and reported
-- too: `tri1` first, against both others for `x`, then `tri2`, against
-- `tri3` for `y`.
#guard scheduled regs (onClk [tri1, tri2, tri3] [0, 1, 2]) == ["tri1", "tri2", "tri3"]
#guard cyclesOf regs (onClk [tri1, tri2, tri3] [0, 1, 2]) ==
  [(["tri1", "tri2", "tri3"], [("tri2", [0]), ("tri3", [0])]), (["tri2", "tri3"], [("tri3", [1])])]
#guard scheduled regs (onClk [tri1, tri2, tri3] [2, 0, 1]) == ["tri3", "tri1", "tri2"]

/-- An extern with a value method and two action methods, as the library's
`bram` has `read_resp`, `read_req` and `write`. -/
def ramIface : Interface :=
  ⟨["clk"], [], [⟨"read_resp", .unit, .bits 8, "clk"⟩],
    [⟨"read_req", .bits 8, "clk"⟩, ⟨"write", .bits 8, "clk"⟩]⟩

/-- A scope of the extern alone. -/
def ramScope : Scope := [("ram", ramIface)]

/-- The extern's kind. -/
def ramKind : Nat → Opt.ChildKind := fun _ => .extern

/-- Calls the extern's value method. -/
def respond : Rule ramScope :=
  ⟨"respond", "clk", .ifThen (.binop .eq (.call 0 0 .skip) (.const 0#8)) .skip⟩

/-- Calls the extern's first action method. -/
def request : Rule ramScope := ⟨"request", "clk", .act 0 0 (.const 1#8)⟩

/-- Calls the extern's second action method. -/
def store : Rule ramScope := ⟨"store", "clk", .act 0 1 (.const 2#8)⟩

-- An extern's value calls come before its action calls, and its action
-- methods in the order declared, `read_req` before `write`.
#guard scheduled ramKind (onClk [request, respond] [0, 1]) == ["respond", "request"]
#guard scheduled ramKind (onClk [store, request] [0, 1]) == ["request", "store"]
#guard scheduled ramKind (onClk [store, request, respond] [0, 1, 2]) ==
  ["respond", "request", "store"]
-- A child that aborts nothing, such as a flattening's token, orders nothing.
#guard scheduled (fun _ => .inert) (onClk [store, request, respond] [0, 1, 2]) ==
  ["store", "request", "respond"]

-- Scheduling twice is scheduling once, and a schedule is a permutation of
-- itself: here with a rule written twice. A cycle broken is broken alike
-- the second time, and its items are reported in the same order.
#guard [onClk [ping, pong, early, late] [3, 0, 1, 2], onClk [produce, consume] [0, 1, 0],
    onClk [writesX "a", writesY "b", produce, consume] [3, 2, 1, 0]].all fun p =>
  ((Opt.schedule regs (Opt.schedule regs p)).schedule "clk").map p.itemName ==
      ((Opt.schedule regs p).schedule "clk").map p.itemName &&
    List.isPerm (((Opt.schedule regs p).schedule "clk").map p.itemName)
      ((p.schedule "clk").map p.itemName)
#guard [onClk [ring1, ring2, ring3] [0, 1, 2], onClk [ring1, ring2, ring3] [1, 2, 0],
    onClk [tri1, tri2, tri3] [2, 0, 1], onClk [tri1, ring2, ring3, tri3] [3, 1, 0, 2]].all fun p =>
  let q := Opt.schedule regs p
  ((Opt.schedule regs q).schedule "clk").map q.itemName == (q.schedule "clk").map q.itemName &&
    cyclesOf regs q == cyclesOf regs p &&
    List.isPerm ((q.schedule "clk").map p.itemName) ((p.schedule "clk").map p.itemName)
-- Other clocks are kept.
#guard ((Opt.schedule regs (onClk [produce, consume] [0, 1])).schedule "slow").isEmpty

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

-- Every example scheduled is well formed (`Theorems.opt_wf`), and its rules
-- are reported in another order where they fire together, with the same
-- state ticks of the examples where the scheduler changes nothing; it
-- changes `blocked`, written with its writer first. Scheduling twice is
-- scheduling once, and the cycles reported are the same before and after.
#guard all.all fun e => e.design.flatten.optimize.schedule.wf
#guard all.all fun e =>
  e.design.flatten.optimize.schedule.schedule.toString ==
    e.design.flatten.optimize.schedule.toString
#guard all.all fun e =>
  e.design.flatten.optimize.schedule.scheduleLints == e.design.flatten.optimize.scheduleLints
#guard (all.filter fun e =>
    e.design.flatten.optimize.schedule.toString != e.design.flatten.optimize.toString).map
  (·.name) == ["blocked"]
-- `dma` has a cycle: `reseed` reads `sum`, which `drain` writes, at port 0,
-- and `drain`'s `rng.value` comes before `reseed`'s `rng.seed`.
#guard (all.filter fun e => !e.design.flatten.optimize.scheduleLints.isEmpty).map (·.name) ==
  ["dma"]

/-! ## The program: `run --plain` against `run --plain --no-opt --flatten`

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

/-- Whether `tuna run --plain name n`, which takes the design flattened and
optimized, traces as `tuna run --plain --no-opt --flatten name n` does, as
the section says, with the design files `files`. -/
def optTracesAgree (name : String) (n : Nat) (files : Driver.Files := []) : Bool :=
  let run (opts : List String) (rtl : List String) :=
    Driver.exec (["run", "--plain"] ++ opts ++ [name, toString n] ++ rtl) files
  let flat := run ["--no-opt", "--flatten"] []
  let opt := run [] []
  let flatRtl := failedRules (run ["--no-opt", "--flatten"] ["--rtl"]).out
  let optRtl := failedRules (run [] ["--rtl"]).out
  flat.code == 0 && opt.code == 0 && upToFailures flat.out == upToFailures opt.out &&
    flatRtl.length == optRtl.length &&
    (optRtl.zip flatRtl).all fun (o, f) => o.isSublist f

#guard all.all fun e => optTracesAgree e.name 6

-- A design whose rule `never` always aborts, and is dropped: the traces
-- differ in its failures only.
#guard optTracesAgree "dead.tuna" 3 [("dead.tuna", .ok <|
  "design dead\n" ++
  "module top @(clk) : {}\n" ++
  "  reg r : bits 8 @clk = 0\n" ++
  "  rule bump @clk = r.wr0(r.rd0 + 1)\n" ++
  "  rule never @clk = r.wr0(2); abort\n" ++
  "  schedule clk = [bump; never]\n")]
