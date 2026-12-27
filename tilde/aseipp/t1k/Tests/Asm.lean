-- SPDX-FileCopyrightText: © 2026 Austin Seipp
-- SPDX-License-Identifier: Apache-2.0

import T1k.Gen.Asm

open T1k Gen

-- Varints: 7-bit groups, most significant first.
#guard varint 0 == [0] && varint 127 == [127]
#guard varint 128 == [0x81, 0x00] && varint 300 == [0x82, 0x2c]
#guard varint (2 ^ 32 - 1) == [0x8f, 0xff, 0xff, 0xff, 0x7f]

-- Zigzag: small magnitudes stay small whatever their sign.
#guard [0, -1, 1, -2, 2].map zigzag == [0, 1, 2, 3, 4]
#guard ((List.range 41).map fun (i : Nat) => (i : Int) - 20).all fun n => unzigzag (zigzag n) == n

-- Opcode names and ranks.
#guard Opc.name .operm == "OPERM" && Opc.name .println == "PRINTLN"
#guard Opc.all.length == 67 && (Opc.all.map Opc.rank) == List.range 67

def num (o : Opc) : Nat := o.rank
def b (o : Opc) : UInt8 := (num o).toUInt8

-- Straight-line code.
#guard (assemble num #[.op .lit [4], .op .ret []]).toOption == some ⟨#[b .lit, 4, b .ret]⟩

-- A forward jump skips the two bytes of `lit 2`: displacement 2, zigzag 4.
#guard (assemble num #[.jump .jz 1, .op .lit [2], .label 1, .op .ret []]).toOption ==
  some ⟨#[b .jz, 4, b .lit, 2, b .ret]⟩

-- A backward jump to the start, from the end of a 4-byte loop: -4, zigzag 7.
#guard (assemble num #[.label 0, .op .lit [1], .jump .jmp 0]).toOption ==
  some ⟨#[b .lit, 1, b .jmp, 7]⟩

-- A forward jump over 140 bytes needs a two-byte displacement (zigzag 280).
#guard match assemble num (#[.jump .jmp 0] ++ Array.replicate 70 (.op .lit [5]) ++ #[.label 0]) with
  | .ok bytes => bytes.size == 143 && bytes.data.toList.take 3 == [b .jmp, 0x82, 0x18]
  | .error _ => false

-- Backward jumps at the boundary of one-byte displacements: after 62 bytes,
-- a two-byte jump ends at 64 (-64, zigzag 127, one byte); after 64 bytes it
-- would need -66 (zigzag 131, two bytes), so it grows to three bytes: -67.
#guard match assemble num (#[.label 0] ++ Array.replicate 31 (.op .lit [5]) ++ #[.jump .jmp 0]) with
  | .ok bytes => bytes.size == 64 && bytes.data.toList.drop 62 == [b .jmp, 127]
  | .error _ => false
#guard match assemble num (#[.label 0] ++ Array.replicate 32 (.op .lit [5]) ++ #[.jump .jmp 0]) with
  | .ok bytes => bytes.size == 67 && bytes.data.toList.drop 64 == [b .jmp, 0x81, 0x05]
  | .error _ => false

-- A type case: depth, count, then (type, displacement) pairs.
#guard (assemble num #[.tcase 0 [(3, 1), (5, 2)], .label 1, .op .ret [], .label 2, .op .ret []]).toOption ==
  some ⟨#[b .tcase, 0, 2, 3, 0, 5, 2, b .ret, b .ret]⟩
