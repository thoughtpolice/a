-- SPDX-FileCopyrightText: © 2026 Austin Seipp
-- SPDX-License-Identifier: Apache-2.0

import T1k.Gen.Asm

open T1k Gen

-- What no program can observe. The encoding of instructions, literals and
-- jumps is tested through the C that t1k writes (tests/c/).

-- Opcode ranks, which number a program's opcodes in this order.
#guard Opc.all.length == 67 && (Opc.all.map Opc.rank) == List.range 67
