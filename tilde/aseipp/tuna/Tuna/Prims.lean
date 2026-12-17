-- SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
-- SPDX-License-Identifier: Apache-2.0

module

public import Tuna.Types

/-!
# Primitive operators

The combinational operators of Tuna. Each is a family indexed by its
operand and result types, so an operator applied to operands of the right
types has nothing left to check, and evaluation is a total function into
`BitVec`. Widths never change implicitly: an operator either keeps its
operands' width or names the new one.
-/

@[expose] public section

namespace Tuna

open Ty

/-- The unary operators, indexed by operand and result type.

An operand type is a variable, `not : Unop σ σ`, rather than `bits n` with
`n` named twice, `Unop (bits n) (bits n)`: the two say the same, since a
type is `bits` of its width, but Lean 4.38 cannot prove the equations of a
match on the second form (its splitter fails to `subst` the `≍` between
`x : Unop σ (bits σ.width)` and `.not`). The same holds of `Binop`. -/
inductive Unop : Ty → Ty → Type
  /-- Bitwise complement. -/
  | not {σ : Ty} : Unop σ σ
  /-- The operand at width `w`, zero-extended if `w` is larger and cut to
  its low `w` bits if smaller. -/
  | zext {σ : Ty} (w : Nat) : Unop σ (bits w)
  /-- The operand at width `w`, sign-extended if `w` is larger and cut to
  its low `w` bits if smaller. -/
  | sext {σ : Ty} (w : Nat) : Unop σ (bits w)
  /-- The `len` bits of the operand starting at bit `lo`; bits beyond the
  operand's width read as zero. -/
  | slice {σ : Ty} (lo len : Nat) : Unop σ (bits len)
  /-- `k` copies of the operand side by side. (`repeat` is a Lean keyword,
  hence the quotes here; uses write `.repeat`.) -/
  | «repeat» {σ : Ty} (k : Nat) : Unop σ (bits (σ.width * k))
  deriving Repr

/-- The binary operators, indexed by operand and result types. Arithmetic
is modulo `2 ^ w` at the operands' width `w`. A shift amount is the second operand read unsigned, of
any width. Comparisons and `sel` return a `bool`. -/
inductive Binop : Ty → Ty → Ty → Type
  | and {σ : Ty} : Binop σ σ σ
  | or {σ : Ty} : Binop σ σ σ
  | xor {σ : Ty} : Binop σ σ σ
  | add {σ : Ty} : Binop σ σ σ
  | sub {σ : Ty} : Binop σ σ σ
  /-- The low bits of the product, as many as the operands have. -/
  | mul {σ : Ty} : Binop σ σ σ
  | shl {σ₁ σ₂ : Ty} : Binop σ₁ σ₂ σ₁
  /-- Shift right, filling with zeroes. -/
  | lshr {σ₁ σ₂ : Ty} : Binop σ₁ σ₂ σ₁
  /-- Shift right, filling with copies of the sign bit. -/
  | ashr {σ₁ σ₂ : Ty} : Binop σ₁ σ₂ σ₁
  /-- The first operand above the second: the first gives the high bits. -/
  | concat {σ₁ σ₂ : Ty} : Binop σ₁ σ₂ (bits (σ₁.width + σ₂.width))
  | eq {σ : Ty} : Binop σ σ bool
  /-- Unsigned less than. -/
  | ult {σ : Ty} : Binop σ σ bool
  /-- Unsigned less than or equal. -/
  | ule {σ : Ty} : Binop σ σ bool
  /-- Signed (two's complement) less than. -/
  | slt {σ : Ty} : Binop σ σ bool
  /-- Signed (two's complement) less than or equal. -/
  | sle {σ : Ty} : Binop σ σ bool
  /-- The bit of the first operand at the position the second gives,
  read unsigned; positions beyond the width read as zero. -/
  | sel {σ₁ σ₂ : Ty} : Binop σ₁ σ₂ bool
  deriving Repr

namespace Unop

/-- What the operator computes. -/
def eval {σ τ : Ty} : Unop σ τ → σ.denote → τ.denote
  | .not, x => ~~~x
  | .zext w, x => x.setWidth w
  | .sext w, x => x.signExtend w
  | .slice lo len, x => x.extractLsb' lo len
  | .repeat k, x => x.replicate k

/-- The operator's mnemonic, without its parameters. -/
def name {σ τ : Ty} : Unop σ τ → String
  | .not => "not"
  | .zext _ => "zext"
  | .sext _ => "sext"
  | .slice _ _ => "slice"
  | .repeat _ => "repeat"

end Unop

namespace Binop

/-- What the operator computes. A left shift by the width or more is 0
(`eval_shl`), which is computed without shifting by the amount: an amount
of many bits can be far too large to shift a `Nat` by. -/
def eval {σ₁ σ₂ τ : Ty} : Binop σ₁ σ₂ τ → σ₁.denote → σ₂.denote → τ.denote
  | .and, x, y => x &&& y
  | .or, x, y => x ||| y
  | .xor, x, y => x ^^^ y
  | .add, x, y => x + y
  | .sub, x, y => x - y
  | .mul, x, y => x * y
  | .shl, x, y => if y.toNat < σ₁.width then x <<< y.toNat else 0
  | .lshr, x, y => x >>> y.toNat
  | .ashr, x, y => x.sshiftRight y.toNat
  | .concat, x, y => x ++ y
  | .eq, x, y => BitVec.ofBool (x == y)
  | .ult, x, y => BitVec.ofBool (x.ult y)
  | .ule, x, y => BitVec.ofBool (x.ule y)
  | .slt, x, y => BitVec.ofBool (x.slt y)
  | .sle, x, y => BitVec.ofBool (x.sle y)
  | .sel, x, y => BitVec.ofBool (x.getLsbD y.toNat)

/-- `eval` shifts left as `BitVec` does. -/
theorem eval_shl {n m : Nat} (x : BitVec n) (y : BitVec m) :
    eval .shl x y = x <<< y.toNat := by
  simp only [eval]
  split
  · rfl
  · rw [BitVec.shiftLeft_eq_zero (by omega)]
    rfl

/-- The operator's mnemonic. -/
def name {σ₁ σ₂ τ : Ty} : Binop σ₁ σ₂ τ → String
  | .and => "and"
  | .or => "or"
  | .xor => "xor"
  | .add => "add"
  | .sub => "sub"
  | .mul => "mul"
  | .shl => "shl"
  | .lshr => "lshr"
  | .ashr => "ashr"
  | .concat => "concat"
  | .eq => "eq"
  | .ult => "ult"
  | .ule => "ule"
  | .slt => "slt"
  | .sle => "sle"
  | .sel => "sel"

end Binop

end Tuna
