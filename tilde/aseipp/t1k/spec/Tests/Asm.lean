-- SPDX-FileCopyrightText: © 2026 Austin Seipp
-- SPDX-License-Identifier: Apache-2.0

import T1k.Gen.Asm
import T1k.Gen.Reg

open T1k Gen

-- What no program can observe. The encoding of instructions, literals and
-- jumps is tested through the C that t1k writes (tests/c/).

-- Opcode ranks, which number a program's opcodes in this order.
#guard Opc.all.length == 69 && (Opc.all.map Opc.rank) == List.range 69

-- The register VM's opcodes, likewise; each has a name of its own, which
-- its macro and function take.
#guard (RO.all.map RO.rank) == List.range RO.all.length
#guard (RO.all.map RO.name).eraseDups.length == RO.all.length

-- Packing: the opcode in the low byte, bytes A B C, a 16-bit D over B and
-- C, a 32-bit operand in a word of its own.
#guard RInstr.pack 7 [(1, 8), (2, 8), (3, 8)] == [0x03020107]
#guard RInstr.pack 7 [(5, 8), (0xBEEF, 16)] == [0xBEEF0507]
#guard RInstr.pack 7 [(1, 8), (2, 8), (0xDEADBEEF, 32)] == [0x00020107, 0xDEADBEEF]
