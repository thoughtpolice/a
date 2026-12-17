-- SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
-- SPDX-License-Identifier: Apache-2.0

module

public import Tuna.IR.Prims
public import Std.Tactic.BVDecide
-- Lets `#guard` run the library's code while this module elaborates.
meta import Tuna.IR.Prims
-- `bv_decide` checks its certificate with code it runs at elaboration time.
public meta import Std.Tactic.BVDecide.Reflect

/-!
# Primitive operators

Every operator on concrete values, including the edge cases (truncation,
sign bits, shifts and selections past the width), and a few theorems to
show that `simp`, `decide` and `bv_decide` see through evaluation.
-/

open Tuna

/-! ## Unary operators -/

#guard Unop.eval .not 0b1010#4 == 0b0101#4
#guard Unop.eval .not 0x00#8 == 0xFF#8

#guard Unop.eval (.zext 8) 0xA#4 == 0x0A#8
#guard Unop.eval (.zext 4) 0xAB#8 == 0xB#4

#guard Unop.eval (.sext 8) 0b1111#4 == 0xFF#8
#guard Unop.eval (.sext 8) 0b0111#4 == 0x07#8
#guard Unop.eval (.sext 2) 0b1101#4 == 0b01#2

#guard Unop.eval (.slice 4 4) 0xAB#8 == 0xA#4
#guard Unop.eval (.slice 0 4) 0xAB#8 == 0xB#4
#guard Unop.eval (.slice 6 4) 0xAB#8 == 0b0010#4

#guard Unop.eval (.repeat 3) 0b10#2 == 0b101010#6
#guard Unop.eval (.repeat 0) 0xF#4 == 0#0

#guard (Unop.not : Unop (.bits 2) _).name == "not"
#guard (Unop.repeat 2 : Unop (.bits 1) _).name == "repeat"

/-! ## Binary operators -/

#guard Binop.eval .and 0b1100#4 0b1010#4 == 0b1000#4
#guard Binop.eval .or 0b1100#4 0b1010#4 == 0b1110#4
#guard Binop.eval .xor 0b1100#4 0b1010#4 == 0b0110#4

#guard Binop.eval .add 3#8 4#8 == 7#8
#guard Binop.eval .add 0xFF#8 0x01#8 == 0x00#8
#guard Binop.eval .sub 7#8 4#8 == 3#8
#guard Binop.eval .sub 0x00#8 0x01#8 == 0xFF#8
#guard Binop.eval .mul 6#8 7#8 == 42#8
#guard Binop.eval .mul 0x10#8 0x11#8 == 0x10#8

#guard Binop.eval .shl 0b0011#4 2#3 == 0b1100#4
#guard Binop.eval .shl 0b0011#4 7#3 == 0#4
-- An amount of many bits shifts everything out, without shifting a `Nat`
-- by it, which could not be computed (`Binop.eval_shl`); so do the right
-- shifts and the bit test.
#guard Binop.eval .shl 0xFF#8 (BitVec.ofNat 200 (2 ^ 199)) == 0#8
#guard Binop.eval .shl 0xFF#8 (BitVec.ofNat 64 (2 ^ 40)) == 0#8
#guard Binop.eval .lshr 0xFF#8 (BitVec.ofNat 200 (2 ^ 199)) == 0#8
#guard Binop.eval .ashr 0x80#8 (BitVec.ofNat 200 (2 ^ 199)) == 0xFF#8
#guard Binop.eval .sel 0xFF#8 (BitVec.ofNat 200 (2 ^ 199)) == 0#1
#guard Binop.eval .lshr 0b1000#4 3#2 == 0b0001#4
#guard Binop.eval .lshr 0xF0#8 0xFF#8 == 0#8
#guard Binop.eval .ashr 0b1000#4 2#2 == 0b1110#4
#guard Binop.eval .ashr 0b0100#4 2#2 == 0b0001#4
#guard Binop.eval .ashr 0x80#8 0xFF#8 == 0xFF#8

#guard Binop.eval .concat 0xAB#8 0xCD#8 == 0xABCD#16
#guard Binop.eval .concat 0b1#1 0#0 == 1#1

#guard Binop.eval .eq 5#4 5#4 == 1#1
#guard Binop.eval .eq 5#4 6#4 == 0#1

-- 0x80 is -128 and 0xFF is -1 when signed.
#guard Binop.eval .ult 0x7F#8 0x80#8 == 1#1
#guard Binop.eval .slt 0x7F#8 0x80#8 == 0#1
#guard Binop.eval .ule 3#4 3#4 == 1#1
#guard Binop.eval .ule 4#4 3#4 == 0#1
#guard Binop.eval .slt 0xFF#8 0x01#8 == 1#1
#guard Binop.eval .slt 0x80#8 0xFF#8 == 1#1
#guard Binop.eval .sle 0xFF#8 0xFF#8 == 1#1
#guard Binop.eval .sle 0x01#8 0xFF#8 == 0#1

#guard Binop.eval .sel 0b0100#4 2#2 == 1#1
#guard Binop.eval .sel 0b0100#4 1#2 == 0#1
#guard Binop.eval .sel 0xFF#8 9#4 == 0#1

#guard (Binop.concat : Binop (.bits 1) (.bits 1) _).name == "concat"

/-! ## Theorems -/

theorem eval_add {n : Nat} (x y : BitVec n) : Binop.eval .add x y = x + y := rfl

theorem not_not {n : Nat} (x : BitVec n) : Unop.eval .not (Unop.eval .not x) = x := by
  simp [Unop.eval]

theorem add_comm' {n : Nat} (x y : BitVec n) : Binop.eval .add x y = Binop.eval .add y x := by
  simp [Binop.eval, BitVec.add_comm]

example : Binop.eval .mul 0x10#8 0x10#8 = 0#8 := by decide

/-- Slicing the low half of a concatenation gives the low operand back. -/
theorem slice_concat (x y : BitVec 8) :
    Unop.eval (.slice 0 8) (Binop.eval .concat x y) = y := by
  simp only [Unop.eval, Binop.eval]
  bv_decide

/-- Signed comparison is unsigned comparison with the sign bits flipped. -/
theorem slt_as_ult (x y : BitVec 8) :
    Binop.eval .slt x y = Binop.eval .ult (x ^^^ 0x80#8) (y ^^^ 0x80#8) := by
  simp only [Binop.eval]
  bv_decide
