-- SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
-- SPDX-License-Identifier: Apache-2.0

module

public import Tuna.Semantics.Kernel
public import Tuna.Semantics.Force
public import Tuna.Proofs.IR
public import Tuna.Proofs.Tactics

/-!
# Lemmas of the semantics

What the proofs use about states, the kernel and the cycle semantics
(`Tuna.Semantics.State`, `Tuna.Semantics.Kernel`, `Tuna.Semantics.Cycle`),
which no definition needs: `updateAt`, results that agree up to failures
(`Agree`), and both semantics one constructor at a time.
-/

@[expose] public section

namespace Tuna

/-! ## Lemmas of `Tuna.Semantics.State` -/

/-! ### Memories -/

@[simp, grind =] theorem Mem.update_same {m : Mem} (s : m.Contents) (a : BitVec m.addr)
    (d : BitVec m.data) : Mem.update s a d a = d := by
  simp [Mem.update]

@[grind =]
theorem Mem.update_ne {m : Mem} (s : m.Contents) {a a' : BitVec m.addr} (d : BitVec m.data)
    (h : a' ≠ a) : Mem.update s a d a' = s a' := by
  simp [Mem.update, h]

/-- Writing `a ++ d` writes `d` at `a`. -/
@[simp, grind =] theorem Mem.write_append {m : Mem} (s : m.Contents) (a : BitVec m.addr)
    (d : BitVec m.data) : Mem.write s (a ++ d) = Mem.update s a d := by
  simp [Mem.write]

/-! ### States of module trees -/

@[simp, grind =] theorem updateAt_same {n : Nat} {β : Fin n → Sort _} (f : (k : Fin n) → β k)
    (j : Fin n) (v : β j) : updateAt f j v j = v := by
  simp [updateAt]

@[grind =] theorem updateAt_ne {n : Nat} {β : Fin n → Sort _} (f : (k : Fin n) → β k) {j k : Fin n}
    (v : β j) (h : k ≠ j) : updateAt f j v k = f k := by
  simp [updateAt, h]

/-- Replacing a value by itself changes nothing. -/
@[simp, grind =] theorem updateAt_self {n : Nat} {β : Fin n → Sort _} (f : (k : Fin n) → β k)
    (j : Fin n) : updateAt f j (f j) = f := by
  funext k
  by_cases h : k = j
  · subst h; exact updateAt_same f k (f k)
  · exact updateAt_ne f (f j) h

/-- Replacing a value twice keeps the second. -/
theorem updateAt_updateAt {n : Nat} {β : Fin n → Sort _} (f : (k : Fin n) → β k) (j : Fin n)
    (a b : β j) : updateAt (updateAt f j a) j b = updateAt f j b := by
  funext k
  by_cases k = j <;> grind

/-- Related functions stay related when related values replace theirs at
one place. -/
theorem rel_updateAt {n : Nat} {β₁ β₂ : Fin n → Type} (R : (j : Fin n) → β₁ j → β₂ j → Prop)
    (f₁ : (j : Fin n) → β₁ j) (f₂ : (j : Fin n) → β₂ j) (j : Fin n) (a : β₁ j) (b : β₂ j)
    (hf : ∀ k, R k (f₁ k) (f₂ k)) (hab : R j a b) :
    ∀ k, R k (updateAt f₁ j a k) (updateAt f₂ j b k) := by
  intro k
  by_cases k = j <;> grind

/-! ### Results that agree up to failures

What the proofs about `flatten`, `compile` and the optimizations compare
(`Agree`): both results failed, or both succeeded with results related by
`r`. Agreement is preserved by `bind` and `map` on either side, weakened
by `mono`, swapped, and taken apart by `byCases` and `of_ok`. -/

namespace Agree

variable {ε A B C D : Type}

theorem bind {r : A → B → Prop} {r' : C → D → Prop} {x : Except ε A} {y : Except ε B}
    (h : Agree r x y) {f : A → Except ε C} {g : B → Except ε D}
    (hfg : ∀ a b, r a b → Agree r' (f a) (g b)) : Agree r' (x.bind f) (y.bind g) := by
  cases x <;> cases y <;> first | exact hfg _ _ h | exact h | trivial

theorem map {r : A → B → Prop} {r' : C → D → Prop} {x : Except ε A} {y : Except ε B}
    (h : Agree r x y) {f : A → C} {g : B → D} (hfg : ∀ a b, r a b → r' (f a) (g b)) :
    Agree r' (x.map f) (y.map g) := by
  cases x <;> cases y <;> first | exact hfg _ _ h | exact h | trivial

theorem map_right {r : A → B → Prop} {r' : A → C → Prop} {x : Except ε A} {y : Except ε B}
    (h : Agree r x y) {g : B → C} (hg : ∀ a b, r a b → r' a (g b)) : Agree r' x (y.map g) := by
  cases x <;> cases y <;> first | exact hg _ _ h | exact h | trivial

theorem map_left {r : A → B → Prop} {r' : C → B → Prop} {x : Except ε A} {y : Except ε B}
    (h : Agree r x y) {f : A → C} (hf : ∀ a b, r a b → r' (f a) b) : Agree r' (x.map f) y := by
  cases x <;> cases y <;> first | exact hf _ _ h | exact h | trivial

theorem map_mapError_right {r : A → B → Prop} {r' : A → C → Prop} {x : Except ε A}
    {y : Except ε B} (h : Agree r x y) (f : ε → ε) {g : B → C}
    (hg : ∀ a b, r a b → r' a (g b)) : Agree r' x ((y.mapError f).map g) := by
  cases x <;> cases y <;> first | exact hg _ _ h | exact h | trivial

theorem mapError_left {r : A → B → Prop} {x : Except ε A} {y : Except ε B} (f : ε → ε) :
    Agree r (x.mapError f) y ↔ Agree r x y := by
  cases x <;> cases y <;> exact Iff.rfl

theorem mono {r r' : A → B → Prop} {x : Except ε A} {y : Except ε B} (h : Agree r x y)
    (hr : ∀ a b, r a b → r' a b) : Agree r' x y := by
  cases x <;> cases y <;> first | exact hr _ _ h | exact h | trivial

theorem refl (x : Except ε A) : Agree Eq x x := by
  cases x <;> first | trivial | exact rfl

theorem congr {r : A → B → Prop} {x x' : Except ε A} {y y' : Except ε B} (hx : x = x')
    (hy : y = y') (h : Agree r x' y') : Agree r x y := hx ▸ hy ▸ h

theorem swap {r : A → B → Prop} {x : Except ε A} {y : Except ε B} (h : Agree r x y) :
    Agree (fun b a => r a b) y x := by
  cases x <;> cases y <;> first | exact h | trivial

theorem swap_map {r : A → B → Prop} {r' : C → D → Prop} {x : Except ε A} {y : Except ε B}
    (h : Agree r x y) {f : B → C} {g : A → D} (hfg : ∀ a b, r a b → r' (f b) (g a)) :
    Agree r' (y.map f) (x.map g) := by
  cases x <;> cases y <;> first | exact hfg _ _ h | exact h | trivial

theorem error_left {r : A → B → Prop} {f : ε} {y : Except ε B} :
    Agree r (.error f) y ↔ ∃ g, y = .error g := by
  cases y <;> simp [Agree]

/-- A success agrees only with a success. -/
theorem of_ok {r : A → B → Prop} {a : A} {y : Except ε B} (h : Agree r (.ok a) y) :
    ∃ b, y = .ok b ∧ r a b := by
  cases y <;> simp_all [Agree]

/-- A case analysis on two results that agree: both failed, or both
succeeded with related results. The goal is abstracted over both. -/
@[elab_as_elim]
theorem byCases {r : A → B → Prop} {motive : Except ε A → Except ε B → Prop} {x : Except ε A}
    {y : Except ε B} (h : Agree r x y) (error : ∀ e e', motive (.error e) (.error e'))
    (ok : ∀ a b, r a b → motive (.ok a) (.ok b)) : motive x y := by
  cases x <;> cases y <;> simp only [Agree] at h
  · exact error _ _
  · exact ok _ _ h

end Agree

theorem Except.bind_eq_ok {ε A B : Type} {x : Except ε A} {f : A → Except ε B} {b : B} :
    x.bind f = .ok b ↔ ∃ a, x = .ok a ∧ f a = .ok b := by
  cases x <;> simp [Except.bind]

theorem Except.map_eq_ok {ε A B : Type} {x : Except ε A} {f : A → B} {b : B} :
    x.map f = .ok b ↔ ∃ a, x = .ok a ∧ f a = b := by
  cases x <;> simp [Except.map]

/-! ## Lemmas of `Tuna.Semantics.Kernel` -/

namespace Module

variable {mode : Mode} {O : Oracle} {I : Interface}

@[simp, grind =] theorem denot_reg (r : Reg) : (reg r).denot mode O = r.denot := rfl

@[simp, grind =] theorem denot_mem (m : Mem) : (mem m).denot mode O = m.denot := rfl

@[simp, grind =] theorem denot_extern (name : String) (I : Interface) (args : ExternArgs) :
    (extern name I args).denot mode O = O.denot name I args := rfl

@[simp, grind =] theorem denot_node {S : Scope} (body : Body S)
    (children : (j : Fin S.length) → Module S[j].2) :
    (node body children).denot mode O = body.denot mode fun j => (children j).denot mode O :=
  rfl

/-- The kernel starts where `Module.init` says. -/
theorem denot_init (M : Module I) : (M.denot mode O).init = M.init O := by
  induction M with
  | node body children ih => exact funext ih
  | _ => rfl

/-- The kernel's denotation presents a reset to every leaf: its `reset` is
`Module.reset` for the clocks `cs` when every extern of the tree has a
method on one of `cs`, and for every `cs` when the tree has no extern. A
design does not reset through it but with `Design.reset`, which presents
a reset only to the externs with a method on one of the clocks the design
declares it on. -/
theorem denot_reset (M : Module I) (cs : List String)
    (h : ∀ x ∈ M.externs, cs.any x.2.2.1.hasClock = true) :
    (M.denot mode O).reset = M.reset O cs := by
  induction M with
  | extern name J args =>
    -- an extern with a method on one of `cs` is reset by its meaning
    funext rs s
    simp [Module.reset, h ([], name, J, args) (List.mem_singleton_self _)]
  | @node S body children ih =>
    -- a node, child by child: the children's externs are the node's
    funext rs s
    refine funext fun j => congrFun (congrFun (ih j fun x hx => ?_) rs) (s j)
    have hm : (S[j].1 :: x.1, x.2) ∈ (node body children).externs := by
      simp only [Module.externs, List.mem_flatMap, List.mem_map]
      exact ⟨j, List.mem_finRange j, x, hx, rfl⟩
    exact h (S[j].1 :: x.1, x.2) hm
  | _ => rfl

/-- The kernel prints states as `Module.format` does. -/
theorem denot_format (M : Module I) : (M.denot mode O).format = M.format O := by
  induction M with
  | node body children ih =>
    funext s
    show formatRecord _ = formatRecord _
    congr 1
    exact List.map_congr_left fun j _ => congrArg (Prod.mk _) (congrFun (ih j) (s j))
  | _ => rfl

end Module

/-! ### The kernel, one constructor at a time -/

namespace Body

theorem eval_let {S : Scope} (mode : Mode) (subs : (j : Fin S.length) → Denot S[j].2)
    (s : State subs) {Γ : Ctx} {σ τ : Ty} (x : String) (e : Action S Γ σ)
    (body : Action S ((x, σ) :: Γ) τ) (ρ : Env Γ) (α : Written subs) (β : Called S) :
    eval mode subs s (.let_ x e body) ρ α β =
      (eval mode subs s e ρ α β).bind fun r => eval mode subs s body (.cons r.1 ρ) r.2.1 r.2.2 := by
  simp only [eval]; split <;> simp_all [Except.bind]

theorem eval_seq {S : Scope} (mode : Mode) (subs : (j : Fin S.length) → Denot S[j].2)
    (s : State subs) {Γ : Ctx} {τ : Ty} (a : Action S Γ .unit) (b : Action S Γ τ) (ρ : Env Γ)
    (α : Written subs) (β : Called S) :
    eval mode subs s (.seq a b) ρ α β =
      (eval mode subs s a ρ α β).bind fun r => eval mode subs s b ρ r.2.1 r.2.2 := by
  simp only [eval, Except.bind]; split <;> grind only

theorem eval_ite {S : Scope} (mode : Mode) (subs : (j : Fin S.length) → Denot S[j].2)
    (s : State subs) {Γ : Ctx} {τ : Ty} (c : Action S Γ .bool) (t e : Action S Γ τ) (ρ : Env Γ)
    (α : Written subs) (β : Called S) :
    eval mode subs s (.ite c t e) ρ α β =
      (eval mode subs s c ρ α β).bind fun r =>
        if r.1 = 1#1 then eval mode subs s t ρ r.2.1 r.2.2
        else eval mode subs s e ρ r.2.1 r.2.2 := by
  rcases h : eval mode subs s c ρ α β with _ | ⟨_, _, _⟩ <;> simp [eval, h, Except.bind]

theorem eval_unop {S : Scope} (mode : Mode) (subs : (j : Fin S.length) → Denot S[j].2)
    (s : State subs) {Γ : Ctx} {σ τ : Ty} (op : Unop σ τ) (a : Action S Γ σ) (ρ : Env Γ)
    (α : Written subs) (β : Called S) :
    eval mode subs s (.unop op a) ρ α β =
      (eval mode subs s a ρ α β).map fun r => (op.eval r.1, r.2) := by
  simp only [eval]; split <;> simp_all [Except.map]

theorem eval_binop {S : Scope} (mode : Mode) (subs : (j : Fin S.length) → Denot S[j].2)
    (s : State subs) {Γ : Ctx} {σ₁ σ₂ τ : Ty} (op : Binop σ₁ σ₂ τ) (a : Action S Γ σ₁)
    (b : Action S Γ σ₂) (ρ : Env Γ) (α : Written subs) (β : Called S) :
    eval mode subs s (.binop op a b) ρ α β =
      (eval mode subs s a ρ α β).bind fun r =>
        (eval mode subs s b ρ r.2.1 r.2.2).map fun r' => (op.eval r.1 r'.1, r'.2) := by
  simp only [eval]; split <;> simp_all [Except.bind] <;> split <;> simp_all [Except.map]

theorem eval_callValue {S : Scope} (subs : (j : Fin S.length) → Denot S[j].2)
    (s : State subs) {Γ : Ctx} (j : Fin S.length) (m : Fin S[j].2.values.length)
    (arg : Action S Γ S[j].2.values[m].arg) (ρ : Env Γ) (α : Written subs) (β : Called S) :
    eval .fjfj subs s (.callValue j m arg) ρ α β =
      (eval .fjfj subs s arg ρ α β).bind fun r =>
        (((subs j).value m (s j) r.1).mapError (.inMethod S[j].1 S[j].2.values[m].name)).map
          fun x => (x, r.2.1, (j, m.val) :: r.2.2) := by
  simp only [eval]; split <;> simp_all [Except.bind] <;> split <;>
    simp_all [Except.map, Except.mapError]

/-- `eval_callValue` in either mode: `Mode.strict` fails on a second call
of one value method. -/
theorem eval_callValue_mode {S : Scope} (mode : Mode) (subs : (j : Fin S.length) → Denot S[j].2)
    (s : State subs) {Γ : Ctx} (j : Fin S.length) (m : Fin S[j].2.values.length)
    (arg : Action S Γ S[j].2.values[m].arg) (ρ : Env Γ) (α : Written subs) (β : Called S) :
    eval mode subs s (.callValue j m arg) ρ α β =
      (eval mode subs s arg ρ α β).bind fun r =>
        if mode = .strict ∧ (j, m.val) ∈ r.2.2 then
          .error (.repeatedValueCall S[j].1 S[j].2.values[m].name)
        else
          (((subs j).value m (s j) r.1).mapError (.inMethod S[j].1 S[j].2.values[m].name)).map
            fun x => (x, r.2.1, (j, m.val) :: r.2.2) := by
  simp only [eval]; split <;> simp_all [Except.bind] <;> split <;> simp_all <;> split <;>
    simp_all [Except.map, Except.mapError]

theorem eval_callAction {S : Scope} (mode : Mode) (subs : (j : Fin S.length) → Denot S[j].2)
    (s : State subs) {Γ : Ctx} (j : Fin S.length) (m : Fin S[j].2.actions.length)
    (arg : Action S Γ S[j].2.actions[m].arg) (ρ : Env Γ) (α : Written subs) (β : Called S) :
    eval mode subs s (.callAction j m arg) ρ α β =
      (eval mode subs s arg ρ α β).bind fun r =>
        if (r.2.1 j).isSome then .error (.repeatedActionCall S[j].1)
        else (((subs j).action m (s j) r.1).mapError (.inMethod S[j].1 S[j].2.actions[m].name)).map
          fun sj => (0#0, updateAt r.2.1 j (some sj), r.2.2) := by
  simp only [eval]; split <;> simp_all [Except.bind] <;> split <;> simp_all <;> split <;>
    simp_all [Except.map, Except.mapError]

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
  unfold Grows at *
  constructor
  · intro h
    have : α₁ = α₀ := funext fun j => by grind only
    grind only
  · grind only

theorem Grows.ne {n : Nat} {β : Fin n → Type} {α₀ α₁ α₂ : (j : Fin n) → Option (β j)}
    (h₁ : Grows α₀ α₁) (h₂ : Grows α₁ α₂) (hne : α₁ ≠ α₀) : α₂ ≠ α₀ :=
  fun h => hne ((h₁.eq_iff h₂).mp h).1

theorem eval_grows {S : Scope} (mode : Mode) (subs : (j : Fin S.length) → Denot S[j].2)
    (s : State subs) {Γ : Ctx} {τ : Ty} (a : Action S Γ τ) :
    ∀ (ρ : Env Γ) (α : Written subs) (β : Called S) r, eval mode subs s a ρ α β = .ok r →
      Grows α r.2.1 := by
  induction a with
  | callAction j m arg ih =>
    -- an action call that succeeded writes only slot j, which was empty
    intro ρ α β r h
    rw [eval_callAction, Except.bind_eq_ok] at h
    obtain ⟨⟨v, α', β'⟩, hev, h⟩ := h
    split at h
    · cases h
    · obtain ⟨_, _, rfl⟩ := Except.map_eq_ok.mp h
      intro k hk
      have := ih _ _ _ _ hev k hk
      by_cases hkj : k = j
      · subst hkj; simp_all
      · simp_all [updateAt_ne]
  | _ => intro ρ α β r h; grind only [eval, Grows.refl, Grows.trans]

end Body

/-! ## Lemmas of `Tuna.Semantics.Cycle` -/

/-! ### The cycle semantics, one constructor at a time -/

namespace Body

theorem cycleEval_let {S : Scope} {O : Oracle}
    {children : (j : Fin S.length) → Module S[j].2}
    (mode : Mode) (inv : (j : Fin S.length) → Invoker O (children j)) (R : ChildState O children)
    (L : ChildLog children) {Γ : Ctx} {σ τ : Ty} (x : String) (e : Action S Γ σ)
    (body : Action S ((x, σ) :: Γ) τ) (ρ : Env Γ) (ℓ : ChildLog children) (α : List (Fin S.length))
    (β : List (Fin S.length × Nat)) :
    cycleEval mode inv R L (.let_ x e body) ρ ℓ α β =
      (cycleEval mode inv R L e ρ ℓ α β).bind fun r =>
        cycleEval mode inv R L body (.cons r.1 ρ) r.2.1 r.2.2.1 r.2.2.2 := by
  simp only [cycleEval]; split <;> simp_all [Except.bind] <;> split <;> simp_all

theorem cycleEval_seq {S : Scope} {O : Oracle}
    {children : (j : Fin S.length) → Module S[j].2}
    (mode : Mode) (inv : (j : Fin S.length) → Invoker O (children j)) (R : ChildState O children)
    (L : ChildLog children) {Γ : Ctx} {τ : Ty} (a : Action S Γ .unit) (b : Action S Γ τ) (ρ : Env Γ)
    (ℓ : ChildLog children) (α : List (Fin S.length)) (β : List (Fin S.length × Nat)) :
    cycleEval mode inv R L (.seq a b) ρ ℓ α β =
      (cycleEval mode inv R L a ρ ℓ α β).bind fun r =>
        cycleEval mode inv R L b ρ r.2.1 r.2.2.1 r.2.2.2 := by
  simp only [cycleEval]; split <;> simp_all [Except.bind] <;> split <;> simp_all

theorem cycleEval_ite {S : Scope} {O : Oracle}
    {children : (j : Fin S.length) → Module S[j].2}
    (mode : Mode) (inv : (j : Fin S.length) → Invoker O (children j)) (R : ChildState O children)
    (L : ChildLog children) {Γ : Ctx} {τ : Ty} (c : Action S Γ .bool) (t e : Action S Γ τ)
    (ρ : Env Γ)
    (ℓ : ChildLog children) (α : List (Fin S.length)) (β : List (Fin S.length × Nat)) :
    cycleEval mode inv R L (.ite c t e) ρ ℓ α β =
      (cycleEval mode inv R L c ρ ℓ α β).bind fun r =>
        if r.1 = 1#1 then cycleEval mode inv R L t ρ r.2.1 r.2.2.1 r.2.2.2
        else cycleEval mode inv R L e ρ r.2.1 r.2.2.1 r.2.2.2 := by
  simp only [cycleEval]; split <;> simp_all [Except.bind] <;> split <;> simp_all

theorem cycleEval_unop {S : Scope} {O : Oracle}
    {children : (j : Fin S.length) → Module S[j].2}
    (mode : Mode) (inv : (j : Fin S.length) → Invoker O (children j)) (R : ChildState O children)
    (L : ChildLog children) {Γ : Ctx} {σ τ : Ty} (op : Unop σ τ) (a : Action S Γ σ) (ρ : Env Γ)
    (ℓ : ChildLog children) (α : List (Fin S.length)) (β : List (Fin S.length × Nat)) :
    cycleEval mode inv R L (.unop op a) ρ ℓ α β =
      (cycleEval mode inv R L a ρ ℓ α β).map fun r => (op.eval r.1, r.2) := by
  simp only [cycleEval]; split <;> simp_all [Except.map]

theorem cycleEval_binop {S : Scope} {O : Oracle}
    {children : (j : Fin S.length) → Module S[j].2}
    (mode : Mode) (inv : (j : Fin S.length) → Invoker O (children j)) (R : ChildState O children)
    (L : ChildLog children) {Γ : Ctx} {σ₁ σ₂ τ : Ty} (op : Binop σ₁ σ₂ τ) (a : Action S Γ σ₁)
    (b : Action S Γ σ₂) (ρ : Env Γ) (ℓ : ChildLog children) (α : List (Fin S.length))
    (β : List (Fin S.length × Nat)) :
    cycleEval mode inv R L (.binop op a b) ρ ℓ α β =
      (cycleEval mode inv R L a ρ ℓ α β).bind fun r =>
        (cycleEval mode inv R L b ρ r.2.1 r.2.2.1 r.2.2.2).map fun r' =>
          (op.eval r.1 r'.1, r'.2) := by
  simp only [cycleEval]; split <;> simp_all [Except.bind, Except.map] <;> split <;> simp_all

theorem cycleEval_callValue {S : Scope} {O : Oracle}
    {children : (j : Fin S.length) → Module S[j].2}
    (inv : (j : Fin S.length) → Invoker O (children j)) (R : ChildState O children)
    (L : ChildLog children) {Γ : Ctx} (j : Fin S.length) (m : Fin S[j].2.values.length)
    (arg : Action S Γ S[j].2.values[m].arg) (ρ : Env Γ) (ℓ : ChildLog children)
    (α : List (Fin S.length)) (β : List (Fin S.length × Nat)) :
    cycleEval .fjfj inv R L (.callValue j m arg) ρ ℓ α β =
      (cycleEval .fjfj inv R L arg ρ ℓ α β).bind fun r =>
        ((inv j).value m r.1 (R j) (L j) (r.2.1 j)).map fun x =>
          (x.2, updateAt r.2.1 j x.1, r.2.2.1, (j, m.val) :: r.2.2.2) := by
  simp only [cycleEval]; split <;> simp_all [Except.bind, Except.map] <;> split <;> simp_all

/-- `cycleEval_callValue` in either mode: `Mode.strict` fails on a second
call of one value method. -/
theorem cycleEval_callValue_mode {S : Scope} {O : Oracle}
    {children : (j : Fin S.length) → Module S[j].2}
    (mode : Mode) (inv : (j : Fin S.length) → Invoker O (children j)) (R : ChildState O children)
    (L : ChildLog children) {Γ : Ctx} (j : Fin S.length) (m : Fin S[j].2.values.length)
    (arg : Action S Γ S[j].2.values[m].arg) (ρ : Env Γ) (ℓ : ChildLog children)
    (α : List (Fin S.length)) (β : List (Fin S.length × Nat)) :
    cycleEval mode inv R L (.callValue j m arg) ρ ℓ α β =
      (cycleEval mode inv R L arg ρ ℓ α β).bind fun r =>
        if mode = .strict ∧ (j, m.val) ∈ r.2.2.2 then
          .error (.repeatedValueCall S[j].1 S[j].2.values[m].name)
        else ((inv j).value m r.1 (R j) (L j) (r.2.1 j)).map fun x =>
          (x.2, updateAt r.2.1 j x.1, r.2.2.1, (j, m.val) :: r.2.2.2) := by
  simp only [cycleEval]
  split <;> simp_all [Except.bind] <;> split <;> simp_all [Except.map] <;> split <;> simp_all

theorem cycleEval_callAction {S : Scope} {O : Oracle}
    {children : (j : Fin S.length) → Module S[j].2}
    (mode : Mode) (inv : (j : Fin S.length) → Invoker O (children j)) (R : ChildState O children)
    (L : ChildLog children) {Γ : Ctx} (j : Fin S.length) (m : Fin S[j].2.actions.length)
    (arg : Action S Γ S[j].2.actions[m].arg) (ρ : Env Γ) (ℓ : ChildLog children)
    (α : List (Fin S.length)) (β : List (Fin S.length × Nat)) :
    cycleEval mode inv R L (.callAction j m arg) ρ ℓ α β =
      (cycleEval mode inv R L arg ρ ℓ α β).bind fun r =>
        if j ∈ r.2.2.1 then .error (.repeatedActionCall S[j].1)
        else ((inv j).action m r.1 (R j) (L j) (r.2.1 j)).map fun ℓj =>
          (0#0, updateAt r.2.1 j ℓj, j :: r.2.2.1, r.2.2.2) := by
  simp only [cycleEval]
  split <;> simp_all [Except.bind] <;> split <;> simp_all [Except.map] <;> split <;> simp_all

/-- An evaluation only adds to α. -/
theorem cycleEval_alpha_prefix {S : Scope} {O : Oracle}
    {children : (j : Fin S.length) → Module S[j].2}
    (mode : Mode) (inv : (j : Fin S.length) → Invoker O (children j)) (R : ChildState O children)
    (L : ChildLog children) {Γ : Ctx} {τ : Ty} (a : Action S Γ τ) :
    ∀ (ρ : Env Γ) (ℓ : ChildLog children) (α : List (Fin S.length)) (β : List (Fin S.length × Nat))
      r, cycleEval mode inv R L a ρ ℓ α β = .ok r → ∃ ε, r.2.2.1 = ε ++ α := by
  intro ρ ℓ α β r h
  suffices α <:+ r.2.2.1 by obtain ⟨ε, h⟩ := this; exact ⟨ε, h.symm⟩
  fun_induction cycleEval mode inv R L a ρ ℓ α β
  all_goals grind [List.IsSuffix.trans, List.suffix_cons]

/-- Every instance an action records in α received an action call that is
in the action's syntax (`Action.actionCalls`), for any invokers. This is
what lets well-formedness, a statement about syntax, bound what a rule
writes. -/
theorem cycleEval_alpha {S : Scope} {O : Oracle}
    {children : (j : Fin S.length) → Module S[j].2} (mode : Mode)
    (inv : (j : Fin S.length) → Invoker O (children j)) (R : ChildState O children)
    (L : ChildLog children) {Γ : Ctx} {τ : Ty} (a : Action S Γ τ) :
    ∀ (ρ : Env Γ) (ℓ : ChildLog children) (α : List (Fin S.length)) (β : Called S) (v : τ.denote)
      (ℓ' : ChildLog children) (α' : List (Fin S.length)) (β' : Called S),
      cycleEval mode inv R L a ρ ℓ α β = .ok (v, ℓ', α', β') →
      ∀ j ∈ α', j ∈ α ∨ ∃ mm : Fin S[j].2.actions.length, (j, mm.val) ∈ a.actionCalls := by
  intro ρ ℓ α β v ℓ' α' β' h
  -- One case per equation of `cycleEval`: only an action call adds to α.
  fun_induction cycleEval mode inv R L a ρ ℓ α β generalizing ℓ' α' β'
  all_goals grind [Action.actionCalls]

end Body

/-! ### Register logs -/

namespace RegLog

variable {τ : Ty}

@[simp, grind =] theorem append_empty (l : RegLog τ) : l.append empty = l := by
  cases l; simp [append, empty]

@[simp, grind =] theorem empty_append (l : RegLog τ) : empty.append l = l := by
  cases l; simp [append, empty]

@[grind =]
theorem append_assoc (a b c : RegLog τ) : (a.append b).append c = a.append (b.append c) := by
  cases a; cases b; cases c; simp [append, Bool.or_assoc, Option.or_assoc]

end RegLog

/-! ### Memory logs -/

namespace MemLog

variable {m : Mem}

@[simp, grind =] theorem append_empty (l : MemLog m) : l.append empty = l := by
  cases l; simp [append, empty]

@[simp, grind =] theorem empty_append (l : MemLog m) : empty.append l = l := by
  cases l; simp [append, empty]

@[grind =]
theorem append_assoc (a b c : MemLog m) : (a.append b).append c = a.append (b.append c) := by
  cases a; cases b; cases c; simp [append, Bool.or_assoc, Option.or_assoc]

end MemLog

/-! ### Extern logs -/

namespace ExternLog

variable {I : Interface}

@[simp, grind =] theorem append_empty (l : ExternLog I) : l.append empty = l := by
  cases l; simp [append, empty]

@[simp, grind =] theorem empty_append (l : ExternLog I) : empty.append l = l := by
  cases l; simp [append, empty]

@[grind =]
theorem append_assoc (a b c : ExternLog I) : (a.append b).append c = a.append (b.append c) := by
  cases a; cases b; cases c; simp [append, Bool.or_assoc, Option.or_assoc]

@[grind =]
theorem anyAction_eq_false (l : ExternLog I) : l.anyAction = false ↔ ∀ k, l.wr k = none := by
  simp [anyAction]

@[grind =] theorem actionFrom_eq_none (l : ExternLog I) (m : Fin I.actions.length) :
    l.actionFrom m = none ↔ ∀ k, m ≤ k → l.wr k = none := by
  simp [actionFrom]

end ExternLog

/-! ### Module logs -/

namespace Module

@[grind =] theorem Log.append_empty : {I : Interface} → (M : Module I) → (l : M.Log) →
    l.append (Log.empty M) = l
  | _, reg _, l => RegLog.append_empty l
  | _, mem _, l => MemLog.append_empty l
  | _, extern _ _ _, l => ExternLog.append_empty l
  | _, node _ children, l => funext fun j => Log.append_empty (children j) (l j)

@[grind =] theorem Log.empty_append : {I : Interface} → (M : Module I) → (l : M.Log) →
    (Log.empty M).append l = l
  | _, reg _, l => RegLog.empty_append l
  | _, mem _, l => MemLog.empty_append l
  | _, extern _ _ _, l => ExternLog.empty_append l
  | _, node _ children, l => funext fun j => Log.empty_append (children j) (l j)

@[grind =] theorem Log.append_assoc : {I : Interface} → (M : Module I) → (a b c : M.Log) →
    (a.append b).append c = a.append (b.append c)
  | _, reg _, a, b, c => RegLog.append_assoc a b c
  | _, mem _, a, b, c => MemLog.append_assoc a b c
  | _, extern _ _ _, a, b, c => ExternLog.append_assoc a b c
  | _, node _ children, a, b, c => funext fun j => Log.append_assoc (children j) (a j) (b j) (c j)

end Module

/-! ### Schedules -/

namespace Module

/-- A register no rule touched keeps its value when no reset is asserted,
whatever the clock. -/
@[grind =] theorem commitReg_empty (r : Reg) (c : String) (R : r.ty.denote) :
    commitReg r c (fun _ => false) RegLog.empty R = R := by
  unfold commitReg
  split <;> (try split) <;> rfl

/-- A memory no rule wrote keeps its contents, whatever the clock. -/
@[grind =] theorem commitMem_empty (m : Mem) (c : String) (R : m.Contents) :
    commitMem m c MemLog.empty R = R := by
  unfold commitMem
  split <;> rfl

/-- The resets a tick presents to an extern are the asserted resets of the
tick's clock among those declared on the clocks of the extern's methods. -/
theorem externResets_eq (I : Interface) (rdecls : List ResetDecl) (c : String)
    (resets : String → Bool) :
    externResets I rdecls c resets =
      sampledResets (rdecls.filter fun d => I.hasClock d.clock) c resets := by
  unfold externResets sampledResets
  rw [List.filter_filter]
  split
  · -- `I` has a method on `c`: the resets on `c` are on the clocks of `I`
    congr 1
    apply List.filter_congr
    grind
  · -- it has none: no reset on `c` is on its clocks
    symm
    simp only [List.map_eq_nil_iff, List.filter_eq_nil_iff]
    grind

/-- Committing a memory's empty log leaves its contents as they were, for
every clock and whatever resets are asserted. -/
@[grind =] theorem commit_mem_empty (O : Oracle) (c : String) (rdecls : List ResetDecl)
    (resets : String → Bool) (m : Mem) (R : (mem m).State O) :
    (mem m).commit O c rdecls resets R (Log.empty (mem m)) = R :=
  commitMem_empty m c R

/-- A tree without rules does nothing below the top, where the
environment calls nothing: every rule item is out of range, every `inst`
item runs a child's schedule, which does nothing in turn, and every
`value` and `action` item waits for an environment. So a leaf has no
schedule to speak of: a register, a memory, an extern, or a node with
neither children nor rules, such as a flattening's token. -/
theorem runSchedule_rules_nil (mode : Mode) (O : Oracle) (c : String) {I : Interface}
    (M : Module I) (hM : M.rules = []) (path : List String) (R : M.State O) (L : M.Log) :
    M.runSchedule mode O c none path R L = (L, TickOut.empty I, Fired.empty) := by
  induction M generalizing path with
  | @node S body children ih =>
    simp only [rules, List.append_eq_nil_iff, List.map_eq_nil_iff, List.flatMap_eq_nil_iff,
      List.mem_finRange, true_implies] at hM
    obtain ⟨hr, hch⟩ := hM
    simp only [runSchedule, ih _ (hch _)]
    induction body.schedule c with
    | nil => rfl
    | cons item items ih' =>
      refine (congrArg (List.foldl _ · items) ?_).trans ih'
      cases item with
      | rule i => exact absurd i.isLt (by simp [hr])
      | inst j => exact Prod.ext (updateAt_self (L : Body.ChildLog children) j) rfl
      | value m => rfl
      | action m => rfl
  | _ => rfl

end Module

end Tuna
