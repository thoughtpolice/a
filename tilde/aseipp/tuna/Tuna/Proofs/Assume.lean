-- SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
-- SPDX-License-Identifier: Apache-2.0

module

public import Tuna.Opt.Local
public import Tuna.Proofs.Equiv
public import Tuna.Proofs.KernelEquiv
public import Tuna.Proofs.Guard
public import Tuna.Proofs.Schedule

/-!
# Conditions already decided

Why `Opt.assumeConds` is sound (`Tuna.Opt.Assume`, "Conditions already
decided" in `notes/design.md`), in `Mode.fjfj`: a tick equivalence over
leaf children (`Opt.assumeConds_tickEquiv`, `Opt.assumeConds_sameFired`)
and a kernel equivalence over any children (`Opt.assumeConds_kernelEquiv`).

- An action without variables runs alike in every context and
  environment (`Action.retarget?_cycleEval`, `Action.retarget?_eval`), so
  a fact moves in and out of a `let`.
- The marks of reads (`Module.Log.Marks`: a register's or a memory's
  `rd0` and `rd1`, an extern's value methods called) only accumulate in a
  rule's log (`Body.cycleEval_marks`), and over leaf children a value call
  made again from a log with the marks it left returns what it returned
  and leaves that log as it is (`Module.value_reread`): a read looks at the
  state the cycle started in and at the earlier rules' log, never at the
  rule's own. So an action without action calls that succeeded, run again
  later in the same run, from any α and β, succeeds with the same value and
  leaves the log and α as they are (`Body.cycleEval_reread`); in the
  kernel likewise, over any children, since a value call reads the state
  the rule started in (`Body.eval_reread`).
- That is what a fact says (`Opt.Holds`, `Opt.KHolds`): run again from
  any log with the marks of the point it is known at, the condition
  succeeds with its value and changes nothing but β. A condition without
  action calls that ran gives facts (`Opt.learn_valid`,
  `Opt.learn_kvalid`), and the facts decide what `Opt.Facts.decide` says
  they do (`Opt.Facts.decide_holds`, `Opt.Facts.decide_kholds`): the same
  syntax by `Action.beqHet_spec`, and an interval by the shape of an
  atom with a bound (`Action.bound?_shape`).
- So `Opt.assume F a` runs as `a` does from any point where the facts
  `F` hold, and the facts it returns hold after a run of `a`
  (`Opt.assume_cycle`, `Opt.assume_eval`); from no facts, it is an
  equivalence (`Action.CycleEquivOn` over leaf children,
  `Action.EvalEquiv`), which `Body.Parts.mapActions` lifts to the parts.
-/

@[expose] public section

namespace Tuna

/-! ## Actions without variables -/

namespace Action

variable {S : Scope}

/-- An action without variables runs within a cycle as its copy in another
context does, in any environments. -/
theorem retarget?_cycleEval {O : Oracle} {children : (j : Fin S.length) → Module S[j].2}
    (mode : Mode) (inv : (j : Fin S.length) → Invoker O (children j))
    (R : Body.ChildState O children) (L : Body.ChildLog children) {Γ : Ctx} {τ : Ty}
    (a : Action S Γ τ) :
    ∀ {Γ' : Ctx} {a' : Action S Γ' τ}, a.retarget? Γ' = some a' →
      ∀ (ρ : Env Γ) (ρ' : Env Γ') (ℓ : Body.ChildLog children) (α : List (Fin S.length))
        (β : Body.Called S),
        Body.cycleEval mode inv R L a ρ ℓ α β = Body.cycleEval mode inv R L a' ρ' ℓ α β := by
  induction a with
  | const v | abort =>
    intro Γ' a' h ρ ρ' ℓ α β
    simp only [retarget?, Option.some.injEq] at h
    subst h
    rfl
  | var x => intro Γ' a' h; simp [retarget?] at h
  | let_ x e body ihe ihb =>
    intro Γ' a' h ρ ρ' ℓ α β
    simp only [retarget?] at h
    split at h
    · rename_i e' body' he hb
      simp only [Option.some.injEq] at h
      subst h
      rw [Body.cycleEval_let, Body.cycleEval_let, ihe he ρ ρ']
      congr 1
      funext r
      exact ihb hb _ _ _ _ _
    · simp at h
  | seq a b iha ihb =>
    intro Γ' a' h ρ ρ' ℓ α β
    simp only [retarget?] at h
    split at h
    · rename_i a'' b' ha hb
      simp only [Option.some.injEq] at h
      subst h
      rw [Body.cycleEval_seq, Body.cycleEval_seq, iha ha ρ ρ']
      congr 1
      funext r
      exact ihb hb _ _ _ _ _
    · simp at h
  | ite c t e ihc iht ihe =>
    intro Γ' a' h ρ ρ' ℓ α β
    simp only [retarget?] at h
    split at h
    · rename_i c' t' e' hc ht he
      simp only [Option.some.injEq] at h
      subst h
      rw [Body.cycleEval_ite, Body.cycleEval_ite, ihc hc ρ ρ']
      congr 1
      funext r
      rw [iht ht ρ ρ', ihe he ρ ρ']
    · simp at h
  | unop op a iha =>
    intro Γ' a' h ρ ρ' ℓ α β
    simp only [retarget?, Option.map_eq_some_iff] at h
    obtain ⟨a'', ha, rfl⟩ := h
    rw [Body.cycleEval_unop, Body.cycleEval_unop, iha ha ρ ρ']
  | binop op a b iha ihb =>
    intro Γ' a' h ρ ρ' ℓ α β
    simp only [retarget?] at h
    split at h
    · rename_i a'' b' ha hb
      simp only [Option.some.injEq] at h
      subst h
      rw [Body.cycleEval_binop, Body.cycleEval_binop, iha ha ρ ρ']
      congr 1
      funext r
      rw [ihb hb ρ ρ']
    · simp at h
  | callValue j m arg ih =>
    intro Γ' a' h ρ ρ' ℓ α β
    simp only [retarget?, Option.map_eq_some_iff] at h
    obtain ⟨arg', ha, rfl⟩ := h
    rw [Body.cycleEval_callValue_mode, Body.cycleEval_callValue_mode, ih ha ρ ρ']
  | callAction j m arg ih =>
    intro Γ' a' h ρ ρ' ℓ α β
    simp only [retarget?, Option.map_eq_some_iff] at h
    obtain ⟨arg', ha, rfl⟩ := h
    rw [Body.cycleEval_callAction, Body.cycleEval_callAction, ih ha ρ ρ']

/-- An action without variables runs in the kernel as its copy in another
context does, in any environments. -/
theorem retarget?_eval (mode : Mode) (subs : (j : Fin S.length) → Denot S[j].2)
    (s : Body.State subs) {Γ : Ctx} {τ : Ty} (a : Action S Γ τ) :
    ∀ {Γ' : Ctx} {a' : Action S Γ' τ}, a.retarget? Γ' = some a' →
      ∀ (ρ : Env Γ) (ρ' : Env Γ') (α : Body.Written subs) (β : Body.Called S),
        Body.eval mode subs s a ρ α β = Body.eval mode subs s a' ρ' α β := by
  induction a with
  | const v | abort =>
    intro Γ' a' h ρ ρ' α β
    simp only [retarget?, Option.some.injEq] at h
    subst h
    rfl
  | var x => intro Γ' a' h; simp [retarget?] at h
  | let_ x e body ihe ihb =>
    intro Γ' a' h ρ ρ' α β
    simp only [retarget?] at h
    split at h
    · rename_i e' body' he hb
      simp only [Option.some.injEq] at h
      subst h
      rw [Body.eval_let, Body.eval_let, ihe he ρ ρ']
      congr 1
      funext r
      exact ihb hb _ _ _ _
    · simp at h
  | seq a b iha ihb =>
    intro Γ' a' h ρ ρ' α β
    simp only [retarget?] at h
    split at h
    · rename_i a'' b' ha hb
      simp only [Option.some.injEq] at h
      subst h
      rw [Body.eval_seq, Body.eval_seq, iha ha ρ ρ']
      congr 1
      funext r
      exact ihb hb _ _ _ _
    · simp at h
  | ite c t e ihc iht ihe =>
    intro Γ' a' h ρ ρ' α β
    simp only [retarget?] at h
    split at h
    · rename_i c' t' e' hc ht he
      simp only [Option.some.injEq] at h
      subst h
      rw [Body.eval_ite, Body.eval_ite, ihc hc ρ ρ']
      congr 1
      funext r
      rw [iht ht ρ ρ', ihe he ρ ρ']
    · simp at h
  | unop op a iha =>
    intro Γ' a' h ρ ρ' α β
    simp only [retarget?, Option.map_eq_some_iff] at h
    obtain ⟨a'', ha, rfl⟩ := h
    rw [Body.eval_unop, Body.eval_unop, iha ha ρ ρ']
  | binop op a b iha ihb =>
    intro Γ' a' h ρ ρ' α β
    simp only [retarget?] at h
    split at h
    · rename_i a'' b' ha hb
      simp only [Option.some.injEq] at h
      subst h
      rw [Body.eval_binop, Body.eval_binop, iha ha ρ ρ']
      congr 1
      funext r
      rw [ihb hb ρ ρ']
    · simp at h
  | callValue j m arg ih =>
    intro Γ' a' h ρ ρ' α β
    simp only [retarget?, Option.map_eq_some_iff] at h
    obtain ⟨arg', ha, rfl⟩ := h
    rw [Body.eval_callValue_mode, Body.eval_callValue_mode, ih ha ρ ρ']
  | callAction j m arg ih =>
    intro Γ' a' h ρ ρ' α β
    simp only [retarget?, Option.map_eq_some_iff] at h
    obtain ⟨arg', ha, rfl⟩ := h
    rw [Body.eval_callAction, Body.eval_callAction, ih ha ρ ρ']

/-! ## Atoms with a bound, in both semantics -/

variable {Γ : Ctx}

theorem cycleEval_binop_const_right {O : Oracle} {children : (j : Fin S.length) → Module S[j].2}
    (mode : Mode) (inv : (j : Fin S.length) → Invoker O (children j))
    (R : Body.ChildState O children) (L : Body.ChildLog children) {σ₁ σ₂ τ : Ty}
    (op : Binop σ₁ σ₂ τ) (a : Action S Γ σ₁) (c : σ₂.denote) (ρ : Env Γ)
    (ℓ : Body.ChildLog children) (α : List (Fin S.length)) (β : Body.Called S) :
    Body.cycleEval mode inv R L (.binop op a (.const c)) ρ ℓ α β =
      (Body.cycleEval mode inv R L a ρ ℓ α β).map (Prod.map (fun x => op.eval x c) id) := by
  rw [Body.cycleEval_binop]
  cases Body.cycleEval mode inv R L a ρ ℓ α β <;> rfl

theorem cycleEval_binop_const_left {O : Oracle} {children : (j : Fin S.length) → Module S[j].2}
    (mode : Mode) (inv : (j : Fin S.length) → Invoker O (children j))
    (R : Body.ChildState O children) (L : Body.ChildLog children) {σ₁ σ₂ τ : Ty}
    (op : Binop σ₁ σ₂ τ) (c : σ₁.denote) (b : Action S Γ σ₂) (ρ : Env Γ)
    (ℓ : Body.ChildLog children) (α : List (Fin S.length)) (β : Body.Called S) :
    Body.cycleEval mode inv R L (.binop op (.const c) b) ρ ℓ α β =
      (Body.cycleEval mode inv R L b ρ ℓ α β).map (Prod.map (fun x => op.eval c x) id) := by
  rw [Body.cycleEval_binop]
  simp only [Body.cycleEval, Except.bind]
  cases Body.cycleEval mode inv R L b ρ ℓ α β <;> rfl

theorem eval_binop_const_right (mode : Mode) (subs : (j : Fin S.length) → Denot S[j].2)
    (s : Body.State subs) {σ₁ σ₂ τ : Ty} (op : Binop σ₁ σ₂ τ) (a : Action S Γ σ₁)
    (c : σ₂.denote) (ρ : Env Γ) (α : Body.Written subs) (β : Body.Called S) :
    Body.eval mode subs s (.binop op a (.const c)) ρ α β =
      (Body.eval mode subs s a ρ α β).map (Prod.map (fun x => op.eval x c) id) := by
  rw [Body.eval_binop]
  cases Body.eval mode subs s a ρ α β <;> rfl

theorem eval_binop_const_left (mode : Mode) (subs : (j : Fin S.length) → Denot S[j].2)
    (s : Body.State subs) {σ₁ σ₂ τ : Ty} (op : Binop σ₁ σ₂ τ) (c : σ₁.denote)
    (b : Action S Γ σ₂) (ρ : Env Γ) (α : Body.Written subs) (β : Body.Called S) :
    Body.eval mode subs s (.binop op (.const c) b) ρ α β =
      (Body.eval mode subs s b ρ α β).map (Prod.map (fun x => op.eval c x) id) := by
  rw [Body.eval_binop]
  simp only [Body.eval, Except.bind]
  cases Body.eval mode subs s b ρ α β <;> rfl

/-- A comparison with a bound (`compareBound?`) is a function `f` of the
expression it bounds, applied after the expression's run in both
semantics (the other operand is a constant), and `f` holds of a value
(negated if `neg`) only in the interval. -/
theorem compareBound?_shape {σ₁ σ₂ : Ty} {neg : Bool} {op : Binop σ₁ σ₂ .bool}
    {a : Action S Γ σ₁} {b : Action S Γ σ₂} {τ : Ty} {e : Action S Γ τ} {lo hi : Nat}
    (h : compareBound? neg op a b = some ⟨τ, e, lo, hi⟩) :
    ∃ f : τ.denote → Ty.bool.denote,
      (∀ x, (bif neg then ~~~f x else f x) = 1#1 → lo ≤ x.toNat ∧ x.toNat ≤ hi) ∧
      (∀ {O : Oracle} {children : (j : Fin S.length) → Module S[j].2} (mode : Mode)
        (inv : (j : Fin S.length) → Invoker O (children j)) (R : Body.ChildState O children)
        (L : Body.ChildLog children) (ρ : Env Γ) (ℓ : Body.ChildLog children)
        (α : List (Fin S.length)) (β : Body.Called S),
        Body.cycleEval mode inv R L (.binop op a b) ρ ℓ α β =
          (Body.cycleEval mode inv R L e ρ ℓ α β).map (Prod.map f id)) ∧
      (∀ (mode : Mode) (subs : (j : Fin S.length) → Denot S[j].2) (s : Body.State subs)
        (ρ : Env Γ) (α : Body.Written subs) (β : Body.Called S),
        Body.eval mode subs s (.binop op a b) ρ α β =
          (Body.eval mode subs s e ρ α β).map (Prod.map f id)) := by
  unfold compareBound? at h
  cases neg <;>
    simp only [Bool.false_eq_true, ↓reduceIte] at h <;>
    split at h <;> (try split at h) <;> (try cases h) <;>
    obtain rfl := const?_eq_some ‹_›
  -- The expression is the left operand, the constant the right, or the other way.
  all_goals
    first
    | refine ⟨_, ?_,
        fun mode inv R L ρ ℓ α β => cycleEval_binop_const_right mode inv R L _ _ _ ρ ℓ α β,
        fun mode subs s ρ α β => eval_binop_const_right mode subs s _ _ _ ρ α β⟩
    | refine ⟨_, ?_,
        fun mode inv R L ρ ℓ α β => cycleEval_binop_const_left mode inv R L _ _ _ ρ ℓ α β,
        fun mode subs s ρ α β => eval_binop_const_left mode subs s _ _ _ ρ α β⟩
  -- What the comparison says of the value, and that it is below `2 ^ n`.
  all_goals
    intro x hv
    simp only [Binop.eval, Bool.cond_false, Bool.cond_true] at hv
    first
    | have hh := Ty.ofBool_eq_one hv
    | have hh := Ty.not_ofBool_eq_one hv
    simp only [beq_iff_eq, BitVec.ult, BitVec.ule, decide_eq_true_eq, decide_eq_false_iff_not,
      Nat.not_lt, Nat.not_le] at hh
    have := x.isLt
    try subst hh
    omega

/-- An atom with a bound (`bound?`) is a function `f` of the expression it
bounds, applied after the expression's run in both semantics, and `f`
holds of a value only in the interval. -/
theorem bound?_shape {g : Action S Γ .bool} {τ : Ty} {e : Action S Γ τ} {lo hi : Nat}
    (h : g.bound? = some ⟨τ, e, lo, hi⟩) :
    ∃ f : τ.denote → Ty.bool.denote,
      (∀ x, f x = 1#1 → lo ≤ x.toNat ∧ x.toNat ≤ hi) ∧
      (∀ {O : Oracle} {children : (j : Fin S.length) → Module S[j].2} (mode : Mode)
        (inv : (j : Fin S.length) → Invoker O (children j)) (R : Body.ChildState O children)
        (L : Body.ChildLog children) (ρ : Env Γ) (ℓ : Body.ChildLog children)
        (α : List (Fin S.length)) (β : Body.Called S),
        Body.cycleEval mode inv R L g ρ ℓ α β =
          (Body.cycleEval mode inv R L e ρ ℓ α β).map (Prod.map f id)) ∧
      (∀ (mode : Mode) (subs : (j : Fin S.length) → Denot S[j].2) (s : Body.State subs)
        (ρ : Env Γ) (α : Body.Written subs) (β : Body.Called S),
        Body.eval mode subs s g ρ α β =
          (Body.eval mode subs s e ρ α β).map (Prod.map f id)) := by
  unfold bound? at h
  split at h
  · exact compareBound?_shape h
  · split at h
    · obtain ⟨f, hf, hc, hk⟩ := compareBound?_shape h
      refine ⟨fun x => ~~~f x, hf, ?_, ?_⟩
      · intro O children mode inv R L ρ ℓ α β
        rw [Body.cycleEval_unop, hc]
        cases Body.cycleEval mode inv R L e ρ ℓ α β <;> rfl
      · intro mode subs s ρ α β
        rw [Body.eval_unop, hk]
        cases Body.eval mode subs s e ρ α β <;> rfl
    · cases h
  · cases h

end Action

/-! ## The marks of reads -/

namespace Module

variable {O : Oracle}

/-- `l'` has the marks of the reads of `l`: a register's or a memory's
reads through either port, an extern's value methods called. A reset
level's log has none, and a node's none here, since the facts below are
of leaves. -/
def Log.Marks : {I : Interface} → (M : Module I) → M.Log → M.Log → Prop
  | _, reg _, l, l' =>
    (RegLog.rd0 l = true → RegLog.rd0 l' = true) ∧ (RegLog.rd1 l = true → RegLog.rd1 l' = true)
  | _, mem _, l, l' =>
    (MemLog.rd0 l = true → MemLog.rd0 l' = true) ∧ (MemLog.rd1 l = true → MemLog.rd1 l' = true)
  | _, extern _ _ _, l, l' => ∀ m, ExternLog.rd l m = true → ExternLog.rd l' m = true
  | _, rst _ _, _, _ => True
  | _, node _ _, _, _ => True

theorem Log.Marks.refl {I : Interface} (M : Module I) (l : M.Log) : Log.Marks M l l := by
  cases M <;> simp [Log.Marks]

theorem Log.Marks.trans {I : Interface} {M : Module I} {l₁ l₂ l₃ : M.Log}
    (h₁ : Log.Marks M l₁ l₂) (h₂ : Log.Marks M l₂ l₃) : Log.Marks M l₁ l₃ := by
  cases M <;> simp only [Log.Marks] at h₁ h₂ ⊢ <;> grind

/-- A value call keeps the marks of the rule's log, and adds its own. -/
theorem value_marks {I : Interface} (M : Module I) (name : String) (m : Fin I.values.length)
    (v : I.values[m].arg.denote) (R : M.State O) (L ℓ ℓ' : M.Log) (r : I.values[m].ret.denote)
    (h : (invoker .fjfj O name M).value m v R L ℓ = .ok (ℓ', r)) : Log.Marks M ℓ ℓ' := by
  cases M with
  | reg _ =>
    ports m <;> simp only [invoker, regInvoker, RegLog.read0, RegLog.read1] at h <;>
      split_ok h <;> cases h <;> simp [Log.Marks]
  | mem _ =>
    ports m <;> simp only [invoker, memInvoker, MemLog.read0, MemLog.read1] at h <;>
      split_ok h <;> cases h <;> simp [Log.Marks]
  | extern _ _ _ =>
    simp only [invoker, externInvoker] at h
    split_ok h
    split_ok h
    cases h
    intro k hk
    simp only [ExternLog.markRead]
    by_cases hkm : k = m
    · subst hkm
      simp
    · rw [updateAt_ne _ _ hkm]
      exact hk
  | rst _ _ | node _ _ => trivial

/-- An action call keeps the marks of the rule's log. -/
theorem action_marks {I : Interface} (M : Module I) (name : String) (m : Fin I.actions.length)
    (v : I.actions[m].arg.denote) (R : M.State O) (L ℓ ℓ' : M.Log)
    (h : (invoker .fjfj O name M).action m v R L ℓ = .ok ℓ') : Log.Marks M ℓ ℓ' := by
  cases M with
  | reg _ =>
    ports m <;> simp only [invoker, regInvoker, RegLog.write0, RegLog.write1] at h <;>
      split_ok h <;> cases h <;> simp [Log.Marks]
  | mem _ =>
    ports m <;> simp only [invoker, memInvoker, MemLog.write0, MemLog.write1] at h <;>
      split_ok h <;> cases h <;> simp [Log.Marks]
  | extern _ _ _ =>
    simp only [invoker, externInvoker] at h
    split at h
    · split at h <;> cases h
    · split_ok h
      cases h
      intro k hk
      exact hk
  | rst _ _ | node _ _ => trivial

/-- A leaf's value call, made again from a log with the marks it left,
returns what it returned and leaves that log as it is: a read looks at
the state and at the earlier rules' log only, and its mark is there. -/
theorem value_reread {I : Interface} (M : Module I) (hM : M.toLeaf?.isSome = true)
    (name : String) (m : Fin I.values.length) (v : I.values[m].arg.denote) (R : M.State O)
    (L ℓ ℓ' ℓ₂ : M.Log) (r : I.values[m].ret.denote)
    (h : (invoker .fjfj O name M).value m v R L ℓ = .ok (ℓ', r)) (hm : Log.Marks M ℓ' ℓ₂) :
    (invoker .fjfj O name M).value m v R L ℓ₂ = .ok (ℓ₂, r) := by
  cases M with
  | reg _ =>
    obtain ⟨r0, r1, w0, w1⟩ := ℓ₂
    ports m <;>
      simp only [invoker, regInvoker, RegLog.read0, RegLog.read1] at h ⊢ <;>
      split_ok h <;> cases h <;> simp_all [Log.Marks] <;> rfl
  | mem _ =>
    obtain ⟨r0, r1, w0, w1⟩ := ℓ₂
    ports m <;>
      simp only [invoker, memInvoker, MemLog.read0, MemLog.read1] at h ⊢ <;>
      split_ok h <;> cases h <;> simp_all [Log.Marks] <;> rfl
  | rst _ _ =>
    obtain ⟨_ | k, hk⟩ := m
    · simp only [invoker, rstInvoker] at h ⊢
      cases h
      rfl
    · exact absurd hk (by simp [Interface.resetLevel])
  | extern _ _ _ =>
    simp only [invoker, externInvoker] at h ⊢
    split_ok h
    rename_i hL
    split_ok h
    rename_i r' hr
    cases h
    have hrd : ExternLog.rd ℓ₂ m = true := hm m (by simp [ExternLog.markRead])
    have hmark : ExternLog.markRead ℓ₂ m = ℓ₂ := by
      obtain ⟨rd, wr⟩ := ℓ₂
      simp only [ExternLog.markRead, ExternLog.mk.injEq, and_true]
      simp only at hrd
      rw [← hrd]
      exact updateAt_self rd m
    simp only [hL, hmark, Bool.false_eq_true, ↓reduceIte]
  | @node S' body children =>
    cases S' with
    | cons => simp [toLeaf?] at hM
    | nil =>
      -- A node without children: its logs are functions on `Fin 0`.
      have e₁ : ℓ₂ = ℓ := funext fun j => j.elim0
      have e₂ : ℓ' = ℓ := funext fun j => j.elim0
      rw [e₁, h, e₂]

end Module

/-! ## Runs that read again -/

namespace Body

-- `S[j]'j.isLt`, as in `Tuna.Proofs.Guard`.
variable {S : Scope} {O : Oracle} {cs : (j : Fin S.length) → Module (S[j]'j.isLt).2}

/-- `ℓ'` has the marks of the reads of `ℓ` at every child. -/
def ChildLog.Marks (ℓ ℓ' : ChildLog cs) : Prop := ∀ j, Module.Log.Marks (cs j) (ℓ j) (ℓ' j)

theorem ChildLog.Marks.refl (ℓ : ChildLog cs) : ℓ.Marks ℓ := fun _ => Module.Log.Marks.refl _ _

theorem ChildLog.Marks.trans {ℓ₁ ℓ₂ ℓ₃ : ChildLog cs} (h₁ : ℓ₁.Marks ℓ₂) (h₂ : ℓ₂.Marks ℓ₃) :
    ℓ₁.Marks ℓ₃ :=
  fun j => (h₁ j).trans (h₂ j)

/-- Replacing the log of one child by one with its marks keeps them. -/
theorem ChildLog.Marks.update {ℓ : ChildLog cs} {j : Fin S.length} {l : (cs j).Log}
    (h : Module.Log.Marks (cs j) (ℓ j) l) : ℓ.Marks (updateAt ℓ j l) := by
  intro k
  by_cases hk : k = j
  · subst hk
    simpa using h
  · rw [updateAt_ne _ _ hk]
    exact Module.Log.Marks.refl _ _

/-- A log with the marks of `ℓ` with the log at `j` replaced has those of
the new log at `j`, and of `ℓ` elsewhere. -/
theorem ChildLog.Marks.of_update {ℓ ℓ₂ : ChildLog cs} {j : Fin S.length} {l : (cs j).Log}
    (h : ChildLog.Marks (cs := cs) (updateAt ℓ j l) ℓ₂) :
    Module.Log.Marks (cs j) l (ℓ₂ j) ∧ ∀ k, k ≠ j → Module.Log.Marks (cs k) (ℓ k) (ℓ₂ k) := by
  refine ⟨by simpa using h j, fun k hk => ?_⟩
  have := h k
  rwa [updateAt_ne _ _ hk] at this

/-- An action keeps the marks of the rule's log: a call only adds to them. -/
theorem cycleEval_marks (R : ChildState O cs) (L : ChildLog cs) {Γ : Ctx} {τ : Ty}
    (a : Action S Γ τ) :
    ∀ (ρ : Env Γ) (ℓ : ChildLog cs) (α : List (Fin S.length)) (β : Called S) (v : τ.denote)
      (ℓ' : ChildLog cs) (α' : List (Fin S.length)) (β' : Called S),
      cycleEval .fjfj (Module.childInvokers .fjfj O cs) R L a ρ ℓ α β = .ok (v, ℓ', α', β') →
      ℓ.Marks ℓ' := by
  intro ρ ℓ α β v ℓ' α' β' h
  fun_induction cycleEval .fjfj (Module.childInvokers .fjfj O cs) R L a ρ ℓ α β
    generalizing ℓ' α' β'
  all_goals try grind [cycleEval, ChildLog.Marks.refl, ChildLog.Marks.trans]
  -- A value call adds its mark.
  · rename_i hv iha
    cases h
    exact (iha _ _ _ _ ‹_›).trans
      (ChildLog.Marks.update (Module.value_marks _ _ _ _ _ _ _ _ _ hv))
  -- An action call keeps the marks.
  · rename_i hv iha
    cases h
    exact (iha _ _ _ _ ‹_›).trans
      (ChildLog.Marks.update (Module.action_marks _ _ _ _ _ _ _ _ hv))

/-- Over leaf children, an action without action calls that succeeded with
the value `v` and the log `ℓ'`, run again in the same cycle from any log
with the marks of `ℓ'` and any α and β, succeeds with `v` and leaves the
log and α as they are: each of its value calls returns what it returned
and finds its mark there (`Module.value_reread`). -/
theorem cycleEval_reread (hcs : Module.LeafChildren cs) (R : ChildState O cs) (L : ChildLog cs)
    {Γ : Ctx} {τ : Ty} (a : Action S Γ τ) :
    a.hasActionCall = false →
    ∀ (ρ : Env Γ) (ℓ : ChildLog cs) (α : List (Fin S.length)) (β : Called S) (v : τ.denote)
      (ℓ' : ChildLog cs) (α' : List (Fin S.length)) (β' : Called S),
      cycleEval .fjfj (Module.childInvokers .fjfj O cs) R L a ρ ℓ α β = .ok (v, ℓ', α', β') →
      ∀ ℓ₂ : ChildLog cs, ℓ'.Marks ℓ₂ → ∀ (α₂ : List (Fin S.length)) (β₂ : Called S),
        ∃ β₂', cycleEval .fjfj (Module.childInvokers .fjfj O cs) R L a ρ ℓ₂ α₂ β₂ =
          .ok (v, ℓ₂, α₂, β₂') := by
  induction a with
  | const c =>
    intro _ ρ ℓ α β v ℓ' α' β' h ℓ₂ _ α₂ β₂
    simp only [cycleEval, Except.ok.injEq, Prod.mk.injEq] at h
    obtain ⟨rfl, -, -, -⟩ := h
    exact ⟨β₂, rfl⟩
  | var x =>
    intro _ ρ ℓ α β v ℓ' α' β' h ℓ₂ _ α₂ β₂
    simp only [cycleEval, Except.ok.injEq, Prod.mk.injEq] at h
    obtain ⟨rfl, -, -, -⟩ := h
    exact ⟨β₂, rfl⟩
  | abort =>
    intro _ ρ ℓ α β v ℓ' α' β' h
    simp [cycleEval] at h
  | let_ x e body ihe ihb =>
    intro hp ρ ℓ α β v ℓ' α' β' h ℓ₂ hm α₂ β₂
    simp only [Action.hasActionCall, Bool.or_eq_false_iff] at hp
    rw [cycleEval_let, Except.bind_eq_ok] at h
    obtain ⟨⟨ve, ℓe, αe, βe⟩, he, hb⟩ := h
    obtain ⟨β₁, h₁⟩ := ihe hp.1 _ _ _ _ _ _ _ _ he ℓ₂
      ((cycleEval_marks R L body _ _ _ _ _ _ _ _ hb).trans hm) α₂ β₂
    obtain ⟨β₃, h₃⟩ := ihb hp.2 _ _ _ _ _ _ _ _ hb ℓ₂ hm α₂ β₁
    exact ⟨β₃, by rw [cycleEval_let, h₁]; exact h₃⟩
  | seq a b iha ihb =>
    intro hp ρ ℓ α β v ℓ' α' β' h ℓ₂ hm α₂ β₂
    simp only [Action.hasActionCall, Bool.or_eq_false_iff] at hp
    rw [cycleEval_seq, Except.bind_eq_ok] at h
    obtain ⟨⟨va, ℓa, αa, βa⟩, ha, hb⟩ := h
    obtain ⟨β₁, h₁⟩ := iha hp.1 _ _ _ _ _ _ _ _ ha ℓ₂
      ((cycleEval_marks R L b _ _ _ _ _ _ _ _ hb).trans hm) α₂ β₂
    obtain ⟨β₃, h₃⟩ := ihb hp.2 _ _ _ _ _ _ _ _ hb ℓ₂ hm α₂ β₁
    exact ⟨β₃, by rw [cycleEval_seq, h₁]; exact h₃⟩
  | ite c t e ihc iht ihe =>
    intro hp ρ ℓ α β v ℓ' α' β' h ℓ₂ hm α₂ β₂
    simp only [Action.hasActionCall, Bool.or_eq_false_iff] at hp
    rw [cycleEval_ite, Except.bind_eq_ok] at h
    obtain ⟨⟨vc, ℓc, αc, βc⟩, hc, hb⟩ := h
    by_cases hv : vc = 1#1
    · rw [ite_eq_left hv] at hb
      obtain ⟨β₁, h₁⟩ := ihc hp.1.1 _ _ _ _ _ _ _ _ hc ℓ₂
        ((cycleEval_marks R L t _ _ _ _ _ _ _ _ hb).trans hm) α₂ β₂
      obtain ⟨β₃, h₃⟩ := iht hp.1.2 _ _ _ _ _ _ _ _ hb ℓ₂ hm α₂ β₁
      exact ⟨β₃, by rw [cycleEval_ite, h₁]; simp only [Except.bind, ite_eq_left hv]; exact h₃⟩
    · rw [ite_eq_right hv] at hb
      obtain ⟨β₁, h₁⟩ := ihc hp.1.1 _ _ _ _ _ _ _ _ hc ℓ₂
        ((cycleEval_marks R L e _ _ _ _ _ _ _ _ hb).trans hm) α₂ β₂
      obtain ⟨β₃, h₃⟩ := ihe hp.2 _ _ _ _ _ _ _ _ hb ℓ₂ hm α₂ β₁
      exact ⟨β₃, by rw [cycleEval_ite, h₁]; simp only [Except.bind, ite_eq_right hv]; exact h₃⟩
  | unop op a iha =>
    intro hp ρ ℓ α β v ℓ' α' β' h ℓ₂ hm α₂ β₂
    simp only [Action.hasActionCall] at hp
    rw [cycleEval_unop, Except.map_eq_ok] at h
    obtain ⟨⟨va, ℓa, αa, βa⟩, ha, he⟩ := h
    simp only [Prod.mk.injEq] at he
    obtain ⟨rfl, rfl, rfl, rfl⟩ := he
    obtain ⟨β₁, h₁⟩ := iha hp _ _ _ _ _ _ _ _ ha ℓ₂ hm α₂ β₂
    exact ⟨β₁, by rw [cycleEval_unop, h₁]; rfl⟩
  | binop op a b iha ihb =>
    intro hp ρ ℓ α β v ℓ' α' β' h ℓ₂ hm α₂ β₂
    simp only [Action.hasActionCall, Bool.or_eq_false_iff] at hp
    rw [cycleEval_binop, Except.bind_eq_ok] at h
    obtain ⟨⟨va, ℓa, αa, βa⟩, ha, hb⟩ := h
    rw [Except.map_eq_ok] at hb
    obtain ⟨⟨vb, ℓb, αb, βb⟩, hb, he⟩ := hb
    simp only [Prod.mk.injEq] at he
    obtain ⟨rfl, rfl, rfl, rfl⟩ := he
    obtain ⟨β₁, h₁⟩ := iha hp.1 _ _ _ _ _ _ _ _ ha ℓ₂
      ((cycleEval_marks R L b _ _ _ _ _ _ _ _ hb).trans hm) α₂ β₂
    obtain ⟨β₃, h₃⟩ := ihb hp.2 _ _ _ _ _ _ _ _ hb ℓ₂ hm α₂ β₁
    exact ⟨β₃, by rw [cycleEval_binop, h₁]; simp only [Except.bind, h₃]; rfl⟩
  | callValue j m arg ih =>
    intro hp ρ ℓ α β v ℓ' α' β' h ℓ₂ hm α₂ β₂
    simp only [Action.hasActionCall] at hp
    rw [cycleEval_callValue, Except.bind_eq_ok] at h
    obtain ⟨⟨va, ℓa, αa, βa⟩, ha, hc⟩ := h
    rw [Except.map_eq_ok] at hc
    obtain ⟨⟨ℓj, r⟩, hv, he⟩ := hc
    simp only [Prod.mk.injEq] at he
    obtain ⟨rfl, rfl, rfl, rfl⟩ := he
    obtain ⟨hmj, hmk⟩ := ChildLog.Marks.of_update hm
    have hma : ℓa.Marks ℓ₂ := by
      intro k
      by_cases hk : k = j
      · subst hk
        exact (Module.value_marks _ _ _ _ _ _ _ _ _ hv).trans hmj
      · exact hmk k hk
    obtain ⟨β₁, h₁⟩ := ih hp _ _ _ _ _ _ _ _ ha ℓ₂ hma α₂ β₂
    have hvr : (Module.childInvokers .fjfj O cs j).value m va (R j) (L j) (ℓ₂ j) =
        .ok (ℓ₂ j, r) :=
      Module.value_reread (cs j) (hcs j) _ _ _ _ _ _ _ _ _ hv hmj
    exact ⟨(j, m.val) :: β₁, by
      rw [cycleEval_callValue, h₁]
      simp only [Except.bind, hvr, Except.map, updateAt_self]⟩
  | callAction j m arg ih =>
    intro hp
    simp [Action.hasActionCall] at hp

end Body

/-! ## Reading again in the kernel -/

namespace Body

variable {S : Scope}

theorem _root_.Except.mapError_eq_ok {ε A : Type} {x : Except ε A} {f : ε → ε} {a : A} :
    x.mapError f = .ok a ↔ x = .ok a := by
  cases x <;> simp [Except.mapError]

/-- An action without action calls that succeeded with the value `v`, run
again in the kernel from the same state with any α and β, succeeds with
`v` and leaves α as it is: a value call reads the state the rule started
in. Over any children. -/
theorem eval_reread (subs : (j : Fin S.length) → Denot S[j].2) (s : State subs) {Γ : Ctx}
    {τ : Ty} (a : Action S Γ τ) :
    a.hasActionCall = false →
    ∀ (ρ : Env Γ) (α : Written subs) (β : Called S) (v : τ.denote) (α' : Written subs)
      (β' : Called S),
      eval .fjfj subs s a ρ α β = .ok (v, α', β') →
      ∀ (α₂ : Written subs) (β₂ : Called S),
        ∃ β₂', eval .fjfj subs s a ρ α₂ β₂ = .ok (v, α₂, β₂') := by
  induction a with
  | const c =>
    intro _ ρ α β v α' β' h α₂ β₂
    simp only [eval, Except.ok.injEq, Prod.mk.injEq] at h
    obtain ⟨rfl, -, -⟩ := h
    exact ⟨β₂, rfl⟩
  | var x =>
    intro _ ρ α β v α' β' h α₂ β₂
    simp only [eval, Except.ok.injEq, Prod.mk.injEq] at h
    obtain ⟨rfl, -, -⟩ := h
    exact ⟨β₂, rfl⟩
  | abort =>
    intro _ ρ α β v α' β' h
    simp [eval] at h
  | let_ x e body ihe ihb =>
    intro hp ρ α β v α' β' h α₂ β₂
    simp only [Action.hasActionCall, Bool.or_eq_false_iff] at hp
    rw [eval_let, Except.bind_eq_ok] at h
    obtain ⟨⟨ve, αe, βe⟩, he, hb⟩ := h
    obtain ⟨β₁, h₁⟩ := ihe hp.1 _ _ _ _ _ _ he α₂ β₂
    obtain ⟨β₃, h₃⟩ := ihb hp.2 _ _ _ _ _ _ hb α₂ β₁
    exact ⟨β₃, by rw [eval_let, h₁]; exact h₃⟩
  | seq a b iha ihb =>
    intro hp ρ α β v α' β' h α₂ β₂
    simp only [Action.hasActionCall, Bool.or_eq_false_iff] at hp
    rw [eval_seq, Except.bind_eq_ok] at h
    obtain ⟨⟨va, αa, βa⟩, ha, hb⟩ := h
    obtain ⟨β₁, h₁⟩ := iha hp.1 _ _ _ _ _ _ ha α₂ β₂
    obtain ⟨β₃, h₃⟩ := ihb hp.2 _ _ _ _ _ _ hb α₂ β₁
    exact ⟨β₃, by rw [eval_seq, h₁]; exact h₃⟩
  | ite c t e ihc iht ihe =>
    intro hp ρ α β v α' β' h α₂ β₂
    simp only [Action.hasActionCall, Bool.or_eq_false_iff] at hp
    rw [eval_ite, Except.bind_eq_ok] at h
    obtain ⟨⟨vc, αc, βc⟩, hc, hb⟩ := h
    obtain ⟨β₁, h₁⟩ := ihc hp.1.1 _ _ _ _ _ _ hc α₂ β₂
    by_cases hv : vc = 1#1
    · rw [ite_eq_left hv] at hb
      obtain ⟨β₃, h₃⟩ := iht hp.1.2 _ _ _ _ _ _ hb α₂ β₁
      exact ⟨β₃, by rw [eval_ite, h₁]; simp only [Except.bind, ite_eq_left hv]; exact h₃⟩
    · rw [ite_eq_right hv] at hb
      obtain ⟨β₃, h₃⟩ := ihe hp.2 _ _ _ _ _ _ hb α₂ β₁
      exact ⟨β₃, by rw [eval_ite, h₁]; simp only [Except.bind, ite_eq_right hv]; exact h₃⟩
  | unop op a iha =>
    intro hp ρ α β v α' β' h α₂ β₂
    simp only [Action.hasActionCall] at hp
    rw [eval_unop, Except.map_eq_ok] at h
    obtain ⟨⟨va, αa, βa⟩, ha, he⟩ := h
    simp only [Prod.mk.injEq] at he
    obtain ⟨rfl, rfl, rfl⟩ := he
    obtain ⟨β₁, h₁⟩ := iha hp _ _ _ _ _ _ ha α₂ β₂
    exact ⟨β₁, by rw [eval_unop, h₁]; rfl⟩
  | binop op a b iha ihb =>
    intro hp ρ α β v α' β' h α₂ β₂
    simp only [Action.hasActionCall, Bool.or_eq_false_iff] at hp
    rw [eval_binop, Except.bind_eq_ok] at h
    obtain ⟨⟨va, αa, βa⟩, ha, hb⟩ := h
    rw [Except.map_eq_ok] at hb
    obtain ⟨⟨vb, αb, βb⟩, hb, he⟩ := hb
    simp only [Prod.mk.injEq] at he
    obtain ⟨rfl, rfl, rfl⟩ := he
    obtain ⟨β₁, h₁⟩ := iha hp.1 _ _ _ _ _ _ ha α₂ β₂
    obtain ⟨β₃, h₃⟩ := ihb hp.2 _ _ _ _ _ _ hb α₂ β₁
    exact ⟨β₃, by rw [eval_binop, h₁]; simp only [Except.bind, h₃]; rfl⟩
  | callValue j m arg ih =>
    intro hp ρ α β v α' β' h α₂ β₂
    simp only [Action.hasActionCall] at hp
    rw [eval_callValue, Except.bind_eq_ok] at h
    obtain ⟨⟨va, αa, βa⟩, ha, hc⟩ := h
    rw [Except.map_eq_ok] at hc
    obtain ⟨r, hv, he⟩ := hc
    rw [Except.mapError_eq_ok] at hv
    simp only [Prod.mk.injEq] at he
    obtain ⟨rfl, rfl, rfl⟩ := he
    obtain ⟨β₁, h₁⟩ := ih hp _ _ _ _ _ _ ha α₂ β₂
    exact ⟨(j, m.val) :: β₁, by
      rw [eval_callValue, h₁]
      simp only [Except.bind, hv, Except.mapError, Except.map]⟩
  | callAction j m arg ih =>
    intro hp
    simp [Action.hasActionCall] at hp

end Body

/-! ## Facts within a cycle -/

/-- Every action has a positive size. -/
theorem Action.size_pos {S : Scope} {Γ : Ctx} {τ : Ty} (a : Action S Γ τ) : 0 < a.size := by
  cases a <;> simp [Action.size]

namespace Ty

theorem eq_ofBool_not {v : Ty.bool.denote} {b : Bool} (h : ~~~v = BitVec.ofBool b) :
    v = BitVec.ofBool (!b) := by
  revert v h; cases b <;> decide

theorem or_eq_zero {x y : Ty.bool.denote} (h : x ||| y = 0#1) : x = 0#1 ∧ y = 0#1 := by
  revert x y; decide

theorem eq_zero_of_ne_one {x : Ty.bool.denote} (h : x ≠ 1#1) : x = 0#1 := by
  revert x; decide

end Ty

namespace Opt

variable {S : Scope} {O : Oracle} {cs : (j : Fin S.length) → Module (S[j]'j.isLt).2}

/-- Within a cycle, from the state `R` and the earlier rules' log `L`, the
condition `f` has the value `b` in the environment `ρ` from the rule's log
`ℓ` on: run from any log with the marks of `ℓ`, with any α and β, it
succeeds with `b` and leaves the log and α as they were. -/
def Holds (R : Body.ChildState O cs) (L : Body.ChildLog cs) {Γ : Ctx} (f : Action S Γ .bool)
    (b : Bool) (ρ : Env Γ) (ℓ : Body.ChildLog cs) : Prop :=
  ∀ ℓ₂ : Body.ChildLog cs, ℓ.Marks ℓ₂ → ∀ (α : List (Fin S.length)) (β : Body.Called S),
    ∃ β', Body.cycleEval .fjfj (Module.childInvokers .fjfj O cs) R L f ρ ℓ₂ α β =
      .ok (BitVec.ofBool b, ℓ₂, α, β')

namespace Holds

variable {R : Body.ChildState O cs} {L : Body.ChildLog cs} {Γ : Ctx} {f : Action S Γ .bool}
  {b : Bool} {ρ : Env Γ} {ℓ : Body.ChildLog cs}

theorem mono (h : Holds R L f b ρ ℓ) {ℓ' : Body.ChildLog cs} (hm : ℓ.Marks ℓ') :
    Holds R L f b ρ ℓ' :=
  fun ℓ₂ hm₂ => h ℓ₂ (hm.trans hm₂)

theorem retarget (h : Holds R L f b ρ ℓ) {Γ' : Ctx} {f' : Action S Γ' .bool}
    (hf : f.retarget? Γ' = some f') (ρ' : Env Γ') : Holds R L f' b ρ' ℓ := by
  intro ℓ₂ hm α β
  rw [← Action.retarget?_cycleEval .fjfj _ R L f hf ρ ρ']
  exact h ℓ₂ hm α β

theorem not_iff : Holds R L (.unop .not f) b ρ ℓ ↔ Holds R L f (!b) ρ ℓ := by
  constructor
  · intro h ℓ₂ hm α β
    obtain ⟨β', h'⟩ := h ℓ₂ hm α β
    rw [Body.cycleEval_unop, Except.map_eq_ok] at h'
    obtain ⟨⟨v, ℓ₃, α₃, β₃⟩, hf, he⟩ := h'
    simp only [Prod.mk.injEq] at he
    obtain ⟨hv, rfl, rfl, rfl⟩ := he
    refine ⟨β₃, ?_⟩
    rw [hf, Ty.eq_ofBool_not hv]
  · intro h ℓ₂ hm α β
    obtain ⟨β', h'⟩ := h ℓ₂ hm α β
    refine ⟨β', ?_⟩
    rw [Body.cycleEval_unop, h']
    simp only [Except.map, Unop.eval, Except.ok.injEq, Prod.mk.injEq, and_true]
    cases b <;> decide

/-- A condition without action calls that ran has, over leaf children,
the value it ran to from the log it left on. -/
theorem of_run (hcs : Module.LeafChildren cs) (hp : f.hasActionCall = false)
    {ℓ₀ : Body.ChildLog cs} {α : List (Fin S.length)} {β : Body.Called S} {v : Ty.bool.denote}
    {α' : List (Fin S.length)} {β' : Body.Called S}
    (h : Body.cycleEval .fjfj (Module.childInvokers .fjfj O cs) R L f ρ ℓ₀ α β =
      .ok (v, ℓ, α', β'))
    (hb : BitVec.ofBool b = v) : Holds R L f b ρ ℓ := by
  intro ℓ₂ hm α₂ β₂
  rw [hb]
  exact Body.cycleEval_reread hcs R L f hp _ _ _ _ _ _ _ _ h ℓ₂ hm α₂ β₂

end Holds

/-- Every fact holds. -/
def Facts.Valid (R : Body.ChildState O cs) (L : Body.ChildLog cs) {Γ : Ctx} (F : Facts S Γ)
    (ρ : Env Γ) (ℓ : Body.ChildLog cs) : Prop :=
  ∀ p ∈ F, Holds R L p.1 p.2 ρ ℓ

namespace Facts.Valid

variable {R : Body.ChildState O cs} {L : Body.ChildLog cs} {Γ : Ctx} {F G : Facts S Γ}
  {ρ : Env Γ} {ℓ : Body.ChildLog cs}

theorem nil : Facts.Valid R L ([] : Facts S Γ) ρ ℓ := by simp [Facts.Valid]

theorem cons {p : Action S Γ .bool × Bool} :
    Facts.Valid R L (p :: F) ρ ℓ ↔ Holds R L p.1 p.2 ρ ℓ ∧ F.Valid R L ρ ℓ := by
  simp [Facts.Valid]

theorem append : Facts.Valid R L (F ++ G) ρ ℓ ↔ F.Valid R L ρ ℓ ∧ G.Valid R L ρ ℓ := by
  simp only [Facts.Valid, List.mem_append]
  grind

theorem mono (h : F.Valid R L ρ ℓ) {ℓ' : Body.ChildLog cs} (hm : ℓ.Marks ℓ') :
    F.Valid R L ρ ℓ' :=
  fun p hp => (h p hp).mono hm

theorem retarget (h : F.Valid R L ρ ℓ) {Γ' : Ctx} (ρ' : Env Γ') :
    (F.retarget Γ').Valid R L ρ' ℓ := by
  intro p hp
  simp only [Facts.retarget, List.mem_filterMap, Option.map_eq_some_iff] at hp
  obtain ⟨q, hq, f', hf', rfl⟩ := hp
  exact (h q hq).retarget hf' ρ'

theorem withVars (h : F.Valid R L ρ ℓ) : F.withVars.Valid R L ρ ℓ :=
  fun p hp => h p (List.mem_filter.mp hp).1

end Facts.Valid

/-- Over leaf children, what a condition without action calls says
(`learn`) holds after a run of it to its value: the condition itself, and
the parts it decides, each from the log its own run left, which the rest
of the condition only adds marks to. -/
theorem learn_valid (hcs : Module.LeafChildren cs) (R : Body.ChildState O cs)
    (L : Body.ChildLog cs) (n : Nat) :
    ∀ {Γ : Ctx} (c : Action S Γ .bool), c.size ≤ n → ∀ b : Bool, c.hasActionCall = false →
    ∀ (ρ : Env Γ) (ℓ : Body.ChildLog cs) (α : List (Fin S.length)) (β : Body.Called S)
      (v : Ty.bool.denote) (ℓ' : Body.ChildLog cs) (α' : List (Fin S.length))
      (β' : Body.Called S),
      Body.cycleEval .fjfj (Module.childInvokers .fjfj O cs) R L c ρ ℓ α β = .ok (v, ℓ', α', β') →
      BitVec.ofBool b = v → (learn c b).Valid R L ρ ℓ' := by
  induction n with
  | zero => intro Γ c hn; have := c.size_pos; omega
  | succ n ih =>
    intro Γ c hn b hp ρ ℓ α β v ℓ' α' β' h hb
    unfold learn
    rw [Facts.Valid.cons]
    refine ⟨Holds.of_run hcs hp h hb, ?_⟩
    split
    · -- A conjunction that holds: both conjuncts hold.
      next x y =>
      split
      · next hbt =>
        subst hbt
        simp only [Action.size] at hn
        simp only [Action.hasActionCall, Bool.or_eq_false_iff] at hp
        rw [Body.cycleEval_binop, Except.bind_eq_ok] at h
        obtain ⟨⟨vx, ℓx, αx, βx⟩, hx, hy⟩ := h
        rw [Except.map_eq_ok] at hy
        obtain ⟨⟨vy, ℓy, αy, βy⟩, hy, he⟩ := hy
        simp only [Prod.mk.injEq] at he
        obtain ⟨hv, rfl, rfl, rfl⟩ := he
        have h1 : vx &&& vy = 1#1 := by
          simp only [Binop.eval] at hv
          rw [hv, ← hb]
          rfl
        obtain ⟨hx1, hy1⟩ := Ty.bool_and_eq_one h1
        rw [Facts.Valid.append]
        exact ⟨(ih x (by omega) true hp.1 _ _ _ _ _ _ _ _ hx (by rw [hx1]; rfl)).mono
            (Body.cycleEval_marks R L y _ _ _ _ _ _ _ _ hy),
          ih y (by omega) true hp.2 _ _ _ _ _ _ _ _ hy (by rw [hy1]; rfl)⟩
      · exact Facts.Valid.nil
    · -- A disjunction that fails: both disjuncts fail.
      next x y =>
      split
      · exact Facts.Valid.nil
      · next hbf =>
        simp only [Bool.not_eq_true] at hbf
        subst hbf
        simp only [Action.size] at hn
        simp only [Action.hasActionCall, Bool.or_eq_false_iff] at hp
        rw [Body.cycleEval_binop, Except.bind_eq_ok] at h
        obtain ⟨⟨vx, ℓx, αx, βx⟩, hx, hy⟩ := h
        rw [Except.map_eq_ok] at hy
        obtain ⟨⟨vy, ℓy, αy, βy⟩, hy, he⟩ := hy
        simp only [Prod.mk.injEq] at he
        obtain ⟨hv, rfl, rfl, rfl⟩ := he
        have h0 : vx ||| vy = 0#1 := by
          simp only [Binop.eval] at hv
          rw [hv, ← hb]
          rfl
        obtain ⟨hx0, hy0⟩ := Ty.or_eq_zero h0
        rw [Facts.Valid.append]
        exact ⟨(ih x (by omega) false hp.1 _ _ _ _ _ _ _ _ hx (by rw [hx0]; rfl)).mono
            (Body.cycleEval_marks R L y _ _ _ _ _ _ _ _ hy),
          ih y (by omega) false hp.2 _ _ _ _ _ _ _ _ hy (by rw [hy0]; rfl)⟩
    · -- A negation: its operand has the other value.
      next x =>
      simp only [Action.size] at hn
      simp only [Action.hasActionCall] at hp
      rw [Body.cycleEval_unop, Except.map_eq_ok] at h
      obtain ⟨⟨vx, ℓx, αx, βx⟩, hx, he⟩ := h
      simp only [Prod.mk.injEq] at he
      obtain ⟨hv, rfl, rfl, rfl⟩ := he
      exact ih x (by omega) (!b) hp _ _ _ _ _ _ _ _ hx
        (Ty.eq_ofBool_not (by simp only [Unop.eval] at hv; rw [hv, hb])).symm
    · -- A `let`: what its body gives, without variables.
      next x e body =>
      simp only [Action.size] at hn
      simp only [Action.hasActionCall, Bool.or_eq_false_iff] at hp
      rw [Body.cycleEval_let, Except.bind_eq_ok] at h
      obtain ⟨⟨ve, ℓe, αe, βe⟩, he, hbody⟩ := h
      exact (ih body (by omega) b hp.2 _ _ _ _ _ _ _ _ hbody hb).retarget ρ
    · exact Facts.Valid.nil

/-- The facts make an atom with a bound false whose interval is disjoint
from a fact's (`Facts.refutes`): run from any log with the marks, the
expression the two bound runs to a value in the fact's interval, outside
the atom's, and so does the atom's run, which is the expression's and a
comparison with a constant. -/
theorem Facts.refutes_holds {R : Body.ChildState O cs} {L : Body.ChildLog cs} {Γ : Ctx}
    {F : Facts S Γ} {ρ : Env Γ} {ℓ : Body.ChildLog cs} (hF : F.Valid R L ρ ℓ)
    {g : Action S Γ .bool} (h : F.refutes g = true) : Holds R L g false ρ ℓ := by
  unfold Facts.refutes at h
  split at h
  · next τ e lo hi hg =>
    obtain ⟨p, hp, hpb⟩ := List.any_eq_true.mp h
    split at hpb
    · next τ' e' lo' hi' hfb =>
      simp only [Bool.and_eq_true, Bool.or_eq_true, decide_eq_true_eq] at hpb
      obtain ⟨hee, hdis⟩ := hpb
      obtain ⟨rfl, hee⟩ := Action.beqHet_spec _ _ hee
      cases hee
      -- The fact as a condition that holds, with the fact's interval.
      have hq : ∃ q : Action S Γ .bool,
          q.bound? = some ⟨τ', e', lo', hi'⟩ ∧ Holds R L q true ρ ℓ := by
        unfold Facts.bound? at hfb
        cases hp2 : p.2
        · rw [hp2] at hfb
          refine ⟨.unop .not p.1, hfb, Holds.not_iff.mpr ?_⟩
          have := hF p hp
          rwa [hp2] at this
        · rw [hp2] at hfb
          refine ⟨p.1, hfb, ?_⟩
          have := hF p hp
          rwa [hp2] at this
      obtain ⟨q, hqb, hq⟩ := hq
      obtain ⟨fq, hfq, hcq, -⟩ := Action.bound?_shape hqb
      obtain ⟨fg, hfg, hcg, -⟩ := Action.bound?_shape hg
      intro ℓ₂ hm α β
      obtain ⟨β', hq'⟩ := hq ℓ₂ hm α β
      rw [hcq, Except.map_eq_ok] at hq'
      obtain ⟨⟨x, ℓ₃, α₃, β₃⟩, hex, hx⟩ := hq'
      simp only [Prod.map, id, Prod.mk.injEq] at hx
      obtain ⟨hx1, rfl, rfl, rfl⟩ := hx
      refine ⟨β₃, ?_⟩
      rw [hcg, hex]
      have hin := hfq x (hx1.trans rfl)
      have hfx : fg x = 0#1 := Ty.eq_zero_of_ne_one fun h1 => by
        have := hfg x h1
        omega
      simp only [Except.map, Prod.map, id, hfx]
      rfl
    · cases hpb
  · cases h

/-- What the facts decide (`Facts.decide`) holds. -/
theorem Facts.decide_holds {R : Body.ChildState O cs} {L : Body.ChildLog cs} {Γ : Ctx}
    {F : Facts S Γ} {ρ : Env Γ} {ℓ : Body.ChildLog cs} (hF : F.Valid R L ρ ℓ)
    {c : Action S Γ .bool} {b : Bool} (h : F.decide c = some b) : Holds R L c b ρ ℓ := by
  unfold Facts.decide at h
  split at h
  · next p hp =>
    cases h
    have hbeq := List.find?_some hp
    obtain ⟨-, he⟩ := Action.beqHet_spec _ _ hbeq
    cases he
    exact hF p (List.mem_of_find?_eq_some hp)
  · split at h
    · cases h
      exact Facts.refutes_holds hF ‹_›
    · split at h
      · cases h
        exact Holds.not_iff.mp (Facts.refutes_holds hF ‹_›)
      · cases h

/-- A node the facts decide (`Facts.decideAt`) runs to the value decided,
changing nothing but β. -/
theorem Facts.decideAt_run {R : Body.ChildState O cs} {L : Body.ChildLog cs} {Γ : Ctx}
    {F : Facts S Γ} {ρ : Env Γ} {ℓ : Body.ChildLog cs} (hF : F.Valid R L ρ ℓ) {τ : Ty}
    {a : Action S Γ τ} {v : τ.denote} (h : F.decideAt a = some v) (α : List (Fin S.length))
    (β : Body.Called S) :
    ∃ β', Body.cycleEval .fjfj (Module.childInvokers .fjfj O cs) R L a ρ ℓ α β =
      .ok (v, ℓ, α, β') := by
  unfold Facts.decideAt at h
  split at h
  · next hτ =>
    subst hτ
    simp only [Option.map_eq_some_iff] at h
    obtain ⟨b, hb, rfl⟩ := h
    exact Facts.decide_holds hF hb ℓ (Body.ChildLog.Marks.refl ℓ) α β
  · cases h

/-- Two runs that agree up to β, each followed by a continuation: the
continuations agree when they do from the first run's results, whatever
β the second's. -/
theorem agree_bind_run {ε V Lg A B C D : Type} {r : C → D → Prop} {x y : Except ε (V × Lg × A × B)}
    (h : Agree Action.SameRun x y) {f : V × Lg × A × B → Except ε C}
    {g : V × Lg × A × B → Except ε D}
    (k : ∀ v l a b b', x = .ok (v, l, a, b) → Agree r (f (v, l, a, b)) (g (v, l, a, b'))) :
    Agree r (x.bind f) (y.bind g) := by
  rcases x with fx | ⟨v, l, a, b⟩ <;> rcases y with fy | ⟨v', l', a', b'⟩ <;>
    simp only [Agree] at h
  · trivial
  · obtain ⟨h1, h2, h3⟩ := h
    simp only at h1 h2 h3
    subst h1 h2 h3
    exact k _ _ _ _ _ rfl

theorem sameRun_refl {ε V Lg A B : Type} (x : Except ε (V × Lg × A × B)) :
    Agree Action.SameRun x x :=
  (Agree.refl x).mono fun _ _ h => by subst h; exact ⟨rfl, rfl, rfl⟩

/-- A node decided by the facts. -/
theorem assume_decided {R : Body.ChildState O cs} {L : Body.ChildLog cs} {Γ : Ctx}
    (F : Facts S Γ) {ρ : Env Γ} {ℓ : Body.ChildLog cs} (hF : F.Valid R L ρ ℓ) {τ : Ty}
    {a : Action S Γ τ} {v : τ.denote} (hv : F.decideAt a = some v) (α : List (Fin S.length))
    (β : Body.Called S) :
    Agree Action.SameRun (Body.cycleEval .fjfj (Module.childInvokers .fjfj O cs) R L a ρ ℓ α β)
        (Body.cycleEval .fjfj (Module.childInvokers .fjfj O cs) R L (.const v) ρ ℓ α β) ∧
      ∀ v' ℓ' α' β', Body.cycleEval .fjfj (Module.childInvokers .fjfj O cs) R L a ρ ℓ α β =
        .ok (v', ℓ', α', β') → F.Valid R L ρ ℓ' := by
  obtain ⟨β', h⟩ := Facts.decideAt_run hF hv α β
  refine ⟨?_, ?_⟩
  · rw [h]
    exact ⟨rfl, rfl, rfl⟩
  · intro v' ℓ' α' β'' h'
    rw [h] at h'
    cases h'
    exact hF

/-- **The pass within a cycle.** Over leaf children, from a point of a
run where the facts `F` hold, `assume F a` runs as `a` does, up to β, and
the facts it returns hold after a run of `a`. -/
theorem assume_cycle (hcs : Module.LeafChildren cs) (R : Body.ChildState O cs)
    (L : Body.ChildLog cs) {Γ : Ctx} {τ : Ty} (a : Action S Γ τ) :
    ∀ (F : Facts S Γ) (ρ : Env Γ) (ℓ : Body.ChildLog cs) (α : List (Fin S.length))
      (β : Body.Called S), F.Valid R L ρ ℓ →
      Agree Action.SameRun (Body.cycleEval .fjfj (Module.childInvokers .fjfj O cs) R L a ρ ℓ α β)
          (Body.cycleEval .fjfj (Module.childInvokers .fjfj O cs) R L (assume F a).1 ρ ℓ α β) ∧
        ∀ v ℓ' α' β', Body.cycleEval .fjfj (Module.childInvokers .fjfj O cs) R L a ρ ℓ α β =
          .ok (v, ℓ', α', β') → (assume F a).2.Valid R L ρ ℓ' := by
  induction a with
  | const c =>
    intro F ρ ℓ α β hF
    unfold assume
    split
    · exact assume_decided F hF ‹_› α β
    · dsimp only
      refine ⟨sameRun_refl _, ?_⟩
      intro v ℓ' α' β' h
      simp only [Body.cycleEval, Except.ok.injEq, Prod.mk.injEq] at h
      obtain ⟨-, rfl, -, -⟩ := h
      exact hF
  | var x =>
    intro F ρ ℓ α β hF
    unfold assume
    split
    · exact assume_decided F hF ‹_› α β
    · dsimp only
      refine ⟨sameRun_refl _, ?_⟩
      intro v ℓ' α' β' h
      simp only [Body.cycleEval, Except.ok.injEq, Prod.mk.injEq] at h
      obtain ⟨-, rfl, -, -⟩ := h
      exact hF
  | abort =>
    intro F ρ ℓ α β hF
    unfold assume
    split
    · exact assume_decided F hF ‹_› α β
    · dsimp only
      refine ⟨sameRun_refl _, ?_⟩
      intro v ℓ' α' β' h
      simp [Body.cycleEval] at h
  | let_ x e body ihe ihb =>
    intro F ρ ℓ α β hF
    unfold assume
    split
    · exact assume_decided F hF ‹_› α β
    · dsimp only
      obtain ⟨he₁, he₂⟩ := ihe F ρ ℓ α β hF
      refine ⟨?_, ?_⟩
      · rw [Body.cycleEval_let, Body.cycleEval_let]
        refine agree_bind_run he₁ fun ve ℓe αe βe βe' hrun => ?_
        have hFb := (he₂ _ _ _ _ hrun).retarget (Env.cons (b := (x, _)) ve ρ)
        exact Action.SameRun.agree_trans ((ihb _ _ _ _ _ hFb).1)
          (Action.cycleEval_beta _ R L _ _ _ _ _ _)
      · intro v ℓ' α' β' h
        rw [Body.cycleEval_let, Except.bind_eq_ok] at h
        obtain ⟨⟨ve, ℓe, αe, βe⟩, hrun, hb⟩ := h
        have hFe := he₂ _ _ _ _ hrun
        have hFb := hFe.retarget (Env.cons (b := (x, _)) ve ρ)
        rw [Facts.Valid.append]
        exact ⟨hFe.withVars.mono (Body.cycleEval_marks R L body _ _ _ _ _ _ _ _ hb),
          ((ihb _ _ _ _ _ hFb).2 _ _ _ _ hb).retarget ρ⟩
  | seq a b iha ihb =>
    intro F ρ ℓ α β hF
    unfold assume
    split
    · exact assume_decided F hF ‹_› α β
    · dsimp only
      obtain ⟨ha₁, ha₂⟩ := iha F ρ ℓ α β hF
      refine ⟨?_, ?_⟩
      · rw [Body.cycleEval_seq, Body.cycleEval_seq]
        refine agree_bind_run ha₁ fun va ℓa αa βa βa' hrun => ?_
        exact Action.SameRun.agree_trans ((ihb _ _ _ _ _ (ha₂ _ _ _ _ hrun)).1)
          (Action.cycleEval_beta _ R L _ _ _ _ _ _)
      · intro v ℓ' α' β' h
        rw [Body.cycleEval_seq, Except.bind_eq_ok] at h
        obtain ⟨⟨va, ℓa, αa, βa⟩, hrun, hb⟩ := h
        exact (ihb _ _ _ _ _ (ha₂ _ _ _ _ hrun)).2 _ _ _ _ hb
  | ite c t e ihc iht ihe =>
    intro F ρ ℓ α β hF
    unfold assume
    split
    · exact assume_decided F hF ‹_› α β
    · dsimp only
      obtain ⟨hc₁, hc₂⟩ := ihc F ρ ℓ α β hF
      -- The facts of each branch, after a run of the condition.
      have hFt : ∀ vc ℓc αc βc,
          Body.cycleEval .fjfj (Module.childInvokers .fjfj O cs) R L c ρ ℓ α β =
            .ok (vc, ℓc, αc, βc) → vc = 1#1 →
          (((if (!c.hasActionCall) = true then learn c true else []) ++ (assume F c).2)).Valid
            R L ρ ℓc := by
        intro vc ℓc αc βc hrun hv
        rw [Facts.Valid.append]
        refine ⟨?_, hc₂ _ _ _ _ hrun⟩
        split
        · next hp =>
          simp only [Bool.not_eq_true'] at hp
          exact learn_valid hcs R L _ c (Nat.le_refl _) true hp _ _ _ _ _ _ _ _ hrun
            (by rw [hv]; rfl)
        · exact Facts.Valid.nil
      have hFe : ∀ vc ℓc αc βc,
          Body.cycleEval .fjfj (Module.childInvokers .fjfj O cs) R L c ρ ℓ α β =
            .ok (vc, ℓc, αc, βc) → vc ≠ 1#1 →
          (((if (!c.hasActionCall) = true then learn c false else []) ++ (assume F c).2)).Valid
            R L ρ ℓc := by
        intro vc ℓc αc βc hrun hv
        rw [Facts.Valid.append]
        refine ⟨?_, hc₂ _ _ _ _ hrun⟩
        split
        · next hp =>
          simp only [Bool.not_eq_true'] at hp
          exact learn_valid hcs R L _ c (Nat.le_refl _) false hp _ _ _ _ _ _ _ _ hrun
            (by rw [Ty.eq_zero_of_ne_one hv]; rfl)
        · exact Facts.Valid.nil
      refine ⟨?_, ?_⟩
      · rw [Body.cycleEval_ite, Body.cycleEval_ite]
        refine agree_bind_run hc₁ fun vc ℓc αc βc βc' hrun => ?_
        dsimp only
        by_cases hv : vc = 1#1
        · rw [ite_eq_left hv, ite_eq_left hv]
          exact Action.SameRun.agree_trans ((iht _ _ _ _ _ (hFt _ _ _ _ hrun hv)).1)
            (Action.cycleEval_beta _ R L _ _ _ _ _ _)
        · rw [ite_eq_right hv, ite_eq_right hv]
          exact Action.SameRun.agree_trans ((ihe _ _ _ _ _ (hFe _ _ _ _ hrun hv)).1)
            (Action.cycleEval_beta _ R L _ _ _ _ _ _)
      · intro v ℓ' α' β' h
        rw [Body.cycleEval_ite, Except.bind_eq_ok] at h
        obtain ⟨⟨vc, ℓc, αc, βc⟩, hrun, hb⟩ := h
        dsimp only at hb
        by_cases hv : vc = 1#1
        · rw [ite_eq_left hv] at hb
          have hT := (iht _ _ _ _ _ (hFt _ _ _ _ hrun hv)).2 _ _ _ _ hb
          split
          · exact hT
          · split
            · next htf =>
              obtain ⟨f, hf⟩ := Action.cycleEval_alwaysFails .fjfj _ R L t ρ ℓc αc βc htf
              rw [hf] at hb
              cases hb
            · exact (hc₂ _ _ _ _ hrun).mono (Body.cycleEval_marks R L t _ _ _ _ _ _ _ _ hb)
        · rw [ite_eq_right hv] at hb
          have hE := (ihe _ _ _ _ _ (hFe _ _ _ _ hrun hv)).2 _ _ _ _ hb
          split
          · next hef =>
            obtain ⟨f, hf⟩ := Action.cycleEval_alwaysFails .fjfj _ R L e ρ ℓc αc βc hef
            rw [hf] at hb
            cases hb
          · split
            · exact hE
            · exact (hc₂ _ _ _ _ hrun).mono (Body.cycleEval_marks R L e _ _ _ _ _ _ _ _ hb)
  | unop op a iha =>
    intro F ρ ℓ α β hF
    unfold assume
    split
    · exact assume_decided F hF ‹_› α β
    · dsimp only
      obtain ⟨ha₁, ha₂⟩ := iha F ρ ℓ α β hF
      refine ⟨?_, ?_⟩
      · rw [Body.cycleEval_unop, Body.cycleEval_unop]
        exact ha₁.map fun _ _ ⟨h₁, h₂, h₃⟩ => ⟨by simp only [h₁], h₂, h₃⟩
      · intro v ℓ' α' β' h
        rw [Body.cycleEval_unop, Except.map_eq_ok] at h
        obtain ⟨⟨va, ℓa, αa, βa⟩, hrun, he⟩ := h
        simp only [Prod.mk.injEq] at he
        obtain ⟨-, rfl, -, -⟩ := he
        exact ha₂ _ _ _ _ hrun
  | binop op a b iha ihb =>
    intro F ρ ℓ α β hF
    unfold assume
    split
    · exact assume_decided F hF ‹_› α β
    · dsimp only
      obtain ⟨ha₁, ha₂⟩ := iha F ρ ℓ α β hF
      refine ⟨?_, ?_⟩
      · rw [Body.cycleEval_binop, Body.cycleEval_binop]
        refine agree_bind_run ha₁ fun va ℓa αa βa βa' hrun => ?_
        exact (Action.SameRun.agree_trans ((ihb _ _ _ _ _ (ha₂ _ _ _ _ hrun)).1)
          (Action.cycleEval_beta _ R L _ _ _ _ _ _)).map fun _ _ ⟨h₁, h₂, h₃⟩ =>
            ⟨by simp only [h₁], h₂, h₃⟩
      · intro v ℓ' α' β' h
        rw [Body.cycleEval_binop, Except.bind_eq_ok] at h
        obtain ⟨⟨va, ℓa, αa, βa⟩, hrun, hb⟩ := h
        rw [Except.map_eq_ok] at hb
        obtain ⟨⟨vb, ℓb, αb, βb⟩, hb, he⟩ := hb
        simp only [Prod.mk.injEq] at he
        obtain ⟨-, rfl, -, -⟩ := he
        exact (ihb _ _ _ _ _ (ha₂ _ _ _ _ hrun)).2 _ _ _ _ hb
  | callValue j m arg ih =>
    intro F ρ ℓ α β hF
    unfold assume
    split
    · exact assume_decided F hF ‹_› α β
    · dsimp only
      obtain ⟨ha₁, ha₂⟩ := ih F ρ ℓ α β hF
      refine ⟨?_, ?_⟩
      · rw [Body.cycleEval_callValue, Body.cycleEval_callValue]
        refine agree_bind_run ha₁ fun va ℓa αa βa βa' hrun => ?_
        exact (Agree.refl _).map fun x y h => by subst h; exact ⟨rfl, rfl, rfl⟩
      · intro v ℓ' α' β' h
        rw [Body.cycleEval_callValue, Except.bind_eq_ok] at h
        obtain ⟨⟨va, ℓa, αa, βa⟩, hrun, hc⟩ := h
        rw [Except.map_eq_ok] at hc
        obtain ⟨⟨ℓj, r⟩, hv, he⟩ := hc
        simp only [Prod.mk.injEq] at he
        obtain ⟨-, rfl, -, -⟩ := he
        exact (ha₂ _ _ _ _ hrun).mono
          (Body.ChildLog.Marks.update (Module.value_marks _ _ _ _ _ _ _ _ _ hv))
  | callAction j m arg ih =>
    intro F ρ ℓ α β hF
    unfold assume
    split
    · exact assume_decided F hF ‹_› α β
    · dsimp only
      obtain ⟨ha₁, ha₂⟩ := ih F ρ ℓ α β hF
      refine ⟨?_, ?_⟩
      · rw [Body.cycleEval_callAction, Body.cycleEval_callAction]
        refine agree_bind_run ha₁ fun va ℓa αa βa βa' hrun => ?_
        dsimp only
        split
        · trivial
        · exact (Agree.refl _).map fun x y h => by subst h; exact ⟨rfl, rfl, rfl⟩
      · intro v ℓ' α' β' h
        rw [Body.cycleEval_callAction, Except.bind_eq_ok] at h
        obtain ⟨⟨va, ℓa, αa, βa⟩, hrun, hc⟩ := h
        dsimp only at hc
        split at hc
        · cases hc
        · rw [Except.map_eq_ok] at hc
          obtain ⟨ℓj, hv, he⟩ := hc
          simp only [Prod.mk.injEq] at he
          obtain ⟨-, rfl, -, -⟩ := he
          exact (ha₂ _ _ _ _ hrun).mono
            (Body.ChildLog.Marks.update (Module.action_marks _ _ _ _ _ _ _ _ hv))

/-- From no facts, `assume` is a cycle equivalence over leaf children. -/
theorem assume_cycleEquivOn (hcs : Module.LeafChildren cs) {Γ : Ctx} {τ : Ty}
    (a : Action S Γ τ) : Action.CycleEquivOn O cs a (assume [] a).1 :=
  fun R L ρ ℓ α β => (assume_cycle hcs R L a [] ρ ℓ α β Facts.Valid.nil).1

/-- **Conditions already decided tick the same**, over leaf children. -/
theorem assumeConds_tickEquiv {I : Interface} (O : Oracle)
    (cs : (j : Fin S.length) → Module (S[j]'j.isLt).2) (hcs : Module.LeafChildren cs)
    (p : Body.Parts S I) : Body.TickEquiv O cs p (assumeConds p) :=
  Body.Parts.mapActions_tickEquiv O cs (fun a => assume_cycleEquivOn hcs a) p

/-- **Conditions already decided keep the rules run**, by name and in
order, over leaf children. -/
theorem assumeConds_sameFired {I : Interface} (O : Oracle)
    (cs : (j : Fin S.length) → Module (S[j]'j.isLt).2) (hcs : Module.LeafChildren cs)
    (p : Body.Parts S I) : Body.SameFired O cs p (assumeConds p) :=
  Body.Parts.mapActions_sameFired O cs (fun a => assume_cycleEquivOn hcs a) p

end Opt

/-! ## Facts in the kernel -/

namespace Opt

variable {S : Scope}

/-- In the kernel, from the state `s`, the condition `f` has the value `b`
in the environment `ρ`: run with any α and β, it succeeds with `b` and
leaves α as it was. -/
def KHolds (subs : (j : Fin S.length) → Denot S[j].2) (s : Body.State subs) {Γ : Ctx}
    (f : Action S Γ .bool) (b : Bool) (ρ : Env Γ) : Prop :=
  ∀ (α : Body.Written subs) (β : Body.Called S),
    ∃ β', Body.eval .fjfj subs s f ρ α β = .ok (BitVec.ofBool b, α, β')

namespace KHolds

variable {subs : (j : Fin S.length) → Denot S[j].2} {s : Body.State subs} {Γ : Ctx}
  {f : Action S Γ .bool} {b : Bool} {ρ : Env Γ}

theorem retarget (h : KHolds subs s f b ρ) {Γ' : Ctx} {f' : Action S Γ' .bool}
    (hf : f.retarget? Γ' = some f') (ρ' : Env Γ') : KHolds subs s f' b ρ' := by
  intro α β
  rw [← Action.retarget?_eval .fjfj subs s f hf ρ ρ']
  exact h α β

theorem not_iff : KHolds subs s (.unop .not f) b ρ ↔ KHolds subs s f (!b) ρ := by
  constructor
  · intro h α β
    obtain ⟨β', h'⟩ := h α β
    rw [Body.eval_unop, Except.map_eq_ok] at h'
    obtain ⟨⟨v, α₃, β₃⟩, hf, he⟩ := h'
    simp only [Prod.mk.injEq] at he
    obtain ⟨hv, rfl, rfl⟩ := he
    refine ⟨β₃, ?_⟩
    rw [hf, Ty.eq_ofBool_not hv]
  · intro h α β
    obtain ⟨β', h'⟩ := h α β
    refine ⟨β', ?_⟩
    rw [Body.eval_unop, h']
    simp only [Except.map, Unop.eval, Except.ok.injEq, Prod.mk.injEq, and_true]
    cases b <;> decide

/-- A condition without action calls that ran has the value it ran to. -/
theorem of_run (hp : f.hasActionCall = false) {α : Body.Written subs} {β : Body.Called S}
    {v : Ty.bool.denote} {α' : Body.Written subs} {β' : Body.Called S}
    (h : Body.eval .fjfj subs s f ρ α β = .ok (v, α', β')) (hb : BitVec.ofBool b = v) :
    KHolds subs s f b ρ := by
  intro α₂ β₂
  rw [hb]
  exact Body.eval_reread subs s f hp _ _ _ _ _ _ h α₂ β₂

end KHolds

/-- Every fact holds, in the kernel. -/
def Facts.KValid (subs : (j : Fin S.length) → Denot S[j].2) (s : Body.State subs) {Γ : Ctx}
    (F : Facts S Γ) (ρ : Env Γ) : Prop :=
  ∀ p ∈ F, KHolds subs s p.1 p.2 ρ

namespace Facts.KValid

variable {subs : (j : Fin S.length) → Denot S[j].2} {s : Body.State subs} {Γ : Ctx}
  {F G : Facts S Γ} {ρ : Env Γ}

theorem nil : Facts.KValid subs s ([] : Facts S Γ) ρ := by simp [Facts.KValid]

theorem cons {p : Action S Γ .bool × Bool} :
    Facts.KValid subs s (p :: F) ρ ↔ KHolds subs s p.1 p.2 ρ ∧ F.KValid subs s ρ := by
  simp [Facts.KValid]

theorem append : Facts.KValid subs s (F ++ G) ρ ↔ F.KValid subs s ρ ∧ G.KValid subs s ρ := by
  simp only [Facts.KValid, List.mem_append]
  grind

theorem retarget (h : F.KValid subs s ρ) {Γ' : Ctx} (ρ' : Env Γ') :
    (F.retarget Γ').KValid subs s ρ' := by
  intro p hp
  simp only [Facts.retarget, List.mem_filterMap, Option.map_eq_some_iff] at hp
  obtain ⟨q, hq, f', hf', rfl⟩ := hp
  exact (h q hq).retarget hf' ρ'

theorem withVars (h : F.KValid subs s ρ) : F.withVars.KValid subs s ρ :=
  fun p hp => h p (List.mem_filter.mp hp).1

end Facts.KValid

/-- What a condition without action calls says (`learn`) holds after a
run of it to its value, in the kernel. -/
theorem learn_kvalid (subs : (j : Fin S.length) → Denot S[j].2) (s : Body.State subs) (n : Nat) :
    ∀ {Γ : Ctx} (c : Action S Γ .bool), c.size ≤ n → ∀ b : Bool, c.hasActionCall = false →
    ∀ (ρ : Env Γ) (α : Body.Written subs) (β : Body.Called S) (v : Ty.bool.denote)
      (α' : Body.Written subs) (β' : Body.Called S),
      Body.eval .fjfj subs s c ρ α β = .ok (v, α', β') →
      BitVec.ofBool b = v → (learn c b).KValid subs s ρ := by
  induction n with
  | zero => intro Γ c hn; have := c.size_pos; omega
  | succ n ih =>
    intro Γ c hn b hp ρ α β v α' β' h hb
    unfold learn
    rw [Facts.KValid.cons]
    refine ⟨KHolds.of_run hp h hb, ?_⟩
    split
    · next x y =>
      split
      · next hbt =>
        subst hbt
        simp only [Action.size] at hn
        simp only [Action.hasActionCall, Bool.or_eq_false_iff] at hp
        rw [Body.eval_binop, Except.bind_eq_ok] at h
        obtain ⟨⟨vx, αx, βx⟩, hx, hy⟩ := h
        rw [Except.map_eq_ok] at hy
        obtain ⟨⟨vy, αy, βy⟩, hy, he⟩ := hy
        simp only [Prod.mk.injEq] at he
        obtain ⟨hv, rfl, rfl⟩ := he
        have h1 : vx &&& vy = 1#1 := by
          simp only [Binop.eval] at hv
          rw [hv, ← hb]
          rfl
        obtain ⟨hx1, hy1⟩ := Ty.bool_and_eq_one h1
        rw [Facts.KValid.append]
        exact ⟨ih x (by omega) true hp.1 _ _ _ _ _ _ hx (by rw [hx1]; rfl),
          ih y (by omega) true hp.2 _ _ _ _ _ _ hy (by rw [hy1]; rfl)⟩
      · exact Facts.KValid.nil
    · next x y =>
      split
      · exact Facts.KValid.nil
      · next hbf =>
        simp only [Bool.not_eq_true] at hbf
        subst hbf
        simp only [Action.size] at hn
        simp only [Action.hasActionCall, Bool.or_eq_false_iff] at hp
        rw [Body.eval_binop, Except.bind_eq_ok] at h
        obtain ⟨⟨vx, αx, βx⟩, hx, hy⟩ := h
        rw [Except.map_eq_ok] at hy
        obtain ⟨⟨vy, αy, βy⟩, hy, he⟩ := hy
        simp only [Prod.mk.injEq] at he
        obtain ⟨hv, rfl, rfl⟩ := he
        have h0 : vx ||| vy = 0#1 := by
          simp only [Binop.eval] at hv
          rw [hv, ← hb]
          rfl
        obtain ⟨hx0, hy0⟩ := Ty.or_eq_zero h0
        rw [Facts.KValid.append]
        exact ⟨ih x (by omega) false hp.1 _ _ _ _ _ _ hx (by rw [hx0]; rfl),
          ih y (by omega) false hp.2 _ _ _ _ _ _ hy (by rw [hy0]; rfl)⟩
    · next x =>
      simp only [Action.size] at hn
      simp only [Action.hasActionCall] at hp
      rw [Body.eval_unop, Except.map_eq_ok] at h
      obtain ⟨⟨vx, αx, βx⟩, hx, he⟩ := h
      simp only [Prod.mk.injEq] at he
      obtain ⟨hv, rfl, rfl⟩ := he
      exact ih x (by omega) (!b) hp _ _ _ _ _ _ hx
        (Ty.eq_ofBool_not (by simp only [Unop.eval] at hv; rw [hv, hb])).symm
    · next x e body =>
      simp only [Action.size] at hn
      simp only [Action.hasActionCall, Bool.or_eq_false_iff] at hp
      rw [Body.eval_let, Except.bind_eq_ok] at h
      obtain ⟨⟨ve, αe, βe⟩, he, hbody⟩ := h
      exact (ih body (by omega) b hp.2 _ _ _ _ _ _ hbody hb).retarget ρ
    · exact Facts.KValid.nil

/-- The facts make an atom with a bound false whose interval is disjoint
from a fact's, in the kernel. -/
theorem Facts.refutes_kholds {subs : (j : Fin S.length) → Denot S[j].2} {s : Body.State subs}
    {Γ : Ctx} {F : Facts S Γ} {ρ : Env Γ} (hF : F.KValid subs s ρ) {g : Action S Γ .bool}
    (h : F.refutes g = true) : KHolds subs s g false ρ := by
  unfold Facts.refutes at h
  split at h
  · next τ e lo hi hg =>
    obtain ⟨p, hp, hpb⟩ := List.any_eq_true.mp h
    split at hpb
    · next τ' e' lo' hi' hfb =>
      simp only [Bool.and_eq_true, Bool.or_eq_true, decide_eq_true_eq] at hpb
      obtain ⟨hee, hdis⟩ := hpb
      obtain ⟨rfl, hee⟩ := Action.beqHet_spec _ _ hee
      cases hee
      have hq : ∃ q : Action S Γ .bool,
          q.bound? = some ⟨τ', e', lo', hi'⟩ ∧ KHolds subs s q true ρ := by
        unfold Facts.bound? at hfb
        cases hp2 : p.2
        · rw [hp2] at hfb
          refine ⟨.unop .not p.1, hfb, KHolds.not_iff.mpr ?_⟩
          have := hF p hp
          rwa [hp2] at this
        · rw [hp2] at hfb
          refine ⟨p.1, hfb, ?_⟩
          have := hF p hp
          rwa [hp2] at this
      obtain ⟨q, hqb, hq⟩ := hq
      obtain ⟨fq, hfq, -, hkq⟩ := Action.bound?_shape hqb
      obtain ⟨fg, hfg, -, hkg⟩ := Action.bound?_shape hg
      intro α β
      obtain ⟨β', hq'⟩ := hq α β
      rw [hkq, Except.map_eq_ok] at hq'
      obtain ⟨⟨x, α₃, β₃⟩, hex, hx⟩ := hq'
      simp only [Prod.map, id, Prod.mk.injEq] at hx
      obtain ⟨hx1, rfl, rfl⟩ := hx
      refine ⟨β₃, ?_⟩
      rw [hkg, hex]
      have hin := hfq x (hx1.trans rfl)
      have hfx : fg x = 0#1 := Ty.eq_zero_of_ne_one fun h1 => by
        have := hfg x h1
        omega
      simp only [Except.map, Prod.map, id, hfx]
      rfl
    · cases hpb
  · cases h

/-- What the facts decide holds, in the kernel. -/
theorem Facts.decide_kholds {subs : (j : Fin S.length) → Denot S[j].2} {s : Body.State subs}
    {Γ : Ctx} {F : Facts S Γ} {ρ : Env Γ} (hF : F.KValid subs s ρ) {c : Action S Γ .bool}
    {b : Bool} (h : F.decide c = some b) : KHolds subs s c b ρ := by
  unfold Facts.decide at h
  split at h
  · next p hp =>
    cases h
    have hbeq := List.find?_some hp
    obtain ⟨-, he⟩ := Action.beqHet_spec _ _ hbeq
    cases he
    exact hF p (List.mem_of_find?_eq_some hp)
  · split at h
    · cases h
      exact Facts.refutes_kholds hF ‹_›
    · split at h
      · cases h
        exact KHolds.not_iff.mp (Facts.refutes_kholds hF ‹_›)
      · cases h

/-- What the kernel compares of two runs: the value and α, not β. -/
abbrev KSame {V A B : Type} (r r' : V × A × B) : Prop := r.1 = r'.1 ∧ r.2.1 = r'.2.1

theorem kagree_bind_run {ε V A B C D : Type} {r : C → D → Prop} {x y : Except ε (V × A × B)}
    (h : Agree KSame x y) {f : V × A × B → Except ε C} {g : V × A × B → Except ε D}
    (k : ∀ v a b b', x = .ok (v, a, b) → Agree r (f (v, a, b)) (g (v, a, b'))) :
    Agree r (x.bind f) (y.bind g) := by
  rcases x with fx | ⟨v, a, b⟩ <;> rcases y with fy | ⟨v', a', b'⟩ <;>
    simp only [Agree] at h
  · trivial
  · obtain ⟨h1, h2⟩ := h
    simp only at h1 h2
    subst h1 h2
    exact k _ _ _ _ rfl

theorem kagree_trans {ε V A B : Type} {x y z : Except ε (V × A × B)} (h₁ : Agree KSame x y)
    (h₂ : Agree KSame y z) : Agree KSame x z :=
  Agree.trans h₁ h₂ fun _ _ _ ⟨h1, h2⟩ ⟨h3, h4⟩ => ⟨h1.trans h3, h2.trans h4⟩

theorem kagree_refl {ε V A B : Type} (x : Except ε (V × A × B)) : Agree KSame x x :=
  (Agree.refl x).mono fun _ _ h => by subst h; exact ⟨rfl, rfl⟩

/-- A node decided by the facts, in the kernel. -/
theorem assume_kdecided {subs : (j : Fin S.length) → Denot S[j].2} {s : Body.State subs}
    {Γ : Ctx} (F : Facts S Γ) {ρ : Env Γ} (hF : F.KValid subs s ρ) {τ : Ty} {a : Action S Γ τ}
    {v : τ.denote} (hv : F.decideAt a = some v) (α : Body.Written subs) (β : Body.Called S) :
    Agree KSame (Body.eval .fjfj subs s a ρ α β) (Body.eval .fjfj subs s (.const v) ρ α β) ∧
      ∀ v' α' β', Body.eval .fjfj subs s a ρ α β = .ok (v', α', β') → F.KValid subs s ρ := by
  have hrun : ∃ β', Body.eval .fjfj subs s a ρ α β = .ok (v, α, β') := by
    unfold Facts.decideAt at hv
    split at hv
    · next hτ =>
      subst hτ
      simp only [Option.map_eq_some_iff] at hv
      obtain ⟨b, hb, rfl⟩ := hv
      exact Facts.decide_kholds hF hb α β
    · cases hv
  obtain ⟨β', h⟩ := hrun
  refine ⟨?_, fun _ _ _ _ => hF⟩
  rw [h]
  exact ⟨rfl, rfl⟩

/-- **The pass in the kernel.** Over any children, where the facts `F`
hold, `assume F a` runs as `a` does, up to β, and the facts it returns
hold after a run of `a`. -/
theorem assume_eval (subs : (j : Fin S.length) → Denot S[j].2) (s : Body.State subs) {Γ : Ctx}
    {τ : Ty} (a : Action S Γ τ) :
    ∀ (F : Facts S Γ) (ρ : Env Γ) (α : Body.Written subs) (β : Body.Called S),
      F.KValid subs s ρ →
      Agree KSame (Body.eval .fjfj subs s a ρ α β) (Body.eval .fjfj subs s (assume F a).1 ρ α β) ∧
        ∀ v α' β', Body.eval .fjfj subs s a ρ α β = .ok (v, α', β') →
          (assume F a).2.KValid subs s ρ := by
  induction a with
  | const c =>
    intro F ρ α β hF
    unfold assume
    split
    · exact assume_kdecided F hF ‹_› α β
    · exact ⟨kagree_refl _, fun _ _ _ _ => hF⟩
  | var x =>
    intro F ρ α β hF
    unfold assume
    split
    · exact assume_kdecided F hF ‹_› α β
    · exact ⟨kagree_refl _, fun _ _ _ _ => hF⟩
  | abort =>
    intro F ρ α β hF
    unfold assume
    split
    · exact assume_kdecided F hF ‹_› α β
    · exact ⟨kagree_refl _, fun _ _ _ _ => hF⟩
  | let_ x e body ihe ihb =>
    intro F ρ α β hF
    unfold assume
    split
    · exact assume_kdecided F hF ‹_› α β
    · dsimp only
      obtain ⟨he₁, he₂⟩ := ihe F ρ α β hF
      refine ⟨?_, ?_⟩
      · rw [Body.eval_let, Body.eval_let]
        refine kagree_bind_run he₁ fun ve αe βe βe' hrun => ?_
        have hFb := (he₂ _ _ _ hrun).retarget (Env.cons (b := (x, _)) ve ρ)
        exact kagree_trans ((ihb _ _ _ _ hFb).1) (Body.eval_fjfj_called subs s _ _ _ _ _)
      · intro v α' β' h
        rw [Body.eval_let, Except.bind_eq_ok] at h
        obtain ⟨⟨ve, αe, βe⟩, hrun, hb⟩ := h
        have hFe := he₂ _ _ _ hrun
        have hFb := hFe.retarget (Env.cons (b := (x, _)) ve ρ)
        rw [Facts.KValid.append]
        exact ⟨hFe.withVars, ((ihb _ _ _ _ hFb).2 _ _ _ hb).retarget ρ⟩
  | seq a b iha ihb =>
    intro F ρ α β hF
    unfold assume
    split
    · exact assume_kdecided F hF ‹_› α β
    · dsimp only
      obtain ⟨ha₁, ha₂⟩ := iha F ρ α β hF
      refine ⟨?_, ?_⟩
      · rw [Body.eval_seq, Body.eval_seq]
        refine kagree_bind_run ha₁ fun va αa βa βa' hrun => ?_
        exact kagree_trans ((ihb _ _ _ _ (ha₂ _ _ _ hrun)).1)
          (Body.eval_fjfj_called subs s _ _ _ _ _)
      · intro v α' β' h
        rw [Body.eval_seq, Except.bind_eq_ok] at h
        obtain ⟨⟨va, αa, βa⟩, hrun, hb⟩ := h
        exact (ihb _ _ _ _ (ha₂ _ _ _ hrun)).2 _ _ _ hb
  | ite c t e ihc iht ihe =>
    intro F ρ α β hF
    unfold assume
    split
    · exact assume_kdecided F hF ‹_› α β
    · dsimp only
      obtain ⟨hc₁, hc₂⟩ := ihc F ρ α β hF
      have hFt : ∀ vc αc βc, Body.eval .fjfj subs s c ρ α β = .ok (vc, αc, βc) → vc = 1#1 →
          (((if (!c.hasActionCall) = true then learn c true else []) ++ (assume F c).2)).KValid
            subs s ρ := by
        intro vc αc βc hrun hv
        rw [Facts.KValid.append]
        refine ⟨?_, hc₂ _ _ _ hrun⟩
        split
        · next hp =>
          simp only [Bool.not_eq_true'] at hp
          exact learn_kvalid subs s _ c (Nat.le_refl _) true hp _ _ _ _ _ _ hrun (by rw [hv]; rfl)
        · exact Facts.KValid.nil
      have hFe : ∀ vc αc βc, Body.eval .fjfj subs s c ρ α β = .ok (vc, αc, βc) → vc ≠ 1#1 →
          (((if (!c.hasActionCall) = true then learn c false else []) ++ (assume F c).2)).KValid
            subs s ρ := by
        intro vc αc βc hrun hv
        rw [Facts.KValid.append]
        refine ⟨?_, hc₂ _ _ _ hrun⟩
        split
        · next hp =>
          simp only [Bool.not_eq_true'] at hp
          exact learn_kvalid subs s _ c (Nat.le_refl _) false hp _ _ _ _ _ _ hrun
            (by rw [Ty.eq_zero_of_ne_one hv]; rfl)
        · exact Facts.KValid.nil
      refine ⟨?_, ?_⟩
      · rw [Body.eval_ite, Body.eval_ite]
        refine kagree_bind_run hc₁ fun vc αc βc βc' hrun => ?_
        dsimp only
        by_cases hv : vc = 1#1
        · rw [ite_eq_left hv, ite_eq_left hv]
          exact kagree_trans ((iht _ _ _ _ (hFt _ _ _ hrun hv)).1)
            (Body.eval_fjfj_called subs s _ _ _ _ _)
        · rw [ite_eq_right hv, ite_eq_right hv]
          exact kagree_trans ((ihe _ _ _ _ (hFe _ _ _ hrun hv)).1)
            (Body.eval_fjfj_called subs s _ _ _ _ _)
      · intro v α' β' h
        rw [Body.eval_ite, Except.bind_eq_ok] at h
        obtain ⟨⟨vc, αc, βc⟩, hrun, hb⟩ := h
        dsimp only at hb
        by_cases hv : vc = 1#1
        · rw [ite_eq_left hv] at hb
          have hT := (iht _ _ _ _ (hFt _ _ _ hrun hv)).2 _ _ _ hb
          split
          · exact hT
          · split
            · next htf =>
              obtain ⟨f, hf⟩ := Action.eval_alwaysFails .fjfj subs s t htf ρ αc βc
              rw [hf] at hb
              cases hb
            · exact hc₂ _ _ _ hrun
        · rw [ite_eq_right hv] at hb
          have hE := (ihe _ _ _ _ (hFe _ _ _ hrun hv)).2 _ _ _ hb
          split
          · next hef =>
            obtain ⟨f, hf⟩ := Action.eval_alwaysFails .fjfj subs s e hef ρ αc βc
            rw [hf] at hb
            cases hb
          · split
            · exact hE
            · exact hc₂ _ _ _ hrun
  | unop op a iha =>
    intro F ρ α β hF
    unfold assume
    split
    · exact assume_kdecided F hF ‹_› α β
    · dsimp only
      obtain ⟨ha₁, ha₂⟩ := iha F ρ α β hF
      refine ⟨?_, ?_⟩
      · rw [Body.eval_unop, Body.eval_unop]
        exact ha₁.map fun _ _ ⟨h₁, h₂⟩ => ⟨by simp only [h₁], h₂⟩
      · intro v α' β' h
        rw [Body.eval_unop, Except.map_eq_ok] at h
        obtain ⟨⟨va, αa, βa⟩, hrun, -⟩ := h
        exact ha₂ _ _ _ hrun
  | binop op a b iha ihb =>
    intro F ρ α β hF
    unfold assume
    split
    · exact assume_kdecided F hF ‹_› α β
    · dsimp only
      obtain ⟨ha₁, ha₂⟩ := iha F ρ α β hF
      refine ⟨?_, ?_⟩
      · rw [Body.eval_binop, Body.eval_binop]
        refine kagree_bind_run ha₁ fun va αa βa βa' hrun => ?_
        exact (kagree_trans ((ihb _ _ _ _ (ha₂ _ _ _ hrun)).1)
          (Body.eval_fjfj_called subs s _ _ _ _ _)).map fun _ _ ⟨h₁, h₂⟩ =>
            ⟨by simp only [h₁], h₂⟩
      · intro v α' β' h
        rw [Body.eval_binop, Except.bind_eq_ok] at h
        obtain ⟨⟨va, αa, βa⟩, hrun, hb⟩ := h
        rw [Except.map_eq_ok] at hb
        obtain ⟨⟨vb, αb, βb⟩, hb, -⟩ := hb
        exact (ihb _ _ _ _ (ha₂ _ _ _ hrun)).2 _ _ _ hb
  | callValue j m arg ih =>
    intro F ρ α β hF
    unfold assume
    split
    · exact assume_kdecided F hF ‹_› α β
    · dsimp only
      obtain ⟨ha₁, ha₂⟩ := ih F ρ α β hF
      refine ⟨?_, ?_⟩
      · rw [Body.eval_callValue, Body.eval_callValue]
        refine kagree_bind_run ha₁ fun va αa βa βa' hrun => ?_
        exact (Agree.refl _).map fun x y h => by subst h; exact ⟨rfl, rfl⟩
      · intro v α' β' h
        rw [Body.eval_callValue, Except.bind_eq_ok] at h
        obtain ⟨⟨va, αa, βa⟩, hrun, -⟩ := h
        exact ha₂ _ _ _ hrun
  | callAction j m arg ih =>
    intro F ρ α β hF
    unfold assume
    split
    · exact assume_kdecided F hF ‹_› α β
    · dsimp only
      obtain ⟨ha₁, ha₂⟩ := ih F ρ α β hF
      refine ⟨?_, ?_⟩
      · rw [Body.eval_callAction, Body.eval_callAction]
        refine kagree_bind_run ha₁ fun va αa βa βa' hrun => ?_
        dsimp only
        split
        · trivial
        · exact (Agree.refl _).map fun x y h => by subst h; exact ⟨rfl, rfl⟩
      · intro v α' β' h
        rw [Body.eval_callAction, Except.bind_eq_ok] at h
        obtain ⟨⟨va, αa, βa⟩, hrun, -⟩ := h
        exact ha₂ _ _ _ hrun

/-- From no facts, `assume` is a kernel equivalence over any children. -/
theorem assume_evalEquiv {Γ : Ctx} {τ : Ty} (a : Action S Γ τ) :
    Action.EvalEquiv a (assume [] a).1 :=
  fun subs s ρ α β => (assume_eval subs s a [] ρ α β Facts.KValid.nil).1

/-- **Conditions already decided mean the same to the kernel**, over any
children. -/
theorem assumeConds_kernelEquiv {I : Interface} (subs : (j : Fin S.length) → Denot S[j].2)
    (p : Body.Parts S I) : Body.KernelEquiv subs p (assumeConds p) :=
  Body.mapActions_kernelEquiv subs _ assume_evalEquiv p

end Opt

/-! ## Axioms -/

/--
info: 'Tuna.Opt.assumeConds_tickEquiv' depends on axioms: [propext, Classical.choice, Quot.sound]
-/
#guard_msgs in
#print axioms Opt.assumeConds_tickEquiv

/--
info: 'Tuna.Opt.assumeConds_sameFired' depends on axioms: [propext, Classical.choice, Quot.sound]
-/
#guard_msgs in
#print axioms Opt.assumeConds_sameFired

/--
info: 'Tuna.Opt.assumeConds_kernelEquiv' depends on axioms: [propext, Classical.choice, Quot.sound]
-/
#guard_msgs in
#print axioms Opt.assumeConds_kernelEquiv

end Tuna
