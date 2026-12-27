-- SPDX-FileCopyrightText: © 2026 Austin Seipp
-- SPDX-License-Identifier: Apache-2.0

import T1k.Literal

open T1k

def lit (w : String) (t : Target := {}) : Option (Option Value) :=
  (Literal.ofWord? t w).map (·.toOption)

-- Names are not constants.
#guard lit "dup" == none
#guard lit "->x" == none
#guard lit "-" == none
#guard lit "+x" == none
#guard lit "u8" == none
#guard lit "x1" == none

-- Booleans and numbers.
#guard lit "true" == some (some (.bool true))
#guard lit "42" == some (some (.int 42))
#guard lit "-42" == some (some (.int (-42)))
#guard lit "+7" == some (some (.int 7))
#guard lit "007" == some (some (.int 7))
#guard lit "0x1F" == some (some (.int 31))
#guard lit "-0XfF" == some (some (.int (-255)))
#guard lit "0b1011" == some (some (.int 11))
#guard lit "255u8" == some (some (Value.ofInt .u8 255))
#guard lit "0xffu8" == some (some (Value.ofInt .u8 255))
#guard lit "-128i8" == some (some (Value.ofInt .i8 (-128)))
#guard lit "0x7fffffffffffffffi64" == some (some (Value.ofInt .i64 0x7fffffffffffffff))
#guard lit "18446744073709551615u64" == some (some (Value.ofInt .u64 (-1)))

-- Malformed numbers and out-of-range values are errors, not names.
#guard lit "12abc" == some none
#guard lit "0x" == some none
#guard lit "0b12" == some none
#guard lit "256u8" == some none
#guard lit "-1u8" == some none
#guard lit "128i8" == some none
#guard lit "1U8" == some none
#guard lit "2147483648" == some none
#guard lit "-2147483648" == some (some (.int (-2147483648)))
-- The range of std::int is the target's.
#guard lit "2147483648" { intBits := 64 } == some (some (.int 2147483648))
#guard lit "40000" { intBits := 16 } == some none

-- Character constants are u8.
#guard (Literal.ofToken? {} (.char 97)).map (·.toOption) == some (some (Value.ofInt .u8 97))
#guard (Literal.ofToken? {} (.punct '(')).isNone
