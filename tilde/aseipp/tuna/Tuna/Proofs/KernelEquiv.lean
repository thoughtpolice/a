-- SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
-- SPDX-License-Identifier: Apache-2.0

module

public import Tuna.Semantics.Equiv
public import Tuna.Opt.Local
public import Tuna.Proofs.Refinement
public import Tuna.Proofs.OraatTree

/-!
# Equivalences in the kernel

The kernel half of the optimizations ("Optimizations" in
`notes/design.md`), everything in `Mode.fjfj`; the cycle half is
`Tuna.Proofs.Equiv` and `Tuna.Proofs.Schedule`.

- Actions. `Action.EvalEquiv` is an equivalence (`refl`, `symm`,
  `trans`) and a congruence for every context of `Action` (`let_`,
  `seq`, `ite`, `unop`, `binop`, the arguments of `callValue` and
  `callAction`), so `Action.rewrite` with a rewrite that is an
  equivalence at every node is one (`Action.rewrite_evalEquiv`). The
  congruences rest on `Body.eval_fjfj_called`: in `Mode.fjfj` an
  evaluation's value and α do not depend on β.
- Bodies. Over the same children, parts whose rules are matched by rules
  with equivalent bodies, or never succeed, and whose method bodies are
  equivalent are simulated by equality (`Body.simulation_of_parts`):
  states are the same type, `Body.State subs`, and a simulation matches
  steps, not names. Hence `Body.kernelEquiv_of_parts` and
  `Body.mapActions_kernelEquiv`; the schedule is not part of the kernel
  denotation (`Body.denot_ofParts_schedule`).
- Passes. `Opt.foldConsts_kernelEquiv` (each `Opt.foldStep` is an
  equivalence), `Opt.dropDeadRules_kernelEquiv` (a dropped rule never
  succeeds, `Action.eval_alwaysFails`) and `Opt.swapDisjoint_kernelEquiv`
  (the pass is `BodyOpt.ScheduleOnly`).
- Designs. An optimization of the schedule only leaves a module's and a
  design's kernel denotation as it was (`Module.denot_applyTop`,
  `Design.denot_applyTop`), and ORAAT for the optimized design is a
  replay by the original's kernel (`Design.oraat_tree_applyTop`, for a
  design whose top is a node, where the states of the two designs are
  the same type by definition).
-/

@[expose] public section

namespace Tuna

/-! ## Results that agree -/

/-- Agreement composes, with the composed relation. -/
private theorem Agree.trans' {ε A B C : Type} {r₁ : A → B → Prop} {r₂ : B → C → Prop}
    {r₃ : A → C → Prop} {x : Except ε A} {y : Except ε B} {z : Except ε C}
    (h₁ : Agree r₁ x y) (h₂ : Agree r₂ y z) (hr : ∀ a b c, r₁ a b → r₂ b c → r₃ a c) :
    Agree r₃ x z := by
  cases x <;> cases y <;> cases z <;> simp_all only [Agree] <;> exact hr _ _ _ h₁ h₂

/-! ## Equivalent actions -/

namespace Body

variable {S : Scope}

/-- In `Mode.fjfj` β is recorded and never read: an evaluation from any
β has the value and α of one from any other. -/
theorem eval_fjfj_called (subs : (j : Fin S.length) → Denot S[j].2) (s : State subs)
    {Γ : Ctx} {τ : Ty} (a : Action S Γ τ) :
    ∀ (ρ : Env Γ) (α : Written subs) (β β' : Called S),
      Agree (fun r r' => r.1 = r'.1 ∧ r.2.1 = r'.2.1)
        (eval .fjfj subs s a ρ α β) (eval .fjfj subs s a ρ α β') := by
  induction a with
  | const | var | abort => intro ρ α β β'; simp [eval, Agree]
  | let_ x e body ihe ihb =>
    intro ρ α β β'
    rw [eval_let, eval_let]
    exact Agree.bind (ihe ρ α β β') fun r r' ⟨h₁, h₂⟩ => by rw [h₁, h₂]; exact ihb _ _ _ _
  | seq a b iha ihb =>
    intro ρ α β β'
    rw [eval_seq, eval_seq]
    exact Agree.bind (iha ρ α β β') fun r r' ⟨_, h₂⟩ => by rw [h₂]; exact ihb _ _ _ _
  | ite c t e ihc iht ihe =>
    intro ρ α β β'
    rw [eval_ite, eval_ite]
    refine Agree.bind (ihc ρ α β β') fun r r' ⟨h₁, h₂⟩ => ?_
    rw [h₁, h₂]
    split
    · exact iht _ _ _ _
    · exact ihe _ _ _ _
  | unop op a iha =>
    intro ρ α β β'
    rw [eval_unop, eval_unop]
    exact Agree.map (iha ρ α β β') fun r r' ⟨h₁, h₂⟩ => ⟨by rw [h₁], h₂⟩
  | binop op a b iha ihb =>
    intro ρ α β β'
    rw [eval_binop, eval_binop]
    refine Agree.bind (iha ρ α β β') fun r r' ⟨h₁, h₂⟩ => ?_
    rw [h₂]
    exact Agree.map (ihb _ _ _ _) fun q q' ⟨h₃, h₄⟩ => ⟨by rw [h₁, h₃], h₄⟩
  | callValue j m arg ih =>
    intro ρ α β β'
    rw [eval_callValue, eval_callValue]
    refine Agree.bind (ih ρ α β β') fun r r' ⟨h₁, h₂⟩ => ?_
    rw [h₁, h₂]
    exact Agree.map (Agree.refl _) fun x y h => ⟨h, rfl⟩
  | callAction j m arg ih =>
    intro ρ α β β'
    rw [eval_callAction, eval_callAction]
    refine Agree.bind (ih ρ α β β') fun r r' ⟨h₁, h₂⟩ => ?_
    rw [h₁, h₂]
    split
    · trivial
    · exact Agree.map (Agree.refl _) fun x y h => ⟨rfl, by rw [h]⟩

end Body

namespace Action.EvalEquiv

variable {S : Scope} {Γ : Ctx} {τ : Ty}

/-- Equivalent actions agree from any two β. -/
theorem called {a a' : Action S Γ τ} (h : EvalEquiv a a')
    (subs : (j : Fin S.length) → Denot S[j].2) (s : Body.State subs) (ρ : Env Γ)
    (α : Body.Written subs) (β β' : Body.Called S) :
    Agree (fun r r' => r.1 = r'.1 ∧ r.2.1 = r'.2.1)
      (Body.eval .fjfj subs s a ρ α β) (Body.eval .fjfj subs s a' ρ α β') :=
  Agree.trans' (h subs s ρ α β) (Body.eval_fjfj_called subs s a' ρ α β β')
    fun _ _ _ ⟨h₁, h₂⟩ ⟨h₃, h₄⟩ => ⟨h₁.trans h₃, h₂.trans h₄⟩

theorem refl (a : Action S Γ τ) : EvalEquiv a a := fun subs s ρ α β =>
  Agree.mono (Agree.refl _) fun _ _ h => ⟨by rw [h], by rw [h]⟩

theorem symm {a a' : Action S Γ τ} (h : EvalEquiv a a') : EvalEquiv a' a := fun subs s ρ α β =>
  Agree.mono (Agree.swap (h subs s ρ α β)) fun _ _ ⟨h₁, h₂⟩ => ⟨h₁.symm, h₂.symm⟩

theorem trans {a₁ a₂ a₃ : Action S Γ τ} (h₁₂ : EvalEquiv a₁ a₂) (h₂₃ : EvalEquiv a₂ a₃) :
    EvalEquiv a₁ a₃ := fun subs s ρ α β =>
  Agree.trans' (h₁₂ subs s ρ α β) (h₂₃ subs s ρ α β)
    fun _ _ _ ⟨h₁, h₂⟩ ⟨h₃, h₄⟩ => ⟨h₁.trans h₃, h₂.trans h₄⟩

/-- Actions that evaluate alike are equivalent. -/
theorem of_eval_eq {a a' : Action S Γ τ}
    (h : ∀ (subs : (j : Fin S.length) → Denot S[j].2) (s : Body.State subs) (ρ : Env Γ)
      (α : Body.Written subs) (β : Body.Called S),
      Body.eval .fjfj subs s a ρ α β = Body.eval .fjfj subs s a' ρ α β) :
    EvalEquiv a a' := fun subs s ρ α β => h subs s ρ α β ▸ refl a subs s ρ α β

theorem let_ {σ : Ty} (x : String) {e e' : Action S Γ σ} {b b' : Action S ((x, σ) :: Γ) τ}
    (he : EvalEquiv e e') (hb : EvalEquiv b b') : EvalEquiv (.let_ x e b) (.let_ x e' b') := by
  intro subs s ρ α β
  rw [Body.eval_let, Body.eval_let]
  exact Agree.bind (he subs s ρ α β) fun r r' ⟨h₁, h₂⟩ => by rw [h₁, h₂]; exact hb.called ..

theorem seq {a a' : Action S Γ .unit} {b b' : Action S Γ τ} (ha : EvalEquiv a a')
    (hb : EvalEquiv b b') : EvalEquiv (.seq a b) (.seq a' b') := by
  intro subs s ρ α β
  rw [Body.eval_seq, Body.eval_seq]
  exact Agree.bind (ha subs s ρ α β) fun r r' ⟨_, h₂⟩ => by rw [h₂]; exact hb.called ..

theorem ite {c c' : Action S Γ .bool} {t t' e e' : Action S Γ τ} (hc : EvalEquiv c c')
    (ht : EvalEquiv t t') (he : EvalEquiv e e') : EvalEquiv (.ite c t e) (.ite c' t' e') := by
  intro subs s ρ α β
  rw [Body.eval_ite, Body.eval_ite]
  refine Agree.bind (hc subs s ρ α β) fun r r' ⟨h₁, h₂⟩ => ?_
  rw [h₁, h₂]
  split
  · exact ht.called ..
  · exact he.called ..

theorem unop {σ : Ty} (op : Unop σ τ) {a a' : Action S Γ σ} (ha : EvalEquiv a a') :
    EvalEquiv (.unop op a) (.unop op a') := by
  intro subs s ρ α β
  rw [Body.eval_unop, Body.eval_unop]
  exact Agree.map (ha subs s ρ α β) fun r r' ⟨h₁, h₂⟩ => ⟨by rw [h₁], h₂⟩

theorem binop {σ₁ σ₂ : Ty} (op : Binop σ₁ σ₂ τ) {a a' : Action S Γ σ₁} {b b' : Action S Γ σ₂}
    (ha : EvalEquiv a a') (hb : EvalEquiv b b') : EvalEquiv (.binop op a b) (.binop op a' b') := by
  intro subs s ρ α β
  rw [Body.eval_binop, Body.eval_binop]
  refine Agree.bind (ha subs s ρ α β) fun r r' ⟨h₁, h₂⟩ => ?_
  rw [h₂]
  exact Agree.map (hb.called ..) fun q q' ⟨h₃, h₄⟩ => ⟨by rw [h₁, h₃], h₄⟩

theorem callValue (j : Fin S.length) (m : Fin S[j].2.values.length)
    {arg arg' : Action S Γ S[j].2.values[m].arg} (h : EvalEquiv arg arg') :
    EvalEquiv (.callValue j m arg) (.callValue j m arg') := by
  intro subs s ρ α β
  rw [Body.eval_callValue, Body.eval_callValue]
  refine Agree.bind (h subs s ρ α β) fun r r' ⟨h₁, h₂⟩ => ?_
  rw [h₁, h₂]
  exact Agree.map (Agree.refl _) fun x y h => ⟨h, rfl⟩

theorem callAction (j : Fin S.length) (m : Fin S[j].2.actions.length)
    {arg arg' : Action S Γ S[j].2.actions[m].arg} (h : EvalEquiv arg arg') :
    EvalEquiv (.callAction j m arg) (.callAction j m arg') := by
  intro subs s ρ α β
  rw [Body.eval_callAction, Body.eval_callAction]
  refine Agree.bind (h subs s ρ α β) fun r r' ⟨h₁, h₂⟩ => ?_
  rw [h₁, h₂]
  split
  · trivial
  · exact Agree.map (Agree.refl _) fun x y h => ⟨rfl, by rw [h]⟩

end Action.EvalEquiv

namespace Action

variable {S : Scope}

/-- A rewrite that is an equivalence at every node is one everywhere. -/
theorem rewrite_evalEquiv (f : {Γ : Ctx} → {τ : Ty} → Action S Γ τ → Action S Γ τ)
    (hf : ∀ {Γ τ} (a : Action S Γ τ), EvalEquiv a (f a)) {Γ : Ctx} {τ : Ty}
    (a : Action S Γ τ) : EvalEquiv a (rewrite f a) := by
  induction a with
  | const | var | abort => exact hf _
  | let_ x e b ihe ihb => exact (EvalEquiv.let_ x ihe ihb).trans (hf _)
  | seq a b iha ihb => exact (EvalEquiv.seq iha ihb).trans (hf _)
  | ite c t e ihc iht ihe => exact (EvalEquiv.ite ihc iht ihe).trans (hf _)
  | unop op a iha => exact (EvalEquiv.unop op iha).trans (hf _)
  | binop op a b iha ihb => exact (EvalEquiv.binop op iha ihb).trans (hf _)
  | callValue j m arg ih => exact (EvalEquiv.callValue j m ih).trans (hf _)
  | callAction j m arg ih => exact (EvalEquiv.callAction j m ih).trans (hf _)

end Action

/-! ## Bodies -/

namespace Body

variable {S : Scope} {I : Interface}

/-- Over the same children, parts `p'` are simulated by parts `p`, with
equal states, when every rule of `p'` never succeeds or is matched by a
rule of `p` with an equivalent body, and their method bodies are
equivalent. Names play no part: a simulation matches steps, not names. -/
theorem simulation_of_parts (subs : (j : Fin S.length) → Denot S[j].2) (p p' : Parts S I)
    (hrules : ∀ r' ∈ p'.rules, (∀ s t, runRule .fjfj subs r' s ≠ .ok t) ∨
      ∃ r ∈ p.rules, Action.EvalEquiv r'.body r.body)
    (hvalues : ∀ m, Action.EvalEquiv (p'.values m) (p.values m))
    (hactions : ∀ m, Action.EvalEquiv (p'.actions m) (p.actions m)) :
    Denot.Simulation ((ofParts I p').denot .fjfj subs) ((ofParts I p).denot .fjfj subs) Eq where
  init := rfl
  value := by
    -- The two bodies end with the same value and α, so the same `firstWritten`.
    rintro s _ m arg v rfl h
    change runValue .fjfj (ofParts I p') subs m s arg = .ok v at h
    change runValue .fjfj (ofParts I p) subs m s arg = .ok v
    have hA : Agree (fun r r' => r.1 = r'.1 ∧ r.2.1 = r'.2.1)
        (eval .fjfj subs s ((ofParts I p').values m) (.cons arg .nil) (fun _ => none) [])
        (eval .fjfj subs s ((ofParts I p).values m) (.cons arg .nil) (fun _ => none) []) :=
      hvalues m subs s _ _ _
    simp only [runValue] at h ⊢
    split at h
    · contradiction
    rename_i v₁ α₁ β₁ he
    rw [he] at hA
    obtain ⟨⟨v₂, α₂, β₂⟩, hk, h₁, h₂⟩ := Agree.of_ok hA
    simp only at h₁ h₂
    subst h₁ h₂
    rw [hk]
    exact h
  rule := by
    rintro s _ name f s' rfl hm hf
    rcases List.mem_append.mp hm with hm | hm
    · -- A rule of `p'`: it failed if it is dead, else a rule of `p` takes the same step.
      obtain ⟨r', hr', ⟨⟩⟩ := List.mem_map.mp hm
      rcases hrules r' hr' with hdead | ⟨r, hr, heq⟩
      · exact absurd hf (hdead _ _)
      refine ⟨s', Denot.Steps.single (List.mem_append_left _ (List.mem_map.mpr ⟨r, hr, rfl⟩)) ?_,
        rfl⟩
      change runRule .fjfj subs r' s = .ok s' at hf
      change runRule .fjfj subs r s = .ok s'
      have hA := heq subs s .nil (fun _ => none) []
      simp only [runRule] at hf ⊢
      split at hf
      · contradiction
      rename_i u α₁ β₁ he
      cases hf
      rw [he] at hA
      obtain ⟨⟨v₂, α₂, β₂⟩, hk, -, h₂⟩ := Agree.of_ok hA
      simp only at h₂
      subst h₂
      rw [hk]
    · -- A child's rule, lifted: the same rule of both.
      exact ⟨s', Denot.Steps.single (List.mem_append_right _ hm) hf, rfl⟩
  action := by
    -- The two bodies end with the same α, so commit to the same state.
    rintro s _ m arg s' rfl h
    change runAction .fjfj (ofParts I p') subs m s arg = .ok s' at h
    have hA : Agree (fun r r' => r.1 = r'.1 ∧ r.2.1 = r'.2.1)
        (eval .fjfj subs s ((ofParts I p').actions m) (.cons arg .nil) (fun _ => none) [])
        (eval .fjfj subs s ((ofParts I p).actions m) (.cons arg .nil) (fun _ => none) []) :=
      hactions m subs s _ _ _
    refine ⟨s', s', ?_, .refl _, rfl⟩
    change runAction .fjfj (ofParts I p) subs m s arg = .ok s'
    simp only [runAction] at h ⊢
    split at h
    · contradiction
    rename_i u α₁ β₁ he
    cases h
    rw [he] at hA
    obtain ⟨⟨v₂, α₂, β₂⟩, hk, -, h₂⟩ := Agree.of_ok hA
    simp only at h₂
    subst h₂
    rw [hk]
  reset := by rintro s _ rs rfl; rfl

/-- `simulation_of_parts` as a refinement. -/
theorem refines_of_parts (subs : (j : Fin S.length) → Denot S[j].2) (p p' : Parts S I)
    (hrules : ∀ r' ∈ p'.rules, (∀ s t, runRule .fjfj subs r' s ≠ .ok t) ∨
      ∃ r ∈ p.rules, Action.EvalEquiv r'.body r.body)
    (hvalues : ∀ m, Action.EvalEquiv (p'.values m) (p.values m))
    (hactions : ∀ m, Action.EvalEquiv (p'.actions m) (p.actions m)) :
    ((ofParts I p').denot .fjfj subs).Refines ((ofParts I p).denot .fjfj subs) :=
  ⟨Eq, simulation_of_parts subs p p' hrules hvalues hactions⟩

/-- Parts whose rules, position by position, and methods have equivalent
bodies mean the same to the kernel. -/
theorem kernelEquiv_of_parts (subs : (j : Fin S.length) → Denot S[j].2) (p p' : Parts S I)
    (hlen : p'.rules.length = p.rules.length)
    (hrules : ∀ (i : Nat) (h : i < p.rules.length) (h' : i < p'.rules.length),
      Action.EvalEquiv p.rules[i].body p'.rules[i].body)
    (hvalues : ∀ m, Action.EvalEquiv (p.values m) (p'.values m))
    (hactions : ∀ m, Action.EvalEquiv (p.actions m) (p'.actions m)) :
    KernelEquiv subs p p' := by
  refine ⟨refines_of_parts subs p p' (fun r' hr' => .inr ?_) (fun m => (hvalues m).symm)
      (fun m => (hactions m).symm),
    refines_of_parts subs p' p (fun r hr => .inr ?_) hvalues hactions⟩
  · obtain ⟨i, h', rfl⟩ := List.mem_iff_getElem.mp hr'
    exact ⟨p.rules[i], List.getElem_mem _, (hrules i (hlen ▸ h') h').symm⟩
  · obtain ⟨i, h, rfl⟩ := List.mem_iff_getElem.mp hr
    exact ⟨p'.rules[i], List.getElem_mem _, hrules i h (hlen ▸ h)⟩

/-- Rewriting every rule and method body by an equivalence keeps the
kernel's meaning. -/
theorem mapActions_kernelEquiv (subs : (j : Fin S.length) → Denot S[j].2)
    (f : {Γ : Ctx} → {τ : Ty} → Action S Γ τ → Action S Γ τ)
    (hf : ∀ {Γ τ} (a : Action S Γ τ), Action.EvalEquiv a (f a)) (p : Parts S I) :
    KernelEquiv subs p (p.mapActions f) :=
  kernelEquiv_of_parts subs p _ (by simp [Parts.mapActions, Parts.withRules])
    (fun i h h' => by simp only [Parts.mapActions, Parts.withRules, List.getElem_map]; exact hf _)
    (fun _ => hf _) (fun _ => hf _)

/-- A value method does not look at the schedule. -/
theorem runValue_schedule (mode : Mode) (subs : (j : Fin S.length) → Denot S[j].2)
    (p : Parts S I) (sch : String → List (SchedItem S I p.rules.length)) :
    (ofParts I { p with schedule := sch }).runValue mode subs =
      (ofParts I p).runValue mode subs := by
  funext m s arg
  simp only [runValue, ofParts]
  -- The two sides differ in the motives of their matches only.
  generalize eval mode subs s (p.values m) (.cons arg .nil) (fun _ => none) [] = r
  rcases r with _ | ⟨v, α, _⟩
  · rfl
  · generalize firstWritten α = w
    cases w <;> rfl

/-- A body's kernel denotation does not look at its schedule. -/
theorem denot_ofParts_schedule (mode : Mode) (subs : (j : Fin S.length) → Denot S[j].2)
    (p : Parts S I) (sch : String → List (SchedItem S I p.rules.length)) :
    (ofParts I { p with schedule := sch }).denot mode subs = (ofParts I p).denot mode subs := by
  simp only [denot, runValue_schedule]
  rfl

/-- Parts that differ in their schedules only mean the same to the
kernel. -/
theorem kernelEquiv_schedule (subs : (j : Fin S.length) → Denot S[j].2) (p : Parts S I)
    (sch : String → List (SchedItem S I p.rules.length)) :
    KernelEquiv subs p { p with schedule := sch } := by
  unfold KernelEquiv
  rw [denot_ofParts_schedule]
  exact ⟨Denot.Refines.refl _, Denot.Refines.refl _⟩

end Body

/-! ## Optimizations of the schedule only -/

/-- The optimization changes the schedules of the parts only: what the
kernel never looks at. -/
def BodyOpt.ScheduleOnly (o : BodyOpt) : Prop :=
  ∀ {S : Scope} {I : Interface} (p : Body.Parts S I), ∃ sch, o p = { p with schedule := sch }

/-! ## Actions that always fail -/

/-- An action that always fails fails, whatever it runs from. -/
theorem Action.eval_alwaysFails {S : Scope} (mode : Mode)
    (subs : (j : Fin S.length) → Denot S[j].2) (s : Body.State subs) {Γ : Ctx} {τ : Ty}
    (a : Action S Γ τ) (h : a.alwaysFails = true)
    (ρ : Env Γ) (α : Body.Written subs) (β : Body.Called S) :
    ∃ f, Body.eval mode subs s a ρ α β = .error f := by
  suffices H : ∀ r, Body.eval mode subs s a ρ α β ≠ .ok r by
    cases he : Body.eval mode subs s a ρ α β with
    | error f => exact ⟨f, rfl⟩
    | ok r => exact absurd he (H r)
  intro r
  fun_induction Body.eval mode subs s a ρ α β
  all_goals grind [Body.eval, Action.alwaysFails]

/-! ## The passes -/

namespace Opt

variable {S : Scope} {I : Interface}

/-- Each rewrite of constant folding is an equivalence. -/
theorem foldStep_evalEquiv {Γ : Ctx} {τ : Ty} (a : Action S Γ τ) :
    Action.EvalEquiv a (foldStep a) := by
  fun_cases foldStep a
  -- The folding of a binary operator on constants, and the last case, are
  -- left as `foldStep` of the action: their equations assume the action is
  -- no concatenation (and none of the earlier cases), which only the
  -- hypotheses `fun_cases` names discharge.
  all_goals first
    | exact Action.EvalEquiv.refl _
    | (apply Action.EvalEquiv.of_eval_eq; intros; grind [Body.eval, foldStep])
    | (rw [foldStep.eq_3 _ _ _ _ _ _ _ ‹_›]; apply Action.EvalEquiv.of_eval_eq; intros
       grind [Body.eval])
    | (rw [foldStep.eq_6 _ _ _ ‹_› ‹_› ‹_› ‹_› ‹_›]; exact Action.EvalEquiv.refl _)

/-- **Constant folding** keeps the kernel's meaning. -/
theorem foldConsts_kernelEquiv (subs : (j : Fin S.length) → Denot S[j].2) (p : Body.Parts S I) :
    Body.KernelEquiv subs p (foldConsts p) :=
  Body.mapActions_kernelEquiv subs _ (Action.rewrite_evalEquiv _ foldStep_evalEquiv) p

/-- **Dropping dead rules** keeps the kernel's meaning: a kept rule is a
rule of the original, and a dropped one never succeeds. -/
theorem dropDeadRules_kernelEquiv (subs : (j : Fin S.length) → Denot S[j].2)
    (p : Body.Parts S I) : Body.KernelEquiv subs p (dropDeadRules p) := by
  have hmem : ∀ r', r' ∈ (dropDeadRules p).rules ↔
      ∃ i : Fin p.rules.length, p.rules[i].body.alwaysFails = false ∧ p.rules[i] = r' := by
    intro r'
    simp only [dropDeadRules, Body.Parts.filterRules, Body.Parts.withRules, List.mem_filterMap,
      List.mem_finRange, true_and]
    grind
  refine ⟨Body.refines_of_parts subs p _ (fun r' hr' => .inr ?_)
      (fun _ => Action.EvalEquiv.refl _) (fun _ => Action.EvalEquiv.refl _),
    Body.refines_of_parts subs _ p (fun r hr => ?_)
      (fun _ => Action.EvalEquiv.refl _) (fun _ => Action.EvalEquiv.refl _)⟩
  · -- A kept rule is a rule of `p`.
    obtain ⟨i, -, rfl⟩ := (hmem r').mp hr'
    exact ⟨p.rules[i], List.getElem_mem _, Action.EvalEquiv.refl _⟩
  · -- A rule of `p` is dead or kept.
    obtain ⟨i, h, rfl⟩ := List.mem_iff_getElem.mp hr
    cases hk : p.rules[i].body.alwaysFails
    · exact .inr ⟨p.rules[i], (hmem _).mpr ⟨⟨i, h⟩, hk, rfl⟩, Action.EvalEquiv.refl _⟩
    · refine .inl fun s t he => ?_
      obtain ⟨f, hf⟩ := Action.eval_alwaysFails .fjfj subs s _ hk .nil (fun _ => none) []
      simp [Body.runRule, hf] at he

/-- `swapDisjoint` changes the schedule only, or nothing. -/
theorem swapDisjoint_scheduleOnly (c : String) (k : Nat) :
    BodyOpt.ScheduleOnly (swapDisjoint c k) := by
  intro S I p
  unfold swapDisjoint
  dsimp only
  split
  · split
    · exact ⟨_, rfl⟩
    · exact ⟨p.schedule, rfl⟩
  · exact ⟨p.schedule, rfl⟩

/-- **Swapping two disjoint rules** keeps the kernel's meaning, which has
no schedule. -/
theorem swapDisjoint_kernelEquiv (subs : (j : Fin S.length) → Denot S[j].2) (c : String)
    (k : Nat) (p : Body.Parts S I) : Body.KernelEquiv subs p (swapDisjoint c k p) := by
  obtain ⟨sch, h⟩ := swapDisjoint_scheduleOnly c k p
  rw [show swapDisjoint c k p = _ from h]
  exact Body.kernelEquiv_schedule subs p sch

end Opt

/-! ## Designs -/

/-- A node whose body is `p` with another schedule means to the kernel
what the node with `p` does. -/
theorem Module.denot_node_schedule {S : Scope} {I : Interface} (mode : Mode) (O : Oracle)
    (p : Body.Parts S I) (cs : (j : Fin S.length) → Module S[j].2) {q : Body.Parts S I}
    (hq : ∃ sch, q = { p with schedule := sch }) :
    (Module.node (Body.ofParts I q) cs).denot mode O =
      (Module.node (Body.ofParts I p) cs).denot mode O := by
  obtain ⟨sch, rfl⟩ := hq
  simp only [Module.denot, Module.denotOn, Denot.toOn, Denot.On.toDenot, Body.denot,
    Body.runValue_schedule]
  rfl

/-- A module's kernel denotation, with the body of its top node changed by
an optimization of the schedule only, is the module's. -/
theorem Module.denot_applyTop (o : BodyOpt)
    (ho : o.ScheduleOnly)
    (mode : Mode) (O : Oracle) {I : Interface} (M : Module I) :
    (M.applyTop o).denot mode O = M.denot mode O := by
  cases M with
  | node b cs => exact Module.denot_node_schedule mode O b.parts cs (ho b.parts)
  | _ => rfl

/-- `Module.denot_applyTop` for designs. -/
theorem Design.denot_applyTop (o : BodyOpt)
    (ho : o.ScheduleOnly)
    (mode : Mode) (O : Oracle) (D : Design) : (D.applyTop o).denot mode O = D.denot mode O :=
  Module.denot_applyTop o ho mode O D.top

/-- `replays_schedule` by recursion on the run. -/
private theorem Design.replays_schedule_aux {S : Scope} {I : Interface} (name : String)
    (clocks : List String) (resets : List ResetDecl) (p : Body.Parts S I)
    (sch : String → List (SchedItem S I p.rules.length))
    (cs : (j : Fin S.length) → Module S[j].2) (mode : Mode) (O : Oracle) :
    ∀ {steps : List (TickStep I)}
      {s s' : (Design.mk name clocks resets I (.node (Body.ofParts I p) cs)).State O},
      Replays mode O (Design.mk name clocks resets I
        (.node (Body.ofParts I { p with schedule := sch }) cs)) steps s s' →
      Replays mode O (Design.mk name clocks resets I (.node (Body.ofParts I p) cs)) steps s s'
  | _, _, _, .nil _ => .nil _
  | _, _, _, .fire hf h =>
    -- The rules of the body with the other schedule are the body's.
    .fire (by
        -- `fire` matches on the lookup with the design as a parameter: split both matches.
        simp only [fire, Design.denot, Module.denot, Denot.On.toDenot, Module.denotOn, Denot.toOn,
          Body.denot, Body.ofParts] at hf ⊢
        split at hf
        · rename_i f hl
          split
          · rename_i f' hl'
            obtain rfl := Option.some.inj (hl.symm.trans hl')
            exact hf
          · rename_i hl'
            cases hl.symm.trans hl'
        · cases hf)
      (Design.replays_schedule_aux name clocks resets p sch cs mode O h)
  | _, _, _, .action ha h =>
    .action ha (Design.replays_schedule_aux name clocks resets p sch cs mode O h)
  | _, _, _, .value hv h =>
    -- The value method of the body with the other schedule is the body's.
    .value ((congrFun (congrFun (congrFun (Body.runValue_schedule mode _ p sch) _) _) _).symm.trans
      hv) (Design.replays_schedule_aux name clocks resets p sch cs mode O h)
  | _, _, _, .reset h => .reset (Design.replays_schedule_aux name clocks resets p sch cs mode O h)

/-- A kernel run of a design whose top body is `p` with another schedule
is a run of the design whose top body is `p`: their states are the same,
and so are their rules, methods and resets. -/
theorem Design.replays_schedule {S : Scope} {I : Interface} (name : String)
    (clocks : List String) (resets : List ResetDecl) (p : Body.Parts S I)
    (cs : (j : Fin S.length) → Module S[j].2) {q : Body.Parts S I}
    (hq : ∃ sch, q = { p with schedule := sch }) {mode : Mode} {O : Oracle}
    {steps : List (TickStep I)}
    {s s' : (Design.mk name clocks resets I (.node (Body.ofParts I p) cs)).State O}
    (h : Replays mode O (Design.mk name clocks resets I (.node (Body.ofParts I q) cs)) steps s
      s') :
    Replays mode O (Design.mk name clocks resets I (.node (Body.ofParts I p) cs)) steps s s' := by
  obtain ⟨sch, rfl⟩ := hq
  exact replays_schedule_aux name clocks resets p sch cs mode O h

/-- **ORAAT for an optimization of the schedule only** (`Design.oraat_tree`):
every tick of a node-shaped design whose top body's schedule an
optimization changed, under `oraat_tree`'s hypotheses for the optimized
design (the externs and the rule names are the original's), is replayed
by the original's kernel, from the state the tick starts in to the state
it commits. -/
theorem Design.oraat_tree_applyTop (o : BodyOpt)
    (ho : o.ScheduleOnly)
    (O : Oracle) {S : Scope} {I : Interface} (name : String) (clocks : List String)
    (resets : List ResetDecl) (p : Body.Parts S I) (cs : (j : Fin S.length) → Module S[j].2)
    (hno : Design.externs ⟨name, clocks, resets, I, .node (Body.ofParts I p) cs⟩ = [])
    (hwf : (Design.applyTop o ⟨name, clocks, resets, I, .node (Body.ofParts I p) cs⟩).WF)
    (hnames : (Design.ruleNames ⟨name, clocks, resets, I, .node (Body.ofParts I p) cs⟩).Nodup)
    {c : String} (hc : c ∈ clocks) {rs : String → Bool}
    (hres : ∀ d ∈ resets, rs d.name = true → d.clock = c) (env : TickEnv I)
    (R : (j : Fin S.length) → (cs j).State O) :
    Replays .fjfj O ⟨name, clocks, resets, I, .node (Body.ofParts I p) cs⟩
      ((Design.applyTop o ⟨name, clocks, resets, I, .node (Body.ofParts I p) cs⟩).tickSteps
        .fjfj O c env R rs)
      R ((Design.applyTop o ⟨name, clocks, resets, I, .node (Body.ofParts I p) cs⟩).tick
        .fjfj O c env R rs).1 := by
  obtain ⟨sch, h⟩ := ho (Body.ofParts I p).parts
  have hnames' : (Design.applyTop o ⟨name, clocks, resets, I,
      .node (Body.ofParts I p) cs⟩).ruleNames.Nodup := by
    simp only [Design.ruleNames, Design.rules, Design.applyTop, Module.applyTop, Body.apply,
      Module.rules] at hnames ⊢
    rw [h]
    exact hnames
  exact replays_schedule name clocks resets (Body.ofParts I p).parts cs
    (q := o (Body.ofParts I p).parts) ⟨sch, h⟩
    (Design.oraat_tree O
      (Design.applyTop o ⟨name, clocks, resets, I, .node (Body.ofParts I p) cs⟩) hno hwf hnames' hc
      hres env R)

end Tuna

/--
info: 'Tuna.Opt.foldConsts_kernelEquiv' depends on axioms:
[propext, Classical.choice, Quot.sound]
-/
#guard_msgs (whitespace := lax) in
#print axioms Tuna.Opt.foldConsts_kernelEquiv

/--
info: 'Tuna.Opt.dropDeadRules_kernelEquiv' depends on axioms:
[propext, Classical.choice, Quot.sound]
-/
#guard_msgs (whitespace := lax) in
#print axioms Tuna.Opt.dropDeadRules_kernelEquiv
