-- SPDX-FileCopyrightText: © 2026 Austin Seipp
-- SPDX-License-Identifier: Apache-2.0

import T1k.Arith

/-!
# Stack code

The instructions selection writes (`Select.lean`): those of a stack
machine with an object stack and a word stack, whose operands are the top
entries, each taking one entry of its class; `lower` (`Reg.lean`) turns
them into the register code the VM runs (`docs/vm.md`). The analysis knows
their stacks' shape everywhere, which is what lets lowering give every
entry a slot. Signed operands (literals) are zigzag-encoded, as the
generator's dumps show them.
-/

namespace T1k.Gen

/-- The opcodes of stack code. Each takes its operands from the tops of the
stacks, deepest first, and leaves its results there, as the register
instruction it lowers to reads and writes slots (`docs/vm.md`). -/
inductive Opc
  | operm | wperm
  | const | lit
  | lget | lput | lref
  | fget | fput | fclr | ftest | eref | copy
  | xget | xput | xclr | xtest | xref | xview
  | aget | aput | aclr | atest | aref | alen | ainit | asub | acopy
  | new | amake | newin | makein | scat | tostr
  | ibin | iun | icmp | ishift | idivmod
  | wbin | wun | wcmp | wshift | wcount | wdivmod | mulx | mulhl
  | conv | eq | bool
  | jmp | jz | jnz | call | ret | tcase
  | typeof | subtype
  | print | println | fail | trap
  | readb | eof | writeb | yield | extern | writeeb | exit
  deriving DecidableEq, Repr, Inhabited, Hashable, Ord

namespace Opc

def all : List Opc :=
  [.operm, .wperm, .const, .lit, .lget, .lput, .lref,
   .fget, .fput, .fclr, .ftest, .eref, .copy,
   .xget, .xput, .xclr, .xtest, .xref, .xview,
   .aget, .aput, .aclr, .atest, .aref, .alen, .ainit, .asub, .acopy,
   .new, .amake, .newin, .makein, .scat, .tostr,
   .ibin, .iun, .icmp, .ishift, .idivmod,
   .wbin, .wun, .wcmp, .wshift, .wcount, .wdivmod, .mulx, .mulhl,
   .conv, .eq, .bool,
   .jmp, .jz, .jnz, .call, .ret, .tcase,
   .typeof, .subtype,
   .print, .println, .fail, .trap,
   .readb, .eof, .writeb, .yield, .extern, .writeeb, .exit]

/-- The position of an opcode in `all`, which orders them. -/
def rank (o : Opc) : Nat := (all.findIdx? (· == o)).getD all.length

/-- The suffix of its `T1K_OP_` macro. -/
def name (o : Opc) : String := ((reprStr o).splitOn ".").getLast!.toUpper

end Opc

/-! Operand codes of the arithmetic opcodes, by constructor order. -/

def _root_.T1k.Arith.Bin.code : Arith.Bin → Nat
  | .add => 0 | .sub => 1 | .mul => 2 | .div => 3 | .mod => 4 | .band => 5
  | .bor => 6 | .bxor => 7 | .eqv => 8 | .min => 9 | .max => 10

def _root_.T1k.Arith.Un.code : Arith.Un → Nat
  | .neg => 0 | .inc => 1 | .dec => 2 | .bnot => 3

def _root_.T1k.Arith.Cmp.code : Arith.Cmp → Nat
  | .lt => 0 | .le => 1 | .gt => 2 | .ge => 3

def _root_.T1k.Arith.Shift.code : Arith.Shift → Nat
  | .shl => 0 | .shr => 1 | .rotl => 2 | .rotr => 3

def _root_.T1k.Arith.Count.code : Arith.Count → Nat
  | .popcount => 0 | .clz => 1 | .ctz => 2

/-- Signed to unsigned: 0, -1, 1, -2, 2, ... become 0, 1, 2, 3, 4, ... -/
def zigzag (n : Int) : Nat :=
  if n ≥ 0 then 2 * n.toNat else 2 * (-n).toNat - 1

def unzigzag (n : Nat) : Int :=
  if n % 2 == 0 then (n / 2 : Nat) else -(((n + 1) / 2 : Nat) : Int)

/-- An instruction, with jump targets still symbolic. -/
inductive Instr
  /-- An opcode with unsigned operands. -/
  | op (o : Opc) (args : List Nat)
  /-- `jmp`, `jz` or `jnz` to a label. -/
  | jump (o : Opc) (target : Nat)
  /-- `tcase`: on the type index of the object at `depth` on the object
  stack, jump to the label of its case. -/
  | tcase (depth : Nat) (cases : List (Nat × Nat))
  /-- A position that jumps name; it encodes to nothing. -/
  | label (l : Nat)
  /-- What the next instruction reads, which may be an uninitialized
  reference: the VM names it in the message (`field def::v`). It encodes
  to nothing; the C file lists it by offset. -/
  | note (what : String)
  deriving DecidableEq, Repr, Inhabited, Hashable

namespace Instr

def opc? : Instr → Option Opc
  | .op o _ | .jump o _ => some o
  | .tcase .. => some .tcase
  | .label _ | .note _ => none

end Instr

end T1k.Gen
