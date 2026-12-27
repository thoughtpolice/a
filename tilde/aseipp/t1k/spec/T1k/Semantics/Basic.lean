-- SPDX-FileCopyrightText: © 2026 Austin Seipp
-- SPDX-License-Identifier: Apache-2.0

import T1k.Analysis.Domain
import T1k.Arith
import T1k.Interp

/-!
# First theorems

Facts the rest of the semantics builds on (`docs/design.md`, section 5).

* **Integers stay in range.** Every `std::int` an operation produces fits
  the target's width, given operands that do. With the literal parser
  (which checks the range) and the conversions (which check it too), this
  is the invariant that every `int` on the machine's stack is a value of
  the target.
* **The machine is deterministic**, being a function, and its bounded runs
  (`runFor`) are exactly the runs of the transition relation (`Steps`).
  `T1k.Semantics.Core` gives the denotational semantics and its adequacy.
* **Sub-typing** is reflexive and has `std::object` on top.
* **The memory model**: read-only is deep and absorbing, and outliving is a
  preorder on regions.
* **Abstract sets**: joining a set with itself changes nothing.
-/

set_option linter.unusedSimpArgs false

namespace T1k

/-! ## Integers -/

theorem Target.intFits_iff {t : Target} {n : Int} :
    t.intFits n = true ↔ t.intMin ≤ n ∧ n ≤ t.intMax := by
  simp [Target.intFits]

namespace Arith

theorem checked_fits {t : Target} {n c : Int} (h : checked t n = .ok c) : t.intFits c := by
  unfold checked at h
  split at h
  · cases h; assumption
  · cases h

theorem intBits_fits (t : Target) (f : BitVec t.intBits → BitVec t.intBits → BitVec t.intBits)
    (a b : Int) : t.intFits (intBits t f a b) := by
  have h1 := BitVec.toInt_lt (x := f (BitVec.ofInt t.intBits a) (BitVec.ofInt t.intBits b))
  have h2 := BitVec.le_toInt (f (BitVec.ofInt t.intBits a) (BitVec.ofInt t.intBits b))
  rw [Target.intFits_iff]
  simp only [intBits, Target.intMin, Target.intMax]
  omega

theorem intBin_fits {t : Target} {op : Bin} {a b c : Int} (ha : t.intFits a) (hb : t.intFits b)
    (h : intBin t op a b = .ok c) : t.intFits c := by
  rw [Target.intFits_iff] at ha hb
  cases op <;> simp only [intBin] at h
  all_goals first
    | exact checked_fits h
    | (split at h <;> first | cases h | exact checked_fits h)
    | (cases h; exact intBits_fits _ _ _ _)
    | (cases h; rw [Target.intFits_iff]; simp only [Int.min_def, Int.max_def]; split <;> omega)

theorem intUn_fits {t : Target} {op : Un} {a c : Int} (h : intUn t op a = .ok c) :
    t.intFits c := by
  cases op <;> simp only [intUn] at h
  all_goals first
    | exact checked_fits h
    | (cases h; exact intBits_fits _ _ _ _)

/-- Converting a modular value to `std::int` checks the range. -/
theorem toIntChecked_fits {k : IntKind} {t : Target} {x : BitVec k.width} {c : Int}
    (h : toIntChecked k t x = .ok c) : t.intFits c := by
  unfold toIntChecked at h
  simp only at h
  split at h
  · cases h; assumption
  · cases h

end Arith

/-! ## The machine -/

namespace Machine

/-- The reflexive, transitive closure of `step` on machines that run: not
halted, and not waiting for input (`runFor` stops at either). -/
inductive Steps : Machine → Machine → Prop
  | refl (m : Machine) : Steps m m
  | step {m m' m'' : Machine} : m.halted = false → m.waiting = false → m.step = .ok m' →
      Steps m' m'' → Steps m m''

theorem step_deterministic {m a b : Machine} (ha : m.step = .ok a) (hb : m.step = .ok b) :
    a = b := by
  rw [ha] at hb
  cases hb
  rfl

/-- A successful bounded run is a run of the transition relation. -/
theorem runFor_steps : ∀ (n : Nat) (m m' : Machine), m.runFor n = .ok m' → Steps m m'
  | 0, m, m', h => by
    simp only [runFor] at h
    cases h
    exact .refl m
  | n + 1, m, m', h => by
    simp only [runFor] at h
    split at h
    · cases h; exact .refl m
    · rename_i hh
      split at h
      · cases h; exact .refl m
      · rename_i hw
        split at h
        · rename_i m'' hs
          exact .step (by simpa using hh) (by simpa using hw) (step_ok_iff.mpr hs)
            (runFor_steps n m'' m' h)
        · cases h

/-- Every run of the transition relation is a bounded run: `runFor` and
`Steps` are the same relation. -/
theorem steps_runFor {m m' : Machine} (h : Steps m m') : ∃ n, m.runFor n = .ok m' := by
  induction h with
  | refl m => exact ⟨0, rfl⟩
  | @step m m1 _ hh hw hs _ ih =>
    obtain ⟨n, hn⟩ := ih
    exact ⟨n + 1, by simp [runFor, hh, hw, step_ok_iff.mp hs, hn]⟩

theorem runFor_iff_steps {m m' : Machine} : (∃ n, m.runFor n = .ok m') ↔ Steps m m' :=
  ⟨fun ⟨n, h⟩ => runFor_steps n m m' h, steps_runFor⟩

/-- A run that halts stays halted: the transition relation stops there. -/
theorem runFor_halted {m : Machine} (h : m.halted = true) (n : Nat) : m.runFor n = .ok m := by
  cases n <;> simp [runFor, h]

/-- A machine waiting for input does not move until the host supplies some. -/
theorem runFor_waiting {m : Machine} (h : m.waiting = true) (n : Nat) : m.runFor n = .ok m := by
  cases n <;> simp [runFor, h]

end Machine

/-! ## Sub-typing -/

namespace Types

theorem isSubtype_refl (ts : Types) (a : TypeId) : ts.isSubtype a a = true := by
  simp [isSubtype, isSubtype.go]

theorem isSubtype_object (ts : Types) (a : TypeId) : ts.isSubtype a TypeId.object = true := by
  simp [isSubtype]

end Types

/-! ## The memory model -/

/-- Read-only is deep and absorbing: a value read through capabilities `a`
then `b` is read-only if either was. -/
theorem Value.through_through (a b : Bool) (v : Value) :
    (v.through b).through a = v.through (a || b) := by
  cases v <;> cases a <;> cases b <;> rfl

/-- Capabilities do not change what equality sees. -/
theorem Value.same_readonly (v w : Value) : v.readonly.same w.readonly = v.same w := by
  cases v <;> cases w <;> rfl

namespace Analysis

/-- Outliving is a preorder on regions, given one on call nodes: a region
outlives itself, and outliving composes (`docs/design.md`, section 4.1). -/
theorem outlives_refl {anc : NodeId → NodeId → Bool} (h : ∀ n, anc n n = true) (r : Region) :
    outlives anc r r = true := by
  unfold outlives
  cases hr : r.owner? <;> simp [h]

theorem outlives_trans {anc : NodeId → NodeId → Bool}
    (h : ∀ a b c, anc a b = true → anc b c = true → anc a c = true) {r s t : Region}
    (h1 : outlives anc r s = true) (h2 : outlives anc s t = true) : outlives anc r t = true := by
  unfold outlives at *
  cases hr : r.owner? <;> cases hs : s.owner? <;> cases ht : t.owner? <;>
    simp_all
  exact h _ _ _ h1 h2

end Analysis

/-! ## Abstract sets -/

namespace Analysis.ASet

theorem insert_of_contains {s : ASet} {v : AVal} (h : s.contains v = true) : s.insert v = s := by
  simp [insert, h]

theorem foldl_insert_of_subset (s : ASet) (vs : List AVal) (h : ∀ v ∈ vs, s.contains v = true) :
    vs.foldl insert s = s := by
  induction vs with
  | nil => rfl
  | cons v vs ih =>
    simp only [List.foldl_cons]
    rw [insert_of_contains (h v (by simp))]
    exact ih fun w hw => h w (by simp [hw])

/-- A sorted array adds nothing to itself. -/
theorem extraFrom_self (a : Array AVal) : ∀ (n i : Nat), a.size - i = n → extraFrom a a i i = 0 := by
  intro n
  induction n with
  | zero =>
    intro i h
    have hi : ¬ i < a.size := by omega
    rw [extraFrom]
    simp [hi]
    omega
  | succ n ih =>
    intro i h
    have hi : i < a.size := by omega
    rw [extraFrom]
    simp only [hi, dite_true, beq_self_eq_true, ite_true]
    exact ih (i + 1) (by omega)

/-- Joining a set with itself changes nothing. -/
theorem join_self (ts : Types) (s : ASet) : join ts s s = .ok s := by
  have he0 : extraFrom s.vals s.vals 0 0 = 0 := extraFrom_self s.vals s.vals.size 0 (by omega)
  unfold join
  by_cases he : s.isEmpty
  · simp only [he, ↓reduceIte]
    rfl
  · cases hr : s.restrictedType? <;> simp [he, hr, he0] <;> rfl

end Analysis.ASet

end T1k
