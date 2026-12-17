-- SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
-- SPDX-License-Identifier: Apache-2.0

module

public import Tuna.Semantics.Kernel
public import Tuna.Semantics.Force
public import Tuna.Semantics.Equiv
public import Tuna.Opt.Basic
public import Tuna.Flat.Basic
public import Tuna.Proofs.IR
public import Tuna.Proofs.Tactics

/-!
# Lemmas of the semantics

What the proofs use about states, the kernel and the cycle semantics
(`Tuna.Semantics.State`, `Tuna.Semantics.Kernel`, `Tuna.Semantics.Cycle`),
which no definition needs: `updateAt`, results that agree up to failures
(`Agree`), both semantics one constructor at a time, the writes of a log
(`Log.dropReads`) and the logs that write nothing (`Log.ReadOnly`), the
instances an action calls and those it writes (`Action.instances`,
`Action.writes`, of `Tuna.Opt.Basic`), the invokers whose value calls
only read, as every leaf's do (`Invoker.ReadsOnly`,
`Module.invoker_readsOnly`, of `Tuna.Flat.Basic`), and what a run within
a cycle leaves outside the instances it calls or writes.
-/

@[expose] public section

namespace Tuna

/-! ## Lemmas of `Tuna.Semantics.State` -/

/-! ### Lists -/

/-- A list with `x` at `k` and `y` at `k + 1` is its first `k` elements,
`x`, `y` and the rest. -/
theorem List.eq_take_append_pair {α : Type _} {l : List α} {k : Nat} {x y : α}
    (hx : l[k]? = some x) (hy : l[k + 1]? = some y) :
    l = l.take k ++ [x, y] ++ l.drop (k + 2) := by
  induction l generalizing k with
  | nil => simp at hx
  | cons a l ih =>
    cases k with
    | zero => cases l <;> simp_all
    | succ k => simp_all [← ih hx hy]

/-- Folds with pointwise equal functions are equal. -/
theorem List.foldl_eq_of_eq {α β : Type _} {f g : β → α → β} (h : ∀ b a, g b a = f b a)
    (l : List α) (b : β) : l.foldl f b = l.foldl g b := by
  rw [show g = f from funext fun b => funext fun a => h b a]

/-- In `l.filterMap g`, the image of the element at `k` is at the position
of the number of elements before `k` that `g` keeps. -/
theorem List.getElem_filterMap_countP {α β : Type _} (g : α → Option β) (q : α → Bool)
    (hq : ∀ a, (g a).isSome = q a) :
    ∀ (l : List α) (k : Nat) (hk : k < l.length) {b : β}, g l[k] = some b →
      ∃ h : (l.take k).countP q < (l.filterMap g).length,
        (l.filterMap g)[(l.take k).countP q] = b
  | [], _, hk, _, _ => absurd hk (Nat.not_lt_zero _)
  | a :: l, 0, _, b, hb => by
    simp only [List.getElem_cons_zero] at hb
    simp [List.filterMap_cons, hb]
  | a :: l, k + 1, hk, b, hb => by
    simp only [List.getElem_cons_succ] at hb
    obtain ⟨h, hget⟩ := getElem_filterMap_countP g q hq l k (by simpa using hk) hb
    have hqa := hq a
    cases hga : g a with
    | none =>
      rw [hga] at hqa
      simp only [List.take_succ_cons, List.countP_cons, List.filterMap_cons, hga, ← hqa,
        Option.isSome_none, Bool.false_eq_true, ↓reduceIte, Nat.add_zero]
      exact ⟨h, hget⟩
    | some b' =>
      rw [hga] at hqa
      simp only [List.take_succ_cons, List.countP_cons, List.filterMap_cons, hga, ← hqa,
        Option.isSome_some, ↓reduceIte, List.length_cons, List.getElem_cons_succ]
      exact ⟨by omega, hget⟩

/-- A fold related step by step to a fold over a `flatMap` is related to it. -/
theorem List.foldl_flatMap_rel {α α' β β' : Type _} (f : β → α → β) (g : β' → α' → β')
    (h : α → List α') (rel : β → β' → Prop)
    (hstep : ∀ x b b', rel b b' → rel (f b x) ((h x).foldl g b')) :
    ∀ (l : List α) (b : β) (b' : β'), rel b b' → rel (l.foldl f b) ((l.flatMap h).foldl g b')
  | [], _, _, hb => hb
  | x :: l, b, b', hb => by
    rw [List.flatMap_cons, List.foldl_append, List.foldl_cons]
    exact foldl_flatMap_rel f g h rel hstep l _ _ (hstep x b b' hb)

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
by `mono`, composed by `trans`, swapped, and taken apart by `byCases` and `of_ok`. -/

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

/-- Agreement composes, with the composed relation. -/
theorem trans {r₁ : A → B → Prop} {r₂ : B → C → Prop}
    {r₃ : A → C → Prop} {x : Except ε A} {y : Except ε B} {z : Except ε C}
    (h₁ : Agree r₁ x y) (h₂ : Agree r₂ y z) (hr : ∀ a b c, r₁ a b → r₂ b c → r₃ a c) :
    Agree r₃ x z := by
  cases x <;> cases y <;> cases z <;> simp_all only [Agree] <;> exact hr _ _ _ h₁ h₂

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

/-- A result that is something succeeded. -/
theorem Except.exists_ok_of_isSome {ε A : Type} {x : Except ε A}
    (h : x.toOption.isSome = true) :
    ∃ a, x = .ok a := by
  cases x <;> simp_all [Except.toOption]

/-! ## Lemmas of `Tuna.Semantics.Kernel` -/

namespace Module

variable {mode : Mode} {O : Oracle} {I : Interface}

@[simp, grind =] theorem denot_reg (r : Reg) : (reg r).denot mode O = r.denot := rfl

@[simp, grind =] theorem denot_mem (m : Mem) : (mem m).denot mode O = m.denot := rfl

/-- An extern means what the oracle says, but that it does not see the
levels of resets and sees a reset only through its reset ports. -/
@[simp, grind =] theorem denot_extern (name : String) (I : Interface) (args : ExternArgs) :
    (extern name I args).denot mode O =
      { O.denot name I args with
        reset := (O.denot name I args).resetPorts
        level := fun _ _ s => s } :=
  rfl

@[simp, grind =] theorem denot_rst (rs clock : String) :
    (rst rs clock).denot mode O = ResetLevel.denot rs clock := rfl

@[simp, grind =] theorem denot_node {S : Scope} (body : Body S)
    (children : (j : Fin S.length) → Module S[j].2) :
    (node body children).denot mode O = body.denot mode fun j => (children j).denot mode O :=
  rfl

/-- The kernel starts where `Module.init` says. -/
theorem denot_init (M : Module I) : (M.denot mode O).init = M.init O := by
  induction M with
  | node body children ih => exact funext ih
  | _ => rfl

/-- The kernel resets as `Module.reset` does with no derived reset
asserted: a register with one of the resets asserted, and an extern through
its reset ports (`Denot.resetPorts`). -/
theorem denot_reset (M : Module I) :
    (M.denot mode O).reset = fun rs => M.reset O rs (fun _ => false) := by
  induction M with
  | node body children ih =>
    funext rs s
    exact funext fun j => congrFun (congrFun (ih j) _) (s j)
  | _ => rfl

/-- An extern presented no reset is as it was. -/
theorem _root_.Tuna.Denot.resetPorts_none {I : Interface} (d : Denot I) (s : d.State) :
    d.resetPorts (fun _ => false) s = s := by
  unfold Denot.resetPorts
  generalize I.resets = rs
  induction rs generalizing s with
  | nil => rfl
  | cons r rs ih => exact ih s

/-- Asserting no reset changes nothing: neither a reset port nor a derived
reset, whatever the predicates are as functions. -/
theorem reset_none' (M : Module I) : ∀ (p ds : String → Bool), (∀ x, p x = false) →
    (∀ x, ds x = false) → ∀ s : M.State O, M.reset O p ds s = s := by
  induction M with
  | reg r =>
    intro p ds hp _ s
    show (match r.reset with
      | some x => if p x = true then r.init else s
      | none => s) = s
    cases r.reset <;> simp [hp]
  | extern name J args =>
    intro p ds hp _ s
    obtain rfl : p = fun _ => false := funext hp
    exact Denot.resetPorts_none _ s
  | node body children ih =>
    intro p ds hp hds s
    exact funext fun j => ih j _ _ (fun x => by simp [Body.resetPred, hp, hds]) (fun _ => hds _)
      (s j)
  | _ => intros; rfl

/-- Asserting no reset changes nothing. -/
theorem reset_none (M : Module I) (s : M.State O) :
    M.reset O (fun _ => false) (fun _ => false) s = s :=
  reset_none' M _ _ (fun _ => rfl) (fun _ => rfl) s

/-- The kernel sets the levels of resets as `Module.level` does: at the
reset levels of that name, and nowhere else. -/
theorem denot_level (M : Module I) : (M.denot mode O).level = M.level O := by
  induction M with
  | node body children ih =>
    funext rs b s
    exact funext fun j => congrFun (congrFun (congrFun (ih j) _) b) (s j)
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

/-- A body without derived resets asserts none of its own: its resets are
its ports'. -/
@[simp] theorem _root_.Tuna.Body.resetPred_nil {S : Scope} {body : Body S}
    (h : body.derived = []) (p ds : String → Bool) : body.resetPred p ds = p := by
  funext x
  simp [Body.resetPred, Body.isDerived, h]

/-- A body without derived resets sets no level of its own. -/
@[simp] theorem _root_.Tuna.Body.levelPred_nil {S : Scope} {body : Body S}
    (h : body.derived = []) (lv : String → Option Bool) (dv : String → Bool) :
    body.levelPred lv dv = lv := by
  funext x
  simp [Body.levelPred, Body.isDerived, h]

/-- The derived resets of a node: its own, then its children's. -/
theorem derived_node_nil {S : Scope} {body : Body S}
    {children : (j : Fin S.length) → Module S[j].2} (h : (node body children).derived = []) :
    body.derived = [] ∧ ∀ j, (children j).derived = [] := by
  simp only [Module.derived, List.append_eq_nil_iff, List.map_eq_nil_iff, List.flatMap_eq_nil_iff,
    List.mem_finRange, true_implies] at h
  exact ⟨h.1, fun j => h.2 j⟩

/-- A settle of a tree without derived resets, asserting nothing and
setting no level, changes nothing. -/
theorem settle_none (M : Module I) (hM : M.derived = []) :
    ∀ (p : String → Bool) (lv : String → Option Bool), (∀ x, p x = false) → (∀ x, lv x = none) →
      ∀ s₀ s : M.State O, M.settle O p lv s₀ s = s := by
  induction M with
  | reg r =>
    intro p lv hp _ _ s
    show (match r.reset with
      | some x => if p x = true then r.init else s
      | none => s) = s
    cases r.reset <;> simp [hp]
  | mem _ => intros; rfl
  | extern name J args =>
    intro p lv hp _ _ s
    obtain rfl : p = fun _ => false := funext hp
    exact Denot.resetPorts_none _ s
  | rst name clock =>
    intro p lv _ hlv _ s
    show (lv name).getD s = s
    rw [hlv]; rfl
  | node body children ih =>
    intro p lv hp hlv s₀ s
    obtain ⟨hb, hc⟩ := derived_node_nil hM
    funext j
    exact ih j (hc j) _ _ (fun x => by simp [hb, hp]) (fun x => by simp [hb, hlv]) (s₀ j) (s j)

end Module

/-- A design without derived resets settles where it is. -/
theorem Design.settle_none {O : Oracle} (D : Design) (h : D.derived = []) (s : D.State O) :
    D.settle O s = s :=
  D.top.settle_none h _ _ (fun _ => rfl) (fun _ => rfl) s s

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

/-- In `Mode.fjfj` β is recorded and never read: an evaluation from any
β has the value and α of one from any other. -/
theorem eval_fjfj_called {S : Scope} (subs : (j : Fin S.length) → Denot S[j].2) (s : State subs)
    {Γ : Ctx} {τ : Ty} (a : Action S Γ τ) :
    ∀ (ρ : Env Γ) (α : Written subs) (β β' : Called S),
      Agree (fun r r' => r.1 = r'.1 ∧ r.2.1 = r'.2.1)
        (eval .fjfj subs s a ρ α β) (eval .fjfj subs s a ρ α β') := by
  induction a with
  | const | var | abort => intro ρ α β β'; simp [eval, Agree]
  | let_ x e body ihe ihb =>
    intro ρ α β β'
    rw [eval_let, eval_let]
    exact Agree.bind (ihe ρ α β β') fun r r' ⟨h₁, h₂⟩ => by rw [h₁, h₂]; exact ihb _ _ _ _
  | seq a b iha ihb =>
    intro ρ α β β'
    rw [eval_seq, eval_seq]
    exact Agree.bind (iha ρ α β β') fun r r' ⟨_, h₂⟩ => by rw [h₂]; exact ihb _ _ _ _
  | ite c t e ihc iht ihe =>
    intro ρ α β β'
    rw [eval_ite, eval_ite]
    refine Agree.bind (ihc ρ α β β') fun r r' ⟨h₁, h₂⟩ => ?_
    rw [h₁, h₂]
    split
    · exact iht _ _ _ _
    · exact ihe _ _ _ _
  | unop op a iha =>
    intro ρ α β β'
    rw [eval_unop, eval_unop]
    exact Agree.map (iha ρ α β β') fun r r' ⟨h₁, h₂⟩ => ⟨by rw [h₁], h₂⟩
  | binop op a b iha ihb =>
    intro ρ α β β'
    rw [eval_binop, eval_binop]
    refine Agree.bind (iha ρ α β β') fun r r' ⟨h₁, h₂⟩ => ?_
    rw [h₂]
    exact Agree.map (ihb _ _ _ _) fun q q' ⟨h₃, h₄⟩ => ⟨by rw [h₁, h₃], h₄⟩
  | callValue j m arg ih =>
    intro ρ α β β'
    rw [eval_callValue, eval_callValue]
    refine Agree.bind (ih ρ α β β') fun r r' ⟨h₁, h₂⟩ => ?_
    rw [h₁, h₂]
    exact Agree.map (Agree.refl _) fun x y h => ⟨h, rfl⟩
  | callAction j m arg ih =>
    intro ρ α β β'
    rw [eval_callAction, eval_callAction]
    refine Agree.bind (ih ρ α β β') fun r r' ⟨h₁, h₂⟩ => ?_
    rw [h₁, h₂]
    split
    · trivial
    · exact Agree.map (Agree.refl _) fun x y h => ⟨rfl, by rw [h]⟩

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

/-! ### Runs that differ in β only -/

namespace Action

variable {S : Scope}

/-- What `CycleEquiv` compares of two runs: the value, the log and α, not β. -/
abbrev SameRun {V L A B : Type} (r r' : V × L × A × B) : Prop :=
  r.1 = r'.1 ∧ r.2.1 = r'.2.1 ∧ r.2.2.1 = r'.2.2.1

theorem SameRun.agree_trans {ε V L A B : Type} {x y z : Except ε (V × L × A × B)}
    (h₁ : Agree SameRun x y) (h₂ : Agree SameRun y z) : Agree SameRun x z := by
  cases x <;> cases y <;> cases z <;> simp only [Agree] at * <;> grind

/-- Two runs that agree up to β, each followed by a continuation that
does not tell β apart, agree. -/
theorem SameRun.agree_bind {ε V L A B C D : Type} {r : C → D → Prop}
    {x y : Except ε (V × L × A × B)} (h : Agree SameRun x y)
    {f : V × L × A × B → Except ε C} {g : V × L × A × B → Except ε D}
    (k : ∀ v l a b b', Agree r (f (v, l, a, b)) (g (v, l, a, b'))) :
    Agree r (x.bind f) (y.bind g) := by
  refine h.bind fun ⟨v, l, a, b⟩ ⟨v', l', a', b'⟩ ⟨h₁, h₂, h₃⟩ => ?_
  simp only at h₁ h₂ h₃
  subst h₁ h₂ h₃
  exact k _ _ _ _ _

/-- In `Mode.fjfj` an action's run does not depend on β, which it only
records. -/
theorem cycleEval_beta {O : Oracle} {children : (j : Fin S.length) → Module S[j].2}
    (inv : (j : Fin S.length) → Invoker O (children j)) (R : Body.ChildState O children)
    (L : Body.ChildLog children) {Γ : Ctx} {τ : Ty} (a : Action S Γ τ) :
    ∀ (ρ : Env Γ) (ℓ : Body.ChildLog children) (α : List (Fin S.length))
      (β β' : List (Fin S.length × Nat)),
      Agree SameRun (Body.cycleEval .fjfj inv R L a ρ ℓ α β)
        (Body.cycleEval .fjfj inv R L a ρ ℓ α β') := by
  induction a with
  | const | var | abort => intros; simp [Body.cycleEval, Agree, SameRun]
  | let_ x e body ihe ihb =>
    intro ρ ℓ α β β'
    rw [Body.cycleEval_let, Body.cycleEval_let]
    exact SameRun.agree_bind (ihe ρ ℓ α β β') fun _ _ _ _ _ => ihb ..
  | seq a b iha ihb =>
    intro ρ ℓ α β β'
    rw [Body.cycleEval_seq, Body.cycleEval_seq]
    exact SameRun.agree_bind (iha ρ ℓ α β β') fun _ _ _ _ _ => ihb ..
  | ite c t e ihc iht ihe =>
    intro ρ ℓ α β β'
    rw [Body.cycleEval_ite, Body.cycleEval_ite]
    refine SameRun.agree_bind (ihc ρ ℓ α β β') fun v _ _ _ _ => ?_
    split
    · exact iht ..
    · exact ihe ..
  | unop op a iha =>
    intro ρ ℓ α β β'
    rw [Body.cycleEval_unop, Body.cycleEval_unop]
    exact (iha ρ ℓ α β β').map fun _ _ ⟨h₁, h₂, h₃⟩ => by simp [SameRun, h₁, h₂, h₃]
  | binop op a b iha ihb =>
    intro ρ ℓ α β β'
    rw [Body.cycleEval_binop, Body.cycleEval_binop]
    refine SameRun.agree_bind (iha ρ ℓ α β β') fun _ _ _ _ _ => ?_
    exact (ihb ..).map fun _ _ ⟨h₁, h₂, h₃⟩ => by simp [SameRun, h₁, h₂, h₃]
  | callValue j m arg ih =>
    intro ρ ℓ α β β'
    rw [Body.cycleEval_callValue, Body.cycleEval_callValue]
    exact SameRun.agree_bind (ih ρ ℓ α β β') fun _ _ _ _ _ =>
      (Agree.refl _).map fun _ _ h => by subst h; exact ⟨rfl, rfl, rfl⟩
  | callAction j m arg ih =>
    intro ρ ℓ α β β'
    rw [Body.cycleEval_callAction, Body.cycleEval_callAction]
    refine SameRun.agree_bind (ih ρ ℓ α β β') fun _ _ _ _ _ => ?_
    split
    · trivial
    · exact (Agree.refl _).map fun _ _ h => by subst h; exact ⟨rfl, rfl, rfl⟩

end Action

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

/-- The log with its reads forgotten: what it says was written. -/
def dropReads (l : RegLog τ) : RegLog τ := ⟨false, false, l.wr0, l.wr1⟩

/-- Two register logs have the same writes when they write the same
through each port. -/
theorem dropReads_eq_iff {l l' : RegLog τ} :
    l.dropReads = l'.dropReads ↔ l.wr0 = l'.wr0 ∧ l.wr1 = l'.wr1 := by
  simp [dropReads]

/-- Appending a log that writes nothing keeps the writes. -/
theorem dropReads_append (L r : RegLog τ) (h : r.dropReads = empty.dropReads) :
    (L.append r).dropReads = L.dropReads := by
  cases L; cases r; simp_all [dropReads, append, empty]

/-- Two logs that write nothing append in either order. -/
theorem append_append_comm (L r₁ r₂ : RegLog τ) (h₁ : r₁.dropReads = empty.dropReads)
    (h₂ : r₂.dropReads = empty.dropReads) : (L.append r₁).append r₂ = (L.append r₂).append r₁ := by
  cases L; cases r₁; cases r₂; simp_all [dropReads, append, empty, Bool.or_right_comm]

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

/-- The log with its reads forgotten: what it says was written. -/
def dropReads (l : MemLog m) : MemLog m := ⟨false, false, l.wr0, l.wr1⟩

/-- Two memory logs have the same writes when they write the same
through each port. -/
theorem dropReads_eq_iff {l l' : MemLog m} :
    l.dropReads = l'.dropReads ↔ l.wr0 = l'.wr0 ∧ l.wr1 = l'.wr1 := by
  simp [dropReads]

/-- Appending a log that writes nothing keeps the writes. -/
theorem dropReads_append (L r : MemLog m) (h : r.dropReads = empty.dropReads) :
    (L.append r).dropReads = L.dropReads := by
  cases L; cases r; simp_all [dropReads, append, empty]

/-- Two logs that write nothing append in either order. -/
theorem append_append_comm (L r₁ r₂ : MemLog m) (h₁ : r₁.dropReads = empty.dropReads)
    (h₂ : r₂.dropReads = empty.dropReads) : (L.append r₁).append r₂ = (L.append r₂).append r₁ := by
  cases L; cases r₁; cases r₂; simp_all [dropReads, append, empty, Bool.or_right_comm]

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

/-- The log with its value calls forgotten: its action calls. -/
def dropReads (l : ExternLog I) : ExternLog I := ⟨fun _ => false, l.wr⟩

/-- Two extern logs have the same writes when they have the same action
calls. -/
theorem dropReads_eq_iff {l l' : ExternLog I} : l.dropReads = l'.dropReads ↔ l.wr = l'.wr := by
  simp [dropReads]

/-- Appending a log that writes nothing keeps the writes. -/
theorem dropReads_append (L r : ExternLog I) (h : r.dropReads = empty.dropReads) :
    (L.append r).dropReads = L.dropReads := by
  cases L; cases r; simp_all [dropReads, append, empty]

/-- Two logs that write nothing append in either order. -/
theorem append_append_comm (L r₁ r₂ : ExternLog I) (h₁ : r₁.dropReads = empty.dropReads)
    (h₂ : r₂.dropReads = empty.dropReads) : (L.append r₁).append r₂ = (L.append r₂).append r₁ := by
  cases L; cases r₁; cases r₂
  simp_all only [dropReads, append, empty, mk.injEq, true_and, and_true]
  exact funext fun _ => Bool.or_right_comm _ _ _

end ExternLog

/-! ### Module logs -/

namespace Module

@[grind =] theorem Log.append_empty : {I : Interface} → (M : Module I) → (l : M.Log) →
    l.append (Log.empty M) = l
  | _, reg _, l => RegLog.append_empty l
  | _, mem _, l => MemLog.append_empty l
  | _, extern _ _ _, l => ExternLog.append_empty l
  | _, rst _ _, _ => rfl
  | _, node _ children, l => funext fun j => Log.append_empty (children j) (l j)

@[grind =] theorem Log.empty_append : {I : Interface} → (M : Module I) → (l : M.Log) →
    (Log.empty M).append l = l
  | _, reg _, l => RegLog.empty_append l
  | _, mem _, l => MemLog.empty_append l
  | _, extern _ _ _, l => ExternLog.empty_append l
  | _, rst _ _, _ => rfl
  | _, node _ children, l => funext fun j => Log.empty_append (children j) (l j)

@[grind =] theorem Log.append_assoc : {I : Interface} → (M : Module I) → (a b c : M.Log) →
    (a.append b).append c = a.append (b.append c)
  | _, reg _, a, b, c => RegLog.append_assoc a b c
  | _, mem _, a, b, c => MemLog.append_assoc a b c
  | _, extern _ _ _, a, b, c => ExternLog.append_assoc a b c
  | _, rst _ _, _, _, _ => rfl
  | _, node _ children, a, b, c => funext fun j => Log.append_assoc (children j) (a j) (b j) (c j)

/-- The log with its reads forgotten: what it says was written, at every
register, memory and extern of the tree. Two logs with the same writes
(`l.dropReads = l'.dropReads`) differ in their reads only. -/
def Log.dropReads : {I : Interface} → {M : Module I} → M.Log → M.Log
  | _, reg _, l => RegLog.dropReads l
  | _, mem _, l => MemLog.dropReads l
  | _, extern _ _ _, l => ExternLog.dropReads l
  | _, rst _ _, l => l
  | _, node _ children, l => fun j => Log.dropReads (M := children j) (l j)

/-- A log that writes nothing: it has the writes of the empty log. A rule
that only reads an instance leaves such a log there. -/
def Log.ReadOnly {I : Interface} {M : Module I} (l : M.Log) : Prop :=
  l.dropReads = (Log.empty M).dropReads

/-- Appending a log that writes nothing keeps the writes. -/
theorem Log.dropReads_append_of_readOnly : {I : Interface} → {M : Module I} → {L r : M.Log} →
    r.ReadOnly → (L.append r).dropReads = L.dropReads
  | _, reg _, L, r, h => RegLog.dropReads_append L r h
  | _, mem _, L, r, h => MemLog.dropReads_append L r h
  | _, extern _ _ _, L, r, h => ExternLog.dropReads_append L r h
  | _, rst _ _, _, _, _ => rfl
  | _, node _ children, _, _, h =>
    funext fun j => Log.dropReads_append_of_readOnly (M := children j) (congrFun h j)

/-- Two logs that write nothing append to a log in either order: they
differ from it in reads only, and reads accumulate. -/
theorem Log.append_append_comm_of_readOnly : {I : Interface} → {M : Module I} →
    {L r₁ r₂ : M.Log} → r₁.ReadOnly → r₂.ReadOnly →
    (L.append r₁).append r₂ = (L.append r₂).append r₁
  | _, reg _, L, r₁, r₂, h₁, h₂ => RegLog.append_append_comm L r₁ r₂ h₁ h₂
  | _, mem _, L, r₁, r₂, h₁, h₂ => MemLog.append_append_comm L r₁ r₂ h₁ h₂
  | _, extern _ _ _, L, r₁, r₂, h₁, h₂ => ExternLog.append_append_comm L r₁ r₂ h₁ h₂
  | _, rst _ _, _, _, _, _, _ => rfl
  | _, node _ children, _, _, _, h₁, h₂ =>
    funext fun j =>
      Log.append_append_comm_of_readOnly (M := children j) (congrFun h₁ j) (congrFun h₂ j)

end Module

/-! ### The instances an action calls and writes (`Tuna.Opt.Basic`) -/

namespace Action

variable {S : Scope} {Γ : Ctx} {τ : Ty} {j : Fin S.length}

@[grind =] theorem instances_const (v : τ.denote) : (const v : Action S Γ τ).instances = [] := rfl
@[grind =] theorem instances_var (x : Var Γ τ) : (var x : Action S Γ τ).instances = [] := rfl
@[grind =] theorem instances_abort : (abort : Action S Γ τ).instances = [] := rfl

@[grind =] theorem mem_instances_let {σ : Ty} (x : String) (e : Action S Γ σ)
    (body : Action S ((x, σ) :: Γ) τ) :
    j ∈ (let_ x e body).instances ↔ j ∈ e.instances ∨ j ∈ body.instances := by
  simp only [instances, valueCalls, actionCalls, List.map_append, List.mem_append]; grind

@[grind =] theorem mem_instances_seq (a : Action S Γ .unit) (b : Action S Γ τ) :
    j ∈ (seq a b).instances ↔ j ∈ a.instances ∨ j ∈ b.instances := by
  simp only [instances, valueCalls, actionCalls, List.map_append, List.mem_append]; grind

@[grind =] theorem mem_instances_ite (c : Action S Γ .bool) (t e : Action S Γ τ) :
    j ∈ (ite c t e).instances ↔ j ∈ c.instances ∨ j ∈ t.instances ∨ j ∈ e.instances := by
  simp only [instances, valueCalls, actionCalls, List.map_append, List.mem_append]; grind

@[grind =] theorem mem_instances_unop {σ : Ty} (op : Unop σ τ) (a : Action S Γ σ) :
    j ∈ (unop op a).instances ↔ j ∈ a.instances := by
  simp only [instances, valueCalls, actionCalls]

@[grind =] theorem mem_instances_binop {σ₁ σ₂ : Ty} (op : Binop σ₁ σ₂ τ) (a : Action S Γ σ₁)
    (b : Action S Γ σ₂) :
    j ∈ (binop op a b).instances ↔ j ∈ a.instances ∨ j ∈ b.instances := by
  simp only [instances, valueCalls, actionCalls, List.map_append, List.mem_append]; grind

@[grind =] theorem mem_instances_callValue (i : Fin S.length) (m : Fin S[i].2.values.length)
    (arg : Action S Γ S[i].2.values[m].arg) :
    j ∈ (callValue i m arg).instances ↔ j ∈ arg.instances ∨ j = i := by
  simp only [instances, valueCalls, actionCalls, List.map_append, List.mem_append]; grind

@[grind =] theorem mem_instances_callAction (i : Fin S.length) (m : Fin S[i].2.actions.length)
    (arg : Action S Γ S[i].2.actions[m].arg) :
    j ∈ (callAction i m arg).instances ↔ j ∈ arg.instances ∨ j = i := by
  simp only [instances, valueCalls, actionCalls, List.map_append, List.mem_append]; grind

/-- The instances an action calls are those it reads and those it
writes. -/
theorem instances_eq (a : Action S Γ τ) : a.instances = a.reads ++ a.writes := by
  simp only [instances, reads, writes, List.map_append]

/-- An instance an action writes is one it calls. -/
theorem mem_instances_of_mem_writes {a : Action S Γ τ} (h : j ∈ a.writes) :
    j ∈ a.instances := by
  rw [instances_eq]; exact List.mem_append_right _ h

/-- A constant writes nothing. -/
@[grind =] theorem writes_const (v : τ.denote) : (const v : Action S Γ τ).writes = [] := rfl
/-- A variable writes nothing. -/
@[grind =] theorem writes_var (x : Var Γ τ) : (var x : Action S Γ τ).writes = [] := rfl
/-- `abort` writes nothing. -/
@[grind =] theorem writes_abort : (abort : Action S Γ τ).writes = [] := rfl

/-- A `let` writes what its parts write. -/
@[grind =] theorem mem_writes_let {σ : Ty} (x : String) (e : Action S Γ σ)
    (body : Action S ((x, σ) :: Γ) τ) :
    j ∈ (let_ x e body).writes ↔ j ∈ e.writes ∨ j ∈ body.writes := by
  simp only [writes, actionCalls, List.map_append, List.mem_append]

/-- A sequence writes what its parts write. -/
@[grind =] theorem mem_writes_seq (a : Action S Γ .unit) (b : Action S Γ τ) :
    j ∈ (seq a b).writes ↔ j ∈ a.writes ∨ j ∈ b.writes := by
  simp only [writes, actionCalls, List.map_append, List.mem_append]

/-- A conditional writes what its condition and its branches write. -/
@[grind =] theorem mem_writes_ite (c : Action S Γ .bool) (t e : Action S Γ τ) :
    j ∈ (ite c t e).writes ↔ j ∈ c.writes ∨ j ∈ t.writes ∨ j ∈ e.writes := by
  simp only [writes, actionCalls, List.map_append, List.mem_append, or_assoc]

/-- A unary operation writes what its operand writes. -/
@[grind =] theorem mem_writes_unop {σ : Ty} (op : Unop σ τ) (a : Action S Γ σ) :
    j ∈ (unop op a).writes ↔ j ∈ a.writes := by
  simp only [writes, actionCalls]

/-- A binary operation writes what its operands write. -/
@[grind =] theorem mem_writes_binop {σ₁ σ₂ : Ty} (op : Binop σ₁ σ₂ τ) (a : Action S Γ σ₁)
    (b : Action S Γ σ₂) :
    j ∈ (binop op a b).writes ↔ j ∈ a.writes ∨ j ∈ b.writes := by
  simp only [writes, actionCalls, List.map_append, List.mem_append]

/-- A value call writes what its argument writes. -/
@[grind =] theorem mem_writes_callValue (i : Fin S.length) (m : Fin S[i].2.values.length)
    (arg : Action S Γ S[i].2.values[m].arg) :
    j ∈ (callValue i m arg).writes ↔ j ∈ arg.writes := by
  simp only [writes, actionCalls]

/-- An action call writes its callee and what its argument writes. -/
@[grind =] theorem mem_writes_callAction (i : Fin S.length) (m : Fin S[i].2.actions.length)
    (arg : Action S Γ S[i].2.actions[m].arg) :
    j ∈ (callAction i m arg).writes ↔ j ∈ arg.writes ∨ j = i := by
  simp only [writes, actionCalls, List.map_append, List.mem_append]; grind

end Action

/-! ### Invokers whose reads only read -/

/-- The value calls of the invoker only read: what one returns depends on
the earlier rules' log `L` through its writes only, and the rule's log it
returns has the writes of the one it was given. Every leaf's invoker is
such (`Module.invoker_readsOnly`). -/
structure Invoker.ReadsOnly {O : Oracle} {I : Interface} {M : Module I} (inv : Invoker O M) :
    Prop where
  /-- A value call returns the same, and leaves the same log, after
  earlier rules' logs with the same writes. -/
  value_eq : ∀ (m : Fin I.values.length) (v : I.values[m].arg.denote) (R : M.State O)
    (L L' ℓ : M.Log), L.dropReads = L'.dropReads → inv.value m v R L ℓ = inv.value m v R L' ℓ
  /-- A value call that succeeds leaves the writes of the rule's log as
  they were. -/
  value_dropReads : ∀ (m : Fin I.values.length) (v : I.values[m].arg.denote) (R : M.State O)
    (L ℓ ℓ' : M.Log) (x : I.values[m].ret.denote),
    inv.value m v R L ℓ = .ok (ℓ', x) → ℓ'.dropReads = ℓ.dropReads

namespace Module

/-- A register's reads look at the earlier rules' writes only, and mark
themselves only. -/
theorem regInvoker_readsOnly (O : Oracle) (name : String) (r : Reg) :
    (regInvoker O name r).ReadsOnly where
  value_eq m v R L L' ℓ h := by
    have ⟨h0, h1⟩ := RegLog.dropReads_eq_iff.mp h
    ports m <;> simp only [regInvoker, RegLog.read0, RegLog.read1] <;> rw [h0, h1]
  value_dropReads m v R L ℓ ℓ' x h := by
    ports m <;> simp only [regInvoker, RegLog.read0, RegLog.read1] at h <;> split_ok h <;>
      cases h <;> rfl

/-- A memory's reads look at the earlier rules' writes only, and mark
themselves only. -/
theorem memInvoker_readsOnly (O : Oracle) (name : String) (m : Mem) :
    (memInvoker O name m).ReadsOnly where
  value_eq k v R L L' ℓ h := by
    have ⟨h0, h1⟩ := MemLog.dropReads_eq_iff.mp h
    ports k <;> simp only [memInvoker, MemLog.read0, MemLog.read1, MemLog.forward] <;> rw [h0, h1]
  value_dropReads k v R L ℓ ℓ' x h := by
    ports k <;> simp only [memInvoker, MemLog.read0, MemLog.read1] at h <;> split_ok h <;>
      cases h <;> rfl

/-- An extern's value calls look at the earlier rules' action calls only,
and mark themselves only. -/
theorem externInvoker_readsOnly (O : Oracle) (name e : String) (I : Interface)
    (args : ExternArgs) : (externInvoker O name e I args).ReadsOnly where
  value_eq m v R L L' ℓ h := by
    have ha : ExternLog.anyAction L = ExternLog.anyAction L' := by
      simp only [ExternLog.anyAction, ExternLog.dropReads_eq_iff.mp h]
    simp only [externInvoker, ha]
  value_dropReads m v R L ℓ ℓ' x h := by
    simp only [externInvoker] at h
    split_ok h
    split_ok h
    cases h
    rfl

/-- A reset level's read looks at no log and changes none: its log is
nothing. -/
theorem rstInvoker_readsOnly (O : Oracle) (rs clock : String) :
    (rstInvoker O rs clock).ReadsOnly where
  value_eq m _ _ _ _ _ _ := by
    obtain ⟨_ | k, hk⟩ := m
    · rfl
    · exact absurd hk (by simp [Interface.resetLevel])
  value_dropReads _ _ _ _ _ _ _ _ := rfl

/-- The invoker of a leaf only reads in its value calls: a register's, a
memory's, an extern's, a reset level's, and a childless node's, whose
logs are all the same. -/
theorem invoker_readsOnly (mode : Mode) (O : Oracle) (name : String) :
    {I : Interface} → (M : Module I) → M.toLeaf?.isSome = true → (M.invoker mode O name).ReadsOnly
  | _, reg r, _ => regInvoker_readsOnly O name r
  | _, mem m, _ => memInvoker_readsOnly O name m
  | _, extern e I args, _ => externInvoker_readsOnly O name e I args
  | _, rst rs clock, _ => rstInvoker_readsOnly O rs clock
  | _, @node [] _ _, _ =>
    { value_eq := fun _ _ _ L L' _ _ => by rw [show L = L' from funext fun j => j.elim0]
      value_dropReads := fun _ _ _ _ _ _ _ _ => funext fun j => j.elim0 }
  | _, @node (_ :: _) _ _, h => by simp [toLeaf?] at h

end Module

/-! ### Frames -/

namespace Body

variable {S : Scope} {O : Oracle} {children : (j : Fin S.length) → Module S[j].2}

/-- An action leaves the rule's log as it was at every instance it does
not call. -/
theorem cycleEval_frame (mode : Mode) (inv : (j : Fin S.length) → Invoker O (children j))
    (R : ChildState O children) (L : ChildLog children) {Γ : Ctx} {τ : Ty} (a : Action S Γ τ) :
    ∀ (ρ : Env Γ) (ℓ : ChildLog children) (α : List (Fin S.length)) (β : Called S)
      (v : τ.denote) (ℓ' : ChildLog children) (α' : List (Fin S.length)) (β' : Called S),
      cycleEval mode inv R L a ρ ℓ α β = .ok (v, ℓ', α', β') →
      ∀ j, j ∉ a.instances → ℓ' j = ℓ j := by
  intro ρ ℓ α β v ℓ' α' β' h
  fun_induction cycleEval mode inv R L a ρ ℓ α β generalizing ℓ' α' β'
  all_goals try grind [cycleEval]
  -- The calls that succeed: the log changes at the callee only.
  all_goals cases h; grind

/-- An action's run depends on the log of the earlier rules at the
instances it calls only. -/
theorem cycleEval_local (mode : Mode) (inv : (j : Fin S.length) → Invoker O (children j))
    (R : ChildState O children) (L L' : ChildLog children) {Γ : Ctx} {τ : Ty} (a : Action S Γ τ)
    (ρ : Env Γ) (ℓ : ChildLog children) (α : List (Fin S.length)) (β : Called S)
    (hL : ∀ j ∈ a.instances, L j = L' j) :
    cycleEval mode inv R L a ρ ℓ α β = cycleEval mode inv R L' a ρ ℓ α β := by
  -- One case per equation of `cycleEval`: a call reads the log at its callee only.
  fun_induction cycleEval mode inv R L a ρ ℓ α β
  all_goals try grind [cycleEval]

/-- A log appended with the empty log is itself. -/
theorem ChildLog.append_empty (L : ChildLog children) : L.append ChildLog.empty = L :=
  funext fun j => Module.Log.append_empty (children j) (L j)

/-- Two logs that are never both nonempty at one child append to a log in
either order. -/
theorem ChildLog.append_comm_of_disjoint (L ℓ₁ ℓ₂ : ChildLog children)
    (h : ∀ j, ℓ₁ j = Module.Log.empty (children j) ∨ ℓ₂ j = Module.Log.empty (children j)) :
    (L.append ℓ₁).append ℓ₂ = (L.append ℓ₂).append ℓ₁ := by
  funext j
  unfold ChildLog.append
  rcases h j with h | h <;> simp only [h, Module.Log.append_empty]

/-- A rule's log, built from the empty log, is empty at every instance its
body does not call. -/
theorem cycleEval_empty_outside (mode : Mode) (inv : (j : Fin S.length) → Invoker O (children j))
    (R : ChildState O children) (L : ChildLog children) {τ : Ty} (a : Action S [] τ)
    {α β v ℓ' α' β'} (h : cycleEval mode inv R L a .nil ChildLog.empty α β = .ok (v, ℓ', α', β'))
    (j : Fin S.length) (hj : j ∉ a.instances) : ℓ' j = Module.Log.empty (children j) :=
  cycleEval_frame mode inv R L a _ _ _ _ _ _ _ _ h j hj

/-- After a rule that fired with the log `ℓ₁`, an action that calls none
of the instances the rule calls runs as it would have before. -/
theorem cycleEval_append_disjoint (mode : Mode)
    (inv : (j : Fin S.length) → Invoker O (children j)) (R : ChildState O children)
    (L₀ L : ChildLog children) {τ σ : Ty} {Γ : Ctx} (a₁ : Action S [] τ) (a₂ : Action S Γ σ)
    (hd : ∀ j, j ∉ a₁.instances ∨ j ∉ a₂.instances) {α₁ β₁ v₁ ℓ₁ α₁' β₁'}
    (h₁ : cycleEval mode inv R L₀ a₁ .nil ChildLog.empty α₁ β₁ = .ok (v₁, ℓ₁, α₁', β₁'))
    (ρ : Env Γ) (ℓ : ChildLog children) (α : List (Fin S.length)) (β : Called S) :
    cycleEval mode inv R (L.append ℓ₁) a₂ ρ ℓ α β = cycleEval mode inv R L a₂ ρ ℓ α β := by
  apply cycleEval_local
  intro j hj
  have := cycleEval_empty_outside mode inv R L₀ a₁ h₁ j (by grind)
  simp only [ChildLog.append, this, Module.Log.append_empty]

/-- Over invokers whose reads only read, an action's run depends on the
earlier rules' log at the instances it writes, and on its writes only at
the instances it reads. -/
theorem cycleEval_local_reads (mode : Mode) (inv : (j : Fin S.length) → Invoker O (children j))
    (hinv : ∀ j, (inv j).ReadsOnly) (R : ChildState O children) (L L' : ChildLog children)
    {Γ : Ctx} {τ : Ty} (a : Action S Γ τ) (ρ : Env Γ) (ℓ : ChildLog children)
    (α : List (Fin S.length)) (β : Called S) (hw : ∀ j ∈ a.writes, L j = L' j)
    (hr : ∀ j ∈ a.instances, (L j).dropReads = (L' j).dropReads) :
    cycleEval mode inv R L a ρ ℓ α β = cycleEval mode inv R L' a ρ ℓ α β := by
  -- One case per equation of `cycleEval`: a value call reads the writes of
  -- the log at its callee only, an action call the log at its callee.
  have hv := fun j => (hinv j).value_eq
  fun_induction cycleEval mode inv R L a ρ ℓ α β
  all_goals grind [cycleEval]

/-- Over invokers whose reads only read, an action leaves the writes of
the rule's log as they were at every instance it does not write. -/
theorem cycleEval_dropReads_outside_writes (mode : Mode)
    (inv : (j : Fin S.length) → Invoker O (children j)) (hinv : ∀ j, (inv j).ReadsOnly)
    (R : ChildState O children) (L : ChildLog children) {Γ : Ctx} {τ : Ty} (a : Action S Γ τ) :
    ∀ (ρ : Env Γ) (ℓ : ChildLog children) (α : List (Fin S.length)) (β : Called S)
      (v : τ.denote) (ℓ' : ChildLog children) (α' : List (Fin S.length)) (β' : Called S),
      cycleEval mode inv R L a ρ ℓ α β = .ok (v, ℓ', α', β') →
      ∀ j, j ∉ a.writes → (ℓ' j).dropReads = (ℓ j).dropReads := by
  intro ρ ℓ α β v ℓ' α' β' h
  have hd := fun j => (hinv j).value_dropReads
  fun_induction cycleEval mode inv R L a ρ ℓ α β generalizing ℓ' α' β'
  all_goals try grind [cycleEval]
  -- The calls that succeed: a value call keeps the writes at its callee,
  -- an action call changes the log at its callee only, which it writes.
  all_goals cases h; grind

/-- Two logs that, at every child, are empty or both write nothing append
to a log in either order. -/
theorem ChildLog.append_comm_of_readOnly (L ℓ₁ ℓ₂ : ChildLog children)
    (h : ∀ j, ℓ₁ j = Module.Log.empty (children j) ∨ ℓ₂ j = Module.Log.empty (children j) ∨
      ((ℓ₁ j).ReadOnly ∧ (ℓ₂ j).ReadOnly)) :
    (L.append ℓ₁).append ℓ₂ = (L.append ℓ₂).append ℓ₁ := by
  funext j
  unfold ChildLog.append
  rcases h j with h | h | ⟨h₁, h₂⟩
  · simp only [h, Module.Log.append_empty]
  · simp only [h, Module.Log.append_empty]
  · exact Module.Log.append_append_comm_of_readOnly h₁ h₂

/-- Over invokers whose reads only read, after a rule that fired with the
log `ℓ₁`, an action that shares with the rule only instances neither of
them writes runs as it would have before. -/
theorem cycleEval_append_independent (mode : Mode)
    (inv : (j : Fin S.length) → Invoker O (children j)) (hinv : ∀ j, (inv j).ReadsOnly)
    (R : ChildState O children) (L₀ L : ChildLog children) {τ σ : Ty} {Γ : Ctx}
    (a₁ : Action S [] τ) (a₂ : Action S Γ σ)
    (hd : ∀ j, j ∉ a₁.instances ∨ j ∉ a₂.instances ∨ (j ∉ a₁.writes ∧ j ∉ a₂.writes))
    {α₁ β₁ v₁ ℓ₁ α₁' β₁'}
    (h₁ : cycleEval mode inv R L₀ a₁ .nil ChildLog.empty α₁ β₁ = .ok (v₁, ℓ₁, α₁', β₁'))
    (ρ : Env Γ) (ℓ : ChildLog children) (α : List (Fin S.length)) (β : Called S) :
    cycleEval mode inv R (L.append ℓ₁) a₂ ρ ℓ α β = cycleEval mode inv R L a₂ ρ ℓ α β := by
  symm
  apply cycleEval_local_reads mode inv hinv
  · -- an instance `a₂` writes: the rule does not call it
    intro j hj
    have := cycleEval_empty_outside mode inv R L₀ a₁ h₁ j
      (by grind [Action.mem_instances_of_mem_writes])
    simp only [ChildLog.append, this, Module.Log.append_empty]
  · -- an instance `a₂` calls: the rule does not call it, or only reads it
    intro j hj
    rcases hd j with h | h | ⟨h, -⟩
    · have := cycleEval_empty_outside mode inv R L₀ a₁ h₁ j h
      simp only [ChildLog.append, this, Module.Log.append_empty]
    · exact absurd hj h
    · exact (Module.Log.dropReads_append_of_readOnly
        (cycleEval_dropReads_outside_writes mode inv hinv R L₀ a₁ _ _ _ _ _ _ _ _ h₁ j h)).symm

end Body

/-! ### What a tick reports -/

namespace Fired

theorem append_def (a b : Fired) : a ++ b = ⟨a.fired ++ b.fired, a.failed ++ b.failed⟩ := rfl

@[simp] theorem append_empty (a : Fired) : a ++ Fired.empty = a := by
  simp [append_def, empty]

@[simp] theorem empty_append (a : Fired) : Fired.empty ++ a = a := by
  simp [append_def, empty]

theorem append_assoc (a b c : Fired) : a ++ b ++ c = a ++ (b ++ c) := by
  simp [append_def, List.append_assoc]

@[simp] theorem forget_append (a b : Fired) : (a ++ b).forget = a.forget ++ b.forget := by
  show (append a b).forget = append a.forget b.forget
  simp [forget, append]

@[simp] theorem forget_fire (a : Fired) (n : String) : (a.fire n).forget = a.forget.fire n := by
  simp [forget, fire]

@[simp] theorem forget_fail (a : Fired) (n : String) (f : Failure) :
    (a.fail n f).forget = a.forget.fail n .abort := by
  simp [forget, fail]

end Fired

namespace TickOut

variable {I : Interface}

theorem forget_values {out out' : TickOut I} (h : out.forget = out'.forget)
    (m : Fin I.values.length) {x y : Except Failure I.values[m].ret.denote}
    (hxy : Agree Eq x y) :
    ({ out with values := updateAt out.values m (some x) } : TickOut I).forget =
      ({ out' with values := updateAt out'.values m (some y) } : TickOut I).forget := by
  simp only [forget, mk.injEq] at h ⊢
  refine ⟨funext fun m' => ?_, h.2⟩
  by_cases hm : m' = m
  · subst hm
    cases x <;> cases y <;> simp_all [Agree, Except.mapError]
  · simp [updateAt_ne _ _ hm, congrFun h.1 m']

theorem forget_actions {out out' : TickOut I} (h : out.forget = out'.forget)
    (m : Fin I.actions.length) {x y : Except Failure Unit} (hxy : Agree (fun _ _ => True) x y) :
    ({ out with actions := updateAt out.actions m (some x) } : TickOut I).forget =
      ({ out' with actions := updateAt out'.actions m (some y) } : TickOut I).forget := by
  simp only [forget, mk.injEq] at h ⊢
  refine ⟨h.1, funext fun m' => ?_⟩
  by_cases hm : m' = m
  · subst hm
    cases x <;> cases y <;> simp_all [Agree, Except.mapError]
  · simp [updateAt_ne _ _ hm, congrFun h.2 m']

end TickOut

/-! ### Schedules -/

namespace Module

/-- A register no rule touched keeps its value when no reset is asserted,
whatever the clock. -/
@[grind =] theorem commitReg_empty (r : Reg) (cs : String → Bool) (R : r.ty.denote) :
    commitReg r cs (fun _ => false) RegLog.empty R = R := by
  unfold commitReg
  split <;> (try split) <;> rfl

/-- A memory no rule wrote keeps its contents, whatever the clock. -/
@[grind =] theorem commitMem_empty (m : Mem) (cs : String → Bool) (R : m.Contents) :
    commitMem m cs MemLog.empty R = R := by
  unfold commitMem
  split <;> rfl

/-- Committing a memory's empty log leaves its contents as they were, for
every clock and whatever resets are asserted. -/
@[grind =] theorem commit_mem_empty (O : Oracle) (cs resets : String → Bool) (m : Mem)
    (R : (mem m).State O) :
    (mem m).commit O cs resets R (Log.empty (mem m)) = R :=
  commitMem_empty m cs R

/-- A node runs its schedule item by item (`Body.runItem`), its children's
invokers for the calls and, for the `inst` items, the schedules of their
clock ports bound to the clock (`Module.childRun`). -/
theorem runSchedule_node {S : Scope} (mode : Mode) (O : Oracle) (c : String) (b : Body S)
    (cs : (j : Fin S.length) → Module S[j].2) (env : Option (TickEnv b.iface))
    (path : List String) (R : Body.ChildState O cs) (L : Body.ChildLog cs) :
    (Module.node b cs).runSchedule mode O c env path R L =
      (b.schedule c).foldl
        (fun acc item => b.runItem mode (Module.childInvokers mode O cs)
          (Module.childRun mode O c b.binds cs path) env path R item acc)
        (L, TickOut.empty _, Fired.empty) := rfl

/-- `runTicking` of no clocks does nothing. -/
@[simp] theorem runTicking_nil (mode : Mode) (O : Oracle) {I : Interface} (M : Module I)
    (path : List String) (R : M.State O) (L : M.Log) :
    M.runTicking mode O [] path R L = (L, Fired.empty) := rfl

/-- `runTicking` of the clocks `c :: cs` runs `c`'s schedule, then those
of `cs` from the log it leaves, the rules of `c`'s first. -/
theorem runTicking_cons (mode : Mode) (O : Oracle) {I : Interface} (M : Module I) (c : String)
    (cs : List String) (path : List String) (R : M.State O) (L : M.Log) :
    M.runTicking mode O (c :: cs) path R L =
      let r := M.runSchedule mode O c none path R L
      let r' := M.runTicking mode O cs path R r.1
      (r'.1, r.2.2 ++ r'.2) := by
  simp only [runTicking, List.foldl_cons]
  generalize (M.runSchedule mode O c none path R L) = r
  obtain ⟨L₁, out, f⟩ := r
  simp only [Fired.empty_append]
  generalize f = f
  induction cs generalizing L₁ f with
  | nil => simp
  | cons c' cs ih =>
    simp only [List.foldl_cons]
    generalize M.runSchedule mode O c' none path R L₁ = r
    obtain ⟨L₂, out₂, f₂⟩ := r
    rw [ih L₂ (f ++ f₂), ih L₂ (Fired.empty ++ f₂)]
    simp [Fired.append_assoc, Fired.empty_append]

/-- `runTicking` of a module whose every schedule leaves the log as it was
and runs no rule does nothing. -/
theorem runTicking_idle (mode : Mode) (O : Oracle) {I : Interface} (M : Module I)
    (cs : List String) (path : List String) (R : M.State O) (L : M.Log)
    (h : ∀ c L, (M.runSchedule mode O c none path R L).1 = L ∧
      (M.runSchedule mode O c none path R L).2.2 = Fired.empty) :
    M.runTicking mode O cs path R L = (L, Fired.empty) := by
  induction cs with
  | nil => rfl
  | cons c cs ih => simp [runTicking_cons, (h c L).1, (h c L).2, ih]

/-- A tree without rules does nothing below the top, where the
environment calls nothing: every rule item is out of range, every `inst`
item runs a child's schedules, which do nothing in turn, and every
`value` and `action` item waits for an environment. So a leaf has no
schedule to speak of: a register, a memory, an extern, a reset level, or a
node with neither children nor rules, such as a flattening's token. -/
theorem runSchedule_rules_nil (mode : Mode) (O : Oracle) (c : String) {I : Interface}
    (M : Module I) (hM : M.rules = []) (path : List String) (R : M.State O) (L : M.Log) :
    M.runSchedule mode O c none path R L = (L, TickOut.empty I, Fired.empty) := by
  induction M generalizing c path with
  | @node S body children ih =>
    simp only [rules, List.append_eq_nil_iff, List.map_eq_nil_iff, List.flatMap_eq_nil_iff,
      List.mem_finRange, true_implies] at hM
    obtain ⟨hr, hch⟩ := hM
    refine (runSchedule_node mode O c body children none path R L).trans ?_
    have hsub : ∀ j Rj Lj,
        Module.childRun mode O c body.binds children path j Rj Lj = (Lj, Fired.empty) :=
      fun j Rj Lj => runTicking_idle mode O (children j) _ _ Rj Lj
        fun c' L' => by rw [ih j c' (hch j) _ Rj L']; exact ⟨rfl, rfl⟩
    induction body.schedule c with
    | nil => rfl
    | cons item items ih' =>
      refine (congrArg (List.foldl _ · items) ?_).trans ih'
      cases item with
      | rule i => exact absurd i.isLt (by simp [hr])
      | inst j =>
        simp only [Body.runItem, hsub]
        exact Prod.ext (updateAt_self (L : Body.ChildLog children) j) rfl
      | value m => rfl
      | action m => rfl
  | _ => rfl

/-- A child without rules does nothing where an `inst` item runs it,
whatever its ports are bound to (`runSchedule_rules_nil`). -/
theorem childRun_rules_nil {S : Scope} (mode : Mode) (O : Oracle) (c : String)
    (binds : Fin S.length → Binding) (cs : (j : Fin S.length) → Module S[j].2)
    (path : List String) (j : Fin S.length) (h : (cs j).rules = []) (Rj : (cs j).State O)
    (Lj : (cs j).Log) : Module.childRun mode O c binds cs path j Rj Lj = (Lj, Fired.empty) :=
  runTicking_idle mode O (cs j) _ _ Rj Lj fun c' L' => by
    rw [runSchedule_rules_nil mode O c' (cs j) h _ Rj L']; exact ⟨rfl, rfl⟩

end Module

namespace Body

variable {S : Scope} {O : Oracle} {children : (j : Fin S.length) → Module S[j].2}

/-- What an item does to the log and the environment's results does not
depend on the rules run before it. -/
theorem runItem_log_out (mode : Mode) (b : Body S)
    (inv : (j : Fin S.length) → Invoker O (children j))
    (sub : (j : Fin S.length) → (children j).State O → (children j).Log → (children j).Log × Fired)
    (env : Option (TickEnv b.iface)) (path : List String) (R : ChildState O children)
    (item : SchedItem S b.iface b.rules.length) (L : ChildLog children) (out : TickOut b.iface)
    (f f' : Fired) :
    (b.runItem mode inv sub env path R item (L, out, f)).1 =
        (b.runItem mode inv sub env path R item (L, out, f')).1 ∧
      (b.runItem mode inv sub env path R item (L, out, f)).2.1 =
        (b.runItem mode inv sub env path R item (L, out, f')).2.1 := by
  cases item <;> simp only [runItem] <;> repeat' (first | split | simp only [and_self])

/-- A body derives a reset of a name exactly when the name is among its
derived resets' names. -/
theorem isDerived_eq_contains (body : Body S) (x : String) :
    body.isDerived x = body.derivedNames.contains x := by
  rw [Bool.eq_iff_iff]
  simp only [isDerived, derivedNames, List.any_eq_true, beq_iff_eq, List.contains_iff_mem,
    List.mem_map]

/-- The derived resets a body asserts, among those `join` takes, on `R`. -/
theorem derivedAsserted_contains (body : Body S) (join : String → ResetKind → Bool)
    (R : ChildState O children) (x : String) :
    (body.derivedAsserted O children join R).contains x = true ↔
      ∃ d ∈ body.derived, join d.clock d.kind = true ∧ d.asserted O children R = true ∧
        d.name = x := by
  simp only [derivedAsserted, List.contains_iff_mem, List.mem_map, List.mem_filter,
    Bool.and_eq_true]
  constructor
  · rintro ⟨d, ⟨hd, hj, ha⟩, rfl⟩; exact ⟨d, hd, hj, ha, rfl⟩
  · rintro ⟨d, hd, hj, ha, rfl⟩; exact ⟨d, ⟨hd, hj, ha⟩, rfl⟩

end Body

/-- Two members of a list whose images are distinct are equal when their
images are. -/
theorem _root_.Tuna.eq_of_nodup_map {α β : Type _} (f : α → β) :
    ∀ {l : List α}, (l.map f).Nodup → ∀ {x y : α}, x ∈ l → y ∈ l → f x = f y → x = y
  | [], _, _, _, hx, _, _ => absurd hx List.not_mem_nil
  | a :: l, h, x, y, hx, hy, hf => by
    simp only [List.map_cons, List.nodup_cons, List.mem_map, not_exists, not_and] at h
    simp only [List.mem_cons] at hx hy
    rcases hx with hx | hx <;> rcases hy with hy | hy
    · exact hx.trans hy.symm
    · subst hx; exact absurd hf.symm (h.1 y hy)
    · subst hy; exact absurd hf (h.1 x hx)
    · exact eq_of_nodup_map f h.2 hx hy hf

/-- An extern presented resets that agree on its reset ports does the same. -/
theorem Denot.resetPorts_congr {I : Interface} (d : Denot I) (P P' : String → Bool)
    (h : ∀ r ∈ I.resets, P r.name = P' r.name) (s : d.State) :
    d.resetPorts P s = d.resetPorts P' s := by
  unfold Denot.resetPorts
  generalize I.resets = rs at h
  induction rs generalizing s with
  | nil => rfl
  | cons r rs ih =>
    simp only [List.foldl_cons]
    rw [h r (List.mem_cons_self ..)]
    exact ih _ fun r' hr' => h r' (List.mem_cons_of_mem _ hr')

namespace Module

/-- The commit of a module tree depends on the resets presented to it only
at the names it uses and does not resolve itself (`Module.resetNamesUp`),
and on the clocks. -/
theorem commit_congr {O : Oracle} {I : Interface} (M : Module I) :
    ∀ (cs cs' P P' : String → Bool), (∀ x, cs x = cs' x) → (∀ x ∈ M.resetNamesUp, P x = P' x) →
      ∀ (s : M.State O) (l : M.Log), M.commit O cs P s l = M.commit O cs' P' s l := by
  induction M with
  | reg r =>
    intro cs cs' P P' hcs hP s l
    obtain rfl : cs = cs' := funext hcs
    simp only [commit, commitReg]
    rcases hr : r.reset with _ | x
    · rfl
    · have hx := hP x (by simp [resetNamesUp, hr])
      simp only [hx]
      rfl
  | mem m =>
    intro cs cs' P P' hcs _ s l
    obtain rfl : cs = cs' := funext hcs
    rfl
  | extern e J args =>
    intro cs cs' P P' hcs hP s l
    obtain rfl : cs = cs' := funext hcs
    simp only [commit, commitExtern]
    exact Denot.resetPorts_congr _ P P' (fun r hr => hP r.name
      (by simp only [resetNamesUp, List.mem_map]; exact ⟨r, hr, rfl⟩)) _
  | rst r clock => intros; rfl
  | @node S body children ih =>
    intro cs cs' P P' hcs hP s l
    funext j
    refine ih j _ _ _ _ (fun x => hcs _) (fun y hy => ?_) (s j) (l j)
    simp only [commitResets, Body.resetPred]
    split
    · rename_i hz
      obtain rfl : cs = cs' := funext hcs
      rfl
    · rename_i hz
      exact hP _ (List.mem_filter.mpr ⟨List.mem_flatMap.mpr ⟨j, List.mem_finRange j,
        List.mem_map_of_mem hy⟩, by simp [hz]⟩)

/-- A reset of a module tree depends on the reset ports asserted only at
the names it uses and does not resolve itself (`Module.resetNamesUp`). -/
theorem reset_congr {O : Oracle} {I : Interface} (M : Module I) :
    ∀ (P P' ds : String → Bool), (∀ x ∈ M.resetNamesUp, P x = P' x) →
      ∀ (s : M.State O), M.reset O P ds s = M.reset O P' ds s := by
  induction M with
  | reg r =>
    intro P P' ds hP s
    show (match r.reset with
      | some x => if P x = true then r.init else s
      | none => s) = (match r.reset with
      | some x => if P' x = true then r.init else s
      | none => s)
    rcases hr : r.reset with _ | x
    · rfl
    · have hx := hP x (by simp [resetNamesUp, hr])
      simp only [hx]
  | mem m => intros; rfl
  | extern e J args =>
    intro P P' ds hP s
    exact Denot.resetPorts_congr _ P P' (fun r hr => hP r.name
      (by simp only [resetNamesUp, List.mem_map]; exact ⟨r, hr, rfl⟩)) _
  | rst r clock => intros; rfl
  | @node S body children ih =>
    intro P P' ds hP s
    funext j
    refine ih j _ _ _ (fun y hy => ?_) (s j)
    simp only [Body.resetPred]
    split
    · rfl
    · rename_i hz
      exact hP _ (List.mem_filter.mpr ⟨List.mem_flatMap.mpr ⟨j, List.mem_finRange j,
        List.mem_map_of_mem hy⟩, by simp [hz]⟩)

/-- Setting the levels of a module tree depends on the resets named only at
the names it uses and does not resolve itself. -/
theorem level_congr {O : Oracle} {I : Interface} (M : Module I) :
    ∀ (P P' : String → Bool), (∀ x ∈ M.resetNamesUp, P x = P' x) →
      ∀ (b : Bool) (s : M.State O), M.level O P b s = M.level O P' b s := by
  induction M with
  | rst r clock =>
    intro P P' hP b s
    show (if P r = true then b else s) = (if P' r = true then b else s)
    rw [hP r (by simp [resetNamesUp])]
  | @node S body children ih =>
    intro P P' hP b s
    funext j
    refine ih j _ _ (fun y hy => ?_) b (s j)
    simp only [Body.resetPred]
    split
    · rfl
    · rename_i hz
      exact hP _ (List.mem_filter.mpr ⟨List.mem_flatMap.mpr ⟨j, List.mem_finRange j,
        List.mem_map_of_mem hy⟩, by simp [hz]⟩)
  | _ => intros; rfl

/-- A settle of a module tree depends on the resets asserted and the levels
set only at the names it uses and does not resolve itself. -/
theorem settle_congr {O : Oracle} {I : Interface} (M : Module I) :
    ∀ (p p' : String → Bool) (lv lv' : String → Option Bool), (∀ x ∈ M.resetNamesUp, p x = p' x) →
      (∀ x ∈ M.resetNamesUp, lv x = lv' x) →
      ∀ (s₀ s : M.State O), M.settle O p lv s₀ s = M.settle O p' lv' s₀ s := by
  induction M with
  | reg r =>
    intro p p' lv lv' hp _ s₀ s
    show (match r.reset with
      | some x => if p x = true then r.init else s
      | none => s) = (match r.reset with
      | some x => if p' x = true then r.init else s
      | none => s)
    rcases hr : r.reset with _ | x
    · rfl
    · have hx := hp x (by simp [resetNamesUp, hr])
      simp only [hx]
  | mem m => intros; rfl
  | extern e J args =>
    intro p p' lv lv' hp _ s₀ s
    exact Denot.resetPorts_congr _ p p' (fun r hr => hp r.name
      (by simp only [resetNamesUp, List.mem_map]; exact ⟨r, hr, rfl⟩)) _
  | rst r clock =>
    intro p p' lv lv' _ hlv s₀ s
    show (lv r).getD s = (lv' r).getD s
    rw [hlv r (by simp [resetNamesUp])]
  | @node S body children ih =>
    intro p p' lv lv' hp hlv s₀ s
    funext j
    have hup : ∀ y ∈ (children j).resetNamesUp, body.isDerived ((body.binds j).reset y) = false →
        (body.binds j).reset y ∈ (node body children).resetNamesUp := fun y hy hz =>
      List.mem_filter.mpr ⟨List.mem_flatMap.mpr ⟨j, List.mem_finRange j,
        List.mem_map_of_mem hy⟩, by simp [hz]⟩
    refine ih j _ _ _ _ (fun y hy => ?_) (fun y hy => ?_) (s₀ j) (s j)
    · simp only [Body.resetPred]
      split
      · rfl
      · rename_i hz; exact hp _ (hup y hy (by simpa using hz))
    · simp only [Body.levelPred]
      split
      · rfl
      · rename_i hz; exact hlv _ (hup y hy (by simpa using hz))

end Module

end Tuna
