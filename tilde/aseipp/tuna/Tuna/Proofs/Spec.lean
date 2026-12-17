-- SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
-- SPDX-License-Identifier: Apache-2.0

module

public import Tuna.Semantics.Spec
public import Tuna.Proofs.Refinement

/-!
# Refinement of relational specifications

Refinement between relational specifications (`Spec.Refines`) is a
preorder (`Spec.Refines.refl`, `Spec.Refines.trans`) with trace inclusion
(`Spec.Refines.behaviors`), and `Spec.ofDenot` embeds refinement of
denotations faithfully (`Spec.refines_ofDenot_iff`): a denotation refines
another exactly when it refines it as a relational specification
(`refinesSpec_ofDenot_iff`), every denotation refines itself as one
(`RefinesSpec.refl`), and a denotation that refines a specification has
only behaviors of the specification (`RefinesSpec.behaviors`).

The congruence with relational children (Fjfj Theorem 6.2):
`Body.denotRel_refines` says that a body over denotations that refine
specifications refines the body over the specifications. It is the
composite of two theorems. Over relational children, the congruence
proper: a body over specifications that refine others refines the body
over the others (`Body.denotRel_refines_denotRel`), with the children's
simulations pointwise (`Body.denotRel_simulation`), by `Body.evalRel_sim`
and `Body.commitRel_sim` as in `Tuna.Proofs.Refinement`. And over
deterministic children the relational semantics is the functional one
(`Body.evalRel_ofDenot`: the outcomes of `evalRel` are `eval`'s, up to why
a child failed), so the body's denotation and its relational denotation
over the children's `Spec.ofDenot` refine each other, with equality as
the simulation (`Body.denot_refinesSpec_ofDenot`,
`Body.denotRel_ofDenot_refines`). `Module.denotRel_replace_refines`
replaces a child of a module tree by a specification it refines.

What a successful outcome of the relational semantics says happened
(`Body.evalRel_seq_ok`, `Body.evalRel_callValue_ok`,
`Body.evalRel_callAction_ok`, `Body.runRuleRel_ok`, ...) is for proofs
about a particular body over relational children, such as `fifo2`'s in
Test/Refinement.lean.

The simulation of a body is pointwise, as for denotations: the state of
a body is the product of its children's, every step of the body is a rule
whose calls each concern one child, or one child's own step, and every
initial state and reset of the body is a choice of one per child, so
nothing correlates the children that a relation of products would need
to track.
-/

@[expose] public section

namespace Tuna

/-! ## Definitions -/

namespace Body

/-- How the α of an invocation over the specifications `specs₁` relates to
the α of the same invocation over `specs₂`, given the children's relations
`φ`: as `Body.WrittenRel`, the same children received an action call, and
each result over `specs₂` is related to the one over `specs₁` after some
internal steps of the child. -/
def SpecWrittenRel {S : Scope} {specs₁ specs₂ : (j : Fin S.length) → Spec S[j].2}
    (φ : (j : Fin S.length) → (specs₁ j).State → (specs₂ j).State → Prop)
    (α₁ : SpecWritten specs₁) (α₂ : SpecWritten specs₂) : Prop :=
  ∀ j, (α₁ j = none ↔ α₂ j = none) ∧
    ∀ t₁ t₂, α₁ j = some t₁ → α₂ j = some t₂ → ∃ t₂', (specs₂ j).Steps t₂ t₂' ∧ φ j t₁ t₂'

end Body

/-! ## Refinement is a preorder -/

namespace Spec

variable {I : Interface}

theorem Steps.trans {sp : Spec I} {s t u : sp.State} (h₁ : sp.Steps s t) (h₂ : sp.Steps t u) :
    sp.Steps s u := by
  induction h₁ with
  | refl => exact h₂
  | step h _ ih => exact .step h (ih h₂)

theorem Steps.single {sp : Spec I} {s t : sp.State} (h : sp.step s t) : sp.Steps s t :=
  .step h (.refl t)

/-- A simulation matches internal steps with internal steps. -/
theorem Simulation.steps {sp₁ sp₂ : Spec I} {φ : sp₁.State → sp₂.State → Prop}
    (hsim : Simulation sp₁ sp₂ φ) {s₁ s₁' : sp₁.State} (h : sp₁.Steps s₁ s₁') :
    ∀ s₂, φ s₁ s₂ → ∃ s₂', sp₂.Steps s₂ s₂' ∧ φ s₁' s₂' := by
  induction h with
  | refl s => exact fun s₂ hφ => ⟨s₂, .refl s₂, hφ⟩
  | step hst _ ih =>
    intro s₂ hφ
    obtain ⟨t₂, ht, hφt⟩ := hsim.step _ _ _ hφ hst
    obtain ⟨u₂, hu, hφu⟩ := ih t₂ hφt
    exact ⟨u₂, ht.trans hu, hφu⟩

/-- Equality is a simulation of a specification by itself. -/
theorem Simulation.refl (sp : Spec I) : Simulation sp sp Eq where
  init := fun s h => ⟨s, h, rfl⟩
  value := fun _ _ _ _ _ h hv => h ▸ hv
  step := fun _ _ s₁' h hs => ⟨s₁', h ▸ Steps.single hs, rfl⟩
  action := fun _ _ _ _ s₁' h ha => ⟨s₁', s₁', h ▸ ha, .refl _, rfl⟩
  reset := fun _ _ _ s₁' h hr => ⟨s₁', h ▸ hr, rfl⟩
  level := fun _ _ _ _ s₁' h hl => ⟨s₁', h ▸ hl, rfl⟩

/-- Simulations compose. -/
theorem Simulation.trans {sp₁ sp₂ sp₃ : Spec I} {φ₁₂ : sp₁.State → sp₂.State → Prop}
    {φ₂₃ : sp₂.State → sp₃.State → Prop} (h₁₂ : Simulation sp₁ sp₂ φ₁₂)
    (h₂₃ : Simulation sp₂ sp₃ φ₂₃) :
    Simulation sp₁ sp₃ fun s₁ s₃ => ∃ s₂, φ₁₂ s₁ s₂ ∧ φ₂₃ s₂ s₃ where
  init := by
    intro s₁ hi
    obtain ⟨s₂, hi₂, h₁⟩ := h₁₂.init s₁ hi
    obtain ⟨s₃, hi₃, h₂⟩ := h₂₃.init s₂ hi₂
    exact ⟨s₃, hi₃, s₂, h₁, h₂⟩
  value := fun _ _ _ _ _ ⟨_, h₁, h₂⟩ hv => h₂₃.value _ _ _ _ _ h₂ (h₁₂.value _ _ _ _ _ h₁ hv)
  step := by
    rintro s₁ s₃ s₁' ⟨s₂, h₁, h₂⟩ hs
    obtain ⟨s₂', hs₂, h₁'⟩ := h₁₂.step _ _ _ h₁ hs
    obtain ⟨s₃', hs₃, h₂'⟩ := h₂₃.steps hs₂ s₃ h₂
    exact ⟨s₃', hs₃, s₂', h₁', h₂'⟩
  action := by
    rintro s₁ s₃ m arg s₁' ⟨s₂, h₁, h₂⟩ ha
    obtain ⟨s₂', s₂'', ha₂, hs₂, h₁'⟩ := h₁₂.action _ _ _ _ _ h₁ ha
    obtain ⟨s₃', s₃'', ha₃, hs₃, h₂'⟩ := h₂₃.action _ _ _ _ _ h₂ ha₂
    obtain ⟨s₃''', hs₃', h₂''⟩ := h₂₃.steps hs₂ s₃'' h₂'
    exact ⟨s₃', s₃''', ha₃, hs₃.trans hs₃', s₂'', h₁', h₂''⟩
  reset := by
    rintro s₁ s₃ rs s₁' ⟨s₂, h₁, h₂⟩ hr
    obtain ⟨s₂', hr₂, h₁'⟩ := h₁₂.reset _ _ _ _ h₁ hr
    obtain ⟨s₃', hr₃, h₂'⟩ := h₂₃.reset _ _ _ _ h₂ hr₂
    exact ⟨s₃', hr₃, s₂', h₁', h₂'⟩
  level := by
    rintro s₁ s₃ rs b s₁' ⟨s₂, h₁, h₂⟩ hl
    obtain ⟨s₂', hl₂, h₁'⟩ := h₁₂.level _ _ _ _ _ h₁ hl
    obtain ⟨s₃', hl₃, h₂'⟩ := h₂₃.level _ _ _ _ _ h₂ hl₂
    exact ⟨s₃', hl₃, s₂', h₁', h₂'⟩

theorem Refines.refl (sp : Spec I) : sp.Refines sp := ⟨Eq, Simulation.refl sp⟩

theorem Refines.trans {sp₁ sp₂ sp₃ : Spec I} (h₁₂ : sp₁.Refines sp₂) (h₂₃ : sp₂.Refines sp₃) :
    sp₁.Refines sp₃ :=
  let ⟨_, h₁⟩ := h₁₂
  let ⟨_, h₂⟩ := h₂₃
  ⟨_, h₁.trans h₂⟩

/-! ## Trace inclusion -/

/-- Internal steps before a behavior are part of it. -/
theorem Behavior.steps {sp : Spec I} {l : List (Denot.Interaction I)} {s s' e : sp.State}
    (hs : sp.Steps s s') (h : sp.Behavior l s' e) : sp.Behavior l s e := by
  cases h with
  | nil h => exact .nil (hs.trans h)
  | action h ha hb => exact .action (hs.trans h) ha hb
  | value h hv hb => exact .value (hs.trans h) hv hb
  | reset h hr hb => exact .reset (hs.trans h) hr hb
  | level h hl hb => exact .level (hs.trans h) hl hb

/-- A simulation matches behaviors. -/
theorem Simulation.behavior {sp₁ sp₂ : Spec I} {φ : sp₁.State → sp₂.State → Prop}
    (hsim : Simulation sp₁ sp₂ φ) {l : List (Denot.Interaction I)} {s₁ e₁ : sp₁.State}
    (h : sp₁.Behavior l s₁ e₁) : ∀ s₂, φ s₁ s₂ → ∃ e₂, sp₂.Behavior l s₂ e₂ ∧ φ e₁ e₂ := by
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
  | reset hs hr _ ih =>
    intro s₂ hφ
    obtain ⟨t₂, hs₂, hφt⟩ := hsim.steps hs s₂ hφ
    obtain ⟨u₂, hr₂, hφu⟩ := hsim.reset _ _ _ _ hφt hr
    obtain ⟨e₂, hb, hφe⟩ := ih u₂ hφu
    exact ⟨e₂, .reset hs₂ hr₂ hb, hφe⟩
  | level hs hl _ ih =>
    intro s₂ hφ
    obtain ⟨t₂, hs₂, hφt⟩ := hsim.steps hs s₂ hφ
    obtain ⟨u₂, hl₂, hφu⟩ := hsim.level _ _ _ _ _ hφt hl
    obtain ⟨e₂, hb, hφe⟩ := ih u₂ hφu
    exact ⟨e₂, .level hs₂ hl₂ hb, hφe⟩

/-- **Trace inclusion**: every behavior of a specification from one of
its initial states is a behavior, from one of its initial states, of a
specification it refines. -/
theorem Refines.behaviors {sp₁ sp₂ : Spec I} (h : sp₁.Refines sp₂) {l : List (Denot.Interaction I)}
    {s₁ e₁ : sp₁.State} (hi : sp₁.init s₁) (hb : sp₁.Behavior l s₁ e₁) :
    ∃ s₂ e₂, sp₂.init s₂ ∧ sp₂.Behavior l s₂ e₂ :=
  let ⟨_, hsim⟩ := h
  let ⟨s₂, hi₂, hφ⟩ := hsim.init s₁ hi
  let ⟨e₂, hb₂, _⟩ := hsim.behavior hb s₂ hφ
  ⟨s₂, e₂, hi₂, hb₂⟩

/-! ## Denotations as specifications -/

theorem Steps.toDenot {d : Denot I} {s t : (ofDenot d).State} (h : (ofDenot d).Steps s t) :
    d.Steps s t := by
  induction h with
  | refl s => exact Denot.Steps.refl (d := d) s
  | step hst _ ih =>
    obtain ⟨⟨_, _⟩, hm, hf⟩ := hst
    exact .step hm hf ih

theorem Steps.ofDenot {d : Denot I} {s t : d.State} (h : d.Steps s t) :
    (ofDenot d).Steps s t := by
  induction h with
  | refl s => exact Spec.Steps.refl (sp := Spec.ofDenot d) s
  | step hm hf _ ih => exact .step ⟨_, hm, hf⟩ ih

/-- The internal steps of a denotation's specification are its rule
steps. -/
theorem steps_ofDenot {d : Denot I} {s t : d.State} : (ofDenot d).Steps s t ↔ d.Steps s t :=
  ⟨Steps.toDenot, Steps.ofDenot⟩

theorem Behavior.toDenot {d : Denot I} {l : List (Denot.Interaction I)}
    {s e : (ofDenot d).State} (h : (ofDenot d).Behavior l s e) : d.Behavior l s e := by
  induction h with
  | nil hs => exact .nil hs.toDenot
  | action hs ha _ ih => exact .action hs.toDenot ha ih
  | value hs hv _ ih => exact .value hs.toDenot hv ih
  | reset hs hr _ ih =>
    subst hr
    exact .reset hs.toDenot ih
  | level hs hl _ ih =>
    subst hl
    exact .level hs.toDenot ih

theorem Behavior.ofDenot {d : Denot I} {l : List (Denot.Interaction I)} {s e : d.State}
    (h : d.Behavior l s e) : (ofDenot d).Behavior l s e := by
  induction h with
  | nil hs => exact .nil (Steps.ofDenot hs)
  | action hs ha _ ih => exact .action (Steps.ofDenot hs) ha ih
  | value hs hv _ ih => exact .value (Steps.ofDenot hs) hv ih
  | reset hs _ ih => exact .reset (Steps.ofDenot hs) rfl ih
  | level hs _ ih => exact .level (Steps.ofDenot hs) rfl ih

/-- The behaviors of a denotation's specification are its behaviors. -/
theorem behavior_ofDenot {d : Denot I} {l : List (Denot.Interaction I)} {s e : d.State} :
    (ofDenot d).Behavior l s e ↔ d.Behavior l s e :=
  ⟨Behavior.toDenot, Behavior.ofDenot⟩

/-- `Spec.ofDenot` embeds refinement faithfully: two denotations' specifications
refine each other exactly when the denotations do. -/
theorem refines_ofDenot_iff {d₁ d₂ : Denot I} :
    (ofDenot d₁).Refines (ofDenot d₂) ↔ d₁.Refines d₂ := by
  -- The same relation: the specifications' internal steps are the rule steps
  -- (`steps_ofDenot`), and their initial states and resets the denotations'.
  constructor <;> rintro ⟨φ, hsim⟩
  · refine ⟨φ, by simpa using hsim.init, hsim.value, ?_,
      by simpa [steps_ofDenot] using hsim.action, by simpa using hsim.reset,
      by simpa using hsim.level⟩
    intro s₁ s₂ _ _ s₁' hφ hm hf
    simpa [steps_ofDenot] using hsim.step s₁ s₂ s₁' hφ ⟨_, hm, hf⟩
  · refine ⟨φ, by simpa using hsim.init, hsim.value, ?_,
      by simpa [steps_ofDenot] using hsim.action, by simpa using hsim.reset,
      by simpa using hsim.level⟩
    rintro s₁ s₂ s₁' hφ ⟨⟨_, _⟩, hm, hf⟩
    simpa [steps_ofDenot] using hsim.rule _ _ _ _ _ hφ hm hf

end Spec

/-! ## Denotations refining specifications -/

section RefinesSpec

variable {I : Interface}

/-- `RefinesSpec` unfolded: `Denot.Refines` with relations. Some relation
between the states holds between `impl.init` and an initial state of
`spec`, and matches value results, rule steps by zero or more internal
steps, action calls followed by zero or more internal steps, resets and
levels. -/
theorem refinesSpec_iff {impl : Denot I} {spec : Spec I} :
    RefinesSpec impl spec ↔ ∃ φ : impl.State → spec.State → Prop,
      (∃ s, spec.init s ∧ φ impl.init s) ∧
      (∀ s₁ s₂ m arg v, φ s₁ s₂ → impl.value m s₁ arg = .ok v → spec.value m s₂ arg v) ∧
      (∀ s₁ s₂ name f s₁', φ s₁ s₂ → (name, f) ∈ impl.rules → f s₁ = .ok s₁' →
        ∃ s₂', spec.Steps s₂ s₂' ∧ φ s₁' s₂') ∧
      (∀ s₁ s₂ m arg s₁', φ s₁ s₂ → impl.action m s₁ arg = .ok s₁' →
        ∃ s₂' s₂'', spec.action m s₂ arg s₂' ∧ spec.Steps s₂' s₂'' ∧ φ s₁' s₂'') ∧
      (∀ s₁ s₂ rs, φ s₁ s₂ → ∃ t, spec.reset rs s₂ t ∧ φ (impl.reset rs s₁) t) ∧
      (∀ s₁ s₂ rs b, φ s₁ s₂ → ∃ t, spec.level rs b s₂ t ∧ φ (impl.level rs b s₁) t) := by
  constructor
  · rintro ⟨φ, hsim⟩
    exact ⟨φ, hsim.init _ rfl, hsim.value, fun s₁ s₂ _ _ s₁' hφ hm hf =>
      hsim.step s₁ s₂ s₁' hφ ⟨_, hm, hf⟩, hsim.action, fun s₁ s₂ rs hφ =>
      hsim.reset s₁ s₂ rs _ hφ rfl, fun s₁ s₂ rs b hφ => hsim.level s₁ s₂ rs b _ hφ rfl⟩
  · rintro ⟨φ, hi, hv, hr, ha, hres, hlev⟩
    refine ⟨φ, by simpa using hi, hv, ?_, ha, by simpa using hres, by simpa using hlev⟩
    rintro s₁ s₂ s₁' hφ ⟨⟨_, _⟩, hm, hf⟩
    exact hr _ _ _ _ _ hφ hm hf

/-- A denotation refines another exactly when it refines it as a
relational specification. -/
theorem refinesSpec_ofDenot_iff {impl spec : Denot I} :
    RefinesSpec impl (Spec.ofDenot spec) ↔ impl.Refines spec :=
  Spec.refines_ofDenot_iff

/-- A denotation that refines another refines it as a relational
specification. -/
theorem RefinesSpec.of_refines {impl spec : Denot I} (h : impl.Refines spec) :
    RefinesSpec impl (Spec.ofDenot spec) :=
  refinesSpec_ofDenot_iff.mpr h

/-- Every denotation refines itself as a relational specification. -/
theorem RefinesSpec.refl (d : Denot I) : RefinesSpec d (Spec.ofDenot d) :=
  Spec.Refines.refl _

/-- A denotation that refines a specification refines every specification
that one refines. -/
theorem RefinesSpec.trans {impl : Denot I} {sp₁ sp₂ : Spec I} (h₁ : RefinesSpec impl sp₁)
    (h₂ : sp₁.Refines sp₂) : RefinesSpec impl sp₂ :=
  Spec.Refines.trans h₁ h₂

/-- **Trace inclusion** with a relational specification: every behavior
of an implementation from its initial state is a behavior of a
specification it refines, from one of the specification's initial
states. -/
theorem RefinesSpec.behaviors {impl : Denot I} {spec : Spec I} (h : RefinesSpec impl spec)
    {l : List (Denot.Interaction I)} {e₁ : impl.State} (hb : impl.Behavior l impl.init e₁) :
    ∃ s e₂, spec.init s ∧ spec.Behavior l s e₂ :=
  Spec.Refines.behaviors h rfl (Spec.behavior_ofDenot.mpr hb)

end RefinesSpec

/-! ## Internal steps of a body's children -/

namespace Body

variable {S : Scope}

/-- Internal steps of a child are internal steps of the body. -/
theorem denotRel_steps_lift (mode : Mode) (body : Body S) (specs : (j : Fin S.length) → Spec S[j].2)
    (j : Fin S.length) {a b : (specs j).State} (h : (specs j).Steps a b) :
    ∀ x : SpecState specs, x j = a → (body.denotRel mode specs).Steps x (updateAt x j b) := by
  induction h with
  | refl a =>
    rintro x rfl
    rw [updateAt_self]
    exact Spec.Steps.refl (sp := body.denotRel mode specs) x
  | @step a t b hst _ ih =>
    -- The child's step, then the rest from the updated state.
    rintro x rfl
    have := ih (updateAt x j t) (updateAt_same x j t)
    rw [updateAt_updateAt] at this
    exact .step (.inr ⟨j, t, hst, rfl⟩) this

/-- Internal steps of every child, one after the other, are internal steps
of the body. -/
theorem denotRel_steps_pi (mode : Mode) (body : Body S) (specs : (j : Fin S.length) → Spec S[j].2)
    (x y : SpecState specs) (h : ∀ j, (specs j).Steps (x j) (y j)) :
    (body.denotRel mode specs).Steps x y := by
  -- The children of `l` catch up one after the other; the others are there already.
  suffices H : ∀ (l : List (Fin S.length)) (x : SpecState specs), (∀ j, j ∉ l → x j = y j) →
      (∀ j, (specs j).Steps (x j) (y j)) → (body.denotRel mode specs).Steps x y from
    H (List.finRange _) x (by simp) h
  intro l
  induction l with
  | nil =>
    intro x hx _
    obtain rfl : x = y := funext fun j => hx j List.not_mem_nil
    exact Spec.Steps.refl (sp := body.denotRel mode specs) x
  | cons j₀ l ih =>
    intro x hx hs
    refine (denotRel_steps_lift mode body specs j₀ (hs j₀) x rfl).trans
      (ih _ (fun j hj => ?_) fun j => ?_)
    all_goals by_cases j = j₀ <;>
      grind only [= updateAt_same, = updateAt_ne, Spec.Steps.refl, List.eq_or_mem_of_mem_cons]

/-! ## Inverting the relational semantics

What a successful outcome of `evalRel`, `runRuleRel`, `runValueRel` or
`runActionRel` says happened, for proofs about a particular body over
relational children: the outcome of each part, the result each child
related, and the α and β they left. -/

section Inversion

variable {mode : Mode} {specs : (j : Fin S.length) → Spec S[j].2} {s : SpecState specs}
  {Γ : Ctx} {ρ : Env Γ} {α α' : SpecWritten specs} {β β' : Called S}

/-- A constant returns itself and changes nothing. -/
theorem evalRel_const_ok {τ : Ty} {c v : τ.denote}
    (h : evalRel mode specs s (.const c) ρ α β (.ok (v, α', β'))) :
    v = c ∧ α' = α ∧ β' = β := by
  grind only [evalRel]

/-- A variable returns its value in the environment and changes
nothing. -/
theorem evalRel_var_ok {τ : Ty} {x : Var Γ τ} {v : τ.denote}
    (h : evalRel mode specs s (.var x) ρ α β (.ok (v, α', β'))) :
    v = ρ.lookup x ∧ α' = α ∧ β' = β := by
  grind only [evalRel]

/-- `seq a b` succeeds when `a` does and `b` does after it. -/
theorem evalRel_seq_ok {τ : Ty} {a : Action S Γ .unit} {b : Action S Γ τ} {v : τ.denote}
    (h : evalRel mode specs s (.seq a b) ρ α β (.ok (v, α', β'))) :
    ∃ u α₁ β₁, evalRel mode specs s a ρ α β (.ok (u, α₁, β₁)) ∧
      evalRel mode specs s b ρ α₁ β₁ (.ok (v, α', β')) := by
  grind only [evalRel]

/-- `let_ x e body` succeeds when `e` does and `body` does with the value
bound. -/
theorem evalRel_let_ok {σ τ : Ty} {x : String} {e : Action S Γ σ}
    {body : Action S ((x, σ) :: Γ) τ} {v : τ.denote}
    (h : evalRel mode specs s (.let_ x e body) ρ α β (.ok (v, α', β'))) :
    ∃ u α₁ β₁, evalRel mode specs s e ρ α β (.ok (u, α₁, β₁)) ∧
      evalRel mode specs s body (.cons u ρ) α₁ β₁ (.ok (v, α', β')) := by
  grind only [evalRel]

/-- `ite c t e` succeeds when `c` does and the branch it selects does. -/
theorem evalRel_ite_ok {τ : Ty} {c : Action S Γ .bool} {t e : Action S Γ τ} {v : τ.denote}
    (h : evalRel mode specs s (.ite c t e) ρ α β (.ok (v, α', β'))) :
    ∃ b α₁ β₁, evalRel mode specs s c ρ α β (.ok (b, α₁, β₁)) ∧
      if b = 1#1 then evalRel mode specs s t ρ α₁ β₁ (.ok (v, α', β'))
      else evalRel mode specs s e ρ α₁ β₁ (.ok (v, α', β')) := by
  grind only [evalRel]

/-- An operator succeeds when its operand does, with the operator applied
to the operand's value. -/
theorem evalRel_unop_ok {σ τ : Ty} {op : Unop σ τ} {a : Action S Γ σ} {v : τ.denote}
    (h : evalRel mode specs s (.unop op a) ρ α β (.ok (v, α', β'))) :
    ∃ u, evalRel mode specs s a ρ α β (.ok (u, α', β')) ∧ v = op.eval u := by
  grind only [evalRel]

/-- A binary operator succeeds when both operands do, the first first. -/
theorem evalRel_binop_ok {σ₁ σ₂ τ : Ty} {op : Binop σ₁ σ₂ τ} {a : Action S Γ σ₁}
    {b : Action S Γ σ₂} {v : τ.denote}
    (h : evalRel mode specs s (.binop op a b) ρ α β (.ok (v, α', β'))) :
    ∃ u₁ α₁ β₁ u₂, evalRel mode specs s a ρ α β (.ok (u₁, α₁, β₁)) ∧
      evalRel mode specs s b ρ α₁ β₁ (.ok (u₂, α', β')) ∧ v = op.eval u₁ u₂ := by
  grind only [evalRel]

/-- A value call succeeds when its argument does, with a result the
child relates to the argument in the state the invocation started in,
and, in `Mode.strict`, the method not called before; it leaves α as the
argument did and records the call in β. -/
theorem evalRel_callValue_ok {j : Fin S.length} {m : Fin S[j].2.values.length}
    {arg : Action S Γ S[j].2.values[m].arg} {v : S[j].2.values[m].ret.denote}
    (h : evalRel mode specs s (.callValue j m arg) ρ α β (.ok (v, α', β'))) :
    ∃ a β₁, evalRel mode specs s arg ρ α β (.ok (a, α', β₁)) ∧
      ¬(mode = .strict ∧ (j, m.val) ∈ β₁) ∧ (specs j).value m (s j) a v ∧
      β' = (j, m.val) :: β₁ := by
  grind only [evalRel]

/-- An action call succeeds when its argument does, on a child that has
had no action call in the invocation, with a successor state the child
relates to the argument; it records that state in α and leaves β as the
argument did. -/
theorem evalRel_callAction_ok {j : Fin S.length} {m : Fin S[j].2.actions.length}
    {arg : Action S Γ S[j].2.actions[m].arg} {v : BitVec 0}
    (h : evalRel mode specs s (.callAction j m arg) ρ α β (.ok (v, α', β'))) :
    ∃ a α₁, evalRel mode specs s arg ρ α β (.ok (a, α₁, β')) ∧ α₁ j = none ∧
      ∃ t, (specs j).action m (s j) a t ∧ α' = updateAt α₁ j (some t) := by
  grind only [evalRel]

/-- A rule that succeeds commits the α of an invocation of its body that
succeeds. -/
theorem runRuleRel_ok {r : Rule S} {t : SpecState specs}
    (h : runRuleRel mode specs r s (.ok t)) :
    ∃ u α₁ β₁, evalRel mode specs s r.body .nil (fun _ => none) [] (.ok (u, α₁, β₁)) ∧
      t = commitRel s α₁ := by
  grind only [runRuleRel]

/-- A value method that succeeds returns the value of an invocation of
its body that succeeds and makes no action call. -/
theorem runValueRel_ok {body : Body S} {m : Fin body.iface.values.length}
    {arg : body.iface.values[m].arg.denote} {v : body.iface.values[m].ret.denote}
    (h : runValueRel mode body specs m s arg (.ok v)) :
    ∃ α₁ β₁, evalRel mode specs s (body.values m) (.cons arg .nil) (fun _ => none) []
        (.ok (v, α₁, β₁)) ∧ firstWrittenRel α₁ = none := by
  grind only [runValueRel]

/-- An action method that succeeds commits the α of an invocation of its
body that succeeds. -/
theorem runActionRel_ok {body : Body S} {m : Fin body.iface.actions.length}
    {arg : body.iface.actions[m].arg.denote} {t : SpecState specs}
    (h : runActionRel mode body specs m s arg (.ok t)) :
    ∃ u α₁ β₁, evalRel mode specs s (body.actions m) (.cons arg .nil) (fun _ => none) []
        (.ok (u, α₁, β₁)) ∧ t = commitRel s α₁ := by
  grind only [runActionRel]

end Inversion

/-! ## The congruence over relational children -/

section Congruence

variable {specs₁ specs₂ : (j : Fin S.length) → Spec S[j].2}
  {φ : (j : Fin S.length) → (specs₁ j).State → (specs₂ j).State → Prop}

theorem specWrittenRel_none : SpecWrittenRel φ (fun _ => none) (fun _ => none) :=
  fun _ => ⟨⟨fun _ => rfl, fun _ => rfl⟩, fun _ _ h => nomatch h⟩

/-- **The key lemma** of the congruence, `Body.eval_sim` with relations:
an outcome `(v, α₁', β')` that an action may have over the specifications
`specs₁` from `s₁` it may have over `specs₂` from a related `s₂`, with the
same value and β and with related α. A value call may return the same by
the children's simulations, and an action call may succeed by them, with
a successor related up to internal steps of the child over `specs₂`. -/
theorem evalRel_sim (mode : Mode) (hφ : ∀ j, Spec.Simulation (specs₁ j) (specs₂ j) (φ j))
    (s₁ : SpecState specs₁) (s₂ : SpecState specs₂) (hs : ∀ j, φ j (s₁ j) (s₂ j)) {Γ : Ctx}
    {τ : Ty} (a : Action S Γ τ) :
    ∀ (ρ : Env Γ) (β : Called S) (α₁ : SpecWritten specs₁) (α₂ : SpecWritten specs₂)
      (v : τ.denote) (α₁' : SpecWritten specs₁) (β' : Called S),
      SpecWrittenRel φ α₁ α₂ → evalRel mode specs₁ s₁ a ρ α₁ β (.ok (v, α₁', β')) →
      ∃ α₂', evalRel mode specs₂ s₂ a ρ α₂ β (.ok (v, α₂', β')) ∧ SpecWrittenRel φ α₁' α₂' := by
  intro ρ β α₁ α₂ v α₁' β' hW h
  -- One case per constructor of `Action`: the method calls by the children's simulations, and
  -- every other case by `grind`, which unfolds `evalRel` and uses the induction hypotheses.
  induction a generalizing β α₁ α₂ α₁' β'
  case callValue j m arg ih =>
    -- A value call: the child's simulation may return the same result.
    obtain ⟨a, β₁, he, hβ, hv, rfl⟩ := evalRel_callValue_ok h
    obtain ⟨α₂', he₂, hW'⟩ := ih ρ β α₁ α₂ _ _ _ hW he
    refine ⟨α₂', ⟨.ok (a, α₂', β₁), he₂, ?_⟩, hW'⟩
    dsimp only
    rw [ite_eq_right hβ]
    exact .inl ⟨v, (hφ j).value _ _ _ _ _ (hs j) hv, rfl⟩
  case callAction j m arg ih =>
    -- An action call: the child's simulation gives a successor, and the two α stay related.
    obtain ⟨a, α₁₁, he, hnone, t₁, ht, rfl⟩ := evalRel_callAction_ok h
    obtain ⟨α₂₁, he₂, hW₁⟩ := ih ρ β α₁ α₂ _ _ _ hW he
    obtain ⟨t₂, t₂', ht₂, hsteps, hφt⟩ := (hφ j).action _ _ _ _ _ (hs j) ht
    have hnone₂ : α₂₁ j = none := (hW₁ j).1.mp hnone
    refine ⟨updateAt α₂₁ j (some t₂), ⟨.ok (a, α₂₁, β'), he₂, ?_⟩, ?_⟩
    · -- No action call on `j` over `specs₂` either; `v` is the unit.
      dsimp only
      rw [hnone₂, BitVec.eq_nil v]
      exact .inl ⟨t₂, ht₂, rfl⟩
    · unfold SpecWrittenRel at hW₁ ⊢
      grind
  all_goals grind only [evalRel]

/-- After an invocation over `specs₁` and the same invocation over
`specs₂`, the children over `specs₂` that received action calls catch up
by their own internal steps, as steps of the body. -/
theorem commitRel_sim (mode : Mode) (body : Body S) (s₁ : SpecState specs₁)
    (s₂ : SpecState specs₂) (hs : ∀ j, φ j (s₁ j) (s₂ j)) {α₁ : SpecWritten specs₁}
    {α₂ : SpecWritten specs₂} (hW : SpecWrittenRel φ α₁ α₂) :
    ∃ s₂', (body.denotRel mode specs₂).Steps (commitRel s₂ α₂) s₂' ∧
      ∀ j, φ j (commitRel s₁ α₁ j) (s₂' j) := by
  -- Child by child: one with no action call keeps its state, one with a call catches up by
  -- `SpecWrittenRel`; then all of them, as steps of the body.
  have H : ∀ j, ∃ t, (specs₂ j).Steps (commitRel s₂ α₂ j) t ∧ φ j (commitRel s₁ α₁ j) t := by
    intro j
    have := hW j
    cases h₁ : α₁ j <;> cases h₂ : α₂ j <;>
      grind only [commitRel, = Option.getD_some, = Option.getD_none, Spec.Steps.refl]
  obtain ⟨t, ht⟩ := Classical.axiomOfChoice H
  exact ⟨t, denotRel_steps_pi mode body specs₂ _ _ fun j => (ht j).1, fun j => (ht j).2⟩

/-- Related invocations made action calls on the same children, so on
none if one made none. -/
theorem firstWrittenRel_sim {α₁ : SpecWritten specs₁} {α₂ : SpecWritten specs₂}
    (hW : SpecWrittenRel φ α₁ α₂) (h : firstWrittenRel α₁ = none) : firstWrittenRel α₂ = none := by
  unfold firstWrittenRel at h ⊢
  rw [← h]
  congr 1
  funext j
  have := (hW j).1
  cases h₁ : α₁ j <;> cases h₂ : α₂ j <;> simp_all

/-- **Congruence over relational children** (Fjfj Theorem 6.2), with the
simulation explicit: the children's simulations, pointwise, are a
simulation of the body over `specs₁` by the body over `specs₂`. An
initial state and a reset of the body are chosen child by child. -/
theorem denotRel_simulation (mode : Mode) (body : Body S)
    (hφ : ∀ j, Spec.Simulation (specs₁ j) (specs₂ j) (φ j)) :
    Spec.Simulation (body.denotRel mode specs₁) (body.denotRel mode specs₂)
      fun s₁ s₂ => ∀ j, φ j (s₁ j) (s₂ j) where
  init := by
    intro s₁ hi
    obtain ⟨t, ht⟩ := Classical.axiomOfChoice fun j => (hφ j).init _ (hi j)
    exact ⟨t, fun j => (ht j).1, fun j => (ht j).2⟩
  value := by
    -- The method's body may succeed over `specs₂` with the same value, and makes action calls
    -- on the same children: none.
    intro s₁ s₂ m arg v hs h
    obtain ⟨α₁, β₁, he, hfirst⟩ := runValueRel_ok h
    obtain ⟨α₂, he₂, hW⟩ :=
      evalRel_sim mode hφ s₁ s₂ hs (body.values m) _ [] _ _ _ _ _ specWrittenRel_none he
    exact ⟨.ok (v, α₂, β₁), he₂, by simp only [firstWrittenRel_sim hW hfirst]⟩
  step := by
    rintro s₁ s₂ s₁' hs (⟨r, hr, hrun⟩ | ⟨j, u₁, hu, rfl⟩)
    · -- A rule of the body: its body may succeed over `specs₂`, which catch up.
      obtain ⟨u, α₁, β₁, he, rfl⟩ := runRuleRel_ok hrun
      obtain ⟨α₂, he₂, hW⟩ :=
        evalRel_sim mode hφ s₁ s₂ hs r.body .nil [] _ _ _ _ _ specWrittenRel_none he
      obtain ⟨s₂', hs₂', hφ'⟩ := commitRel_sim mode body s₁ s₂ hs hW
      exact ⟨s₂', .step (.inl ⟨r, hr, .ok (u, α₂, β₁), he₂, rfl⟩) hs₂', hφ'⟩
    · -- A child's step: the child's simulation matches it, as steps of the body.
      obtain ⟨t₂, hsteps, hφt⟩ := (hφ j).step _ _ _ (hs j) hu
      exact ⟨updateAt s₂ j t₂, denotRel_steps_lift mode body specs₂ j hsteps s₂ rfl,
        rel_updateAt φ s₁ s₂ j u₁ t₂ hs hφt⟩
  action := by
    -- The method's body may succeed over `specs₂`, which catch up.
    intro s₁ s₂ m arg s₁' hs h
    obtain ⟨u, α₁, β₁, he, rfl⟩ := runActionRel_ok h
    obtain ⟨α₂, he₂, hW⟩ :=
      evalRel_sim mode hφ s₁ s₂ hs (body.actions m) _ [] _ _ _ _ _ specWrittenRel_none he
    obtain ⟨s₂', hs₂', hφ'⟩ := commitRel_sim mode body s₁ s₂ hs hW
    exact ⟨commitRel s₂ α₂, s₂', ⟨.ok (u, α₂, β₁), he₂, rfl⟩, hs₂', hφ'⟩
  reset := by
    intro s₁ s₂ rs s₁' hs hr
    obtain ⟨t, ht⟩ := Classical.axiomOfChoice fun j => (hφ j).reset _ _ _ _ (hs j) (hr j)
    exact ⟨t, fun j => (ht j).1, fun j => (ht j).2⟩
  level := by
    intro s₁ s₂ rs b s₁' hs hl
    obtain ⟨t, ht⟩ := Classical.axiomOfChoice fun j => (hφ j).level _ _ _ _ _ (hs j) (hl j)
    exact ⟨t, fun j => (ht j).1, fun j => (ht j).2⟩
end Congruence

/-- **Refinement is a congruence for bodies over relational children**
(Fjfj Theorem 6.2): if every child's specification refines another, the
body over the first refines the body over the others, in either mode. -/
theorem denotRel_refines_denotRel (mode : Mode) (body : Body S)
    (specs₁ specs₂ : (j : Fin S.length) → Spec S[j].2)
    (h : ∀ j, (specs₁ j).Refines (specs₂ j)) :
    (body.denotRel mode specs₁).Refines (body.denotRel mode specs₂) :=
  ⟨_, denotRel_simulation mode body (φ := fun j => Classical.choose (h j))
    fun j => Classical.choose_spec (h j)⟩

/-! ## Over deterministic children, the relational semantics is the functional one -/

section OfDenot

/-- `Except.mapError` leaves successes alone. -/
theorem mapError_eq_ok {ε ε' α : Type} {f : ε → ε'} {x : Except ε α} {v : α} :
    x.mapError f = .ok v ↔ x = .ok v := by
  cases x <;> simp [Except.mapError]

/-- `Except.mapError` on a success. -/
private theorem mapError_ok {ε ε' α : Type} {f : ε → ε'} {a : α} :
    (Except.ok a : Except ε α).mapError f = .ok a := rfl

/-- `Except.mapError` on a failure. -/
private theorem mapError_error {ε ε' α : Type} {f : ε → ε'} {e : ε} :
    (Except.error e : Except ε α).mapError f = .error (f e) := rfl

/-- Over the specifications of denotations, the outcomes `evalRel` relates
are `eval`'s, up to why a child failed (`Failure.forgetCallee`): the
relational semantics is deterministic there, and the functional one. -/
theorem evalRel_ofDenot (mode : Mode) (subs : (j : Fin S.length) → Denot S[j].2)
    (s : State subs) {Γ : Ctx} {τ : Ty} (a : Action S Γ τ) :
    ∀ (ρ : Env Γ) (α : Written subs) (β : Called S)
      (o : Except Failure (τ.denote × Written subs × Called S)),
      evalRel mode (fun j => Spec.ofDenot (subs j)) s a ρ α β o ↔
        o = (eval mode subs s a ρ α β).mapError Failure.forgetCallee := by
  -- One case per equation of `eval` and per outcome of each call it makes: the induction
  -- hypotheses and the outcomes of the parts rewrite `evalRel`, and both sides compute.
  intro ρ α β
  fun_induction eval mode subs s a ρ α β
  all_goals
    intro o
    simp only [evalRel, exists_eq_left, mapError_ok, mapError_error, ite_true, ite_false, *] <;>
      simp_all [mapError_ok, Failure.forgetCallee]

/-- `runRuleRel` over the specifications of denotations is `runRule`, up
to why a child failed. -/
theorem runRuleRel_ofDenot (mode : Mode) (subs : (j : Fin S.length) → Denot S[j].2) (r : Rule S)
    (s : State subs) (o : Except Failure (State subs)) :
    runRuleRel mode (fun j => Spec.ofDenot (subs j)) r s o ↔
      o = (runRule mode subs r s).mapError Failure.forgetCallee := by
  simp only [runRuleRel, evalRel_ofDenot, exists_eq_left, runRule]
  rcases eval mode subs s r.body .nil (fun _ => none) [] with _ | ⟨v, α, β⟩ <;> exact Iff.rfl

/-- `runValueRel` over the specifications of denotations is `runValue`,
up to why a child failed. -/
theorem runValueRel_ofDenot (mode : Mode) (body : Body S)
    (subs : (j : Fin S.length) → Denot S[j].2) (m : Fin body.iface.values.length)
    (s : State subs) (arg : body.iface.values[m].arg.denote)
    (o : Except Failure body.iface.values[m].ret.denote) :
    runValueRel mode body (fun j => Spec.ofDenot (subs j)) m s arg o ↔
      o = (body.runValue mode subs m s arg).mapError Failure.forgetCallee := by
  simp only [runValueRel, evalRel_ofDenot, exists_eq_left, runValue]
  rcases eval mode subs s (body.values m) (.cons arg .nil) (fun _ => none) [] with _ | ⟨v, α, β⟩
  · exact Iff.rfl
  · -- `firstWrittenRel` and `firstWritten` are the same search.
    simp only [Except.mapError, firstWrittenRel, firstWritten]
    rcases List.find? (fun j => (α j).isSome) (List.finRange S.length) with _ | j <;> exact Iff.rfl

/-- `runActionRel` over the specifications of denotations is `runAction`,
up to why a child failed. -/
theorem runActionRel_ofDenot (mode : Mode) (body : Body S)
    (subs : (j : Fin S.length) → Denot S[j].2) (m : Fin body.iface.actions.length)
    (s : State subs) (arg : body.iface.actions[m].arg.denote) (o : Except Failure (State subs)) :
    runActionRel mode body (fun j => Spec.ofDenot (subs j)) m s arg o ↔
      o = (body.runAction mode subs m s arg).mapError Failure.forgetCallee := by
  simp only [runActionRel, evalRel_ofDenot, exists_eq_left, runAction]
  rcases eval mode subs s (body.actions m) (.cons arg .nil) (fun _ => none) []
    with _ | ⟨v, α, β⟩ <;> exact Iff.rfl

/-- A rule of the body's denotation, in the body's relational denotation
over its children's specifications: one of the body's rules is a rule
step, a lifted rule of a child an internal step of the child. -/
theorem denotRel_ofDenot_step (mode : Mode) (body : Body S)
    (subs : (j : Fin S.length) → Denot S[j].2) (s t : State subs) :
    (Spec.ofDenot (body.denot mode subs)).step s t ↔
      (body.denotRel mode fun j => Spec.ofDenot (subs j)).step s t := by
  constructor
  · rintro ⟨⟨name, f⟩, hm, hf⟩
    rcases List.mem_append.mp hm with hm | hm
    · -- One of the body's rules.
      obtain ⟨r, hr, ⟨⟩⟩ := List.mem_map.mp hm
      exact .inl ⟨r, hr, (runRuleRel_ofDenot mode subs r s _).mpr (by
        change runRule mode subs r s = .ok t at hf
        rw [hf]; rfl)⟩
    · -- A child's rule, lifted.
      obtain ⟨j, -, hj⟩ := List.mem_flatMap.mp hm
      obtain ⟨⟨n, g⟩, hg, ⟨⟩⟩ := List.mem_map.mp hj
      change liftRule subs j g s = .ok t at hf
      simp only [liftRule] at hf
      split at hf
      · contradiction
      rename_i u hu
      cases hf
      exact .inr ⟨j, u, ⟨(n, g), hg, hu⟩, rfl⟩
  · rintro (⟨r, hr, h⟩ | ⟨j, u, ⟨⟨n, g⟩, hg, hu⟩, rfl⟩)
    · have h' := mapError_eq_ok.mp ((runRuleRel_ofDenot mode subs r s _).mp h).symm
      exact ⟨(r.name, runRule mode subs r),
        List.mem_append_left _ (List.mem_map.mpr ⟨r, hr, rfl⟩), h'⟩
    · refine ⟨_, lifted_mem mode body subs j hg, ?_⟩
      change liftRule subs j g s = .ok (updateAt s j u)
      have hu' : g (s j) = .ok u := hu
      simp only [liftRule, hu']

/-- Over deterministic children, the functional denotation of a body
refines its relational denotation, with equality as the simulation. -/
theorem ofDenot_denot_simulation (mode : Mode) (body : Body S)
    (subs : (j : Fin S.length) → Denot S[j].2) :
    Spec.Simulation (Spec.ofDenot (body.denot mode subs))
      (body.denotRel mode fun j => Spec.ofDenot (subs j)) Eq where
  init := by
    rintro s rfl
    exact ⟨_, fun _ => rfl, rfl⟩
  value := by
    rintro s _ m arg v rfl h
    exact (runValueRel_ofDenot mode body subs m s arg _).mpr (by
      change body.runValue mode subs m s arg = .ok v at h
      rw [h]; rfl)
  step := by
    rintro s _ t rfl h
    exact ⟨t, Spec.Steps.single ((denotRel_ofDenot_step mode body subs s t).mp h), rfl⟩
  action := by
    rintro s _ m arg t rfl h
    refine ⟨t, t, (runActionRel_ofDenot mode body subs m s arg _).mpr ?_, .refl _, rfl⟩
    change body.runAction mode subs m s arg = .ok t at h
    rw [h]; rfl
  reset := by
    rintro s _ rs t rfl rfl
    exact ⟨_, fun _ => rfl, rfl⟩
  level := by
    rintro s _ rs b t rfl rfl
    exact ⟨_, fun _ => rfl, rfl⟩

/-- Over deterministic children, the relational denotation of a body
refines its functional denotation, with equality as the simulation. -/
theorem denotRel_ofDenot_simulation (mode : Mode) (body : Body S)
    (subs : (j : Fin S.length) → Denot S[j].2) :
    Spec.Simulation (body.denotRel mode fun j => Spec.ofDenot (subs j))
      (Spec.ofDenot (body.denot mode subs)) Eq where
  init := by
    intro s hi
    exact ⟨_, rfl, funext hi⟩
  value := by
    rintro s _ m arg v rfl h
    exact mapError_eq_ok.mp ((runValueRel_ofDenot mode body subs m s arg _).mp h).symm
  step := by
    rintro s _ t rfl h
    exact ⟨t, Spec.Steps.single ((denotRel_ofDenot_step mode body subs s t).mpr h), rfl⟩
  action := by
    rintro s _ m arg t rfl h
    exact ⟨t, t, mapError_eq_ok.mp ((runActionRel_ofDenot mode body subs m s arg _).mp h).symm,
      .refl _, rfl⟩
  reset := by
    intro s _ rs t rfl h
    exact ⟨t, funext h, rfl⟩
  level := by
    intro s _ rs b t rfl h
    exact ⟨t, funext h, rfl⟩

/-- **The relational semantics agrees with the functional one** over
deterministic children: the body's denotation refines its relational
denotation over the children's specifications (`Spec.ofDenot`). -/
theorem denot_refinesSpec_ofDenot (mode : Mode) (body : Body S)
    (subs : (j : Fin S.length) → Denot S[j].2) :
    RefinesSpec (body.denot mode subs) (body.denotRel mode fun j => Spec.ofDenot (subs j)) :=
  ⟨Eq, ofDenot_denot_simulation mode body subs⟩

/-- The converse of `denot_refinesSpec_ofDenot`: over deterministic
children, the relational denotation of a body refines the specification
of its denotation, so the two refine each other. -/
theorem denotRel_ofDenot_refines (mode : Mode) (body : Body S)
    (subs : (j : Fin S.length) → Denot S[j].2) :
    (body.denotRel mode fun j => Spec.ofDenot (subs j)).Refines
      (Spec.ofDenot (body.denot mode subs)) :=
  ⟨Eq, denotRel_ofDenot_simulation mode body subs⟩

end OfDenot

/-- **Refinement is a congruence with relational children** (Fjfj
Theorem 6.2 with axiomatic children): if every child's denotation refines
a relational specification, the body over the denotations refines the
body's relational denotation over the specifications, in either mode.
The body's denotation refines its relational denotation over the
children's own specifications (`denot_refinesSpec_ofDenot`), which
refines the one over the specifications they refine
(`denotRel_refines_denotRel`). -/
theorem denotRel_refines (mode : Mode) (body : Body S) (subs : (j : Fin S.length) → Denot S[j].2)
    (specs : (j : Fin S.length) → Spec S[j].2) (h : ∀ j, RefinesSpec (subs j) (specs j)) :
    RefinesSpec (body.denot mode subs) (body.denotRel mode specs) :=
  Spec.Refines.trans (denot_refinesSpec_ofDenot mode body subs)
    (denotRel_refines_denotRel mode body _ specs h)

end Body

/-! ## Module trees -/

namespace Module

/-- A node whose children refine specifications refines its body's
relational denotation over the specifications. -/
theorem denotRel_node_refines (mode : Mode) (O : Oracle) {S : Scope} (body : Body S)
    (children : (j : Fin S.length) → Module S[j].2) (specs : (j : Fin S.length) → Spec S[j].2)
    (h : ∀ j, RefinesSpec ((children j).denot mode O) (specs j)) :
    RefinesSpec ((node body children).denot mode O) (body.denotRel mode specs) :=
  Body.denotRel_refines mode body _ specs h

/-- **Replacing a child by a specification**: a node refines its body's
relational denotation over its children's specifications with child `k`'s
replaced by any specification `sp` that child refines. -/
theorem denotRel_replace_refines (mode : Mode) (O : Oracle) {S : Scope} (body : Body S)
    (children : (j : Fin S.length) → Module S[j].2) (k : Fin S.length) (sp : Spec S[k].2)
    (h : RefinesSpec ((children k).denot mode O) sp) :
    RefinesSpec ((node body children).denot mode O)
      (body.denotRel mode
        (updateAt (fun j => Spec.ofDenot ((children j).denot mode O)) k sp)) :=
  denotRel_node_refines mode O body children _ fun j => by
    by_cases hj : j = k
    · subst hj
      simpa using h
    · simpa [updateAt_ne _ _ hj] using RefinesSpec.refl _

end Module

end Tuna
