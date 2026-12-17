-- SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
-- SPDX-License-Identifier: Apache-2.0

module

public import Tuna.Kernel

/-!
# Refinement

Fjfj's notion of correctness (Fjfj §6): a denotation `impl` refines a
denotation `spec` of the same interface (`Denot.Refines`) when some
relation `φ` between their states is a simulation (`Denot.Simulation`):
the initial states are related, every value method returns in `spec`
what it returns in `impl`, every rule step of `impl` is matched by zero
or more rule steps of `spec` (stuttering), every action method that
succeeds in `impl` succeeds in `spec`, followed by rule steps of `spec`
that catch up with it, and resets preserve the relation, since Tuna's
denotations have them.

Refinement is a preorder (`Denot.Refines.refl`, `Denot.Refines.trans`)
and a congruence for module bodies (`Body.denot_refines`, Fjfj Theorem
6.2): replacing the denotations of a body's sub-instances by ones they
refine refines the body. The simulation of the body is the children's,
pointwise (`Body.denot_simulation`). The key lemma is `Body.eval_sim`: a
rule or method body that succeeds over the implementations succeeds over
the specifications, with the same value and the same β, and with action
results related up to rule steps of the specifications, which the body's
specification takes after its own step, as the children's lifted rules
(`Body.commit_sim`). `Module.denot_node_refines` and
`Module.denot_replace_refines` are the congruence for module trees, and
`Denot.Refines.behaviors` is trace inclusion (Fjfj §6.3).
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
reset of the other. -/
structure Simulation {I : Interface} (impl spec : Denot I) (φ : impl.State → spec.State → Prop) :
    Prop where
  init : φ impl.init spec.init
  value : ∀ s₁ s₂ m arg v, φ s₁ s₂ → impl.value m s₁ arg = .ok v → spec.value m s₂ arg = .ok v
  rule : ∀ s₁ s₂ name f s₁', φ s₁ s₂ → (name, f) ∈ impl.rules → f s₁ = .ok s₁' →
    ∃ s₂', spec.Steps s₂ s₂' ∧ φ s₁' s₂'
  action : ∀ s₁ s₂ m arg s₁', φ s₁ s₂ → impl.action m s₁ arg = .ok s₁' →
    ∃ s₂' s₂'', spec.action m s₂ arg = .ok s₂' ∧ spec.Steps s₂' s₂'' ∧ φ s₁' s₂''
  reset : ∀ s₁ s₂ rs, φ s₁ s₂ → φ (impl.reset rs s₁) (spec.reset rs s₂)

/-- `impl` refines `spec` (Fjfj's `impl ⊑ spec`): some relation between
their states is a simulation. -/
def Refines {I : Interface} (impl spec : Denot I) : Prop :=
  ∃ φ : impl.State → spec.State → Prop, Simulation impl spec φ

/-- What the environment can do with an instance, and see of it: call an
action method, call a value method and see its result, or assert a
reset. -/
inductive Interaction (I : Interface) where
  | action (m : Fin I.actions.length) (arg : I.actions[m].arg.denote)
  | value (m : Fin I.values.length) (arg : I.values[m].arg.denote) (ret : I.values[m].ret.denote)
  | reset (rs : String)

/-- `d.Behavior l s e`: the interactions `l` happen in order from the state
`s`, with rules of `d` interleaved, ending in the state `e` (Fjfj §6.3,
with resets). -/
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
  | reset {s s₁ e : d.State} {l : List (Interaction I)} {rs : String} :
      d.Steps s s₁ → Behavior d l (d.reset rs s₁) e → Behavior d (.reset rs :: l) s e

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

/-! ## Rule steps -/

namespace Denot

variable {I : Interface}

theorem Steps.trans {d : Denot I} {s t u : d.State} (h₁ : d.Steps s t) (h₂ : d.Steps t u) :
    d.Steps s u := by
  induction h₁ with
  | refl => exact h₂
  | step hm hf _ ih => exact .step hm hf (ih h₂)

theorem Steps.single {d : Denot I} {s t : d.State} {name : String}
    {f : d.State → Except Failure d.State} (hm : (name, f) ∈ d.rules) (hf : f s = .ok t) :
    d.Steps s t :=
  .step hm hf (.refl t)

/-- A simulation matches rule steps with rule steps. -/
theorem Simulation.steps {impl spec : Denot I} {φ : impl.State → spec.State → Prop}
    (hsim : Simulation impl spec φ) {s₁ s₁' : impl.State} (h : impl.Steps s₁ s₁') :
    ∀ s₂, φ s₁ s₂ → ∃ s₂', spec.Steps s₂ s₂' ∧ φ s₁' s₂' := by
  induction h with
  | refl s => exact fun s₂ hφ => ⟨s₂, .refl s₂, hφ⟩
  | step hm hf _ ih =>
    intro s₂ hφ
    obtain ⟨t₂, ht, hφt⟩ := hsim.rule _ _ _ _ _ hφ hm hf
    obtain ⟨u₂, hu, hφu⟩ := ih t₂ hφt
    exact ⟨u₂, ht.trans hu, hφu⟩

/-! ## Refinement is a preorder -/

/-- Equality is a simulation of a denotation by itself. -/
theorem Simulation.refl (d : Denot I) : Simulation d d Eq where
  init := rfl
  value := fun _ _ _ _ _ h hv => h ▸ hv
  rule := fun _ _ _ _ s₁' h hm hf => ⟨s₁', h ▸ Steps.single hm hf, rfl⟩
  action := fun _ _ _ _ s₁' h ha => ⟨s₁', s₁', h ▸ ha, .refl _, rfl⟩
  reset := fun _ _ _ h => h ▸ rfl

/-- Simulations compose. -/
theorem Simulation.trans {d₁ d₂ d₃ : Denot I} {φ₁₂ : d₁.State → d₂.State → Prop}
    {φ₂₃ : d₂.State → d₃.State → Prop} (h₁₂ : Simulation d₁ d₂ φ₁₂)
    (h₂₃ : Simulation d₂ d₃ φ₂₃) :
    Simulation d₁ d₃ fun s₁ s₃ => ∃ s₂, φ₁₂ s₁ s₂ ∧ φ₂₃ s₂ s₃ where
  init := ⟨d₂.init, h₁₂.init, h₂₃.init⟩
  value := fun _ _ _ _ _ ⟨s₂, h₁, h₂⟩ hv => h₂₃.value _ _ _ _ _ h₂ (h₁₂.value _ _ _ _ _ h₁ hv)
  rule := by
    rintro s₁ s₃ name f s₁' ⟨s₂, h₁, h₂⟩ hm hf
    obtain ⟨s₂', hs₂, h₁'⟩ := h₁₂.rule _ _ _ _ _ h₁ hm hf
    obtain ⟨s₃', hs₃, h₂'⟩ := h₂₃.steps hs₂ s₃ h₂
    exact ⟨s₃', hs₃, s₂', h₁', h₂'⟩
  action := by
    rintro s₁ s₃ m arg s₁' ⟨s₂, h₁, h₂⟩ ha
    obtain ⟨s₂', s₂'', ha₂, hs₂, h₁'⟩ := h₁₂.action _ _ _ _ _ h₁ ha
    obtain ⟨s₃', s₃'', ha₃, hs₃, h₂'⟩ := h₂₃.action _ _ _ _ _ h₂ ha₂
    obtain ⟨s₃''', hs₃', h₂''⟩ := h₂₃.steps hs₂ s₃'' h₂'
    exact ⟨s₃', s₃''', ha₃, hs₃.trans hs₃', s₂'', h₁', h₂''⟩
  reset := fun _ _ rs ⟨s₂, h₁, h₂⟩ => ⟨d₂.reset rs s₂, h₁₂.reset _ _ rs h₁, h₂₃.reset _ _ rs h₂⟩

theorem Refines.refl (d : Denot I) : d.Refines d := ⟨Eq, Simulation.refl d⟩

theorem Refines.trans {d₁ d₂ d₃ : Denot I} (h₁₂ : d₁.Refines d₂) (h₂₃ : d₂.Refines d₃) :
    d₁.Refines d₃ :=
  let ⟨_, h₁⟩ := h₁₂
  let ⟨_, h₂⟩ := h₂₃
  ⟨_, h₁.trans h₂⟩

/-! ## Trace inclusion -/

/-- Rule steps before a behavior are part of it. -/
theorem Behavior.steps {d : Denot I} {l : List (Interaction I)} {s s' e : d.State}
    (hs : d.Steps s s') (h : d.Behavior l s' e) : d.Behavior l s e := by
  cases h with
  | nil h => exact .nil (hs.trans h)
  | action h ha hb => exact .action (hs.trans h) ha hb
  | value h hv hb => exact .value (hs.trans h) hv hb
  | reset h hb => exact .reset (hs.trans h) hb

/-- A simulation matches behaviors. -/
theorem Simulation.behavior {impl spec : Denot I} {φ : impl.State → spec.State → Prop}
    (hsim : Simulation impl spec φ) {l : List (Interaction I)} {s₁ e₁ : impl.State}
    (h : impl.Behavior l s₁ e₁) : ∀ s₂, φ s₁ s₂ → ∃ e₂, spec.Behavior l s₂ e₂ ∧ φ e₁ e₂ := by
  induction h with
  | nil hs =>
    intro s₂ hφ
    obtain ⟨e₂, hs₂, hφe⟩ := hsim.steps hs s₂ hφ
    exact ⟨e₂, .nil hs₂, hφe⟩
  | action hs ha _ ih =>
    intro s₂ hφ
    obtain ⟨t₂, hs₂, hφt⟩ := hsim.steps hs s₂ hφ
    obtain ⟨u₂, u₂', ha₂, hu, hφu⟩ := hsim.action _ _ _ _ _ hφt ha
    obtain ⟨e₂, hb, hφe⟩ := ih u₂' hφu
    exact ⟨e₂, .action hs₂ ha₂ (Behavior.steps hu hb), hφe⟩
  | value hs hv _ ih =>
    intro s₂ hφ
    obtain ⟨t₂, hs₂, hφt⟩ := hsim.steps hs s₂ hφ
    obtain ⟨e₂, hb, hφe⟩ := ih t₂ hφt
    exact ⟨e₂, .value hs₂ (hsim.value _ _ _ _ _ hφt hv) hb, hφe⟩
  | reset hs _ ih =>
    intro s₂ hφ
    obtain ⟨t₂, hs₂, hφt⟩ := hsim.steps hs s₂ hφ
    obtain ⟨e₂, hb, hφe⟩ := ih _ (hsim.reset _ _ _ hφt)
    exact ⟨e₂, .reset hs₂ hb, hφe⟩

/-- **Trace inclusion** (Fjfj Theorem 6.2 of §6.3): every behavior of an
implementation from its initial state is a behavior of a specification it
refines from the specification's initial state. -/
theorem Refines.behaviors {impl spec : Denot I} (h : impl.Refines spec)
    {l : List (Interaction I)} {e₁ : impl.State} (hb : impl.Behavior l impl.init e₁) :
    ∃ e₂, spec.Behavior l spec.init e₂ :=
  let ⟨_, hsim⟩ := h
  let ⟨e₂, hb₂, _⟩ := hsim.behavior hb spec.init hsim.init
  ⟨e₂, hb₂⟩

end Denot

/-! ## Rule steps of a body's children -/

/-- Replacing a value twice keeps the second. -/
theorem updateAt_updateAt {n : Nat} {β : Fin n → Sort _} (f : (k : Fin n) → β k) (j : Fin n)
    (a b : β j) : updateAt (updateAt f j a) j b = updateAt f j b := by
  funext k
  by_cases h : k = j
  · subst h; simp
  · simp [updateAt_ne _ _ h]

/-- Replacing a value by itself changes nothing. -/
theorem updateAt_eq_self {n : Nat} {β : Fin n → Sort _} (f : (k : Fin n) → β k) (j : Fin n) :
    updateAt f j (f j) = f := by
  funext k
  by_cases h : k = j
  · subst h; exact updateAt_same f k (f k)
  · exact updateAt_ne f (f j) h

/-- Related functions stay related when related values replace theirs at
one place. -/
theorem rel_updateAt {n : Nat} {β₁ β₂ : Fin n → Type} (R : (j : Fin n) → β₁ j → β₂ j → Prop)
    (f₁ : (j : Fin n) → β₁ j) (f₂ : (j : Fin n) → β₂ j) (j : Fin n) (a : β₁ j) (b : β₂ j)
    (hf : ∀ k, R k (f₁ k) (f₂ k)) (hab : R j a b) :
    ∀ k, R k (updateAt f₁ j a k) (updateAt f₂ j b k) := by
  intro k
  by_cases h : k = j
  · subst h; simpa using hab
  · simpa [updateAt_ne _ _ h] using hf k

namespace Body

variable {S : Scope}

/-- A rule of a child is a rule of the body, lifted. -/
theorem lifted_mem (mode : Mode) (body : Body S) (subs : (j : Fin S.length) → Denot S[j].2)
    (j : Fin S.length) {name : String} {f : (subs j).State → Except Failure (subs j).State}
    (hm : (name, f) ∈ (subs j).rules) :
    (S[j].1 ++ "." ++ name, liftRule subs j f) ∈ (body.denot mode subs).rules :=
  List.mem_append_right _ (List.mem_flatMap.mpr ⟨j, List.mem_finRange j, List.mem_map.mpr
    ⟨(name, f), hm, rfl⟩⟩)

/-- Rule steps of a child are rule steps of the body. -/
theorem steps_lift (mode : Mode) (body : Body S) (subs : (j : Fin S.length) → Denot S[j].2)
    (j : Fin S.length) {a b : (subs j).State} (h : (subs j).Steps a b) :
    ∀ x : State subs, x j = a → (body.denot mode subs).Steps x (updateAt x j b) := by
  induction h with
  | refl a =>
    intro x hx
    subst hx
    rw [updateAt_eq_self]
    exact Denot.Steps.refl (d := body.denot mode subs) x
  | @step a t b name f hm hf _ ih =>
    intro x hx
    have hstep : liftRule subs j f x = .ok (updateAt x j t) := by
      simp only [liftRule, hx, hf]
    have := ih (updateAt x j t) (updateAt_same x j t)
    rw [updateAt_updateAt] at this
    exact .step (lifted_mem mode body subs j hm) hstep this

/-- Rule steps of every child, one after the other, are rule steps of the
body. -/
theorem steps_pi (mode : Mode) (body : Body S) (subs : (j : Fin S.length) → Denot S[j].2)
    (x y : State subs) (h : ∀ j, (subs j).Steps (x j) (y j)) :
    (body.denot mode subs).Steps x y := by
  suffices H : ∀ (l : List (Fin S.length)) (x : State subs), (∀ j, j ∉ l → x j = y j) →
      (∀ j, (subs j).Steps (x j) (y j)) → (body.denot mode subs).Steps x y from
    H (List.finRange _) x (fun j hj => absurd (List.mem_finRange j) hj) h
  intro l
  induction l with
  | nil =>
    intro x hx _
    have : x = y := funext fun j => hx j List.not_mem_nil
    subst this
    exact Denot.Steps.refl (d := body.denot mode subs) x
  | cons j₀ l ih =>
    intro x hx hs
    refine (steps_lift mode body subs j₀ (hs j₀) x rfl).trans (ih _ ?_ ?_)
    · intro j hj
      by_cases hjj : j = j₀
      · subst hjj; simp
      · rw [updateAt_ne _ _ hjj]
        exact hx j (by simp [hjj, hj])
    · intro j
      by_cases hjj : j = j₀
      · subst hjj; rw [updateAt_same]; exact .refl _
      · rw [updateAt_ne _ _ hjj]; exact hs j

/-! ## Congruence -/

variable {subs₁ subs₂ : (j : Fin S.length) → Denot S[j].2}
  {φ : (j : Fin S.length) → (subs₁ j).State → (subs₂ j).State → Prop}

theorem writtenRel_none : WrittenRel φ (fun _ => none) (fun _ => none) :=
  fun _ => ⟨⟨fun _ => rfl, fun _ => rfl⟩, fun _ _ h => nomatch h⟩

/-- **The key lemma** of the congruence: an action that succeeds over the
implementations `subs₁` from `s₁` succeeds over the specifications `subs₂`
from a related `s₂`, with the same value and the same β (so `Mode.strict`,
which only looks at β, changes nothing), and with related α. A value call
returns the same by the children's simulations, and an action call
succeeds by them, with a result related up to rule steps of the child's
specification. -/
theorem eval_sim (mode : Mode) (hφ : ∀ j, Denot.Simulation (subs₁ j) (subs₂ j) (φ j))
    (s₁ : State subs₁) (s₂ : State subs₂) (hs : ∀ j, φ j (s₁ j) (s₂ j)) {Γ : Ctx} {τ : Ty}
    (a : Action S Γ τ) :
    ∀ (ρ : Env Γ) (β : Called S) (α₁ : Written subs₁) (α₂ : Written subs₂) (v : τ.denote)
      (α₁' : Written subs₁) (β' : Called S),
      WrittenRel φ α₁ α₂ → eval mode subs₁ s₁ a ρ α₁ β = .ok (v, α₁', β') →
      ∃ α₂', eval mode subs₂ s₂ a ρ α₂ β = .ok (v, α₂', β') ∧ WrittenRel φ α₁' α₂' := by
  induction a with
  | const v₀ =>
    intro ρ β α₁ α₂ v α₁' β' hW h
    simp only [eval] at h
    cases h
    exact ⟨α₂, by simp only [eval], hW⟩
  | var x =>
    intro ρ β α₁ α₂ v α₁' β' hW h
    simp only [eval] at h
    cases h
    exact ⟨α₂, by simp only [eval], hW⟩
  | abort =>
    intro ρ β α₁ α₂ v α₁' β' hW h
    simp only [eval] at h
    cases h
  | let_ x e body ihe ihb =>
    intro ρ β α₁ α₂ v α₁' β' hW h
    simp only [eval] at h
    split at h
    · cases h
    · rename_i v₁ α₁₁ β₁ he
      obtain ⟨α₂₁, hk₁, hW₁⟩ := ihe ρ β α₁ α₂ _ _ _ hW he
      obtain ⟨α₂₂, hk₂, hW₂⟩ := ihb (.cons v₁ ρ) β₁ α₁₁ α₂₁ _ _ _ hW₁ h
      exact ⟨α₂₂, by simp only [eval, hk₁, hk₂], hW₂⟩
  | seq a b iha ihb =>
    intro ρ β α₁ α₂ v α₁' β' hW h
    simp only [eval] at h
    split at h
    · cases h
    · rename_i v₁ α₁₁ β₁ he
      obtain ⟨α₂₁, hk₁, hW₁⟩ := iha ρ β α₁ α₂ _ _ _ hW he
      obtain ⟨α₂₂, hk₂, hW₂⟩ := ihb ρ β₁ α₁₁ α₂₁ _ _ _ hW₁ h
      exact ⟨α₂₂, by simp only [eval, hk₁, hk₂], hW₂⟩
  | ite c t e ihc iht ihe =>
    intro ρ β α₁ α₂ v α₁' β' hW h
    simp only [eval] at h
    split at h
    · cases h
    · rename_i v₁ α₁₁ β₁ hc
      obtain ⟨α₂₁, hk₁, hW₁⟩ := ihc ρ β α₁ α₂ _ _ _ hW hc
      by_cases hv : v₁ = 1#1
      · simp only [hv, ↓reduceIte] at h
        obtain ⟨α₂₂, hk₂, hW₂⟩ := iht ρ β₁ α₁₁ α₂₁ _ _ _ hW₁ h
        exact ⟨α₂₂, by simp only [eval, hk₁, hv, ↓reduceIte, hk₂], hW₂⟩
      · simp only [hv, ↓reduceIte] at h
        obtain ⟨α₂₂, hk₂, hW₂⟩ := ihe ρ β₁ α₁₁ α₂₁ _ _ _ hW₁ h
        exact ⟨α₂₂, by simp only [eval, hk₁, hv, ↓reduceIte, hk₂], hW₂⟩
  | unop op a iha =>
    intro ρ β α₁ α₂ v α₁' β' hW h
    simp only [eval] at h
    split at h
    · cases h
    · rename_i v₁ α₁₁ β₁ he
      cases h
      obtain ⟨α₂₁, hk₁, hW₁⟩ := iha ρ β α₁ α₂ _ _ _ hW he
      exact ⟨α₂₁, by simp only [eval, hk₁], hW₁⟩
  | binop op a b iha ihb =>
    intro ρ β α₁ α₂ v α₁' β' hW h
    simp only [eval] at h
    split at h
    · cases h
    · rename_i v₁ α₁₁ β₁ he
      obtain ⟨α₂₁, hk₁, hW₁⟩ := iha ρ β α₁ α₂ _ _ _ hW he
      split at h
      · cases h
      · rename_i v₂ α₁₂ β₂ he₂
        cases h
        obtain ⟨α₂₂, hk₂, hW₂⟩ := ihb ρ β₁ α₁₁ α₂₁ _ _ _ hW₁ he₂
        exact ⟨α₂₂, by simp only [eval, hk₁, hk₂], hW₂⟩
  | callValue j m arg ih =>
    intro ρ β α₁ α₂ v α₁' β' hW h
    simp only [eval] at h
    split at h
    · cases h
    · rename_i v₁ α₁₁ β₁ he
      obtain ⟨α₂₁, hk₁, hW₁⟩ := ih ρ β α₁ α₂ _ _ _ hW he
      split at h
      · cases h
      · rename_i hβ
        split at h
        · cases h
        · rename_i r hv
          cases h
          have hv₂ := (hφ j).value _ _ _ _ _ (hs j) hv
          exact ⟨α₂₁, by simp only [eval, hk₁, hβ, ↓reduceIte, hv₂], hW₁⟩
  | callAction j m arg ih =>
    intro ρ β α₁ α₂ v α₁' β' hW h
    simp only [eval] at h
    split at h
    · cases h
    · rename_i v₁ α₁₁ β₁ he
      obtain ⟨α₂₁, hk₁, hW₁⟩ := ih ρ β α₁ α₂ _ _ _ hW he
      split at h
      · cases h
      · rename_i hnone
        split at h
        · cases h
        · rename_i t₁ hact
          cases h
          have hnone₂ : α₂₁ j = none := (hW₁ j).1.mp hnone
          obtain ⟨t₂, t₂', hact₂, hsteps, hφt⟩ := (hφ j).action _ _ _ _ _ (hs j) hact
          refine ⟨updateAt α₂₁ j (some t₂), by simp only [eval, hk₁, hnone₂, hact₂], ?_⟩
          intro k
          by_cases hkj : k = j
          · subst hkj
            simp only [updateAt_same, reduceCtorEq, iff_self, Option.some.injEq, true_and]
            rintro _ _ rfl rfl
            exact ⟨t₂', hsteps, hφt⟩
          · simp only [updateAt_ne _ _ hkj]
            exact hW₁ k

/-- After an invocation over the implementations and the same invocation
over the specifications, the specifications' children that received
action calls catch up by their own rule steps, as rules of the body. -/
theorem commit_sim (mode : Mode) (body : Body S) (s₁ : State subs₁) (s₂ : State subs₂)
    (hs : ∀ j, φ j (s₁ j) (s₂ j)) {α₁ : Written subs₁} {α₂ : Written subs₂}
    (hW : WrittenRel φ α₁ α₂) :
    ∃ s₂', (body.denot mode subs₂).Steps (commit s₂ α₂) s₂' ∧
      ∀ j, φ j (commit s₁ α₁ j) (s₂' j) := by
  have H : ∀ j, ∃ t, (subs₂ j).Steps (commit s₂ α₂ j) t ∧ φ j (commit s₁ α₁ j) t := by
    intro j
    simp only [commit]
    rcases h₁ : α₁ j with _ | t₁ <;> rcases h₂ : α₂ j with _ | t₂
    · exact ⟨s₂ j, .refl _, hs j⟩
    · exact absurd ((hW j).1.mp h₁) (by simp [h₂])
    · exact absurd ((hW j).1.mpr h₂) (by simp [h₁])
    · exact (hW j).2 t₁ t₂ h₁ h₂
  refine ⟨fun j => Classical.choose (H j), ?_, fun j => (Classical.choose_spec (H j)).2⟩
  exact steps_pi mode body subs₂ _ _ fun j => (Classical.choose_spec (H j)).1

/-- **Congruence** (Fjfj Theorem 6.2), with the simulation explicit: the
children's simulations, pointwise, are a simulation of the body over the
implementations by the body over the specifications. -/
theorem denot_simulation (mode : Mode) (body : Body S)
    (hφ : ∀ j, Denot.Simulation (subs₁ j) (subs₂ j) (φ j)) :
    Denot.Simulation (body.denot mode subs₁) (body.denot mode subs₂)
      fun s₁ s₂ => ∀ j, φ j (s₁ j) (s₂ j) where
  init := fun j => (hφ j).init
  value := by
    intro s₁ s₂ m arg v hs h
    change body.runValue mode subs₁ m s₁ arg = .ok v at h
    change body.runValue mode subs₂ m s₂ arg = .ok v
    simp only [runValue] at h ⊢
    split at h
    · cases h
    · rename_i v₁ α₁ β₁ he
      obtain ⟨α₂, hk, hW⟩ :=
        eval_sim mode hφ s₁ s₂ hs (body.values m) _ [] _ _ _ _ _ writtenRel_none he
      split at h
      · cases h
      · rename_i hfirst
        cases h
        have hw : firstWritten α₂ = none := by
          refine List.find?_eq_none.mpr fun j _ => ?_
          have := List.find?_eq_none.mp hfirst j (List.mem_finRange j)
          have h₁ : α₁ j = none := by simpa using this
          simp [(hW j).1.mp h₁]
        simp only [hk, hw]
  rule := by
    intro s₁ s₂ name f s₁' hs hm hf
    rcases List.mem_append.mp hm with hm | hm
    · obtain ⟨r, hr, hrf⟩ := List.mem_map.mp hm
      cases hrf
      change runRule mode subs₁ r s₁ = .ok s₁' at hf
      simp only [runRule] at hf
      split at hf
      · cases hf
      · rename_i u α₁ β₁ he
        cases hf
        obtain ⟨α₂, hk, hW⟩ := eval_sim mode hφ s₁ s₂ hs r.body .nil [] _ _ _ _ _ writtenRel_none he
        obtain ⟨s₂', hs₂', hφ'⟩ := commit_sim mode body s₁ s₂ hs hW
        refine ⟨s₂', .step (List.mem_append_left _ (List.mem_map.mpr ⟨r, hr, rfl⟩)) ?_ hs₂', hφ'⟩
        simp only [runRule, hk]
        rfl
    · obtain ⟨j, -, hj⟩ := List.mem_flatMap.mp hm
      obtain ⟨⟨n, g⟩, hg, hgf⟩ := List.mem_map.mp hj
      cases hgf
      change liftRule subs₁ j g s₁ = .ok s₁' at hf
      simp only [liftRule] at hf
      split at hf
      · cases hf
      · rename_i t₁ hgt
        cases hf
        obtain ⟨t₂, hsteps, hφt⟩ := (hφ j).rule _ _ _ _ _ (hs j) hg hgt
        exact ⟨updateAt s₂ j t₂, steps_lift mode body subs₂ j hsteps s₂ rfl,
          rel_updateAt φ s₁ s₂ j t₁ t₂ hs hφt⟩
  action := by
    intro s₁ s₂ m arg s₁' hs h
    change body.runAction mode subs₁ m s₁ arg = .ok s₁' at h
    simp only [runAction] at h
    split at h
    · cases h
    · rename_i u α₁ β₁ he
      cases h
      obtain ⟨α₂, hk, hW⟩ :=
        eval_sim mode hφ s₁ s₂ hs (body.actions m) _ [] _ _ _ _ _ writtenRel_none he
      obtain ⟨s₂', hs₂', hφ'⟩ := commit_sim mode body s₁ s₂ hs hW
      refine ⟨commit s₂ α₂, s₂', ?_, hs₂', hφ'⟩
      change body.runAction mode subs₂ m s₂ arg = _
      simp only [runAction, hk]
      rfl
  reset := fun _ _ rs hs j => (hφ j).reset _ _ rs (hs j)

/-- **Refinement is a congruence for module bodies** (Fjfj Theorem 6.2):
if every child's implementation refines its specification, the body over
the implementations refines the body over the specifications, in either
mode. -/
theorem denot_refines (mode : Mode) (body : Body S)
    (subs₁ subs₂ : (j : Fin S.length) → Denot S[j].2)
    (h : ∀ j, (subs₁ j).Refines (subs₂ j)) :
    (body.denot mode subs₁).Refines (body.denot mode subs₂) :=
  ⟨_, denot_simulation mode body (φ := fun j => Classical.choose (h j))
    fun j => Classical.choose_spec (h j)⟩

end Body

/-! ## Module trees -/

namespace Module

/-- Every module refines itself. -/
theorem denot_refines_self (mode : Mode) (O : Oracle) {I : Interface} (M : Module I) :
    (M.denot mode O).Refines (M.denot mode O) :=
  Denot.Refines.refl _

/-- A node whose children refine those of another node with the same body
refines it. -/
theorem denot_node_refines (mode : Mode) (O : Oracle) {S : Scope} (body : Body S)
    (children₁ children₂ : (j : Fin S.length) → Module S[j].2)
    (h : ∀ j, ((children₁ j).denot mode O).Refines ((children₂ j).denot mode O)) :
    ((node body children₁).denot mode O).Refines ((node body children₂).denot mode O) :=
  Body.denot_refines mode body _ _ h

/-- Replacing one child of a node by a module refines replacing it by any
module that one refines. -/
theorem denot_update_refines (mode : Mode) (O : Oracle) {S : Scope} (body : Body S)
    (children : (j : Fin S.length) → Module S[j].2) (k : Fin S.length) (M₁ M₂ : Module S[k].2)
    (h : (M₁.denot mode O).Refines (M₂.denot mode O)) :
    ((node body (updateAt children k M₁)).denot mode O).Refines
      ((node body (updateAt children k M₂)).denot mode O) :=
  denot_node_refines mode O body _ _ fun j => by
    by_cases hj : j = k
    · subst hj
      rw [updateAt_same, updateAt_same]
      exact h
    · rw [updateAt_ne _ _ hj, updateAt_ne _ _ hj]
      exact Denot.Refines.refl _

/-- Replacing one child of a node by a module that refines it refines the
node. -/
theorem denot_replace_refines (mode : Mode) (O : Oracle) {S : Scope} (body : Body S)
    (children : (j : Fin S.length) → Module S[j].2) (k : Fin S.length) (M : Module S[k].2)
    (h : (M.denot mode O).Refines ((children k).denot mode O)) :
    ((node body (updateAt children k M)).denot mode O).Refines
      ((node body children).denot mode O) := by
  have := denot_update_refines mode O body children k M (children k) h
  rwa [updateAt_eq_self] at this

end Module

end Tuna
