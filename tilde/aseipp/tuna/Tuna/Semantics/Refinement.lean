-- SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
-- SPDX-License-Identifier: Apache-2.0

module

public import Tuna.Semantics.Kernel

/-!
# Refinement: the definitions

What Fjfj's notion of correctness (Fjfj §6) is about: rule steps of a
denotation (`Denot.Steps`), simulations (`Denot.Simulation`), refinement
(`Denot.Refines`), the interactions of a trace and the behaviours that
produce them (`Denot.Behavior`), and the relation between the action
results of two bodies' children (`Body.WrittenRel`). The theorems about
them are in `Tuna.Proofs.Refinement`.
-/

@[expose] public section

namespace Tuna

/-! ## Definitions

They come before every theorem, and take their implicit arguments as
binders of their own: a public definition must not reuse an auxiliary
proof that Lean abstracted while elaborating a (private) proof body. -/

namespace Denot

/-- Zero or more rule steps of `d`: rules of `d.rules` that succeed, one
after the other. -/
inductive Steps {I : Interface} (d : Denot I) : d.State → d.State → Prop
  | refl (s : d.State) : Steps d s s
  | step {s t u : d.State} {name : String} {f : d.State → Except Failure d.State} :
      (name, f) ∈ d.rules → f s = .ok t → Steps d t u → Steps d s u

/-- `φ` is a simulation of `impl` by `spec` (Fjfj §6, "module
simulation"): related states agree on value methods, and every step of
`impl` (a rule or an action method) is matched by `spec` up to rule steps
of `spec`, which may be none. A reset of either is matched by the same
reset of the other, and so is setting the level of a reset. -/
structure Simulation {I : Interface} (impl spec : Denot I) (φ : impl.State → spec.State → Prop) :
    Prop where
  init : φ impl.init spec.init
  value : ∀ s₁ s₂ m arg v, φ s₁ s₂ → impl.value m s₁ arg = .ok v → spec.value m s₂ arg = .ok v
  rule : ∀ s₁ s₂ name f s₁', φ s₁ s₂ → (name, f) ∈ impl.rules → f s₁ = .ok s₁' →
    ∃ s₂', spec.Steps s₂ s₂' ∧ φ s₁' s₂'
  action : ∀ s₁ s₂ m arg s₁', φ s₁ s₂ → impl.action m s₁ arg = .ok s₁' →
    ∃ s₂' s₂'', spec.action m s₂ arg = .ok s₂' ∧ spec.Steps s₂' s₂'' ∧ φ s₁' s₂''
  reset : ∀ s₁ s₂ rs, φ s₁ s₂ → φ (impl.reset rs s₁) (spec.reset rs s₂)
  level : ∀ s₁ s₂ rs b, φ s₁ s₂ → φ (impl.level rs b s₁) (spec.level rs b s₂)

/-- `impl` refines `spec` (Fjfj's `impl ⊑ spec`): some relation between
their states is a simulation. -/
def Refines {I : Interface} (impl spec : Denot I) : Prop :=
  ∃ φ : impl.State → spec.State → Prop, Simulation impl spec φ

/-- What the environment can do with an instance, and see of it: call an
action method, call a value method and see its result, assert a reset, or
set the level of a reset. -/
inductive Interaction (I : Interface) where
  | action (m : Fin I.actions.length) (arg : I.actions[m].arg.denote)
  | value (m : Fin I.values.length) (arg : I.values[m].arg.denote) (ret : I.values[m].ret.denote)
  | reset (rs : String → Bool)
  | level (rs : String → Bool) (b : Bool)

/-- `d.Behavior l s e`: the interactions `l` happen in order from the state
`s`, with rules of `d` interleaved, ending in the state `e` (Fjfj §6.3,
with resets and levels). -/
inductive Behavior {I : Interface} (d : Denot I) : List (Interaction I) → d.State → d.State → Prop
  | nil {s s' : d.State} : d.Steps s s' → Behavior d [] s s'
  | action {s s₁ s₂ e : d.State} {l : List (Interaction I)} {m : Fin I.actions.length}
      {arg : I.actions[m].arg.denote} :
      d.Steps s s₁ → d.action m s₁ arg = .ok s₂ → Behavior d l s₂ e →
      Behavior d (.action m arg :: l) s e
  | value {s s₁ e : d.State} {l : List (Interaction I)} {m : Fin I.values.length}
      {arg : I.values[m].arg.denote} {ret : I.values[m].ret.denote} :
      d.Steps s s₁ → d.value m s₁ arg = .ok ret → Behavior d l s₁ e →
      Behavior d (.value m arg ret :: l) s e
  | reset {s s₁ e : d.State} {l : List (Interaction I)} {rs : String → Bool} :
      d.Steps s s₁ → Behavior d l (d.reset rs s₁) e → Behavior d (.reset rs :: l) s e
  | level {s s₁ e : d.State} {l : List (Interaction I)} {rs : String → Bool} {b : Bool} :
      d.Steps s s₁ → Behavior d l (d.level rs b s₁) e → Behavior d (.level rs b :: l) s e

end Denot

namespace Body

/-- How the α of an invocation over the implementations relates to the α
of the same invocation over the specifications, given the children's
relations `φ`: the same children received an action call, and each
specification's result is related to the implementation's after some rule
steps of the specification. -/
def WrittenRel {S : Scope} {subs₁ subs₂ : (j : Fin S.length) → Denot S[j].2}
    (φ : (j : Fin S.length) → (subs₁ j).State → (subs₂ j).State → Prop) (α₁ : Written subs₁)
    (α₂ : Written subs₂) : Prop :=
  ∀ j, (α₁ j = none ↔ α₂ j = none) ∧
    ∀ t₁ t₂, α₁ j = some t₁ → α₂ j = some t₂ → ∃ t₂', (subs₂ j).Steps t₂ t₂' ∧ φ j t₁ t₂'

end Body

end Tuna
