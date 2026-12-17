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
predicate selects. `Rule.footprint` is the instances a rule calls, so two
rules with disjoint footprints commute in a schedule.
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

end Action

/-! ## Rules -/

namespace Rule

variable {S : Scope}

/-- The instances a rule calls: everything it reads or writes. -/
def footprint (r : Rule S) : List (Fin S.length) := r.body.instances

/-- Whether two rules call no instance in common, so that neither can see
or hinder what the other does within a cycle: they commute in a
schedule (`Tuna.Proofs.Equiv`). -/
def Disjoint (r₁ r₂ : Rule S) : Bool :=
  r₁.footprint.all fun j => !r₂.footprint.contains j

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
