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
* **The machine is deterministic**, being a function, and a successful
  bounded run is a sequence of steps of the transition relation.
* **Sub-typing** is reflexive and has `std::object` on top.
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

/-- The reflexive, transitive closure of `step` on running machines. -/
inductive Steps : Machine → Machine → Prop
  | refl (m : Machine) : Steps m m
  | step {m m' m'' : Machine} : m.halted = false → m.step = .ok m' → Steps m' m'' → Steps m m''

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
      · split at h
        · rename_i m'' hs
          exact .step (by simpa using hh) hs (runFor_steps n m'' m' h)
        · cases h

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

/-- Joining a set with itself changes nothing. -/
theorem join_self (ts : Types) (s : ASet) : join ts s s = .ok s := by
  have hsub : ∀ v ∈ s.vals.toList, s.contains v = true := fun v hv => by
    simp only [contains, Array.contains_iff_mem]
    exact Array.mem_toList_iff.mp hv
  have hf : s.vals.foldl insert s = s := by
    rw [← Array.foldl_toList]
    exact foldl_insert_of_subset _ _ hsub
  unfold join
  by_cases he : s.isEmpty
  · simp only [he, ↓reduceIte]
    rfl
  · cases hr : s.restrictedType? <;> simp [he, hr, hf] <;> rfl

end Analysis.ASet

end T1k
