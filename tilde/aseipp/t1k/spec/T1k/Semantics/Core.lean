-- SPDX-FileCopyrightText: © 2026 Austin Seipp
-- SPDX-License-Identifier: Apache-2.0

import T1k.Semantics.Basic

/-!
# The denotational semantics, and adequacy

`docs/design.md`, section 5. The machine (`Machine.step`) is the operational
semantics; this module gives code a denotational one and proves that the
two agree, aborts and non-termination included.

**Denotation.** The meaning of a running function is what its frame comes to:
the machine once the frame has returned, an abort with its message, or
nothing when it runs forever. It is the least fixed point (`partial_fixpoint`,
in the option monad) of the equations that a step of the function's code
gives, `den d m` being the meaning of the code running in `m` until the
machine first goes below `d` frames:

* below `d` frames, the code has returned;
* a step that fails is an abort;
* a step that pushes a frame is a call: the meaning of the callee, which runs
  until its frame returns, then that of the caller from where it returned;
* any other step (an opcode of the function, a primitive, a jump, the
  return itself) goes on.

Loops are least fixed points through the last case, calls through the third,
so a function's meaning is built from its callees' (`denCode`), and a
function that does not return, by a loop or by recursion, means nothing.
The opcodes themselves mean what the machine makes of them, one step each:
the denotation adds the structure of calls and the fixed points, not a
second definition of every primitive, so that every feature of the machine
(the memory model's included) has a meaning by construction.

**Adequacy.** Running from `m`, the machine first goes below `d` frames at
`m'` (`Reach`) if and only if `den d m = some (.ok m')`, and fails with
message `e` at `d` frames or more (`Abort`) if and only if
`den d m = some (.error e)`; so `den d m = none` if and only if the machine
does neither, running forever at `d` frames or more. Soundness is by fixed
point induction, completeness by induction on the length of the run, with a
run that returns below `d` split where it first returns from a call.
-/

namespace T1k.Semantics

/-- The number of frames: a function's code runs at the depth its frame was
pushed at. -/
def depth (m : Machine) : Nat := m.frames.size

/-- What running code comes to: the machine once its frame has returned, an
abort with its message, or `none` for a run that does not end. -/
abbrev Outcome := Option (Except String Machine)

/-- The meaning of the code running in `m`, until the machine first has fewer
than `d` frames. -/
def den (d : Nat) (m : Machine) : Outcome :=
  if depth m < d then some (.ok m)
  else match m.step with
    | .error e => some (.error e.msg)
    | .ok m' =>
      if depth m < depth m' then
        den (depth m') m' >>= fun
          | .ok m'' => den d m''
          | .error e => some (.error e)
      else den d m'
partial_fixpoint

/-- The meaning of a function's code: entering it pushes its frame, which
then runs until it returns. -/
def denCode (c : Code) (m : Machine) : Outcome :=
  match (M.enterCode c).run.run m with
  | (.ok _, m') => den (depth m') m'
  | (.error e, _) => some (.error e)

/-! ## The operational side -/

/-- `Reach d n m m'`: run from `m`, the machine first has fewer than `d`
frames after `n` steps, at `m'`. -/
inductive Reach (d : Nat) : Nat → Machine → Machine → Prop
  | stop {m : Machine} : depth m < d → Reach d 0 m m
  | step {n : Nat} {m m' m'' : Machine} :
      d ≤ depth m → m.step = .ok m' → Reach d n m' m'' → Reach d (n + 1) m m''

/-- `Abort d n m e`: run from `m`, the machine fails with message `e` after
`n` steps at `d` frames or more. -/
inductive Abort (d : Nat) : Nat → Machine → String → Prop
  | here {m : Machine} {e : Err} : d ≤ depth m → m.step = .error e → Abort d 0 m e.msg
  | step {n : Nat} {m m' : Machine} {msg : String} :
      d ≤ depth m → m.step = .ok m' → Abort d n m' msg → Abort d (n + 1) m msg

theorem Reach.trans {d d' n k : Nat} {a b c : Machine} (h : d ≤ d')
    (h1 : Reach d' n a b) (h2 : Reach d k b c) : Reach d (n + k) a c := by
  induction h1 with
  | stop _ => simpa using h2
  | @step n _ _ _ hd hs _ ih =>
    rw [show n + 1 + k = n + k + 1 by omega]
    exact .step (Nat.le_trans h hd) hs (ih h2)

theorem Reach.abort {d d' n k : Nat} {a b : Machine} {e : String} (h : d ≤ d')
    (h1 : Reach d' n a b) (h2 : Abort d k b e) : Abort d (n + k) a e := by
  induction h1 with
  | stop _ => simpa using h2
  | @step n _ _ _ hd hs _ ih =>
    rw [show n + 1 + k = n + k + 1 by omega]
    exact .step (Nat.le_trans h hd) hs (ih h2)

theorem Abort.weaken {d d' n : Nat} {a : Machine} {e : String} (h : d ≤ d')
    (h1 : Abort d' n a e) : Abort d n a e := by
  induction h1 with
  | here hd hs => exact .here (Nat.le_trans h hd) hs
  | step hd hs _ ih => exact .step (Nat.le_trans h hd) hs ih

/-- A run that goes below `d` frames goes below any `d' ≥ d` first. -/
theorem Reach.split {d d' n : Nat} {a c : Machine} (h : d ≤ d') (hr : Reach d n a c) :
    ∃ b k j, k + j = n ∧ Reach d' k a b ∧ Reach d j b c := by
  induction hr with
  | @stop m hlt => exact ⟨m, 0, 0, rfl, .stop (by omega), .stop hlt⟩
  | @step n m m' m'' hd hs hr ih =>
    by_cases hlt : depth m < d'
    · exact ⟨m, 0, n + 1, by omega, .stop hlt, .step hd hs hr⟩
    · obtain ⟨b, k, j, hkj, h1, h2⟩ := ih
      exact ⟨b, k + 1, j, by omega, .step (by omega) hs h1, h2⟩

/-- A run that fails at `d` frames or more either fails at `d'` frames or
more, or goes below `d'` frames first. -/
theorem Abort.split {d d' n : Nat} {a : Machine} {e : String} (ha : Abort d n a e) :
    Abort d' n a e ∨ ∃ b k j, k + j = n ∧ Reach d' k a b ∧ Abort d j b e := by
  induction ha with
  | @here m err hd hs =>
    by_cases hlt : depth m < d'
    · exact .inr ⟨m, 0, 0, rfl, .stop hlt, .here hd hs⟩
    · exact .inl (.here (by omega) hs)
  | @step n m m' msg hd hs ha ih =>
    by_cases hlt : depth m < d'
    · exact .inr ⟨m, 0, n + 1, by omega, .stop hlt, .step hd hs ha⟩
    · rcases ih with ih | ⟨b, k, j, hkj, h1, h2⟩
      · exact .inl (.step (by omega) hs ih)
      · exact .inr ⟨b, k + 1, j, by omega, .step (by omega) hs h1, h2⟩

/-! ## Completeness: what the machine does, the denotation says

By induction on a bound `N` of the run's length, since a call's run is cut
in two at its return, which is no sub-derivation. -/

theorem den_of_reach_le : ∀ (N n d : Nat) (m m' : Machine), n ≤ N → Reach d n m m' →
    den d m = some (.ok m') := by
  intro N
  induction N with
  | zero =>
    intro n d m m' hn hr
    cases hr with
    | stop hlt => rw [den]; simp [hlt]
    | step => omega
  | succ N ih =>
    intro n d m m' hn hr
    cases hr with
    | stop hlt => rw [den]; simp [hlt]
    | @step k _ m1 _ hd hs hr =>
      rw [den]
      simp only [show ¬ depth m < d by omega, ↓reduceIte, hs]
      by_cases hcall : depth m < depth m1
      · simp only [hcall, ↓reduceIte]
        obtain ⟨b, k1, j, hkj, h1, h2⟩ := Reach.split (d' := depth m1) (by omega) hr
        rw [ih k1 _ _ _ (by omega) h1]
        exact ih j _ _ _ (by omega) h2
      · simp only [hcall, ↓reduceIte]
        exact ih k _ _ _ (by omega) hr

theorem den_of_reach (n d : Nat) (m m' : Machine) (hr : Reach d n m m') :
    den d m = some (.ok m') :=
  den_of_reach_le n n d m m' (Nat.le_refl n) hr

theorem den_of_abort_le : ∀ (N n d : Nat) (m : Machine) (e : String), n ≤ N → Abort d n m e →
    den d m = some (.error e) := by
  intro N
  induction N with
  | zero =>
    intro n d m e hn ha
    cases ha with
    | here hd hs => rw [den]; simp [show ¬ depth m < d by omega, hs]
    | step => omega
  | succ N ih =>
    intro n d m e hn ha
    cases ha with
    | here hd hs => rw [den]; simp [show ¬ depth m < d by omega, hs]
    | @step k _ m1 _ hd hs ha =>
      rw [den]
      simp only [show ¬ depth m < d by omega, ↓reduceIte, hs]
      by_cases hcall : depth m < depth m1
      · simp only [hcall, ↓reduceIte]
        rcases Abort.split (d' := depth m1) ha with h1 | ⟨b, k1, j, hkj, h1, h2⟩
        · rw [ih k _ _ _ (by omega) h1]
          rfl
        · rw [den_of_reach k1 _ _ _ h1]
          exact ih j _ _ _ (by omega) h2
      · simp only [hcall, ↓reduceIte]
        exact ih k _ _ _ (by omega) ha

theorem den_of_abort (n d : Nat) (m : Machine) (e : String) (ha : Abort d n m e) :
    den d m = some (.error e) :=
  den_of_abort_le n n d m e (Nat.le_refl n) ha

/-! ## Soundness: what the denotation says, the machine does -/

/-- What an outcome says the machine does. -/
def Agrees (d : Nat) (m : Machine) : Except String Machine → Prop
  | .ok m' => ∃ n, Reach d n m m'
  | .error e => ∃ n, Abort d n m e

theorem agrees_of_den : ∀ (d : Nat) (m : Machine) (r : Except String Machine),
    den d m = some r → Agrees d m r := by
  refine den.fixpoint_induct
    (motive := fun f => ∀ d m r, f d m = some r → Agrees d m r) ?adm ?step
  case adm =>
    exact Lean.Order.admissible_pi_apply _ fun d =>
      Lean.Order.admissible_pi_apply _ fun m =>
        Lean.Order.admissible_pi _ fun r => Lean.Order.Option.admissible_eq_some _ r
  case step =>
    intro f ih d m r h
    dsimp only at h
    by_cases hlt : depth m < d
    · simp only [hlt, ↓reduceIte, Option.some.injEq] at h
      subst h
      exact ⟨0, .stop hlt⟩
    · simp only [hlt, ↓reduceIte] at h
      cases hs : m.step with
      | error e =>
        simp only [hs, Option.some.injEq] at h
        subst h
        exact ⟨0, .here (by omega) hs⟩
      | ok m1 =>
        simp only [hs] at h
        by_cases hcall : depth m < depth m1
        · -- A call: the callee's outcome, then the caller's.
          simp only [hcall, ↓reduceIte] at h
          cases hc : f (depth m1) m1 with
          | none => simp [hc] at h
          | some r1 =>
            have h1 := ih _ _ _ hc
            cases r1 with
            | ok m2 =>
              simp only [hc, Option.bind_eq_bind, Option.bind_some] at h
              obtain ⟨k, hk⟩ := h1
              have h2 := ih _ _ _ h
              cases r with
              | ok m3 =>
                obtain ⟨j, hj⟩ := h2
                exact ⟨k + j + 1, .step (by omega) hs (Reach.trans (by omega) hk hj)⟩
              | error e =>
                obtain ⟨j, hj⟩ := h2
                exact ⟨k + j + 1, .step (by omega) hs (Reach.abort (by omega) hk hj)⟩
            | error e =>
              simp only [hc, Option.bind_eq_bind, Option.bind_some, Option.some.injEq] at h
              subst h
              obtain ⟨k, hk⟩ := h1
              exact ⟨k + 1, .step (by omega) hs (Abort.weaken (by omega) hk)⟩
        · simp only [hcall, ↓reduceIte] at h
          have h2 := ih _ _ _ h
          cases r with
          | ok m3 =>
            obtain ⟨j, hj⟩ := h2
            exact ⟨j + 1, .step (by omega) hs hj⟩
          | error e =>
            obtain ⟨j, hj⟩ := h2
            exact ⟨j + 1, .step (by omega) hs hj⟩

/-! ## Adequacy -/

/-- The denotation returns `m'` exactly when the machine, run from `m`, first
goes below `d` frames at `m'`. -/
theorem den_ok_iff {d : Nat} {m m' : Machine} :
    den d m = some (.ok m') ↔ ∃ n, Reach d n m m' :=
  ⟨fun h => agrees_of_den d m _ h, fun ⟨n, h⟩ => den_of_reach n d m m' h⟩

/-- The denotation aborts with `e` exactly when the machine fails with `e`
before going below `d` frames. -/
theorem den_error_iff {d : Nat} {m : Machine} {e : String} :
    den d m = some (.error e) ↔ ∃ n, Abort d n m e :=
  ⟨fun h => agrees_of_den d m _ h, fun ⟨n, h⟩ => den_of_abort n d m e h⟩

/-- The denotation is `none` exactly when the machine runs forever at `d`
frames or more, neither returning below them nor failing. -/
theorem den_none_iff {d : Nat} {m : Machine} :
    den d m = none ↔ (∀ n m', ¬ Reach d n m m') ∧ (∀ n e, ¬ Abort d n m e) := by
  constructor
  · intro h
    refine ⟨fun n m' hr => ?_, fun n e ha => ?_⟩
    · rw [den_of_reach n d m m' hr] at h
      cases h
    · rw [den_of_abort n d m e ha] at h
      cases h
  · intro ⟨hr, ha⟩
    cases hd : den d m with
    | none => rfl
    | some r =>
      cases r with
      | ok m' => obtain ⟨n, h⟩ := den_ok_iff.mp hd; exact absurd h (hr n m')
      | error e => obtain ⟨n, h⟩ := den_error_iff.mp hd; exact absurd h (ha n e)

/-- A run returns to one machine, in one number of steps, whichever way it
is taken: the denotation is a function. -/
theorem reach_unique {d n k : Nat} {m a b : Machine} (ha : Reach d n m a) (hb : Reach d k m b) :
    a = b := by
  have h1 := den_of_reach n d m a ha
  rw [den_of_reach k d m b hb] at h1
  cases h1
  rfl

/-- A program, a machine running its entry point alone, halts at `m'`
exactly when its denotation at depth 1 says so. -/
theorem den_halts {m m' : Machine} :
    den 1 m = some (.ok m') ↔ ∃ n, Reach 1 n m m' := den_ok_iff

end T1k.Semantics
