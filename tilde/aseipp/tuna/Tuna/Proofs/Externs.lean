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

/-- `oracleWith` gives an instance the first entry of `own` of its name and
interface, whatever its arguments, before the library. -/
theorem oracleWith_own (own : List (String × (Σ I : Interface, Denot I))) (name : String)
    (I : Interface) (args : ExternArgs) (d : Denot I) (h : oracleWith.find? name I own = some d) :
    (oracleWith own).denot name I args = d := by
  simp only [oracleWith, h]

/-- `oracleWith.find?` is `Oracle.ofList.find` where it finds an entry. -/
theorem oracleWith_find? (own : List (String × (Σ I : Interface, Denot I))) (name : String)
    (I : Interface) (d : Denot I) (h : oracleWith.find? name I own = some d) :
    Oracle.ofList.find name I own = d := by
  induction own with
  | nil => cases h
  | cons x own ih =>
    obtain ⟨n, J, d'⟩ := x
    simp only [oracleWith.find?] at h
    simp only [Oracle.ofList.find]
    by_cases hc : n = name ∧ J = I
    · rw [dite_eq_left hc] at h ⊢
      exact Option.some.inj h
    · rw [dite_eq_right hc] at h ⊢
      exact ih h

/-! ### `bram` -/

/-- A `bram` is call-driven (`Denot.CallDriven`), whatever its widths,
clock and image: a tick changes nothing, and no action method refuses. So
the ORAAT theorems with externs apply to designs that use it. -/
theorem Bram.callDriven (p : Params) (c : String) (args : ExternArgs) :
    (Bram.denot p c args).CallDriven where
  tick _ _ := rfl
  ready m' m _ s s' a' a _ _ := by
    match m, a with
    | ⟨0, _⟩, _ => exact ⟨_, rfl⟩
    | ⟨1, _⟩, _ => exact ⟨_, rfl⟩
    | ⟨_ + 2, h⟩, _ => exact absurd h (by simp only [Bram.iface]; split <;> simp)

end Tuna.Externs
