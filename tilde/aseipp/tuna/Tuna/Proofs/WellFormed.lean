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

private theorem total_nil : total ([] : CallCounts S) = 0 := rfl

/-- The total of a table with one more entry. -/
private theorem total_cons (e : (Fin S.length × Nat) × Nat) (t : CallCounts S) :
    total (e :: t) = e.2 + total t := by
  simp [total]

theorem total_insertWith_add (k : Fin S.length × Nat) (n : Nat) (t : CallCounts S) :
    total (insertWith (· + ·) k n t) = total t + n := by
  fun_induction insertWith (· + ·) k n t <;> simp_all [total_cons, total_nil] <;> omega

theorem total_insertWith_max_le (k : Fin S.length × Nat) (n : Nat) (t : CallCounts S) :
    total (insertWith max k n t) ≤ total t + n := by
  fun_induction insertWith max k n t <;> simp_all [total_cons, total_nil] <;> omega

theorem total_seq (t u : CallCounts S) : total (seq t u) = total t + total u := by
  induction u generalizing t with
  | nil => simp [seq, total]
  | cons e u ih =>
    obtain ⟨k, n⟩ := e
    simp only [seq, List.foldl_cons] at ih ⊢
    rw [ih, total_insertWith_add, total_cons]
    omega

theorem total_alt_le (t u : CallCounts S) : total (alt t u) ≤ total t + total u := by
  induction u generalizing t with
  | nil => simp [alt, total]
  | cons e u ih =>
    obtain ⟨k, n⟩ := e
    have := total_insertWith_max_le k n t
    simp only [alt, List.foldl_cons, total_cons] at ih ⊢
    have := ih (insertWith max k n t)
    omega

end CallCounts

namespace Action

variable {S : Scope}

/-- No path makes more value calls than the action has: the table's total
is at most the length of `valueCalls`. Without an `ite` the two agree, as
the tests check. -/
theorem valueCallCounts_total_le {Γ : Ctx} {τ : Ty} (a : Action S Γ τ) :
    a.valueCallCounts.total ≤ a.valueCalls.length := by
  induction a with
  | ite c t e ihc iht ihe =>
    -- a choice counts the larger of its branches' counts
    have := CallCounts.total_alt_le t.valueCallCounts e.valueCallCounts
    simp only [valueCallCounts, valueCalls, CallCounts.total_seq, List.length_append]; omega
  | _ =>
    simp only [valueCallCounts, valueCalls, CallCounts.total_seq, List.length_append] at * <;>
      simp [CallCounts.total] at * <;> omega

end Action

end Tuna
