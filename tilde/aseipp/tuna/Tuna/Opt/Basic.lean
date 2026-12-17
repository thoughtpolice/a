-- SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
-- SPDX-License-Identifier: Apache-2.0

module

public import Tuna.IR.Syntax

/-!
# Optimizations: the framework

How a design is rewritten by an optimization, and the pieces every
optimization is made of ("Optimizations" in `notes/design.md`). An
optimization rewrites the top module's body of a flattened design, where
every rule and every inlined method body is in one place, keeping its
interface, scope and children: it is a function on the body's parts
(`BodyOpt`), applied by `Design.applyTop`. Its proof of soundness is a
proof that the parts it returns are equivalent to the ones it was given
(`Tuna.Semantics.Equiv`, `Tuna.Proofs.Opt`).

The pieces: `Action.rewrite` applies a local rewrite at every node of an
action, children first, so that a rewrite that is sound at each node is
sound everywhere (`Tuna.Proofs.Equiv`); `Body.mapActions` applies it to
every rule and method body of the parts; `Body.withRules` replaces the
rules and remaps the schedules' rule items by position, which is how
rules are dropped, added or reordered without breaking the schedules'
indices (`SchedItem.mapRules`); `Body.filterRules` keeps the rules a
predicate selects.

The static conflict analysis, what a scheduler may rely on: `Rule.footprint`
is the instances a rule calls, `Rule.writes` those it calls an action
method of; two rules with disjoint footprints commute in a schedule
(`Rule.Disjoint`), and so do two rules that share instances they both only
read (`Rule.Independent`), and two rules guarded by conditions that can
never both hold (`Rule.ExclusiveGuards`, from `Action.guard?` and
`Action.disjoint`): Bluespec's conflict-free rules (`Rule.ConflictFree`,
`Body.Parts.conflictFree` on the items of a schedule), proved to commute in
`Tuna.Proofs.Reads` and `Tuna.Proofs.Guard` over leaf children
(`Module.LeafChildren`).
-/

@[expose] public section

namespace Tuna

/-! ## Rewriting actions -/

namespace Action

variable {S : Scope}

/-- Applies `f` at every node of the action, children first: the result
of rewriting the children is what `f` sees. A rewrite that returns its
argument wherever it does not apply makes `rewrite f` the identity there,
so one `rewrite` runs a whole family of local rewrites in one pass. -/
def rewrite (f : {Γ : Ctx} → {τ : Ty} → Action S Γ τ → Action S Γ τ) :
    {Γ : Ctx} → {τ : Ty} → Action S Γ τ → Action S Γ τ
  | _, _, const v => f (const v)
  | _, _, var x => f (var x)
  | _, _, abort => f abort
  | _, _, let_ x e body => f (let_ x (rewrite f e) (rewrite f body))
  | _, _, seq a b => f (seq (rewrite f a) (rewrite f b))
  | _, _, ite c t e => f (ite (rewrite f c) (rewrite f t) (rewrite f e))
  | _, _, unop op a => f (unop op (rewrite f a))
  | _, _, binop op a b => f (binop op (rewrite f a) (rewrite f b))
  | _, _, callValue i m arg => f (callValue i m (rewrite f arg))
  | _, _, callAction i m arg => f (callAction i m (rewrite f arg))

/-- The instances the action calls, value or action methods, in
evaluation order, with repetitions. -/
def instances {Γ : Ctx} {τ : Ty} (a : Action S Γ τ) : List (Fin S.length) :=
  (a.valueCalls ++ a.actionCalls).map Prod.fst

/-- The instances the action calls a value method of: what it reads. -/
def reads {Γ : Ctx} {τ : Ty} (a : Action S Γ τ) : List (Fin S.length) :=
  a.valueCalls.map Prod.fst

/-- The instances the action calls an action method of: what it writes.
`instances` is `reads ++ writes`. -/
def writes {Γ : Ctx} {τ : Ty} (a : Action S Γ τ) : List (Fin S.length) :=
  a.actionCalls.map Prod.fst

/-! ### Guards -/

/-- The condition and the body of an action written `if g then body else
abort`: a rule or a method guarded by `when g` in the concrete syntax
(`ifThen` is the other conditional, after which the rule goes on). -/
def guard? {Γ : Ctx} : Action S Γ .unit → Option (Action S Γ .bool × Action S Γ .unit)
  | ite g body abort => some (g, body)
  | _ => none

/-- Whether two conditions can never both hold, by their syntax: one is
the negation of the other, they compare one expression with two different
constants, or one of them is a conjunction with a conjunct that can never
hold with the other. Sound (`Action.disjoint_spec`, `Tuna.Proofs.Guard`),
not complete: `x < 3` and `x > 5` are not told apart. Symmetric by
construction. -/
def disjoint {Γ : Ctx} (g₁ g₂ : Action S Γ .bool) : Bool :=
  (match g₁, g₂ with
    | unop .not a, b => a.beqHet b
    | a, unop .not b => a.beqHet b
    | binop .eq a (const c₁), binop .eq b (const c₂) => a.beqHet b && c₁.toNat != c₂.toNat
    | _, _ => false) ||
  (match g₁ with
    | binop .and a b => disjoint a g₂ || disjoint b g₂
    | _ => false) ||
  (match g₂ with
    | binop .and a b => disjoint g₁ a || disjoint g₁ b
    | _ => false)
termination_by g₁.size + g₂.size
decreasing_by all_goals simp_wf <;> simp only [Action.size] <;> omega

end Action

/-! ## Rules -/

namespace Rule

variable {S : Scope}

/-- The instances a rule calls: everything it reads or writes. -/
def footprint (r : Rule S) : List (Fin S.length) := r.body.instances

/-- The instances a rule calls an action method of: what it writes. -/
def writes (r : Rule S) : List (Fin S.length) := r.body.writes

/-- Whether two rules call no instance in common, so that neither can see
or hinder what the other does within a cycle: they commute in a
schedule (`Tuna.Proofs.Schedule`), whatever the children. -/
def Disjoint (r₁ r₂ : Rule S) : Bool :=
  r₁.footprint.all fun j => !r₂.footprint.contains j

/-- Whether two rules are independent: at every instance, at most one of
them makes a call, or neither calls an action method. Over leaf children a
read leaves what another read returns, and whether a write may happen, as
they were, and the two rules' logs append in either order, so each runs as
it would have without the other: they commute in a schedule
(`Tuna.Proofs.Reads`). Disjoint rules are independent. -/
def Independent (r₁ r₂ : Rule S) : Bool :=
  r₁.footprint.all fun j =>
    !r₂.footprint.contains j || (!r₁.writes.contains j && !r₂.writes.contains j)

/-- Whether two rules are guarded (`Action.guard?`) by conditions that read
only and can never both hold (`Action.disjoint`): over leaf children at
most one of them fires from any log, and after it fires the other's
condition fails or is false, so they are exclusive (`Body.Exclusive`,
`Tuna.Proofs.Guard`) and commute in a schedule. -/
def ExclusiveGuards (r₁ r₂ : Rule S) : Bool :=
  match r₁.body.guard?, r₂.body.guard? with
  | some (g₁, _), some (g₂, _) => !g₁.hasActionCall && !g₂.hasActionCall && g₁.disjoint g₂
  | _, _ => false

/-- Bluespec's conflict-free rules: independent, or with exclusive guards.
Over leaf children they commute in a schedule, so a scheduler may put them
in either order (`Opt.reorder`). -/
def ConflictFree (r₁ r₂ : Rule S) : Bool := r₁.Independent r₂ || r₁.ExclusiveGuards r₂

end Rule

/-! ## Schedules and rules -/

namespace SchedItem

variable {S : Scope} {I : Interface}

/-- The rule items for the positions `ks` among `n` rules; a position
past the end gives none, so a remap needs no proof of its bounds. -/
def rulesAt (n : Nat) (ks : List Nat) : List (SchedItem S I n) :=
  ks.filterMap fun k => if h : k < n then some (.rule ⟨k, h⟩) else none

/-- The item with its rule remapped: rule `i` becomes the rules at the
positions `f i` among `n'` rules (none to drop it, several to split it),
every other item stays. -/
def mapRules {n : Nat} (n' : Nat) (f : Fin n → List Nat) :
    SchedItem S I n → List (SchedItem S I n')
  | rule i => rulesAt n' (f i)
  | inst j => [inst j]
  | value m => [value m]
  | action m => [action m]

end SchedItem

namespace Body.Parts

variable {S : Scope} {I : Interface}

/-- The parts with the rules `rules'`, every schedule's rule items
remapped by `f`: rule `i` of `p` is the rules at positions `f i` of
`rules'`. -/
def withRules (p : Parts S I) (rules' : List (Rule S)) (f : Fin p.rules.length → List Nat) :
    Parts S I :=
  { p with
    rules := rules'
    schedule := fun c => (p.schedule c).flatMap (SchedItem.mapRules rules'.length f) }

/-- The parts with every rule's body and every method body rewritten by
`f`; the rules keep their names, clocks and positions. -/
def mapActions (f : {Γ : Ctx} → {τ : Ty} → Action S Γ τ → Action S Γ τ) (p : Parts S I) :
    Parts S I :=
  let q := p.withRules (p.rules.map fun r => { r with body := f r.body }) fun i => [i.val]
  { q with values := fun m => f (q.values m), actions := fun m => f (q.actions m) }

/-- The parts with only the rules `keep` selects, in their order, every
schedule's items of the others dropped: rule `i` becomes the rule at the
position of `i` among those kept. -/
def filterRules (p : Parts S I) (keep : Fin p.rules.length → Bool) : Parts S I :=
  p.withRules ((List.finRange p.rules.length).filterMap fun i => if keep i then some p.rules[i] else none)
    fun i => if keep i then [((List.finRange p.rules.length).take i.val).countP keep] else []

/-- Whether two items of a schedule of the parts are known to commute: both
are rules, and conflict-free (`Rule.ConflictFree`). The environment's calls
and the sub-instances' schedules are not analysed. -/
def conflictFree (p : Parts S I) : SchedItem S I p.rules.length → SchedItem S I p.rules.length →
    Bool
  | .rule i, .rule j => p.rules[i].ConflictFree p.rules[j]
  | _, _ => false

end Body.Parts

/-! ## Optimizations -/

/-- An optimization of a body: a function on its parts, for every scope
and interface. -/
def BodyOpt : Type := {S : Scope} → {I : Interface} → Body.Parts S I → Body.Parts S I

namespace BodyOpt

/-- The identity. -/
def id : BodyOpt := fun p => p

/-- `o₁` then `o₂`. -/
def comp (o₁ o₂ : BodyOpt) : BodyOpt := fun p => o₂ (o₁ p)

/-- The optimization changes the schedules of the parts only: what the
kernel never looks at. -/
def ScheduleOnly (o : BodyOpt) : Prop :=
  ∀ {S : Scope} {I : Interface} (p : Body.Parts S I), ∃ sch, o p = { p with schedule := sch }

end BodyOpt

/-- The body with its parts optimized. Its interface is the body's by
definition. -/
def Body.apply {S : Scope} (o : BodyOpt) (b : Body S) : Body S := Body.ofParts b.iface (o b.parts)

/-- The module with the body of its top node optimized; a register, a
memory or an extern is left alone. -/
def Module.applyTop (o : BodyOpt) : {I : Interface} → Module I → Module I
  | _, .reg r => .reg r
  | _, .mem m => .mem m
  | _, .extern e I args => .extern e I args
  | _, .node b cs => .node (b.apply o) cs

/-- The design with the body of its top module optimized. Flatten first:
an optimization sees the top module's own rules and method bodies only,
and in a flattened design those are all of them. -/
def Design.applyTop (o : BodyOpt) (D : Design) : Design := { D with top := D.top.applyTop o }

end Tuna
