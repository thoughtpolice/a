-- SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
-- SPDX-License-Identifier: Apache-2.0

module

public import Tuna.Proofs.FlattenCycle

/-!
# Flattening preserves the kernel semantics

The kernel's version of `Tuna.Proofs.FlattenCycle`: `Body.eval` one
constructor at a time, α only filling empty slots (`Body.Grows`),
`Action.weakenTail` and `Action.readOnly`; one call of a leaf and of a
token; the simulation of a node's code (`knodeSim`), kept by `KStep`,
which relates the states the node and the flat module would commit; the
rules of a subtree (`krulesSim`); and the flattening's methods, rules,
initial state and resets (`Module.flatten_denot_value`,
`Module.flatten_denot_action`, `Module.flatten_denot_rules`,
`Module.flatten_denot_init`, `Module.flatten_reset`).
-/

@[expose] public section

namespace Tuna

theorem Agree.mapError_left {ε A B : Type} {r : A → B → Prop} {x : Except ε A} {y : Except ε B}
    (f : ε → ε) : Agree r (x.mapError f) y ↔ Agree r x y := by
  cases x <;> cases y <;> exact Iff.rfl

theorem Agree.mapError_right {ε A B : Type} {r : A → B → Prop} {x : Except ε A} {y : Except ε B}
    (f : ε → ε) : Agree r x (y.mapError f) ↔ Agree r x y := by
  cases x <;> cases y <;> exact Iff.rfl

theorem Except.mapError_eq_ok {ε A : Type} {x : Except ε A} {f : ε → ε} {a : A} :
    x.mapError f = .ok a ↔ x = .ok a := by
  cases x <;> simp [Except.mapError]

/-! ## The kernel, one constructor at a time -/

namespace Body

theorem eval_let {S : Scope} (mode : Mode) (subs : (j : Fin S.length) → Denot S[j].2)
    (s : State subs) {Γ : Ctx} {σ τ : Ty} (x : String) (e : Action S Γ σ)
    (body : Action S ((x, σ) :: Γ) τ) (ρ : Env Γ) (α : Written subs) (β : Called S) :
    eval mode subs s (.let_ x e body) ρ α β =
      (eval mode subs s e ρ α β).bind fun r => eval mode subs s body (.cons r.1 ρ) r.2.1 r.2.2 := by
  simp only [eval]
  generalize eval mode subs s e ρ α β = x
  rcases x with f | ⟨v, α', β'⟩ <;> rfl

theorem eval_seq {S : Scope} (mode : Mode) (subs : (j : Fin S.length) → Denot S[j].2)
    (s : State subs) {Γ : Ctx} {τ : Ty} (a : Action S Γ .unit) (b : Action S Γ τ) (ρ : Env Γ)
    (α : Written subs) (β : Called S) :
    eval mode subs s (.seq a b) ρ α β =
      (eval mode subs s a ρ α β).bind fun r => eval mode subs s b ρ r.2.1 r.2.2 := by
  simp only [eval]
  generalize eval mode subs s a ρ α β = x
  rcases x with f | ⟨v, α', β'⟩ <;> rfl

theorem eval_ite {S : Scope} (mode : Mode) (subs : (j : Fin S.length) → Denot S[j].2)
    (s : State subs) {Γ : Ctx} {τ : Ty} (c : Action S Γ .bool) (t e : Action S Γ τ) (ρ : Env Γ)
    (α : Written subs) (β : Called S) :
    eval mode subs s (.ite c t e) ρ α β =
      (eval mode subs s c ρ α β).bind fun r =>
        if r.1 = 1#1 then eval mode subs s t ρ r.2.1 r.2.2
        else eval mode subs s e ρ r.2.1 r.2.2 := by
  simp only [eval]
  generalize eval mode subs s c ρ α β = x
  rcases x with f | ⟨v, α', β'⟩ <;> rfl

theorem eval_unop {S : Scope} (mode : Mode) (subs : (j : Fin S.length) → Denot S[j].2)
    (s : State subs) {Γ : Ctx} {σ τ : Ty} (op : Unop σ τ) (a : Action S Γ σ) (ρ : Env Γ)
    (α : Written subs) (β : Called S) :
    eval mode subs s (.unop op a) ρ α β =
      (eval mode subs s a ρ α β).map fun r => (op.eval r.1, r.2) := by
  simp only [eval]
  generalize eval mode subs s a ρ α β = x
  rcases x with f | ⟨v, α', β'⟩ <;> rfl

theorem eval_binop {S : Scope} (mode : Mode) (subs : (j : Fin S.length) → Denot S[j].2)
    (s : State subs) {Γ : Ctx} {σ₁ σ₂ τ : Ty} (op : Binop σ₁ σ₂ τ) (a : Action S Γ σ₁)
    (b : Action S Γ σ₂) (ρ : Env Γ) (α : Written subs) (β : Called S) :
    eval mode subs s (.binop op a b) ρ α β =
      (eval mode subs s a ρ α β).bind fun r =>
        (eval mode subs s b ρ r.2.1 r.2.2).map fun r' => (op.eval r.1 r'.1, r'.2) := by
  simp only [eval]
  generalize eval mode subs s a ρ α β = x
  rcases x with f | ⟨v, α', β'⟩
  · rfl
  · simp only [Except.bind]
    generalize eval mode subs s b ρ α' β' = y
    rcases y with f | ⟨v', α'', β''⟩ <;> rfl

theorem eval_callValue {S : Scope} (subs : (j : Fin S.length) → Denot S[j].2)
    (s : State subs) {Γ : Ctx} (j : Fin S.length) (m : Fin S[j].2.values.length)
    (arg : Action S Γ S[j].2.values[m].arg) (ρ : Env Γ) (α : Written subs) (β : Called S) :
    eval .fjfj subs s (.callValue j m arg) ρ α β =
      (eval .fjfj subs s arg ρ α β).bind fun r =>
        (((subs j).value m (s j) r.1).mapError (.inMethod S[j].1 S[j].2.values[m].name)).map
          fun x => (x, r.2.1, (j, m.val) :: r.2.2) := by
  simp only [eval]
  generalize eval .fjfj subs s arg ρ α β = x
  rcases x with f | ⟨v, α', β'⟩
  · rfl
  · simp only [Except.bind]
    rw [ite_eq_right (by simp)]
    generalize (subs j).value m (s j) v = y
    rcases y with f | r <;> rfl

theorem eval_callAction {S : Scope} (mode : Mode) (subs : (j : Fin S.length) → Denot S[j].2)
    (s : State subs) {Γ : Ctx} (j : Fin S.length) (m : Fin S[j].2.actions.length)
    (arg : Action S Γ S[j].2.actions[m].arg) (ρ : Env Γ) (α : Written subs) (β : Called S) :
    eval mode subs s (.callAction j m arg) ρ α β =
      (eval mode subs s arg ρ α β).bind fun r =>
        if (r.2.1 j).isSome then .error (.repeatedActionCall S[j].1)
        else (((subs j).action m (s j) r.1).mapError (.inMethod S[j].1 S[j].2.actions[m].name)).map
          fun sj => (0#0, updateAt r.2.1 j (some sj), r.2.2) := by
  simp only [eval]
  generalize eval mode subs s arg ρ α β = x
  rcases x with f | ⟨v, α', β'⟩
  · rfl
  · simp only [Except.bind]
    cases α' j with
    | some _ => rfl
    | none =>
      show _ = Except.map _ (Except.mapError _ _)
      generalize (subs j).action m (s j) v = y
      rcases y with f | sj <;> rfl

/-- Only empty entries of α are written. -/
def Grows {n : Nat} {β : Fin n → Type} (α α' : (j : Fin n) → Option (β j)) : Prop :=
  ∀ j, α j ≠ none → α' j = α j

theorem Grows.refl {n : Nat} {β : Fin n → Type} (α : (j : Fin n) → Option (β j)) : Grows α α :=
  fun _ _ => rfl

theorem Grows.trans {n : Nat} {β : Fin n → Type} {α₀ α₁ α₂ : (j : Fin n) → Option (β j)}
    (h₁ : Grows α₀ α₁) (h₂ : Grows α₁ α₂) : Grows α₀ α₂ := fun j hj =>
  (h₂ j (by rw [h₁ j hj]; exact hj)).trans (h₁ j hj)

theorem Grows.eq_iff {n : Nat} {β : Fin n → Type} {α₀ α₁ α₂ : (j : Fin n) → Option (β j)}
    (h₁ : Grows α₀ α₁) (h₂ : Grows α₁ α₂) : α₂ = α₀ ↔ α₁ = α₀ ∧ α₂ = α₁ := by
  constructor
  · intro h
    have h10 : α₁ = α₀ := by
      funext j
      by_cases hj : α₀ j = none
      · cases h1j : α₁ j with
        | none => exact hj.symm
        | some x =>
          have := h₂ j (by rw [h1j]; simp)
          rw [h, h1j, hj] at this; cases this
      · exact h₁ j hj
    exact ⟨h10, h.trans h10.symm⟩
  · rintro ⟨h1, h2⟩; exact h2.trans h1

theorem Grows.ne {n : Nat} {β : Fin n → Type} {α₀ α₁ α₂ : (j : Fin n) → Option (β j)}
    (h₁ : Grows α₀ α₁) (h₂ : Grows α₁ α₂) (hne : α₁ ≠ α₀) : α₂ ≠ α₀ :=
  fun h => hne ((h₁.eq_iff h₂).mp h).1

theorem eval_grows {S : Scope} (mode : Mode) (subs : (j : Fin S.length) → Denot S[j].2)
    (s : State subs) {Γ : Ctx} {τ : Ty} (a : Action S Γ τ) :
    ∀ (ρ : Env Γ) (α : Written subs) (β : Called S) r, eval mode subs s a ρ α β = .ok r →
      Grows α r.2.1 := by
  induction a with
  | const v => intro ρ α β r h; cases h; exact Grows.refl _
  | var x => intro ρ α β r h; cases h; exact Grows.refl _
  | abort => intro ρ α β r h; cases h
  | let_ x e body ihe ihb =>
    intro ρ α β r h
    rw [eval_let, Except.bind_eq_ok] at h
    obtain ⟨r₁, h₁, h₂⟩ := h
    exact (ihe _ _ _ _ h₁).trans (ihb _ _ _ _ h₂)
  | seq a b iha ihb =>
    intro ρ α β r h
    rw [eval_seq, Except.bind_eq_ok] at h
    obtain ⟨r₁, h₁, h₂⟩ := h
    exact (iha _ _ _ _ h₁).trans (ihb _ _ _ _ h₂)
  | ite c t e ihc iht ihe =>
    intro ρ α β r h
    rw [eval_ite, Except.bind_eq_ok] at h
    obtain ⟨r₁, h₁, h₂⟩ := h
    split at h₂
    · exact (ihc _ _ _ _ h₁).trans (iht _ _ _ _ h₂)
    · exact (ihc _ _ _ _ h₁).trans (ihe _ _ _ _ h₂)
  | unop op a ih =>
    intro ρ α β r h
    rw [eval_unop, Except.map_eq_ok] at h
    obtain ⟨r₁, h₁, rfl⟩ := h
    exact ih _ _ _ _ h₁
  | binop op a b iha ihb =>
    intro ρ α β r h
    rw [eval_binop, Except.bind_eq_ok] at h
    obtain ⟨r₁, h₁, h₂⟩ := h
    rw [Except.map_eq_ok] at h₂
    obtain ⟨r₂, h₂, rfl⟩ := h₂
    exact (iha _ _ _ _ h₁).trans (ihb _ _ _ _ h₂)
  | callValue j m arg ih =>
    intro ρ α β r h
    simp only [eval] at h
    split at h
    · cases h
    · rename_i r₁ h₁
      have g := ih _ _ _ _ h₁
      split at h
      · cases h
      · split at h
        · cases h
        · cases h; exact g
  | callAction j m arg ih =>
    intro ρ α β r h
    rw [eval_callAction, Except.bind_eq_ok] at h
    obtain ⟨r₁, h₁, h₂⟩ := h
    have g := ih _ _ _ _ h₁
    split at h₂
    · cases h₂
    · rename_i hj
      rw [Except.map_eq_ok] at h₂
      obtain ⟨_, _, rfl⟩ := h₂
      refine g.trans fun k hk => ?_
      by_cases hkj : k = j
      · subst hkj; simp at hj; exact absurd hj hk
      · exact updateAt_ne _ _ hkj

/-- A method body under the caller's variables means what it means alone. -/
theorem eval_weakenTail {S : Scope} (mode : Mode) (subs : (j : Fin S.length) → Denot S[j].2)
    (s : State subs) {Γ Δ : Ctx} {τ : Ty} (a : Action S Δ τ) :
    ∀ (ρ₁ : Env Δ) (ρ₂ : Env Γ) (α : Written subs) (β : Called S),
      eval mode subs s (a.weakenTail (Γ := Γ)) (ρ₁.append ρ₂) α β = eval mode subs s a ρ₁ α β := by
  induction a with
  | const v => intros; rfl
  | var x => intro ρ₁ ρ₂ α β; simp only [Action.weakenTail, eval, Env.lookup_weakenTail]
  | abort => intros; rfl
  | let_ x e body ihe ihb =>
    intro ρ₁ ρ₂ α β
    simp only [Action.weakenTail]
    rw [eval_let, eval_let, ihe]
    congr 1; funext r
    exact ihb (.cons r.1 ρ₁) ρ₂ _ _
  | seq a b iha ihb =>
    intro ρ₁ ρ₂ α β
    simp only [Action.weakenTail]
    rw [eval_seq, eval_seq, iha]
    congr 1; funext r
    exact ihb ρ₁ ρ₂ _ _
  | ite c t e ihc iht ihe =>
    intro ρ₁ ρ₂ α β
    simp only [Action.weakenTail]
    rw [eval_ite, eval_ite, ihc]
    congr 1; funext r
    rw [iht, ihe]
  | unop op a ih =>
    intro ρ₁ ρ₂ α β
    simp only [Action.weakenTail]
    rw [eval_unop, eval_unop, ih]
  | binop op a b iha ihb =>
    intro ρ₁ ρ₂ α β
    simp only [Action.weakenTail]
    rw [eval_binop, eval_binop, iha]
    congr 1; funext r
    rw [ihb]
  | callValue j m arg ih =>
    intro ρ₁ ρ₂ α β
    simp only [Action.weakenTail, eval, ih]
  | callAction j m arg ih =>
    intro ρ₁ ρ₂ α β
    simp only [Action.weakenTail]
    rw [eval_callAction, eval_callAction, ih]

/-- How a run of `readOnly a` relates to one of `a` from α, in the kernel. -/
def KROrel {ε X : Type} {n : Nat} {β : Fin n → Type} (α : (j : Fin n) → Option (β j))
    (get : X → (j : Fin n) → Option (β j)) : Except ε X → Except ε X → Prop
  | .ok r, .ok r' => r = r' ∧ get r = α
  | .error _, .ok r' => get r' ≠ α
  | .error _, .error _ => True
  | .ok _, .error _ => False

theorem KROrel.bind {ε X Y : Type} {n : Nat} {β : Fin n → Type} {α : (j : Fin n) → Option (β j)}
    {get : X → (j : Fin n) → Option (β j)} {get' : Y → (j : Fin n) → Option (β j)}
    {x y : Except ε X} (h : KROrel α get x y) (hy : ∀ r, y = .ok r → Grows α (get r))
    {f g : X → Except ε Y} (hfg : ∀ r, get r = α → KROrel α get' (f r) (g r))
    (hg : ∀ r r', g r = .ok r' → Grows (get r) (get' r')) :
    KROrel α get' (x.bind f) (y.bind g) := by
  cases x with
  | error f₁ =>
    cases y with
    | error f₂ => trivial
    | ok r' =>
      simp only [KROrel] at h
      show KROrel α get' (.error f₁) (g r')
      cases hgr : g r' with
      | error => trivial
      | ok r'' => exact Grows.ne (hy r' rfl) (hg r' r'' hgr) h
  | ok r =>
    cases y with
    | error => cases h
    | ok r' =>
      obtain ⟨rfl, h⟩ := h
      exact hfg _ h

theorem KROrel.map {ε X Y : Type} {n : Nat} {β : Fin n → Type} {α : (j : Fin n) → Option (β j)}
    {get : X → (j : Fin n) → Option (β j)} {get' : Y → (j : Fin n) → Option (β j)}
    {x y : Except ε X} (h : KROrel α get x y) {f : X → Y} (hf : ∀ r, get' (f r) = get r) :
    KROrel α get' (x.map f) (y.map f) := by
  cases x with
  | error f₁ =>
    cases y with
    | error f₂ => trivial
    | ok r' => show get' (f r') ≠ α; rw [hf]; exact h
  | ok r =>
    cases y with
    | error => cases h
    | ok r' =>
      obtain ⟨rfl, h⟩ := h
      show f r = f r ∧ get' (f r) = α
      rw [hf]; exact ⟨rfl, h⟩

theorem KROrel.error_left {ε X : Type} {n : Nat} {β : Fin n → Type} {α : (j : Fin n) → Option (β j)}
    {get : X → (j : Fin n) → Option (β j)} {f : ε} {y : Except ε X}
    (h : ∀ r, y = .ok r → get r ≠ α) :
    KROrel α get (.error f) y := by
  cases y with
  | error => trivial
  | ok r => exact h r rfl

theorem KROrel.refl {ε X : Type} {n : Nat} {β : Fin n → Type} {α : (j : Fin n) → Option (β j)}
    {get : X → (j : Fin n) → Option (β j)} (x : Except ε X) (h : ∀ r, x = .ok r → get r = α) :
    KROrel α get x x := by
  cases x
  · trivial
  · exact ⟨rfl, h _ rfl⟩

/-- `readOnly a` does what `a` does if `a` makes no action call, and fails
otherwise, in the kernel. -/
theorem eval_readOnly {S : Scope} (subs : (j : Fin S.length) → Denot S[j].2) (s : State subs)
    {Γ : Ctx} {τ : Ty} (a : Action S Γ τ) :
    ∀ (ρ : Env Γ) (α : Written subs) (β : Called S),
      KROrel α (·.2.1) (eval .fjfj subs s a.readOnly ρ α β) (eval .fjfj subs s a ρ α β) := by
  induction a with
  | const v => intros; exact ⟨rfl, rfl⟩
  | var x => intros; exact ⟨rfl, rfl⟩
  | abort => intros; trivial
  | let_ x e body ihe ihb =>
    intro ρ α β
    simp only [Action.readOnly]
    rw [eval_let, eval_let]
    refine KROrel.bind (ihe ρ α β) (eval_grows _ _ _ _ _ _ _) (fun r hr => ?_)
      (fun r r' h => eval_grows _ _ _ _ _ _ _ _ h)
    have := ihb (.cons r.1 ρ) r.2.1 r.2.2
    rw [hr] at this ⊢
    exact this
  | seq a b iha ihb =>
    intro ρ α β
    simp only [Action.readOnly]
    rw [eval_seq, eval_seq]
    refine KROrel.bind (iha ρ α β) (eval_grows _ _ _ _ _ _ _) (fun r hr => ?_)
      (fun r r' h => eval_grows _ _ _ _ _ _ _ _ h)
    have := ihb ρ r.2.1 r.2.2
    rw [hr] at this ⊢
    exact this
  | ite c t e ihc iht ihe =>
    intro ρ α β
    simp only [Action.readOnly]
    rw [eval_ite, eval_ite]
    refine KROrel.bind (ihc ρ α β) (eval_grows _ _ _ _ _ _ _) (fun r hr => ?_) (fun r r' h => ?_)
    · split
      · have := iht ρ r.2.1 r.2.2; rw [hr] at this ⊢; exact this
      · have := ihe ρ r.2.1 r.2.2; rw [hr] at this ⊢; exact this
    · split at h
      · exact eval_grows _ _ _ _ _ _ _ _ h
      · exact eval_grows _ _ _ _ _ _ _ _ h
  | unop op a ih =>
    intro ρ α β
    simp only [Action.readOnly]
    rw [eval_unop, eval_unop]
    apply KROrel.map (ih ρ α β); intro; rfl
  | binop op a b iha ihb =>
    intro ρ α β
    simp only [Action.readOnly]
    rw [eval_binop, eval_binop]
    refine KROrel.bind (iha ρ α β) (eval_grows _ _ _ _ _ _ _) (fun r hr => ?_) (fun r r' h => ?_)
    · have := ihb ρ r.2.1 r.2.2
      rw [hr] at this ⊢
      apply KROrel.map this; intro; rfl
    · rw [Except.map_eq_ok] at h
      obtain ⟨r₂, h₂, rfl⟩ := h
      have := eval_grows _ _ _ _ _ _ _ _ h₂
      exact this
  | callValue j m arg ih =>
    intro ρ α β
    simp only [Action.readOnly]
    rw [eval_callValue, eval_callValue]
    refine KROrel.bind (ih ρ α β) (eval_grows _ _ _ _ _ _ _) (fun r hr => ?_) (fun r r' h => ?_)
    · exact KROrel.refl _ fun r' h => by
        rw [Except.map_eq_ok] at h; obtain ⟨_, _, rfl⟩ := h; exact hr
    · rw [Except.map_eq_ok] at h; obtain ⟨_, _, rfl⟩ := h; exact Grows.refl _
  | callAction j m arg ih =>
    intro ρ α β
    simp only [Action.readOnly]
    rw [eval_callAction]
    refine KROrel.error_left fun r hr => ?_
    rw [Except.bind_eq_ok] at hr
    obtain ⟨r₁, h₁, h₂⟩ := hr
    have g := eval_grows _ _ _ _ _ _ _ _ h₁
    split at h₂
    · cases h₂
    · rename_i hj
      rw [Except.map_eq_ok] at h₂
      obtain ⟨_, _, rfl⟩ := h₂
      intro hc
      have h1 := congrFun hc j
      simp only [updateAt_same] at h1
      have h2 : α j = none := by
        cases h : α j with
        | none => rfl
        | some x =>
          have hx : r₁.2.1 j = some x := (g j (by rw [h]; simp)).trans h
          rw [hx] at hj; simp at hj
      rw [h2] at h1; cases h1

/-- `readOnly a` does not look at α, in the kernel. -/
theorem eval_readOnly_alpha {S : Scope} (subs : (j : Fin S.length) → Denot S[j].2) (s : State subs)
    {Γ : Ctx} {τ : Ty} (a : Action S Γ τ) :
    ∀ (ρ : Env Γ) (α α' : Written subs) (β : Called S),
      Agree (fun r r' => r.1 = r'.1 ∧ r.2.1 = α ∧ r'.2.1 = α' ∧ r.2.2 = r'.2.2)
        (eval .fjfj subs s a.readOnly ρ α β) (eval .fjfj subs s a.readOnly ρ α' β) := by
  induction a with
  | const v => intros; exact ⟨rfl, rfl, rfl, rfl⟩
  | var x => intros; exact ⟨rfl, rfl, rfl, rfl⟩
  | abort => intros; trivial
  | let_ x e body ihe ihb =>
    intro ρ α α' β
    simp only [Action.readOnly]
    rw [eval_let, eval_let]
    refine Agree.bind (ihe ρ α α' β) fun r r' ⟨h1, h3, h4, h5⟩ => ?_
    have := ihb (.cons r.1 ρ) α α' r.2.2
    rw [h1, h5, h3, h4]; rw [h1, h5] at this; exact this
  | seq a b iha ihb =>
    intro ρ α α' β
    simp only [Action.readOnly]
    rw [eval_seq, eval_seq]
    refine Agree.bind (iha ρ α α' β) fun r r' ⟨h1, h3, h4, h5⟩ => ?_
    have := ihb ρ α α' r.2.2
    rw [h3, h4]; rw [h5] at this ⊢; exact this
  | ite c t e ihc iht ihe =>
    intro ρ α α' β
    simp only [Action.readOnly]
    rw [eval_ite, eval_ite]
    refine Agree.bind (ihc ρ α α' β) fun r r' ⟨h1, h3, h4, h5⟩ => ?_
    rw [h1, h3, h4, h5]
    split
    · exact iht ρ α α' _
    · exact ihe ρ α α' _
  | unop op a ih =>
    intro ρ α α' β
    simp only [Action.readOnly]
    rw [eval_unop, eval_unop]
    exact Agree.map (ih ρ α α' β) fun r r' ⟨h1, h3, h4, h5⟩ => ⟨by simp only [h1], h3, h4, h5⟩
  | binop op a b iha ihb =>
    intro ρ α α' β
    simp only [Action.readOnly]
    rw [eval_binop, eval_binop]
    refine Agree.bind (iha ρ α α' β) fun r r' ⟨h1, h3, h4, h5⟩ => ?_
    have := ihb ρ α α' r.2.2
    rw [h3, h4]; rw [h5] at this ⊢
    exact Agree.map this fun q q' ⟨g1, g3, g4, g5⟩ => ⟨by simp only [h1, g1], g3, g4, g5⟩
  | callValue j m arg ih =>
    intro ρ α α' β
    simp only [Action.readOnly]
    rw [eval_callValue, eval_callValue]
    refine Agree.bind (ih ρ α α' β) fun r r' ⟨h1, h3, h4, h5⟩ => ?_
    rw [← h1, ← h5]
    cases (subs j).value m (s j) r.1
    · trivial
    · exact ⟨rfl, h3, h4, rfl⟩
  | callAction j m arg ih => intros; trivial

theorem firstWritten_eq_none {S : Scope} {subs : (j : Fin S.length) → Denot S[j].2}
    (α : Written subs) : firstWritten α = none ↔ α = fun _ => none := by
  unfold firstWritten
  rw [List.find?_eq_none]
  constructor
  · intro h; funext j
    have := h j (List.mem_finRange j)
    cases hj : α j with
    | none => rfl
    | some x => rw [hj] at this; simp at this
  · rintro rfl; simp

end Body

/-! ## Calls of one leaf, in the kernel -/

/-- The meanings of a flat module's leaves, in `Mode.fjfj`. -/
abbrev leafDen (O : Oracle) {T : Scope} (ch : (p : Fin T.length) → Module T[p].2) :
    (p : Fin T.length) → Denot T[p].2 :=
  fun p => (ch p).denot .fjfj O

theorem Agree.refl {ε A : Type} (x : Except ε A) : Agree Eq x x := by
  cases x <;> first | trivial | exact rfl

theorem Agree.map_mapError_right {ε A B C : Type} {r : A → B → Prop} {r' : A → C → Prop}
    {x : Except ε A} {y : Except ε B} (h : Agree r x y) (f : ε → ε) {g : B → C}
    (hg : ∀ a b, r a b → r' a (g b)) : Agree r' x ((y.mapError f).map g) := by
  cases x <;> cases y <;> first | exact hg _ _ h | exact h | trivial

theorem eval_callValueAs {T : Scope} (subs : (p : Fin T.length) → Denot T[p].2)
    (RT : Body.State subs) (p : Fin T.length) {I : Interface} (h : T[p].2 = I)
    (m : Fin I.values.length) {Γ : Ctx} (arg : Action T Γ I.values[m].arg) (ρ : Env Γ)
    (αT : Body.Written subs) (βT : Body.Called T) :
    Body.eval .fjfj subs RT (Action.callValueAs p h m arg) ρ αT βT =
      (Body.eval .fjfj subs RT arg ρ αT βT).bind fun r =>
        Body.eval .fjfj subs RT (Action.callValueAs p h m (.const r.1)) ρ r.2.1 r.2.2 := by
  subst h
  simp only [Action.callValueAs]
  rw [Body.eval_callValue]
  congr 1; funext r
  rw [Body.eval_callValue]
  rfl

theorem eval_callActionAs {T : Scope} (subs : (p : Fin T.length) → Denot T[p].2)
    (RT : Body.State subs) (p : Fin T.length) {I : Interface} (h : T[p].2 = I)
    (m : Fin I.actions.length) {Γ : Ctx} (arg : Action T Γ I.actions[m].arg) (ρ : Env Γ)
    (αT : Body.Written subs) (βT : Body.Called T) :
    Body.eval .fjfj subs RT (Action.callActionAs p h m arg) ρ αT βT =
      (Body.eval .fjfj subs RT arg ρ αT βT).bind fun r =>
        Body.eval .fjfj subs RT (Action.callActionAs p h m (.const r.1)) ρ r.2.1 r.2.2 := by
  subst h
  simp only [Action.callActionAs]
  rw [Body.eval_callAction]
  congr 1; funext r
  rw [Body.eval_callAction]
  rfl

theorem kleaf_value {T : Scope} {ch : (p : Fin T.length) → Module T[p].2} {O : Oracle}
    (RT : Body.State (leafDen O ch)) (p : Fin T.length) {I : Interface} (h : T[p].2 = I)
    (M : Module I) (hM : (⟨_, ch p⟩ : SomeModule) = ⟨I, M⟩) (s : M.State O) (hs : HEq (RT p) s)
    (m : Fin I.values.length) (v : I.values[m].arg.denote) {Γ : Ctx} (ρ : Env Γ)
    (αT : Body.Written (leafDen O ch)) (βT : Body.Called T) :
    Agree (fun (r : I.values[m].ret.denote) rT => r = rT.1 ∧ rT.2.1 = αT)
      ((M.denot .fjfj O).value m s v)
      (Body.eval .fjfj (leafDen O ch) RT (Action.callValueAs p h m (.const v)) ρ αT βT) := by
  obtain ⟨h1, h2⟩ := Sigma.mk.inj hM
  subst h1
  cases h2; cases hs
  simp only [Action.callValueAs]
  rw [Body.eval_callValue]
  exact Agree.map_mapError_right (Agree.refl _) _ fun a b hab => ⟨hab, rfl⟩

theorem kleaf_action {T : Scope} {ch : (p : Fin T.length) → Module T[p].2} {O : Oracle}
    (RT : Body.State (leafDen O ch)) (p : Fin T.length) {I : Interface} (h : T[p].2 = I)
    (M : Module I) (hM : (⟨_, ch p⟩ : SomeModule) = ⟨I, M⟩) (s : M.State O) (hs : HEq (RT p) s)
    (m : Fin I.actions.length) (v : I.actions[m].arg.denote) {Γ : Ctx} (ρ : Env Γ)
    (αT : Body.Written (leafDen O ch)) (βT : Body.Called T) (hp : αT p = none) :
    Agree (fun (s' : M.State O) rT =>
        HEq ((rT.2.1 p).getD (RT p)) s' ∧ (rT.2.1 p).isSome ∧ ∀ q, q ≠ p → rT.2.1 q = αT q)
      ((M.denot .fjfj O).action m s v)
      (Body.eval .fjfj (leafDen O ch) RT (Action.callActionAs p h m (.const v)) ρ αT βT) := by
  obtain ⟨h1, h2⟩ := Sigma.mk.inj hM
  subst h1
  cases h2; cases hs
  simp only [Action.callActionAs]
  rw [Body.eval_callAction]
  show Agree _ _ (if (αT p).isSome then _ else _)
  rw [ite_eq_right (by simp [hp])]
  refine Agree.map_mapError_right (Agree.refl _) _ fun a b hab => ?_
  subst hab
  refine ⟨?_, ?_, fun q hq => updateAt_ne _ _ hq⟩
  · show HEq ((updateAt αT p (some _) p).getD (RT p)) _
    rw [updateAt_same]; exact HEq.rfl
  · show (updateAt αT p (some _) p).isSome = true
    rw [updateAt_same]; rfl

theorem kleaf_action_blocked {T : Scope} (subs : (p : Fin T.length) → Denot T[p].2)
    (RT : Body.State subs) (p : Fin T.length) {I : Interface} (h : T[p].2 = I)
    (m : Fin I.actions.length) (v : I.actions[m].arg.denote) {Γ : Ctx} (ρ : Env Γ)
    (αT : Body.Written subs) (βT : Body.Called T) (hp : (αT p).isSome) :
    ∃ f, Body.eval .fjfj subs RT (Action.callActionAs p h m (.const v)) ρ αT βT = .error f := by
  subst h
  simp only [Action.callActionAs]
  rw [Body.eval_callAction]
  show ∃ f, (if (αT p).isSome then _ else _) = _
  rw [ite_eq_left hp]
  exact ⟨_, rfl⟩

/-! ## Tokens, in the kernel -/

theorem token_denot_action (O : Oracle) (I : Interface) (m : Fin (tokenIface I).actions.length)
    (v : (tokenIface I).actions[m].arg.denote) (s : (Module.token I).State O) :
    ∃ s', ((Module.token I).denot .fjfj O).action m s v = .ok s' :=
  ⟨_, rfl⟩

theorem leaf_token_denot {T : Scope} {ch : (p : Fin T.length) → Module T[p].2} {O : Oracle}
    (RT : Body.State (leafDen O ch)) (p : Fin T.length)
    {J : Interface} (M : Module J) (hM : (⟨_, ch p⟩ : SomeModule) = ⟨J, M⟩)
    (hok : ∀ m v s, ∃ s', (M.denot .fjfj O).action m s v = .ok s') :
    ∀ (m : Fin T[p].2.actions.length) v, ∃ s', (leafDen O ch p).action m (RT p) v = .ok s' := by
  obtain ⟨h1, h2⟩ := Sigma.mk.inj hM
  subst h1
  cases h2
  intro m v
  exact hok _ _ _

theorem ktokenCall_blocked {T : Scope} {ch : (p : Fin T.length) → Module T[p].2} {O : Oracle}
    (RT : Body.State (leafDen O ch)) (I : Interface) (tok : Nat)
    (htok : tok < T.length) (hM : (⟨_, ch ⟨tok, htok⟩⟩ : SomeModule) = ⟨_, Module.token I⟩)
    (m : Fin I.actions.length) {Γ : Ctx} (ρ : Env Γ) (αT : Body.Written (leafDen O ch))
    (βT : Body.Called T) (hin : (αT ⟨tok, htok⟩).isSome) :
    ∃ f, Body.eval .fjfj (leafDen O ch) RT (CallTr.tokenCall T I tok m (Γ := Γ)) ρ αT βT =
      .error f := by
  have hI : T[tok].2 = tokenIface I := congrArg Sigma.fst hM
  simp only [CallTr.tokenCall]
  rw [dite_eq_left htok, dite_eq_left hI, Body.eval_callAction]
  show ∃ f, (if (αT _).isSome then _ else _) = _
  rw [ite_eq_left hin]
  exact ⟨_, rfl⟩

theorem ktokenCall_ok {T : Scope} {ch : (p : Fin T.length) → Module T[p].2} {O : Oracle}
    (RT : Body.State (leafDen O ch)) (I : Interface) (tok : Nat)
    (htok : tok < T.length) (hM : (⟨_, ch ⟨tok, htok⟩⟩ : SomeModule) = ⟨_, Module.token I⟩)
    (m : Fin I.actions.length) {Γ : Ctx} (ρ : Env Γ) (αT : Body.Written (leafDen O ch))
    (βT : Body.Called T) (hin : αT ⟨tok, htok⟩ = none) :
    ∃ s', Body.eval .fjfj (leafDen O ch) RT (CallTr.tokenCall T I tok m (Γ := Γ)) ρ αT βT =
      .ok (0#0, updateAt αT ⟨tok, htok⟩ (some s'), βT) := by
  have hI : T[tok].2 = tokenIface I := congrArg Sigma.fst hM
  simp only [CallTr.tokenCall]
  rw [dite_eq_left htok, dite_eq_left hI, Body.eval_callAction]
  show ∃ s', (if (αT _).isSome then _ else _) = _
  rw [ite_eq_right (by simp [hin])]
  obtain ⟨s', hs'⟩ := leaf_token_denot RT ⟨tok, htok⟩ (Module.token I) hM
    (fun m v s => token_denot_action O I m v s) _ 0
  refine ⟨s', ?_⟩
  show Except.map _ (Except.mapError _ ((leafDen O ch ⟨tok, htok⟩).action _ (RT _) 0)) = _
  rw [hs']
  rfl

/-! ## How the flat evaluation follows the tree's, in the kernel -/

/-- The meanings of a node's children, in `Mode.fjfj`. -/
abbrev childDen (O : Oracle) {S : Scope} (children : (j : Fin S.length) → Module S[j].2) :
    (j : Fin S.length) → Denot S[j].2 :=
  fun j => (children j).denot .fjfj O

/-- What holds of a node's kernel evaluation and the flat module's at a
point: the state each would commit is the same at the children's places,
a child was called exactly when its carrier was, and nothing in the block
of a child not called was. -/
structure KPre {T S : Scope} {O : Oracle} (ch : (p : Fin T.length) → Module T[p].2)
    (children : (j : Fin S.length) → Module S[j].2) (o : Nat) (RT : Body.State (leafDen O ch))
    (s : Body.State (childDen O children)) (α : Body.Written (childDen O children))
    (αT : Body.Written (leafDen O ch)) : Prop where
  state : ∀ j, Module.StateAt O ch (Body.commit RT αT) (children j)
    (o + Module.childStart children j) ((α j).getD (s j))
  called : ∀ j, (α j).isSome ↔
    ∃ p : Fin T.length, p.val = o + Module.childStart children j + (children j).size - 1 ∧
      (αT p).isSome
  fresh : ∀ j, α j = none → ∀ p, InBlock (o + Module.childStart children j) (children j).size p →
    αT p = none

/-- `KPre` after evaluating from α₀ and αT₀: the flat α changed only in the
children's blocks, both only grew, and one grew exactly when the other
did. -/
structure KStep {T S : Scope} {O : Oracle} (ch : (p : Fin T.length) → Module T[p].2)
    (children : (j : Fin S.length) → Module S[j].2) (o : Nat) (RT : Body.State (leafDen O ch))
    (s : Body.State (childDen O children)) (α₀ : Body.Written (childDen O children))
    (αT₀ : Body.Written (leafDen O ch)) (α : Body.Written (childDen O children))
    (αT : Body.Written (leafDen O ch)) : Prop extends KPre ch children o RT s α αT where
  frame : ∀ p, ¬ InBlock o (Module.childTotal children) p → αT p = αT₀ p
  growT : Body.Grows αT₀ αT
  grow : Body.Grows α₀ α
  same : α = α₀ ↔ αT = αT₀

theorem KStep.refl {T S : Scope} {O : Oracle} {ch : (p : Fin T.length) → Module T[p].2}
    {children : (j : Fin S.length) → Module S[j].2} {o : Nat} {RT : Body.State (leafDen O ch)}
    {s : Body.State (childDen O children)} {α : Body.Written (childDen O children)}
    {αT : Body.Written (leafDen O ch)} (h : KPre ch children o RT s α αT) :
    KStep ch children o RT s α αT α αT :=
  { h with frame := fun _ _ => rfl, growT := Body.Grows.refl _, grow := Body.Grows.refl _,
           same := by simp }

theorem KStep.trans {T S : Scope} {O : Oracle} {ch : (p : Fin T.length) → Module T[p].2}
    {children : (j : Fin S.length) → Module S[j].2} {o : Nat} {RT : Body.State (leafDen O ch)}
    {s : Body.State (childDen O children)} {α₀ α₁ α₂ : Body.Written (childDen O children)}
    {αT₀ αT₁ αT₂ : Body.Written (leafDen O ch)}
    (h₁ : KStep ch children o RT s α₀ αT₀ α₁ αT₁) (h₂ : KStep ch children o RT s α₁ αT₁ α₂ αT₂) :
    KStep ch children o RT s α₀ αT₀ α₂ αT₂ where
  toKPre := h₂.toKPre
  frame p hp := (h₂.frame p hp).trans (h₁.frame p hp)
  growT := h₁.growT.trans h₂.growT
  grow := h₁.grow.trans h₂.grow
  same := by
    rw [h₁.grow.eq_iff h₂.grow, h₁.growT.eq_iff h₂.growT, h₁.same, h₂.same]

/-- An action call on child `j`, not called before. -/
theorem KStep.callAction {T S : Scope} {O : Oracle} {ch : (p : Fin T.length) → Module T[p].2}
    {children : (j : Fin S.length) → Module S[j].2} {o : Nat} {RT : Body.State (leafDen O ch)}
    {s : Body.State (childDen O children)} {α₀ α : Body.Written (childDen O children)}
    {αT₀ αT : Body.Written (leafDen O ch)} (hs : KStep ch children o RT s α₀ αT₀ α αT)
    (j : Fin S.length) (hj : α j = none) (s' : (children j).State O)
    (αT' : Body.Written (leafDen O ch))
    (hstate : Module.StateAt O ch (Body.commit RT αT') (children j)
      (o + Module.childStart children j) s')
    (hframe : ∀ p, ¬ InBlock (o + Module.childStart children j) (children j).size p → αT' p = αT p)
    (hgrow : Body.Grows αT αT')
    (hcar : ∃ p : Fin T.length,
      p.val = o + Module.childStart children j + (children j).size - 1 ∧ (αT' p).isSome) :
    KStep ch children o RT s α₀ αT₀ (updateAt α j (some s')) αT' where
  state j' := by
    by_cases hj' : j' = j
    · subst hj'; rw [updateAt_same]; exact hstate
    · rw [updateAt_ne _ _ hj']
      refine ValAt.frame (hs.state j') fun q h1 h2 => ?_
      show (αT' q).getD (RT q) = (αT q).getD (RT q)
      rw [hframe q (inBlock_disjoint children o hj' q ⟨h1, h2⟩)]
  called j' := by
    by_cases hj' : j' = j
    · subst hj'; rw [updateAt_same]; exact ⟨fun _ => hcar, fun _ => rfl⟩
    · rw [updateAt_ne _ _ hj', hs.called j']
      constructor
      · rintro ⟨p, hp, hps⟩
        exact ⟨p, hp, by rw [hframe p fun h => inBlock_disjoint children o hj' p
          (inBlock_carrier children o j' p hp) h]; exact hps⟩
      · rintro ⟨p, hp, hps⟩
        exact ⟨p, hp, by rw [← hframe p fun h => inBlock_disjoint children o hj' p
          (inBlock_carrier children o j' p hp) h]; exact hps⟩
  fresh j' hj' p hp := by
    have hne : j' ≠ j := by
      rintro rfl; rw [updateAt_same] at hj'; cases hj'
    rw [updateAt_ne _ _ hne] at hj'
    rw [hframe p fun h => inBlock_disjoint children o hne p hp h]
    exact hs.fresh j' hj' p hp
  frame p hp := by
    rw [hframe p fun h => hp (inBlock_child children o j p h)]
    exact hs.frame p hp
  growT := hs.growT.trans hgrow
  grow j' hj' := by
    have h1 := hs.grow j' hj'
    have hne : j' ≠ j := by
      rintro rfl; rw [hj] at h1; exact hj' h1.symm
    rw [updateAt_ne _ _ hne]; exact h1
  same := by
    have hα₀ : α₀ j = none := by
      cases h : α₀ j with
      | none => rfl
      | some x => have := hs.grow j (by rw [h]; simp); rw [hj, h] at this; cases this
    obtain ⟨p, hp, hps⟩ := hcar
    have hpT : αT p = none := hs.fresh j hj p (inBlock_carrier children o j p hp)
    have hpT₀ : αT₀ p = none := by
      cases h : αT₀ p with
      | none => rfl
      | some x => have := hs.growT p (by rw [h]; simp); rw [hpT, h] at this; cases this
    constructor
    · intro h; have := congrFun h j; rw [updateAt_same, hα₀] at this; cases this
    · intro h; rw [h, hpT₀] at hps; simp at hps

/-- The kernel simulation for a node's code. -/
def KNodeSim {T : Scope} {ch : (p : Fin T.length) → Module T[p].2} {O : Oracle}
    (RT : Body.State (leafDen O ch)) : {I : Interface} → Module I → Prop
  | _, .reg _ => True
  | _, .mem _ => True
  | _, .extern _ _ => True
  | _, @Module.node S body children =>
    ∀ (o : Nat), (∀ j, Placed ch (children j) (o + Module.childStart children j)) →
      ∀ (s : Body.State (childDen O children)),
      (∀ j, Module.StateAt O ch RT (children j) (o + Module.childStart children j) (s j)) →
      ∀ {Γ : Ctx} {τ : Ty} (a : Action S Γ τ) (ρ : Env Γ) (α : Body.Written (childDen O children))
        (β : Body.Called S) (αT : Body.Written (leafDen O ch)) (βT : Body.Called T),
      KPre ch children o RT s α αT →
      Agree (fun r rT => r.1 = rT.1 ∧ KStep ch children o RT s α αT r.2.1 rT.2.1)
        (Body.eval .fjfj (childDen O children) s a ρ α β)
        (Body.eval .fjfj (leafDen O ch) RT (a.inline (Module.childTr T children o)) ρ αT βT)

theorem keval_callTr_value {T : Scope} {ch : (p : Fin T.length) → Module T[p].2}
    (subs : (p : Fin T.length) → Denot T[p].2) (RT : Body.State subs)
    {I : Interface} (M : Module I) (o : Nat) (hpl : Placed ch M o) (m : Fin I.values.length)
    {Γ : Ctx} (arg : Action T Γ I.values[m].arg) (ρ : Env Γ) (αT : Body.Written subs)
    (βT : Body.Called T) :
    Body.eval .fjfj subs RT ((M.callTr T o).value m arg) ρ αT βT =
      (Body.eval .fjfj subs RT arg ρ αT βT).bind fun r =>
        Body.eval .fjfj subs RT ((M.callTr T o).value m (.const r.1)) ρ r.2.1 r.2.2 := by
  cases hM : M.isLeaf
  · cases M with
    | node body children =>
      show Body.eval _ _ _ (.let_ _ _ _) _ _ _ = (Body.eval _ _ _ _ _ _ _).bind
        fun r => Body.eval _ _ _ (.let_ _ _ _) _ _ _
      rw [Body.eval_let]
      rfl
    | _ => cases hM
  · obtain ⟨hp, hMe⟩ := placed_leaf M hM o hpl
    have hI := congrArg Sigma.fst (hMe hp)
    simp only [callTr_leaf M hM, leafAt_value I o hp hI]
    exact eval_callValueAs subs RT ⟨o, hp⟩ hI m arg ρ αT βT

theorem keval_callTr_action {T : Scope} {ch : (p : Fin T.length) → Module T[p].2}
    (subs : (p : Fin T.length) → Denot T[p].2) (RT : Body.State subs)
    {I : Interface} (M : Module I) (o : Nat) (hpl : Placed ch M o) (m : Fin I.actions.length)
    {Γ : Ctx} (arg : Action T Γ I.actions[m].arg) (ρ : Env Γ) (αT : Body.Written subs)
    (βT : Body.Called T) :
    Body.eval .fjfj subs RT ((M.callTr T o).action m arg) ρ αT βT =
      (Body.eval .fjfj subs RT arg ρ αT βT).bind fun r =>
        Body.eval .fjfj subs RT ((M.callTr T o).action m (.const r.1)) ρ r.2.1 r.2.2 := by
  cases hM : M.isLeaf
  · cases M with
    | node body children =>
      show Body.eval _ _ _ (.let_ _ _ _) _ _ _ = (Body.eval _ _ _ _ _ _ _).bind
        fun r => Body.eval _ _ _ (.let_ _ _ _) _ _ _
      rw [Body.eval_let]
      rfl
    | _ => cases hM
  · obtain ⟨hp, hMe⟩ := placed_leaf M hM o hpl
    have hI := congrArg Sigma.fst (hMe hp)
    simp only [callTr_leaf M hM, leafAt_action I o hp hI]
    exact eval_callActionAs subs RT ⟨o, hp⟩ hI m arg ρ αT βT

theorem kstep_value {T : Scope} {ch : (p : Fin T.length) → Module T[p].2} {O : Oracle}
    (RT : Body.State (leafDen O ch)) {I : Interface} (M : Module I) (ihM : KNodeSim RT M)
    (o : Nat) (hpl : Placed ch M o) (s : M.State O) (hs : Module.StateAt O ch RT M o s)
    (m : Fin I.values.length) (v : I.values[m].arg.denote) {Γ : Ctx} (ρ : Env Γ)
    (αT : Body.Written (leafDen O ch)) (βT : Body.Called T) :
    Agree (fun (r : I.values[m].ret.denote) rT => r = rT.1 ∧ rT.2.1 = αT)
      ((M.denot .fjfj O).value m s v)
      (Body.eval .fjfj (leafDen O ch) RT ((M.callTr T o).value m (.const v)) ρ αT βT) := by
  cases hM : M.isLeaf
  · cases M with
    | @node S body children =>
      have hsim := ihM o hpl.1 s hs (body.values m) (.cons v .nil) (fun _ => none) []
        (fun _ => none) βT ⟨fun j => hs j, fun j => by simp, fun _ _ _ _ => rfl⟩
      have hro := Body.eval_readOnly (leafDen O ch) RT
        ((body.values m).inline (Module.childTr T children o)) (.cons v .nil) (fun _ => none) βT
      have hind := Body.eval_readOnly_alpha (leafDen O ch) RT
        ((body.values m).inline (Module.childTr T children o)) (.cons v .nil) αT (fun _ => none) βT
      show Agree _ _ (Body.eval _ _ _ (.let_ "arg" (.const v)
        (((body.values m).inline (Module.childTr T children o)).readOnly.weakenTail)) ρ αT βT)
      rw [Body.eval_let]
      show Agree _ _ (Body.eval _ _ _
        (((body.values m).inline (Module.childTr T children o)).readOnly.weakenTail)
        ((Env.cons v .nil).append ρ) αT βT)
      rw [Body.eval_weakenTail]
      show Agree _ (body.runValue .fjfj (childDen O children) m s v) _
      simp only [Body.runValue]
      revert hsim hro hind
      generalize Body.eval .fjfj (childDen O children) s (body.values m) (.cons v .nil)
        (fun _ => none) [] = X
      generalize Body.eval .fjfj (leafDen O ch) RT
        ((body.values m).inline (Module.childTr T children o)) (.cons v .nil) (fun _ => none) βT = Y
      generalize Body.eval .fjfj (leafDen O ch) RT
        ((body.values m).inline (Module.childTr T children o)).readOnly (.cons v .nil)
        (fun _ => none) βT = Z
      generalize Body.eval .fjfj (leafDen O ch) RT
        ((body.values m).inline (Module.childTr T children o)).readOnly (.cons v .nil) αT βT = W
      intro hsim hro hind
      rcases X with f | ⟨v', α', β'⟩ <;> rcases Y with g | ⟨vT, αT', βT'⟩ <;>
        simp only [Agree] at hsim
      · rcases Z with _ | z <;> simp only [Body.KROrel] at hro
        rcases W with _ | w <;> simp only [Agree] at hind
        trivial
      · obtain ⟨hv, hstep⟩ := hsim
        by_cases hα : α' = fun _ => none
        · have hαT : αT' = fun _ => none := hstep.same.mp hα
          subst hα
          rcases Z with _ | z <;> simp only [Body.KROrel] at hro
          · exact absurd hαT hro
          · obtain ⟨rfl, -⟩ := hro
            rcases W with _ | w <;> simp only [Agree] at hind
            obtain ⟨h1, h2, -, -⟩ := hind
            dsimp only
            rw [(Body.firstWritten_eq_none (subs := childDen O children) _).mpr rfl]
            exact ⟨hv.trans h1.symm, h2⟩
        · have hαT : αT' ≠ fun _ => none := fun h => hα (hstep.same.mpr h)
          obtain ⟨j, hj⟩ : ∃ j, Body.firstWritten α' = some j := by
            cases h : Body.firstWritten α' with
            | none => exact absurd ((Body.firstWritten_eq_none _).mp h) hα
            | some j => exact ⟨j, rfl⟩
          dsimp only
          rw [hj]
          rcases Z with _ | z <;> simp only [Body.KROrel] at hro
          · rcases W with _ | w <;> simp only [Agree] at hind; trivial
          · obtain ⟨rfl, h⟩ := hro; exact absurd h hαT
    | _ => cases hM
  · obtain ⟨hp, hMe⟩ := placed_leaf M hM o hpl
    have hI := congrArg Sigma.fst (hMe hp)
    rw [callTr_leaf M hM, leafAt_value I o hp hI]
    have hs' := (valAt_leaf M hM o s).mp hs
    exact kleaf_value RT ⟨o, hp⟩ hI M (hMe hp) s (hs' _ rfl) m v ρ αT βT

theorem kstep_action {T : Scope} {ch : (p : Fin T.length) → Module T[p].2} {O : Oracle}
    (RT : Body.State (leafDen O ch)) {I : Interface} (M : Module I) (ihM : KNodeSim RT M)
    (o : Nat) (hpl : Placed ch M o) (s : M.State O) (hs : Module.StateAt O ch RT M o s)
    (m : Fin I.actions.length) (v : I.actions[m].arg.denote) {Γ : Ctx} (ρ : Env Γ)
    (αT : Body.Written (leafDen O ch)) (βT : Body.Called T)
    (hfresh : ∀ p, InBlock o M.size p → αT p = none) :
    Agree (fun (s' : M.State O) rT =>
        Module.StateAt O ch (Body.commit RT rT.2.1) M o s' ∧
          (∀ p, ¬ InBlock o M.size p → rT.2.1 p = αT p) ∧ Body.Grows αT rT.2.1 ∧
          ∃ p : Fin T.length, p.val = o + M.size - 1 ∧ (rT.2.1 p).isSome)
      ((M.denot .fjfj O).action m s v)
      (Body.eval .fjfj (leafDen O ch) RT ((M.callTr T o).action m (.const v)) ρ αT βT) := by
  cases hM : M.isLeaf
  · cases M with
    | @node S body children =>
      have hsize := Module.size_node body children
      obtain ⟨htok, htokM⟩ := hpl.2
      let tok : Fin T.length := ⟨o + Module.childTotal children, htok⟩
      have htokin : InBlock o (Module.node body children).size tok := by
        unfold InBlock; simp only [tok]; omega
      have hnone : αT tok = none := hfresh tok htokin
      show Agree _ _ (Body.eval _ _ _ (.let_ "arg" (.const v)
        (.seq (CallTr.tokenCall T body.iface (o + Module.childTotal children) m)
          ((body.actions m).inline (Module.childTr T children o)).weakenTail)) ρ αT βT)
      rw [Body.eval_let]
      show Agree _ _ (Body.eval _ _ _ (.seq (CallTr.tokenCall T body.iface
          (o + Module.childTotal children) m)
          ((body.actions m).inline (Module.childTr T children o)).weakenTail)
          (Env.cons (b := ("arg", body.iface.actions[m].arg)) v ρ) αT βT)
      rw [Body.eval_seq]
      obtain ⟨st, hst⟩ := ktokenCall_ok RT body.iface (o + Module.childTotal children) htok
        (htokM htok) m (Env.cons (b := ("arg", body.iface.actions[m].arg)) v ρ) αT βT hnone
      rw [hst]
      show Agree _ _ (Body.eval _ _ _
        ((body.actions m).inline (Module.childTr T children o)).weakenTail
        ((Env.cons v .nil).append ρ) (updateAt αT tok (some st)) βT)
      rw [Body.eval_weakenTail]
      have hne : ∀ k (q : Fin T.length),
          InBlock (o + Module.childStart children k) (children k).size q → q ≠ tok := by
        intro k q hq he
        have hb := Module.childStart_add_le children k
        subst he; unfold InBlock at hq; simp only [tok] at hq; omega
      have hpre : KPre ch children o RT s (fun _ => none) (updateAt αT tok (some st)) := by
        refine ⟨fun k => ?_, fun k => ?_, fun k _ q hq => ?_⟩
        · refine ValAt.frame (hs k) fun q h1 h2 => ?_
          show ((updateAt αT tok (some st)) q).getD (RT q) = RT q
          have hb := Module.childStart_add_le children k
          rw [updateAt_ne _ _ (hne k q ⟨h1, h2⟩),
            hfresh q (by unfold InBlock at *; omega)]
          rfl
        · simp only [Option.isSome_none, Bool.false_eq_true, false_iff, not_exists, not_and]
          intro q hq
          have hin := inBlock_carrier children o k q hq
          have hb := Module.childStart_add_le children k
          rw [updateAt_ne _ _ (hne k q hin), hfresh q (by unfold InBlock at *; omega)]
          simp
        · have hb := Module.childStart_add_le children k
          rw [updateAt_ne _ _ (hne k q hq)]
          exact hfresh q (by unfold InBlock at *; omega)
      have hsim := ihM o hpl.1 s hs (body.actions m) (.cons v .nil) (fun _ => none) []
        (updateAt αT tok (some st)) βT hpre
      show Agree _ (body.runAction .fjfj (childDen O children) m s v) _
      simp only [Body.runAction]
      revert hsim
      generalize Body.eval .fjfj (childDen O children) s (body.actions m) (.cons v .nil)
        (fun _ => none) [] = X
      generalize Body.eval .fjfj (leafDen O ch) RT
        ((body.actions m).inline (Module.childTr T children o)) (.cons v .nil)
        (updateAt αT tok (some st)) βT = Y
      intro hsim
      rcases X with f | ⟨v', α', β'⟩ <;> rcases Y with g | ⟨vT, αT', βT'⟩ <;>
        simp only [Agree] at hsim
      · trivial
      · obtain ⟨-, hstep⟩ := hsim
        have hgrow1 : Body.Grows αT (updateAt αT tok (some st)) := fun q hq => by
          have : q ≠ tok := fun h => hq (h ▸ hnone)
          exact updateAt_ne _ _ this
        refine ⟨hstep.state, fun q hq => ?_, hgrow1.trans hstep.growT, tok,
          by simp only [tok]; omega, ?_⟩
        · show αT' q = αT q
          rw [hstep.frame q fun h => hq (by unfold InBlock at h ⊢; omega)]
          exact updateAt_ne _ _ fun he => hq (he ▸ htokin)
        · show (αT' tok).isSome = true
          rw [hstep.frame tok fun h => by unfold InBlock at h; simp only [tok] at h; omega,
            updateAt_same]
          rfl
    | _ => cases hM
  · obtain ⟨hp, hMe⟩ := placed_leaf M hM o hpl
    have hI := congrArg Sigma.fst (hMe hp)
    have hsz := size_leaf M hM
    rw [callTr_leaf M hM, leafAt_action I o hp hI]
    have hs' := (valAt_leaf M hM o s).mp hs
    have hin : InBlock o M.size (⟨o, hp⟩ : Fin T.length) := by unfold InBlock; simp [hsz]
    have hnone := hfresh _ hin
    refine Agree.mono (kleaf_action RT ⟨o, hp⟩ hI M (hMe hp) s (hs' _ rfl) m v ρ αT βT hnone) ?_
    rintro r rT ⟨h2, h3, h4⟩
    refine ⟨(valAt_leaf M hM o r).mpr fun q hq => ?_, fun q hq => h4 q ?_, fun q hq => ?_,
      ⟨o, hp⟩, by simp [hsz], h3⟩
    · have : q = ⟨o, hp⟩ := Fin.ext hq
      subst this; exact h2
    · intro he; subst he; exact hq hin
    · exact h4 q fun he => hq (he ▸ hnone)

theorem kstep_blocked {T : Scope} {ch : (p : Fin T.length) → Module T[p].2} {O : Oracle}
    (RT : Body.State (leafDen O ch)) {I : Interface} (M : Module I) (o : Nat)
    (hpl : Placed ch M o) (m : Fin I.actions.length) (v : I.actions[m].arg.denote) {Γ : Ctx}
    (ρ : Env Γ) (αT : Body.Written (leafDen O ch)) (βT : Body.Called T)
    (hc : ∃ q : Fin T.length, q.val = o + M.size - 1 ∧ (αT q).isSome) :
    ∃ f, Body.eval .fjfj (leafDen O ch) RT ((M.callTr T o).action m (.const v)) ρ αT βT =
      .error f := by
  cases hM : M.isLeaf
  · cases M with
    | @node S body children =>
      have hsize := Module.size_node body children
      obtain ⟨htok, htokM⟩ := hpl.2
      obtain ⟨q, hqv, hq⟩ := hc
      have hqe : q = ⟨o + Module.childTotal children, htok⟩ := Fin.ext (by simp only; omega)
      subst hqe
      show ∃ f, Body.eval _ _ _ (.let_ "arg" (.const v)
        (.seq (CallTr.tokenCall T body.iface (o + Module.childTotal children) m)
          ((body.actions m).inline (Module.childTr T children o)).weakenTail)) ρ αT βT = _
      rw [Body.eval_let]
      show ∃ f, Body.eval _ _ _ (.seq (CallTr.tokenCall T body.iface
          (o + Module.childTotal children) m)
          ((body.actions m).inline (Module.childTr T children o)).weakenTail)
          (Env.cons (b := ("arg", body.iface.actions[m].arg)) v ρ) αT βT = _
      rw [Body.eval_seq]
      obtain ⟨f, hf⟩ := ktokenCall_blocked RT body.iface (o + Module.childTotal children) htok
        (htokM htok) m (Env.cons (b := ("arg", body.iface.actions[m].arg)) v ρ) αT βT hq
      rw [hf]
      exact ⟨f, rfl⟩
    | _ => cases hM
  · obtain ⟨hp, hMe⟩ := placed_leaf M hM o hpl
    have hI := congrArg Sigma.fst (hMe hp)
    have hsz := size_leaf M hM
    rw [callTr_leaf M hM, leafAt_action I o hp hI]
    obtain ⟨q, hqv, hq⟩ := hc
    have hqe : q = ⟨o, hp⟩ := Fin.ext (by rw [hsz] at hqv; simpa using hqv)
    subst hqe
    exact kleaf_action_blocked (leafDen O ch) RT _ hI m v ρ αT βT hq

/-- The kernel simulation holds for every module. -/
theorem knodeSim {T : Scope} {ch : (p : Fin T.length) → Module T[p].2} {O : Oracle}
    (RT : Body.State (leafDen O ch)) {I : Interface} (M : Module I) : KNodeSim RT M := by
  induction M with
  | reg r => trivial
  | mem m => trivial
  | extern e I => trivial
  | @node S body children ih =>
    intro o hpl s hs Γ τ a
    induction a with
    | const v => intro ρ α β αT βT hpre; exact ⟨rfl, KStep.refl hpre⟩
    | var x => intro ρ α β αT βT hpre; exact ⟨rfl, KStep.refl hpre⟩
    | abort => intros; trivial
    | let_ x e b ihe ihb =>
      intro ρ α β αT βT hpre
      simp only [Action.inline]
      rw [Body.eval_let, Body.eval_let]
      refine Agree.bind (ihe ρ α β αT βT hpre) fun r rT ⟨hv, hs₁⟩ => ?_
      rw [hv]
      exact Agree.mono (ihb (.cons rT.1 ρ) r.2.1 r.2.2 rT.2.1 rT.2.2 hs₁.toKPre)
        fun _ _ ⟨h1, h2⟩ => ⟨h1, hs₁.trans h2⟩
    | seq a b iha ihb =>
      intro ρ α β αT βT hpre
      simp only [Action.inline]
      rw [Body.eval_seq, Body.eval_seq]
      refine Agree.bind (iha ρ α β αT βT hpre) fun r rT ⟨_, hs₁⟩ => ?_
      exact Agree.mono (ihb ρ r.2.1 r.2.2 rT.2.1 rT.2.2 hs₁.toKPre)
        fun _ _ ⟨h1, h2⟩ => ⟨h1, hs₁.trans h2⟩
    | ite c t e ihc iht ihe =>
      intro ρ α β αT βT hpre
      simp only [Action.inline]
      rw [Body.eval_ite, Body.eval_ite]
      refine Agree.bind (ihc ρ α β αT βT hpre) fun r rT ⟨hv, hs₁⟩ => ?_
      rw [hv]
      by_cases hc : rT.1 = 1#1
      · rw [ite_eq_left hc, ite_eq_left hc]
        exact Agree.mono (iht ρ r.2.1 r.2.2 rT.2.1 rT.2.2 hs₁.toKPre)
          fun _ _ ⟨h1, h2⟩ => ⟨h1, hs₁.trans h2⟩
      · rw [ite_eq_right hc, ite_eq_right hc]
        exact Agree.mono (ihe ρ r.2.1 r.2.2 rT.2.1 rT.2.2 hs₁.toKPre)
          fun _ _ ⟨h1, h2⟩ => ⟨h1, hs₁.trans h2⟩
    | unop op a iha =>
      intro ρ α β αT βT hpre
      simp only [Action.inline]
      rw [Body.eval_unop, Body.eval_unop]
      exact Agree.map (iha ρ α β αT βT hpre) fun _ _ ⟨h1, h2⟩ => ⟨congrArg op.eval h1, h2⟩
    | binop op a b iha ihb =>
      intro ρ α β αT βT hpre
      simp only [Action.inline]
      rw [Body.eval_binop, Body.eval_binop]
      refine Agree.bind (iha ρ α β αT βT hpre) fun r rT ⟨hv, hs₁⟩ => ?_
      exact Agree.map (ihb ρ r.2.1 r.2.2 rT.2.1 rT.2.2 hs₁.toKPre)
        fun _ _ ⟨h1, h2⟩ => ⟨by simp only [hv, h1], hs₁.trans h2⟩
    | callValue j m arg iharg =>
      intro ρ α β αT βT hpre
      simp only [Action.inline]
      rw [Body.eval_callValue,
        keval_callTr_value (leafDen O ch) RT (children j) _ (hpl j)]
      refine Agree.bind (iharg ρ α β αT βT hpre) fun r rT ⟨hv, hs₁⟩ => ?_
      rw [hv]
      refine Agree.map_left ((Agree.mapError_left _).mpr
        (kstep_value RT (children j) (ih j) _ (hpl j) (s j) (hs j) m rT.1 ρ rT.2.1 rT.2.2)) ?_
      rintro a b ⟨h1, h2⟩
      refine ⟨h1, ?_⟩
      show KStep ch children o RT s α αT r.2.1 b.2.1
      rw [h2]; exact hs₁
    | callAction j m arg iharg =>
      intro ρ α β αT βT hpre
      simp only [Action.inline]
      rw [Body.eval_callAction,
        keval_callTr_action (leafDen O ch) RT (children j) _ (hpl j)]
      refine Agree.bind (iharg ρ α β αT βT hpre) fun r rT ⟨hv, hs₁⟩ => ?_
      rw [hv]
      by_cases hj : (r.2.1 j).isSome
      · rw [ite_eq_left hj]
        obtain ⟨f, hf⟩ := kstep_blocked RT (children j) _ (hpl j) m rT.1 ρ rT.2.1 rT.2.2
          ((hs₁.called j).mp hj)
        rw [hf]; trivial
      · rw [ite_eq_right hj]
        have hjn : r.2.1 j = none := by simpa using hj
        refine Agree.map_left ((Agree.mapError_left _).mpr
          (kstep_action RT (children j) (ih j) _ (hpl j) (s j) (hs j) m rT.1 ρ rT.2.1 rT.2.2
            (hs₁.fresh j hjn))) ?_
        rintro a b ⟨h1, h2, h3, h4⟩
        exact ⟨(BitVec.eq_nil _).trans (BitVec.eq_nil _).symm,
          KStep.callAction hs₁ j hjn a b.2.1 h1 h2 h3 h4⟩

/-! ## Lists related elementwise -/

/-- `l₁` and `l₂` have the same length and `R` relates their elements at
each position. -/
inductive Forall₂ {α β : Type _} (R : α → β → Prop) : List α → List β → Prop
  | nil : Forall₂ R [] []
  | cons {a : α} {b : β} {l₁ : List α} {l₂ : List β} :
    R a b → Forall₂ R l₁ l₂ → Forall₂ R (a :: l₁) (b :: l₂)

namespace Forall₂

variable {α β γ : Type _}

theorem map_of {R : β → γ → Prop} {f : α → β} {g : α → γ} :
    ∀ (l : List α), (∀ x ∈ l, R (f x) (g x)) → Forall₂ R (l.map f) (l.map g)
  | [], _ => .nil
  | x :: l, h =>
    .cons (h x List.mem_cons_self) (map_of l fun y hy => h y (List.mem_cons_of_mem _ hy))

theorem append {R : α → β → Prop} {l₁ l₁' : List α} {l₂ l₂' : List β} (h : Forall₂ R l₁ l₂)
    (h' : Forall₂ R l₁' l₂') : Forall₂ R (l₁ ++ l₁') (l₂ ++ l₂') := by
  induction h with
  | nil => exact h'
  | cons hab _ ih => exact .cons hab ih

theorem flatMap_of {R : β → γ → Prop} {f : α → List β} {g : α → List γ} :
    ∀ (l : List α), (∀ x ∈ l, Forall₂ R (f x) (g x)) → Forall₂ R (l.flatMap f) (l.flatMap g)
  | [], _ => .nil
  | x :: l, h => by
    rw [List.flatMap_cons, List.flatMap_cons]
    exact (h x List.mem_cons_self).append (flatMap_of l fun y hy => h y (List.mem_cons_of_mem _ hy))

theorem map_right {R : α → γ → Prop} {g : β → γ} {l₁ : List α} {l₂ : List β}
    (h : Forall₂ (fun a b => R a (g b)) l₁ l₂) : Forall₂ R l₁ (l₂.map g) := by
  induction h with
  | nil => exact .nil
  | cons hab _ ih => exact .cons hab ih

theorem map_left {R : γ → β → Prop} {f : α → γ} {l₁ : List α} {l₂ : List β}
    (h : Forall₂ (fun a b => R (f a) b) l₁ l₂) : Forall₂ R (l₁.map f) l₂ := by
  induction h with
  | nil => exact .nil
  | cons hab _ ih => exact .cons hab ih

theorem mono {R R' : α → β → Prop} {l₁ : List α} {l₂ : List β} (h : Forall₂ R l₁ l₂)
    (hr : ∀ a b, R a b → R' a b) : Forall₂ R' l₁ l₂ := by
  induction h with
  | nil => exact .nil
  | cons hab _ ih => exact .cons (hr _ _ hab) ih

theorem map_fst {R : α × β → α × γ → Prop} {l₁ : List (α × β)} {l₂ : List (α × γ)}
    (h : Forall₂ R l₁ l₂) (hr : ∀ a b, R a b → a.1 = b.1) : l₁.map Prod.fst = l₂.map Prod.fst := by
  induction h with
  | nil => rfl
  | cons hab _ ih => simp [hr _ _ hab, ih]

/-- Related lists of named things find related things by name. -/
theorem lookup {δ ε : Type _} {R : δ → ε → Prop} {l₁ : List (String × δ)} {l₂ : List (String × ε)}
    (h : Forall₂ (fun a b => a.1 = b.1 ∧ R a.2 b.2) l₁ l₂) (name : String) :
    (l₁.lookup name = none ∧ l₂.lookup name = none) ∨
      ∃ x y, l₁.lookup name = some x ∧ l₂.lookup name = some y ∧ R x y := by
  induction h with
  | nil => exact .inl ⟨rfl, rfl⟩
  | @cons a b _ _ hab _ ih =>
    obtain ⟨hn, hr⟩ := hab
    simp only [List.lookup]
    rw [hn]
    split
    · exact .inr ⟨_, _, rfl, rfl, hr⟩
    · exact ih

end Forall₂

theorem Agree.congr {ε A B : Type} {r : A → B → Prop} {x x' : Except ε A} {y y' : Except ε B}
    (hx : x = x') (hy : y = y') (h : Agree r x' y') : Agree r x y := hx ▸ hy ▸ h

theorem Agree.swap_map {ε A B C D : Type} {r : A → B → Prop} {r' : C → D → Prop} {x : Except ε A}
    {y : Except ε B} (h : Agree r x y) {f : B → C} {g : A → D}
    (hfg : ∀ a b, r a b → r' (f b) (g a)) : Agree r' (y.map f) (x.map g) := by
  cases x <;> cases y <;> first | exact hfg _ _ h | exact h | trivial

theorem Agree.swap {ε A B : Type} {r : A → B → Prop} {x : Except ε A} {y : Except ε B}
    (h : Agree r x y) : Agree (fun b a => r a b) y x := by
  cases x <;> cases y <;> first | exact h | trivial

/-! ## Rules in the kernel -/

theorem intercalate_dot (p : List String) (a b : String) :
    String.intercalate "." (p ++ [a ++ "." ++ b]) = String.intercalate "." ((p ++ [a]) ++ [b]) := by
  cases p with
  | nil => simp [String.intercalate_cons_cons]
  | cons x p =>
    rw [String.intercalate_append_of_ne_nil (by simp) (by simp),
      String.intercalate_append_of_ne_nil (by simp) (by simp),
      String.intercalate_append_of_ne_nil (by simp) (by simp)]
    simp [String.append_assoc]

theorem Body.liftRule_eq {S : Scope} (subs : (j : Fin S.length) → Denot S[j].2) (j : Fin S.length)
    (f : (subs j).State → Except Failure (subs j).State) (s : State subs) :
    liftRule subs j f s = (f (s j)).map (updateAt s j) := by
  simp only [liftRule]
  cases f (s j) <;> rfl

theorem Body.runRule_eq {S : Scope} (subs : (j : Fin S.length) → Denot S[j].2) (r : Rule S)
    (s : State subs) :
    runRule .fjfj subs r s =
      (eval .fjfj subs s r.body .nil (fun _ => none) []).map fun x => commit s x.2.1 := by
  simp only [runRule]
  cases eval .fjfj subs s r.body .nil (fun _ => none) [] with
  | error => rfl
  | ok x => obtain ⟨_, _, _⟩ := x; rfl

/-- A rule of the flat module and a rule of the subtree `M` at `o`, named
with the path `p`: the same name, and the same effect on `M`'s part of the
state, the rest left as it was. -/
def KRuleRel {T : Scope} {ch : (p : Fin T.length) → Module T[p].2} {O : Oracle} {I : Interface}
    (M : Module I) (o : Nat) (p : List String) (rT : Rule T)
    (r : String × (M.State O → Except Failure (M.State O))) : Prop :=
  rT.name = String.intercalate "." (p ++ [r.1]) ∧
  ∀ (RT : Body.State (leafDen O ch)) (s : M.State O), Module.StateAt O ch RT M o s →
    Agree (fun RT' s' => Module.StateAt O ch RT' M o s' ∧ ∀ q, ¬ InBlock o M.size q → RT' q = RT q)
      (Body.runRule .fjfj (leafDen O ch) rT RT) (r.2 s)

/-- The children of a node are placed; nothing for a leaf. -/
def KidsPlaced {T : Scope} (ch : (p : Fin T.length) → Module T[p].2) :
    {I : Interface} → Module I → Nat → Prop
  | _, .reg _, _ => True
  | _, .mem _, _ => True
  | _, .extern _ _, _ => True
  | _, .node _ children, o => ∀ j, Placed ch (children j) (o + Module.childStart children j)

theorem kidsPlaced_of_placed {T : Scope} {ch : (p : Fin T.length) → Module T[p].2}
    {I : Interface} (M : Module I) (o : Nat) (h : Placed ch M o) : KidsPlaced ch M o := by
  cases M with
  | node body children => exact h.1
  | _ => trivial

/-- The rules of a subtree, in the flat module and in the kernel. -/
theorem krulesSim {T : Scope} {ch : (p : Fin T.length) → Module T[p].2} {O : Oracle}
    (hO : ∀ e I, (O.denot e I).rules = []) {I : Interface} (M : Module I) (o : Nat)
    (p : List String) (hpl : KidsPlaced ch M o) :
    Forall₂ (KRuleRel (ch := ch) M o p) (M.flatRules T p o) (M.denot .fjfj O).rules := by
  induction M generalizing o p with
  | reg r => exact .nil
  | mem m => exact .nil
  | extern e I =>
    show Forall₂ _ [] (O.denot e I).rules
    rw [hO]; exact .nil
  | @node S body children ih =>
    show Forall₂ _ (_ ++ _)
      (body.rules.map (fun r => (r.name, Body.runRule .fjfj (childDen O children) r)) ++
        Body.liftedRules (childDen O children))
    refine Forall₂.append (Forall₂.map_of body.rules fun r _ => ⟨rfl, fun RT s hs => ?_⟩) ?_
    · -- one of the node's own rules
      refine Agree.congr (Body.runRule_eq _ _ _) (Body.runRule_eq (childDen O children) r s) ?_
      have hsim := knodeSim RT (.node body children) o hpl s hs r.body .nil (fun _ => none) []
        (fun _ => none) [] ⟨fun j => hs j, fun j => by simp, fun _ _ _ _ => rfl⟩
      refine Agree.swap_map hsim ?_
      rintro a b ⟨-, hstep⟩
      refine ⟨hstep.state, fun q hq => ?_⟩
      show (b.2.1 q).getD (RT q) = RT q
      rw [hstep.frame q fun h => hq (by
        have := Module.size_node body children; unfold InBlock at h ⊢; omega)]
      rfl
    · -- the children's rules, lifted
      refine Forall₂.flatMap_of _ fun j _ => Forall₂.map_right ((ih j _ (p ++ [S[j].1])
        (kidsPlaced_of_placed _ _ (hpl j))).mono ?_)
      rintro rT r ⟨hn, hr⟩
      refine ⟨hn.trans (intercalate_dot p _ _).symm, fun RT s hs => ?_⟩
      refine Agree.congr rfl (Body.liftRule_eq (childDen O children) j r.2 s) ?_
      refine Agree.map_right (hr RT (s j) (hs j)) ?_
      rintro RT' sj ⟨hst, hfr⟩
      have hb := Module.childStart_add_le children j
      have hsz := Module.size_node body children
      refine ⟨fun j' => ?_, fun q hq => hfr q fun h => hq (by unfold InBlock at h ⊢; omega)⟩
      show Module.StateAt O ch RT' (children j') _
        (updateAt (β := fun k => (children k).State O) s j sj j')
      by_cases hj : j' = j
      · subst hj
        exact (congrArg (fun x => Module.StateAt O ch RT' (children j') _ x)
          (updateAt_same (β := fun k => (children k).State O) s j' sj)).mpr hst
      · refine (congrArg (fun x => Module.StateAt O ch RT' (children j') _ x)
          (updateAt_ne (β := fun k => (children k).State O) s sj hj)).mpr ?_
        exact ValAt.frame (hs j') fun q h1 h2 =>
          hfr q (inBlock_disjoint children o hj q ⟨h1, h2⟩)

/-! ## The kernel meaning of a flattened module -/

theorem Module.leaves_rules_nil {O : Oracle} (hO : ∀ e I, (O.denot e I).rules = [])
    {I : Interface} (M : Module I) : ∀ x ∈ M.leaves, (x.2.denot .fjfj O).rules = [] := by
  induction M with
  | reg r => intro x hx; simp only [leaves, List.mem_singleton] at hx; subst hx; rfl
  | mem m => intro x hx; simp only [leaves, List.mem_singleton] at hx; subst hx; rfl
  | extern e I => intro x hx; simp only [leaves, List.mem_singleton] at hx; subst hx; exact hO e I
  | node body children ih =>
    simp only [leaves, List.mem_append, List.mem_flatMap, List.mem_finRange, true_and,
      List.mem_singleton]
    rintro x (⟨j, hx⟩ | rfl)
    · exact ih j x hx
    · rfl

theorem flat_liftedRules_nil {O : Oracle} (hO : ∀ e I, (O.denot e I).rules = []) {S : Scope}
    (children : (j : Fin S.length) → Module S[j].2) :
    Body.liftedRules (leafDen O (flatChildren children)) = [] := by
  unfold Body.liftedRules
  rw [List.flatMap_eq_nil_iff]
  intro k _
  have hx : (⟨_, flatChildren children k⟩ : SomeModule) =
      ((flatLeaves children)[k.val]'(by simpa [leafScope] using k.isLt)).2 :=
    leafChildren_get (flatLeaves children) k
  have hmem : ((flatLeaves children)[k.val]'(by simpa [leafScope] using k.isLt)).2 ∈
      (List.finRange S.length).flatMap fun j => (children j).leaves := by
    rw [← flatLeaves_snd]; exact List.mem_map_of_mem (List.getElem_mem _)
  simp only [List.mem_flatMap, List.mem_finRange, true_and] at hmem
  obtain ⟨j, hj⟩ := hmem
  have h := (children j).leaves_rules_nil hO _ hj
  rw [← hx] at h
  show List.map _ ((flatChildren children k).denot .fjfj O).rules = []
  rw [h]; rfl

theorem Body.runAction_eq {S : Scope} (body : Body S) (subs : (j : Fin S.length) → Denot S[j].2)
    (m : Fin body.iface.actions.length) (s : State subs) (v : body.iface.actions[m].arg.denote) :
    runAction .fjfj body subs m s v =
      (eval .fjfj subs s (body.actions m) (.cons v .nil) (fun _ => none) []).map
        fun x => commit s x.2.1 := by
  simp only [runAction]
  cases eval .fjfj subs s (body.actions m) (.cons v .nil) (fun _ => none) [] with
  | error => rfl
  | ok x => obtain ⟨_, _, _⟩ := x; rfl

theorem stateAt_flatState₀ (O : Oracle) {S : Scope} (body : Body S)
    (children : (j : Fin S.length) → Module S[j].2) (s : (Module.node body children).State O)
    (j : Fin S.length) :
    Module.StateAt O (flatChildren children) ((Module.node body children).flatState O s)
      (children j) (0 + Module.childStart children j) (s j) := by
  rw [Nat.zero_add]; exact Module.stateAt_flatState O body children s j

theorem kpre_root (O : Oracle) {S : Scope} (body : Body S)
    (children : (j : Fin S.length) → Module S[j].2) (s : (Module.node body children).State O) :
    KPre (flatChildren children) children 0 ((Module.node body children).flatState O s) s
      (fun _ => none) (fun _ => none) :=
  ⟨fun j => stateAt_flatState₀ O body children s j, fun j => by simp, fun _ _ _ _ => rfl⟩

/-- A value method of the flattening is the module's. -/
theorem Module.flatten_denot_value {I : Interface} (M : Module I) (O : Oracle)
    (m : Fin I.values.length) (s : M.State O) (v : I.values[m].arg.denote) :
    Agree Eq ((M.flatten.denot .fjfj O).value m (M.flatState O s) v)
      ((M.denot .fjfj O).value m s v) := by
  cases M with
  | reg r => exact Agree.refl _
  | mem mm => exact Agree.refl _
  | extern e I => exact Agree.refl _
  | @node S body children =>
    have hsim := knodeSim ((Module.node body children).flatState O s) (.node body children) 0
      (placed_children₀ children) s (stateAt_flatState₀ O body children s) (body.values m)
      (.cons v .nil) (fun _ => none) [] (fun _ => none) [] (kpre_root O body children s)
    show Agree Eq
      ((flatBody body children).runValue .fjfj (leafDen O (flatChildren children)) m _ v)
      (body.runValue .fjfj (childDen O children) m s v)
    simp only [Body.runValue, flatBody]
    revert hsim
    generalize Body.eval .fjfj (childDen O children) s (body.values m) (.cons v .nil)
      (fun _ => none) [] = X
    generalize Body.eval .fjfj (leafDen O (flatChildren children))
      ((Module.node body children).flatState O s)
      ((body.values m).inline (Module.childTr (flatScope children) children 0))
      (.cons v .nil) (fun _ => none) [] = Y
    intro hsim
    rcases X with f | ⟨v', α', β'⟩ <;> rcases Y with g | ⟨vT, αT', βT'⟩ <;>
      simp only [Agree] at hsim
    · trivial
    · obtain ⟨hv, hstep⟩ := hsim
      dsimp only
      by_cases hα : α' = fun _ => none
      · have hαT : αT' = fun _ => none := hstep.same.mp hα
        rw [(Body.firstWritten_eq_none _).mpr hα, (Body.firstWritten_eq_none _).mpr hαT]
        exact hv.symm
      · have hαT : αT' ≠ fun _ => none := fun h => hα (hstep.same.mpr h)
        obtain ⟨j, hj⟩ : ∃ j, Body.firstWritten α' = some j := by
          cases h : Body.firstWritten α' with
          | none => exact absurd ((Body.firstWritten_eq_none _).mp h) hα
          | some j => exact ⟨j, rfl⟩
        obtain ⟨k, hk⟩ : ∃ k, Body.firstWritten αT' = some k := by
          cases h : Body.firstWritten αT' with
          | none => exact absurd ((Body.firstWritten_eq_none _).mp h) hαT
          | some k => exact ⟨k, rfl⟩
        rw [hj, hk]; trivial

/-- An action method of the flattening is the module's. -/
theorem Module.flatten_denot_action {I : Interface} (M : Module I) (O : Oracle)
    (m : Fin I.actions.length) (s : M.State O) (v : I.actions[m].arg.denote) :
    Agree (fun s₁ s₂ => s₁ = M.flatState O s₂)
      ((M.flatten.denot .fjfj O).action m (M.flatState O s) v)
      ((M.denot .fjfj O).action m s v) := by
  cases M with
  | reg r => exact Agree.mono (Agree.refl _) fun _ _ h => h
  | mem mm => exact Agree.mono (Agree.refl _) fun _ _ h => h
  | extern e I => exact Agree.mono (Agree.refl _) fun _ _ h => h
  | @node S body children =>
    have hsim := knodeSim ((Module.node body children).flatState O s) (.node body children) 0
      (placed_children₀ children) s (stateAt_flatState₀ O body children s) (body.actions m)
      (.cons v .nil) (fun _ => none) [] (fun _ => none) [] (kpre_root O body children s)
    refine Agree.congr (Body.runAction_eq (flatBody body children) _ m _ v)
      (Body.runAction_eq body (childDen O children) m s v) ?_
    refine Agree.swap_map hsim ?_
    rintro a b ⟨-, hstep⟩
    refine Module.eq_flatState O body children _ _ fun j => ?_
    have := hstep.state j
    rw [Nat.zero_add] at this
    exact this

/-- The flattening starts where the module does. -/
theorem Module.flatten_denot_init {I : Interface} (M : Module I) (O : Oracle) :
    (M.flatten.denot .fjfj O).init = M.flatState O (M.denot .fjfj O).init := by
  rw [denot_init, denot_init]
  cases M with
  | reg r => rfl
  | mem m => rfl
  | extern e I => rfl
  | node body children =>
    exact eq_flatState O body children _ _ fun j =>
      StateAt.init (children j) _ (placed_children children j)

/-- A reset of the flattening is the module's, declared on whatever
clocks: the flattening has the module's registers and externs. -/
theorem Module.flatten_reset {I : Interface} (M : Module I) (O : Oracle) (cs : List String)
    (rs : String) (s : M.State O) :
    M.flatten.reset O cs rs (M.flatState O s) = M.flatState O (M.reset O cs rs s) := by
  cases M with
  | reg r => rfl
  | mem m => rfl
  | extern e I => rfl
  | node body children =>
    exact eq_flatState O body children _ _ fun j => StateAt.reset cs rs (children j) _
      (placed_children children j) _ (s j) (stateAt_flatState O body children s j)

/-- The rules of the flattening are the module's, in the same order, with
the same names and the same effects. The externs' own rules (an oracle's)
are not among the module's rules but are the flat module's last ones, so
they are assumed away. -/
theorem Module.flatten_denot_rules {O : Oracle} (hO : ∀ e I, (O.denot e I).rules = [])
    {I : Interface} (M : Module I) :
    Forall₂ (fun r₁ r₂ => r₁.1 = r₂.1 ∧
        ∀ s, Agree (fun s₁ s₂ => s₁ = M.flatState O s₂) (r₁.2 (M.flatState O s)) (r₂.2 s))
      (M.flatten.denot .fjfj O).rules (M.denot .fjfj O).rules := by
  cases M with
  | reg r => exact .nil
  | mem m => exact .nil
  | extern e I =>
    show Forall₂ _ (O.denot e I).rules (O.denot e I).rules
    rw [hO]; exact .nil
  | @node S body children =>
    show Forall₂ _ ((flatRulesOf body children).map
        (fun r => (r.name, Body.runRule .fjfj (leafDen O (flatChildren children)) r)) ++
        Body.liftedRules (leafDen O (flatChildren children))) _
    rw [flat_liftedRules_nil hO, List.append_nil]
    refine Forall₂.map_left ((krulesSim (ch := flatChildren children) hO (.node body children) 0 []
      (placed_children₀ children)).mono ?_)
    rintro rT r ⟨hn, hr⟩
    refine ⟨by rw [hn, List.nil_append, String.intercalate_singleton], fun s => ?_⟩
    refine Agree.mono (hr _ s fun j => stateAt_flatState₀ O body children s j) ?_
    rintro RT' s' ⟨hst, -⟩
    refine Module.eq_flatState O body children _ _ fun j => ?_
    have := hst j
    rw [Nat.zero_add] at this
    exact this

/-! ## Externs of the design only

The rules of the flattening are the module's as soon as the externs the
module has, rather than every extern of the oracle, have no rules of their
own; a module without externs needs nothing of the oracle. -/

/-- An extern of a child is an extern of its parent. -/
theorem Module.mem_externs_child {S : Scope} {body : Body S}
    {children : (j : Fin S.length) → Module S[j].2} (j : Fin S.length) {p : List String}
    {e : String} {J : Interface} (h : (p, e, J) ∈ (children j).externs) :
    (S[j].1 :: p, e, J) ∈ (Module.node body children).externs := by
  simp only [Module.externs, List.mem_flatMap, List.mem_finRange, true_and, List.mem_map]
  exact ⟨j, (p, e, J), h, rfl⟩

/-- `krulesSim`, assuming only that the subtree's externs have no rules. -/
theorem krulesSim_of {T : Scope} {ch : (p : Fin T.length) → Module T[p].2} {O : Oracle}
    {I : Interface} (M : Module I)
    (hO : ∀ q e J, (q, e, J) ∈ M.externs → (O.denot e J).rules = []) (o : Nat)
    (p : List String) (hpl : KidsPlaced ch M o) :
    Forall₂ (KRuleRel (ch := ch) M o p) (M.flatRules T p o) (M.denot .fjfj O).rules := by
  induction M generalizing o p with
  | reg r => exact .nil
  | mem m => exact .nil
  | extern e I =>
    show Forall₂ _ [] (O.denot e I).rules
    rw [hO [] e I (by simp [Module.externs])]; exact .nil
  | @node S body children ih =>
    show Forall₂ _ (_ ++ _)
      (body.rules.map (fun r => (r.name, Body.runRule .fjfj (childDen O children) r)) ++
        Body.liftedRules (childDen O children))
    refine Forall₂.append (Forall₂.map_of body.rules fun r _ => ⟨rfl, fun RT s hs => ?_⟩) ?_
    · -- one of the node's own rules
      refine Agree.congr (Body.runRule_eq _ _ _) (Body.runRule_eq (childDen O children) r s) ?_
      have hsim := knodeSim RT (.node body children) o hpl s hs r.body .nil (fun _ => none) []
        (fun _ => none) [] ⟨fun j => hs j, fun j => by simp, fun _ _ _ _ => rfl⟩
      refine Agree.swap_map hsim ?_
      rintro a b ⟨-, hstep⟩
      refine ⟨hstep.state, fun q hq => ?_⟩
      show (b.2.1 q).getD (RT q) = RT q
      rw [hstep.frame q fun h => hq (by
        have := Module.size_node body children; unfold InBlock at h ⊢; omega)]
      rfl
    · -- the children's rules, lifted
      refine Forall₂.flatMap_of _ fun j _ => Forall₂.map_right ((ih j
        (fun q e J h => hO _ e J (Module.mem_externs_child j h)) _ (p ++ [S[j].1])
        (kidsPlaced_of_placed _ _ (hpl j))).mono ?_)
      rintro rT r ⟨hn, hr⟩
      refine ⟨hn.trans (intercalate_dot p _ _).symm, fun RT s hs => ?_⟩
      refine Agree.congr rfl (Body.liftRule_eq (childDen O children) j r.2 s) ?_
      refine Agree.map_right (hr RT (s j) (hs j)) ?_
      rintro RT' sj ⟨hst, hfr⟩
      have hb := Module.childStart_add_le children j
      have hsz := Module.size_node body children
      refine ⟨fun j' => ?_, fun q hq => hfr q fun h => hq (by unfold InBlock at h ⊢; omega)⟩
      show Module.StateAt O ch RT' (children j') _
        (updateAt (β := fun k => (children k).State O) s j sj j')
      by_cases hj : j' = j
      · subst hj
        exact (congrArg (fun x => Module.StateAt O ch RT' (children j') _ x)
          (updateAt_same (β := fun k => (children k).State O) s j' sj)).mpr hst
      · refine (congrArg (fun x => Module.StateAt O ch RT' (children j') _ x)
          (updateAt_ne (β := fun k => (children k).State O) s sj hj)).mpr ?_
        exact ValAt.frame (hs j') fun q h1 h2 =>
          hfr q (inBlock_disjoint children o hj q ⟨h1, h2⟩)

/-- `Module.leaves_rules_nil`, assuming only that the tree's externs have no
rules. -/
theorem Module.leaves_rules_nil_of {O : Oracle} {I : Interface} (M : Module I)
    (hO : ∀ q e J, (q, e, J) ∈ M.externs → (O.denot e J).rules = []) :
    ∀ x ∈ M.leaves, (x.2.denot .fjfj O).rules = [] := by
  induction M with
  | reg r => intro x hx; simp only [leaves, List.mem_singleton] at hx; subst hx; rfl
  | mem m => intro x hx; simp only [leaves, List.mem_singleton] at hx; subst hx; rfl
  | extern e I =>
    intro x hx; simp only [leaves, List.mem_singleton] at hx; subst hx
    exact hO [] e I (by simp [Module.externs])
  | node body children ih =>
    simp only [leaves, List.mem_append, List.mem_flatMap, List.mem_finRange, true_and,
      List.mem_singleton]
    rintro x (⟨j, hx⟩ | rfl)
    · exact ih j (fun q e J h => hO _ e J (Module.mem_externs_child j h)) x hx
    · rfl

/-- `flat_liftedRules_nil`, assuming only that the node's externs have no
rules. -/
theorem flat_liftedRules_nil_of {O : Oracle} {S : Scope} {body : Body S}
    {children : (j : Fin S.length) → Module S[j].2}
    (hO : ∀ q e J, (q, e, J) ∈ (Module.node body children).externs → (O.denot e J).rules = []) :
    Body.liftedRules (leafDen O (flatChildren children)) = [] := by
  unfold Body.liftedRules
  rw [List.flatMap_eq_nil_iff]
  intro k _
  have hx : (⟨_, flatChildren children k⟩ : SomeModule) =
      ((flatLeaves children)[k.val]'(by simpa [leafScope] using k.isLt)).2 :=
    leafChildren_get (flatLeaves children) k
  have hmem : ((flatLeaves children)[k.val]'(by simpa [leafScope] using k.isLt)).2 ∈
      (List.finRange S.length).flatMap fun j => (children j).leaves := by
    rw [← flatLeaves_snd]; exact List.mem_map_of_mem (List.getElem_mem _)
  simp only [List.mem_flatMap, List.mem_finRange, true_and] at hmem
  obtain ⟨j, hj⟩ := hmem
  have h := (children j).leaves_rules_nil_of
    (fun q e J h => hO _ e J (Module.mem_externs_child j h)) _ hj
  rw [← hx] at h
  show List.map _ ((flatChildren children k).denot .fjfj O).rules = []
  rw [h]; rfl

/-- `Module.flatten_denot_rules`, assuming only that the module's externs
have no rules. -/
theorem Module.flatten_denot_rules_of {O : Oracle} {I : Interface} (M : Module I)
    (hO : ∀ q e J, (q, e, J) ∈ M.externs → (O.denot e J).rules = []) :
    Forall₂ (fun r₁ r₂ => r₁.1 = r₂.1 ∧
        ∀ s, Agree (fun s₁ s₂ => s₁ = M.flatState O s₂) (r₁.2 (M.flatState O s)) (r₂.2 s))
      (M.flatten.denot .fjfj O).rules (M.denot .fjfj O).rules := by
  cases M with
  | reg r => exact .nil
  | mem m => exact .nil
  | extern e I =>
    show Forall₂ _ (O.denot e I).rules (O.denot e I).rules
    rw [hO [] e I (by simp [Module.externs])]; exact .nil
  | @node S body children =>
    show Forall₂ _ ((flatRulesOf body children).map
        (fun r => (r.name, Body.runRule .fjfj (leafDen O (flatChildren children)) r)) ++
        Body.liftedRules (leafDen O (flatChildren children))) _
    rw [flat_liftedRules_nil_of hO, List.append_nil]
    refine Forall₂.map_left ((krulesSim_of (ch := flatChildren children) (.node body children) hO
      0 [] (placed_children₀ children)).mono ?_)
    rintro rT r ⟨hn, hr⟩
    refine ⟨by rw [hn, List.nil_append, String.intercalate_singleton], fun s => ?_⟩
    refine Agree.mono (hr _ s fun j => stateAt_flatState₀ O body children s j) ?_
    rintro RT' s' ⟨hst, -⟩
    refine Module.eq_flatState O body children _ _ fun j => ?_
    have := hst j
    rw [Nat.zero_add] at this
    exact this

end Tuna
