-- SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
-- SPDX-License-Identifier: Apache-2.0

module

public import Tuna.Semantics.Equiv
public import Tuna.Opt.Local
public import Tuna.Proofs.Semantics

/-!
# Equivalences within a cycle

The cycle half of the framework of "Optimizations" in `notes/design.md`:
each relation of `Tuna.Semantics.Equiv` on the cycle semantics
(`Mode.fjfj`) is a congruence for the contexts above it, up to a tick of
the design and a run of cycle events.

- Actions: `Action.CycleEquiv` is an equivalence (`refl`, `symm`,
  `trans`) and a congruence for every context of `Action` (`let_`, `seq`,
  `ite`, `unop`, `binop`, the arguments of `callValue` and `callAction`),
  since a run in `Mode.fjfj` does not depend on β (`cycleEval_beta`); so
  `Action.rewrite f` is a cycle equivalence when `f` is one at every node
  (`Action.rewrite_cycleEquiv`); the same holds at the body's own
  children (`Action.CycleEquivOn`, `Action.rewrite_cycleEquivOn`).
- Bodies over the same children: parts with rules of the same names and
  equivalent bodies, equivalent method bodies, and the same schedules up to
  the rule indices' cast (`SchedItem.castRules`) run every item of a
  schedule the same (`Body.runItem_congr`, under `Body.SameAcc`: the same
  log, results and rules run up to failures), hence every schedule
  (`Body.Parts.runSchedule_congr`), so they are tick-equivalent and run
  the same rules (`Body.Parts.tickEquiv_of_congr`, `sameFired_of_congr`);
  `Body.Parts.mapActions` by a cycle equivalence makes such parts
  (`mapActions_tickEquiv`, `mapActions_sameFired`). All of this asks of
  the bodies only that they run alike over the body's own children
  (`Action.CycleEquivOn`), which a `CycleEquiv` does (`CycleEquiv.on`).
- The design: a node top with tick-equivalent parts ticks to the same
  state, log and results (`Design.applyTop_tick_node`), reports the same
  rules with `SameFired` (`applyTop_fired_node`), starts in the same state
  and resets the same, so it runs the same over any list of cycle events
  (`Design.runCycles_node`); for any design and an optimization that is a
  tick equivalence everywhere, `Design.applyTop_tick` and
  `Design.applyTop_fired` (states related by `HEq`, since the two state
  types agree only after a case on the top module).
- Constant folding: each `Opt.foldStep` is a cycle equivalence, so
  `Opt.foldConsts` makes tick-equivalent parts that run the same rules
  (`Opt.foldConsts_tickEquiv`, `Opt.foldConsts_sameFired`).

The kernel half (`Action.EvalEquiv`, `Body.KernelEquiv`) is in
`Tuna.Proofs.KernelEquiv`, and commuting schedule items in
`Tuna.Proofs.Schedule`.
-/

@[expose] public section

namespace Tuna

/-! ## Actions -/

namespace Action

variable {S : Scope}

namespace CycleEquiv

variable {Γ : Ctx} {τ : Ty}

@[refl] theorem refl (a : Action S Γ τ) : CycleEquiv a a := by
  intro O children inv R L ρ ℓ α β
  exact (Agree.refl _).mono fun _ _ h => by subst h; exact ⟨rfl, rfl, rfl⟩

theorem symm {a a' : Action S Γ τ} (h : CycleEquiv a a') : CycleEquiv a' a := by
  intro O children inv R L ρ ℓ α β
  exact (h O children inv R L ρ ℓ α β).swap.mono fun _ _ ⟨h₁, h₂, h₃⟩ =>
    ⟨h₁.symm, h₂.symm, h₃.symm⟩

theorem trans {a a' a'' : Action S Γ τ} (h₁ : CycleEquiv a a') (h₂ : CycleEquiv a' a'') :
    CycleEquiv a a'' := by
  intro O children inv R L ρ ℓ α β
  exact SameRun.agree_trans (h₁ O children inv R L ρ ℓ α β) (h₂ O children inv R L ρ ℓ α β)

/-! ### A congruence for every context -/

theorem let_ {σ : Ty} (x : String) {e e' : Action S Γ σ} {body body' : Action S ((x, σ) :: Γ) τ}
    (he : CycleEquiv e e') (hb : CycleEquiv body body') :
    CycleEquiv (.let_ x e body) (.let_ x e' body') := by
  intro O children inv R L ρ ℓ α β
  rw [Body.cycleEval_let, Body.cycleEval_let]
  exact SameRun.agree_bind (he ..) fun v ℓ α β β' =>
    SameRun.agree_trans (hb O children inv R L (.cons v ρ) ℓ α β) (cycleEval_beta ..)

theorem seq {a a' : Action S Γ .unit} {b b' : Action S Γ τ} (ha : CycleEquiv a a')
    (hb : CycleEquiv b b') : CycleEquiv (.seq a b) (.seq a' b') := by
  intro O children inv R L ρ ℓ α β
  rw [Body.cycleEval_seq, Body.cycleEval_seq]
  exact SameRun.agree_bind (ha ..) fun _ ℓ α β β' =>
    SameRun.agree_trans (hb O children inv R L ρ ℓ α β) (cycleEval_beta ..)

theorem ite {c c' : Action S Γ .bool} {t t' e e' : Action S Γ τ} (hc : CycleEquiv c c')
    (ht : CycleEquiv t t') (he : CycleEquiv e e') : CycleEquiv (.ite c t e) (.ite c' t' e') := by
  intro O children inv R L ρ ℓ α β
  rw [Body.cycleEval_ite, Body.cycleEval_ite]
  refine SameRun.agree_bind (hc ..) fun v ℓ α β β' => ?_
  split
  · exact SameRun.agree_trans (ht O children inv R L ρ ℓ α β) (cycleEval_beta ..)
  · exact SameRun.agree_trans (he O children inv R L ρ ℓ α β) (cycleEval_beta ..)

theorem unop {σ : Ty} (op : Unop σ τ) {a a' : Action S Γ σ} (ha : CycleEquiv a a') :
    CycleEquiv (.unop op a) (.unop op a') := by
  intro O children inv R L ρ ℓ α β
  rw [Body.cycleEval_unop, Body.cycleEval_unop]
  exact (ha ..).map fun _ _ ⟨h₁, h₂, h₃⟩ => by simp [h₁, h₂, h₃]

theorem binop {σ₁ σ₂ : Ty} (op : Binop σ₁ σ₂ τ) {a a' : Action S Γ σ₁} {b b' : Action S Γ σ₂}
    (ha : CycleEquiv a a') (hb : CycleEquiv b b') :
    CycleEquiv (.binop op a b) (.binop op a' b') := by
  intro O children inv R L ρ ℓ α β
  rw [Body.cycleEval_binop, Body.cycleEval_binop]
  refine SameRun.agree_bind (ha ..) fun v ℓ α β β' => ?_
  exact (SameRun.agree_trans (hb O children inv R L ρ ℓ α β) (cycleEval_beta ..)).map
    fun _ _ ⟨h₁, h₂, h₃⟩ => by simp [h₁, h₂, h₃]

theorem callValue (i : Fin S.length) (m : Fin S[i].2.values.length)
    {arg arg' : Action S Γ S[i].2.values[m].arg} (h : CycleEquiv arg arg') :
    CycleEquiv (.callValue i m arg) (.callValue i m arg') := by
  intro O children inv R L ρ ℓ α β
  rw [Body.cycleEval_callValue, Body.cycleEval_callValue]
  exact SameRun.agree_bind (h ..) fun _ _ _ _ _ =>
    (Agree.refl _).map fun _ _ h => by subst h; exact ⟨rfl, rfl, rfl⟩

theorem callAction (i : Fin S.length) (m : Fin S[i].2.actions.length)
    {arg arg' : Action S Γ S[i].2.actions[m].arg} (h : CycleEquiv arg arg') :
    CycleEquiv (.callAction i m arg) (.callAction i m arg') := by
  intro O children inv R L ρ ℓ α β
  rw [Body.cycleEval_callAction, Body.cycleEval_callAction]
  refine SameRun.agree_bind (h ..) fun _ _ _ _ _ => ?_
  split
  · trivial
  · exact (Agree.refl _).map fun _ _ h => by subst h; exact ⟨rfl, rfl, rfl⟩

/-- A cycle equivalence holds over any children. -/
theorem on {a a' : Action S Γ τ} (h : CycleEquiv a a') (O : Oracle)
    (cs : (j : Fin S.length) → Module S[j].2) : CycleEquivOn O cs a a' :=
  fun R L ρ ℓ α β => h O cs _ R L ρ ℓ α β

end CycleEquiv

/-- A rewrite that is a cycle equivalence at every node is one everywhere:
`rewrite` applies it children first, so the rewritten children are
equivalent to the originals (induction), the node with them is equivalent
to the original node (congruence), and `f` keeps it so. -/
theorem rewrite_cycleEquiv (f : {Γ : Ctx} → {τ : Ty} → Action S Γ τ → Action S Γ τ)
    (hf : ∀ {Γ : Ctx} {τ : Ty} (a : Action S Γ τ), CycleEquiv a (f a)) {Γ : Ctx} {τ : Ty}
    (a : Action S Γ τ) : CycleEquiv a (rewrite f a) := by
  induction a with
  | const | var | abort => exact hf _
  | let_ x e body ihe ihb => exact (CycleEquiv.let_ x ihe ihb).trans (hf _)
  | seq a b iha ihb => exact (CycleEquiv.seq iha ihb).trans (hf _)
  | ite c t e ihc iht ihe => exact (CycleEquiv.ite ihc iht ihe).trans (hf _)
  | unop op a iha => exact (CycleEquiv.unop op iha).trans (hf _)
  | binop op a b iha ihb => exact (CycleEquiv.binop op iha ihb).trans (hf _)
  | callValue i m arg ih => exact (CycleEquiv.callValue i m ih).trans (hf _)
  | callAction i m arg ih => exact (CycleEquiv.callAction i m ih).trans (hf _)

/-! ### At the body's own children

The same congruences for `CycleEquivOn`, the equivalence at the children
`cs` with their invokers, which a pass sound over leaf children only gives
of its rewrite (`Tuna.Proofs.Lift`). -/

namespace CycleEquivOn

variable {O : Oracle} {cs : (j : Fin S.length) → Module S[j].2} {Γ : Ctx} {τ : Ty}

theorem refl (a : Action S Γ τ) : CycleEquivOn O cs a a := fun _ _ _ _ _ _ =>
  (Agree.refl _).mono fun _ _ h => by subst h; exact ⟨rfl, rfl, rfl⟩

theorem trans {a a' a'' : Action S Γ τ} (h₁ : CycleEquivOn O cs a a')
    (h₂ : CycleEquivOn O cs a' a'') : CycleEquivOn O cs a a'' := fun R L ρ ℓ α β =>
  SameRun.agree_trans (h₁ R L ρ ℓ α β) (h₂ R L ρ ℓ α β)

theorem let_ {σ : Ty} (x : String) {e e' : Action S Γ σ} {body body' : Action S ((x, σ) :: Γ) τ}
    (he : CycleEquivOn O cs e e') (hb : CycleEquivOn O cs body body') :
    CycleEquivOn O cs (.let_ x e body) (.let_ x e' body') := by
  intro R L ρ ℓ α β
  rw [Body.cycleEval_let, Body.cycleEval_let]
  exact SameRun.agree_bind (he ..) fun v ℓ α β β' =>
    SameRun.agree_trans (hb R L (.cons v ρ) ℓ α β) (cycleEval_beta ..)

theorem seq {a a' : Action S Γ .unit} {b b' : Action S Γ τ} (ha : CycleEquivOn O cs a a')
    (hb : CycleEquivOn O cs b b') : CycleEquivOn O cs (.seq a b) (.seq a' b') := by
  intro R L ρ ℓ α β
  rw [Body.cycleEval_seq, Body.cycleEval_seq]
  exact SameRun.agree_bind (ha ..) fun _ ℓ α β β' =>
    SameRun.agree_trans (hb R L ρ ℓ α β) (cycleEval_beta ..)

theorem ite {c c' : Action S Γ .bool} {t t' e e' : Action S Γ τ} (hc : CycleEquivOn O cs c c')
    (ht : CycleEquivOn O cs t t') (he : CycleEquivOn O cs e e') :
    CycleEquivOn O cs (.ite c t e) (.ite c' t' e') := by
  intro R L ρ ℓ α β
  rw [Body.cycleEval_ite, Body.cycleEval_ite]
  refine SameRun.agree_bind (hc ..) fun v ℓ α β β' => ?_
  split
  · exact SameRun.agree_trans (ht R L ρ ℓ α β) (cycleEval_beta ..)
  · exact SameRun.agree_trans (he R L ρ ℓ α β) (cycleEval_beta ..)

theorem unop {σ : Ty} (op : Unop σ τ) {a a' : Action S Γ σ} (ha : CycleEquivOn O cs a a') :
    CycleEquivOn O cs (.unop op a) (.unop op a') := by
  intro R L ρ ℓ α β
  rw [Body.cycleEval_unop, Body.cycleEval_unop]
  exact (ha ..).map fun _ _ ⟨h₁, h₂, h₃⟩ => by simp [h₁, h₂, h₃]

theorem binop {σ₁ σ₂ : Ty} (op : Binop σ₁ σ₂ τ) {a a' : Action S Γ σ₁} {b b' : Action S Γ σ₂}
    (ha : CycleEquivOn O cs a a') (hb : CycleEquivOn O cs b b') :
    CycleEquivOn O cs (.binop op a b) (.binop op a' b') := by
  intro R L ρ ℓ α β
  rw [Body.cycleEval_binop, Body.cycleEval_binop]
  refine SameRun.agree_bind (ha ..) fun v ℓ α β β' => ?_
  exact (SameRun.agree_trans (hb R L ρ ℓ α β) (cycleEval_beta ..)).map
    fun _ _ ⟨h₁, h₂, h₃⟩ => by simp [h₁, h₂, h₃]

theorem callValue (i : Fin S.length) (m : Fin S[i].2.values.length)
    {arg arg' : Action S Γ S[i].2.values[m].arg} (h : CycleEquivOn O cs arg arg') :
    CycleEquivOn O cs (.callValue i m arg) (.callValue i m arg') := by
  intro R L ρ ℓ α β
  rw [Body.cycleEval_callValue, Body.cycleEval_callValue]
  exact SameRun.agree_bind (h ..) fun _ _ _ _ _ =>
    (Agree.refl _).map fun _ _ h => by subst h; exact ⟨rfl, rfl, rfl⟩

theorem callAction (i : Fin S.length) (m : Fin S[i].2.actions.length)
    {arg arg' : Action S Γ S[i].2.actions[m].arg} (h : CycleEquivOn O cs arg arg') :
    CycleEquivOn O cs (.callAction i m arg) (.callAction i m arg') := by
  intro R L ρ ℓ α β
  rw [Body.cycleEval_callAction, Body.cycleEval_callAction]
  refine SameRun.agree_bind (h ..) fun _ _ _ _ _ => ?_
  split
  · trivial
  · exact (Agree.refl _).map fun _ _ h => by subst h; exact ⟨rfl, rfl, rfl⟩

end CycleEquivOn

/-- `rewrite_cycleEquiv` at the body's own children: a rewrite that is an
equivalence there at every node is one everywhere. -/
theorem rewrite_cycleEquivOn {O : Oracle} {cs : (j : Fin S.length) → Module S[j].2}
    (f : {Γ : Ctx} → {τ : Ty} → Action S Γ τ → Action S Γ τ)
    (hf : ∀ {Γ : Ctx} {τ : Ty} (a : Action S Γ τ), CycleEquivOn O cs a (f a)) {Γ : Ctx}
    {τ : Ty} (a : Action S Γ τ) : CycleEquivOn O cs a (rewrite f a) := by
  induction a with
  | const | var | abort => exact hf _
  | let_ x e body ihe ihb => exact (CycleEquivOn.let_ x ihe ihb).trans (hf _)
  | seq a b iha ihb => exact (CycleEquivOn.seq iha ihb).trans (hf _)
  | ite c t e ihc iht ihe => exact (CycleEquivOn.ite ihc iht ihe).trans (hf _)
  | unop op a iha => exact (CycleEquivOn.unop op iha).trans (hf _)
  | binop op a b iha ihb => exact (CycleEquivOn.binop op iha ihb).trans (hf _)
  | callValue i m arg ih => exact (CycleEquivOn.callValue i m ih).trans (hf _)
  | callAction i m arg ih => exact (CycleEquivOn.callAction i m ih).trans (hf _)

end Action

/-! ## Bodies over the same children -/

/-! ### Schedules with their rules cast -/

namespace SchedItem

variable {S : Scope} {I : Interface}

/-- The item over `n'` rules that is `x` over `n = n'`: rule items keep
their position. -/
def castRules {n n' : Nat} (h : n = n') : SchedItem S I n → SchedItem S I n'
  | rule i => rule (i.cast h)
  | inst j => inst j
  | value m => value m
  | action m => action m

/-- Remapping every rule to its own position is a cast. -/
theorem mapRules_id {n n' : Nat} (h : n = n') (x : SchedItem S I n) :
    x.mapRules n' (fun i => [i.val]) = [x.castRules h] := by
  subst h
  cases x <;> simp [mapRules, castRules, rulesAt]

theorem flatMap_mapRules_id {n n' : Nat} (h : n = n') (l : List (SchedItem S I n)) :
    l.flatMap (mapRules n' fun i => [i.val]) = l.map (castRules h) := by
  induction l <;> simp_all [mapRules_id h]

end SchedItem

namespace Body

variable {S : Scope} {I : Interface}

/-- What runs of schedules are compared by: the same log, the same results
for the environment and the same rules run, failures told apart only up to
their reasons. -/
def SameAcc {Lg : Type} (a b : Lg × TickOut I × Fired) : Prop :=
  a.1 = b.1 ∧ a.2.1.forget = b.2.1.forget ∧ a.2.2.forget = b.2.2.forget

theorem SameAcc.refl {Lg : Type} (a : Lg × TickOut I × Fired) : SameAcc a a :=
  ⟨rfl, rfl, rfl⟩

/-- Folds of related steps over a list and its cast keep `SameAcc`. -/
theorem SameAcc.foldl {Lg X Y : Type} (l : List X) (cast : X → Y)
    {g : Lg × TickOut I × Fired → X → Lg × TickOut I × Fired}
    {g' : Lg × TickOut I × Fired → Y → Lg × TickOut I × Fired}
    (hg : ∀ x a a', SameAcc a a' → SameAcc (g a x) (g' a' (cast x))) :
    ∀ a a', SameAcc a a' → SameAcc (l.foldl g a) ((l.map cast).foldl g' a') := by
  induction l with
  | nil => exact fun _ _ h => h
  | cons x l ih => exact fun a a' h => ih _ _ (hg x a a' h)

variable {O : Oracle} {children : (j : Fin S.length) → Module S[j].2}

/-- Value methods with equivalent bodies give the same results. -/
theorem cycleValue_congr {p p' : Parts S I}
    (m : Fin I.values.length) (h : Action.CycleEquivOn O children (p.values m) (p'.values m))
    (arg : I.values[m].arg.denote) (R : ChildState O children) (L ℓ : ChildLog children) :
    Agree Eq ((ofParts I p).cycleValue .fjfj (Module.childInvokers .fjfj O children) m arg R L ℓ)
      ((ofParts I p').cycleValue .fjfj (Module.childInvokers .fjfj O children) m arg R L ℓ) := by
  have h := h R L (.cons arg .nil) ℓ [] []
  unfold cycleValue
  dsimp only [ofParts]
  revert h
  generalize cycleEval .fjfj (Module.childInvokers .fjfj O children) R L (p.values m)
    (.cons arg .nil) ℓ [] [] = x
  generalize cycleEval .fjfj (Module.childInvokers .fjfj O children) R L (p'.values m)
    (.cons arg .nil) ℓ [] [] = y
  intro h
  rcases x with _ | ⟨v, l, a, b⟩ <;> rcases y with _ | ⟨v', l', a', b'⟩ <;>
    simp only [Agree] at h ⊢
  obtain ⟨rfl, rfl, rfl⟩ := h
  exact Agree.refl _

/-- Action methods with equivalent bodies give the same results. -/
theorem cycleAction_congr {p p' : Parts S I}
    (m : Fin I.actions.length) (h : Action.CycleEquivOn O children (p.actions m) (p'.actions m))
    (arg : I.actions[m].arg.denote) (R : ChildState O children) (L ℓ : ChildLog children) :
    Agree Eq ((ofParts I p).cycleAction .fjfj (Module.childInvokers .fjfj O children) m arg R L ℓ)
      ((ofParts I p').cycleAction .fjfj (Module.childInvokers .fjfj O children) m arg R L ℓ) := by
  have h := h R L (.cons arg .nil) ℓ [] []
  unfold cycleAction
  dsimp only [ofParts]
  revert h
  generalize cycleEval .fjfj (Module.childInvokers .fjfj O children) R L (p.actions m)
    (.cons arg .nil) ℓ [] [] = x
  generalize cycleEval .fjfj (Module.childInvokers .fjfj O children) R L (p'.actions m)
    (.cons arg .nil) ℓ [] [] = y
  intro h
  rcases x with _ | ⟨v, l, a, b⟩ <;> rcases y with _ | ⟨v', l', a', b'⟩ <;>
    simp only [Agree] at h ⊢
  exact h.2.1

/-- Parts over the same number of rules, with rules of the same names
whose bodies are equivalent, equivalent method bodies, and the same
schedules, run each item of a schedule the same, up to failures. -/
theorem runItem_congr
    (sub : (j : Fin S.length) → (children j).State O → (children j).Log → (children j).Log × Fired)
    {p p' : Parts S I} (hn : (ofParts I p).rules.length = (ofParts I p').rules.length)
    (hr : ∀ i : Fin (ofParts I p).rules.length,
      (ofParts I p').rules[i.cast hn].name = (ofParts I p).rules[i].name ∧
        Action.CycleEquivOn O children (ofParts I p).rules[i].body
          (ofParts I p').rules[i.cast hn].body)
    (hv : ∀ m, Action.CycleEquivOn O children (p.values m) (p'.values m))
    (ha : ∀ m, Action.CycleEquivOn O children (p.actions m) (p'.actions m))
    (env : Option (TickEnv I)) (path : List String) (R : ChildState O children)
    (x : SchedItem S I p.rules.length) (acc acc' : ChildLog children × TickOut I × Fired)
    (h : SameAcc acc acc') :
    SameAcc ((ofParts I p).runItem .fjfj (Module.childInvokers .fjfj O children) sub env path R x
        acc)
      ((ofParts I p').runItem .fjfj (Module.childInvokers .fjfj O children) sub env path R
        (x.castRules hn) acc') := by
  obtain ⟨L, out, fd⟩ := acc
  obtain ⟨L', out', fd'⟩ := acc'
  obtain ⟨hL, hout, hfd⟩ := h
  simp only at hL hout hfd
  subst hL
  cases x with
  | rule i =>
    -- A rule: equivalent bodies both fail, or both succeed with the same log.
    obtain ⟨hname, hb⟩ := hr i
    have hb := hb R L .nil ChildLog.empty [] []
    simp only [SchedItem.castRules, runItem]
    rw [hname]
    revert hb
    generalize cycleEval .fjfj (Module.childInvokers .fjfj O children) R L _ .nil ChildLog.empty
      [] [] = x
    generalize cycleEval .fjfj (Module.childInvokers .fjfj O children) R L _ .nil ChildLog.empty
      [] [] = y
    intro hb
    rcases x with _ | ⟨v, l, a, b⟩ <;> rcases y with _ | ⟨v', l', a', b'⟩ <;>
      simp only [Agree] at hb
    · exact ⟨rfl, hout, by simp [Fired.forget_fail, hfd]⟩
    · obtain ⟨-, rfl, -⟩ := hb
      exact ⟨rfl, hout, by simp [Fired.forget_fire, hfd]⟩
  | inst j =>
    -- A child's schedule: the same run on both sides.
    simp only [SchedItem.castRules, runItem]
    exact ⟨rfl, hout, by simp [Fired.forget_append, hfd]⟩
  | value m =>
    -- The environment reads a value method: equivalent bodies, the same result.
    simp only [SchedItem.castRules, runItem]
    rcases env with _ | e
    · exact ⟨rfl, hout, hfd⟩
    dsimp only
    have hc := cycleValue_congr m (hv m) (e.values m) R L ChildLog.empty
    revert hc
    generalize (ofParts I p).cycleValue .fjfj (Module.childInvokers .fjfj O children) m
      (e.values m) R L ChildLog.empty = x
    generalize (ofParts I p').cycleValue .fjfj (Module.childInvokers .fjfj O children) m
      (e.values m) R L ChildLog.empty = y
    intro hc
    rcases x with _ | ⟨l, r⟩ <;> rcases y with _ | ⟨l', r'⟩ <;> simp only [Agree] at hc
    · exact ⟨rfl, TickOut.forget_values hout m (x := .error _) (y := .error _) trivial, hfd⟩
    · cases hc
      exact ⟨rfl, TickOut.forget_values hout m rfl, hfd⟩
  | action m =>
    -- The environment calls an action method: equivalent bodies, the same log.
    simp only [SchedItem.castRules, runItem]
    rcases env with _ | e
    · exact ⟨rfl, hout, hfd⟩
    dsimp only
    rcases e.actions m with _ | v
    · exact ⟨rfl, hout, hfd⟩
    dsimp only
    have hc := cycleAction_congr m (ha m) v R L ChildLog.empty
    revert hc
    generalize (ofParts I p).cycleAction .fjfj (Module.childInvokers .fjfj O children) m v R L
      ChildLog.empty = x
    generalize (ofParts I p').cycleAction .fjfj (Module.childInvokers .fjfj O children) m v R L
      ChildLog.empty = y
    intro hc
    rcases x with _ | l <;> rcases y with _ | l' <;> simp only [Agree] at hc
    · exact ⟨rfl, TickOut.forget_actions hout m (x := .error _) (y := .error _) trivial, hfd⟩
    · cases hc
      exact ⟨rfl, TickOut.forget_actions hout m trivial, hfd⟩

/-! ### Parts that run the same -/

namespace Parts

variable (O : Oracle) (cs : (j : Fin S.length) → Module S[j].2) {p p' : Parts S I}
  (hn : (ofParts I p).rules.length = (ofParts I p').rules.length)
  (hr : ∀ i : Fin (ofParts I p).rules.length,
    (ofParts I p').rules[i.cast hn].name = (ofParts I p).rules[i].name ∧
      Action.CycleEquivOn O cs (ofParts I p).rules[i].body (ofParts I p').rules[i.cast hn].body)
  (hv : ∀ m, Action.CycleEquivOn O cs (p.values m) (p'.values m))
  (ha : ∀ m, Action.CycleEquivOn O cs (p.actions m) (p'.actions m))
  (hs : ∀ c, (ofParts I p').schedule c = ((ofParts I p).schedule c).map (SchedItem.castRules hn))
  (hb : p'.binds = p.binds)
include hr hv ha hs hb

/-- Parts with rules of the same names and equivalent bodies, equivalent
methods and the same schedules run every schedule the same, as the top
module's or as an `inst` item at any path. -/
theorem runSchedule_congr (c : String) (env : Option (TickEnv I)) (path : List String)
    (R : ChildState O cs) (L : ChildLog cs) :
    SameAcc ((Module.node (ofParts I p) cs).runSchedule .fjfj O c env path R L)
      ((Module.node (ofParts I p') cs).runSchedule .fjfj O c env path R L) := by
  erw [Module.runSchedule_node .fjfj O c (ofParts I p) cs env path R L,
    Module.runSchedule_node .fjfj O c (ofParts I p') cs env path R L]
  rw [show (ofParts I p').binds = p.binds from hb]
  have h := SameAcc.foldl ((ofParts I p).schedule c) (SchedItem.castRules hn)
    (g := fun acc x => (ofParts I p).runItem .fjfj (Module.childInvokers .fjfj O cs)
      (Module.childRun .fjfj O c p.binds cs path) env path R x acc)
    (g' := fun acc x => (ofParts I p').runItem .fjfj (Module.childInvokers .fjfj O cs)
      (Module.childRun .fjfj O c p.binds cs path) env path R x acc)
    (fun x a a' h => runItem_congr
      (Module.childRun .fjfj O c p.binds cs path) hn hr hv ha env path R x a a' h)
    (L, TickOut.empty _, Fired.empty) _ (SameAcc.refl _)
  rw [← hs c] at h
  exact h

theorem tickEquiv_of_congr (hd : p'.derived = p.derived) : TickEquiv O cs p p' where
  binds := hb
  derived := hd
  value m := cycleValue_congr m (hv m)
  action m := cycleAction_congr m (ha m)
  schedule c env path R L :=
    let h := runSchedule_congr O cs hn hr hv ha hs hb c env path R L
    ⟨h.1, h.2.1⟩

theorem sameFired_of_congr (hd : p'.derived = p.derived) : SameFired O cs p p' :=
  ⟨⟨hb, hd⟩, fun c env path R L =>
  (runSchedule_congr O cs hn hr hv ha hs hb c env path R L).2.2⟩

end Parts

/-! ### Rewriting every action of the parts -/

namespace Parts

private theorem mapActions_length (f : {Γ : Ctx} → {τ : Ty} → Action S Γ τ → Action S Γ τ)
    (p : Parts S I) :
    (ofParts I p).rules.length = (ofParts I (p.mapActions f)).rules.length := by
  simp [ofParts, mapActions, withRules]

variable (O : Oracle) (cs : (j : Fin S.length) → Module S[j].2)
  {f : {Γ : Ctx} → {τ : Ty} → Action S Γ τ → Action S Γ τ}
  (hf : ∀ {Γ : Ctx} {τ : Ty} (a : Action S Γ τ), Action.CycleEquivOn O cs a (f a))
  (p : Parts S I)
include hf

private theorem mapActions_congr :
    (∀ i : Fin (ofParts I p).rules.length,
      (ofParts I (p.mapActions f)).rules[i.cast (mapActions_length f p)].name =
          (ofParts I p).rules[i].name ∧
        Action.CycleEquivOn O cs (ofParts I p).rules[i].body
          (ofParts I (p.mapActions f)).rules[i.cast (mapActions_length f p)].body) ∧
      (∀ m, Action.CycleEquivOn O cs (p.values m) ((p.mapActions f).values m)) ∧
      (∀ m, Action.CycleEquivOn O cs (p.actions m) ((p.mapActions f).actions m)) ∧
      (∀ c, (ofParts I (p.mapActions f)).schedule c =
        ((ofParts I p).schedule c).map (SchedItem.castRules (mapActions_length f p))) := by
  refine ⟨fun i => ?_, fun m => hf _, fun m => hf _, fun c =>
    SchedItem.flatMap_mapRules_id (mapActions_length f p) (p.schedule c)⟩
  simp only [ofParts, mapActions, withRules, Fin.getElem_fin, List.getElem_map]
  exact ⟨rfl, hf _⟩

/-- Rewriting every rule and method body by a cycle equivalence over the
children makes the parts tick the same. -/
theorem mapActions_tickEquiv : TickEquiv O cs p (p.mapActions f) :=
  let ⟨hr, hv, ha, hs⟩ := mapActions_congr O cs hf p
  tickEquiv_of_congr O cs _ hr hv ha hs rfl rfl

/-- Rewriting every rule and method body keeps the rules run, by name and
in order. -/
theorem mapActions_sameFired : SameFired O cs p (p.mapActions f) :=
  let ⟨hr, hv, ha, hs⟩ := mapActions_congr O cs hf p
  sameFired_of_congr O cs _ hr hv ha hs rfl rfl

end Parts

end Body

/-! ## The design -/

namespace Design

variable {O : Oracle}

variable {S : Scope} {I : Interface} (name : String) (cs : (j : Fin S.length) → Module S[j].2)

/-- The design with the node of parts `p` over `cs` at the top: what
`Design.applyTop` makes of a design whose top is a node. -/
abbrev ofTopParts (p : Body.Parts S I) : Design :=
  ⟨name, I, .node (Body.ofParts I p) cs⟩

/-- A tick of a design whose top is a node with tick-equivalent parts in
place of its own ends in the same state, with the same log and the same
results for the environment up to failures: the states and logs of the
two designs are their children's, so of the same type by definition. -/
theorem applyTop_tick_node {p p' : Body.Parts S I} (h : Body.TickEquiv O cs p p') (c : String)
    (env : TickEnv I) (s : (ofTopParts name cs p).State O) (rs : String → Bool) :
    let D := ofTopParts name cs p
    let D' := ofTopParts name cs p'
    (D.tick .fjfj O c env s rs).1 = (D'.tick .fjfj O c env s rs).1 ∧
      (D.tick .fjfj O c env s rs).2.log = (D'.tick .fjfj O c env s rs).2.log ∧
      (D.tick .fjfj O c env s rs).2.out.forget = (D'.tick .fjfj O c env s rs).2.out.forget := by
  -- The levels and the settles are the children's and the derived resets', the same in
  -- both; the schedule leaves the same log, so the commit, a function of the children's,
  -- of their bindings and of the derived resets, the same, is the same.
  obtain ⟨r', v', a', sch', b', d'⟩ := p'
  obtain rfl : b' = p.binds := h.binds
  obtain rfl : d' = p.derived := h.derived
  let s' := (ofTopParts name cs p).settleAll O ((ofTopParts name cs p).setLevels O
    ((ofTopParts name cs p).sampledLevels c rs) s)
  obtain ⟨hL, hout⟩ := h.schedule c (some env) [] s' Body.ChildLog.empty
  exact ⟨congrArg (fun L => (ofTopParts name cs p).settleAll O ((ofTopParts name cs p).setLevels O
    ((ofTopParts name cs p).raisedLevels c rs)
    (Module.commit O (· == c) ((ofTopParts name cs p).sampledPred c rs)
      (.node (Body.ofParts I p) cs) s' L))) hL, hL, hout⟩

/-- With the same rules run (`Body.SameFired`), the tick reports the same
rules fired and failed, up to why they failed. -/
theorem applyTop_fired_node {p p' : Body.Parts S I} (h : Body.SameFired O cs p p') (c : String)
    (env : TickEnv I) (s : (ofTopParts name cs p).State O) (rs : String → Bool) :
    ((ofTopParts name cs p).tick .fjfj O c env s rs).2.fired.forget =
      ((ofTopParts name cs p').tick .fjfj O c env s rs).2.fired.forget := by
  obtain ⟨r', v', a', sch', b', d'⟩ := p'
  obtain rfl : b' = p.binds := h.1.1
  obtain rfl : d' = p.derived := h.1.2
  exact h.2 c (some env) [] ((ofTopParts name cs p).settleAll O ((ofTopParts name cs p).setLevels O
    ((ofTopParts name cs p).sampledLevels c rs) s)) Body.ChildLog.empty

/-- The two designs start in the same state. -/
theorem applyTop_init_node (p p' : Body.Parts S I) :
    (ofTopParts name cs p).init O = (ofTopParts name cs p').init O :=
  rfl

/-- An asynchronous reset does the same to both designs, whose children's
ports are connected alike and whose derived resets are the same. -/
theorem applyTop_asyncReset_node (p p' : Body.Parts S I) (hb : p'.binds = p.binds)
    (hd : p'.derived = p.derived) (rs : String) (s : (ofTopParts name cs p).State O) :
    (ofTopParts name cs p).asyncReset O rs s =
      (ofTopParts name cs p').asyncReset O rs s := by
  obtain ⟨r', v', a', sch', b', d'⟩ := p'
  obtain rfl : b' = p.binds := hb
  obtain rfl : d' = p.derived := hd
  rfl

/-- An event of the design with parts `p` at the top as one of the design
with parts `p'`: the two have the same interface. -/
def CycleEvent.toParts {p p' : Body.Parts S I} :
    CycleEvent (ofTopParts name cs p) →
      CycleEvent (ofTopParts name cs p')
  | .tick c env rs => .tick c env rs
  | .asyncReset rs => .asyncReset rs

omit name cs in
theorem runCycles_cons_tick (mode : Mode) (D : Design) (c : String) (env : TickEnv D.iface)
    (rs : String → Bool) (es : List (CycleEvent D)) (s : D.State O) :
    D.runCycles mode O (.tick c env rs :: es) s =
      ((D.runCycles mode O es (D.tick mode O c env s rs).1).1,
        ⟨some (D.tick mode O c env s rs).2, (D.tick mode O c env s rs).1⟩ ::
          (D.runCycles mode O es (D.tick mode O c env s rs).1).2) := rfl

omit name cs in
theorem runCycles_cons_asyncReset (mode : Mode) (D : Design) (rs : String)
    (es : List (CycleEvent D)) (s : D.State O) :
    D.runCycles mode O (.asyncReset rs :: es) s =
      ((D.runCycles mode O es (D.asyncReset O rs s)).1,
        ⟨none, D.asyncReset O rs s⟩ :: (D.runCycles mode O es (D.asyncReset O rs s)).2) := rfl

/-- **Runs.** Over any list of cycle events, the design with
tick-equivalent parts at the top ends in the same state, and passes
through the same states with the same results for the environment, up
to failures. -/
theorem runCycles_node {p p' : Body.Parts S I} (h : Body.TickEquiv O cs p p')
    (es : List (CycleEvent (ofTopParts name cs p)))
    (s : (ofTopParts name cs p).State O) :
    ((ofTopParts name cs p).runCycles .fjfj O es s).1 =
        ((ofTopParts name cs p').runCycles .fjfj O
          (es.map (CycleEvent.toParts name cs)) s).1 ∧
      ((ofTopParts name cs p).runCycles .fjfj O es s).2.map
          (fun st => (st.state, st.result.map (·.out.forget))) =
        ((ofTopParts name cs p').runCycles .fjfj O
          (es.map (CycleEvent.toParts name cs)) s).2.map
          (fun st => (st.state, st.result.map (·.out.forget))) := by
  induction es generalizing s with
  | nil => exact ⟨rfl, rfl⟩
  | cons e es ih =>
    cases e with
    | tick c env rs =>
      -- A tick: the same state and results, then the rest of the run from the same state.
      obtain ⟨h₁, -, h₃⟩ := applyTop_tick_node name cs h c env s rs
      obtain ⟨ih₁, ih₂⟩ := ih ((ofTopParts name cs p').tick .fjfj O c env s rs).1
      simp only [List.map_cons, CycleEvent.toParts, runCycles_cons_tick, Option.map_some]
      rw [h₁, h₃]
      exact ⟨ih₁, by rw [ih₂]; rfl⟩
    | asyncReset rs =>
      -- An asynchronous reset does the same to both.
      obtain ⟨ih₁, ih₂⟩ := ih ((ofTopParts name cs p).asyncReset O rs s)
      have ha := applyTop_asyncReset_node name cs p p' h.binds h.derived rs s
      simp only [List.map_cons, CycleEvent.toParts, runCycles_cons_asyncReset]
      erw [runCycles_cons_asyncReset .fjfj (ofTopParts name cs p') rs]
      rw [← ha]
      exact ⟨ih₁, by rw [ih₂]; rfl⟩

omit name cs in
/-- **A tick-equivalent top body ticks the same.** If an optimization
makes tick-equivalent parts of every body, a tick of the optimized design
from the same state (the states' types are the same only after a case on
the top module, hence `HEq`) ends in the same state, with the same log
and the same results for the environment up to failures. A leaf top is
left alone; a node top is `applyTop_tick_node`. -/
theorem applyTop_tick (o : BodyOpt)
    (ho : ∀ {S : Scope} {I : Interface} (p : Body.Parts S I)
      (cs : (j : Fin S.length) → Module S[j].2), Body.TickEquiv O cs p (o p))
    (D : Design) (c : String) (env : TickEnv D.iface) (rs : String → Bool) (s : D.State O)
    (s' : (D.applyTop o).State O) (hs : HEq s s') :
    HEq (D.tick .fjfj O c env s rs).1 ((D.applyTop o).tick .fjfj O c env s' rs).1 ∧
      HEq (D.tick .fjfj O c env s rs).2.log ((D.applyTop o).tick .fjfj O c env s' rs).2.log ∧
      (D.tick .fjfj O c env s rs).2.out.forget =
        ((D.applyTop o).tick .fjfj O c env s' rs).2.out.forget := by
  obtain ⟨name, I, top⟩ := D
  cases top with
  | node b cs =>
    -- The node's body is `ofParts` of its own parts.
    obtain ⟨iface, rules, values, actions, schedule, binds, derived⟩ := b
    obtain rfl := eq_of_heq hs
    obtain ⟨h₁, h₂, h₃⟩ := applyTop_tick_node name cs
      (ho ⟨rules, values, actions, schedule, binds, derived⟩ cs) c env s rs
    exact ⟨heq_of_eq h₁, heq_of_eq h₂, h₃⟩
  | _ =>
    -- A leaf is left alone.
    obtain rfl := eq_of_heq hs
    exact ⟨HEq.rfl, HEq.rfl, rfl⟩

omit name cs in
/-- With an optimization that keeps the rules run (`Body.SameFired`), the
optimized design's tick reports the same rules fired and failed, up to
why they failed. -/
theorem applyTop_fired (o : BodyOpt)
    (ho : ∀ {S : Scope} {I : Interface} (p : Body.Parts S I)
      (cs : (j : Fin S.length) → Module S[j].2), Body.SameFired O cs p (o p))
    (D : Design) (c : String) (env : TickEnv D.iface) (rs : String → Bool) (s : D.State O)
    (s' : (D.applyTop o).State O) (hs : HEq s s') :
    (D.tick .fjfj O c env s rs).2.fired.forget =
      ((D.applyTop o).tick .fjfj O c env s' rs).2.fired.forget := by
  obtain ⟨name, I, top⟩ := D
  cases top with
  | node b cs =>
    -- The node's body is `ofParts` of its own parts.
    obtain ⟨iface, rules, values, actions, schedule, binds, derived⟩ := b
    obtain rfl := eq_of_heq hs
    exact applyTop_fired_node name cs (ho ⟨rules, values, actions, schedule, binds, derived⟩ cs)
      c env s rs
  | _ =>
    -- A leaf is left alone.
    obtain rfl := eq_of_heq hs
    rfl

end Design

/-! ## Constant folding -/

namespace Opt

variable {S : Scope}

/-- Each rewrite of constant folding runs as the action it replaces. -/
theorem foldStep_cycleEquiv {Γ : Ctx} {τ : Ty} (a : Action S Γ τ) :
    Action.CycleEquiv a (foldStep a) := by
  unfold foldStep
  split
  -- Every arm that leaves the action as it is.
  all_goals try exact Action.CycleEquiv.refl _
  -- An operator on constants is its value, and `skip` before an action is
  -- that action, by the equations of `cycleEval`.
  all_goals intro O children inv R L ρ ℓ α β
  all_goals simp only [Body.cycleEval]
  -- A conditional on a constant is the branch it takes.
  split <;> exact Action.CycleEquiv.refl _ O children inv R L ρ ℓ α β

/-- Constant folding makes tick-equivalent parts. -/
theorem foldConsts_tickEquiv {I : Interface} (O : Oracle) (cs : (j : Fin S.length) → Module S[j].2)
    (p : Body.Parts S I) : Body.TickEquiv O cs p (foldConsts p) :=
  Body.Parts.mapActions_tickEquiv O cs
    (fun a => (Action.rewrite_cycleEquiv foldStep foldStep_cycleEquiv a).on O cs) p

/-- Constant folding keeps the rules run, by name and in order. -/
theorem foldConsts_sameFired {I : Interface} (O : Oracle) (cs : (j : Fin S.length) → Module S[j].2)
    (p : Body.Parts S I) : Body.SameFired O cs p (foldConsts p) :=
  Body.Parts.mapActions_sameFired O cs
    (fun a => (Action.rewrite_cycleEquiv foldStep foldStep_cycleEquiv a).on O cs) p

end Opt

end Tuna

/-! ## Axioms -/

/--
info: 'Tuna.Opt.foldConsts_tickEquiv' depends on axioms: [propext, Classical.choice, Quot.sound]
-/
#guard_msgs in
#print axioms Tuna.Opt.foldConsts_tickEquiv

/--
info: 'Tuna.Design.applyTop_tick_node' depends on axioms: [propext, Classical.choice, Quot.sound]
-/
#guard_msgs in
#print axioms Tuna.Design.applyTop_tick_node
