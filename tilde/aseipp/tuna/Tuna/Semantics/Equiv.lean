-- SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
-- SPDX-License-Identifier: Apache-2.0

module

public import Tuna.Semantics.Cycle
public import Tuna.Semantics.Refinement

/-!
# What an optimization preserves

The relations an optimization (`Tuna.Opt`) is proved to preserve, in
`Mode.fjfj`, the mode the backends implement ("Optimizations" in
`notes/design.md`). From the inside out:

- two actions are equivalent (`Action.CycleEquiv`, `Action.EvalEquiv`,
  both in `Action.Equiv`) when they run the same in a cycle and in the
  kernel, against any children, from any state, log and environment:
  both fail, or both succeed with the same value, the same log and the
  same α;
- two bodies over the same children are equivalent when their methods
  run the same within a cycle and their schedules leave the same log and
  the same results for the environment (`Body.TickEquiv`), and when their
  kernel denotations refine each other (`Body.KernelEquiv`);
- two items of a schedule commute when running them in either order
  leaves the same log and results, and reports the same rules in either
  order (`Body.ItemsCommute`, `Fired.Perm`), which is what lets a
  schedule be reordered.

Failures are compared up to their reasons (`Agree`), as the flattening
theorems do. Which rules fired is compared separately (`Body.SameFired`):
an optimization that drops or renames rules changes the names a tick
reports without changing what the design does, and one that reorders
them changes their order only (`Body.PermFired`). The theorems are in
`Tuna.Proofs.Equiv`: each relation is a congruence for the contexts
above it, up to a tick of the design.
-/

@[expose] public section

namespace Tuna

/-! ## Actions -/

namespace Action

variable {S : Scope} {Γ : Ctx} {τ : Ty}

/-- `a'` runs as `a` does within a cycle (`Mode.fjfj`): for every
children, invokers of theirs, state and logs of the cycle, environment and
calls so far, both fail, or both succeed with the same value, the same
log of the rule and the same α. β is left out: `Mode.fjfj` records it
and never reads it, so two actions that make the same calls in a
different order, or one of them twice, still agree. -/
def CycleEquiv (a a' : Action S Γ τ) : Prop :=
  ∀ (O : Oracle) (children : (j : Fin S.length) → Module S[j].2)
    (inv : (j : Fin S.length) → Invoker O (children j)) (R : Body.ChildState O children)
    (L : Body.ChildLog children) (ρ : Env Γ) (ℓ : Body.ChildLog children)
    (α : List (Fin S.length)) (β : List (Fin S.length × Nat)),
    Agree (fun r r' => r.1 = r'.1 ∧ r.2.1 = r'.2.1 ∧ r.2.2.1 = r'.2.2.1)
      (Body.cycleEval .fjfj inv R L a ρ ℓ α β) (Body.cycleEval .fjfj inv R L a' ρ ℓ α β)

/-- `a'` runs as `a` does in the kernel (`Mode.fjfj`): for every children's
denotations, state, environment and calls so far, both fail, or both
succeed with the same value and the same α. -/
def EvalEquiv (a a' : Action S Γ τ) : Prop :=
  ∀ (subs : (j : Fin S.length) → Denot S[j].2) (s : Body.State subs) (ρ : Env Γ)
    (α : Body.Written subs) (β : Body.Called S),
    Agree (fun r r' => r.1 = r'.1 ∧ r.2.1 = r'.2.1)
      (Body.eval .fjfj subs s a ρ α β) (Body.eval .fjfj subs s a' ρ α β)

/-- `a'` runs as `a` does, in a cycle and in the kernel. -/
def Equiv (a a' : Action S Γ τ) : Prop := EvalEquiv a a' ∧ CycleEquiv a a'

end Action

/-! ## Rules reported -/

/-- `f'` reports the rules `f` does, in any order: the same rules fired,
and the same failed, the failures told apart by the rules' names only,
since a rule that fails after another fired may fail for another reason
than before it. What a reordered schedule keeps of the rules it runs
(`Body.PermFired`). -/
def Fired.Perm (f f' : Fired) : Prop :=
  f.fired.Perm f'.fired ∧ (f.failed.map (·.1)).Perm (f'.failed.map (·.1))

/-! ## Nodes

What `Module.runSchedule` gives `Body.runItem` at a node: its children's
invokers and the runs of their schedules, named so that the theorems can
talk about one item of a schedule. -/

namespace Module

variable {S : Scope}

/-- The invokers of a node's children within a cycle, by their names in
the scope. -/
def childInvokers (mode : Mode) (O : Oracle) (cs : (j : Fin S.length) → Module S[j].2) :
    (j : Fin S.length) → Invoker O (cs j) :=
  fun j => invoker mode O S[j].1 (cs j)

/-- What running child `j`'s schedules for clock `c` does, as an `inst`
item of its parent at `path` runs it, the parent's bindings being
`binds`: the schedules of the child's clock ports bound to `c`
(`Binding.ticking`, `runTicking`), the child's log afterwards and the
rules it ran. -/
def childRun (mode : Mode) (O : Oracle) (c : String) (binds : Fin S.length → Binding)
    (cs : (j : Fin S.length) → Module S[j].2) (path : List String) :
    (j : Fin S.length) → (cs j).State O → (cs j).Log → (cs j).Log × Fired :=
  fun j Rj Lj => (cs j).runTicking mode O ((binds j).ticking S[j].2 c) (path ++ [S[j].1]) Rj Lj

end Module

namespace Action

variable {S : Scope} {Γ : Ctx} {τ : Ty}

/-- `a'` runs as `a` does within a cycle over the children `cs`, with
their own invokers (`Module.childInvokers`): `CycleEquiv` at one set of
children, which is all a body's tick looks at (`Body.TickEquiv`). A
rewrite that is sound only over some children, such as leaf children
(`Opt.assumeConds`), is this and not `CycleEquiv`. -/
def CycleEquivOn (O : Oracle) (cs : (j : Fin S.length) → Module S[j].2) (a a' : Action S Γ τ) :
    Prop :=
  ∀ (R : Body.ChildState O cs) (L : Body.ChildLog cs) (ρ : Env Γ) (ℓ : Body.ChildLog cs)
    (α : List (Fin S.length)) (β : List (Fin S.length × Nat)),
    Agree (fun r r' => r.1 = r'.1 ∧ r.2.1 = r'.2.1 ∧ r.2.2.1 = r'.2.2.1)
      (Body.cycleEval .fjfj (Module.childInvokers .fjfj O cs) R L a ρ ℓ α β)
      (Body.cycleEval .fjfj (Module.childInvokers .fjfj O cs) R L a' ρ ℓ α β)

end Action

/-! ## Bodies over the same children -/

namespace Body

variable {S : Scope} {I : Interface}

/-- Over the children `cs`, the parts `p'` tick as `p` does
(`Mode.fjfj`): they connect the children's ports alike and have the same
derived resets, so that a commit, a settle and a reset reach the children
alike; their value and action methods run
the same within a cycle (both fail, or both succeed with the same log and
result), and their schedule of every clock, run as the top module's or as
an `inst` item at any path, leaves the same log and the same results for
the environment, failures told apart only up to their reasons. The rules
run are not compared (`SameFired`). -/
structure TickEquiv (O : Oracle) (cs : (j : Fin S.length) → Module S[j].2)
    (p p' : Parts S I) : Prop where
  binds : p'.binds = p.binds
  value : ∀ (m : Fin I.values.length) (arg : I.values[m].arg.denote) (R : ChildState O cs)
      (L ℓ : ChildLog cs),
    Agree Eq ((ofParts I p).cycleValue .fjfj (Module.childInvokers .fjfj O cs) m arg R L ℓ)
      ((ofParts I p').cycleValue .fjfj (Module.childInvokers .fjfj O cs) m arg R L ℓ)
  action : ∀ (m : Fin I.actions.length) (arg : I.actions[m].arg.denote) (R : ChildState O cs)
      (L ℓ : ChildLog cs),
    Agree Eq ((ofParts I p).cycleAction .fjfj (Module.childInvokers .fjfj O cs) m arg R L ℓ)
      ((ofParts I p').cycleAction .fjfj (Module.childInvokers .fjfj O cs) m arg R L ℓ)
  schedule : ∀ (c : String) (env : Option (TickEnv I)) (path : List String)
      (R : ChildState O cs) (L : ChildLog cs),
    ((Module.node (ofParts I p) cs).runSchedule .fjfj O c env path R L).1 =
        ((Module.node (ofParts I p') cs).runSchedule .fjfj O c env path R L).1 ∧
      ((Module.node (ofParts I p) cs).runSchedule .fjfj O c env path R L).2.1.forget =
        ((Module.node (ofParts I p') cs).runSchedule .fjfj O c env path R L).2.1.forget
  derived : p'.derived = p.derived

/-- Over the children `cs`, `p` and `p'` connect the children's ports
alike and have the same derived resets, so that the levels a tick sets
reach the children alike, and their
schedules run the same rules, in the same order, the failures told apart
only up to their reasons: what `TickEquiv` leaves out, for an
optimization that keeps every rule under its name. -/
def SameFired (O : Oracle) (cs : (j : Fin S.length) → Module S[j].2) (p p' : Parts S I) :
    Prop :=
  (p'.binds = p.binds ∧ p'.derived = p.derived) ∧
  ∀ (c : String) (env : Option (TickEnv I)) (path : List String) (R : ChildState O cs)
    (L : ChildLog cs),
    ((Module.node (ofParts I p) cs).runSchedule .fjfj O c env path R L).2.2.forget =
      ((Module.node (ofParts I p') cs).runSchedule .fjfj O c env path R L).2.2.forget

/-- Over the children `cs`, the schedules of `p` and `p'` run the same
rules, in any order (`Fired.Perm`): the same rules fire, and the same
fail, the failures told apart by name only. What a reordering keeps of
the rules run (`Tuna.Proofs.Reorder`). -/
def PermFired (O : Oracle) (cs : (j : Fin S.length) → Module S[j].2) (p p' : Parts S I) :
    Prop :=
  ∀ (c : String) (env : Option (TickEnv I)) (path : List String) (R : ChildState O cs)
    (L : ChildLog cs),
    ((Module.node (ofParts I p) cs).runSchedule .fjfj O c env path R L).2.2.Perm
      ((Module.node (ofParts I p') cs).runSchedule .fjfj O c env path R L).2.2

/-- Over the children's denotations `subs`, the parts `p` and `p'` mean
the same to the kernel: each refines the other. -/
def KernelEquiv (subs : (j : Fin S.length) → Denot S[j].2) (p p' : Parts S I) : Prop :=
  ((ofParts I p').denot .fjfj subs).Refines ((ofParts I p).denot .fjfj subs) ∧
    ((ofParts I p).denot .fjfj subs).Refines ((ofParts I p').denot .fjfj subs)

/-- Over the children `cs`, `p'` is as good as `p` to both semantics. -/
def Equiv (O : Oracle) (cs : (j : Fin S.length) → Module S[j].2) (p p' : Parts S I) : Prop :=
  TickEquiv O cs p p' ∧ KernelEquiv (fun j => (cs j).denot .fjfj O) p p'

/-! ## Items of a schedule -/

/-- Two items of the schedule of `b` for clock `c`, over the children
`cs`, commute: run one after the other in either order, from any log and
results so far, the cycle's log and the environment's results are the
same, and the rules run differ in order only (`Fired.Perm`). Items that
commute may be swapped in the schedule (`Tuna.Opt`). -/
def ItemsCommute (O : Oracle) (cs : (j : Fin S.length) → Module S[j].2) (b : Body S)
    (c : String) (x y : SchedItem S b.iface b.rules.length) : Prop :=
  ∀ (env : Option (TickEnv b.iface)) (path : List String) (R : ChildState O cs)
    (acc : ChildLog cs × TickOut b.iface × Fired),
    let run := b.runItem .fjfj (Module.childInvokers .fjfj O cs)
      (Module.childRun .fjfj O c b.binds cs path) env path R
    (run y (run x acc)).1 = (run x (run y acc)).1 ∧
      (run y (run x acc)).2.1 = (run x (run y acc)).2.1 ∧
      (run y (run x acc)).2.2.Perm (run x (run y acc)).2.2

/-- Rules `i` and `j` of `b` over `cs` are exclusive: from any log of the
cycle so far, at most one of them can fire, and after one of them fires
the other fails. Exclusive rules commute (`Tuna.Proofs.Equiv`). -/
def Exclusive (O : Oracle) (cs : (j : Fin S.length) → Module S[j].2) (b : Body S)
    (i j : Fin b.rules.length) : Prop :=
  ∀ (R : ChildState O cs) (L : ChildLog cs),
    let inv := Module.childInvokers .fjfj O cs
    let fires := fun (k : Fin b.rules.length) (L : ChildLog cs) =>
      cycleEval .fjfj inv R L b.rules[k].body .nil ChildLog.empty [] []
    ¬ ((fires i L).toOption.isSome ∧ (fires j L).toOption.isSome) ∧
      (∀ r, fires i L = .ok r → (fires j (L.append r.2.1)).toOption.isNone) ∧
      (∀ r, fires j L = .ok r → (fires i (L.append r.2.1)).toOption.isNone)

end Body

/-! ## Denotations -/

/-- Two denotations refine each other. -/
def Denot.Equiv {I : Interface} (d d' : Denot I) : Prop := d.Refines d' ∧ d'.Refines d

end Tuna
