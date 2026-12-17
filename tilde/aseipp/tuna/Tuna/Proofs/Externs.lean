-- SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
-- SPDX-License-Identifier: Apache-2.0

module

public import Tuna.Externs
public import Tuna.Proofs.Semantics

/-!
# Lemmas of the library of externs

What the proofs use about the externs of the library (`Tuna.Externs`).
-/

@[expose] public section

/-! ## Lemmas of `Tuna.Externs` -/

/-! ### `ddr`: a memory controller with latency and queues -/

namespace Tuna.Externs

namespace Ddr

/-- `accept` succeeds exactly when its option has a value. -/
theorem accept_eq_ok {α : Type} {o : Option α} {a : α} : accept o = .ok a ↔ o = some a := by
  cases o <;> simp [accept]

/-- A `read` accepted on a state is accepted after a `deq`, which only
frees a place in the read queue. -/
theorem State.deq_read {s s' t : State} {a : BitVec 16} (h : s.deq = some s')
    (hr : s.read a = some t) : ∃ t', s'.read a = some t' := by
  unfold State.deq at h
  split at h
  · rename_i rest heq
    cases h
    unfold State.read at hr ⊢
    rw [heq] at hr
    split at hr
    · rename_i hlt
      exact ⟨_, ite_eq_left (by simp at hlt ⊢; omega)⟩
    · cases hr
  · cases h

/-- A `write` accepted on a state is accepted after a `deq`, which does
not touch the write queue. -/
theorem State.deq_write {s s' t : State} {a : BitVec 16} {d : BitVec 32} (h : s.deq = some s')
    (hw : s.write a d = some t) : ∃ t', s'.write a d = some t' := by
  unfold State.deq at h
  split at h
  · cases h
    unfold State.write at hw ⊢
    split at hw
    · exact ⟨_, ite_eq_left ‹_›⟩
    · cases hw
  · cases h

/-- A `write` accepted on a state is accepted after a `read`, which does
not touch the write queue. -/
theorem State.read_write {s s' t : State} {a b : BitVec 16} {d : BitVec 32}
    (h : s.read a = some s') (hw : s.write b d = some t) : ∃ t', s'.write b d = some t' := by
  unfold State.read at h
  split at h
  · cases h
    unfold State.write at hw ⊢
    split at hw
    · exact ⟨_, ite_eq_left ‹_›⟩
    · cases hw
  · cases h

/-- Ordered readiness (`Denot.CallDriven.ready`): a call of a later
action method that the controller accepts on a state, it still accepts
after a successful call of an earlier one (`State.deq_read`,
`State.deq_write`, `State.read_write`). So a cycle's calls, each accepted
on the state the cycle started in, are all applied at its commit. -/
theorem ready_ordered (c : String) : ∀ (m' m : Fin (iface c).actions.length), m' < m →
    ∀ (s s' : (denot c).State)
    (a' : (iface c).actions[m'].arg.denote) (a : (iface c).actions[m].arg.denote),
    (denot c).action m' s a' = .ok s' → (∃ t, (denot c).action m s a = .ok t) →
    ∃ t, (denot c).action m s' a = .ok t := by
  intro m' m hlt s s' a' a h₁ ⟨t, ht⟩
  rcases m' with ⟨_ | _ | _ | i, hi⟩ <;> rcases m with ⟨_ | _ | _ | j, hj⟩
  all_goals try (exfalso; simp [iface] at hi <;> omega)
  all_goals try (exfalso; simp [iface] at hj <;> omega)
  all_goals try (exfalso; simp [Fin.lt_def] at hlt <;> omega)
  all_goals simp only [denot] at h₁ ht ⊢
  · obtain ⟨u, hu⟩ := State.deq_read (accept_eq_ok.mp h₁) (accept_eq_ok.mp ht)
    exact ⟨u, accept_eq_ok.mpr hu⟩
  · obtain ⟨u, hu⟩ := State.deq_write (accept_eq_ok.mp h₁) (accept_eq_ok.mp ht)
    exact ⟨u, accept_eq_ok.mpr hu⟩
  · obtain ⟨u, hu⟩ := State.read_write (accept_eq_ok.mp h₁) (accept_eq_ok.mp ht)
    exact ⟨u, accept_eq_ok.mpr hu⟩

end Ddr

end Tuna.Externs

/-! ### The library -/

namespace Tuna.Externs

/-- `oracleWith` is `Oracle.ofList` of `own` and then of the library on the
clock of the instance's methods (`table`). -/
theorem oracleWith_denot (own : List (String × (Σ I : Interface, Denot I))) (name : String)
    (I : Interface) :
    (oracleWith own).denot name I =
      Oracle.ofList.find name I (own ++ ((soleClock? I).map table).getD []) := by
  have lib : ∀ (c : String) (es : List Extern), oracleWith.library c name I es =
      Oracle.ofList.find name I (es.map fun e => (e.name, ⟨e.iface c, e.denot c⟩)) := by
    intro c es
    induction es with
    | nil => rfl
    | cons e es ih => simp only [oracleWith.library, List.map_cons, Oracle.ofList.find, ih]
  induction own with
  | nil =>
    simp only [oracleWith, oracleWith.find?, List.nil_append]
    cases h : soleClock? I with
    | none => rfl
    | some c => exact lib c all
  | cons x own ih =>
    obtain ⟨n, J, d⟩ := x
    simp only [oracleWith, oracleWith.find?, List.cons_append, Oracle.ofList.find] at ih ⊢
    by_cases h : n = name ∧ J = I
    · rw [dite_eq_left h, dite_eq_left h]
    · rw [dite_eq_right h, dite_eq_right h]
      exact ih

end Tuna.Externs
