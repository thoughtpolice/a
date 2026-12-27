-- SPDX-FileCopyrightText: © 2026 Austin Seipp
-- SPDX-License-Identifier: Apache-2.0

import T1k.Gen.Emit

open T1k Gen

-- Permutations compose: two drops are one, a dup then a drop is nothing.
#guard composePerm 1 [] 1 [] == (2, [])
#guard composePerm 1 [0, 0] 1 [] == (1, [0])
#guard mergePerms #[.op .operm [1, 2, 0, 0], .op .operm [1, 0]] == #[]
#guard mergePerms #[.op .operm [1, 0], .label 3, .op .operm [1, 0]] ==
  #[.op .operm [2, 0]]
-- A label a jump names keeps them apart; different stacks are not merged.
#guard mergePerms #[.op .operm [1, 0], .label 3, .op .operm [1, 0], .jump .jmp 3] ==
  #[.op .operm [1, 0], .label 3, .op .operm [1, 0], .jump .jmp 3]
#guard mergePerms #[.op .operm [1, 0], .op .wperm [1, 0]] ==
  #[.op .operm [1, 0], .op .wperm [1, 0]]
-- swap then swap is nothing; over then drop is nothing.
#guard composePerm 2 [1, 0] 2 [1, 0] == (2, [0, 1])
#guard composePerm 2 [0, 1, 0] 1 [] == (2, [0, 1])

-- String literals: escapes, no trigraphs, pieces when long.
#guard cString "a\"b\\c" == "\"a\\\"b\\\\c\""
#guard cString "??(" == "\"?\\?(\""
#guard cString "\n" == "\"\\012\""
#guard cString " " == "\" \""
#guard cStringPieces "abcdef" 4 == ["\"abcd\"", "\"ef\""]

-- Initializers: one line when they fit, packed leaves otherwise.
#guard (CInit.group [(some ".x", .leaf "1"), (some ".y", .leaf "2")]).render 0 0 ==
  "{ .x = 1, .y = 2 }"
#guard ((CInit.group ((List.range 40).map fun i => (none, .leaf (toString (i * 1000))))).render 0 0).startsWith
  "{\n\t0, 1000, 2000,"

-- The finished text: no trailing spaces or runs of blank lines.
#guard tidy "a  \n\n\n\nb\n\n" == "a\n\nb\n"
#guard Writer.stackEffect 2 [0, 1, 0] == "( a b -- a b a )"
#guard Writer.stackEffect 1 [] == "( a -- )"
