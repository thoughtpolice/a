-- SPDX-FileCopyrightText: © 2026 Austin Seipp
-- SPDX-License-Identifier: Apache-2.0

import T1k.Arith

open T1k Arith

def w (k : IntKind) (n : Int) : BitVec k.width := BitVec.ofInt k.width n

/-- A binary modular operation on integers, read back by signedness. -/
def b (k : IntKind) (op : Bin) (x y : Int) : Option Int :=
  (bin k op (w k x) (w k y)).toOption.map (toInt k)

def u (k : IntKind) (op : Un) (x : Int) : Int := toInt k (un k op (w k x))
def s (k : IntKind) (op : Shift) (x n : Int) : Option Int :=
  (shift k op (w k x) n).toOption.map (toInt k)

-- Wrap-around.
#guard b .u8 .add 200 100 == some 44
#guard b .i8 .add 127 1 == some (-128)
#guard b .u16 .sub 0 1 == some 65535
#guard b .i32 .mul 65536 65536 == some 0
#guard u .u8 .neg 1 == 255
#guard u .i8 .neg (-128) == -128
#guard u .u32 .dec 0 == 4294967295
#guard u .i16 .bnot 0 == -1

-- Division truncates; signed MIN / -1 wraps (bootstrap defect 12).
#guard b .i8 .div (-7) 2 == some (-3)
#guard b .i8 .mod (-7) 2 == some (-1)
#guard b .i8 .mod 7 (-2) == some 1
#guard b .i8 .div (-128) (-1) == some (-128)
#guard b .i8 .mod (-128) (-1) == some 0
#guard b .u8 .div 250 7 == some 35
#guard b .u64 .div 5 0 == none
#guard b .i32 .mod 5 0 == none

-- Bitwise, min and max honour signedness.
#guard b .u8 .band 0xF0 0x3C == some 0x30
#guard b .u8 .eqv 0xF0 0x3C == some 0x33
#guard b .i8 .min (-1) 1 == some (-1)
#guard b .u8 .min 255 1 == some 1

-- Comparisons.
#guard cmp .i8 .lt (w .i8 (-1)) (w .i8 0)
#guard !cmp .u8 .lt (w .u8 255) (w .u8 0)
#guard cmp .u64 .ge (w .u64 5) (w .u64 5)

-- Shifts: logical on unsigned, arithmetic on signed; large counts saturate.
#guard s .u8 .shl 1 7 == some 128
#guard s .u8 .shl 1 8 == some 0
#guard s .u8 .shr 128 7 == some 1
#guard s .i8 .shr (-128) 7 == some (-1)
#guard s .i8 .shr (-128) 100 == some (-1)
#guard s .i8 .shr 64 100 == some 0
#guard s .u8 .shl 1 (-1) == none
#guard s .u8 .rotl 0x81 1 == some 0x03
#guard s .u8 .rotr 0x81 1 == some 0xC0
#guard s .u8 .rotl 0x81 (-1) == some 0xC0
#guard s .u16 .rotl 0x1234 20 == some 0x2341

-- Bit counts.
#guard count .u8 .popcount (w .u8 0xF1) == 5
#guard count .u32 .clz (w .u32 1) == 31
#guard count .u32 .clz (w .u32 0) == 32
#guard count .u16 .ctz (w .u16 0x100) == 8
#guard count .i8 .clz (w .i8 (-1)) == 0

-- Widening and high multiplications.
#guard mulX .u8 (w .u8 200) (w .u8 200) == some (Value.ofInt .u16 40000)
#guard mulX .i8 (w .i8 (-128)) (w .i8 (-128)) == some (Value.ofInt .i16 16384)
#guard mulX .u64 (w .u64 2) (w .u64 3) == none
#guard toInt .u8 (mulH .u8 (w .u8 200) (w .u8 200)) == 156
#guard toInt .i8 (mulH .i8 (w .i8 (-128)) (w .i8 127)) == -64
#guard mulHL .i8 (w .i8 (-1)) (w .i8 1) == (Value.ofInt .i8 (-1), Value.ofInt .u8 255)
#guard toInt .u64 (mulH .u64 (w .u64 (-1)) (w .u64 (-1))) == 18446744073709551614
#guard toInt .i64 (mulH .i64 (w .i64 (-1)) (w .i64 (-1))) == 0

-- Conversions sign-extend signed sources, then reduce.
#guard conv .i8 .u16 (w .i8 (-1)) == Value.ofInt .u16 65535
#guard conv .u8 .i8 (w .u8 200) == Value.ofInt .i8 (-56)
#guard conv .i32 .i8 (w .i32 0x1234) == Value.ofInt .i8 0x34
#guard (toIntChecked .u32 {} (w .u32 0x80000000)).toOption == none
#guard (toIntChecked .u32 { intBits := 64 } (w .u32 0x80000000)).toOption == some 0x80000000
#guard (toIntChecked .i64 {} (w .i64 (-5))).toOption == some (-5)

-- std::int is checked against the target's range.
def t16 : Target := { intBits := 16 }
#guard (intBin {} .add 2147483647 1).toOption == none
#guard (intBin t16 .add 32767 1).toOption == none
#guard (intBin t16 .add 32766 1).toOption == some 32767
#guard (intBin {} .div (-2147483648) (-1)).toOption == none
#guard (intBin {} .div (-7) 2).toOption == some (-3)
#guard (intBin {} .mod (-7) 2).toOption == some (-1)
#guard (intBin {} .mod 1 0).toOption == none
#guard (intUn {} .neg (-2147483648)).toOption == none
-- Bitwise operations on int stay int-sized (bootstrap defect 11).
#guard (intBin t16 .bxor (-1) 0x00FF).toOption == some (-256)
#guard (intUn t16 .bnot 0).toOption == some (-1)
#guard (intShift t16 .shl 1 14).toOption == some 16384
#guard (intShift t16 .shl 1 15).toOption == none
#guard (intShift t16 .shl 0 1000).toOption == some 0
#guard (intShift t16 .shr (-5) 1).toOption == some (-3)
#guard (intShift t16 .shr (-5) 99).toOption == some (-1)
#guard (intShift t16 .shl 1 (-1)).toOption == none
