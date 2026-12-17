-- SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
-- SPDX-License-Identifier: Apache-2.0

module

public import Tuna.IR.Syntax

/-!
# Lemmas of the intermediate representation

What the proofs use about types, values, primitives and syntax
(`Tuna.IR.Types`, `Tuna.IR.Prims`, `Tuna.IR.Syntax`), which no definition
needs: ports and the methods of registers and memories, values of width
1, and the soundness of the structural equality of actions
(`Action.beqHet_spec`).
-/

@[expose] public section

namespace Tuna

/-! ## Lemmas of `Tuna.IR.Types` -/

namespace Port

@[simp] theorem ofFin_toFin (p : Port) : ofFin p.toFin = p := by
  cases p <;> rfl

@[simp] theorem toFin_ofFin : ∀ i : Fin 2, (ofFin i).toFin = i := by
  decide

end Port

namespace Reg

/-! The types of a register's methods, stated with `Nat` indices because
`simp` rewrites `xs[i]` for a `Fin` index `i` to `xs[i.val]` first. -/

@[simp] theorem rd_arg (r : Reg) (p : Port) :
    r.iface.values[(r.rd p).val].arg = .unit := by
  cases p <;> rfl

@[simp] theorem rd_ret (r : Reg) (p : Port) :
    r.iface.values[(r.rd p).val].ret = r.ty := by
  cases p <;> rfl

@[simp] theorem wr_arg (r : Reg) (p : Port) :
    r.iface.actions[(r.wr p).val].arg = r.ty := by
  cases p <;> rfl

end Reg

/-- A path of one name, joined with dots, is the name. -/
@[simp] theorem _root_.String.intercalate_dot_singleton (x : String) :
    String.intercalate "." [x] = x := String.intercalate_singleton

/-- A path with a name joined to its last name by a dot, joined with dots,
is the path with the two names. -/
theorem _root_.String.intercalate_dot_append_dot (l : List String) (a b : String) :
    String.intercalate "." (l ++ [a ++ "." ++ b]) = String.intercalate "." (l ++ [a, b]) := by
  cases l with
  | nil => simp [String.append_assoc]
  | cons h t =>
    rw [String.intercalate_append_of_ne_nil (by simp) (by simp),
      String.intercalate_append_of_ne_nil (by simp) (by simp)]
    simp [String.append_assoc]

namespace Binding

/-- A binding extended by derived resets at the top's own path names them
as themselves: through the identity, it is the identity on them, and
composed with `σ` it is `σ`. -/
theorem withDerived_nil_comp (names : List String) (σ : Binding) :
    (Binding.id.withDerived [] names).comp σ = σ := by
  cases σ
  simp only [comp, withDerived, id, List.nil_append, String.intercalate_dot_singleton,
    ite_self]

end Binding

namespace Mem

/-- `splitWrite` takes apart what `++` puts together. -/
@[simp] theorem splitWrite_append (m : Mem) (a : BitVec m.addr) (d : BitVec m.data) :
    m.splitWrite (a ++ d) = (a, d) := by
  simp [splitWrite, BitVec.extractLsb'_append_eq_left, BitVec.setWidth_append_eq_right]

/-- And `++` puts together what `splitWrite` takes apart: every argument of
a write is an address and data. -/
theorem append_splitWrite (m : Mem) (v : BitVec (m.addr + m.data)) :
    (m.splitWrite v).1 ++ (m.splitWrite v).2 = v := by
  simp only [splitWrite]
  rw [BitVec.setWidth_eq_extractLsb' (by omega)]
  exact BitVec.extractLsb'_append_extractLsb'

/-! The types of a memory's methods, as for a register. -/

@[simp] theorem rd_arg (m : Mem) (p : Port) :
    m.iface.values[(m.rd p).val].arg = .bits m.addr := by
  cases p <;> rfl

@[simp] theorem rd_ret (m : Mem) (p : Port) :
    m.iface.values[(m.rd p).val].ret = .bits m.data := by
  cases p <;> rfl

@[simp] theorem wr_arg (m : Mem) (p : Port) :
    m.iface.actions[(m.wr p).val].arg = .bits (m.addr + m.data) := by
  cases p <;> rfl

end Mem

namespace Ty

/-- A value of width 1 is `0#1` or `1#1`. The facts here are decided
over the values: `decide` takes a closed statement, so the value is
reverted first. -/
theorem bool_cases (x : Ty.bool.denote) : x = 0#1 ∨ x = 1#1 := by
  revert x; decide

/-- At width 1, a conjunction holds when both conjuncts do. -/
theorem bool_and_eq_one {x y : Ty.bool.denote} (h : x &&& y = 1#1) : x = 1#1 ∧ y = 1#1 := by
  revert x y; decide

/-- At width 1, a negation holds when its operand does not. -/
theorem bool_not_eq_one {x : Ty.bool.denote} (h : ~~~x = 1#1) : x ≠ 1#1 := by
  revert x; decide

/-- At width 1, a disjunction holds when one of the disjuncts does. -/
theorem bool_or_eq_one {x y : Ty.bool.denote} (h : x ||| y = 1#1) : x = 1#1 ∨ y = 1#1 := by
  revert x y; decide

/-- A comparison holds when the test it reads is true. -/
theorem ofBool_eq_one {b : Bool} (h : BitVec.ofBool b = 1#1) : b = true := by
  revert b; decide

/-- The negation of a comparison holds when the test it reads is false. -/
theorem not_ofBool_eq_one {b : Bool} (h : ~~~BitVec.ofBool b = 1#1) : b = false := by
  revert b; decide

end Ty

open Ty

/-! ## Lemmas of `Tuna.IR.Prims` -/

namespace Binop

/-- `eval` shifts left as `BitVec` does. -/
theorem eval_shl {n m : Nat} (x : BitVec n) (y : BitVec m) :
    eval .shl x y = x <<< y.toNat := by
  simp only [eval]
  split
  · rfl
  · -- a shift by the width or more clears every bit
    rw [BitVec.shiftLeft_eq_zero (by omega)]
    rfl

end Binop

/-! ## Lemmas of `Tuna.IR.Syntax` -/

/-! ### The structural equality of actions -/

/-- A variable's position determines the variable, with its type. -/
theorem Var.idx_inj : {Γ : Ctx} → {τ τ' : Ty} → (x : Var Γ τ) → (x' : Var Γ τ') →
    x.idx = x'.idx → τ = τ' ∧ HEq x x'
  | _, _, _, .here, .here, _ => ⟨rfl, HEq.rfl⟩
  | _, _, _, .there x, .there x', h => by
    obtain ⟨rfl, h⟩ := idx_inj x x' (by simpa [idx] using h)
    cases h
    exact ⟨rfl, HEq.rfl⟩
  | _, _, _, .here, .there _, h | _, _, _, .there _, .here, h => by simp [idx] at h

namespace Action

variable {S : Scope}

/-! The equations of `beqHet` where it compares two terms built alike,
by definition: Lean cannot generate them, for the last pattern of
`beqHet` overlaps all the others. -/

/-- Two constants compare by their types and values. -/
theorem beqHet_const {Γ Γ' : Ctx} {τ τ' : Ty} (v : τ.denote) (v' : τ'.denote) :
    (const v : Action S Γ τ).beqHet (const v' : Action S Γ' τ') =
      (τ == τ' && v.toNat == v'.toNat) := rfl

/-- Two variables compare by their contexts, types and positions. -/
theorem beqHet_var {Γ Γ' : Ctx} {τ τ' : Ty} (x : Var Γ τ) (x' : Var Γ' τ') :
    (var x : Action S Γ τ).beqHet (var x' : Action S Γ' τ') =
      (Γ == Γ' && τ == τ' && x.idx == x'.idx) := rfl

/-- Two aborts compare by their contexts and types. -/
theorem beqHet_abort {Γ Γ' : Ctx} {τ τ' : Ty} :
    (abort : Action S Γ τ).beqHet (abort : Action S Γ' τ') = (Γ == Γ' && τ == τ') := rfl

/-- Two `let_` compare by their names, bound actions and bodies. -/
theorem beqHet_let {Γ Γ' : Ctx} {σ τ σ' τ' : Ty} (x : String) (e : Action S Γ σ)
    (body : Action S ((x, σ) :: Γ) τ) (x' : String) (e' : Action S Γ' σ')
    (body' : Action S ((x', σ') :: Γ') τ') :
    (let_ x e body).beqHet (let_ x' e' body') =
      (x == x' && e.beqHet e' && body.beqHet body') := rfl

/-- Two `seq` compare by their parts. -/
theorem beqHet_seq {Γ Γ' : Ctx} {τ τ' : Ty} (a : Action S Γ .unit) (b : Action S Γ τ)
    (a' : Action S Γ' .unit) (b' : Action S Γ' τ') :
    (seq a b).beqHet (seq a' b') = (a.beqHet a' && b.beqHet b') := rfl

/-- Two `ite` compare by their conditions and branches. -/
theorem beqHet_ite {Γ Γ' : Ctx} {τ τ' : Ty} (c : Action S Γ .bool) (t e : Action S Γ τ)
    (c' : Action S Γ' .bool) (t' e' : Action S Γ' τ') :
    (ite c t e).beqHet (ite c' t' e') = (c.beqHet c' && t.beqHet t' && e.beqHet e') := rfl

/-- Two unary operations compare by their operators and operands. -/
theorem beqHet_unop {Γ Γ' : Ctx} {σ τ σ' τ' : Ty} (op : Unop σ τ) (a : Action S Γ σ)
    (op' : Unop σ' τ') (a' : Action S Γ' σ') :
    (unop op a).beqHet (unop op' a') = (op.beq op' && a.beqHet a') := rfl

/-- Two binary operations compare by their operators and operands. -/
theorem beqHet_binop {Γ Γ' : Ctx} {σ₁ σ₂ τ σ₁' σ₂' τ' : Ty} (op : Binop σ₁ σ₂ τ)
    (a : Action S Γ σ₁) (b : Action S Γ σ₂) (op' : Binop σ₁' σ₂' τ') (a' : Action S Γ' σ₁')
    (b' : Action S Γ' σ₂') :
    (binop op a b).beqHet (binop op' a' b') = (op.beq op' && a.beqHet a' && b.beqHet b') := rfl

/-- Two value calls compare by their instances, methods and arguments. -/
theorem beqHet_callValue {Γ Γ' : Ctx} (i : Fin S.length) (m : Fin S[i].2.values.length)
    (arg : Action S Γ S[i].2.values[m].arg) (i' : Fin S.length)
    (m' : Fin S[i'].2.values.length) (arg' : Action S Γ' S[i'].2.values[m'].arg) :
    (callValue i m arg).beqHet (callValue i' m' arg') =
      (i.val == i'.val && m.val == m'.val && arg.beqHet arg') := rfl

/-- Two action calls compare by their instances, methods and arguments. -/
theorem beqHet_callAction {Γ Γ' : Ctx} (i : Fin S.length) (m : Fin S[i].2.actions.length)
    (arg : Action S Γ S[i].2.actions[m].arg) (i' : Fin S.length)
    (m' : Fin S[i'].2.actions.length) (arg' : Action S Γ' S[i'].2.actions[m'].arg) :
    (callAction i m arg).beqHet (callAction i' m' arg') =
      (i.val == i'.val && m.val == m'.val && arg.beqHet arg') := rfl

/-- `beqHet` is sound: two actions over one context that compare equal
have the same type and are the same term. -/
theorem beqHet_spec : {Γ : Ctx} → {τ τ' : Ty} → (a : Action S Γ τ) → (b : Action S Γ τ') →
    a.beqHet b = true → τ = τ' ∧ HEq a b
  | _, _, _, const v, b, h => by
    cases b <;> try exact absurd h Bool.false_ne_true
    simp only [beqHet_const, Bool.and_eq_true, beq_iff_eq] at h
    obtain ⟨rfl, h⟩ := h
    exact ⟨rfl, heq_of_eq (congrArg const (BitVec.eq_of_toNat_eq h))⟩
  | _, _, _, var x, b, h => by
    cases b <;> try exact absurd h Bool.false_ne_true
    simp only [beqHet_var, Bool.and_eq_true, beq_iff_eq] at h
    obtain ⟨rfl, hx⟩ := Var.idx_inj x _ h.2
    cases hx
    exact ⟨rfl, HEq.rfl⟩
  | _, _, _, abort, b, h => by
    cases b <;> try exact absurd h Bool.false_ne_true
    simp only [beqHet_abort, Bool.and_eq_true, beq_iff_eq] at h
    obtain ⟨-, rfl⟩ := h
    exact ⟨rfl, HEq.rfl⟩
  | _, _, _, let_ x e body, b, h => by
    cases b <;> try exact absurd h Bool.false_ne_true
    rename_i x' _ e' body'
    simp only [beqHet_let, Bool.and_eq_true, beq_iff_eq] at h
    obtain ⟨⟨rfl, he⟩, hb⟩ := h
    obtain ⟨rfl, he⟩ := beqHet_spec e e' he
    cases he
    obtain ⟨rfl, hb⟩ := beqHet_spec body body' hb
    cases hb
    exact ⟨rfl, HEq.rfl⟩
  | _, _, _, seq a b, b', h => by
    cases b' <;> try exact absurd h Bool.false_ne_true
    rename_i a' b'
    simp only [beqHet_seq, Bool.and_eq_true] at h
    obtain ⟨-, ha⟩ := beqHet_spec a a' h.1
    obtain ⟨rfl, hb⟩ := beqHet_spec b b' h.2
    cases ha; cases hb
    exact ⟨rfl, HEq.rfl⟩
  | _, _, _, ite c t e, b, h => by
    cases b <;> try exact absurd h Bool.false_ne_true
    rename_i c' t' e'
    simp only [beqHet_ite, Bool.and_eq_true] at h
    obtain ⟨-, hc⟩ := beqHet_spec c c' h.1.1
    obtain ⟨rfl, ht⟩ := beqHet_spec t t' h.1.2
    obtain ⟨-, he⟩ := beqHet_spec e e' h.2
    cases hc; cases ht; cases he
    exact ⟨rfl, HEq.rfl⟩
  | _, _, _, unop op a, b, h => by
    cases b <;> try exact absurd h Bool.false_ne_true
    -- `cases` puts the operator, whose type mentions the result type, last.
    rename_i a' op'
    simp only [beqHet_unop, Bool.and_eq_true] at h
    obtain ⟨rfl, ha⟩ := beqHet_spec a a' h.2
    cases ha
    obtain ⟨rfl, hop⟩ := Unop.eq_of_beq op op' h.1
    cases hop
    exact ⟨rfl, HEq.rfl⟩
  | _, _, _, binop op a₁ a₂, b, h => by
    cases b <;> try exact absurd h Bool.false_ne_true
    rename_i b₁ b₂ op'
    simp only [beqHet_binop, Bool.and_eq_true] at h
    obtain ⟨rfl, h₁⟩ := beqHet_spec a₁ b₁ h.1.2
    obtain ⟨rfl, h₂⟩ := beqHet_spec a₂ b₂ h.2
    cases h₁; cases h₂
    obtain ⟨rfl, hop⟩ := Binop.eq_of_beq op op' h.1.1
    cases hop
    exact ⟨rfl, HEq.rfl⟩
  | _, _, _, callValue i m arg, b, h => by
    cases b <;> try exact absurd h Bool.false_ne_true
    rename_i i' m' arg'
    simp only [beqHet_callValue, Bool.and_eq_true, beq_iff_eq] at h
    obtain ⟨⟨hi, hm⟩, ha⟩ := h
    obtain rfl := Fin.ext hi
    obtain rfl := Fin.ext hm
    obtain ⟨-, ha⟩ := beqHet_spec arg arg' ha
    cases ha
    exact ⟨rfl, HEq.rfl⟩
  | _, _, _, callAction i m arg, b, h => by
    cases b <;> try exact absurd h Bool.false_ne_true
    rename_i i' m' arg'
    simp only [beqHet_callAction, Bool.and_eq_true, beq_iff_eq] at h
    obtain ⟨⟨hi, hm⟩, ha⟩ := h
    obtain rfl := Fin.ext hi
    obtain rfl := Fin.ext hm
    obtain ⟨-, ha⟩ := beqHet_spec arg arg' ha
    cases ha
    exact ⟨rfl, HEq.rfl⟩

/-- At one context and type, `==` on actions is equality. -/
theorem beq_eq {Γ : Ctx} {τ : Ty} {a b : Action S Γ τ} (h : (a == b) = true) : a = b :=
  eq_of_heq (beqHet_spec a b h).2

/-- Every action compares equal to itself. -/
theorem beqHet_refl {Γ : Ctx} {τ : Ty} (a : Action S Γ τ) : a.beqHet a = true := by
  induction a <;>
    simp_all [beqHet_const, beqHet_var, beqHet_abort, beqHet_let, beqHet_seq, beqHet_ite,
      beqHet_unop, beqHet_binop, beqHet_callValue, beqHet_callAction, Binop.beq]
  -- An operator compares equal to itself.
  rename_i op _ _
  cases op <;> simp [Unop.beq]

/-- `==` on actions is equality. -/
instance {Γ : Ctx} {τ : Ty} : LawfulBEq (Action S Γ τ) where
  eq_of_beq := beq_eq
  rfl := beqHet_refl _
end Action

end Tuna
