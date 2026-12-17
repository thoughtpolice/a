-- SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
-- SPDX-License-Identifier: Apache-2.0

module

public import Tuna.IR.Syntax

/-!
# Lemmas of the intermediate representation

What the proofs use about types, values, primitives and syntax
(`Tuna.IR.Types`, `Tuna.IR.Prims`, `Tuna.IR.Syntax`), which no definition
needs.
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

end Tuna
