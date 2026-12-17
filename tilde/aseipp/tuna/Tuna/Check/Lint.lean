-- SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
-- SPDX-License-Identifier: Apache-2.0

module

public import Tuna.Check.WellFormed

/-!
# Lints

Advice about a design, never a requirement: a lint points at something
that is legal and has a meaning, but is often a mistake. `Design.lints`
returns them all, in the order of `Design.problems` (pre-order of the
module tree, a module's own in the order things appear in it):

- a value call on another clock (`clockCrossing`), which is how a
  synchronizer is written, and otherwise a bug;
- a rule that calls no action method, so it changes nothing whenever it
  fires (`ruleWithoutEffect`);
- a register that nothing writes or nothing reads (`registerNeverWritten`,
  `registerNeverRead`), and the same for a memory (`memoryNeverWritten`,
  `memoryNeverRead`). A register or a memory can only be called from its
  parent's rules and method bodies, so those are the only places looked
  at. A register that nothing reads is not observable: the environment
  sees a design only through its top module's methods;
- `value` and `action` schedule items below the top module, which the
  cycle semantics ignores (`methodItemsIgnored`);
- an extern without methods, which nothing can call (`externWithoutMethods`);
- a derived reset whose condition may fail (`derivedResetMayFail`), which
  then reads as not asserted. A condition's value calls on another clock
  are clock crossings as a rule's are, the condition being on its reset's
  clock. A cascade of asynchronous derived resets is exact
  (`Design.settleAll`) and no lint; a loop of them is a problem
  (`Problem.derivedResetLoop`).

One more lint is not `Design.lints`' but the scheduler's
(`Design.scheduleLints`, `Tuna.Opt.Schedule`), which `tuna check
--schedule` reports: items of a schedule whose ports order them in a cycle,
which it breaks at the most urgent of them, and the orders it drops
(`scheduleCycle`).
-/

@[expose] public section

namespace Tuna

/-- Something legal that is often a mistake. Like a `Problem`, each
carries the path of the module it is in, and names. A register's, a
memory's or an extern's lints are its parent's: `path` is the parent's and
the name its instance name. `caller` is the name of a rule or method.
Registers and memories have lints of their own rather than one with a
kind, so that each says in its name what it is about. -/
inductive Lint where
  /-- `caller`, on the clock `toClock`, calls value method `meth` of
  instance `inst`, which is on `fromClock`: the value crosses from one
  clock domain to another. -/
  | clockCrossing (path : List String) (caller : String) (inst meth : String)
      (fromClock toClock : String)
  /-- `rule` makes no action call, so firing it changes nothing. -/
  | ruleWithoutEffect (path : List String) (rule : String)
  /-- Nothing writes the register `reg`: it keeps its initial value. -/
  | registerNeverWritten (path : List String) (reg : String)
  /-- Nothing reads the register `reg`: its value is never used. -/
  | registerNeverRead (path : List String) (reg : String)
  /-- Nothing writes the memory `mem`: it keeps its initial contents. -/
  | memoryNeverWritten (path : List String) (mem : String)
  /-- Nothing reads the memory `mem`: its contents are never used. -/
  | memoryNeverRead (path : List String) (mem : String)
  /-- The schedule of `clock` of a module that is not the top one has
  `value` or `action` items, which only the top module's schedule runs. -/
  | methodItemsIgnored (path : List String) (clock : String)
  /-- The extern `inst` offers no method, so nothing can use it. -/
  | externWithoutMethods (path : List String) (inst : String)
  /-- The condition of the derived reset `reset` may fail (it has an
  `abort`, or calls a value method of a sub-module that may): when it does,
  the reset is not asserted. -/
  | derivedResetMayFail (path : List String) (reset : String)
  /-- The schedule of `clock` has the items `items`, which the ports they
  use order in a cycle (`Opt.schedule`): each must come before another for
  it not to abort it. The scheduler breaks the cycle as Bluespec does, by
  urgency: the most urgent item, the earliest written, goes first, and
  `items` are in the order it chose. Each item of `dropped`, with the
  instances whose ports ask for it, should come before that first one: those
  are the orders dropped, the links on which the two may abort each other
  (where a designer puts a FIFO that takes either order). -/
  | scheduleCycle (path : List String) (clock : String) (items : List String)
      (dropped : List (String × List String))
  deriving DecidableEq, Repr

namespace Lint

/-- A lint as one line, starting with the path of its module. -/
def format : Lint → Std.Format
  | clockCrossing p caller inst meth fromClock toClock =>
    s!"{formatPath p}: {caller}, on {toClock}, reads {inst}.{meth}, on {fromClock}"
  | ruleWithoutEffect p rule =>
    s!"{formatPath p}: rule {rule} calls no action method"
  | registerNeverWritten p reg =>
    s!"{formatPath p}: register {reg} is never written"
  | registerNeverRead p reg =>
    s!"{formatPath p}: register {reg} is never read"
  | memoryNeverWritten p mem =>
    s!"{formatPath p}: memory {mem} is never written"
  | memoryNeverRead p mem =>
    s!"{formatPath p}: memory {mem} is never read"
  | methodItemsIgnored p clock =>
    s!"{formatPath p}: the schedule of {clock} has method items, which only the top runs"
  | externWithoutMethods p inst =>
    s!"{formatPath p}: extern {inst} has no methods"
  | derivedResetMayFail p reset =>
    s!"{formatPath p}: the condition of the derived reset {reset} may fail, and then reads " ++
      "as not asserted"
  | scheduleCycle p clock items dropped =>
    s!"{formatPath p}: the schedule of {clock} breaks the cycle {", ".intercalate items} " ++
      s!"at its most urgent item, {items.headD ""}, dropping the orders before it of " ++
      "; ".intercalate (dropped.map fun (x, through) => s!"{x} through {", ".intercalate through}")

instance : Std.ToFormat Lint := ⟨format⟩

/-- What the lint is about, as a flattening names it: its kind and the
item it names, its path folded into the item's name by dots (`k` and `y`
make `k.y`, the flattening's name of the register `y` of the instance
`k`); the method items of a schedule are about the module. So a lint of a
design and one of its flattening with the same key say the same thing of
the same item. Clock crossings share one key: a crossing of a flattening,
a caller on one clock reading through inlined value methods a leaf's on
another, has a link along its chain of calls in the tree whose two ends
are on different clocks (clocks equal in a module are equal through its
bindings), and the tree reports that link, so a flattening has no
crossing the tree has not reported, though it names it by another caller
or callee. -/
def key : Lint → String × String
  | clockCrossing .. => ("clockCrossing", "")
  | ruleWithoutEffect p rule => ("ruleWithoutEffect", ".".intercalate (p ++ [rule]))
  | registerNeverWritten p reg => ("registerNeverWritten", ".".intercalate (p ++ [reg]))
  | registerNeverRead p reg => ("registerNeverRead", ".".intercalate (p ++ [reg]))
  | memoryNeverWritten p mem => ("memoryNeverWritten", ".".intercalate (p ++ [mem]))
  | memoryNeverRead p mem => ("memoryNeverRead", ".".intercalate (p ++ [mem]))
  | methodItemsIgnored p _ => ("methodItemsIgnored", ".".intercalate p)
  | externWithoutMethods p inst => ("externWithoutMethods", ".".intercalate (p ++ [inst]))
  | derivedResetMayFail p reset => ("derivedResetMayFail", ".".intercalate (p ++ [reset]))
  | scheduleCycle p clock items _ =>
    ("scheduleCycle", ".".intercalate p ++ "@" ++ clock ++ ":" ++ ",".intercalate items)

end Lint

namespace Lints

variable {S : Scope}

/-- The value calls of `a`, the body of the rule or method `caller` on
`clock` in the module at `path`, whose instances are connected by
`binds`, that are on another clock as the module sees it (the callee's
method clock through its binding), each distinct (instance, method)
once. -/
def crossings {Γ : Ctx} {τ : Ty} (path : List String) (binds : Fin S.length → Binding)
    (caller clock : String) (a : Action S Γ τ) : List Lint :=
  a.valueCalls.eraseDups.flatMap fun (i, m) =>
    match S[i].2.values[m]? with
    | some sig =>
      let c := (binds i).clock sig.clock
      if c = clock then [] else [.clockCrossing path caller S[i].1 sig.name c clock]
    | none => []

/-- The lints of a rule of the module at `path`, whose instances are
connected by `binds`. -/
def rule (path : List String) (binds : Fin S.length → Binding) (r : Rule S) : List Lint :=
  crossings path binds r.name r.clock r.body ++
    if r.body.hasActionCall then [] else [.ruleWithoutEffect path r.name]

/-- The lints of child `j` of a node at `path` as an instance, given the
calls its parent's bodies make (`Body.calls`): a register's or a memory's
reads and writes, an extern's methods. A reset level has none: it is there
because the module reads it. -/
def child (path : List String) (name : String) (j : Fin S.length)
    (called : List (Fin S.length × Nat) × List (Fin S.length × Nat)) :
    {I : Interface} → Module I → List Lint
  | _, .reg _ =>
    (if called.2.any (·.1 == j) then [] else [.registerNeverWritten path name]) ++
      (if called.1.any (·.1 == j) then [] else [.registerNeverRead path name])
  | _, .mem _ =>
    (if called.2.any (·.1 == j) then [] else [.memoryNeverWritten path name]) ++
      (if called.1.any (·.1 == j) then [] else [.memoryNeverRead path name])
  | _, .extern _ I _ =>
    if I.values.isEmpty && I.actions.isEmpty then [.externWithoutMethods path name] else []
  | _, .rst _ _ => []
  | _, .node _ _ => []

/-- The lints of the derived reset `d` of a node over `children` at
`path`, whose instances are connected by `binds`: its condition's clock
crossings, and whether it may fail. A cascade, an asynchronous derived
reset whose condition reads what another one resets, is no lint: a settle
makes as many passes as it takes (`Design.settleAll`), and a loop of them
is a problem (`Problem.derivedResetLoop`). -/
def derived (path : List String) (body : Body S) (children : (j : Fin S.length) → Module S[j].2)
    (d : DerivedReset S) : List Lint :=
  crossings path body.binds d.name d.clock d.cond ++
    (if d.cond.hasAbort || d.cond.valueCalls.any (fun (j, k) => (children j).valueMayFail k)
     then [.derivedResetMayFail path d.name] else [])

/-- Whether a schedule item is a `value` or `action` item. -/
def isMethodItem {I : Interface} {n : Nat} : SchedItem S I n → Bool
  | .value _ | .action _ => true
  | .rule _ | .inst _ => false

end Lints

namespace Module

/-- The lints of the module tree at `path` in the design `D`, in
pre-order: a node's own, then its children's in scope order. A node's own
are those of its rules, its value methods, its action methods, its
children as instances, its derived resets, and, below the top, its
schedules (its clock ports in order), in that order. -/
def lints (D : Design) : {I : Interface} → List String → Module I → List Lint
  | _, _, reg _ => []
  | _, _, mem _ => []
  | _, _, extern _ _ _ => []
  | _, _, rst _ _ => []
  | _, path, @node S body children =>
    let called := body.calls
    body.rules.flatMap (Lints.rule path body.binds) ++
      (List.finRange body.iface.values.length).flatMap (fun m =>
        let sig := body.iface.values[m]
        Lints.crossings path body.binds sig.name sig.clock (body.values m)) ++
      (List.finRange body.iface.actions.length).flatMap (fun m =>
        let sig := body.iface.actions[m]
        Lints.crossings path body.binds sig.name sig.clock (body.actions m)) ++
      (List.finRange S.length).flatMap (fun j => Lints.child path S[j].1 j called (children j)) ++
      body.derived.flatMap (Lints.derived path body children) ++
      (if path.isEmpty then []
       else body.iface.clocks.eraseDups.flatMap fun c =>
         if (body.schedule c).any Lints.isMethodItem then [.methodItemsIgnored path c] else []) ++
      (List.finRange S.length).flatMap fun j => (children j).lints D (path ++ [S[j].1])

end Module

/-- Every lint of the design, in pre-order of the module tree
(`Module.lints`). The top module is no instance of anything, so a top
module that is a register, a memory, an extern or a reset level has none. -/
def Design.lints (D : Design) : List Lint := D.top.lints D []

end Tuna
