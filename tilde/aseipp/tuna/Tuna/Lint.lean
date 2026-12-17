-- SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
-- SPDX-License-Identifier: Apache-2.0

module

public import Tuna.WellFormed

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
  at. One read by nothing is not observable either: the environment sees
  a design only through its top module's methods;
- `value` and `action` schedule items below the top module, which the
  cycle semantics ignores (`methodItemsIgnored`);
- an extern without methods, which nothing can call (`externWithoutMethods`).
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

instance : Std.ToFormat Lint := ⟨format⟩

end Lint

namespace Lints

variable {S : Scope}

/-- The value calls of `a`, the body of the rule or method `caller` on
`clock` in the module at `path`, that are on another clock, each distinct
(instance, method) once. -/
def crossings {Γ : Ctx} {τ : Ty} (path : List String) (caller clock : String)
    (a : Action S Γ τ) : List Lint :=
  a.valueCalls.eraseDups.flatMap fun (i, m) =>
    match S[i].2.values[m]? with
    | some sig =>
      if sig.clock = clock then [] else [.clockCrossing path caller S[i].1 sig.name sig.clock clock]
    | none => []

/-- The lints of a rule of the module at `path`. -/
def rule (path : List String) (r : Rule S) : List Lint :=
  crossings path r.name r.clock r.body ++
    if r.body.hasActionCall then [] else [.ruleWithoutEffect path r.name]

/-- Every value call and every action call made by a body's rules and
method bodies, as (instance, method position). -/
def calls (body : Body S) : List (Fin S.length × Nat) × List (Fin S.length × Nat) :=
  let values := List.finRange body.iface.values.length
  let actions := List.finRange body.iface.actions.length
  (body.rules.flatMap (·.body.valueCalls) ++ values.flatMap (body.values · |>.valueCalls) ++
      actions.flatMap (body.actions · |>.valueCalls),
    body.rules.flatMap (·.body.actionCalls) ++ values.flatMap (body.values · |>.actionCalls) ++
      actions.flatMap (body.actions · |>.actionCalls))

/-- The lints of child `j` of a node at `path` as an instance, given the
calls its parent's bodies make (`calls`): a register's or a memory's
reads and writes, an extern's methods. -/
def child (path : List String) (name : String) (j : Fin S.length)
    (called : List (Fin S.length × Nat) × List (Fin S.length × Nat)) :
    {I : Interface} → Module I → List Lint
  | _, .reg _ =>
    (if called.2.any (·.1 == j) then [] else [.registerNeverWritten path name]) ++
      (if called.1.any (·.1 == j) then [] else [.registerNeverRead path name])
  | _, .mem _ =>
    (if called.2.any (·.1 == j) then [] else [.memoryNeverWritten path name]) ++
      (if called.1.any (·.1 == j) then [] else [.memoryNeverRead path name])
  | _, .extern _ I =>
    if I.values.isEmpty && I.actions.isEmpty then [.externWithoutMethods path name] else []
  | _, .node _ _ => []

/-- Whether a schedule item is a `value` or `action` item. -/
def isMethodItem {I : Interface} {n : Nat} : SchedItem S I n → Bool
  | .value _ | .action _ => true
  | .rule _ | .inst _ => false

end Lints

namespace Module

/-- The lints of the module tree at `path` in the design `D`, in
pre-order: a node's own, then its children's in scope order. A node's own
are those of its rules, its value methods, its action methods, its
children as instances, and, below the top, its schedules (declared
clocks in order), in that order. -/
def lints (D : Design) : {I : Interface} → List String → Module I → List Lint
  | _, _, reg _ => []
  | _, _, mem _ => []
  | _, _, extern _ _ => []
  | _, path, @node S body children =>
    let called := Lints.calls body
    body.rules.flatMap (Lints.rule path) ++
      (List.finRange body.iface.values.length).flatMap (fun m =>
        let sig := body.iface.values[m]
        Lints.crossings path sig.name sig.clock (body.values m)) ++
      (List.finRange body.iface.actions.length).flatMap (fun m =>
        let sig := body.iface.actions[m]
        Lints.crossings path sig.name sig.clock (body.actions m)) ++
      (List.finRange S.length).flatMap (fun j => Lints.child path S[j].1 j called (children j)) ++
      (if path.isEmpty then []
       else D.clocks.eraseDups.flatMap fun c =>
         if (body.schedule c).any Lints.isMethodItem then [.methodItemsIgnored path c] else []) ++
      (List.finRange S.length).flatMap fun j => (children j).lints D (path ++ [S[j].1])

end Module

/-- Every lint of the design, in pre-order of the module tree
(`Module.lints`). The top module is no instance of anything, so a top
module that is a register, a memory or an extern has none. -/
def Design.lints (D : Design) : List Lint := D.top.lints D []

end Tuna
