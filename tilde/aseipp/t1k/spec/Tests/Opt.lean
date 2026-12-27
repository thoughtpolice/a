-- SPDX-FileCopyrightText: © 2026 Austin Seipp
-- SPDX-License-Identifier: Apache-2.0

import T1k.Gen.Opt

open T1k Gen

-- The passes over register code (Opt.lean), on code no selection writes:
-- what a program can observe of them is tested through tests/c/ and the
-- fuzzer, which compares the compiled program with the interpreter.

private def sg : Sigs := { call := fun _ => (1, 0, 1, 0), ext := fun _ => (0, 0, 0, 0), rets := (1, 1) }
private def mov (d s : Nat) : RInstr := .i .movr [.r d, .r s] (some 0)
private def ret : RInstr := .i .ret []

-- A move whose copy is read instead of it goes: the field load reads slot
-- 0, and the result is the function's.
#guard optimize sg #[mov 1 0, .i (.fget .x64) [.w 0, .r 1, .u8 8] (some 0), ret] 2 1 ==
  #[.i (.fget .x64) [.w 0, .r 0, .u8 8] (some 0), ret]

-- A copy no longer holds once its source is written.
#guard optimize sg #[mov 1 0, .i .kr [.r 0, .u16 3] (some 0),
    .i (.fget .x64) [.w 0, .r 1, .u8 8] (some 0), ret] 2 1 ==
  #[mov 1 0, .i .kr [.r 0, .u16 3] (some 0), .i (.fget .x64) [.w 0, .r 1, .u8 8] (some 0), ret]

-- A call's results and the slots from its window on are its callee's.
#guard optimize sg #[mov 2 0, .i .call [.r 2, .w 0, .u8 0, .fnAt 0] none, mov 0 2, ret] 3 1 ==
  #[mov 2 0, .i .call [.r 2, .w 0, .u8 0, .fnAt 0] none, mov 0 2, ret]

-- A branch over a jump is the jump, the other way.
private def pr : RInstr := .i .print [.w 0, .u8 9]
#guard optimize sg #[.i .jz [.w 0, .lab16 1], .i .jmp [.lab16 2], .label 1, mov 0 1, .label 2, pr, ret] 2 1 ==
  #[.i .jnz [.w 0, .lab16 2], .label 1, mov 0 1, .label 2, pr, ret]

-- A jump to a return is one.
#guard optimize sg #[.i .jz [.w 0, .lab16 1], .i .jmp [.lab16 2], .label 1, mov 0 1, .label 2, ret] 2 1 ==
  #[.i .jz [.w 0, .lab16 1], ret, .label 1, mov 0 1, .label 2, ret]

-- Values computed into a slot only to be moved to another are computed
-- there, on every path to the move.
private def kw (d : Nat) (v : Int) : RInstr := .i .kw [.w d, .s16 v] (some 0)
#guard optimize sg #[.i .jz [.w 1, .lab16 1], kw 2 1, .i .jmp [.lab16 2], .label 1, kw 2 2,
    .label 2, .i .movw [.w 0, .w 2] (some 0), ret] 1 3 ==
  #[.i .jz [.w 1, .lab16 1], kw 0 1, ret, .label 1, kw 0 2, .label 2, ret]

-- What a slot already holds is not computed again: an address, then what a
-- load read, while nothing writes memory.
private def fget (d o : Nat) : RInstr := .i (.fget .x64) [.w d, .r o, .u8 0] (some 0)
private def add (d a b : Nat) : RInstr := .i (.ibin 0) [.w d, .w a, .w b] (some 0)
#guard optimize sg #[.i .eref [.r 1, .r 0, .u8 8] (some 0), fget 0 1, .i .eref [.r 2, .r 0, .u8 8] (some 0),
    fget 1 2, add 0 0 1, ret] 3 2 ==
  #[.i .eref [.r 2, .r 0, .u8 8] (some 0), fget 0 2, add 0 0 0, ret]
#guard optimize sg #[fget 0 1, .i (.fput .b64) [.w 2, .r 1, .u8 0], fget 1 1, add 0 0 1, ret] 2 3 ==
  #[fget 0 1, .i (.fput .b64) [.w 2, .r 1, .u8 0], fget 1 1, add 0 0 1, ret]

-- Constants in slots become immediates: a multiplication, a division by a
-- power of two (a shift), a comparison with the constant first, turned
-- round, a compare-and-branch with 16 bits.
#guard optimize sg #[kw 1 2, .i (.ibin 2) [.w 0, .w 0, .w 1] (some 0), ret] 1 2 ==
  #[.i (.ibini 2) [.w 0, .w 0, .s8 2] (some 0), ret]
#guard optimize sg #[kw 1 8, .i (.ibin 3) [.w 0, .w 0, .w 1] (some 0), ret] 1 2 ==
  #[.i .idivp [.w 0, .w 0, .u8 3] (some 0), ret]
#guard optimize sg #[kw 1 5, .i (.icmp 0) [.w 0, .w 1, .w 2] (some 0), ret] 1 3 ==
  #[.i (.icmpi 2) [.w 0, .w 2, .s8 5] (some 0), ret]
#guard optimize sg #[kw 1 300, .i (.jcmp .lt) [.w 0, .w 1, .lab32 0], pr, .label 0, ret] 1 2 ==
  #[.i (.jcmpi .lt) [.w 0, .s16 300, .lab32 0], pr, .label 0, ret]

-- Inlining: the callee's slots move up to the call's, its return falls
-- out of its code, and its labels come after the caller's.
#guard (inlineCalls (fun _ => some { code := #[.i .jz [.w 0, .lab16 0], mov 0 1, .label 0, ret], nr := 2, nw := 1 })
    #[.i .call [.r 3, .w 2, .u8 0, .fnAt 5] none, .label 4, ret] 4 3) ==
  (#[.inl 5, .i .jz [.w 2, .lab16 5], mov 3 4, .label 5, .inlEnd, .label 6, .label 4, ret], 5, 3)

-- Not into a window past 256 slots.
#guard (inlineCalls (fun _ => some { code := #[ret], nr := 2, nw := 1 })
    #[.i .call [.r 255, .w 0, .u8 0, .fnAt 5] none, ret] 256 1).1.size == 2
