-- SPDX-FileCopyrightText: © 2026 Austin Seipp
-- SPDX-License-Identifier: Apache-2.0

import T1k.Arith

/-!
# The VM's instructions and their encoding

The threaded VM (`docs/design.md`, section 6.2, and `docs/vm.md`) runs
bytecode: an opcode byte, then operands as unsigned 7-bit varints, most
significant group first, every group but the last with its high bit set
(the bootstrap's encoding). Signed operands (literals, jump displacements)
are zigzag-encoded first, so that small negative numbers stay short.

Opcode numbers are not fixed: a program defines `T1K_OP_name` for each
opcode it uses, numbered densely in the order of `Opc`, and the runtime
compiles only the cases whose macro is defined. Lean is thus the one source
of the numbering, and a program's VM holds only the instructions it needs.

Jumps are relative to the end of their instruction, which makes their
length depend on their displacement and the displacements on the lengths:
the assembler starts from the shortest encodings and lengthens them until
nothing moves.
-/

namespace T1k.Gen

/-- The opcodes, in the order that numbers them. `docs/vm.md` gives each
one's operands and stack effect. -/
inductive Opc
  | operm | wperm
  | const | lit | lit2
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
  [.operm, .wperm, .const, .lit, .lit2, .lget, .lput, .lref,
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

/-- The varint encoding of a number. -/
def varint (n : Nat) : List UInt8 :=
  go (n / 128) [(n % 128).toUInt8] (n + 1)
where
  /-- Prepends the higher groups; `fuel` exceeds the number of groups. -/
  go : Nat → List UInt8 → Nat → List UInt8
    | 0, acc, _ => acc
    | _, acc, 0 => acc
    | m, acc, fuel + 1 => go (m / 128) ((m % 128 + 128).toUInt8 :: acc) fuel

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

/-- The bytes of an instruction ending at `endAt`, given the label offsets;
the opcode byte is given by `num`. -/
def encode (num : Opc → Nat) (labels : Nat → Nat) (endAt : Nat) : Instr → List UInt8
  | .op o args => (num o).toUInt8 :: args.flatMap varint
  | .jump o t => (num o).toUInt8 :: varint (zigzag ((labels t : Int) - endAt))
  | .tcase d cs =>
    (num .tcase).toUInt8 :: varint d ++ varint cs.length ++
      cs.flatMap fun (ty, t) => varint ty ++ varint (zigzag ((labels t : Int) - endAt))
  | .label _ | .note _ => []

end Instr

/-- Assembles a function, given the opcode numbering: each instruction
with its offset and bytes (labels have none), which the C file lists.
Lengths start at zero and are recomputed from the offsets they give until
they stop changing. Each displacement spans a fixed range of instructions,
so when no length shrinks, no displacement shrinks either, and lengths only
grow: the loop ends, with every encoding exactly as long as the room left
for it. -/
def assembleListing (num : Opc → Nat) (code : Array Instr) :
    Except String (Array (Instr × Nat × List UInt8)) := do
  let mut lens : Array Nat := code.map fun _ => 0
  for _ in [0:code.size * 10 + 2] do
    let starts := (lens.foldl (fun (acc, at_) l => (acc.push at_, at_ + l)) (#[], 0)).1
    let labels := labelMap code starts
    let lookup (l : Nat) : Nat := (labels.find? (·.1 == l)).map (·.2) |>.getD 0
    let enc (i : Nat) := code[i]!.encode num lookup (starts[i]! + lens[i]!)
    let new := (List.range code.size).toArray.map fun i => (enc i).length
    if new == lens then
      return (List.range code.size).toArray.map fun i => (code[i]!, starts[i]!, enc i)
    lens := new
  throw "assembly did not converge"
where
  labelMap (code : Array Instr) (starts : Array Nat) : Array (Nat × Nat) := Id.run do
    let mut m := #[]
    for i in [0:code.size] do
      if let .label l := code[i]! then m := m.push (l, starts[i]!)
    return m

/-- Assembles a function: its bytes. -/
def assemble (num : Opc → Nat) (code : Array Instr) : Except String ByteArray := do
  return ⟨((← assembleListing num code).toList.flatMap (·.2.2)).toArray⟩

end T1k.Gen
