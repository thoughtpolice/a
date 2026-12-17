-- SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
-- SPDX-License-Identifier: Apache-2.0

module

public import Tuna.Opt.Basic
public import Tuna.Check.Lint

/-!
# Optimizations: the scheduler

Bluespec's scheduler, by a static analysis of the ports each item of a
schedule uses ("Optimizations" in `notes/design.md`): `Opt.schedule` puts
every clock's schedule in an order in which items that would abort each
other in the order written fire together where some order lets them. It
changes the schedules only (`BodyOpt.ScheduleOnly`), and each of them into a
permutation of itself, so it keeps the kernel and well-formedness
(`Tuna.Proofs.Scheduler`); what it changes is which rules fire together in
a tick, the design's timing, which is why the driver runs it only when asked
(`--schedule`).

**Footprints.** Each item's calls, by instance (`Opt.Use`): the value and
the action methods it may call, every branch of a conditional counted, and
for an `inst` item the instance's own schedule. What a use means depends on
what the child is (`Opt.ChildKind`, from the module, `Module.childKinds`):
the parts alone tell a register from an extern only by its methods' names.

**Edges** (`Opt.ChildKind.aborts`, from the cycle semantics'
`RegLog.read0` … `write1` and `Module.externInvoker`): `x` must come before
`y` when `y` then `x` aborts and `x` then `y` does not. On a register or a
memory, Kôika's ports: a later `rd0` aborts after a `wr0` or a `wr1`, a
later `rd1` after a `wr1`, a later `wr0` after a `wr0`, a `wr1` or an
`rd1`, a later `wr1` after a `wr1`; so `rd0` before `wr0` and `wr1`, `wr0`
before `rd1` and `wr1`, `rd1` before `wr1`. On an extern, its methods in the
order of its interface: a value call aborts after any action call, an
action call after one of the same or a later action method; so its value
calls before its action calls, and its action methods in declaration order
(`read_req` before `write`). Two items that abort each other in either
order (two `wr0`s of one register, two calls of one action method) keep
the order written, the less urgent second (Bluespec's urgency is textual
order). A reset level and a childless node (a flattening's token) abort
nothing, and a node with children is not analysed: any two items calling it
but for two value calls, and its own `inst` item, keep their order.

**The order** (`Opt.Plan`, `Opt.orderWithin`): the items in topological
order of the edges, ties broken by the order written, an item taking its
place as soon as everything that must precede it has. Items in a cycle, a
strongly connected component of the edges, are placed together, as soon
as everything outside that must precede one of them has been, and the
cycle is broken as Bluespec breaks one, by urgency: its most urgent item,
the earliest written, goes first, the edges into it from the cycle are
dropped, and the others follow in the order the same rules give them
without it, a cycle left among them broken the same way. Each cycle is
reported as a lint (`Lint.scheduleCycle`, `Design.scheduleLints`) naming
its items in the order chosen and the edges dropped, by item and
instance: the links on which the two items may abort each other, where a
Bluespec designer puts a FIFO that takes either order. An edge between
two items that abort each other in either order goes from the one written
first, so none goes into the first item of a cycle and none is dropped:
the order chosen keeps every edge but those dropped, and, taken as the
order written, is chosen again with the same edges dropped, so scheduling
a scheduled design changes nothing.
-/

@[expose] public section

namespace Tuna

namespace Opt

/-- What a child of the body being scheduled is to the scheduler: a
register or a memory, with Kôika's four ports (`ports`); an extern, whose
methods are ports in the order of its interface (`extern`); a reset level
or a node without children, such as a flattening's token, which nothing
makes abort (`inert`); or a node with children, which is not analysed
(`opaque`). -/
inductive ChildKind where
  | ports
  | extern
  | inert
  | opaque
  deriving DecidableEq, Repr, Inhabited

/-- What an item may do at one instance: the value methods it may call and
the action methods it may call, each a set of method positions as the bits
of a number, and whether it is the instance's own schedule (an `inst`
item). -/
structure Use where
  values : Nat := 0
  actions : Nat := 0
  sched : Bool := false
  deriving DecidableEq, Repr, Inhabited

namespace Use

/-- Both uses. -/
def merge (a b : Use) : Use := ⟨a.values ||| b.values, a.actions ||| b.actions, a.sched || b.sched⟩

/-- A call of value method `m`. -/
def ofValue (m : Nat) : Use := { values := 1 <<< m }

/-- A call of action method `m`. -/
def ofAction (m : Nat) : Use := { actions := 1 <<< m }

end Use

/-- The position of the lowest bit of `n` that is set, for `n ≠ 0`. -/
def lowBit (n : Nat) : Nat := (n &&& (n ^^^ (n - 1))).log2

namespace ChildKind

/-- Whether an item that uses a child of this kind as `b` may abort when an
item that used it as `a` came before it in the cycle, by the cycle
semantics' rules for ports. A register or a memory: `rd0` after `wr0` or
`wr1` (`read0`), `rd1` after `wr1` (`read1`), `wr0` after `wr0`, `wr1` or
`rd1` (`write0`), `wr1` after `wr1` (`write1`). An extern: a value call
after an action call, an action call after one of the same or a later
method (`Module.externInvoker`). A node with children: anything but two
value calls, which only read. A reset level or a childless node: nothing. -/
def aborts : ChildKind → Use → Use → Bool
  | .ports, a, b =>
    let rd1 (u : Use) := u.values.testBit 1
    let wr0 (u : Use) := u.actions.testBit 0
    let wr1 (u : Use) := u.actions.testBit 1
    (b.values.testBit 0 && (wr0 a || wr1 a)) || (rd1 b && wr1 a) ||
      (wr0 b && (wr0 a || wr1 a || rd1 a)) || (wr1 b && wr1 a)
  | .extern, a, b =>
    (b.values != 0 && a.actions != 0) ||
      (b.actions != 0 && a.actions >>> lowBit b.actions != 0)
  | .opaque, a, b => a.sched || b.sched || a.actions != 0 || b.actions != 0
  | .inert, _, _ => false

end ChildKind

/-- The calls of an action as uses, by instance position, with
repetitions. -/
def uses {S : Scope} {Γ : Ctx} {τ : Ty} (a : Action S Γ τ) : List (Nat × Use) :=
  a.valueCalls.map (fun (j, m) => (j.val, Use.ofValue m)) ++
    a.actionCalls.map fun (j, m) => (j.val, Use.ofAction m)

/-- Every pair of elements of a list, the earlier first. -/
def pairs {α : Type} : List α → List (α × α)
  | [] => []
  | a :: rest => rest.map (a, ·) ++ pairs rest

/-- The items that use each of `n` instances, from the uses of the items
in order (`items[k]` those of item `k`): for each instance, the items that
use it, latest first, each once with its uses merged. -/
def users (n : Nat) (items : List (List (Nat × Use))) : Array (List (Nat × Use)) :=
  items.zipIdx.foldl
    (fun t (us, k) =>
      us.foldl
        (fun t (j, u) =>
          t.modify j fun
            | (k', u') :: rest =>
              if k' == k then (k, u'.merge u) :: rest else (k, u) :: (k', u') :: rest
            | [] => [(k, u)])
        t)
    (Array.replicate n [])

/-- The edges of the items whose uses are `items`, over `n` instances of the
kinds `kind`: `(x, y, j)` when `x` must come before `y` because of
instance `j`, that is, when `y` then `x` aborts (`ChildKind.aborts`), or
when both orders abort and `x` is written first. -/
def edges (kind : Nat → ChildKind) (n : Nat) (items : List (List (Nat × Use))) :
    List (Nat × Nat × Nat) :=
  (users n items).toList.zipIdx.flatMap fun (us, j) =>
    let k := kind j
    if k == .inert then []
    else
      (pairs us.reverse).filterMap fun ((x, ux), (y, uy)) =>
        if k.aborts uy ux then some (x, y, j)
        else if k.aborts ux uy then some (y, x, j)
        else none

/-- The positions `is` as the bits of a number. -/
def bitsOf (is : List Nat) : Nat := is.foldl (fun b i => b ||| 1 <<< i) 0

/-- A cycle the plan breaks: its items, positions, in the order chosen, the
first the most urgent of them (the earliest written), which goes first; and
the items of the cycle that must come before that one, in the order chosen,
each with the positions of the instances of those edges, which the plan
drops. -/
structure Cycle where
  items : List Nat
  dropped : List (Nat × List Nat)
  deriving DecidableEq, Repr, Inhabited

/-- An order of a schedule's items and the cycles it breaks: the positions
of the items in the order chosen, and each cycle broken (`Cycle`), in the
order chosen. -/
structure Plan where
  order : List Nat
  cycles : List Cycle
  deriving DecidableEq, Repr, Inhabited

/-- The order of the items `members`, positions in the order written, by
the edges between them (`es`, each item's predecessors `preds` as the bits
of a number), and the cycles broken on the way (see the module's
docstring): each member's ancestors among the members (Warshall's
closure); each one's component, the first member that is its ancestor and
its descendant, or itself; and the components placed in turn, each as soon
as every predecessor outside it is, the one whose first item comes first
among those ready: a component of one item as it is, a cycle as its first
item followed by the order of the others by the same, without the edges
into that first item (`Cycle`). `fuel` bounds the depth of the recursion,
which drops an item at each level: the number of items suffices. -/
def orderWithin (preds : Array Nat) (es : List (Nat × Nat × Nat)) :
    Nat → List Nat → List Nat × List Cycle
  | 0, members => (members, [])
  | fuel + 1, members =>
    let set := bitsOf members
    let anc : Array Nat := members.foldl
      (fun anc k =>
        let ak := anc.getD k 0
        members.foldl
          (fun anc i => if (anc.getD i 0).testBit k then anc.modify i (· ||| ak) else anc) anc)
      (preds.map (· &&& set))
    let comp : Array Nat := members.foldl
      (fun c i => c.set! i
        ((members.find? fun j => (anc.getD i 0).testBit j && (anc.getD j 0).testBit i).getD i))
      (Array.replicate preds.size 0)
    let groups : Array (List Nat) := members.reverse.foldl
      (fun g i => g.modify (comp.getD i i) (i :: ·)) (Array.replicate preds.size [])
    let reps := members.filter fun r => comp.getD r r == r
    let outside (r : Nat) : Nat :=
      let g := groups.getD r []
      let ps := g.foldl (fun b i => b ||| preds.getD i 0) 0 &&& set
      ps ^^^ (ps &&& bitsOf g)
    let (placed, acc, cycles) := reps.foldl
      (fun (st : Nat × List Nat × List Cycle) _ =>
        let (placed, acc, cycles) := st
        match reps.find? fun r => !placed.testBit r && (outside r &&& placed) == outside r with
        | none => st
        | some r =>
          match groups.getD r [] with
          | first :: rest@(_ :: _) =>
            let (sub, subCycles) := orderWithin preds es fuel rest
            let dropped := sub.filterMap fun x =>
              match (es.filterMap fun (x', y, j) =>
                  if x' == x && y == first then some j else none).eraseDups with
              | [] => none
              | js => some (x, js)
            (placed ||| bitsOf (first :: rest), (first :: sub).reverse ++ acc,
              cycles ++ ⟨first :: sub, dropped⟩ :: subCycles)
          | g => (placed ||| bitsOf g, g.reverse ++ acc, cycles))
      (0, [], [])
    (acc.reverse ++ members.filter (!placed.testBit ·), cycles)

/-- The plan for `count` items whose uses are `items`, over `n` instances
of the kinds `kind` (see the module's docstring): the edges, each item's
predecessors, and the order of all the items (`orderWithin`). -/
def plan (kind : Nat → ChildKind) (n : Nat) (items : List (List (Nat × Use))) : Plan :=
  let count := items.length
  let es := edges kind n items
  let preds := es.foldl (fun p (x, y, _) => p.modify y (· ||| 1 <<< x)) (Array.replicate count 0)
  let (order, cycles) := orderWithin preds es count (List.range count)
  ⟨order, cycles⟩

/-- `items` in the order `order` gives, positions into `items`: each item
ranked by its position's place in `order`, those `order` leaves out after
the others, and sorted by rank, stably. Whatever `order` is, the result is
a permutation of `items` (`Opt.permuteBy_perm`). -/
def permuteBy {α : Type} (order : List Nat) (items : List α) : List α :=
  let rank : Array Nat := order.zipIdx.foldl (fun r (k, pos) => r.set! k pos)
    (Array.replicate items.length items.length)
  (items.zipIdx.mergeSort fun a b => decide (rank.getD a.2 0 ≤ rank.getD b.2 0)).map Prod.fst

end Opt

namespace Body.Parts

variable {S : Scope} {I : Interface}

/-- The uses (`Opt.Use`) of an item of a schedule of the parts, by
instance, with repetitions: a rule's, or the body of the method the
environment calls, every call counted, and a sub-instance's schedule. -/
def itemUses (p : Parts S I) : SchedItem S I p.rules.length → List (Nat × Opt.Use)
  | .rule i => Opt.uses p.rules[i].body
  | .inst j => [(j.val, { sched := true })]
  | .value m => Opt.uses (p.values m)
  | .action m => Opt.uses (p.actions m)

/-- An item of a schedule of the parts as a schedule is written: a rule's
name, `inst q`, `value m`, `action m`. -/
def itemName (p : Parts S I) : SchedItem S I p.rules.length → String
  | .rule i => p.rules[i].name
  | .inst j => "inst " ++ S[j].1
  | .value m => "value " ++ I.values[m].name
  | .action m => "action " ++ I.actions[m].name

/-- The scheduler's plan (`Opt.plan`) for the items `items` of a schedule of
the parts, whose children are of the kinds `kind`. -/
def schedulePlan (kind : Nat → Opt.ChildKind) (p : Parts S I)
    (items : List (SchedItem S I p.rules.length)) : Opt.Plan :=
  Opt.plan kind S.length (items.map p.itemUses)

/-- The parts' schedules, each of the clocks `cs` as `f` makes it, computed
once, and every other clock's as it is. -/
def mapSchedules (p : Parts S I) (cs : List String)
    (f : List (SchedItem S I p.rules.length) → List (SchedItem S I p.rules.length)) :
    String → List (SchedItem S I p.rules.length) :=
  let table := cs.map fun c => (c, f (p.schedule c))
  fun c => match table.find? (·.1 == c) with
    | some (_, items) => items
    | none => p.schedule c

end Body.Parts

namespace Opt

/-- The scheduler: every schedule of a clock port of the body put in the
order its plan gives (`Body.Parts.schedulePlan`, `permuteBy`), the
children being of the kinds `kind`, by position. -/
def schedule (kind : Nat → ChildKind) : BodyOpt := fun {_ I} p =>
  { p with
    schedule := p.mapSchedules I.clocks.eraseDups fun items =>
      permuteBy (p.schedulePlan kind items).order items }

end Opt

namespace Module

/-- What the module is to a scheduler of its parent (`Opt.ChildKind`). -/
def schedKind : {I : Interface} → Module I → Opt.ChildKind
  | _, reg _ => .ports
  | _, mem _ => .ports
  | _, extern _ _ _ => .extern
  | _, rst _ _ => .inert
  | _, @node S _ _ => if S.length = 0 then .inert else .opaque

/-- The kinds of the children of the module, if it is a node, by position;
`inert` past them, and for a leaf. -/
def childKinds : {I : Interface} → Module I → Nat → Opt.ChildKind
  | _, @node S _ children => fun j =>
    if h : j < S.length then (children ⟨j, h⟩).schedKind else .inert
  | _, _ => fun _ => .inert

/-- The cycles the scheduler breaks in the schedules of the module's clock
ports, if it is a node, as lints at `path` (`Lint.scheduleCycle`): the
items of each in the order chosen, and the orders dropped, by item, with
the instances. -/
def scheduleLints (path : List String) : {I : Interface} → Module I → List Lint
  | _, @node S body children =>
    let kind := (Module.node body children).childKinds
    body.iface.clocks.eraseDups.flatMap fun c =>
      let items := body.schedule c
      let name (k : Nat) : Option String := (items[k]?).map body.parts.itemName
      (body.parts.schedulePlan kind items).cycles.map fun cyc =>
        .scheduleCycle path c (cyc.items.filterMap name)
          (cyc.dropped.filterMap fun (x, js) =>
            (name x).map ((·, js.filterMap fun j => (S[j]?).map (·.1))))
  | _, _ => []

end Module

/-- The design with its top module's schedules put in the order the
scheduler gives (`Opt.schedule`), its children's kinds read from it. Flatten
first: the scheduler sees the top module's items only. -/
def Design.schedule (D : Design) : Design := D.applyTop (Opt.schedule D.top.childKinds)

/-- The cycles the scheduler breaks in the design's top module's schedules,
as lints (`Lint.scheduleCycle`): the same before and after scheduling. -/
def Design.scheduleLints (D : Design) : List Lint := D.top.scheduleLints []

end Tuna
