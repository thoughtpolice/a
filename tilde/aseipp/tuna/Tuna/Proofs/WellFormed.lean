-- SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
-- SPDX-License-Identifier: Apache-2.0

module

public import Tuna.Check.WellFormed
public import Tuna.Proofs.IR

/-!
# Lemmas of well-formedness

What the proofs use about the well-formedness checks
(`Tuna.Check.WellFormed`).
-/

@[expose] public section

namespace Tuna

/-! ## Lemmas of `Tuna.Check.WellFormed` -/

/-! ### Counting value calls (static β) -/

namespace CallCounts

variable {S : Scope}

theorem total_insertWith_add (k : Fin S.length × Nat) (n : Nat) (t : CallCounts S) :
    total (insertWith (· + ·) k n t) = total t + n := by
  induction t with
  | nil => simp [insertWith, total]
  | cons e t ih =>
    obtain ⟨k', n'⟩ := e
    by_cases h : k' = k
    · simp [insertWith, total, h]; omega
    · simp only [total] at ih
      simp [insertWith, total, h, ih]; omega

theorem total_insertWith_max_le (k : Fin S.length × Nat) (n : Nat) (t : CallCounts S) :
    total (insertWith max k n t) ≤ total t + n := by
  induction t with
  | nil => simp [insertWith, total]
  | cons e t ih =>
    obtain ⟨k', n'⟩ := e
    by_cases h : k' = k
    · simp [insertWith, total, h]; omega
    · simp only [total] at ih
      simp [insertWith, total, h]; omega

theorem total_seq (t u : CallCounts S) : total (seq t u) = total t + total u := by
  induction u generalizing t with
  | nil => simp [seq, total]
  | cons e u ih =>
    obtain ⟨k, n⟩ := e
    have := ih (insertWith (· + ·) k n t)
    simp only [seq, List.foldl_cons] at this ⊢
    rw [this, total_insertWith_add]
    simp [total]; omega

theorem total_alt_le (t u : CallCounts S) : total (alt t u) ≤ total t + total u := by
  induction u generalizing t with
  | nil => simp [alt, total]
  | cons e u ih =>
    obtain ⟨k, n⟩ := e
    have := ih (insertWith max k n t)
    have := total_insertWith_max_le k n t
    simp only [alt, List.foldl_cons] at *
    simp [total] at *; omega

end CallCounts

namespace Action

variable {S : Scope}

/-- No path makes more value calls than the action has: the table's total
is at most the length of `valueCalls`. Without an `ite` the two agree, as
the tests check. -/
theorem valueCallCounts_total_le {Γ : Ctx} {τ : Ty} (a : Action S Γ τ) :
    a.valueCallCounts.total ≤ a.valueCalls.length := by
  induction a with
  | const | var | abort => simp [valueCallCounts, valueCalls, CallCounts.total]
  | let_ _ _ _ ihe ihb =>
    simp only [valueCallCounts, valueCalls, CallCounts.total_seq, List.length_append]; omega
  | seq _ _ iha ihb =>
    simp only [valueCallCounts, valueCalls, CallCounts.total_seq, List.length_append]; omega
  | ite c t e ihc iht ihe =>
    have := CallCounts.total_alt_le t.valueCallCounts e.valueCallCounts
    simp only [valueCallCounts, valueCalls, CallCounts.total_seq, List.length_append]; omega
  | unop _ _ ih => simpa [valueCallCounts, valueCalls] using ih
  | binop _ _ _ iha ihb =>
    simp only [valueCallCounts, valueCalls, CallCounts.total_seq, List.length_append]; omega
  | callValue _ _ _ ih =>
    simp only [valueCallCounts, valueCalls, CallCounts.total_seq, List.length_append]
    simp only [CallCounts.total] at ih ⊢
    simp; omega
  | callAction _ _ _ ih => simpa [valueCallCounts, valueCalls] using ih

end Action

/-! ### The checks -/

namespace Design

theorem wf_iff (D : Design) : D.wf = true ↔ D.WF := by
  simp [wf, WF]

end Design

end Tuna
