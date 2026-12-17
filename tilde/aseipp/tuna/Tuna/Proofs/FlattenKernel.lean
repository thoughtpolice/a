-- SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
-- SPDX-License-Identifier: Apache-2.0

module

public import Tuna.Proofs.FlattenCycle

/-!
# Flattening preserves the kernel semantics

The kernel's version of `Tuna.Proofs.FlattenCycle`, with `Body.eval` one
constructor at a time and α only filling empty slots (`Body.Grows`) from
`Tuna.Proofs.Semantics`: `Action.weakenTail` and `Action.readOnly`; one call of a leaf and of a
token; the simulation of a node's code (`knodeSim`), kept by `KStep`,
which relates the states the node and the flat module would commit; the
rules of a subtree (`krulesSim`); and the flattening's methods, rules,
initial state and resets (`Module.flatten_denot_value`,
`Module.flatten_denot_action`, `Module.flatten_denot_rules`,
`Module.flatten_denot_init`, `Module.flatten_reset`).
-/

@[expose] public section

namespace Tuna

/-! ## Inlined method bodies, in the kernel -/

namespace Body

/-- A method body under the caller's variables means what it means alone. -/
theorem eval_weakenTail {S : Scope} (mode : Mode) (subs : (j : Fin S.length) → Denot S[j].2)
    (s : State subs) {Γ Δ : Ctx} {τ : Ty} (a : Action S Δ τ) :
    ∀ (ρ₁ : Env Δ) (ρ₂ : Env Γ) (α : Written subs) (β : Called S),
      eval mode subs s (a.weakenTail (Γ := Γ)) (ρ₁.append ρ₂) α β = eval mode subs s a ρ₁ α β := by
  induction a with
  | let_ x e body ihe ihb =>
    intro ρ₁ ρ₂ α β
    have := fun v => ihb (.cons v ρ₁) ρ₂
    simp_all [Action.weakenTail, eval, Env.append]
  | _ => intros; simp_all [Action.weakenTail, eval, Env.lookup_weakenTail]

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
  rcases x with f₁ | r <;> rcases y with f₂ | r'
  · trivial
  · show KROrel α get' (.error f₁) (g r')
    cases hgr : g r' with
    | error => trivial
    | ok r'' => exact Grows.ne (hy r' rfl) (hg r' r'' hgr) h
  · cases h
  · obtain ⟨rfl, h⟩ := h; exact hfg _ h

theorem KROrel.map {ε X Y : Type} {n : Nat} {β : Fin n → Type} {α : (j : Fin n) → Option (β j)}
    {get : X → (j : Fin n) → Option (β j)} {get' : Y → (j : Fin n) → Option (β j)}
    {x y : Except ε X} (h : KROrel α get x y) {f : X → Y} (hf : ∀ r, get' (f r) = get r) :
    KROrel α get' (x.map f) (y.map f) := by
  rcases x with f₁ | r <;> rcases y with f₂ | r' <;> simp_all [KROrel, Except.map] <;> grind only

theorem KROrel.error_left {ε X : Type} {n : Nat} {β : Fin n → Type} {α : (j : Fin n) → Option (β j)}
    {get : X → (j : Fin n) → Option (β j)} {f : ε} {y : Except ε X}
    (h : ∀ r, y = .ok r → get r ≠ α) :
    KROrel α get (.error f) y := by
  cases y <;> simp_all [KROrel]

theorem KROrel.refl {ε X : Type} {n : Nat} {β : Fin n → Type} {α : (j : Fin n) → Option (β j)}
    {get : X → (j : Fin n) → Option (β j)} (x : Except ε X) (h : ∀ r, x = .ok r → get r = α) :
    KROrel α get x x := by
  cases x <;> simp_all [KROrel]

/-- `readOnly a` does what `a` does if `a` makes no action call, and fails
otherwise, in the kernel. -/
theorem eval_readOnly {S : Scope} (subs : (j : Fin S.length) → Denot S[j].2) (s : State subs)
    {Γ : Ctx} {τ : Ty} (a : Action S Γ τ) :
    ∀ (ρ : Env Γ) (α : Written subs) (β : Called S),
      KROrel α (·.2.1) (eval .fjfj subs s a.readOnly ρ α β) (eval .fjfj subs s a ρ α β) := by
  have hg := fun {Γ τ} (a : Action S Γ τ) ρ α β r h => eval_grows .fjfj subs s a ρ α β r h
  induction a with
  | const v => intros; exact ⟨rfl, rfl⟩
  | var x => intros; exact ⟨rfl, rfl⟩
  | abort => intros; trivial
  | let_ x e body ihe ihb =>
    intro ρ α β
    rw [Action.readOnly, eval_let, eval_let]
    exact (ihe ρ α β).bind (hg _ _ _ _) (fun r hr => hr ▸ ihb _ _ _) (fun _ _ => hg _ _ _ _ _)
  | seq a b iha ihb =>
    intro ρ α β
    rw [Action.readOnly, eval_seq, eval_seq]
    exact (iha ρ α β).bind (hg _ _ _ _) (fun r hr => hr ▸ ihb _ _ _) (fun _ _ => hg _ _ _ _ _)
  | ite c t e ihc iht ihe =>
    intro ρ α β
    rw [Action.readOnly, eval_ite, eval_ite]
    refine (ihc ρ α β).bind (hg _ _ _ _) (fun r hr => ?_) (fun r r' h => ?_)
    · split
      · exact hr ▸ iht _ _ _
      · exact hr ▸ ihe _ _ _
    · split at h <;> exact hg _ _ _ _ _ h
  | unop op a ih =>
    intro ρ α β
    rw [Action.readOnly, eval_unop, eval_unop]
    exact (ih ρ α β).map fun _ => rfl
  | binop op a b iha ihb =>
    intro ρ α β
    rw [Action.readOnly, eval_binop, eval_binop]
    refine (iha ρ α β).bind (hg _ _ _ _) (fun r hr => ?_) (fun r r' h => ?_)
    · have := ihb ρ r.2.1 r.2.2
      rw [hr] at this ⊢
      exact this.map fun _ => rfl
    · obtain ⟨r₂, h₂, rfl⟩ := Except.map_eq_ok.mp h
      exact hg b ρ _ _ r₂ h₂
  | callValue j m arg ih =>
    intro ρ α β
    rw [Action.readOnly, eval_callValue, eval_callValue]
    refine (ih ρ α β).bind (hg _ _ _ _) (fun r hr => KROrel.refl _ fun r' h => ?_)
      (fun r r' h => ?_) <;> obtain ⟨_, _, rfl⟩ := Except.map_eq_ok.mp h
    · exact hr
    · exact Grows.refl _
  | callAction j m arg ih =>
    -- `readOnly` aborts; the call, if it succeeds, writes the empty slot j
    intro ρ α β
    refine KROrel.error_left fun r hr hc => ?_
    rw [eval_callAction, Except.bind_eq_ok] at hr
    obtain ⟨r₁, h₁, h₂⟩ := hr
    have g := hg _ _ _ _ _ h₁ j
    split at h₂
    · cases h₂
    · obtain ⟨_, _, rfl⟩ := Except.map_eq_ok.mp h₂
      have := congrFun hc j
      grind only [= updateAt_same, = Option.isSome_some]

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
  | callAction j m arg ih => intros; trivial
  | let_ x e body ihe ihb =>
    intro ρ α α' β
    rw [Action.readOnly, eval_let, eval_let]
    refine (ihe ρ α α' β).bind ?_
    rintro ⟨v, _, b⟩ ⟨_, _, _⟩ ⟨rfl, rfl, rfl, rfl⟩
    exact ihb _ _ _ _
  | seq a b iha ihb =>
    intro ρ α α' β
    rw [Action.readOnly, eval_seq, eval_seq]
    refine (iha ρ α α' β).bind ?_
    rintro ⟨v, _, b⟩ ⟨_, _, _⟩ ⟨rfl, rfl, rfl, rfl⟩
    exact ihb _ _ _ _
  | ite c t e ihc iht ihe =>
    intro ρ α α' β
    rw [Action.readOnly, eval_ite, eval_ite]
    refine (ihc ρ α α' β).bind ?_
    rintro ⟨v, _, b⟩ ⟨_, _, _⟩ ⟨rfl, rfl, rfl, rfl⟩
    split
    · exact iht _ _ _ _
    · exact ihe _ _ _ _
  | unop op a ih =>
    intro ρ α α' β
    rw [Action.readOnly, eval_unop, eval_unop]
    refine (ih ρ α α' β).map ?_
    rintro ⟨v, _, b⟩ ⟨_, _, _⟩ ⟨rfl, rfl, rfl, rfl⟩
    exact ⟨rfl, rfl, rfl, rfl⟩
  | binop op a b iha ihb =>
    intro ρ α α' β
    rw [Action.readOnly, eval_binop, eval_binop]
    refine (iha ρ α α' β).bind ?_
    rintro ⟨v, _, b⟩ ⟨_, _, _⟩ ⟨rfl, rfl, rfl, rfl⟩
    refine (ihb _ _ _ _).map ?_
    rintro ⟨v, _, b⟩ ⟨_, _, _⟩ ⟨rfl, rfl, rfl, rfl⟩
    exact ⟨rfl, rfl, rfl, rfl⟩
  | callValue j m arg ih =>
    intro ρ α α' β
    rw [Action.readOnly, eval_callValue, eval_callValue]
    refine (ih ρ α α' β).bind ?_
    rintro ⟨v, _, b⟩ ⟨_, _, _⟩ ⟨rfl, rfl, rfl, rfl⟩
    cases (subs j).value m (s j) v
    · trivial
    · exact ⟨rfl, rfl, rfl, rfl⟩

theorem firstWritten_eq_none {S : Scope} {subs : (j : Fin S.length) → Denot S[j].2}
    (α : Written subs) : firstWritten α = none ↔ α = fun _ => none := by
  simp [firstWritten, List.find?_eq_none, funext_iff]

end Body

/-! ## Calls of one leaf, in the kernel -/

/-- The meanings of a flat module's leaves, in `Mode.fjfj`. -/
abbrev leafDen (O : Oracle) {T : Scope} (ch : (p : Fin T.length) → Module T[p].2) :
    (p : Fin T.length) → Denot T[p].2 :=
  fun p => (ch p).denot .fjfj O

theorem eval_callValueAs {T : Scope} (subs : (p : Fin T.length) → Denot T[p].2)
    (RT : Body.State subs) (p : Fin T.length) {I : Interface} (h : T[p].2 = I)
    (m : Fin I.values.length) {Γ : Ctx} (arg : Action T Γ I.values[m].arg) (ρ : Env Γ)
    (αT : Body.Written subs) (βT : Body.Called T) :
    Body.eval .fjfj subs RT (Action.callValueAs p h m arg) ρ αT βT =
      (Body.eval .fjfj subs RT arg ρ αT βT).bind fun r =>
        Body.eval .fjfj subs RT (Action.callValueAs p h m (.const r.1)) ρ r.2.1 r.2.2 := by
  subst h
  simp only [Action.callValueAs, Body.eval_callValue]
  rfl

theorem eval_callActionAs {T : Scope} (subs : (p : Fin T.length) → Denot T[p].2)
    (RT : Body.State subs) (p : Fin T.length) {I : Interface} (h : T[p].2 = I)
    (m : Fin I.actions.length) {Γ : Ctx} (arg : Action T Γ I.actions[m].arg) (ρ : Env Γ)
    (αT : Body.Written subs) (βT : Body.Called T) :
    Body.eval .fjfj subs RT (Action.callActionAs p h m arg) ρ αT βT =
      (Body.eval .fjfj subs RT arg ρ αT βT).bind fun r =>
        Body.eval .fjfj subs RT (Action.callActionAs p h m (.const r.1)) ρ r.2.1 r.2.2 := by
  subst h
  simp only [Action.callActionAs, Body.eval_callAction]
  rfl

theorem kleaf_value {T : Scope} {ch : (p : Fin T.length) → Module T[p].2} {O : Oracle}
    (RT : Body.State (leafDen O ch)) (p : Fin T.length) {I : Interface} (h : T[p].2 = I)
    (M : Module I) (hM : (⟨_, ch p⟩ : SomeModule) = ⟨I, M⟩) (s : M.State O) (hs : HEq (RT p) s)
    (m : Fin I.values.length) (v : I.values[m].arg.denote) {Γ : Ctx} (ρ : Env Γ)
    (αT : Body.Written (leafDen O ch)) (βT : Body.Called T) :
    Agree (fun (r : I.values[m].ret.denote) rT => r = rT.1 ∧ rT.2.1 = αT)
      ((M.denot .fjfj O).value m s v)
      (Body.eval .fjfj (leafDen O ch) RT (Action.callValueAs p h m (.const v)) ρ αT βT) := by
  obtain ⟨rfl, h2⟩ := Sigma.mk.inj hM
  cases h2; cases hs
  simp only [Action.callValueAs, Body.eval_callValue]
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
  obtain ⟨rfl, h2⟩ := Sigma.mk.inj hM
  cases h2; cases hs
  rw [Action.callActionAs, Body.eval_callAction]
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
  obtain ⟨x, hx⟩ := Option.isSome_iff_exists.mp hp
  simp [Action.callActionAs, Body.eval, hx]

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
  obtain ⟨rfl, h2⟩ := Sigma.mk.inj hM
  cases h2
  exact fun _ _ => hok _ _ _

theorem ktokenCall_blocked {T : Scope} {ch : (p : Fin T.length) → Module T[p].2} {O : Oracle}
    (RT : Body.State (leafDen O ch)) (I : Interface) (tok : Nat)
    (htok : tok < T.length) (hM : (⟨_, ch ⟨tok, htok⟩⟩ : SomeModule) = ⟨_, Module.token I⟩)
    (m : Fin I.actions.length) {Γ : Ctx} (ρ : Env Γ) (αT : Body.Written (leafDen O ch))
    (βT : Body.Called T) (hin : (αT ⟨tok, htok⟩).isSome) :
    ∃ f, Body.eval .fjfj (leafDen O ch) RT (CallTr.tokenCall T I tok m (Γ := Γ)) ρ αT βT =
      .error f := by
  have hI : T[tok].2 = tokenIface I := congrArg Sigma.fst hM
  obtain ⟨x, hx⟩ := Option.isSome_iff_exists.mp hin
  rw [CallTr.tokenCall, dite_eq_left htok, dite_eq_left hI]
  simp [Body.eval, hx]

theorem ktokenCall_ok {T : Scope} {ch : (p : Fin T.length) → Module T[p].2} {O : Oracle}
    (RT : Body.State (leafDen O ch)) (I : Interface) (tok : Nat)
    (htok : tok < T.length) (hM : (⟨_, ch ⟨tok, htok⟩⟩ : SomeModule) = ⟨_, Module.token I⟩)
    (m : Fin I.actions.length) {Γ : Ctx} (ρ : Env Γ) (αT : Body.Written (leafDen O ch))
    (βT : Body.Called T) (hin : αT ⟨tok, htok⟩ = none) :
    ∃ s', Body.eval .fjfj (leafDen O ch) RT (CallTr.tokenCall T I tok m (Γ := Γ)) ρ αT βT =
      .ok (0#0, updateAt αT ⟨tok, htok⟩ (some s'), βT) := by
  have hI : T[tok].2 = tokenIface I := congrArg Sigma.fst hM
  have hok := leaf_token_denot RT ⟨tok, htok⟩ (Module.token I) hM (token_denot_action O I)
  rw [CallTr.tokenCall, dite_eq_left htok, dite_eq_left hI]
  simp only [Body.eval, hin]
  split
  · rename_i heq
    cases (hok _ 0).choose_spec.symm.trans heq
  · exact ⟨_, rfl⟩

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

/-- `KPre` before anything is called. -/
theorem KPre.none {T S : Scope} {O : Oracle} {ch : (p : Fin T.length) → Module T[p].2}
    {children : (j : Fin S.length) → Module S[j].2} {o : Nat} {RT : Body.State (leafDen O ch)}
    {s : Body.State (childDen O children)}
    (hs : ∀ j, Module.StateAt O ch RT (children j) (o + Module.childStart children j) (s j)) :
    KPre ch children o RT s (fun _ => none) (fun _ => none) :=
  ⟨hs, fun j => by simp, fun _ _ _ _ => rfl⟩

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
      refine exists_congr fun p => and_congr_right fun hp => ?_
      rw [hframe p (inBlock_disjoint children o hj' p (inBlock_carrier children o j' p hp))]
  fresh j' hj' p hp := by
    have hne : j' ≠ j := by rintro rfl; simp at hj'
    rw [hframe p (inBlock_disjoint children o hne p hp)]
    exact hs.fresh j' ((updateAt_ne _ _ hne).symm.trans hj') p hp
  frame p hp := by
    rw [hframe p fun h => hp (inBlock_child children o j p h)]
    exact hs.frame p hp
  growT := hs.growT.trans hgrow
  grow j' hj' := by
    have := hs.grow j' hj'
    by_cases j' = j <;> grind only [= updateAt_ne]
  same := by
    have hα₀ : α₀ j = none := by have := hs.grow j; grind only
    obtain ⟨p, hp, hps⟩ := hcar
    have hpT : αT p = none := hs.fresh j hj p (inBlock_carrier children o j p hp)
    have hpT₀ : αT₀ p = none := by have := hs.growT p; grind only
    constructor <;> intro h
    · have := congrFun h j; simp_all
    · simp_all

/-- The kernel simulation for a node's code. -/
def KNodeSim {T : Scope} {ch : (p : Fin T.length) → Module T[p].2} {O : Oracle}
    (RT : Body.State (leafDen O ch)) : {I : Interface} → Module I → Prop
  | _, .reg _ => True
  | _, .mem _ => True
  | _, .extern _ _ _ => True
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
      simp only [Module.callTr, CallTr.inlined]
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
      simp only [Module.callTr, CallTr.inlined]
      rw [Body.eval_let]
      rfl
    | _ => cases hM
  · obtain ⟨hp, hMe⟩ := placed_leaf M hM o hpl
    have hI := congrArg Sigma.fst (hMe hp)
    simp only [callTr_leaf M hM, leafAt_action I o hp hI]
    exact eval_callActionAs subs RT ⟨o, hp⟩ hI m arg ρ αT βT

theorem Body.runAction_eq {S : Scope} (body : Body S) (subs : (j : Fin S.length) → Denot S[j].2)
    (m : Fin body.iface.actions.length) (s : State subs) (v : body.iface.actions[m].arg.denote) :
    runAction .fjfj body subs m s v =
      (eval .fjfj subs s (body.actions m) (.cons v .nil) (fun _ => none) []).map
        fun x => commit s x.2.1 := by
  simp only [runAction]
  cases eval .fjfj subs s (body.actions m) (.cons v .nil) (fun _ => none) [] with
  | error => rfl
  | ok x => obtain ⟨_, _, _⟩ := x; rfl

/-- A bound argument already evaluated. -/
private theorem eval_let_const {S : Scope} (subs : (j : Fin S.length) → Denot S[j].2)
    (s : Body.State subs) {Γ : Ctx} {σ τ : Ty} (x : String) (v : σ.denote)
    (b : Action S ((x, σ) :: Γ) τ) (ρ : Env Γ) (α : Body.Written subs) (β : Body.Called S) :
    Body.eval .fjfj subs s (.let_ x (.const v) b) ρ α β =
      Body.eval .fjfj subs s b (.cons v ρ) α β :=
  rfl

/-- `Body.eval_weakenTail` for a method body, whose only variable is its argument. -/
private theorem eval_weakenTail_cons {S : Scope} (subs : (j : Fin S.length) → Denot S[j].2)
    (s : Body.State subs) {Γ : Ctx} {b : String × Ty} {τ : Ty} (a : Action S [b] τ)
    (v : b.2.denote) (ρ : Env Γ) (α : Body.Written subs) (β : Body.Called S) :
    Body.eval (Γ := b :: Γ) .fjfj subs s a.weakenTail (.cons v ρ) α β =
      Body.eval .fjfj subs s a (.cons v .nil) α β :=
  Body.eval_weakenTail .fjfj subs s a (.cons v .nil) ρ α β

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
        (fun _ => none) βT (KPre.none hs)
      have hro := Body.eval_readOnly (leafDen O ch) RT
        ((body.values m).inline (Module.childTr T children o)) (.cons v .nil) (fun _ => none) βT
      have hind := Body.eval_readOnly_alpha (leafDen O ch) RT
        ((body.values m).inline (Module.childTr T children o)) (.cons v .nil) αT (fun _ => none) βT
      simp only [Module.callTr, CallTr.inlined, eval_let_const, eval_weakenTail_cons]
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
      -- the node's run, the inlined code's, and the latter read-only from no writes and from αT
      rcases X with _ | ⟨v', α', β'⟩ <;> rcases Y with _ | ⟨vT, αT', βT'⟩ <;>
        rcases Z with _ | ⟨vZ, αZ, βZ⟩ <;> rcases W with _ | ⟨vW, αW, βW⟩ <;>
        simp only [Agree, Body.KROrel] at hsim hro hind ⊢
      all_goals
        obtain ⟨hv, hstep⟩ := hsim
        have := hstep.same
        grind only [Body.firstWritten_eq_none]
    | _ => cases hM
  · obtain ⟨hp, hMe⟩ := placed_leaf M hM o hpl
    have hI := congrArg Sigma.fst (hMe hp)
    rw [callTr_leaf M hM, leafAt_value I o hp hI]
    exact kleaf_value RT ⟨o, hp⟩ hI M (hMe hp) s ((valAt_leaf M hM o s).mp hs _ rfl) m v ρ αT βT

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
      have hb := Module.childStart_add_le children
      obtain ⟨htok, htokM⟩ := hpl.2
      let tok : Fin T.length := ⟨o + Module.childTotal children, htok⟩
      have htokin : InBlock o (Module.node body children).size tok := by
        unfold InBlock; simp only [tok]; omega
      have hnone : αT tok = none := hfresh tok htokin
      obtain ⟨st, hst⟩ := ktokenCall_ok RT body.iface _ htok (htokM htok) m
        (Env.cons (b := ("arg", body.iface.actions[m].arg)) v ρ) αT βT hnone
      -- the children's blocks lie before the token, where αT is empty
      have hne : ∀ k (q : Fin T.length),
          InBlock (o + Module.childStart children k) (children k).size q → q ≠ tok := by
        rintro k q hq rfl; have := hb k; unfold InBlock at hq; simp only [tok] at hq; omega
      have hfr : ∀ k (q : Fin T.length),
          InBlock (o + Module.childStart children k) (children k).size q → αT q = none :=
        fun k q hq => hfresh q (by have := hb k; unfold InBlock at *; omega)
      have hpre : KPre ch children o RT s (fun _ => none) (updateAt αT tok (some st)) :=
        ⟨fun k => ValAt.frame (hs k) fun q h1 h2 => by
            show ((updateAt αT tok (some st)) q).getD (RT q) = RT q
            rw [updateAt_ne _ _ (hne k q ⟨h1, h2⟩), hfr k q ⟨h1, h2⟩]; rfl,
          fun k => by
            simp only [Option.isSome_none, Bool.false_eq_true, false_iff, not_exists, not_and]
            intro q hq
            have hin := inBlock_carrier children o k q hq
            simp [updateAt_ne _ _ (hne k q hin), hfr k q hin],
          fun k _ q hq => (updateAt_ne _ _ (hne k q hq)).trans (hfr k q hq)⟩
      have hsim := ihM o hpl.1 s hs (body.actions m) (.cons v .nil) (fun _ => none) []
        (updateAt αT tok (some st)) βT hpre
      simp only [Module.callTr, CallTr.inlined, eval_let_const, Body.eval_seq, hst, Except.bind,
        eval_weakenTail_cons]
      refine Agree.congr (Body.runAction_eq body (childDen O children) m s v) rfl
        (hsim.map_left fun a b ⟨_, hstep⟩ => ⟨hstep.state, fun q hq => ?_,
          Body.Grows.trans (fun q hq => updateAt_ne _ _ fun (h : q = tok) => hq (h ▸ hnone))
            hstep.growT,
          tok, by simp only [tok]; omega, ?_⟩)
      · rw [hstep.frame q fun h => hq (by unfold InBlock at h ⊢; omega)]
        exact updateAt_ne _ _ fun he => hq (he ▸ htokin)
      · rw [hstep.frame tok fun h => by unfold InBlock at h; simp only [tok] at h; omega,
          updateAt_same]
        rfl
    | _ => cases hM
  · obtain ⟨hp, hMe⟩ := placed_leaf M hM o hpl
    have hI := congrArg Sigma.fst (hMe hp)
    have hsz := size_leaf M hM
    rw [callTr_leaf M hM, leafAt_action I o hp hI]
    have hin : InBlock o M.size (⟨o, hp⟩ : Fin T.length) := by unfold InBlock; simp [hsz]
    have hnone := hfresh _ hin
    refine Agree.mono (kleaf_action RT ⟨o, hp⟩ hI M (hMe hp) s ((valAt_leaf M hM o s).mp hs _ rfl)
      m v ρ αT βT hnone) ?_
    rintro r rT ⟨h2, h3, h4⟩
    refine ⟨(valAt_leaf M hM o r).mpr fun q hq => ?_, fun q hq => h4 q ?_, fun q hq => ?_,
      ⟨o, hp⟩, by simp [hsz], h3⟩
    · obtain rfl : q = ⟨o, hp⟩ := Fin.ext hq
      exact h2
    · rintro rfl; exact hq hin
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
      obtain rfl : q = ⟨o + Module.childTotal children, htok⟩ := Fin.ext (by simp only; omega)
      obtain ⟨f, hf⟩ := ktokenCall_blocked RT body.iface _ htok (htokM htok) m
        (Env.cons (b := ("arg", body.iface.actions[m].arg)) v ρ) αT βT hq
      simp only [Module.callTr, CallTr.inlined, eval_let_const, Body.eval_seq, hf]
      exact ⟨f, rfl⟩
    | _ => cases hM
  · obtain ⟨hp, hMe⟩ := placed_leaf M hM o hpl
    have hI := congrArg Sigma.fst (hMe hp)
    have hsz := size_leaf M hM
    rw [callTr_leaf M hM, leafAt_action I o hp hI]
    obtain ⟨q, hqv, hq⟩ := hc
    obtain rfl : q = ⟨o, hp⟩ := Fin.ext (by rw [hsz] at hqv; simpa using hqv)
    exact kleaf_action_blocked (leafDen O ch) RT _ hI m v ρ αT βT hq

/-- Two runs in step from α and αT, then two more in step from where they
got to, are in step from α and αT. -/
private theorem Agree.kstep_bind {T S : Scope} {O : Oracle}
    {ch : (p : Fin T.length) → Module T[p].2}
    {children : (j : Fin S.length) → Module S[j].2} {o : Nat} {RT : Body.State (leafDen O ch)}
    {s : Body.State (childDen O children)} {α : Body.Written (childDen O children)}
    {αT : Body.Written (leafDen O ch)} {A B : Type}
    {x : Except Failure (A × Body.Written (childDen O children) × Body.Called S)}
    {y : Except Failure (A × Body.Written (leafDen O ch) × Body.Called T)}
    {f : A × Body.Written (childDen O children) × Body.Called S →
      Except Failure (B × Body.Written (childDen O children) × Body.Called S)}
    {g : A × Body.Written (leafDen O ch) × Body.Called T →
      Except Failure (B × Body.Written (leafDen O ch) × Body.Called T)}
    (h : Agree (fun r rT => r.1 = rT.1 ∧ KStep ch children o RT s α αT r.2.1 rT.2.1) x y)
    (hfg : ∀ r rT, r.1 = rT.1 → KStep ch children o RT s α αT r.2.1 rT.2.1 →
      Agree (fun q qT => q.1 = qT.1 ∧ KStep ch children o RT s r.2.1 rT.2.1 q.2.1 qT.2.1)
        (f r) (g rT)) :
    Agree (fun q qT => q.1 = qT.1 ∧ KStep ch children o RT s α αT q.2.1 qT.2.1)
      (x.bind f) (y.bind g) :=
  h.bind fun r rT ⟨hv, hs₁⟩ => (hfg r rT hv hs₁).mono fun _ _ ⟨h1, h2⟩ => ⟨h1, hs₁.trans h2⟩

/-- The kernel simulation holds for every module. -/
theorem knodeSim {T : Scope} {ch : (p : Fin T.length) → Module T[p].2} {O : Oracle}
    (RT : Body.State (leafDen O ch)) {I : Interface} (M : Module I) : KNodeSim RT M := by
  induction M with
  | reg r => trivial
  | mem m => trivial
  | extern e I args => trivial
  | @node S body children ih =>
    intro o hpl s hs Γ τ a
    induction a with
    | const v => intro ρ α β αT βT hpre; exact ⟨rfl, KStep.refl hpre⟩
    | var x => intro ρ α β αT βT hpre; exact ⟨rfl, KStep.refl hpre⟩
    | abort => intros; trivial
    | let_ x e b ihe ihb =>
      intro ρ α β αT βT hpre
      rw [Action.inline, Body.eval_let, Body.eval_let]
      refine (ihe ρ α β αT βT hpre).kstep_bind fun r rT hv hs₁ => ?_
      rw [hv]
      exact ihb _ _ _ _ _ hs₁.toKPre
    | seq a b iha ihb =>
      intro ρ α β αT βT hpre
      rw [Action.inline, Body.eval_seq, Body.eval_seq]
      exact (iha ρ α β αT βT hpre).kstep_bind fun _ _ _ hs₁ => ihb _ _ _ _ _ hs₁.toKPre
    | ite c t e ihc iht ihe =>
      intro ρ α β αT βT hpre
      rw [Action.inline, Body.eval_ite, Body.eval_ite]
      refine (ihc ρ α β αT βT hpre).kstep_bind fun r rT hv hs₁ => ?_
      rw [hv]
      split
      · exact iht _ _ _ _ _ hs₁.toKPre
      · exact ihe _ _ _ _ _ hs₁.toKPre
    | unop op a iha =>
      intro ρ α β αT βT hpre
      simp only [Action.inline]
      rw [Body.eval_unop, Body.eval_unop]
      exact Agree.map (iha ρ α β αT βT hpre) fun _ _ ⟨h1, h2⟩ => ⟨congrArg op.eval h1, h2⟩
    | binop op a b iha ihb =>
      intro ρ α β αT βT hpre
      rw [Action.inline, Body.eval_binop, Body.eval_binop]
      refine (iha ρ α β αT βT hpre).kstep_bind fun r rT hv hs₁ => ?_
      exact Agree.map (ihb _ _ _ _ _ hs₁.toKPre) fun _ _ ⟨h1, h2⟩ => ⟨by simp only [hv, h1], h2⟩
    | callValue j m arg iharg =>
      intro ρ α β αT βT hpre
      rw [Action.inline, Body.eval_callValue,
        keval_callTr_value (leafDen O ch) RT (children j) _ (hpl j)]
      refine Agree.bind (iharg ρ α β αT βT hpre) fun r rT ⟨hv, hs₁⟩ => ?_
      rw [hv]
      refine Agree.map_left ((Agree.mapError_left _).mpr
        (kstep_value RT (children j) (ih j) _ (hpl j) (s j) (hs j) m rT.1 ρ rT.2.1 rT.2.2))
        fun a b ⟨h1, h2⟩ => ⟨h1, ?_⟩
      show KStep ch children o RT s α αT r.2.1 b.2.1
      rw [h2]; exact hs₁
    | callAction j m arg iharg =>
      intro ρ α β αT βT hpre
      rw [Action.inline, Body.eval_callAction,
        keval_callTr_action (leafDen O ch) RT (children j) _ (hpl j)]
      refine Agree.bind (iharg ρ α β αT βT hpre) fun r rT ⟨hv, hs₁⟩ => ?_
      rw [hv]
      by_cases hj : (r.2.1 j).isSome
      · -- a second action call on child j fails, and so does the one on its carrier
        rw [ite_eq_left hj]
        obtain ⟨f, hf⟩ := kstep_blocked RT (children j) _ (hpl j) m rT.1 ρ rT.2.1 rT.2.2
          ((hs₁.called j).mp hj)
        rw [hf]; trivial
      · rw [ite_eq_right hj]
        have hjn : r.2.1 j = none := by simpa using hj
        refine Agree.map_left ((Agree.mapError_left _).mpr
          (kstep_action RT (children j) (ih j) _ (hpl j) (s j) (hs j) m rT.1 ρ rT.2.1 rT.2.2
            (hs₁.fresh j hjn))) fun a b ⟨h1, h2, h3, h4⟩ => ?_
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
  | _, .extern _ _ _, _ => True
  | _, .node _ children, o => ∀ j, Placed ch (children j) (o + Module.childStart children j)

theorem kidsPlaced_of_placed {T : Scope} {ch : (p : Fin T.length) → Module T[p].2}
    {I : Interface} (M : Module I) (o : Nat) (h : Placed ch M o) : KidsPlaced ch M o := by
  cases M with
  | node body children => exact h.1
  | _ => trivial

/-! ## The kernel meaning of a flattened module -/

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
  KPre.none (stateAt_flatState₀ O body children s)

/-- A value method of the flattening is the module's. -/
theorem Module.flatten_denot_value {I : Interface} (M : Module I) (O : Oracle)
    (m : Fin I.values.length) (s : M.State O) (v : I.values[m].arg.denote) :
    Agree Eq ((M.flatten.denot .fjfj O).value m (M.flatState O s) v)
      ((M.denot .fjfj O).value m s v) := by
  cases M with
  | reg r => exact Agree.refl _
  | mem mm => exact Agree.refl _
  | extern e I args => exact Agree.refl _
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
    -- both fail, or both succeed and write, or neither writes
    rcases X with _ | ⟨v', α', β'⟩ <;> rcases Y with _ | ⟨vT, αT', βT'⟩ <;>
      simp only [Agree] at hsim ⊢
    obtain ⟨hv, hstep⟩ := hsim
    have := hstep.same
    grind only [Body.firstWritten_eq_none]

/-- An action method of the flattening is the module's. -/
theorem Module.flatten_denot_action {I : Interface} (M : Module I) (O : Oracle)
    (m : Fin I.actions.length) (s : M.State O) (v : I.actions[m].arg.denote) :
    Agree (fun s₁ s₂ => s₁ = M.flatState O s₂)
      ((M.flatten.denot .fjfj O).action m (M.flatState O s) v)
      ((M.denot .fjfj O).action m s v) := by
  cases M with
  | reg r => exact Agree.mono (Agree.refl _) fun _ _ h => h
  | mem mm => exact Agree.mono (Agree.refl _) fun _ _ h => h
  | extern e I args => exact Agree.mono (Agree.refl _) fun _ _ h => h
  | @node S body children =>
    have hsim := knodeSim ((Module.node body children).flatState O s) (.node body children) 0
      (placed_children₀ children) s (stateAt_flatState₀ O body children s) (body.actions m)
      (.cons v .nil) (fun _ => none) [] (fun _ => none) [] (kpre_root O body children s)
    refine Agree.congr (Body.runAction_eq (flatBody body children) _ m _ v)
      (Body.runAction_eq body (childDen O children) m s v) ?_
    refine Agree.swap_map hsim ?_
    rintro a b ⟨-, hstep⟩
    exact Module.eq_flatState O body children _ _ fun j => by
      have := hstep.state j; rw [Nat.zero_add] at this; exact this

/-- The flattening starts where the module does. -/
theorem Module.flatten_denot_init {I : Interface} (M : Module I) (O : Oracle) :
    (M.flatten.denot .fjfj O).init = M.flatState O (M.denot .fjfj O).init := by
  rw [denot_init, denot_init]
  cases M with
  | reg r => rfl
  | mem m => rfl
  | extern e I args => rfl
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
  | extern e I args => rfl
  | node body children =>
    exact eq_flatState O body children _ _ fun j => StateAt.reset cs rs (children j) _
      (placed_children children j) _ (s j) (stateAt_flatState O body children s j)

/-! ## Externs of the design only

The rules of the flattening are the module's as soon as the externs the
module has, rather than every extern of the oracle, have no rules of their
own; a module without externs needs nothing of the oracle. -/

/-- An extern of a child is an extern of its parent. -/
theorem Module.mem_externs_child {S : Scope} {body : Body S}
    {children : (j : Fin S.length) → Module S[j].2} (j : Fin S.length) {p : List String}
    {e : String} {J : Interface} {args : ExternArgs} (h : (p, e, J, args) ∈ (children j).externs) :
    (S[j].1 :: p, e, J, args) ∈ (Module.node body children).externs := by
  simp only [Module.externs, List.mem_flatMap, List.mem_finRange, true_and, List.mem_map]
  exact ⟨j, (p, e, J, args), h, rfl⟩

/-- `krulesSim`, assuming only that the subtree's externs have no rules. -/
theorem krulesSim_of {T : Scope} {ch : (p : Fin T.length) → Module T[p].2} {O : Oracle}
    {I : Interface} (M : Module I)
    (hO : ∀ q e J args, (q, e, J, args) ∈ M.externs → (O.denot e J args).rules = []) (o : Nat)
    (p : List String) (hpl : KidsPlaced ch M o) :
    Forall₂ (KRuleRel (ch := ch) M o p) (M.flatRules T p o) (M.denot .fjfj O).rules := by
  induction M generalizing o p with
  | reg r => exact .nil
  | mem m => exact .nil
  | extern e I args =>
    show Forall₂ _ [] (O.denot e I args).rules
    rw [hO [] e I args (by simp [Module.externs])]; exact .nil
  | @node S body children ih =>
    have hsz := Module.size_node body children
    show Forall₂ _ (_ ++ _)
      (body.rules.map (fun r => (r.name, Body.runRule .fjfj (childDen O children) r)) ++
        Body.liftedRules (childDen O children))
    refine Forall₂.append (Forall₂.map_of body.rules fun r _ => ⟨rfl, fun RT s hs => ?_⟩) ?_
    · -- one of the node's own rules
      refine Agree.congr (Body.runRule_eq _ _ _) (Body.runRule_eq (childDen O children) r s) ?_
      refine Agree.swap_map (knodeSim RT (.node body children) o hpl s hs r.body .nil
        (fun _ => none) [] (fun _ => none) [] (KPre.none hs)) fun a b ⟨_, hstep⟩ =>
          ⟨hstep.state, fun q hq => ?_⟩
      show (b.2.1 q).getD (RT q) = RT q
      rw [hstep.frame q fun h => hq (by unfold InBlock at h ⊢; omega)]
      rfl
    · -- the children's rules, lifted
      refine Forall₂.flatMap_of _ fun j _ => Forall₂.map_right ((ih j
        (fun q e J args h => hO _ e J args (Module.mem_externs_child j h)) _ (p ++ [S[j].1])
        (kidsPlaced_of_placed _ _ (hpl j))).mono fun rT r ⟨hn, hr⟩ =>
          ⟨hn.trans (intercalate_dot p _ _).symm, fun RT s hs => ?_⟩)
      refine Agree.congr rfl (Body.liftRule_eq (childDen O children) j r.2 s) ?_
      refine Agree.map_right (hr RT (s j) (hs j)) fun RT' sj ⟨hst, hfr⟩ => ⟨fun j' => ?_,
        fun q hq => hfr q fun h => hq (by
          have := Module.childStart_add_le children j; unfold InBlock at h ⊢; omega)⟩
      show Module.StateAt O ch RT' (children j') _
        (updateAt (β := fun k => (children k).State O) s j sj j')
      by_cases hj : j' = j
      · subst hj
        exact (congrArg (fun x => Module.StateAt O ch RT' (children j') _ x)
          (updateAt_same (β := fun k => (children k).State O) s j' sj)).mpr hst
      · refine (congrArg (fun x => Module.StateAt O ch RT' (children j') _ x)
          (updateAt_ne (β := fun k => (children k).State O) s sj hj)).mpr ?_
        exact ValAt.frame (hs j') fun q h1 h2 => hfr q (inBlock_disjoint children o hj q ⟨h1, h2⟩)

/-- `Module.leaves_rules_nil`, assuming only that the tree's externs have no
rules. -/
theorem Module.leaves_rules_nil_of {O : Oracle} {I : Interface} (M : Module I)
    (hO : ∀ q e J args, (q, e, J, args) ∈ M.externs → (O.denot e J args).rules = []) :
    ∀ x ∈ M.leaves, (x.2.denot .fjfj O).rules = [] := by
  induction M with
  | node body children ih =>
    simp only [leaves, List.mem_append, List.mem_flatMap, List.mem_finRange, true_and,
      List.mem_singleton]
    rintro x (⟨j, hx⟩ | rfl)
    · exact ih j (fun q e J args h => hO _ e J args (Module.mem_externs_child j h)) x hx
    · rfl
  | extern e I args =>
    intro x hx; simp only [leaves, List.mem_singleton] at hx; subst hx
    exact hO [] e I args (by simp [Module.externs])
  | _ => intro x hx; simp only [leaves, List.mem_singleton] at hx; subst hx; rfl

/-- The flattening of a node has no lifted rules (its leaves have none),
assuming only that the node's externs have no rules. -/
theorem flat_liftedRules_nil_of {O : Oracle} {S : Scope} {body : Body S}
    {children : (j : Fin S.length) → Module S[j].2}
    (hO : ∀ q e J args, (q, e, J, args) ∈ (Module.node body children).externs →
      (O.denot e J args).rules = []) :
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
    (fun q e J args h => hO _ e J args (Module.mem_externs_child j h)) _ hj
  rw [← hx] at h
  show List.map _ ((flatChildren children k).denot .fjfj O).rules = []
  rw [h]; rfl

/-- `Module.flatten_denot_rules`, assuming only that the module's externs
have no rules. -/
theorem Module.flatten_denot_rules_of {O : Oracle} {I : Interface} (M : Module I)
    (hO : ∀ q e J args, (q, e, J, args) ∈ M.externs → (O.denot e J args).rules = []) :
    Forall₂ (fun r₁ r₂ => r₁.1 = r₂.1 ∧
        ∀ s, Agree (fun s₁ s₂ => s₁ = M.flatState O s₂) (r₁.2 (M.flatState O s)) (r₂.2 s))
      (M.flatten.denot .fjfj O).rules (M.denot .fjfj O).rules := by
  cases M with
  | reg r => exact .nil
  | mem m => exact .nil
  | extern e I args =>
    show Forall₂ _ (O.denot e I args).rules (O.denot e I args).rules
    rw [hO [] e I args (by simp [Module.externs])]; exact .nil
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
    exact Module.eq_flatState O body children _ _ fun j => by
      have := hst j; rw [Nat.zero_add] at this; exact this

/-! ## Oracles whose externs have no rules -/

/-- The rules of a subtree, in the flat module and in the kernel. -/
theorem krulesSim {T : Scope} {ch : (p : Fin T.length) → Module T[p].2} {O : Oracle}
    (hO : ∀ e I args, (O.denot e I args).rules = []) {I : Interface} (M : Module I) (o : Nat)
    (p : List String) (hpl : KidsPlaced ch M o) :
    Forall₂ (KRuleRel (ch := ch) M o p) (M.flatRules T p o) (M.denot .fjfj O).rules :=
  krulesSim_of M (fun _ e J args _ => hO e J args) o p hpl

theorem Module.leaves_rules_nil {O : Oracle} (hO : ∀ e I args, (O.denot e I args).rules = [])
    {I : Interface} (M : Module I) : ∀ x ∈ M.leaves, (x.2.denot .fjfj O).rules = [] :=
  M.leaves_rules_nil_of fun _ e J args _ => hO e J args

/-- The rules of the flattening are the module's, in the same order, with
the same names and the same effects. The externs' own rules (an oracle's)
are not among the module's rules but are the flat module's last ones, so
they are assumed away. -/
theorem Module.flatten_denot_rules {O : Oracle} (hO : ∀ e I args, (O.denot e I args).rules = [])
    {I : Interface} (M : Module I) :
    Forall₂ (fun r₁ r₂ => r₁.1 = r₂.1 ∧
        ∀ s, Agree (fun s₁ s₂ => s₁ = M.flatState O s₂) (r₁.2 (M.flatState O s)) (r₂.2 s))
      (M.flatten.denot .fjfj O).rules (M.denot .fjfj O).rules :=
  M.flatten_denot_rules_of fun _ e J args _ => hO e J args

end Tuna
