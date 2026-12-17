-- SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
-- SPDX-License-Identifier: Apache-2.0

module

public import Tuna.Circuit.Basic
public import Tuna.Proofs.Flat

/-!
# Lemmas of circuits

What the proofs use about circuits (`Tuna.Circuit.Basic`): tables, the
structural equality of circuits and its views, and that the smart
constructors evaluate as the gates they replace.
-/

@[expose] public section

namespace Tuna

/-! ## Lemmas of `Tuna.Circuit.Basic` -/

/-! ### Tables -/

namespace Table

variable {α : Type} {β : α → Type}

@[simp] theorem get_ofFn : {as : List α} → (f : (i : Fin as.length) → β as[i]) →
    (ofFn f).get = f
  | [], _ => funext fun i => i.elim0
  | _ :: _, f => funext fun
    | ⟨0, _⟩ => rfl
    | ⟨i + 1, h⟩ => congrFun (get_ofFn (fun i => f i.succ)) ⟨i, Nat.lt_of_succ_lt_succ h⟩

@[simp] theorem get_set {as : List α} (t : Table β as) (i : Fin as.length) (v : β as[i]) :
    (t.set i v).get = updateAt t.get i v := by
  simp [set]

@[simp] theorem get_map {γ : α → Type} (f : {a : α} → β a → γ a) :
    {as : List α} → (t : Table β as) → (i : Fin as.length) → (t.map f).get i = f (t.get i)
  | _ :: _, cons _ _, ⟨0, _⟩ => rfl
  | _ :: _, cons _ xs, ⟨i + 1, h⟩ => get_map f xs ⟨i, Nat.lt_of_succ_lt_succ h⟩

end Table

/-! ### Views -/

namespace Circuit

variable {S : Scope} {I : Interface}

theorem eq_of_isConst? : {τ : Ty} → {a : Circuit S I τ} → {v : τ.denote} →
    a.isConst? = some v → a = const v := by
  intro τ a v h
  cases a <;> simp_all [isConst?]

theorem eq_of_asNot? : {τ : Ty} → {a b : Circuit S I τ} →
    a.asNot? = some b → a = unop (Unop.not (σ := .bits τ.width)) b
  | _, unop op _, _, h => by
    cases op <;> simp only [asNot?, reduceCtorEq, Option.some.injEq] at h
    cases h; rfl
  | _, const _, _, h | _, binop _ _ _, _, h | _, mux _ _ _, _, h | _, leafValue _ _ _, _, h
  | _, leafReady _ _ _, _, h | _, inputArg _, _, h | _, inputEn _, _, h
  | _, inputActArg _, _, h | _, inputReset _, _, h | _, prevRd _ _, _, h | _, prevWr _ _, _, h
  | _, prevData _ _, _, h => by cases h

theorem eq_of_asOr? : {τ : Ty} → {a b c : Circuit S I τ} →
    a.asOr? = some (b, c) → a = binop (Binop.or (σ := .bits τ.width)) b c
  | _, binop op _ _, _, _, h => by
    cases op <;> simp only [asOr?, reduceCtorEq, Option.some.injEq, Prod.mk.injEq] at h
    obtain ⟨rfl, rfl⟩ := h; rfl
  | _, const _, _, _, h | _, unop _ _, _, _, h | _, mux _ _ _, _, _, h
  | _, leafValue _ _ _, _, _, h | _, leafReady _ _ _, _, _, h | _, inputArg _, _, _, h
  | _, inputEn _, _, _, h | _, inputActArg _, _, _, h | _, inputReset _, _, _, h
  | _, prevRd _ _, _, _, h | _, prevWr _ _, _, _, h | _, prevData _ _, _, _, h => by cases h

theorem eq_of_asMux? : {τ : Ty} → {a : Circuit S I τ} → {c : Circuit S I .bool} →
    {t e : Circuit S I τ} → a.asMux? = some (c, t, e) → a = mux c t e := by
  intro τ a c t e h
  cases a <;> simp_all [asMux?]

end Circuit

/-! ### The smart constructors evaluate as the gates they replace -/

namespace Circuit

variable {S : Scope} {I : Interface}

section Lemmas

-- `S[j]'j.isLt`, not `S[j]`: `S[j]` proves its bound by a tactic, whose
-- proof Lean abstracts into an auxiliary theorem, which a `variable` makes
-- private to this module, and every statement below would then mention it.
-- (In `Tuna.Circuit.Basic` the binder reused a definition's public one.)
variable {O : Oracle} {leaves : (j : Fin S.length) → Leaf (S[j]'j.isLt).2}
  {R : (j : Fin S.length) → (leaves j).State O} {env : TickEnv I} {resets : String → Bool}
  {vals : LogVals S}

@[simp] theorem eval_const {τ : Ty} (v : τ.denote) :
    (const v : Circuit S I τ).eval O leaves R env resets vals = v := rfl

@[simp] theorem eval_mux {τ : Ty} (c : Circuit S I .bool) (t e : Circuit S I τ) :
    (mux c t e).eval O leaves R env resets vals =
      if c.eval O leaves R env resets vals = 1#1 then t.eval O leaves R env resets vals
      else e.eval O leaves R env resets vals := rfl

@[simp] theorem eval_not (a : Circuit S I .bool) :
    (not a).eval O leaves R env resets vals = ~~~a.eval O leaves R env resets vals := rfl

@[simp] theorem eval_and (a b : Circuit S I .bool) :
    (and a b).eval O leaves R env resets vals =
      a.eval O leaves R env resets vals &&& b.eval O leaves R env resets vals := rfl

@[simp] theorem eval_or (a b : Circuit S I .bool) :
    (or a b).eval O leaves R env resets vals =
      a.eval O leaves R env resets vals ||| b.eval O leaves R env resets vals := rfl

@[simp] theorem eval_implies (a b : Circuit S I .bool) :
    (implies a b).eval O leaves R env resets vals =
      ~~~a.eval O leaves R env resets vals ||| b.eval O leaves R env resets vals := rfl

theorem eval_notS (a : Circuit S I .bool) :
    (notS a).eval O leaves R env resets vals = (not a).eval O leaves R env resets vals := by
  unfold notS
  split
  · rename_i h; rw [eq_of_isConst? h]; rfl
  · split
    · rename_i h; rw [eq_of_asNot? h]; simp [eval, Unop.eval]
    · rfl

theorem eval_of_orNotRest? {a b c : Circuit S I .bool} (h : orNotRest? a b = some c) :
    b.eval O leaves R env resets vals = (implies a c).eval O leaves R env resets vals := by
  unfold orNotRest? at h
  split at h
  · rename_i x c' ho
    split at h
    · rename_i a' hn
      split at h
      · cases h; subst_vars; rw [eq_of_asOr? ho, eq_of_asNot? hn]; rfl
      · cases h
    · cases h
  · cases h

theorem eval_andS (a b : Circuit S I .bool) :
    (andS a b).eval O leaves R env resets vals = (and a b).eval O leaves R env resets vals := by
  unfold andS
  split
  · -- `a` is a constant
    rename_i v h
    rw [eq_of_isConst? h]
    rcases Ty.bool_cases v with rfl | rfl <;>
      rcases Ty.bool_cases (b.eval O leaves R env resets vals) with hb | hb <;>
      simp [*]
  · -- `b` is a constant
    rename_i w _ h
    rw [eq_of_isConst? h]
    rcases Ty.bool_cases w with rfl | rfl <;>
      rcases Ty.bool_cases (a.eval O leaves R env resets vals) with ha | ha <;>
      simp [*]
  · -- `a ∧ a` is `a`
    split <;> simp_all

theorem eval_andFoldS (a b : Circuit S I .bool) :
    (andFoldS a b).eval O leaves R env resets vals = (and a b).eval O leaves R env resets vals := by
  unfold andFoldS
  split
  · -- `a` is a constant
    rename_i v h
    rw [eq_of_isConst? h]
    rcases Ty.bool_cases v with rfl | rfl <;>
      rcases Ty.bool_cases (b.eval O leaves R env resets vals) with hb | hb <;>
      simp [*]
  · -- `b` is a constant
    rename_i w _ h
    rw [eq_of_isConst? h]
    rcases Ty.bool_cases w with rfl | rfl <;>
      rcases Ty.bool_cases (a.eval O leaves R env resets vals) with ha | ha <;>
      simp [*]
  · -- `a ∧ a` is `a`, and `a ∧ (¬a ∨ c)` is `a ∧ c`
    split
    · simp_all
    · split
      · rename_i c h
        rw [eval_and, eval_and, eval_of_orNotRest? h, eval_implies]
        rcases Ty.bool_cases (a.eval O leaves R env resets vals) with ha | ha <;>
          rcases Ty.bool_cases (c.eval O leaves R env resets vals) with hc | hc <;>
          simp [ha, hc]
      · rfl

theorem eval_andWith (fold : Bool) (a b : Circuit S I .bool) :
    (andWith fold a b).eval O leaves R env resets vals =
      (and a b).eval O leaves R env resets vals := by
  cases fold
  · exact eval_andS a b
  · exact eval_andFoldS a b

theorem eval_orS (a b : Circuit S I .bool) :
    (orS a b).eval O leaves R env resets vals = (or a b).eval O leaves R env resets vals := by
  unfold orS
  split
  · -- `a` is a constant
    rename_i v h
    rw [eq_of_isConst? h]
    rcases Ty.bool_cases v with rfl | rfl <;>
      rcases Ty.bool_cases (b.eval O leaves R env resets vals) with hb | hb <;>
      simp [*]
  · -- `b` is a constant
    rename_i w _ h
    rw [eq_of_isConst? h]
    rcases Ty.bool_cases w with rfl | rfl <;>
      rcases Ty.bool_cases (a.eval O leaves R env resets vals) with ha | ha <;>
      simp [*]
  · -- `a ∨ a` is `a`
    split <;> simp_all

theorem eval_orBits {τ : Ty} (a b : Circuit S I τ) :
    (orBits a b).eval O leaves R env resets vals =
      a.eval O leaves R env resets vals ||| b.eval O leaves R env resets vals := by
  unfold orBits
  split
  · -- `a` is a constant
    rename_i v h
    rw [eq_of_isConst? h]
    split
    · rename_i hv; simp [hv]
    · rfl
  · -- `b` is a constant
    rename_i w _ h
    rw [eq_of_isConst? h]
    split
    · rename_i hw; simp [hw]
    · rfl
  · rfl

theorem eval_impliesS (a b : Circuit S I .bool) :
    (impliesS a b).eval O leaves R env resets vals =
      (implies a b).eval O leaves R env resets vals := by
  simp [impliesS, implies, eval_orS, eval_notS]

theorem eval_muxThenStep {τ : Ty} {c c' : Circuit S I .bool} {x₁ x₂ e r : Circuit S I τ}
    (h : muxThenStep c c' x₁ x₂ e = some r) :
    r.eval O leaves R env resets vals =
      (mux c (mux c' x₁ x₂) e).eval O leaves R env resets vals := by
  unfold muxThenStep at h
  split at h
  · -- `mux c (mux c x₁ x₂) e` is `mux c x₁ e`
    cases h; subst_vars; simp only [eval_mux]; split <;> simp_all
  split at h
  · -- `mux c (mux c' x₁ e) e` is `mux (c ∧ c') x₁ e`
    cases h; subst_vars
    simp only [eval_mux, eval_andS, eval_and]
    rcases Ty.bool_cases (c.eval O leaves R env resets vals) with hc | hc <;>
      rcases Ty.bool_cases (c'.eval O leaves R env resets vals) with hc' | hc' <;>
      simp [*]
  split at h
  · -- `mux c (mux c' e x₂) e` is `mux (c ∧ ¬c') x₂ e`
    cases h; subst_vars
    simp only [eval_mux, eval_andS, eval_and, eval_notS, eval_not]
    rcases Ty.bool_cases (c.eval O leaves R env resets vals) with hc | hc <;>
      rcases Ty.bool_cases (c'.eval O leaves R env resets vals) with hc' | hc' <;>
      simp [*]
  · cases h

theorem eval_muxElseStep {τ : Ty} {c c' : Circuit S I .bool} {t y₁ y₂ r : Circuit S I τ}
    (h : muxElseStep c c' t y₁ y₂ = some r) :
    r.eval O leaves R env resets vals =
      (mux c t (mux c' y₁ y₂)).eval O leaves R env resets vals := by
  unfold muxElseStep at h
  split at h
  · -- `mux c t (mux c y₁ y₂)` is `mux c t y₂`
    cases h; subst_vars; simp only [eval_mux]; split <;> simp_all
  split at h
  · -- `mux c t (mux c' t y₂)` is `mux (c ∨ c') t y₂`
    cases h; subst_vars
    simp only [eval_mux, eval_orS, eval_or]
    rcases Ty.bool_cases (c.eval O leaves R env resets vals) with hc | hc <;>
      rcases Ty.bool_cases (c'.eval O leaves R env resets vals) with hc' | hc' <;>
      simp [*]
  split at h
  · -- `mux c t (mux c' y₁ t)` is `mux (c ∨ ¬c') t y₁`
    cases h; subst_vars
    simp only [eval_mux, eval_orS, eval_or, eval_notS, eval_not]
    rcases Ty.bool_cases (c.eval O leaves R env resets vals) with hc | hc <;>
      rcases Ty.bool_cases (c'.eval O leaves R env resets vals) with hc' | hc' <;>
      simp [*]
  · cases h

theorem eval_muxStep {τ : Ty} {c : Circuit S I .bool} {t e r : Circuit S I τ}
    (h : muxStep c t e = some r) :
    r.eval O leaves R env resets vals = (mux c t e).eval O leaves R env resets vals := by
  unfold muxStep at h
  split at h
  · -- a constant condition picks its branch
    rename_i v hc
    rw [eq_of_isConst? hc]
    cases h
    rcases Ty.bool_cases v with rfl | rfl <;> simp
  split at h
  · -- equal branches
    cases h; subst_vars; simp
  split at h
  · -- a multiplexer in the first branch
    rename_i c' x₁ x₂ _ ht
    rw [eq_of_asMux? ht]
    exact eval_muxThenStep h
  · -- a multiplexer in the second branch
    rename_i c' y₁ y₂ _ he
    rw [eq_of_asMux? he]
    exact eval_muxElseStep h
  · cases h

theorem eval_muxS {τ : Ty} (c : Circuit S I .bool) (t e : Circuit S I τ) :
    (muxS c t e).eval O leaves R env resets vals = (mux c t e).eval O leaves R env resets vals := by
  unfold muxS
  cases h : muxStep c t e with
  | none => rfl
  | some r => exact eval_muxStep h

theorem eval_gateS {τ : Ty} (g : Circuit S I .bool) (d : Circuit S I τ) :
    (gateS g d).eval O leaves R env resets vals =
      if g.eval O leaves R env resets vals = 1#1 then d.eval O leaves R env resets vals else 0 := by
  rw [gateS, eval_muxS, eval_mux, eval_const]

theorem eval_muxBoolStep {c t e r : Circuit S I .bool} (h : muxBoolStep c t e = some r) :
    r.eval O leaves R env resets vals = (mux c t e).eval O leaves R env resets vals := by
  unfold muxBoolStep at h
  split at h
  · -- a constant first branch: a disjunction or a conjunction with the condition
    rename_i v ht
    rw [eq_of_isConst? ht]
    cases h
    rcases Ty.bool_cases v with rfl | rfl <;>
      rcases Ty.bool_cases (c.eval O leaves R env resets vals) with hc | hc <;>
      rcases Ty.bool_cases (e.eval O leaves R env resets vals) with he | he <;>
      simp [*, eval_andS, eval_orS, eval_notS]
  · -- a constant second branch: likewise
    rename_i w _ he
    rw [eq_of_isConst? he]
    cases h
    rcases Ty.bool_cases w with rfl | rfl <;>
      rcases Ty.bool_cases (c.eval O leaves R env resets vals) with hc | hc <;>
      rcases Ty.bool_cases (t.eval O leaves R env resets vals) with ht | ht <;>
      simp [*, eval_andS, eval_orS, eval_notS]
  split at h
  · -- `mux c (a ∨ b) a` is `a ∨ (c ∧ b)`
    rename_i a b ho
    split at h
    · cases h; subst_vars
      rw [eq_of_asOr? ho]
      rcases Ty.bool_cases (c.eval O leaves R env resets vals) with hc | hc <;>
        rcases Ty.bool_cases (a.eval O leaves R env resets vals) with ha | ha <;>
        rcases Ty.bool_cases (b.eval O leaves R env resets vals) with hb | hb <;>
        simp [*, eval_andS, eval_orS, eval, Binop.eval]
    · cases h
  · cases h

theorem eval_muxB (c t e : Circuit S I .bool) :
    (muxB c t e).eval O leaves R env resets vals = (mux c t e).eval O leaves R env resets vals := by
  unfold muxB
  split
  · exact eval_muxS c t e
  split
  · -- equal branches
    subst_vars; simp
  cases hb : muxBoolStep c t e with
  | some r => exact eval_muxBoolStep hb
  | none =>
    cases hs : muxStep c t e with
    | some r => simpa [Option.orElse, hs] using eval_muxStep hs
    | none => simp [Option.orElse]

end Lemmas

end Circuit

end Tuna
