-- SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
-- SPDX-License-Identifier: Apache-2.0

module

public import Tuna.Proofs.Flat
public import Tuna.Proofs.Semantics

/-!
# Flattening preserves the cycle semantics

The proof that a tick of a module's flattening is a tick of the module
(`Module.flatten_tick`), by lemmas that follow the definitions:

- with one constructor of `Body.cycleEval` at a time (`Body.cycleEval_let`,
  …) and that it only adds to α (`Body.cycleEval_alpha_prefix`), from
  `Tuna.Proofs.Semantics`: that a method body under the caller's variables
  means what it means alone (`Body.cycleEval_weakenTail`), and that
  `Action.readOnly` does what the code does when it makes no action call
  and fails otherwise (`Body.cycleEval_readOnly`,
  `Body.cycleEval_readOnly_alpha`);
- one call of a leaf at its place, and of a token (`leaf_value`,
  `leaf_action`, `tokenCall_ok`), moved along equal leaves with `subst`;
- the simulation of a node's code by its inlining (`nodeSim`, by induction
  on the tree and then on the code), kept by `Step`: the flat log holds the
  node's children's logs, α and the flat α agree on who was called, and
  only the children's blocks change; one call of a child at a time
  (`step_value`, `step_action`, `step_blocked`);
- schedules: a subtree's schedule and the items standing for it
  (`schedSim`, `rule_item`, `inst_sub`), then the top node's with the
  environment's calls (`topSched`);
- the commit (`StateAt.commit`), and the assembly (`Module.flatten_tick`).

Everything is in `Mode.fjfj`. In `Mode.strict` the theorem is false: an
inlined method body shares its caller's β, so two calls of one value
method of a child (or of two methods reading one register) fail there
and not in the tree.
-/

@[expose] public section

namespace Tuna

/-! ## Inlined method bodies, in the cycle semantics -/

namespace Body

/-! ### Environments of inlined method bodies -/

theorem _root_.Tuna.Env.lookup_weakenTail {Γ : Ctx} : {Δ : Ctx} → {τ : Ty} → (ρ₁ : Env Δ) →
    (ρ₂ : Env Γ) → (x : Var Δ τ) → (ρ₁.append ρ₂).lookup x.weakenTail = ρ₁.lookup x
  | _, _, .cons _ _, _, .here => rfl
  | _, _, .cons _ ρ₁, ρ₂, .there x => Env.lookup_weakenTail ρ₁ ρ₂ x

/-- `Env.append` of a `cons`, read backwards, for rewriting under a binder. -/
private theorem Env.cons_append {Γ Δ : Ctx} {b : String × Ty} (v : b.2.denote) (ρ₁ : Env Δ)
    (ρ₂ : Env Γ) : Env.cons v (ρ₁.append ρ₂) = (Env.cons v ρ₁).append ρ₂ := rfl

/-- An argument bound before the caller's variables, as `Env.append`. -/
private theorem _root_.Tuna.Env.cons_eq_append {Γ : Ctx} {b : String × Ty} (v : b.2.denote)
    (ρ : Env Γ) : Env.cons v ρ = ((Env.cons v .nil).append ρ : Env (b :: Γ)) := rfl

/-- A method body under the caller's variables means what it means alone. -/
theorem cycleEval_weakenTail {S : Scope} {O : Oracle}
    {children : (j : Fin S.length) → Module S[j].2}
    (mode : Mode) (inv : (j : Fin S.length) → Invoker O (children j)) (R : ChildState O children)
    (L : ChildLog children) {Γ Δ : Ctx} {τ : Ty} (a : Action S Δ τ) :
    ∀ (ρ₁ : Env Δ) (ρ₂ : Env Γ) (ℓ : ChildLog children) (α : List (Fin S.length))
      (β : List (Fin S.length × Nat)),
      cycleEval mode inv R L (a.weakenTail (Γ := Γ)) (ρ₁.append ρ₂) ℓ α β =
        cycleEval mode inv R L a ρ₁ ℓ α β := by
  induction a <;> intro ρ₁ ρ₂ ℓ α β <;>
    simp_all [Action.weakenTail, cycleEval, Env.lookup_weakenTail, Env.cons_append]

/-! ### Read-only code -/

/-- How a run of `readOnly a` relates to one of `a` from α: the same
result if `a` made no action call, and a failure otherwise. -/
def ROrel {ε X A : Type} (α : List A) (get : X → List A) : Except ε X → Except ε X → Prop
  | .ok r, .ok r' => r = r' ∧ get r = α
  | .error _, .ok r' => get r' ≠ α
  | .error _, .error _ => True
  | .ok _, .error _ => False

theorem ROrel.bind {ε X Y A : Type} {α : List A} {get : X → List A} {get' : Y → List A}
    {x y : Except ε X} (h : ROrel α get x y) (hy : ∀ r, y = .ok r → ∃ e, get r = e ++ α)
    {f g : X → Except ε Y} (hfg : ∀ r, get r = α → ROrel α get' (f r) (g r))
    (hg : ∀ r r', g r = .ok r' → ∃ e, get' r' = e ++ get r) :
    ROrel α get' (x.bind f) (y.bind g) := by
  cases x with
  | error f₁ =>
    cases y with
    | error f₂ => trivial
    | ok r' =>
      simp only [ROrel] at h
      show ROrel α get' (.error f₁) (g r')
      cases hgr : g r' with
      | error => trivial
      | ok r'' =>
        obtain ⟨e₁, he₁⟩ := hy r' rfl
        obtain ⟨e₂, he₂⟩ := hg r' r'' hgr
        show get' r'' ≠ α
        rw [he₂, he₁]
        intro hc
        have := congrArg List.length hc
        simp only [List.length_append] at this
        have : e₁ = [] := List.eq_nil_of_length_eq_zero (by omega)
        subst this
        exact h (by simp [he₁])
  | ok r =>
    cases y with
    | error => cases h
    | ok r' =>
      obtain ⟨rfl, h⟩ := h
      exact hfg _ h

theorem ROrel.map {ε X Y A : Type} {α : List A} {get : X → List A} {get' : Y → List A}
    {x y : Except ε X} (h : ROrel α get x y) {f : X → Y} (hf : ∀ r, get' (f r) = get r) :
    ROrel α get' (x.map f) (y.map f) := by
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

theorem ROrel.error_left {ε X A : Type} {α : List A} {get : X → List A} {f : ε}
    {y : Except ε X} (h : ∀ r, y = .ok r → get r ≠ α) : ROrel α get (.error f) y := by
  cases y with
  | error => trivial
  | ok r => exact h r rfl

theorem ROrel.refl {ε X A : Type} {α : List A} {get : X → List A} (x : Except ε X)
    (h : ∀ r, x = .ok r → get r = α) : ROrel α get x x := by
  cases x
  · trivial
  · exact ⟨rfl, h _ rfl⟩

/-- `readOnly a` does what `a` does if `a` makes no action call, and fails
otherwise. -/
theorem cycleEval_readOnly {S : Scope} {O : Oracle}
    {children : (j : Fin S.length) → Module S[j].2}
    (inv : (j : Fin S.length) → Invoker O (children j)) (R : ChildState O children)
    (L : ChildLog children) {Γ : Ctx} {τ : Ty} (a : Action S Γ τ) :
    ∀ (ρ : Env Γ) (ℓ : ChildLog children) (α : List (Fin S.length)) (β : List (Fin S.length × Nat)),
      ROrel α (·.2.2.1) (cycleEval .fjfj inv R L a.readOnly ρ ℓ α β)
        (cycleEval .fjfj inv R L a ρ ℓ α β) := by
  induction a with
  | const v => intros; exact ⟨rfl, rfl⟩
  | var x => intros; exact ⟨rfl, rfl⟩
  | abort => intros; trivial
  | let_ x e body ihe ihb =>
    intro ρ ℓ α β
    simp only [Action.readOnly]
    rw [cycleEval_let, cycleEval_let]
    refine ROrel.bind (ihe ρ ℓ α β) (cycleEval_alpha_prefix _ _ _ _ _ _ _ _ _) (fun r hr => ?_)
      (fun r r' h => cycleEval_alpha_prefix _ _ _ _ _ _ _ _ _ _ h)
    have := ihb (.cons r.1 ρ) r.2.1 r.2.2.1 r.2.2.2
    rw [hr] at this ⊢
    exact this
  | seq a b iha ihb =>
    intro ρ ℓ α β
    simp only [Action.readOnly]
    rw [cycleEval_seq, cycleEval_seq]
    refine ROrel.bind (iha ρ ℓ α β) (cycleEval_alpha_prefix _ _ _ _ _ _ _ _ _) (fun r hr => ?_)
      (fun r r' h => cycleEval_alpha_prefix _ _ _ _ _ _ _ _ _ _ h)
    have := ihb ρ r.2.1 r.2.2.1 r.2.2.2
    rw [hr] at this ⊢
    exact this
  | ite c t e ihc iht ihe =>
    intro ρ ℓ α β
    simp only [Action.readOnly]
    rw [cycleEval_ite, cycleEval_ite]
    refine ROrel.bind (ihc ρ ℓ α β) (cycleEval_alpha_prefix _ _ _ _ _ _ _ _ _) (fun r hr => ?_)
      (fun r r' h => ?_)
    · split
      · have := iht ρ r.2.1 r.2.2.1 r.2.2.2; rw [hr] at this ⊢; exact this
      · have := ihe ρ r.2.1 r.2.2.1 r.2.2.2; rw [hr] at this ⊢; exact this
    · split at h
      · exact cycleEval_alpha_prefix _ _ _ _ _ _ _ _ _ _ h
      · exact cycleEval_alpha_prefix _ _ _ _ _ _ _ _ _ _ h
  | unop op a ih =>
    intro ρ ℓ α β
    simp only [Action.readOnly]
    rw [cycleEval_unop, cycleEval_unop]
    apply ROrel.map (ih ρ ℓ α β); intro; rfl
  | binop op a b iha ihb =>
    intro ρ ℓ α β
    simp only [Action.readOnly]
    rw [cycleEval_binop, cycleEval_binop]
    refine ROrel.bind (iha ρ ℓ α β) (cycleEval_alpha_prefix _ _ _ _ _ _ _ _ _) (fun r hr => ?_)
      (fun r r' h => ?_)
    · have := ihb ρ r.2.1 r.2.2.1 r.2.2.2
      rw [hr] at this ⊢
      apply ROrel.map this; intro; rfl
    · rw [Except.map_eq_ok] at h
      obtain ⟨r₂, h₂, rfl⟩ := h
      obtain ⟨e, he⟩ := cycleEval_alpha_prefix _ _ _ _ _ _ _ _ _ _ h₂
      exact ⟨e, he⟩
  | callValue j m arg ih =>
    intro ρ ℓ α β
    simp only [Action.readOnly]
    rw [cycleEval_callValue, cycleEval_callValue]
    refine ROrel.bind (ih ρ ℓ α β) (cycleEval_alpha_prefix _ _ _ _ _ _ _ _ _) (fun r hr => ?_)
      (fun r r' h => ?_)
    · exact ROrel.refl _ fun r' h => by
        rw [Except.map_eq_ok] at h; obtain ⟨_, _, rfl⟩ := h; exact hr
    · rw [Except.map_eq_ok] at h; obtain ⟨_, _, rfl⟩ := h; exact ⟨[], rfl⟩
  | callAction j m arg ih =>
    intro ρ ℓ α β
    simp only [Action.readOnly]
    rw [cycleEval_callAction]
    refine ROrel.error_left fun r hr => ?_
    rw [Except.bind_eq_ok] at hr
    obtain ⟨r₁, h₁, h₂⟩ := hr
    obtain ⟨e, he⟩ := cycleEval_alpha_prefix _ _ _ _ _ _ _ _ _ _ h₁
    split at h₂
    · cases h₂
    · rw [Except.map_eq_ok] at h₂
      obtain ⟨_, _, rfl⟩ := h₂
      simp only [he]
      intro hc
      have := congrArg List.length hc
      simp at this
      omega

/-- A run of `readOnly a` from α is its run from `[]` with α put back. -/
private theorem cycleEval_readOnly_nil {S : Scope} {O : Oracle}
    {children : (j : Fin S.length) → Module S[j].2}
    (inv : (j : Fin S.length) → Invoker O (children j)) (R : ChildState O children)
    (L : ChildLog children) {Γ : Ctx} {τ : Ty} (a : Action S Γ τ) :
    ∀ (ρ : Env Γ) (ℓ : ChildLog children) (α : List (Fin S.length))
      (β : List (Fin S.length × Nat)),
      cycleEval .fjfj inv R L a.readOnly ρ ℓ α β =
        (cycleEval .fjfj inv R L a.readOnly ρ ℓ [] β).map fun r => (r.1, r.2.1, α, r.2.2.2) := by
  induction a <;> intro ρ ℓ α β
  all_goals grind [Action.readOnly, cycleEval, Except.map]

/-- `readOnly a` does not look at α. -/
theorem cycleEval_readOnly_alpha {S : Scope} {O : Oracle}
    {children : (j : Fin S.length) → Module S[j].2}
    (inv : (j : Fin S.length) → Invoker O (children j)) (R : ChildState O children)
    (L : ChildLog children) {Γ : Ctx} {τ : Ty} (a : Action S Γ τ) :
    ∀ (ρ : Env Γ) (ℓ : ChildLog children) (α α' : List (Fin S.length))
      (β : List (Fin S.length × Nat)),
      Agree (fun r r' => r.1 = r'.1 ∧ r.2.1 = r'.2.1 ∧ r.2.2.1 = α ∧ r'.2.2.1 = α' ∧
          r.2.2.2 = r'.2.2.2)
        (cycleEval .fjfj inv R L a.readOnly ρ ℓ α β)
        (cycleEval .fjfj inv R L a.readOnly ρ ℓ α' β) := by
  intro ρ ℓ α α' β
  rw [cycleEval_readOnly_nil _ _ _ _ _ _ α, cycleEval_readOnly_nil _ _ _ _ _ _ α']
  cases cycleEval .fjfj inv R L a.readOnly ρ ℓ [] β <;> simp [Agree, Except.map]

end Body

/-! ## Calls of the flat module's leaves -/

/-- The invokers of a flat module's leaves, in `Mode.fjfj`. -/
abbrev leafInv (O : Oracle) {T : Scope} (ch : (p : Fin T.length) → Module T[p].2) :
    (p : Fin T.length) → Invoker O (ch p) :=
  fun p => Module.invoker .fjfj O T[p].1 (ch p)

/-- An instance's invoker does not depend on its name, except for how
failures are told. -/
theorem invoker_value_name {O : Oracle} {I : Interface} (M : Module I) (n n' : String)
    (m : Fin I.values.length) (v : I.values[m].arg.denote) (s : M.State O) (L l : M.Log) :
    Agree Eq ((Module.invoker .fjfj O n M).value m v s L l)
      ((Module.invoker .fjfj O n' M).value m v s L l) := by
  cases M <;> (try obtain ⟨_ | _ | k, hk⟩ := m) <;>
    simp only [Module.invoker, Module.regInvoker, Module.memInvoker, Module.externInvoker,
      RegLog.read0, RegLog.read1, MemLog.read0, MemLog.read1] <;> repeat' split
  all_goals first | trivial | exact rfl | simp [Reg.iface, Mem.iface] at hk

theorem invoker_action_name {O : Oracle} {I : Interface} (M : Module I) (n n' : String)
    (m : Fin I.actions.length) (v : I.actions[m].arg.denote) (s : M.State O) (L l : M.Log) :
    Agree Eq ((Module.invoker .fjfj O n M).action m v s L l)
      ((Module.invoker .fjfj O n' M).action m v s L l) := by
  cases M <;> (try obtain ⟨_ | _ | k, hk⟩ := m) <;>
    simp only [Module.invoker, Module.regInvoker, Module.memInvoker, Module.externInvoker,
      RegLog.write0, RegLog.write1, MemLog.write0, MemLog.write1] <;> repeat' split
  all_goals first | trivial | exact rfl | simp [Reg.iface, Mem.iface] at hk

/-! ## A call of one leaf -/

/-- Arguments are evaluated before the call. -/
theorem cycleEval_callValueAs {T : Scope} {O : Oracle} {ch : (p : Fin T.length) → Module T[p].2}
    (inv : (p : Fin T.length) → Invoker O (ch p)) (RT : Body.ChildState O ch)
    (LT : Body.ChildLog ch)
    (p : Fin T.length) {I : Interface} (h : T[p].2 = I) (m : Fin I.values.length) {Γ : Ctx}
    (arg : Action T Γ I.values[m].arg) (ρ : Env Γ) (ℓT : Body.ChildLog ch)
    (αT : List (Fin T.length))
    (βT : List (Fin T.length × Nat)) :
    Body.cycleEval .fjfj inv RT LT (Action.callValueAs p h m arg) ρ ℓT αT βT =
      (Body.cycleEval .fjfj inv RT LT arg ρ ℓT αT βT).bind fun r =>
        Body.cycleEval .fjfj inv RT LT (Action.callValueAs p h m (.const r.1)) ρ r.2.1 r.2.2.1
          r.2.2.2 := by
  subst h
  simp only [Action.callValueAs, Body.cycleEval_callValue]
  rfl

theorem cycleEval_callActionAs {T : Scope} {O : Oracle} {ch : (p : Fin T.length) → Module T[p].2}
    (inv : (p : Fin T.length) → Invoker O (ch p)) (RT : Body.ChildState O ch)
    (LT : Body.ChildLog ch)
    (p : Fin T.length) {I : Interface} (h : T[p].2 = I) (m : Fin I.actions.length) {Γ : Ctx}
    (arg : Action T Γ I.actions[m].arg) (ρ : Env Γ) (ℓT : Body.ChildLog ch)
    (αT : List (Fin T.length))
    (βT : List (Fin T.length × Nat)) :
    Body.cycleEval .fjfj inv RT LT (Action.callActionAs p h m arg) ρ ℓT αT βT =
      (Body.cycleEval .fjfj inv RT LT arg ρ ℓT αT βT).bind fun r =>
        Body.cycleEval .fjfj inv RT LT (Action.callActionAs p h m (.const r.1)) ρ r.2.1 r.2.2.1
          r.2.2.2 := by
  subst h
  simp only [Action.callActionAs, Body.cycleEval_callAction]
  rfl

/-- A value call of a leaf of the flat module is the call of the leaf it
was in the tree. -/
theorem leaf_value {T : Scope} {ch : (p : Fin T.length) → Module T[p].2} {O : Oracle}
    (RT : Body.ChildState O ch) (LT : Body.ChildLog ch) (p : Fin T.length) {I : Interface}
    (h : T[p].2 = I) (M : Module I) (hM : (⟨_, ch p⟩ : SomeModule) = ⟨I, M⟩) (name : String)
    (s : M.State O) (hs : HEq (RT p) s) (L : M.Log) (hL : HEq (LT p) L) (m : Fin I.values.length)
    (v : I.values[m].arg.denote) {Γ : Ctx} (ρ : Env Γ) (ℓT : Body.ChildLog ch)
    (αT : List (Fin T.length)) (βT : List (Fin T.length × Nat)) (l : M.Log) (hl : HEq (ℓT p) l) :
    Agree (fun (r : M.Log × I.values[m].ret.denote) rT =>
        r.2 = rT.1 ∧ HEq (rT.2.1 p) r.1 ∧ (∀ q, q ≠ p → rT.2.1 q = ℓT q) ∧ rT.2.2.1 = αT)
      ((Module.invoker .fjfj O name M).value m v s L l)
      (Body.cycleEval .fjfj (leafInv O ch) RT LT (Action.callValueAs p h m (.const v)) ρ ℓT αT
        βT) := by
  obtain ⟨h1, h2⟩ := Sigma.mk.inj hM
  subst h1
  cases h2; cases hs; cases hL; cases hl
  simp only [Action.callValueAs, Body.cycleEval_callValue]
  refine Agree.map_right (invoker_value_name (ch p) name T[p].1 m v (RT p) (LT p) (ℓT p)) ?_
  rintro a b rfl
  exact ⟨rfl, by simp, fun q hq => updateAt_ne _ _ hq, rfl⟩

/-- An action call of a leaf of the flat module is the call of the leaf
it was in the tree, if the leaf has not been called. -/
theorem leaf_action {T : Scope} {ch : (p : Fin T.length) → Module T[p].2} {O : Oracle}
    (RT : Body.ChildState O ch) (LT : Body.ChildLog ch) (p : Fin T.length) {I : Interface}
    (h : T[p].2 = I) (M : Module I) (hM : (⟨_, ch p⟩ : SomeModule) = ⟨I, M⟩) (name : String)
    (s : M.State O) (hs : HEq (RT p) s) (L : M.Log) (hL : HEq (LT p) L) (m : Fin I.actions.length)
    (v : I.actions[m].arg.denote) {Γ : Ctx} (ρ : Env Γ) (ℓT : Body.ChildLog ch)
    (αT : List (Fin T.length)) (βT : List (Fin T.length × Nat)) (l : M.Log) (hl : HEq (ℓT p) l)
    (hp : p ∉ αT) :
    Agree (fun (r : M.Log) rT =>
        HEq (rT.2.1 p) r ∧ (∀ q, q ≠ p → rT.2.1 q = ℓT q) ∧ rT.2.2.1 = p :: αT)
      ((Module.invoker .fjfj O name M).action m v s L l)
      (Body.cycleEval .fjfj (leafInv O ch) RT LT (Action.callActionAs p h m (.const v)) ρ ℓT αT
        βT) := by
  obtain ⟨h1, h2⟩ := Sigma.mk.inj hM
  subst h1
  cases h2; cases hs; cases hL; cases hl
  simp only [Action.callActionAs, Body.cycleEval_callAction, Body.cycleEval, Except.bind, hp,
    ite_false]
  refine Agree.map_right (invoker_action_name (ch p) name T[p].1 m v (RT p) (LT p) (ℓT p)) ?_
  rintro a b rfl
  exact ⟨by simp, fun q hq => updateAt_ne _ _ hq, rfl⟩

/-- An action call of a leaf already called fails. -/
theorem leaf_action_blocked {T : Scope} {ch : (p : Fin T.length) → Module T[p].2} {O : Oracle}
    (inv : (p : Fin T.length) → Invoker O (ch p)) (RT : Body.ChildState O ch)
    (LT : Body.ChildLog ch)
    (p : Fin T.length) {I : Interface} (h : T[p].2 = I) (m : Fin I.actions.length)
    (v : I.actions[m].arg.denote) {Γ : Ctx} (ρ : Env Γ) (ℓT : Body.ChildLog ch)
    (αT : List (Fin T.length)) (βT : List (Fin T.length × Nat)) (hp : p ∈ αT) :
    ∃ f, Body.cycleEval .fjfj inv RT LT (Action.callActionAs p h m (.const v)) ρ ℓT αT βT =
      .error f := by
  subst h
  simp [Action.callActionAs, Body.cycleEval, hp]

/-! ## Tokens -/

theorem token_action_ok (O : Oracle) (I : Interface) (n : String)
    (m : Fin (tokenIface I).actions.length)
    (v : (tokenIface I).actions[m].arg.denote) (s : (Module.token I).State O)
    (L l : (Module.token I).Log) :
    (Module.invoker .fjfj O n (Module.token I)).action m v s L l = .ok l := by
  simp only [Module.token, Module.invoker, Body.cycleAction, tokenBody, Action.skip, Body.cycleEval]

theorem leaf_token_action {T : Scope} {ch : (p : Fin T.length) → Module T[p].2} {O : Oracle}
    (RT : Body.ChildState O ch) (LT : Body.ChildLog ch) (ℓT : Body.ChildLog ch) (p : Fin T.length)
    {J : Interface} (M : Module J) (hM : (⟨_, ch p⟩ : SomeModule) = ⟨J, M⟩)
    (hok : ∀ n m v s L l, ∃ l', (Module.invoker .fjfj O n M).action m v s L l = .ok l') :
    ∀ (m : Fin T[p].2.actions.length) v,
      ∃ l', (leafInv O ch p).action m v (RT p) (LT p) (ℓT p) = .ok l' := by
  obtain ⟨h1, h2⟩ := Sigma.mk.inj hM
  subst h1
  cases h2
  intro m v
  exact hok _ _ _ _ _ _

/-- The token call, when the token has been called already. -/
theorem tokenCall_blocked {T : Scope} {ch : (p : Fin T.length) → Module T[p].2} {O : Oracle}
    (RT : Body.ChildState O ch) (LT : Body.ChildLog ch) (I : Interface) (tok : Nat)
    (htok : tok < T.length) (hM : (⟨_, ch ⟨tok, htok⟩⟩ : SomeModule) = ⟨_, Module.token I⟩)
    (m : Fin I.actions.length) {Γ : Ctx} (ρ : Env Γ) (ℓT : Body.ChildLog ch)
    (αT : List (Fin T.length)) (βT : List (Fin T.length × Nat)) (hin : ⟨tok, htok⟩ ∈ αT) :
    ∃ f, Body.cycleEval .fjfj (leafInv O ch) RT LT (CallTr.tokenCall T I tok m (Γ := Γ)) ρ ℓT αT
      βT =
      .error f := by
  have hI : T[tok].2 = tokenIface I := congrArg Sigma.fst hM
  simp [CallTr.tokenCall, htok, hI, Body.cycleEval, hin]

/-- The token call, when the token has not been called yet. -/
theorem tokenCall_ok {T : Scope} {ch : (p : Fin T.length) → Module T[p].2} {O : Oracle}
    (RT : Body.ChildState O ch) (LT : Body.ChildLog ch) (I : Interface) (tok : Nat)
    (htok : tok < T.length) (hM : (⟨_, ch ⟨tok, htok⟩⟩ : SomeModule) = ⟨_, Module.token I⟩)
    (m : Fin I.actions.length) {Γ : Ctx} (ρ : Env Γ) (ℓT : Body.ChildLog ch)
    (αT : List (Fin T.length)) (βT : List (Fin T.length × Nat)) (hin : ⟨tok, htok⟩ ∉ αT) :
    ∃ l', Body.cycleEval .fjfj (leafInv O ch) RT LT (CallTr.tokenCall T I tok m (Γ := Γ)) ρ ℓT αT
      βT =
      .ok (0#0, updateAt ℓT ⟨tok, htok⟩ l', ⟨tok, htok⟩ :: αT, βT) := by
  have hI : T[tok].2 = tokenIface I := congrArg Sigma.fst hM
  have hok := leaf_token_action RT LT ℓT ⟨tok, htok⟩ (Module.token I) hM
    (fun n m v s L l => ⟨l, token_action_ok O I n m v s L l⟩)
  simp only [CallTr.tokenCall, htok, hI, dite_true, Body.cycleEval, hin, ite_false]
  obtain ⟨l', hl'⟩ := hok _ 0
  exact ⟨l', by rw [hl']⟩

/-! ## Blocks -/

/-- Whether position `p` is among the `len` positions from `lo`. -/
def InBlock {n : Nat} (lo len : Nat) (p : Fin n) : Prop := lo ≤ p.val ∧ p.val < lo + len

theorem inBlock_child {S : Scope} (children : (j : Fin S.length) → Module S[j].2) (o : Nat)
    (j : Fin S.length) {n : Nat} (q : Fin n)
    (h : InBlock (o + Module.childStart children j) (children j).size q) :
    InBlock o (Module.childTotal children) q := by
  have := Module.childStart_add_le children j
  unfold InBlock at *; omega

theorem inBlock_disjoint {S : Scope} (children : (j : Fin S.length) → Module S[j].2) (o : Nat)
    {j j' : Fin S.length} (hjj : j ≠ j') {n : Nat} (q : Fin n)
    (h : InBlock (o + Module.childStart children j) (children j).size q) :
    ¬ InBlock (o + Module.childStart children j') (children j').size q := by
  have := offset_disjoint (fun k => (children k).size) hjj
  simp only [Module.childStart] at *
  unfold InBlock at *; omega

theorem inBlock_carrier {S : Scope} (children : (j : Fin S.length) → Module S[j].2) (o : Nat)
    (j : Fin S.length) {n : Nat} (q : Fin n)
    (h : q.val = o + Module.childStart children j + (children j).size - 1) :
    InBlock (o + Module.childStart children j) (children j).size q := by
  have := Module.size_pos (children j)
  unfold InBlock; omega

theorem Body.firstCalled_eq_none {S : Scope} (α : List (Fin S.length)) :
    Body.firstCalled α = none ↔ α = [] := by
  cases α with
  | nil => simp [Body.firstCalled]
  | cons j α => simpa [Body.firstCalled, List.find?_eq_none] using ⟨j, by simp⟩

/-! ## How the flat evaluation follows the tree's -/

section Sim

/-- What holds of a node's evaluation and the flat module's at a point:
the flat log holds the node's log at the children's places, a child was
called by an action call (α) exactly when its carrier (the leaf itself,
or its token) was, and nothing in the block of a child not called was. -/
structure Pre {T S : Scope} (ch : (p : Fin T.length) → Module T[p].2)
    (children : (j : Fin S.length) → Module S[j].2) (o : Nat) (ℓ : Body.ChildLog children)
    (α : List (Fin S.length)) (ℓT : Body.ChildLog ch) (αT : List (Fin T.length)) : Prop where
  log : ∀ j, Module.LogAt ch ℓT (children j) (o + Module.childStart children j) (ℓ j)
  called : ∀ j, j ∈ α ↔ ∃ p ∈ αT, p.val = o + Module.childStart children j + (children j).size - 1
  fresh : ∀ j, j ∉ α → ∀ p ∈ αT, ¬ InBlock (o + Module.childStart children j) (children j).size p

/-- `Pre` after evaluating from a point where α was `α₀` and the flat log
and α were `ℓT₀` and `αT₀`: the flat module changed only the children's
blocks, both αs only grew, and one grew exactly when the other did. -/
structure Step {T S : Scope} (ch : (p : Fin T.length) → Module T[p].2)
    (children : (j : Fin S.length) → Module S[j].2) (o : Nat) (α₀ : List (Fin S.length))
    (ℓT₀ : Body.ChildLog ch) (αT₀ : List (Fin T.length)) (ℓ : Body.ChildLog children)
    (α : List (Fin S.length)) (ℓT : Body.ChildLog ch) (αT : List (Fin T.length)) : Prop
    extends Pre ch children o ℓ α ℓT αT where
  frameLog : ∀ p, ¬ InBlock o (Module.childTotal children) p → ℓT p = ℓT₀ p
  frameAlpha : ∃ δ, αT = δ ++ αT₀ ∧ ∀ p ∈ δ, InBlock o (Module.childTotal children) p
  grow : ∃ ε, α = ε ++ α₀
  same : α = α₀ ↔ αT = αT₀

theorem Step.refl {T S : Scope} {ch : (p : Fin T.length) → Module T[p].2}
    {children : (j : Fin S.length) → Module S[j].2} {o : Nat} {ℓ : Body.ChildLog children}
    {α : List (Fin S.length)} {ℓT : Body.ChildLog ch} {αT : List (Fin T.length)}
    (h : Pre ch children o ℓ α ℓT αT) : Step ch children o α ℓT αT ℓ α ℓT αT :=
  { h with frameLog := fun _ _ => rfl, frameAlpha := ⟨[], rfl, by simp⟩, grow := ⟨[], rfl⟩,
           same := by simp }

theorem Step.trans {T S : Scope} {ch : (p : Fin T.length) → Module T[p].2}
    {children : (j : Fin S.length) → Module S[j].2} {o : Nat} {α₀ : List (Fin S.length)}
    {ℓT₀ : Body.ChildLog ch} {αT₀ : List (Fin T.length)} {ℓ₁ : Body.ChildLog children}
    {α₁ : List (Fin S.length)} {ℓT₁ : Body.ChildLog ch} {αT₁ : List (Fin T.length)}
    {ℓ₂ : Body.ChildLog children} {α₂ : List (Fin S.length)} {ℓT₂ : Body.ChildLog ch}
    {αT₂ : List (Fin T.length)} (h₁ : Step ch children o α₀ ℓT₀ αT₀ ℓ₁ α₁ ℓT₁ αT₁)
    (h₂ : Step ch children o α₁ ℓT₁ αT₁ ℓ₂ α₂ ℓT₂ αT₂) :
    Step ch children o α₀ ℓT₀ αT₀ ℓ₂ α₂ ℓT₂ αT₂ where
  toPre := h₂.toPre
  frameLog p hp := (h₂.frameLog p hp).trans (h₁.frameLog p hp)
  frameAlpha := by
    obtain ⟨δ₁, rfl, hd1⟩ := h₁.frameAlpha
    obtain ⟨δ₂, rfl, hd2⟩ := h₂.frameAlpha
    exact ⟨δ₂ ++ δ₁, by simp, by grind⟩
  grow := by
    obtain ⟨ε₁, rfl⟩ := h₁.grow
    obtain ⟨ε₂, rfl⟩ := h₂.grow
    exact ⟨ε₂ ++ ε₁, by simp⟩
  same := by
    obtain ⟨ε₁, rfl⟩ := h₁.grow
    obtain ⟨ε₂, rfl⟩ := h₂.grow
    obtain ⟨δ₁, rfl, _⟩ := h₁.frameAlpha
    obtain ⟨δ₂, rfl, _⟩ := h₂.frameAlpha
    have s₁ := h₁.same
    have s₂ := h₂.same
    simp_all [← List.append_assoc]

theorem LogAt.frame {T : Scope} {ch : (p : Fin T.length) → Module T[p].2}
    {V V' : Body.ChildLog ch} {I : Interface} {M : Module I} {o : Nat} {l : M.Log}
    (h : Module.LogAt ch V M o l) (hf : ∀ p, InBlock o M.size p → V' p = V p) :
    Module.LogAt ch V' M o l :=
  ValAt.frame h fun p h1 h2 => hf p ⟨h1, h2⟩

/-- `Agree.bind` for the simulation: `Step` from the start to the point
after the first evaluation, then from there on. -/
theorem Step.bind {T S : Scope} {ch : (p : Fin T.length) → Module T[p].2}
    {children : (j : Fin S.length) → Module S[j].2} {o : Nat} {α : List (Fin S.length)}
    {ℓT : Body.ChildLog ch} {αT : List (Fin T.length)} {A B : Type} {F₁ F₂ : Type}
    {x : Except Failure (A × Body.ChildLog children × List (Fin S.length) × F₁)}
    {y : Except Failure (A × Body.ChildLog ch × List (Fin T.length) × F₂)}
    {f : A × Body.ChildLog children × List (Fin S.length) × F₁ →
      Except Failure (B × Body.ChildLog children × List (Fin S.length) × F₁)}
    {g : A × Body.ChildLog ch × List (Fin T.length) × F₂ →
      Except Failure (B × Body.ChildLog ch × List (Fin T.length) × F₂)}
    (h : Agree (fun r rT => r.1 = rT.1 ∧ Step ch children o α ℓT αT r.2.1 r.2.2.1 rT.2.1 rT.2.2.1)
      x y)
    (hfg : ∀ r rT, r.1 = rT.1 → Step ch children o α ℓT αT r.2.1 r.2.2.1 rT.2.1 rT.2.2.1 →
      Agree (fun q qT => q.1 = qT.1 ∧
          Step ch children o r.2.2.1 rT.2.1 rT.2.2.1 q.2.1 q.2.2.1 qT.2.1 qT.2.2.1)
        (f r) (g rT)) :
    Agree (fun q qT => q.1 = qT.1 ∧ Step ch children o α ℓT αT q.2.1 q.2.2.1 qT.2.1 qT.2.2.1)
      (x.bind f) (y.bind g) :=
  Agree.bind h fun r rT ⟨hv, hs⟩ =>
    Agree.mono (hfg r rT hv hs) fun _ _ ⟨h1, h2⟩ => ⟨h1, hs.trans h2⟩

/-- The children's logs, after child `j`'s log changed in its own block only. -/
theorem LogAt.updateAt {T S : Scope} {ch : (p : Fin T.length) → Module T[p].2}
    {children : (j : Fin S.length) → Module S[j].2} {o : Nat} {V V' : Body.ChildLog ch}
    {ℓ : Body.ChildLog children}
    (h : ∀ j, Module.LogAt ch V (children j) (o + Module.childStart children j) (ℓ j))
    (j : Fin S.length) {lj : (children j).Log}
    (hlog : Module.LogAt ch V' (children j) (o + Module.childStart children j) lj)
    (hframe : ∀ q, ¬ InBlock (o + Module.childStart children j) (children j).size q →
      V' q = V q) (j' : Fin S.length) :
    Module.LogAt ch V' (children j') (o + Module.childStart children j')
      (Tuna.updateAt ℓ j lj j') := by
  by_cases hj : j' = j
  · subst hj; rw [updateAt_same]; exact hlog
  · rw [updateAt_ne _ _ hj]
    exact LogAt.frame (h j') fun q hq => hframe q (inBlock_disjoint children o hj q hq)

/-- A value call on child `j` that changed only `j`'s block. -/
theorem Step.callValue {T S : Scope} {ch : (p : Fin T.length) → Module T[p].2}
    {children : (j : Fin S.length) → Module S[j].2} {o : Nat} {α₀ : List (Fin S.length)}
    {ℓT₀ : Body.ChildLog ch} {αT₀ : List (Fin T.length)} {ℓ : Body.ChildLog children}
    {α : List (Fin S.length)} {ℓT : Body.ChildLog ch} {αT : List (Fin T.length)}
    (hs : Step ch children o α₀ ℓT₀ αT₀ ℓ α ℓT αT) (j : Fin S.length) (lj : (children j).Log)
    (ℓT' : Body.ChildLog ch)
    (hlog : Module.LogAt ch ℓT' (children j) (o + Module.childStart children j) lj)
    (hframe : ∀ q, ¬ InBlock (o + Module.childStart children j) (children j).size q →
      ℓT' q = ℓT q) :
    Step ch children o α₀ ℓT₀ αT₀ (updateAt ℓ j lj) α ℓT' αT where
  log := LogAt.updateAt hs.log j hlog hframe
  called := hs.called
  fresh := hs.fresh
  frameLog q hq := by
    rw [hframe q fun h => hq (inBlock_child children o j q h)]
    exact hs.frameLog q hq
  frameAlpha := hs.frameAlpha
  grow := hs.grow
  same := hs.same

/-- An action call on child `j`, not called before, that changed only
`j`'s block and called its carrier. -/
theorem Step.callAction {T S : Scope} {ch : (p : Fin T.length) → Module T[p].2}
    {children : (j : Fin S.length) → Module S[j].2} {o : Nat} {α₀ : List (Fin S.length)}
    {ℓT₀ : Body.ChildLog ch} {αT₀ : List (Fin T.length)} {ℓ : Body.ChildLog children}
    {α : List (Fin S.length)} {ℓT : Body.ChildLog ch} {αT : List (Fin T.length)}
    (hs : Step ch children o α₀ ℓT₀ αT₀ ℓ α ℓT αT) (j : Fin S.length) (hj : j ∉ α)
    (lj : (children j).Log) (ℓT' : Body.ChildLog ch) (αT' : List (Fin T.length))
    (hlog : Module.LogAt ch ℓT' (children j) (o + Module.childStart children j) lj)
    (hframe : ∀ q, ¬ InBlock (o + Module.childStart children j) (children j).size q → ℓT' q = ℓT q)
    (hδ : ∃ δ, αT' = δ ++ αT ∧ δ ≠ [] ∧
      (∀ q ∈ δ, InBlock (o + Module.childStart children j) (children j).size q) ∧
      ∃ q ∈ δ, q.val = o + Module.childStart children j + (children j).size - 1) :
    Step ch children o α₀ ℓT₀ αT₀ (updateAt ℓ j lj) (j :: α) ℓT' αT' := by
  obtain ⟨δ, rfl, hδne, hδin, q₀, hq₀, hq₀v⟩ := hδ
  have hv := hs.callValue j lj ℓT' hlog hframe
  have hout j' (hj' : j' ≠ j) p (hp : p ∈ δ) :=
    inBlock_disjoint children o (Ne.symm hj') p (hδin p hp)
  have hcar := inBlock_carrier children o (n := T.length)
  have hchild := inBlock_child children o j (n := T.length)
  have hfresh := hs.fresh
  have hcalled := hs.called
  obtain ⟨ε, rfl⟩ := hs.grow
  obtain ⟨δ₁, rfl, hd1⟩ := hs.frameAlpha
  exact {
    log := hv.log
    called := by grind
    fresh := by grind
    frameLog := hv.frameLog
    frameAlpha := ⟨δ ++ δ₁, by simp, by grind⟩
    grow := ⟨j :: ε, rfl⟩
    same := iff_of_false (fun h => by have := congrArg List.length h; simp at this; omega)
      (by simp_all [← List.append_assoc]) }

/-- The simulation for a node's code: evaluating `a` in the node, with its
children's invokers, and evaluating `a` inlined in the flat module, with
the leaves' invokers, agree up to failures, and keep `Step`. A register,
a memory or an extern has no code, so nothing to say. -/
def NodeSim {T : Scope} {ch : (p : Fin T.length) → Module T[p].2} {O : Oracle}
    (RT : Body.ChildState O ch) (LT : Body.ChildLog ch) : {I : Interface} → Module I → Prop
  | _, .reg _ => True
  | _, .mem _ => True
  | _, .extern _ _ _ => True
  | _, @Module.node S body children =>
    ∀ (o : Nat), (∀ j, Placed ch (children j) (o + Module.childStart children j)) →
      ∀ (R : Body.ChildState O children) (L : Body.ChildLog children),
      (∀ j, Module.StateAt O ch RT (children j) (o + Module.childStart children j) (R j)) →
      (∀ j, Module.LogAt ch LT (children j) (o + Module.childStart children j) (L j)) →
      ∀ {Γ : Ctx} {τ : Ty} (a : Action S Γ τ) (ρ : Env Γ) (ℓ : Body.ChildLog children)
        (α : List (Fin S.length)) (β : List (Fin S.length × Nat)) (ℓT : Body.ChildLog ch)
        (αT : List (Fin T.length)) (βT : List (Fin T.length × Nat)),
      Pre ch children o ℓ α ℓT αT →
      Agree (fun r rT => r.1 = rT.1 ∧ Step ch children o α ℓT αT r.2.1 r.2.2.1 rT.2.1 rT.2.2.1)
        (Body.cycleEval .fjfj (fun j => Module.invoker .fjfj O S[j].1 (children j)) R L a ρ ℓ α β)
        (Body.cycleEval .fjfj (leafInv O ch) RT LT (a.inline (Module.childTr T children o)) ρ ℓT αT
          βT)

/-! ### Translated calls -/

theorem leafAt_value {T : Scope} (J : Interface) (o : Nat) (hp : o < T.length)
    (hI : (T[o]'hp).2 = J) (m : Fin J.values.length) {Γ : Ctx} (arg : Action T Γ J.values[m].arg) :
    (CallTr.leafAt T J o).value m arg = .callValueAs ⟨o, hp⟩ hI m arg := by
  simp only [CallTr.leafAt, dite_eq_left hp, dite_eq_left hI]

theorem leafAt_action {T : Scope} (J : Interface) (o : Nat) (hp : o < T.length)
    (hI : (T[o]'hp).2 = J) (m : Fin J.actions.length) {Γ : Ctx}
    (arg : Action T Γ J.actions[m].arg) :
    (CallTr.leafAt T J o).action m arg = .callActionAs ⟨o, hp⟩ hI m arg := by
  simp only [CallTr.leafAt, dite_eq_left hp, dite_eq_left hI]

/-- Whether `M` is a leaf, whose calls are translated to calls of the leaf
at its place. -/
def Module.isLeaf : {I : Interface} → Module I → Bool
  | _, .node _ _ => false
  | _, _ => true

theorem callTr_leaf {T : Scope} {I : Interface} (M : Module I) (hM : M.isLeaf = true) (o : Nat) :
    M.callTr T o = CallTr.leafAt T I o := by
  cases M <;> first | rfl | cases hM

theorem placed_leaf {T : Scope} {ch : (p : Fin T.length) → Module T[p].2} {I : Interface}
    (M : Module I) (hM : M.isLeaf = true) (o : Nat) (hpl : Placed ch M o) :
    o < T.length ∧ ∀ h : o < T.length, (⟨_, ch ⟨o, h⟩⟩ : SomeModule) = ⟨I, M⟩ := by
  cases M <;> first | exact hpl | cases hM

theorem valAt_leaf {T : Scope} {ch : (p : Fin T.length) → Module T[p].2}
    {F : {I : Interface} → Module I → Type}
    {split : {S : Scope} → {body : Body S} → {children : (j : Fin S.length) → Module S[j].2} →
      F (.node body children) → (j : Fin S.length) → F (children j)}
    {V : (p : Fin T.length) → F (ch p)} {I : Interface} (M : Module I) (hM : M.isLeaf = true)
    (o : Nat) (s : F M) :
    ValAt ch F split V M o s ↔ ∀ q : Fin T.length, q.val = o → HEq (V q) s := by
  cases M <;> first | exact Iff.rfl | cases hM

theorem size_leaf {I : Interface} (M : Module I) (hM : M.isLeaf = true) : M.size = 1 := by
  cases M <;> first | rfl | cases hM

/-- A leaf's place is in its block. -/
theorem inBlock_leaf {T : Scope} {I : Interface} {M : Module I} (hM : M.isLeaf = true) {o : Nat}
    (hp : o < T.length) : InBlock o M.size (⟨o, hp⟩ : Fin T.length) := by
  unfold InBlock; simp [size_leaf M hM]

/-- The log of a leaf is the log at its place. -/
theorem logAt_leaf {T : Scope} {ch : (p : Fin T.length) → Module T[p].2} {I : Interface}
    {M : Module I} (hM : M.isLeaf = true) {o : Nat} (hp : o < T.length) {V : Body.ChildLog ch}
    {r : M.Log} (h : HEq (V ⟨o, hp⟩) r) : Module.LogAt ch V M o r :=
  (valAt_leaf M hM o r).mpr fun q hq => by obtain rfl : q = ⟨o, hp⟩ := Fin.ext hq; exact h

/-- The argument of a translated call is evaluated first. -/
theorem eval_callTr_value {T : Scope} {ch : (p : Fin T.length) → Module T[p].2} {O : Oracle}
    (inv : (p : Fin T.length) → Invoker O (ch p)) (RT : Body.ChildState O ch)
    (LT : Body.ChildLog ch)
    {I : Interface} (M : Module I) (o : Nat) (hpl : Placed ch M o) (m : Fin I.values.length)
    {Γ : Ctx} (arg : Action T Γ I.values[m].arg) (ρ : Env Γ) (ℓT : Body.ChildLog ch)
    (αT : List (Fin T.length)) (βT : List (Fin T.length × Nat)) :
    Body.cycleEval .fjfj inv RT LT ((M.callTr T o).value m arg) ρ ℓT αT βT =
      (Body.cycleEval .fjfj inv RT LT arg ρ ℓT αT βT).bind fun r =>
        Body.cycleEval .fjfj inv RT LT ((M.callTr T o).value m (.const r.1)) ρ r.2.1 r.2.2.1
          r.2.2.2 := by
  cases hM : M.isLeaf
  · cases M with
    | node body children =>
      simp only [Module.callTr, CallTr.inlined, Body.cycleEval_let]
      rfl
    | _ => cases hM
  · obtain ⟨hp, hMe⟩ := placed_leaf M hM o hpl
    have hI := congrArg Sigma.fst (hMe hp)
    simp only [callTr_leaf M hM, leafAt_value I o hp hI]
    exact cycleEval_callValueAs inv RT LT ⟨o, hp⟩ hI m arg ρ ℓT αT βT

theorem eval_callTr_action {T : Scope} {ch : (p : Fin T.length) → Module T[p].2} {O : Oracle}
    (inv : (p : Fin T.length) → Invoker O (ch p)) (RT : Body.ChildState O ch)
    (LT : Body.ChildLog ch)
    {I : Interface} (M : Module I) (o : Nat) (hpl : Placed ch M o) (m : Fin I.actions.length)
    {Γ : Ctx} (arg : Action T Γ I.actions[m].arg) (ρ : Env Γ) (ℓT : Body.ChildLog ch)
    (αT : List (Fin T.length)) (βT : List (Fin T.length × Nat)) :
    Body.cycleEval .fjfj inv RT LT ((M.callTr T o).action m arg) ρ ℓT αT βT =
      (Body.cycleEval .fjfj inv RT LT arg ρ ℓT αT βT).bind fun r =>
        Body.cycleEval .fjfj inv RT LT ((M.callTr T o).action m (.const r.1)) ρ r.2.1 r.2.2.1
          r.2.2.2 := by
  cases hM : M.isLeaf
  · cases M with
    | node body children =>
      simp only [Module.callTr, CallTr.inlined, Body.cycleEval_let]
      rfl
    | _ => cases hM
  · obtain ⟨hp, hMe⟩ := placed_leaf M hM o hpl
    have hI := congrArg Sigma.fst (hMe hp)
    simp only [callTr_leaf M hM, leafAt_action I o hp hI]
    exact cycleEval_callActionAs inv RT LT ⟨o, hp⟩ hI m arg ρ ℓT αT βT

/-! ### One call, in the tree and in the flat module -/

theorem step_value {T : Scope} {ch : (p : Fin T.length) → Module T[p].2} {O : Oracle}
    (RT : Body.ChildState O ch) (LT : Body.ChildLog ch) {I : Interface} (M : Module I)
    (ihM : NodeSim RT LT M) (o : Nat) (hpl : Placed ch M o) (s : M.State O)
    (hs : Module.StateAt O ch RT M o s) (L : M.Log) (hL : Module.LogAt ch LT M o L) (name : String)
    (m : Fin I.values.length) (v : I.values[m].arg.denote) {Γ : Ctx} (ρ : Env Γ)
    (ℓT : Body.ChildLog ch) (αT : List (Fin T.length)) (βT : List (Fin T.length × Nat)) (l : M.Log)
    (hl : Module.LogAt ch ℓT M o l) :
    Agree (fun (r : M.Log × I.values[m].ret.denote) rT =>
        r.2 = rT.1 ∧ Module.LogAt ch rT.2.1 M o r.1 ∧
          (∀ q, ¬ InBlock o M.size q → rT.2.1 q = ℓT q) ∧ rT.2.2.1 = αT)
      ((Module.invoker .fjfj O name M).value m v s L l)
      (Body.cycleEval .fjfj (leafInv O ch) RT LT ((M.callTr T o).value m (.const v)) ρ ℓT αT
        βT) := by
  cases hM : M.isLeaf
  · cases M with
    | @node S body children =>
      have hsim := ihM o hpl.1 s L hs hL (body.values m) (.cons v .nil) l [] [] ℓT [] βT
        ⟨hl, by simp, by simp⟩
      have hro := Body.cycleEval_readOnly (leafInv O ch) RT LT
        ((body.values m).inline (Module.childTr T children o)) (.cons v .nil) ℓT [] βT
      have hind := Body.cycleEval_readOnly_alpha (leafInv O ch) RT LT
        ((body.values m).inline (Module.childTr T children o)) (.cons v .nil) ℓT αT [] βT
      -- the inlined call: the read-only body under the argument
      simp only [Module.callTr, CallTr.inlined, Body.cycleEval]
      rw [Env.cons_eq_append, Body.cycleEval_weakenTail]
      simp only [Module.invoker, Body.cycleValue]
      revert hsim hro hind
      generalize Body.cycleEval .fjfj (fun j => Module.invoker .fjfj O S[j].1 (children j)) s L
        (body.values m) (.cons v .nil) l [] [] = X
      generalize Body.cycleEval .fjfj (leafInv O ch) RT LT
        ((body.values m).inline (Module.childTr T children o)) (.cons v .nil) ℓT [] βT = Y
      generalize Body.cycleEval .fjfj (leafInv O ch) RT LT
        ((body.values m).inline (Module.childTr T children o)).readOnly (.cons v .nil) ℓT [] βT = Z
      generalize Body.cycleEval .fjfj (leafInv O ch) RT LT
        ((body.values m).inline (Module.childTr T children o)).readOnly (.cons v .nil) ℓT αT βT = W
      intro hsim hro hind
      have := Module.size_node body children
      rcases X with f | ⟨v', ℓ', α', β'⟩ <;> rcases Y with g | ⟨vT, ℓT', αT', βT'⟩ <;>
        rcases Z with _ | z <;> rcases W with _ | w <;>
        simp only [Agree, Body.ROrel] at hsim hro hind ⊢
      all_goals try trivial
      · -- an action call: the read-only run failed, and the call fails
        rcases h : Body.firstCalled α' with _ | j
        · exact hro (hsim.2.same.mp ((Body.firstCalled_eq_none _).mp h))
        · trivial
      · -- no action call: the read-only run is the run
        obtain ⟨rfl, hstep⟩ := hsim
        obtain ⟨rfl, hz⟩ := hro
        obtain ⟨h1, h2, h3, -, -⟩ := hind
        rw [(Body.firstCalled_eq_none _).mpr (hstep.same.mpr hz)]
        refine ⟨h1.symm, h2 ▸ hstep.log, fun q hq => h2 ▸ hstep.frameLog q fun h => hq ?_, h3⟩
        unfold InBlock at *; omega
    | _ => cases hM
  · obtain ⟨hp, hMe⟩ := placed_leaf M hM o hpl
    have hI := congrArg Sigma.fst (hMe hp)
    rw [callTr_leaf M hM, leafAt_value I o hp hI]
    have hs' := (valAt_leaf M hM o s).mp hs
    have hL' := (valAt_leaf M hM o L).mp hL
    have hl' := (valAt_leaf M hM o l).mp hl
    refine Agree.mono (leaf_value RT LT ⟨o, hp⟩ hI M (hMe hp) name s (hs' _ rfl) L (hL' _ rfl) m v
      ρ ℓT αT βT l (hl' _ rfl)) fun r rT ⟨h1, h2, h3, h4⟩ =>
      ⟨h1, logAt_leaf hM hp h2, fun q hq => h3 q fun he => hq (he ▸ inBlock_leaf hM hp), h4⟩

theorem step_action {T : Scope} {ch : (p : Fin T.length) → Module T[p].2} {O : Oracle}
    (RT : Body.ChildState O ch) (LT : Body.ChildLog ch) {I : Interface} (M : Module I)
    (ihM : NodeSim RT LT M) (o : Nat) (hpl : Placed ch M o) (s : M.State O)
    (hs : Module.StateAt O ch RT M o s) (L : M.Log) (hL : Module.LogAt ch LT M o L) (name : String)
    (m : Fin I.actions.length) (v : I.actions[m].arg.denote) {Γ : Ctx} (ρ : Env Γ)
    (ℓT : Body.ChildLog ch) (αT : List (Fin T.length)) (βT : List (Fin T.length × Nat)) (l : M.Log)
    (hl : Module.LogAt ch ℓT M o l) (hfresh : ∀ q ∈ αT, ¬ InBlock o M.size q) :
    Agree (fun (r : M.Log) rT =>
        Module.LogAt ch rT.2.1 M o r ∧ (∀ q, ¬ InBlock o M.size q → rT.2.1 q = ℓT q) ∧
          ∃ δ, rT.2.2.1 = δ ++ αT ∧ δ ≠ [] ∧ (∀ q ∈ δ, InBlock o M.size q) ∧
            ∃ q ∈ δ, q.val = o + M.size - 1)
      ((Module.invoker .fjfj O name M).action m v s L l)
      (Body.cycleEval .fjfj (leafInv O ch) RT LT ((M.callTr T o).action m (.const v)) ρ ℓT αT
        βT) := by
  cases hM : M.isLeaf
  · cases M with
    | @node S body children =>
      have hsize := Module.size_node body children
      obtain ⟨htok, htokM⟩ := hpl.2
      let tok : Fin T.length := ⟨o + Module.childTotal children, htok⟩
      have htokin : InBlock o (Module.node body children).size tok := by
        unfold InBlock; simp only [tok]; omega
      have hnot : tok ∉ αT := fun h => hfresh tok h htokin
      -- the inlined call: the token's call, then the body under the argument
      obtain ⟨l', hl'⟩ := tokenCall_ok RT LT body.iface (o + Module.childTotal children) htok
        (htokM htok) m (Env.cons (b := ("arg", body.iface.actions[m].arg)) v ρ) ℓT αT βT hnot
      simp only [Module.callTr, CallTr.inlined, Body.cycleEval, hl']
      rw [Env.cons_eq_append, Body.cycleEval_weakenTail]
      have hb := Module.childStart_add_le children
      have hpos k := Module.size_pos (children k)
      have hpre : Pre ch children o l [] (updateAt ℓT tok l') (tok :: αT) := by
        refine ⟨fun k => LogAt.frame (hl k) fun q hq => updateAt_ne _ _ ?_, fun k => ?_,
          fun k _ q hq => ?_⟩
        all_goals unfold InBlock at *; grind
      have hsim := ihM o hpl.1 s L hs hL (body.actions m) (.cons v .nil) l [] []
        (updateAt ℓT tok l') (tok :: αT) βT hpre
      simp only [Module.invoker, Body.cycleAction]
      refine Agree.byCases hsim (fun _ _ => trivial) ?_
      · -- the body succeeded after the token's call: its `Step`, with the token
        rintro ⟨v', ℓ', α', β'⟩ ⟨vT, ℓT', αT', βT'⟩ ⟨-, hstep⟩
        dsimp only at hstep ⊢
        obtain ⟨δ', rfl, hδ'in⟩ := hstep.frameAlpha
        have hfr := hstep.frameLog
        refine ⟨hstep.log, fun q hq => ?_, δ' ++ [tok], by simp, by simp, fun q hq => ?_,
          tok, by simp, by simp only [tok]; omega⟩
        all_goals unfold InBlock at *; grind
    | _ => cases hM
  · obtain ⟨hp, hMe⟩ := placed_leaf M hM o hpl
    have hI := congrArg Sigma.fst (hMe hp)
    have hsz := size_leaf M hM
    rw [callTr_leaf M hM, leafAt_action I o hp hI]
    have hs' := (valAt_leaf M hM o s).mp hs
    have hL' := (valAt_leaf M hM o L).mp hL
    have hl' := (valAt_leaf M hM o l).mp hl
    have hin := inBlock_leaf hM hp
    refine Agree.mono (leaf_action RT LT ⟨o, hp⟩ hI M (hMe hp) name s (hs' _ rfl) L (hL' _ rfl) m v
      ρ ℓT αT βT l (hl' _ rfl) fun h => hfresh _ h hin) fun r rT ⟨h2, h3, h4⟩ =>
      ⟨logAt_leaf hM hp h2, fun q hq => h3 q fun he => hq (he ▸ hin), [⟨o, hp⟩], h4, by simp,
        by simpa using hin, ⟨o, hp⟩, by simp, by simp [hsz]⟩

theorem step_blocked {T : Scope} {ch : (p : Fin T.length) → Module T[p].2} {O : Oracle}
    (RT : Body.ChildState O ch) (LT : Body.ChildLog ch) {I : Interface} (M : Module I) (o : Nat)
    (hpl : Placed ch M o) (m : Fin I.actions.length) (v : I.actions[m].arg.denote) {Γ : Ctx}
    (ρ : Env Γ) (ℓT : Body.ChildLog ch) (αT : List (Fin T.length)) (βT : List (Fin T.length × Nat))
    (hc : ∃ q ∈ αT, q.val = o + M.size - 1) :
    ∃ f, Body.cycleEval .fjfj (leafInv O ch) RT LT ((M.callTr T o).action m (.const v)) ρ ℓT αT βT =
      .error f := by
  cases hM : M.isLeaf
  · cases M with
    | @node S body children =>
      have hsize := Module.size_node body children
      obtain ⟨htok, htokM⟩ := hpl.2
      obtain ⟨q, hq, hqv⟩ := hc
      have hqe : q = ⟨o + Module.childTotal children, htok⟩ := Fin.ext (by simp only; omega)
      subst hqe
      obtain ⟨f, hf⟩ := tokenCall_blocked RT LT body.iface (o + Module.childTotal children) htok
        (htokM htok) m (Env.cons (b := ("arg", body.iface.actions[m].arg)) v ρ) ℓT αT βT hq
      simp [Module.callTr, CallTr.inlined, Body.cycleEval, hf]
    | _ => cases hM
  · obtain ⟨hp, hMe⟩ := placed_leaf M hM o hpl
    have hI := congrArg Sigma.fst (hMe hp)
    have hsz := size_leaf M hM
    rw [callTr_leaf M hM, leafAt_action I o hp hI]
    obtain ⟨q, hq, hqv⟩ := hc
    have hqe : q = ⟨o, hp⟩ := Fin.ext (by rw [hsz] at hqv; simpa using hqv)
    subst hqe
    exact leaf_action_blocked (leafInv O ch) RT LT _ hI m v ρ ℓT αT βT hq

/-- The simulation holds for every module. -/
theorem nodeSim {T : Scope} {ch : (p : Fin T.length) → Module T[p].2} {O : Oracle}
    (RT : Body.ChildState O ch) (LT : Body.ChildLog ch) {I : Interface} (M : Module I) :
    NodeSim RT LT M := by
  induction M with
  | reg r => trivial
  | mem m => trivial
  | extern e I args => trivial
  | @node S body children ih =>
    intro o hpl R L hR hL Γ τ a
    induction a <;> intro ρ ℓ α β ℓT αT βT hpre <;>
      simp only [Action.inline, Body.cycleEval_let, Body.cycleEval_seq, Body.cycleEval_ite,
        Body.cycleEval_unop, Body.cycleEval_binop, Body.cycleEval_callValue,
        Body.cycleEval_callAction]
    case const | var => exact ⟨rfl, Step.refl hpre⟩
    case abort => trivial
    case let_ ihe ihb =>
      exact Step.bind (ihe ρ ℓ α β ℓT αT βT hpre) fun r rT hv hs => hv ▸ ihb _ _ _ _ _ _ _ hs.toPre
    case seq iha ihb =>
      exact Step.bind (iha ρ ℓ α β ℓT αT βT hpre) fun r rT _ hs => ihb _ _ _ _ _ _ _ hs.toPre
    case ite ihc iht ihe =>
      refine Step.bind (ihc ρ ℓ α β ℓT αT βT hpre) fun r rT hv hs => ?_
      rw [hv]; split
      · exact iht _ _ _ _ _ _ _ hs.toPre
      · exact ihe _ _ _ _ _ _ _ hs.toPre
    case unop iha =>
      exact Agree.map (iha ρ ℓ α β ℓT αT βT hpre) fun _ _ ⟨h1, h2⟩ => ⟨by simp only [h1], h2⟩
    case binop iha ihb =>
      refine Step.bind (iha ρ ℓ α β ℓT αT βT hpre) fun r rT hv hs => ?_
      exact Agree.map (ihb _ _ _ _ _ _ _ hs.toPre) fun _ _ ⟨h1, h2⟩ => ⟨by rw [hv, h1], h2⟩
    case callValue j m arg iharg =>
      -- the argument, then one value call of child `j`, which keeps `Step`
      rw [eval_callTr_value _ _ _ _ _ (hpl j)]
      refine Step.bind (iharg ρ ℓ α β ℓT αT βT hpre) fun r rT hv hs => ?_
      rw [hv]
      refine Agree.map_left (step_value RT LT (children j) (ih j) _ (hpl j) (R j) (hR j) (L j)
        (hL j) S[j].1 m rT.1 ρ rT.2.1 rT.2.2.1 rT.2.2.2 (r.2.1 j) (hs.toPre.log j)) ?_
      rintro a b ⟨h1, h2, h3, h4⟩
      exact ⟨h1, h4 ▸ (Step.callValue (Step.refl hs.toPre) j a.1 b.2.1 h2 h3)⟩
    case callAction j m arg iharg =>
      -- the argument, then one action call of child `j`: blocked if `j` was called
      rw [eval_callTr_action _ _ _ _ _ (hpl j)]
      refine Step.bind (iharg ρ ℓ α β ℓT αT βT hpre) fun r rT hv hs => ?_
      rw [hv]
      by_cases hj : j ∈ r.2.2.1
      · obtain ⟨f, hf⟩ := step_blocked RT LT (children j) _ (hpl j) m rT.1 ρ rT.2.1 rT.2.2.1
          rT.2.2.2 ((hs.called j).mp hj)
        simp [hj, hf, Agree]
      · rw [ite_eq_right hj]
        refine Agree.map_left (step_action RT LT (children j) (ih j) _ (hpl j) (R j) (hR j) (L j)
          (hL j) S[j].1 m rT.1 ρ rT.2.1 rT.2.2.1 rT.2.2.2 (r.2.1 j) (hs.log j)
          (hs.fresh j hj)) ?_
        rintro a b ⟨h1, h2, h3⟩
        exact ⟨Subsingleton.elim _ _,
          Step.callAction (Step.refl hs.toPre) j hj a b.2.1 b.2.2.1 h1 h2 h3⟩

end Sim

/-! ## Moving values along equal leaves -/

theorem heq_of_leaf_eq {F : SomeModule → Type} (f : (x : SomeModule) → F x) {x y : SomeModule}
    (h : x = y) :
    HEq (f x) (f y) := by
  subst h; rfl

theorem heq_of_leaf_eq₂ {F G H : SomeModule → Type} (f : (x : SomeModule) → F x → G x → H x)
    {x y : SomeModule}
    (h : x = y) {a : F x} {a' : F y} (ha : HEq a a') {b : G x} {b' : G y} (hb : HEq b b') :
    HEq (f x a b) (f y a' b') := by
  subst h; cases ha; cases hb; rfl

/-- Positions that are equal are the same leaf. -/
theorem leaf_eq_of_val {T : Scope} {ch : (p : Fin T.length) → Module T[p].2} {I : Interface}
    {M : Module I} {o : Nat}
    (hpl : o < T.length ∧ ∀ h : o < T.length, (⟨_, ch ⟨o, h⟩⟩ : SomeModule) = ⟨I, M⟩)
    (q : Fin T.length) (hq : q.val = o) : (⟨_, ch q⟩ : SomeModule) = ⟨I, M⟩ := by
  have : q = ⟨o, hpl.1⟩ := Fin.ext hq
  subst this; exact hpl.2 _

/-! ## Logs and states at the leaves -/

theorem LogAt.empty {T : Scope} {ch : (p : Fin T.length) → Module T[p].2} {I : Interface}
    (M : Module I) (o : Nat) (hpl : Placed ch M o) :
    Module.LogAt ch (fun p => Module.Log.empty (ch p)) M o (Module.Log.empty M) := by
  cases hM : M.isLeaf
  · cases M with
    | node body children =>
      intro j
      exact LogAt.empty (children j) _ (hpl.1 j)
    | _ => cases hM
  · have hp := placed_leaf M hM o hpl
    exact (valAt_leaf M hM o _).mpr fun q hq =>
      heq_of_leaf_eq (F := fun x => x.2.Log) (fun x => Module.Log.empty x.2)
        (leaf_eq_of_val hp q hq)

/-- `Pre` before anything ran: empty logs, nothing called. -/
theorem Pre.empty {T S : Scope} {ch : (p : Fin T.length) → Module T[p].2}
    {children : (j : Fin S.length) → Module S[j].2} {o : Nat}
    (hpl : ∀ j, Placed ch (children j) (o + Module.childStart children j)) :
    Pre ch children o Body.ChildLog.empty [] Body.ChildLog.empty [] :=
  ⟨fun j => LogAt.empty (children j) _ (hpl j), fun j => by simp, fun j _ q hq => by simp at hq⟩

theorem LogAt.append {T : Scope} {ch : (p : Fin T.length) → Module T[p].2} {I : Interface}
    (M : Module I) (o : Nat) (hpl : Placed ch M o) (A B : Body.ChildLog ch) (a b : M.Log)
    (ha : Module.LogAt ch A M o a) (hb : Module.LogAt ch B M o b) :
    Module.LogAt ch (fun p => (A p).append (B p)) M o (a.append b) := by
  cases hM : M.isLeaf
  · cases M with
    | node body children =>
      intro j
      exact LogAt.append (children j) _ (hpl.1 j) A B (a j) (b j) (ha j) (hb j)
    | _ => cases hM
  · have hp := placed_leaf M hM o hpl
    have ha' := (valAt_leaf M hM o a).mp ha
    have hb' := (valAt_leaf M hM o b).mp hb
    exact (valAt_leaf M hM o _).mpr fun q hq =>
      heq_of_leaf_eq₂ (F := fun x => x.2.Log) (G := fun x => x.2.Log) (H := fun x => x.2.Log)
        (fun x l₁ l₂ => Module.Log.append (M := x.2) l₁ l₂) (leaf_eq_of_val hp q hq) (ha' q hq)
        (hb' q hq)

theorem StateAt.commit {T : Scope} {ch : (p : Fin T.length) → Module T[p].2} {O : Oracle}
    (c : String) (rdecls : List ResetDecl) (resets : String → Bool) {I : Interface}
    (M : Module I) (o : Nat)
    (hpl : Placed ch M o) (RT : Body.ChildState O ch) (LT : Body.ChildLog ch) (s : M.State O)
    (l : M.Log) (hs : Module.StateAt O ch RT M o s) (hl : Module.LogAt ch LT M o l) :
    Module.StateAt O ch (fun p => (ch p).commit O c rdecls resets (RT p) (LT p)) M o
      (M.commit O c rdecls resets s l) := by
  cases hM : M.isLeaf
  · cases M with
    | node body children =>
      intro j
      exact StateAt.commit c rdecls resets (children j) _ (hpl.1 j) RT LT (s j) (l j) (hs j)
        (hl j)
    | _ => cases hM
  · have hp := placed_leaf M hM o hpl
    have hs' := (valAt_leaf M hM o s).mp hs
    have hl' := (valAt_leaf M hM o l).mp hl
    exact (valAt_leaf M hM o _).mpr fun q hq =>
      heq_of_leaf_eq₂ (F := fun x => x.2.State O) (G := fun x => x.2.Log)
        (H := fun x => x.2.State O)
        (fun x s l => x.2.commit O c rdecls resets s l) (leaf_eq_of_val hp q hq) (hs' q hq)
        (hl' q hq)

theorem StateAt.reset {T : Scope} {ch : (p : Fin T.length) → Module T[p].2} {O : Oracle}
    (cs : List String) (rs : String) {I : Interface} (M : Module I) (o : Nat)
    (hpl : Placed ch M o) (RT : Body.ChildState O ch) (s : M.State O)
    (hs : Module.StateAt O ch RT M o s) :
    Module.StateAt O ch (fun p => (ch p).reset O cs rs (RT p)) M o (M.reset O cs rs s) := by
  cases hM : M.isLeaf
  · cases M with
    | node body children =>
      intro j
      exact StateAt.reset cs rs (children j) _ (hpl.1 j) RT (s j) (hs j)
    | _ => cases hM
  · have hp := placed_leaf M hM o hpl
    have hs' := (valAt_leaf M hM o s).mp hs
    exact (valAt_leaf M hM o _).mpr fun q hq =>
      heq_of_leaf_eq₂ (F := fun x => x.2.State O) (G := fun _ => Unit) (H := fun x => x.2.State O)
        (fun x s _ => x.2.reset O cs rs s) (leaf_eq_of_val hp q hq) (hs' q hq) (HEq.refl ())

theorem StateAt.init {T : Scope} {ch : (p : Fin T.length) → Module T[p].2} {O : Oracle}
    {I : Interface} (M : Module I) (o : Nat) (hpl : Placed ch M o) :
    Module.StateAt O ch (fun p => (ch p).init O) M o (M.init O) := by
  cases hM : M.isLeaf
  · cases M with
    | node body children =>
      intro j
      exact StateAt.init (children j) _ (hpl.1 j)
    | _ => cases hM
  · have hp := placed_leaf M hM o hpl
    exact (valAt_leaf M hM o _).mpr fun q hq =>
      heq_of_leaf_eq (F := fun x => x.2.State O) (fun x => x.2.init O) (leaf_eq_of_val hp q hq)

/-! ## Rules and fired lists -/

namespace Fired

theorem append_def (a b : Fired) : a ++ b = ⟨a.fired ++ b.fired, a.failed ++ b.failed⟩ := rfl

@[simp] theorem forget_append (a b : Fired) : (a ++ b).forget = a.forget ++ b.forget := by
  simp [forget, append_def]

@[simp] theorem forget_fire (a : Fired) (n : String) : (a.fire n).forget = a.forget.fire n := by
  simp [forget, fire]

@[simp] theorem forget_fail (a : Fired) (n : String) (f : Failure) :
    (a.fail n f).forget = a.forget.fail n .abort := by
  simp [forget, fail]

@[simp] theorem append_empty (a : Fired) : a ++ Fired.empty = a := by
  simp [append_def, empty]

theorem append_assoc (a b c : Fired) : a ++ b ++ c = a ++ (b ++ c) := by
  simp [append_def, List.append_assoc]

theorem append_fire (a b : Fired) (n : String) : a ++ b.fire n = (a ++ b).fire n := by
  simp [append_def, fire, List.append_assoc]

theorem append_fail (a b : Fired) (n : String) (f : Failure) :
    a ++ b.fail n f = (a ++ b).fail n f := by
  simp [append_def, fail, List.append_assoc]

end Fired

theorem Module.length_flatRules (T : Scope) {I : Interface} (M : Module I) (p : List String)
    (o : Nat) : (M.flatRules T p o).length = M.ruleCount := by
  induction M generalizing p o with
  | reg r => rfl
  | mem m => rfl
  | extern e I args => rfl
  | node body children ih =>
    simp only [flatRules, ruleCount, List.length_append, List.length_map, length_flatMap_finRange,
      ih, sum_map_finRange]

theorem Module.flatRules_child (T : Scope) {S : Scope} (body : Body S)
    (children : (j : Fin S.length) → Module S[j].2) (p : List String) (o : Nat) (j : Fin S.length)
    (k : Nat) (hk : k < (children j).ruleCount) :
    ((node body children).flatRules T p o)[childRuleStart body children j + k]? =
      ((children j).flatRules T (p ++ [S[j].1]) (o + childStart children j))[k]? := by
  simp only [flatRules, childRuleStart]
  rw [Nat.add_assoc, List.getElem?_append_right (by simp)]
  simp only [List.length_map, Nat.add_sub_cancel_left]
  rw [← List.append_nil ((List.finRange S.length).flatMap _)]
  rw [getElem?_flatMap_append _ (fun i => (children i).ruleCount)
    (fun i => length_flatRules _ _ _ _)
    _ j k hk]

theorem Module.flatRules_own (T : Scope) {S : Scope} (body : Body S)
    (children : (j : Fin S.length) → Module S[j].2) (p : List String) (o : Nat) (k : Nat)
    (hk : k < body.rules.length) :
    ((node body children).flatRules T p o)[k]? =
      some { name := String.intercalate "." (p ++ [body.rules[k].name]),
             clock := body.rules[k].clock,
             body := body.rules[k].body.inline (childTr T children o) } := by
  simp only [flatRules]
  rw [List.getElem?_append_left (by simpa using hk)]
  simp [hk]

/-- `rules` holds the rules of `M`, a subtree at path `p` whose leaves start
at `o`, from position `ro` on. -/
def RulesAt {T : Scope} (rules : List (Rule T)) {I : Interface} (M : Module I) (p : List String)
    (o ro : Nat) : Prop :=
  ∀ k, k < M.ruleCount → rules[ro + k]? = (M.flatRules T p o)[k]?

theorem RulesAt.child {T : Scope} {rules : List (Rule T)} {S : Scope} {body : Body S}
    {children : (j : Fin S.length) → Module S[j].2} {p : List String} {o ro : Nat}
    (h : RulesAt rules (.node body children) p o ro) (j : Fin S.length) :
    RulesAt rules (children j) (p ++ [S[j].1]) (o + Module.childStart children j)
      (ro + Module.childRuleStart body children j) := by
  intro k hk
  have hb := offset_le_total (fun i => (children i).ruleCount) j
  rw [Nat.add_assoc, h _ (by
    simp only [Module.ruleCount, Module.childRuleStart, sum_map_finRange] at hb ⊢; omega)]
  exact Module.flatRules_child T body children p o j k hk

/-! ## Schedules -/

theorem Fired.empty_append (a : Fired) : Fired.empty ++ a = a := by
  simp [append_def, empty]

/-- One rule of a subtree's node, run by the tree's schedule and, as a
rule of the flat module, by the flat module's. -/
theorem rule_item {T : Scope} {ch : (p : Fin T.length) → Module T[p].2} {O : Oracle}
    (RT : Body.ChildState O ch) (B : Body T)
    (sub : (p : Fin T.length) → (ch p).State O → (ch p).Log → (ch p).Log × Fired)
    (envB : Option (TickEnv B.iface)) {S : Scope} (body : Body S)
    (children : (j : Fin S.length) → Module S[j].2)
    (subO : (j : Fin S.length) → (children j).State O → (children j).Log → (children j).Log × Fired)
    (envO : Option (TickEnv body.iface)) (o ro : Nat) (p : List String)
    (hpl : ∀ j, Placed ch (children j) (o + Module.childStart children j))
    (hrules : RulesAt B.rules (.node body children) p o ro)
    (R : Body.ChildState O children)
    (hR : ∀ j, Module.StateAt O ch RT (children j) (o + Module.childStart children j) (R j))
    (k : Fin body.rules.length) (idx : Nat) (hidx : idx = ro + k.val) (L : Body.ChildLog children)
    (outO : TickOut body.iface) (f : Fired) (LT : Body.ChildLog ch) (outT : TickOut B.iface)
    (fT fT₀ : Fired)
    (hL : ∀ j, Module.LogAt ch LT (children j) (o + Module.childStart children j) (L j))
    (hf : fT.forget = (fT₀ ++ f).forget) :
    (∀ j, Module.LogAt ch ((Module.ruleItem B.rules.length idx).foldl
        (fun acc item => B.runItem .fjfj (leafInv O ch) sub envB [] RT item acc) (LT, outT, fT)).1
        (children j) (o + Module.childStart children j)
        ((body.runItem .fjfj (fun j => Module.invoker .fjfj O S[j].1 (children j)) subO envO p R
          (.rule k) (L, outO, f)).1 j)) ∧
    (∀ q, ¬ InBlock o (Module.childTotal children) q →
      ((Module.ruleItem B.rules.length idx).foldl
        (fun acc item => B.runItem .fjfj (leafInv O ch) sub envB [] RT item acc)
        (LT, outT, fT)).1 q = LT q) ∧
    (body.runItem .fjfj (fun j => Module.invoker .fjfj O S[j].1 (children j)) subO envO p R
      (.rule k) (L, outO, f)).2.1 = outO ∧
    ((Module.ruleItem B.rules.length idx).foldl
        (fun acc item => B.runItem .fjfj (leafInv O ch) sub envB [] RT item acc)
        (LT, outT, fT)).2.1 = outT ∧
    ((Module.ruleItem B.rules.length idx).foldl
        (fun acc item => B.runItem .fjfj (leafInv O ch) sub envB [] RT item acc)
        (LT, outT, fT)).2.2.forget =
      (fT₀ ++ (body.runItem .fjfj (fun j => Module.invoker .fjfj O S[j].1 (children j)) subO envO p
        R (.rule k) (L, outO, f)).2.2).forget := by
  subst hidx
  have hr := hrules k.val (by simp only [Module.ruleCount]; omega)
  rw [Module.flatRules_own T body children p o k.val k.isLt, List.getElem?_eq_some_iff] at hr
  obtain ⟨hlt, hrk⟩ := hr
  have hsim := nodeSim RT LT (.node body children) o hpl R L hR hL body.rules[k].body .nil
    Body.ChildLog.empty [] [] Body.ChildLog.empty [] [] (Pre.empty hpl)
  simp only [Module.ruleItem, dite_eq_left hlt, List.foldl_cons, List.foldl_nil, Body.runItem,
    Fin.getElem_fin, hrk, List.nil_append, String.intercalate_singleton]
  refine Agree.byCases hsim ?_ ?_
  · -- the rule failed in both
    intro e e'
    exact ⟨hL, fun _ _ => rfl, rfl, rfl, by simp_all [Fired.append_fail]⟩
  · -- the rule fired in both: the flat log is the tree's, appended
    rintro ⟨v, ℓ, α, β⟩ ⟨vT, ℓT, αT, βT⟩ ⟨-, hstep⟩
    dsimp only at hstep ⊢
    exact ⟨fun j => LogAt.append (children j) _ (hpl j) LT ℓT (L j) (ℓ j) (hL j) (hstep.log j),
      fun q hq => by
        rw [Body.ChildLog.append, hstep.frameLog q hq]; exact Module.Log.append_empty _ _,
      rfl, rfl,
      by simp_all [Fired.append_fire]⟩

/-- How a run of a node's schedule from `(L, out, f)` and the run of the
items standing for it in the flat module from `(LT, outT, fT)` relate, when
the flat run started from `LT₀`, `outT₀` and `fT₀` and the node's from
nothing: the flat log holds the node's children's logs, nothing outside
the children's blocks changed, the flat run's outputs did not change,
and its rules are the node's after `fT₀`. -/
structure SchedRel {T S : Scope} (ch : (p : Fin T.length) → Module T[p].2)
    (children : (j : Fin S.length) → Module S[j].2) (o : Nat) {I₀ I : Interface}
    (LT₀ : Body.ChildLog ch) (outT₀ : TickOut I₀) (fT₀ : Fired)
    (a : Body.ChildLog children × TickOut I × Fired) (b : Body.ChildLog ch × TickOut I₀ × Fired) :
    Prop where
  log : ∀ j, Module.LogAt ch b.1 (children j) (o + Module.childStart children j) (a.1 j)
  frame : ∀ q, ¬ InBlock o (Module.childTotal children) q → b.1 q = LT₀ q
  out : b.2.1 = outT₀
  fired : b.2.2.forget = (fT₀ ++ a.2.2).forget

/-- The tree's schedule of a subtree and the items standing for it in the
flat module's schedule, run by the flat module's body `B`. -/
def SchedSim {T : Scope} {ch : (p : Fin T.length) → Module T[p].2} {O : Oracle}
    (RT : Body.ChildState O ch) (B : Body T)
    (sub : (p : Fin T.length) → (ch p).State O → (ch p).Log → (ch p).Log × Fired)
    (envB : Option (TickEnv B.iface)) (c : String) : {I : Interface} → Module I → Prop
  | _, .reg _ => True
  | _, .mem _ => True
  | _, .extern _ _ _ => True
  | _, @Module.node S body children =>
    ∀ (o ro : Nat) (p : List String), Placed ch (.node body children) o →
      RulesAt B.rules (.node body children) p o ro →
      ∀ (R : Body.ChildState O children), Module.StateAt O ch RT (.node body children) o R →
      ∀ (L : Body.ChildLog children) (LT : Body.ChildLog ch) (outT : TickOut B.iface) (fT : Fired),
      Module.LogAt ch LT (.node body children) o L →
      SchedRel ch children o LT outT fT
        (Module.runSchedule .fjfj O c (.node body children) none p R L)
        (((Module.node body children).subSchedule T B.iface B.rules.length c ro).foldl
          (fun acc item => B.runItem .fjfj (leafInv O ch) sub envB [] RT item acc) (LT, outT, fT))

theorem subSchedule_leaf (T : Scope) (I₀ : Interface) (n : Nat) (c : String) {I : Interface}
    (M : Module I) (hM : M.isLeaf = true) (ro : Nat) : M.subSchedule T I₀ n c ro = [] := by
  cases M <;> first | rfl | cases hM

theorem runSchedule_leaf (mode : Mode) (O : Oracle) (c : String) {I : Interface} (M : Module I)
    (hM : M.isLeaf = true) (env : Option (TickEnv I)) (p : List String) (s : M.State O)
    (l : M.Log) : M.runSchedule mode O c env p s l = (l, TickOut.empty I, Fired.empty) := by
  cases M <;> first | rfl | cases hM

/-- A child's schedule, run where an `inst` item says. -/
theorem inst_sub {T : Scope} {ch : (p : Fin T.length) → Module T[p].2} {O : Oracle}
    (RT : Body.ChildState O ch) (B : Body T)
    (sub : (p : Fin T.length) → (ch p).State O → (ch p).Log → (ch p).Log × Fired)
    (envB : Option (TickEnv B.iface)) (c : String) {I : Interface} (M : Module I)
    (ihM : SchedSim RT B sub envB c M) (o ro : Nat) (p : List String) (hpl : Placed ch M o)
    (hrules : RulesAt B.rules M p o ro) (s : M.State O) (hs : Module.StateAt O ch RT M o s)
    (l : M.Log) (LT : Body.ChildLog ch) (outT : TickOut B.iface) (fT : Fired)
    (hl : Module.LogAt ch LT M o l) :
    Module.LogAt ch ((M.subSchedule T B.iface B.rules.length c ro).foldl
        (fun acc item => B.runItem .fjfj (leafInv O ch) sub envB [] RT item acc) (LT, outT, fT)).1
      M o (M.runSchedule .fjfj O c none p s l).1 ∧
    (∀ q, ¬ InBlock o M.size q → ((M.subSchedule T B.iface B.rules.length c ro).foldl
        (fun acc item => B.runItem .fjfj (leafInv O ch) sub envB [] RT item acc)
        (LT, outT, fT)).1 q =
      LT q) ∧
    ((M.subSchedule T B.iface B.rules.length c ro).foldl
        (fun acc item => B.runItem .fjfj (leafInv O ch) sub envB [] RT item acc)
        (LT, outT, fT)).2.1 =
      outT ∧
    ((M.subSchedule T B.iface B.rules.length c ro).foldl
        (fun acc item => B.runItem .fjfj (leafInv O ch) sub envB [] RT item acc)
        (LT, outT, fT)).2.2.forget =
      (fT ++ (M.runSchedule .fjfj O c none p s l).2.2).forget := by
  cases hM : M.isLeaf
  · cases M with
    | node body children =>
      have h := ihM o ro p hpl hrules s hs l LT outT fT hl
      refine ⟨h.log, fun q hq => h.frame q fun h' => hq ?_, h.out, h.fired⟩
      have := Module.size_node body children
      unfold InBlock at h' ⊢; omega
    | _ => cases hM
  · rw [subSchedule_leaf T B.iface B.rules.length c M hM ro, runSchedule_leaf .fjfj O c M hM]
    exact ⟨hl, fun _ _ => rfl, rfl, by simp⟩

/-- The schedule simulation holds for every module. -/
theorem schedSim {T : Scope} {ch : (p : Fin T.length) → Module T[p].2} {O : Oracle}
    (RT : Body.ChildState O ch) (B : Body T)
    (sub : (p : Fin T.length) → (ch p).State O → (ch p).Log → (ch p).Log × Fired)
    (envB : Option (TickEnv B.iface)) (c : String) {I : Interface} (M : Module I) :
    SchedSim RT B sub envB c M := by
  induction M with
  | reg r => trivial
  | mem m => trivial
  | extern e I args => trivial
  | @node S body children ih =>
    intro o ro p hpl hrules R hR L LT outT fT hL
    simp only [Module.runSchedule, Module.subSchedule, List.foldl_flatMap]
    refine List.foldl_rel (r := SchedRel ch children o LT outT fT)
      ⟨hL, fun _ _ => rfl, rfl, by simp⟩ ?_
    intro x _ a b hab
    obtain ⟨La, outa, fa⟩ := a
    obtain ⟨Lb, outb, fb⟩ := b
    cases x with
    | rule k =>
      obtain ⟨h1, h2, h3, h4, h5⟩ := rule_item RT B sub envB body children _ none o ro p hpl.1
        hrules R hR k
        (ro + k.val) rfl La outa fa Lb outb fb fT hab.log hab.fired
      exact ⟨h1, fun q hq => (h2 q hq).trans (hab.frame q hq), h4.trans hab.out, h5⟩
    | inst j =>
      obtain ⟨g1, g2, g3, g4⟩ := inst_sub RT B sub envB c (children j) (ih j) _ _ (p ++ [S[j].1])
        (hpl.1 j) (hrules.child j) (R j) (hR j) (La j) Lb outb fb (hab.log j)
      simp only [Body.runItem.eq_2, Module.subItems]
      have hf := hab.fired
      refine ⟨LogAt.updateAt hab.log j g1 g2, fun q hq => ?_, g3.trans hab.out, ?_⟩
      · exact (g2 q fun h' => hq (inBlock_child children o j q h')).trans (hab.frame q hq)
      · simp_all [Fired.append_assoc]
    | value m => exact hab
    | action m => exact hab

/-! ## The environment's results -/

theorem TickOut.forget_update_values {I : Interface} (out outT : TickOut I)
    (h : outT.forget = out.forget) (m : Fin I.values.length)
    (x y : Except Failure I.values[m].ret.denote)
    (hxy : x.mapError (fun _ => Failure.abort) = y.mapError (fun _ => Failure.abort)) :
    ({ outT with values := updateAt outT.values m (some x) } : TickOut I).forget =
      ({ out with values := updateAt out.values m (some y) } : TickOut I).forget := by
  simp only [forget, mk.injEq] at h ⊢
  refine ⟨funext fun m' => ?_, h.2⟩
  by_cases hm : m' = m
  · subst hm; simp [hxy]
  · simp [updateAt_ne _ _ hm, congrFun h.1 m']

theorem TickOut.forget_update_actions {I : Interface} (out outT : TickOut I)
    (h : outT.forget = out.forget) (m : Fin I.actions.length) (x y : Except Failure Unit)
    (hxy : x.mapError (fun _ => Failure.abort) = y.mapError (fun _ => Failure.abort)) :
    ({ outT with actions := updateAt outT.actions m (some x) } : TickOut I).forget =
      ({ out with actions := updateAt out.actions m (some y) } : TickOut I).forget := by
  simp only [forget, mk.injEq] at h ⊢
  refine ⟨h.1, funext fun m' => ?_⟩
  by_cases hm : m' = m
  · subst hm; simp [hxy]
  · simp [updateAt_ne _ _ hm, congrFun h.2 m']

/-! ## The top node's schedule -/

/-- How a run of the top node's schedule and the flat module's relate: the
flat log holds the children's logs, and the outputs and the rules agree
up to why things failed. -/
structure TopRel {T S : Scope} (ch : (p : Fin T.length) → Module T[p].2)
    (children : (j : Fin S.length) → Module S[j].2) {I : Interface}
    (a : Body.ChildLog children × TickOut I × Fired) (b : Body.ChildLog ch × TickOut I × Fired) :
    Prop where
  log : ∀ j, Module.LogAt ch b.1 (children j) (0 + Module.childStart children j) (a.1 j)
  out : b.2.1.forget = a.2.1.forget
  fired : b.2.2.forget = a.2.2.forget

theorem placed_children₀ {S : Scope} (children : (j : Fin S.length) → Module S[j].2)
    (j : Fin S.length) :
    Placed (flatChildren children) (children j) (0 + Module.childStart children j) := by
  rw [Nat.zero_add]; exact placed_children children j

/-- The environment reads an output: the same in the tree and in the flat module. -/
theorem top_value {S : Scope} {O : Oracle} (body : Body S)
    (children : (j : Fin S.length) → Module S[j].2)
    (subO : (j : Fin S.length) → (children j).State O → (children j).Log → (children j).Log × Fired)
    (sub : (k : Fin (flatScope children).length) → (flatChildren children k).State O →
      (flatChildren children k).Log → (flatChildren children k).Log × Fired)
    (env : TickEnv body.iface) (R : Body.ChildState O children)
    (RT : Body.ChildState O (flatChildren children))
    (hR : ∀ j, Module.StateAt O (flatChildren children) RT (children j)
      (0 + Module.childStart children j) (R j))
    (sched : Fin S.length → List (SchedItem (flatScope children) body.iface
      (flatRulesOf body children).length))
    (m : Fin body.iface.values.length) (a : Body.ChildLog children × TickOut body.iface × Fired)
    (b : Body.ChildLog (flatChildren children) × TickOut body.iface × Fired)
    (hab : TopRel (flatChildren children) children a b) :
    TopRel (flatChildren children) children
      (body.runItem .fjfj (fun j => Module.invoker .fjfj O S[j].1 (children j)) subO (some env) [] R
        (.value m) a)
      ((Module.topItems sched (.value m)).foldl (fun acc item =>
        (flatBody body children).runItem .fjfj (leafInv O (flatChildren children)) sub (some env) []
          RT item acc) b) := by
  show TopRel _ _ _ ((flatBody body children).runItem .fjfj (leafInv O (flatChildren children)) sub
    (some env) [] RT (.value m) b)
  obtain ⟨La, outa, fa⟩ := a
  obtain ⟨Lb, outb, fb⟩ := b
  have hsim := nodeSim RT Lb (.node body children) 0 (placed_children₀ children) R La hR hab.log
    (body.values m) (.cons (env.values m) .nil) Body.ChildLog.empty [] [] Body.ChildLog.empty [] []
    (Pre.empty (placed_children₀ children))
  simp only [Body.runItem, Body.cycleValue, flatBody]
  refine Agree.byCases hsim ?_ ?_
  · -- the method failed in both
    exact fun _ _ => ⟨hab.log, TickOut.forget_update_values _ _ hab.out m _ _ rfl, hab.fired⟩
  · rintro ⟨v, ℓ, α, β⟩ ⟨vT, ℓT, αT, βT⟩ ⟨hv, hstep⟩
    dsimp only at hv hstep ⊢
    by_cases hα : α = []
    · -- no action call: the method's log is appended in both, and its result told
      obtain rfl := hα
      obtain rfl := hstep.same.mp rfl
      rw [(Body.firstCalled_eq_none _).mpr rfl, (Body.firstCalled_eq_none _).mpr rfl]
      exact ⟨fun j => LogAt.append (children j) _ (placed_children₀ children j) Lb ℓT (La j) (ℓ j)
        (hab.log j) (hstep.log j), TickOut.forget_update_values _ _ hab.out m _ _ (by rw [hv]),
        hab.fired⟩
    · -- an action call: the read fails in both
      obtain ⟨j, hj⟩ := Option.ne_none_iff_exists'.mp (mt (Body.firstCalled_eq_none α).mp hα)
      obtain ⟨k, hk⟩ := Option.ne_none_iff_exists'.mp
        (mt (Body.firstCalled_eq_none αT).mp (mt hstep.same.mpr hα))
      rw [hj, hk]
      exact ⟨hab.log, TickOut.forget_update_values _ _ hab.out m _ _ rfl, hab.fired⟩

/-- The environment drives an input: the same in the tree and in the flat module. -/
theorem top_action {S : Scope} {O : Oracle} (body : Body S)
    (children : (j : Fin S.length) → Module S[j].2)
    (subO : (j : Fin S.length) → (children j).State O → (children j).Log → (children j).Log × Fired)
    (sub : (k : Fin (flatScope children).length) → (flatChildren children k).State O →
      (flatChildren children k).Log → (flatChildren children k).Log × Fired)
    (env : TickEnv body.iface) (R : Body.ChildState O children)
    (RT : Body.ChildState O (flatChildren children))
    (hR : ∀ j, Module.StateAt O (flatChildren children) RT (children j)
      (0 + Module.childStart children j) (R j))
    (sched : Fin S.length → List (SchedItem (flatScope children) body.iface
      (flatRulesOf body children).length))
    (m : Fin body.iface.actions.length) (a : Body.ChildLog children × TickOut body.iface × Fired)
    (b : Body.ChildLog (flatChildren children) × TickOut body.iface × Fired)
    (hab : TopRel (flatChildren children) children a b) :
    TopRel (flatChildren children) children
      (body.runItem .fjfj (fun j => Module.invoker .fjfj O S[j].1 (children j)) subO (some env) [] R
        (.action m) a)
      ((Module.topItems sched (.action m)).foldl (fun acc item =>
        (flatBody body children).runItem .fjfj (leafInv O (flatChildren children)) sub (some env) []
          RT item acc) b) := by
  show TopRel _ _ _ ((flatBody body children).runItem .fjfj (leafInv O (flatChildren children)) sub
    (some env) [] RT (.action m) b)
  obtain ⟨La, outa, fa⟩ := a
  obtain ⟨Lb, outb, fb⟩ := b
  simp only [Body.runItem]
  cases env.actions m with
  | none => exact hab
  | some v =>
    have hsim := nodeSim RT Lb (.node body children) 0 (placed_children₀ children) R La hR hab.log
      (body.actions m) (.cons v .nil) Body.ChildLog.empty [] [] Body.ChildLog.empty [] []
      (Pre.empty (placed_children₀ children))
    simp only [Body.cycleAction, flatBody]
    refine Agree.byCases hsim ?_ ?_
    · -- the method failed in both
      exact fun _ _ => ⟨hab.log, TickOut.forget_update_actions _ _ hab.out m _ _ rfl, hab.fired⟩
    · -- it succeeded in both: its log is appended
      rintro ⟨v', ℓ, α, β⟩ ⟨vT, ℓT, αT, βT⟩ ⟨-, hstep⟩
      exact ⟨fun j => LogAt.append (children j) _ (placed_children₀ children j) Lb ℓT (La j) (ℓ j)
        (hab.log j) (hstep.log j), TickOut.forget_update_actions _ _ hab.out m _ _ rfl, hab.fired⟩

/-- A rule of the top node: the same in the tree and in the flat module. -/
theorem top_rule {S : Scope} {O : Oracle} (body : Body S)
    (children : (j : Fin S.length) → Module S[j].2)
    (subO : (j : Fin S.length) → (children j).State O → (children j).Log → (children j).Log × Fired)
    (sub : (k : Fin (flatScope children).length) → (flatChildren children k).State O →
      (flatChildren children k).Log → (flatChildren children k).Log × Fired)
    (sched : Fin S.length → List (SchedItem (flatScope children) body.iface
      (flatRulesOf body children).length))
    (env : TickEnv body.iface) (R : Body.ChildState O children)
    (RT : Body.ChildState O (flatChildren children))
    (hR : ∀ j, Module.StateAt O (flatChildren children) RT (children j)
      (0 + Module.childStart children j) (R j))
    (i : Fin body.rules.length) (a : Body.ChildLog children × TickOut body.iface × Fired)
    (b : Body.ChildLog (flatChildren children) × TickOut body.iface × Fired)
    (hab : TopRel (flatChildren children) children a b) :
    TopRel (flatChildren children) children
      (body.runItem .fjfj (fun j => Module.invoker .fjfj O S[j].1 (children j)) subO (some env) [] R
        (.rule i) a)
      ((Module.topItems sched (.rule i)).foldl (fun acc item =>
        (flatBody body children).runItem .fjfj (leafInv O (flatChildren children)) sub (some env) []
          RT item acc) b) := by
  obtain ⟨La, outa, fa⟩ := a
  obtain ⟨Lb, outb, fb⟩ := b
  have hrules : RulesAt (flatBody body children).rules (.node body children) [] 0 0 := by
    intro k _; rw [Nat.zero_add]; rfl
  obtain ⟨h1, -, h3, h4, h5⟩ := rule_item RT (flatBody body children) sub (some env) body children
    subO (some env) 0 0 [] (placed_children₀ children) hrules R hR i i.val (Nat.zero_add _).symm La
    outa
    fa Lb outb fb Fired.empty hab.log (by rw [Fired.empty_append]; exact hab.fired)
  refine ⟨h1, ((congrArg TickOut.forget h4).trans hab.out).trans (congrArg TickOut.forget h3).symm,
    h5.trans (by rw [Fired.empty_append])⟩

/-- A child's schedule at the top: the same in the tree and in the flat module. -/
theorem top_inst {S : Scope} {O : Oracle} (c : String) (body : Body S)
    (children : (j : Fin S.length) → Module S[j].2)
    (sub : (k : Fin (flatScope children).length) → (flatChildren children k).State O →
      (flatChildren children k).Log → (flatChildren children k).Log × Fired)
    (env : TickEnv body.iface) (R : Body.ChildState O children)
    (RT : Body.ChildState O (flatChildren children))
    (hR : ∀ j, Module.StateAt O (flatChildren children) RT (children j)
      (0 + Module.childStart children j) (R j))
    (j : Fin S.length) (a : Body.ChildLog children × TickOut body.iface × Fired)
    (b : Body.ChildLog (flatChildren children) × TickOut body.iface × Fired)
    (hab : TopRel (flatChildren children) children a b) :
    TopRel (flatChildren children) children
      (body.runItem .fjfj (fun j => Module.invoker .fjfj O S[j].1 (children j))
        (fun j Rj Lj =>
          ((Module.runSchedule .fjfj O c (children j) none ([] ++ [S[j].1]) Rj Lj).1,
            (Module.runSchedule .fjfj O c (children j) none ([] ++ [S[j].1]) Rj Lj).2.2))
        (some env) [] R (.inst j) a)
      ((Module.topItems (fun j => (children j).subSchedule (flatScope children) body.iface
          (flatRulesOf body children).length c (Module.childRuleStart body children j))
          (.inst j)).foldl
        (fun acc item =>
          (flatBody body children).runItem .fjfj (leafInv O (flatChildren children)) sub
            (some env) [] RT item acc) b) := by
  obtain ⟨La, outa, fa⟩ := a
  obtain ⟨Lb, outb, fb⟩ := b
  have hrules : RulesAt (flatBody body children).rules (.node body children) [] 0 0 := by
    intro k _; rw [Nat.zero_add]; rfl
  have hrj := hrules.child j
  rw [Nat.zero_add (Module.childRuleStart body children j)] at hrj
  obtain ⟨g1, g2, g3, g4⟩ := inst_sub RT (flatBody body children) sub (some env) c (children j)
    (schedSim RT (flatBody body children) sub (some env) c (children j)) _ _ ([] ++ [S[j].1])
    (placed_children₀ children j) hrj (R j) (hR j) (La j) Lb outb fb (hab.log j)
  simp only [Body.runItem.eq_2, Module.topItems]
  have hf := hab.fired
  exact ⟨LogAt.updateAt hab.log j g1 g2, (congrArg TickOut.forget g3).trans hab.out,
    g4.trans (by simp [hf])⟩

theorem foldl_rel_flatMap {α β γ δ : Type _} {R : β → γ → Prop} {f : β → α → β}
    {g : γ → δ → γ} (t : α → List δ) (l : List α) {b : β} {c : γ} (h0 : R b c)
    (h : ∀ x ∈ l, ∀ b c, R b c → R (f b x) ((t x).foldl g c)) :
    R (l.foldl f b) ((l.flatMap t).foldl g c) := by
  rw [List.foldl_flatMap]; exact List.foldl_rel h0 h

/-- The schedule of the top node, in the tree and in the flat module. -/
theorem topSched {S : Scope} (O : Oracle) (body : Body S)
    (children : (j : Fin S.length) → Module S[j].2) (c : String) (env : TickEnv body.iface)
    (R : Body.ChildState O children) (L : Body.ChildLog children)
    (LT : Body.ChildLog (flatChildren children))
    (hL : ∀ j, Module.LogAt (flatChildren children) LT (children j)
      (0 + Module.childStart children j) (L j)) :
    TopRel (flatChildren children) children
      (Module.runSchedule .fjfj O c (.node body children) (some env) [] R L)
      (Module.runSchedule .fjfj O c (Module.node body children).flatten (some env) []
        ((Module.node body children).flatState O R) LT) := by
  have hR : ∀ j, Module.StateAt O (flatChildren children)
      ((Module.node body children).flatState O R) (children j)
      (0 + Module.childStart children j) (R j) := fun j => by
    rw [Nat.zero_add]; exact Module.stateAt_flatState O body children R j
  simp only [Module.flatten, Module.runSchedule]
  refine foldl_rel_flatMap _ _ ⟨hL, rfl, rfl⟩ ?_
  intro x _ a b hab
  cases x with
  | rule i => exact top_rule body children _ _ _ env R _ hR i a b hab
  | inst j => exact top_inst c body children _ env R _ hR j a b hab
  | value m => exact top_value body children _ _ env R _ hR _ m a b hab
  | action m => exact top_action body children _ _ env R _ hR _ m a b hab

/-! ## Ticks -/

/-- One tick of a module's flattening is one tick of the module: the
flattening's schedule from the flattened state ends with the flattened
log, the same outputs and the same rules fired and failed (up to why they
failed), and its commit is the flattened commit. -/
theorem Module.flatten_tick {I : Interface} (M : Module I) (O : Oracle) (c : String)
    (env : TickEnv I) (R : M.State O) (rdecls : List ResetDecl) (resets : String → Bool) :
    (M.flatten.runSchedule .fjfj O c (some env) [] (M.flatState O R) (Log.empty M.flatten)).1 =
        M.flatLog (M.runSchedule .fjfj O c (some env) [] R (Log.empty M)).1 ∧
      (M.flatten.runSchedule .fjfj O c (some env) [] (M.flatState O R)
          (Log.empty M.flatten)).2.1.forget =
        (M.runSchedule .fjfj O c (some env) [] R (Log.empty M)).2.1.forget ∧
      (M.flatten.runSchedule .fjfj O c (some env) [] (M.flatState O R)
          (Log.empty M.flatten)).2.2.forget =
        (M.runSchedule .fjfj O c (some env) [] R (Log.empty M)).2.2.forget ∧
      M.flatten.commit O c rdecls resets (M.flatState O R)
          (M.flatten.runSchedule .fjfj O c (some env) [] (M.flatState O R)
            (Log.empty M.flatten)).1 =
        M.flatState O
          (M.commit O c rdecls resets R
            (M.runSchedule .fjfj O c (some env) [] R (Log.empty M)).1) := by
  cases M with
  | node body children =>
    -- the top node's schedule (`topSched`), then the commit at every leaf
    have h := topSched O body children c env R (Log.empty (.node body children))
      (Log.empty (Module.node body children).flatten)
      fun j => LogAt.empty (children j) _ (placed_children₀ children j)
    have hlog := h.log
    simp only [Nat.zero_add] at hlog
    refine ⟨Module.eq_flatLog body children _ _ hlog, h.out, h.fired, ?_⟩
    apply Module.eq_flatState
    intro j
    exact StateAt.commit c rdecls resets (children j) _ (placed_children children j) _ _ (R j) _
      (Module.stateAt_flatState O body children R j) (hlog j)
  | _ => exact ⟨rfl, rfl, rfl, rfl⟩

end Tuna
