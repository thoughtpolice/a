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
  unfold State.read at hr ⊢
  split at h <;> cases h <;> simp_all
  omega

/-- A `write` accepted on a state is accepted after a `deq`, which does
not touch the write queue. -/
theorem State.deq_write {s s' t : State} {a : BitVec 16} {d : BitVec 32} (h : s.deq = some s')
    (hw : s.write a d = some t) : ∃ t', s'.write a d = some t' := by
  unfold State.deq at h
  unfold State.write at hw ⊢
  split at h <;> cases h <;> simp_all

/-- A `write` accepted on a state is accepted after a `read`, which does
not touch the write queue. -/
theorem State.read_write {s s' t : State} {a b : BitVec 16} {d : BitVec 32}
    (h : s.read a = some s') (hw : s.write b d = some t) : ∃ t', s'.write b d = some t' := by
  unfold State.read at h
  unfold State.write at hw ⊢
  split at h <;> cases h <;> simp_all

/-- Ordered readiness (`Denot.CallDriven.ready`): a call of a later
action method that the controller accepts on a state, it still accepts
after a successful call of an earlier one (`State.deq_read`,
`State.deq_write`, `State.read_write`). So a cycle's calls, each accepted
on the state the cycle started in, are all applied at its commit. -/
theorem ready_ordered (c : String) (rs : List ResetPort) :
    ∀ (m' m : Fin (iface c rs).actions.length), m' < m →
    ∀ (s s' : (denot c rs).State)
    (a' : (iface c rs).actions[m'].arg.denote) (a : (iface c rs).actions[m].arg.denote),
    (denot c rs).action m' s a' = .ok s' → (∃ t, (denot c rs).action m s a = .ok t) →
    ∃ t, (denot c rs).action m s' a = .ok t := by
  intro m' m hlt s s' a' a h₁ ⟨t, ht⟩
  -- the pairs of methods `m' < m` of the three
  rcases m' with ⟨_ | _ | _ | i, hi⟩ <;> rcases m with ⟨_ | _ | _ | j, hj⟩
  all_goals try (exfalso; simp [iface] at hi hj hlt <;> omega)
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

/-! ### `bram` -/

/-- A `bram` is call-driven (`Denot.CallDriven`), whatever its widths,
clock, resets and image: a tick changes nothing, and no action method
refuses. So the ORAAT theorems with externs apply to designs that use it. -/
theorem Bram.callDriven (p : Params) (c : String) (rs : List ResetPort) (args : ExternArgs) :
    (Bram.denot p c rs args).CallDriven where
  tick _ _ := rfl
  ready m' m _ s s' a' a _ _ := by
    match m, a with
    | ⟨0, _⟩, _ => exact ⟨_, rfl⟩
    | ⟨1, _⟩, _ => exact ⟨_, rfl⟩
    | ⟨_ + 2, h⟩, _ => exact absurd h (by simp only [Bram.iface]; split <;> simp)

end Tuna.Externs
