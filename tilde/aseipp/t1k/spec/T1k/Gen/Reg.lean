-- SPDX-FileCopyrightText: © 2026 Austin Seipp
-- SPDX-License-Identifier: Apache-2.0

import T1k.Gen.Asm
import T1k.Gen.Layout

/-!
# Register code

The VM runs register code (`docs/vm.md`): each function has a window of
object slots and a window of 64-bit word slots, and every instruction names
the slots it reads and writes, so that what a stack machine spends moving
values (locals pushed and popped, literals, permutations) costs nothing.
Instructions are 32-bit words, an opcode byte and operand bytes, with more
words for operands that do not fit; an opcode says the storage class it
works on, so that no instruction decides it at run time.

Selection (`Select.lean`) still writes stack code, whose shape the analysis
knows at every instruction; `lower` turns it into register code by running
it on a *virtual stack* of locations: an entry is a slot (a local, a
parameter, the entry's own canonical slot), or a constant. Locals and
literals are pushed as locations, permutations permute locations, and an
instruction reads its operands where they are and writes its result to the
canonical slot of the position it leaves it at, `s0 + depth`, above the
locals. Wherever control flow meets (jumps, labels) and before a call,
every entry is moved to its canonical slot first, so that all the paths
into a point agree on where each position lives.

A window: the locals of each class (`s0` slots), then the canonical slots
of the stack's positions, then scratch slots for moves that go round in a
circle. The parameters arrive in the first slots, the bottom of the
stack, where they are canonical when there are no locals; locals share
those slots, so that binding the parameters to them moves nothing, and an
entry still in a slot that something is about to write moves home first. A call's callee window starts at its first argument's slot, and the
callee returns its results in its first slots, so neither arguments nor
results are copied.
-/

namespace T1k.Gen

/-- How a value of a storage class is read from memory into a slot: its
width, zero- or sign-extended to 64 bits; or a reference. -/
inductive Ld
  | u8 | u16 | u32 | i8 | i16 | i32 | x64 | ref
  deriving DecidableEq, Repr, Inhabited, Hashable

namespace Ld

def ofSto (tg : Target) (s : Sto) : Ld :=
  match s.kind? tg with
  | none => .ref
  | some .u8 => .u8 | some .u16 => .u16 | some .u32 => .u32
  | some .i8 => .i8 | some .i16 => .i16 | some .i32 => .i32
  | some _ => .x64

def all : List Ld := [.u8, .u16, .u32, .i8, .i16, .i32, .x64, .ref]

def name : Ld → String
  | .u8 => "U8" | .u16 => "U16" | .u32 => "U32" | .i8 => "I8" | .i16 => "I16"
  | .i32 => "I32" | .x64 => "X64" | .ref => "REF"

end Ld

/-- How a slot is written to memory: its width, or a reference. -/
inductive Sw
  | b8 | b16 | b32 | b64 | ref
  deriving DecidableEq, Repr, Inhabited, Hashable

namespace Sw

def ofSto (tg : Target) (s : Sto) : Sw :=
  match s.kind? tg with
  | none => .ref
  | some k => match k.width with
    | 8 => .b8 | 16 => .b16 | 32 => .b32 | _ => .b64

def all : List Sw := [.b8, .b16, .b32, .b64, .ref]

def name : Sw → String
  | .b8 => "B8" | .b16 => "B16" | .b32 => "B32" | .b64 => "B64" | .ref => "REF"

end Sw

/-- The condition of a compare-and-branch: on words (signed, and unsigned
with `u`), or on references (`req`, `rne`). -/
inductive Cond
  | eq | ne | lt | le | gt | ge | ltu | leu | gtu | geu | req | rne
  deriving DecidableEq, Repr, Inhabited, Hashable

namespace Cond

def all : List Cond := [.eq, .ne, .lt, .le, .gt, .ge, .ltu, .leu, .gtu, .geu, .req, .rne]

def name : Cond → String
  | .eq => "EQ" | .ne => "NE" | .lt => "LT" | .le => "LE" | .gt => "GT" | .ge => "GE"
  | .ltu => "LTU" | .leu => "LEU" | .gtu => "GTU" | .geu => "GEU" | .req => "REQ" | .rne => "RNE"

/-- The condition that holds when this one does not. -/
def negate : Cond → Cond
  | .eq => .ne | .ne => .eq | .lt => .ge | .le => .gt | .gt => .le | .ge => .lt
  | .ltu => .geu | .leu => .gtu | .gtu => .leu | .geu => .ltu | .req => .rne | .rne => .req

/-- A comparison (`Cmp.code`: `<` `<=` `>` `>=`), signed or not. -/
def ofCmp (op : Nat) (signed : Bool) : Cond :=
  match op, signed with
  | 0, true => .lt | 1, true => .le | 2, true => .gt | _, true => .ge
  | 0, false => .ltu | 1, false => .leu | 2, false => .gtu | _, false => .geu

/-- Whether it compares words, which an immediate may stand for. -/
def onWords : Cond → Bool
  | .req | .rne => false
  | _ => true

/-- The condition with its operands the other way round. -/
def swap : Cond → Cond
  | .lt => .gt | .le => .ge | .gt => .lt | .ge => .le
  | .ltu => .gtu | .leu => .geu | .gtu => .ltu | .geu => .leu
  | c => c

end Cond

/-- The low `bits` bits of `v`, read as a signed number. -/
def signedBits (bits : Nat) (v : Int) : Int :=
  let r := v % (2 ^ bits : Int)
  if r ≥ 2 ^ (bits - 1) then r - 2 ^ bits else r

/-- The modular kinds, by `Sto.code`. -/
def kindOfCode (k : Nat) : IntKind :=
  (IntKind.all[k]?).getD .u8

/-- The register VM's opcodes. Operations ride along as their codes
(`Bin.code` and the like), kinds as `Sto.code`; `docs/vm.md` gives each
one's operands and effect. -/
inductive RO
  | movr | movw | kr | kw | kw32 | kw64 | lref
  | fget (l : Ld) | fput (s : Sw) | fclr | ftest | eref | erefl | copy
  | xget (l : Ld) | xput (s : Sw) | xclr | xtest | xref | xview
  | aget (l : Ld) | aput (s : Sw) | aclr | atest | aref | alen | ainit | asub | acopy
  | new | newk | amake | newin | makein | scat | tostr
  | ibin (op : Nat) | ibini (op : Nat) | iun (op : Nat) | icmp (op : Nat) | icmpi (op : Nat)
  | ishift (op : Nat) | idivmod | idivp | imodp
  | wbin (k : Nat) (op : Nat) | wun (k : Nat) (op : Nat) | wcmp (k : Nat) (op : Nat)
  | wshift (k : Nat) (op : Nat) | wcount | wdivmod | mulx | mulhl | conv
  | eqr | eqw | eqwi | bnot | bbin (op : Nat)
  | jmp | jz | jnz | jmpl | jzl | jnzl | jcmp (c : Cond) | jcmpi (c : Cond)
  | tcase | call | callf | ret | retf
  | typeof | subtype | print | println | fail | trap
  | readb | eof | writeb | writeeb | yield | extern | exit
  deriving DecidableEq, Repr, Inhabited, Hashable

namespace RO

private def binNames : List String :=
  ["ADD", "SUB", "MUL", "DIV", "MOD", "AND", "OR", "XOR", "EQV", "MIN", "MAX"]
private def unNames : List String := ["NEG", "INC", "DEC", "NOT"]
private def cmpNames : List String := ["LT", "LE", "GT", "GE"]
private def shiftNames : List String := ["SHL", "SHR", "ROTL", "ROTR"]
private def boolNames : List String := ["NOT", "AND", "OR", "XOR", "EQV"]
private def kindNames : List String := ["U8", "U16", "U32", "U64", "I8", "I16", "I32", "I64"]
private def at_ (l : List String) (i : Nat) : String := (l[i]?).getD s!"{i}"

/-- The suffix of its `T1K_OP_` macro, and of its function, lower-cased. -/
def name : RO → String
  | .movr => "MOVR" | .movw => "MOVW" | .kr => "KR" | .kw => "KW" | .kw32 => "KW32"
  | .kw64 => "KW64" | .lref => "LREF"
  | .fget l => s!"FGET_{l.name}" | .fput s => s!"FPUT_{s.name}" | .fclr => "FCLR"
  | .ftest => "FTEST" | .eref => "EREF" | .erefl => "EREFL" | .copy => "COPY"
  | .xget l => s!"XGET_{l.name}" | .xput s => s!"XPUT_{s.name}" | .xclr => "XCLR"
  | .xtest => "XTEST" | .xref => "XREF" | .xview => "XVIEW"
  | .aget l => s!"AGET_{l.name}" | .aput s => s!"APUT_{s.name}" | .aclr => "ACLR"
  | .atest => "ATEST" | .aref => "AREF" | .alen => "ALEN" | .ainit => "AINIT"
  | .asub => "ASUB" | .acopy => "ACOPY"
  | .new => "NEW" | .newk => "NEWK" | .amake => "AMAKE" | .newin => "NEWIN"
  | .makein => "MAKEIN" | .scat => "SCAT" | .tostr => "TOSTR"
  | .ibin op => s!"I{at_ binNames op}" | .ibini op => s!"I{at_ binNames op}I"
  | .iun op => s!"I{at_ unNames op}" | .icmp op => s!"I{at_ cmpNames op}"
  | .icmpi op => s!"I{at_ cmpNames op}I" | .ishift op => s!"I{at_ shiftNames op}"
  | .idivmod => "IDIVMOD" | .idivp => "IDIVP" | .imodp => "IMODP"
  | .wbin k op => s!"W{at_ binNames op}_{at_ kindNames k}"
  | .wun k op => s!"W{at_ unNames op}_{at_ kindNames k}"
  | .wcmp k op => s!"W{at_ cmpNames op}_{at_ kindNames k}"
  | .wshift k op => s!"W{at_ shiftNames op}_{at_ kindNames k}"
  | .wcount => "WCOUNT" | .wdivmod => "WDIVMOD" | .mulx => "MULX" | .mulhl => "MULHL"
  | .conv => "CONV"
  | .eqr => "EQR" | .eqw => "EQW" | .eqwi => "EQWI" | .bnot => "BNOT"
  | .bbin op => s!"B{at_ boolNames op}"
  | .jmp => "JMP" | .jz => "JZ" | .jnz => "JNZ" | .jmpl => "JMPL" | .jzl => "JZL"
  | .jnzl => "JNZL" | .jcmp c => s!"J{c.name}" | .jcmpi c => s!"J{c.name}I"
  | .tcase => "TCASE" | .call => "CALL" | .callf => "CALLF" | .ret => "RET" | .retf => "RETF"
  | .typeof => "TYPEOF" | .subtype => "SUBTYPE" | .print => "PRINT" | .println => "PRINTLN"
  | .fail => "FAIL" | .trap => "TRAP"
  | .readb => "READB" | .eof => "EOF" | .writeb => "WRITEB" | .writeeb => "WRITEEB"
  | .yield => "YIELD" | .extern => "EXTERN" | .exit => "EXIT"

private def kinds : List Nat := List.range 8

/-- Every opcode, in the order that numbers them. -/
def all : List RO :=
  [.movr, .movw, .kr, .kw, .kw32, .kw64, .lref] ++
  Ld.all.map .fget ++ Sw.all.map .fput ++ [.fclr, .ftest, .eref, .erefl, .copy] ++
  Ld.all.map .xget ++ Sw.all.map .xput ++ [.xclr, .xtest, .xref, .xview] ++
  Ld.all.map .aget ++ Sw.all.map .aput ++
  [.aclr, .atest, .aref, .alen, .ainit, .asub, .acopy,
   .new, .newk, .amake, .newin, .makein, .scat, .tostr] ++
  (List.range 11).map .ibin ++ (List.range 11).map .ibini ++ (List.range 4).map .iun ++
  (List.range 4).map .icmp ++ (List.range 4).map .icmpi ++ (List.range 2).map .ishift ++
  [.idivmod, .idivp, .imodp] ++
  kinds.flatMap (fun k => (List.range 11).map (.wbin k)) ++
  kinds.flatMap (fun k => (List.range 4).map (.wun k)) ++
  kinds.flatMap (fun k => (List.range 4).map (.wcmp k)) ++
  kinds.flatMap (fun k => (List.range 4).map (.wshift k)) ++
  [.wcount, .wdivmod, .mulx, .mulhl, .conv, .eqr, .eqw, .eqwi, .bnot] ++
  (List.range 4).map (fun i => .bbin (i + 1)) ++
  [.jmp, .jz, .jnz, .jmpl, .jzl, .jnzl] ++ Cond.all.map .jcmp ++
  (Cond.all.filter Cond.onWords).map .jcmpi ++
  [.tcase, .call, .callf, .ret, .retf, .typeof, .subtype, .print, .println, .fail, .trap,
   .readb, .eof, .writeb, .writeeb, .yield, .extern, .exit]

/-- The position of an opcode in `all`, which orders them. -/
def rank (o : RO) : Nat := (all.findIdx? (· == o)).getD all.length

private def lower (names : List String) (i : Nat) : String := (at_ names i).toLower

/-- For an opcode of a family whose functions the runtime defines with a
macro (`T1K_DEF_FGET` and the like, in `vm.c`), the line of the program's
file that defines its function; the program's file has one for each such
opcode it uses, and only those are compiled. -/
def family? : RO → Option String
  | .fget l => if l == .ref then none else some s!"T1K_DEF_FGET({l.name.toLower})"
  | .fput s => if s == .ref then none else some s!"T1K_DEF_FPUT({s.name.toLower})"
  | .xget l => if l == .ref then none else some s!"T1K_DEF_XGET({l.name.toLower})"
  | .xput s => if s == .ref then none else some s!"T1K_DEF_XPUT({s.name.toLower})"
  | .aget l => if l == .ref then none else some s!"T1K_DEF_AGET({l.name.toLower})"
  | .aput s => if s == .ref then none else some s!"T1K_DEF_APUT({s.name.toLower})"
  | .ibin op => some s!"T1K_DEF_IBIN({lower binNames op})"
  | .ibini op => some s!"T1K_DEF_IBINI({lower binNames op})"
  | .iun op => some s!"T1K_DEF_IUN({lower unNames op})"
  | .icmp op => some s!"T1K_DEF_ICMP({lower cmpNames op})"
  | .icmpi op => some s!"T1K_DEF_ICMPI({lower cmpNames op})"
  | .ishift op => some s!"T1K_DEF_ISHIFT({lower shiftNames op})"
  | .wbin k op => some s!"T1K_DEF_WBIN({lower binNames op}, {lower kindNames k})"
  | .wun k op => some s!"T1K_DEF_WUN({lower unNames op}, {lower kindNames k})"
  | .wcmp k op => some s!"T1K_DEF_WCMP({lower cmpNames op}, {lower kindNames k})"
  | .wshift k op => some s!"T1K_DEF_WSHIFT({lower shiftNames op}, {lower kindNames k})"
  | .bbin op => some s!"T1K_DEF_BBIN({lower boolNames op})"
  | .jcmp c => if c.onWords then some s!"T1K_DEF_JCMP({c.name.toLower})" else none
  | .jcmpi c => some s!"T1K_DEF_JCMPI({c.name.toLower})"
  | _ => none

/-- A jump's long form, with a 32-bit displacement. -/
def long? : RO → Option RO
  | .jmp => some .jmpl | .jz => some .jzl | .jnz => some .jnzl
  | _ => none

end RO

/-- An operand of an instruction: a slot (8 bits: of the object window,
`r`, or the word window, `w`), a scratch slot that `lower` places after
the window's canonical slots, an immediate of 8, 16 or 32 bits, a jump
displacement to a label, or where a function's code starts (32 bits,
known once every function is assembled). -/
inductive Fld
  | r (n : Nat) | w (n : Nat) | rs (k : Nat) | ws (k : Nat)
  | u8 (v : Nat) | s8 (v : Int) | u16 (v : Nat) | s16 (v : Int) | u32 (v : Nat) | s32 (v : Int)
  | lab16 (l : Nat) | lab32 (l : Nat) | fnAt (f : Nat)
  deriving DecidableEq, Repr, Inhabited, Hashable

namespace Fld

def width : Fld → Nat
  | .r _ | .w _ | .rs _ | .ws _ | .u8 _ | .s8 _ => 8
  | .u16 _ | .s16 _ | .lab16 _ => 16
  | .u32 _ | .s32 _ | .lab32 _ | .fnAt _ => 32

/-- The low bits of a value, as an unsigned number of `bits` bits. -/
def bitsOf (bits : Nat) (v : Int) : Nat := (v % (2 ^ bits : Int)).toNat

def fits (bits : Nat) (v : Int) : Bool := -(2 ^ (bits - 1) : Int) ≤ v && v < (2 ^ (bits - 1) : Int)

end Fld

/-- An instruction of register code, jump targets still labels. `dst`
says which operand is the slot it writes, when it writes one (lowering may
point it at another slot). -/
inductive RInstr
  | i (o : RO) (fs : List Fld) (dst : Option Nat := none)
  /-- `tcase`: on the type of the object in slot `slot`, jump to the label
  of its case, by type index. -/
  | tcase (slot : Nat) (cases : List (Nat × Nat))
  | label (l : Nat)
  | note (what : String)
  /-- Where the code of a function inlined here (`inlineCalls`) starts, and
  where it ends: what an error in between names (`docs/vm.md`). -/
  | inl (f : Nat)
  | inlEnd
  deriving DecidableEq, Repr, Inhabited, Hashable

namespace RInstr

def op? : RInstr → Option RO
  | .i o _ _ => some o
  | .tcase .. => some .tcase
  | _ => none

/-- Packs an opcode and operands into words: the opcode in the low byte of
the first, then each operand at the next offset aligned to its size (8-bit
operands bytes 1 to 3, a 16-bit one bytes 2 and 3), in the word if it
fits, else at the start of the next, and a 32-bit one a word of its own. -/
def pack (op : Nat) (vals : List (Nat × Nat)) : List UInt32 := Id.run do
  let mut words : Array UInt32 := #[]
  let mut cur : Nat := op % 256
  let mut pos := 1
  for (v, wd) in vals do
    let bytes := wd / 8
    if bytes == 2 && pos % 2 == 1 then pos := pos + 1
    if pos + bytes > 4 then
      words := words.push cur.toUInt32
      cur := 0
      pos := 0
    cur := cur + (v % 2 ^ wd) * 2 ^ (8 * pos)
    pos := pos + bytes
  return (words.push cur.toUInt32).toList

/-- An operand's value, given label offsets, where the instruction ends
and where functions start; scratch slots must be gone. -/
def fldVal (labels : Nat → Nat) (fnOff : Nat → Nat) (endAt : Nat) : Fld → Nat
  | .r n | .w n | .u8 n | .u16 n | .u32 n => n
  | .rs k | .ws k => k
  | .s8 v => Fld.bitsOf 8 v
  | .s16 v => Fld.bitsOf 16 v
  | .s32 v => Fld.bitsOf 32 v
  | .lab16 l => Fld.bitsOf 16 ((labels l : Int) - endAt)
  | .lab32 l => Fld.bitsOf 32 ((labels l : Int) - endAt)
  | .fnAt f => fnOff f

/-- The words of an instruction, which starts at `at_` and is `len` words
long, given the opcode numbering, the label offsets and where functions
start. -/
def encode (num : RO → Nat) (labels : Nat → Nat) (fnOff : Nat → Nat) (at_ len : Nat) :
    RInstr → List UInt32
  | .i o fs _ => pack (num o) (fs.map fun f => (fldVal labels fnOff (at_ + len) f, f.width))
  | .tcase slot cs =>
    pack (num .tcase) ([(slot, 8), (cs.length, 16)] ++
      cs.flatMap fun (ty, l) => [(ty, 32), (Fld.bitsOf 32 ((labels l : Int) - (at_ + len)), 32)])
  | .label _ | .note _ | .inl _ | .inlEnd => []

/-- How many words it takes: fixed by its opcode and operands. -/
def length (ins : RInstr) : Nat := (ins.encode (fun _ => 0) (fun _ => 0) (fun _ => 0) 0 0).length

end RInstr

/-- Assembles a function: each instruction with its offset in words and its
words (labels and notes have none). Jumps start short (a 16-bit
displacement) and become long where theirs does not fit, until none does:
lengths only grow, so the loop ends. -/
def assembleR (num : RO → Nat) (code0 : Array RInstr) (fnOff : Nat → Nat := fun _ => 0) :
    Except String (Array (RInstr × Nat × List UInt32)) := do
  let mut code := code0
  for _ in [0:code0.size + 2] do
    let lens := code.map RInstr.length
    let starts := (lens.foldl (fun (acc, at_) l => (acc.push at_, at_ + l)) (#[], 0)).1
    let labels : Array (Nat × Nat) := Id.run do
      let mut m := #[]
      for i in [0:code.size] do
        if let .label l := code[i]! then m := m.push (l, starts[i]!)
      return m
    let lookup (l : Nat) : Nat := (labels.find? (·.1 == l)).map (·.2) |>.getD 0
    let mut grew := false
    let mut next := code
    for i in [0:code.size] do
      if let .i o [.w a, .lab16 l] d := code[i]! then
        if let some lo := o.long? then
          unless Fld.fits 16 ((lookup l : Int) - (starts[i]! + lens[i]!)) do
            next := next.set! i (.i lo [.w a, .lab32 l] d); grew := true
      if let .i o [.lab16 l] d := code[i]! then
        if let some lo := o.long? then
          unless Fld.fits 16 ((lookup l : Int) - (starts[i]! + lens[i]!)) do
            next := next.set! i (.i lo [.lab32 l] d); grew := true
    if !grew then
      return (List.range code.size).toArray.map fun i =>
        (code[i]!, starts[i]!, code[i]!.encode num lookup fnOff starts[i]! lens[i]!)
    code := next
  throw "assembly did not converge"

/-! ## Lowering stack code -/

/-- Where a value on the virtual stack is: a slot of its class's window, a
scratch slot, or a constant (a word, or an object constant by index). -/
inductive Loc
  | slot (n : Nat) | scr (k : Nat) | kw (v : Int) | kr (c : Nat)
  deriving DecidableEq, Repr, Inhabited

/-- What lowering knows of the function and the program. -/
structure LowerIn where
  tg : Target
  /-- The first canonical slot of each class: the locals' below. -/
  s0r : Nat
  s0w : Nat
  /-- Parameters of each class, in the first slots. -/
  npr : Nat
  npw : Nat
  /-- A compiled function's parameters and results: objects, words, objects,
  words. -/
  sig : Nat → Nat × Nat × Nat × Nat
  /-- Whether a compiled function has a frame of bytes; and whether this
  one does, which returns with `RETF` then. -/
  frame : Nat → Bool
  framed : Bool := false
  /-- An extern's parameters and results, objects (`true`) or words. -/
  ext : Nat → List Bool × List Bool
  /-- The labels that jumps name. -/
  targets : List Nat
  /-- The depths of each class the analysis found at a label, where it
  knows them; and the results the function returns, if it returns. A path
  that reaches a label or a return in another shape cannot run (the
  analysis found it stops before, as an index into an empty array does). -/
  expect : Nat → Option (Nat × Nat)
  rets : Option (Nat × Nat)

structure LState where
  r : Array Loc := #[]
  w : Array Loc := #[]
  out : Array RInstr := #[]
  maxR : Nat := 0
  maxW : Nat := 0
  scrR : Nat := 0
  scrW : Nat := 0
  /-- The depths of each class that jumps to a label left. -/
  depths : List (Nat × Nat × Nat) := []
  /-- Whether the code here cannot be reached by falling through. -/
  dead : Bool := false
  /-- The results the function returns, objects and words, once seen. -/
  results : Option (Nat × Nat) := none
  note : Option String := none

abbrev LowerM := ReaderT LowerIn (StateT LState (Except String))

namespace Lower

def canonR (i : Nat) : LowerM Nat := do return (← read).s0r + i
def canonW (i : Nat) : LowerM Nat := do return (← read).s0w + i

def canon (isR : Bool) (i : Nat) : LowerM Nat := if isR then canonR i else canonW i

def stack (isR : Bool) : LowerM (Array Loc) := do
  let s ← get
  return if isR then s.r else s.w

def setStack (isR : Bool) (a : Array Loc) : LowerM Unit := do
  if isR then
    modify fun s => { s with r := a, maxR := Nat.max s.maxR a.size }
  else
    modify fun s => { s with w := a, maxW := Nat.max s.maxW a.size }

def push (isR : Bool) (l : Loc) : LowerM Unit := do setStack isR ((← stack isR).push l)

def pop (isR : Bool) : LowerM Loc := do
  let a ← stack isR
  let some l := a.back? | throw "the virtual stack ran dry"
  setStack isR a.pop
  return l

def emit (ri : RInstr) : LowerM Unit := modify fun s => { s with out := s.out.push ri }

/-- The instruction an operation lowers to, after its note (`Instr.note`). -/
def emitMain (ri : RInstr) : LowerM Unit := do
  if let some n := (← get).note then
    emit (.note n)
    modify fun s => { s with note := none }
  emit ri

def useScratch (isR : Bool) (k : Nat) : LowerM Unit :=
  modify fun s => if isR then { s with scrR := Nat.max s.scrR (k + 1) }
    else { s with scrW := Nat.max s.scrW (k + 1) }

/-- The operand that reads a location: a slot or scratch slot. -/
def fld (isR : Bool) : Loc → LowerM Fld
  | .slot n => return if isR then .r n else .w n
  | .scr k => do useScratch isR k; return if isR then .rs k else .ws k
  | _ => throw "a constant where a slot was needed"

/-- A move of a location (a slot, scratch slot or constant) into a slot. -/
def emitMove (isR : Bool) (dst : Loc) (src : Loc) : LowerM Unit := do
  if dst == src then return
  let d ← fld isR dst
  match src with
  | .kw v =>
    if Fld.fits 16 v then emit (.i .kw [d, .s16 v] (some 0))
    else if Fld.fits 32 v then emit (.i .kw32 [d, .s32 v] (some 0))
    else emit (.i .kw64 [d, .u32 (Fld.bitsOf 32 v), .u32 (Fld.bitsOf 64 v / 2 ^ 32)] (some 0))
  | .kr c =>
    unless c < 65536 do throw "more than 65536 constants"
    emit (.i .kr [d, .u16 c] (some 0))
  | src => emit (.i (if isR then .movr else .movw) [d, ← fld isR src] (some 0))

/-- The moves of `pmove` still to make. -/
partial def pmoveGo (isR : Bool) (pend : List (Nat × Loc)) : LowerM Unit := do
  if pend.isEmpty then return
  let free := pend.find? fun (d, _) => !(pend.any fun (_, s) => s == .slot d)
  match free with
  | some m =>
    emitMove isR (.slot m.1) m.2
    pmoveGo isR (pend.erase m)
  | none =>
    -- Every destination is still a source: a cycle of slot moves.
    let (_, s) := pend.head!
    emitMove isR (.scr 0) s
    pmoveGo isR (pend.map fun (d, s') => (d, if s' == s then .scr 0 else s'))

/-- Moves locations into slots all at once: no move reads a slot an
earlier one wrote; moves that go round in a circle set one source aside in
the first scratch slot. -/
def pmove (isR : Bool) (moves : List (Nat × Loc)) : LowerM Unit :=
  pmoveGo isR (moves.filter fun (d, s) => s != .slot d)

/-- Moves every entry of both stacks to its canonical slot. -/
def flushAll : LowerM Unit := do
  for isR in [true, false] do
    let a ← stack isR
    let mut moves := #[]
    for i in [0:a.size] do
      moves := moves.push (← canon isR i, a[i]!)
    pmove isR moves.toList
    let mut b := #[]
    for i in [0:a.size] do
      b := b.push (.slot (← canon isR i))
    setStack isR b

/-- Whether an entry below position `below` of a stack is at one of the
slots. -/
def occupied (isR : Bool) (below : Nat) (slots : List Nat) : LowerM Bool := do
  let a ← stack isR
  return (a.toList.take below).any fun
    | .slot n => slots.contains n
    | .scr _ => true
    | _ => false

/-- Lowers an operation that takes `kr` objects and `kw` words (deepest
first) and leaves `mr` objects and `mw` words, at canonical slots. A
constant operand stays one where `imm` (class, index) allows it; any other is
first moved to its position's canonical slot. If an entry below the
operands lives in a slot the operation writes, every entry is moved to its
canonical slot first. `mk` makes the instruction from the operands'
locations and the results' slots. -/
def op (kr kw mr mw : Nat) (imm : Bool → Nat → Loc → Bool)
    (mk : Array Loc → Array Loc → Array Nat → Array Nat → LowerM RInstr) : LowerM Unit := do
  let dr := (← get).r.size
  let dw := (← get).w.size
  unless kr ≤ dr && kw ≤ dw do throw "an instruction takes more than the stack holds"
  let p0r := dr - kr
  let p0w := dw - kw
  let resR ← (List.range mr).mapM fun j => canonR (p0r + j)
  let resW ← (List.range mw).mapM fun j => canonW (p0w + j)
  let constOps (isR : Bool) (p0 k : Nat) : LowerM (List Nat) := do
    let a ← stack isR
    let mut out := []
    for j in [0:k] do
      match a[p0 + j]! with
      | l@(.kw _) | l@(.kr _) => unless imm isR j l do out := (← canon isR (p0 + j)) :: out
      | _ => pure ()
    return out
  let mR ← constOps true p0r kr
  let mW ← constOps false p0w kw
  -- A constant goes to its canonical slot only if no other entry, an
  -- operand included, is there.
  let held (isR : Bool) (slots : List Nat) : LowerM Bool := do
    return (← stack isR).toList.any fun
      | .slot n => slots.contains n
      | .scr _ => true
      | _ => false
  if (← occupied true p0r resR) || (← occupied false p0w resW)
      || (← held true mR) || (← held false mW) then flushAll
  -- Constants an immediate cannot stand for, into their canonical slots.
  for isR in [true, false] do
    let (p0, k) := if isR then (p0r, kr) else (p0w, kw)
    let a ← stack isR
    let mut b := a
    for j in [0:k] do
      match a[p0 + j]! with
      | l@(.kw _) | l@(.kr _) =>
        unless imm isR j l do
          let c ← canon isR (p0 + j)
          emitMove isR (.slot c) l
          b := b.set! (p0 + j) (.slot c)
      | _ => pure ()
    setStack isR b
  let a ← stack true
  let b ← stack false
  let opsR := a.extract p0r dr
  let opsW := b.extract p0w dw
  setStack true (a.extract 0 p0r)
  setStack false (b.extract 0 p0w)
  emitMain (← mk opsR opsW resR.toArray resW.toArray)
  for c in resR do push true (.slot c)
  for c in resW do push false (.slot c)

def noImm : Bool → Nat → Loc → Bool := fun _ _ _ => false

def fr (n : Nat) : Fld := .r n
def fw (n : Nat) : Fld := .w n

/-- An operand location as a field of its class. -/
def opR (a : Array Loc) (i : Nat) : LowerM Fld := fld true a[i]!
def opW (a : Array Loc) (i : Nat) : LowerM Fld := fld false a[i]!

/-- Assigns the top entry to a local's slot. -/
def assign (isR : Bool) (slot : Nat) : LowerM Unit := do
  let a ← stack isR
  let some top := a.back? | throw "the virtual stack ran dry"
  if top == .slot slot then
    discard <| pop isR
    return
  -- Entries below that are the local's old value move out of its way.
  if ← occupied isR (a.size - 1) [slot] then flushAll
  let a ← stack isR
  let top := a.back!
  setStack isR a.pop
  -- The instruction that just computed the value writes the local instead,
  -- if nothing else reads its slot.
  let ctx ← read
  let s0 := if isR then ctx.s0r else ctx.s0w
  match (← get).out.back?, top with
  | some (.i o fs (some k)), .slot t =>
    let mine := match fs[k]? with
      | some (.r n) => isR && n == t
      | some (.w n) => !isR && n == t
      | _ => false
    let aliased := (← stack isR).any (· == .slot t)
    if mine && t ≥ s0 && !aliased then
      let fs' := fs.set k (if isR then .r slot else .w slot)
      modify fun s => { s with out := s.out.pop.push (.i o fs' (some k)) }
      return
    emitMove isR (.slot slot) top
  | _, _ => emitMove isR (.slot slot) top

/-- The depths a label's paths meet with: the analysis's, or what the
first jump to it left. -/
def labelDepths (l : Nat) : LowerM (Option (Nat × Nat)) := do
  if let some d := (← read).expect l then return some d
  return ((← get).depths.find? (·.1 == l)).map fun (_, dr, dw) => (dr, dw)

/-- Records the depths at a jump's target, or checks them. -/
def noteDepths (l : Nat) : LowerM Unit := do
  let s ← get
  match ← labelDepths l with
  | some (dr, dw) =>
    unless dr == s.r.size && dw == s.w.size do
      throw s!"paths into label {l} disagree on the stacks' depths"
  | none => modify fun s => { s with depths := (l, s.r.size, s.w.size) :: s.depths }

/-- The condition a branch on a word slot tests, folded into the
instructions that computed it: `bnot` flips the sense; a comparison whose
result only the branch reads becomes a compare-and-branch. Only a
temporary's instruction folds, one that wrote a canonical slot, which the
branch read last: a local's (below `s0`) is read again later. -/
def branchOn (cond : Loc) (ifTrue : Bool) (l : Nat) : LowerM Unit := do
  match cond with
  | .kw v =>
    -- A constant condition: a jump, or nothing.
    if (v != 0) == ifTrue then emit (.i .jmp [.lab16 l]) else pure ()
    return
  | _ => pure ()
  let s0 := (← read).s0w
  let mut c := cond
  let mut sense := ifTrue
  let mut done := false
  for _ in [0:4] do
    if done then break
    let live := ((← stack false).toList.any (· == c))
    match (← get).out.back?, c with
    | some (.i .bnot [.w d, .w s] _), .slot t =>
      if d == t && t ≥ s0 && !live then
        modify fun st => { st with out := st.out.pop }
        c := .slot s
        sense := !sense
      else done := true
    | _, _ => done := true
  let live := ((← stack false).toList.any (· == c))
  let fused : Option RInstr := match (← get).out.back?, c with
    | some (.i o fs _), .slot t =>
      if live || t < s0 then none else
      let cmp : Option (Cond × Bool) := match o with
        | .icmp op => some (Cond.ofCmp op true, false)
        | .icmpi op => some (Cond.ofCmp op true, true)
        | .wcmp k op => some (Cond.ofCmp op (kindOfCode k).signed, false)
        | .eqw => some (.eq, false)
        | .eqwi => some (.eq, true)
        | .eqr => some (.req, false)
        | _ => none
      match cmp, fs with
      | some (cc, isImm), (.w d) :: a :: b :: [] =>
        if d != t then none else
        let cc := if sense then cc else cc.negate
        let b := match b with
          | .s8 v => .s16 v
          | b => b
        some (.i (if isImm then .jcmpi cc else .jcmp cc) [a, b, .lab32 l])
      | _, _ => none
    | _, _ => none
  match fused with
  | some ri =>
    modify fun st => { st with out := st.out.pop }
    emit ri
  | none =>
    emit (.i (if sense then .jnz else .jz) [← fld false c, .lab16 l])

end Lower

open Lower

/-- The storage class of a code operand. -/
def stoOfCode (c : Nat) : Sto :=
  match c with
  | 8 => .bool | 9 => .int | 10 => .ref
  | k => .word (kindOfCode k)

/-- The range of the canonical values of a class (refs excluded). -/
def stoRange (tg : Target) : Sto → Int × Int
  | .bool => (0, 1)
  | .int => (-(2 ^ (tg.intBits - 1) : Int), 2 ^ (tg.intBits - 1) - 1)
  | .word k =>
    if k.signed then (-(2 ^ (k.width - 1) : Int), 2 ^ (k.width - 1) - 1)
    else (0, 2 ^ k.width - 1)
  | .ref => (0, 0)

/-- A value of a class in its canonical form in a word slot: wrapped to the
class's width, and extended. -/
def canonical (_tg : Target) (s : Sto) (v : Int) : Int :=
  match s with
  | .word k =>
    let m := v % (2 ^ k.width : Int)
    if k.signed && m ≥ 2 ^ (k.width - 1) then m - 2 ^ k.width else m
  | .bool => if v == 0 then 0 else 1
  | _ => v

/-- Lowers one stack instruction. -/
partial def lowerOne (ins : Instr) : LowerM Unit := do
  let tg := (← read).tg
  let s ← get
  -- Labels end dead code; jumps' targets meet in canonical slots.
  if let .label l := ins then
    if (← read).targets.contains l then
      let home (dr dw : Nat) : LowerM Unit := do
        let r ← (List.range dr).mapM fun i => do return Loc.slot (← canonR i)
        let w ← (List.range dw).mapM fun i => do return Loc.slot (← canonW i)
        modify fun s => { s with r := r.toArray, w := w.toArray, dead := false }
      if s.dead then
        match ← labelDepths l with
        | some (dr, dw) => home dr dw
        | none => return
      else
        match ← labelDepths l with
        | some (dr, dw) =>
          if dr == s.r.size && dw == s.w.size then flushAll
          else
            -- Falling into the label in another shape cannot happen.
            emitMain (.i .trap [])
            home dr dw
        | none =>
          flushAll
          noteDepths l
      emit (.label l)
    return
  if s.dead then return
  match ins with
  | .label _ => pure ()
  | .note what => modify fun s => { s with note := some what }
  | .jump .jmp l =>
    flushAll
    noteDepths l
    emit (.i .jmp [.lab16 l])
    modify fun s => { s with dead := true }
  | .jump o l =>
    -- A constant condition is decided here; any other stays on the stack
    -- while the rest moves home.
    let w ← stack false
    let c ← match w.back? with
      | some c@(.kw _) => do discard <| pop false; flushAll; pure c
      | _ => do flushAll; pop false
    noteDepths l
    branchOn c (o == .jnz) l
  | .tcase depth cases =>
    flushAll
    let a ← stack true
    unless depth < a.size do throw "tcase deeper than the stack"
    let slot ← canonR (a.size - 1 - depth)
    emitMain (.tcase slot cases)
    for (_, l) in cases do noteDepths l
    modify fun s => { s with dead := true }
  | .op o args =>
    let a (i : Nat) : Nat := (args[i]?).getD 0
    let cls (i : Nat) : Sto := stoOfCode (a i)
    let isRef (i : Nat) : Bool := a i == 10
    let ld (i : Nat) : Ld := Ld.ofSto tg (cls i)
    let sw (i : Nat) : Sw := Sw.ofSto tg (cls i)
    let res1 (isR : Bool) : Nat × Nat := if isR then (1, 0) else (0, 1)
    let dst (rr : Array Nat) (rw : Array Nat) : Fld :=
      if rr.size > 0 then .r rr[0]! else .w rw[0]!
    let val (isR : Bool) (ar aw : Array Loc) (ir iw : Nat) : LowerM Fld :=
      if isR then opR ar ir else opW aw iw
    match o with
    | .operm | .wperm =>
      let isR := o == .operm
      let n := a 0
      let st ← stack isR
      unless n ≤ st.size do throw "a permutation takes more than the stack holds"
      let top := st.extract (st.size - n) st.size
      let mut b := st.extract 0 (st.size - n)
      for p in args.drop 2 do b := b.push top[p]!
      setStack isR b
    | .const => push true (.kr (a 0))
    | .lit => push false (.kw (unzigzag (a 0)))
    | .lget => push (isRef 0) (.slot (a 1))
    | .lput => assign (isRef 0) (a 1)
    | .lref =>
      unless a 0 < 65536 do throw "a frame of more than 65536 bytes"
      op 0 0 1 0 noImm fun _ _ rr _ => return .i .lref [fr rr[0]!, .u16 (a 0)] (some 0)
    | .eref =>
      op 1 0 1 0 noImm fun ar _ rr _ => do
        if a 0 < 256 then return .i .eref [fr rr[0]!, ← opR ar 0, .u8 (a 0)] (some 0)
        else return .i .erefl [fr rr[0]!, ← opR ar 0, .u32 (a 0)] (some 0)
    | .fget | .fput | .fclr | .ftest =>
      -- Offsets past a byte: the part an embedded reference reaches first.
      let off := if o == .ftest then a 0 else a 1
      if off ≥ 256 then
        -- `fput` takes the object on top: the reference is the top object.
        lowerOne (.op .eref [off - off % 256])
        lowerOne (.op o (if o == .ftest then [off % 256] else [a 0, off % 256]))
      else
        match o with
        | .fget =>
          let (mr, mw) := res1 (isRef 0)
          op 1 0 mr mw noImm fun ar _ rr rw => do
            return .i (.fget (ld 0)) [dst rr rw, ← opR ar 0, .u8 off] (some 0)
        | .fput =>
          let (kr, kw) := if isRef 0 then (2, 0) else (1, 1)
          op kr kw 0 0 noImm fun ar aw _ _ => do
            let v ← val (isRef 0) ar aw 0 0
            return .i (.fput (sw 0)) [v, ← opR ar (kr - 1), .u8 off]
        | .fclr =>
          op 1 0 0 0 noImm fun ar _ _ _ => do
            return .i .fclr [← opR ar 0, .u8 off, .u8 (a 0)]
        | _ =>
          op 1 0 0 1 noImm fun ar _ _ rw => do
            return .i .ftest [fw rw[0]!, ← opR ar 0, .u8 off] (some 0)
    | .copy =>
      op 2 0 0 0 noImm fun ar _ _ _ => do
        return .i .copy [← opR ar 0, ← opR ar 1, .u32 (a 0)]
    | .xget =>
      let (mr, mw) := res1 (isRef 0)
      op 1 1 mr mw noImm fun ar aw rr rw => do
        return .i (.xget (ld 0)) [dst rr rw, ← opR ar 0, ← opW aw 0, .u32 (a 1), .u32 (a 2)] (some 0)
    | .xput =>
      let (kr, kw) := if isRef 0 then (2, 1) else (1, 2)
      op kr kw 0 0 noImm fun ar aw _ _ => do
        let v ← val (isRef 0) ar aw 0 0
        let obj ← opR ar (kr - 1)
        let idx ← opW aw (kw - 1)
        return .i (.xput (sw 0)) [v, obj, idx, .u32 (a 1), .u32 (a 2)]
    | .xclr =>
      op 1 1 0 0 noImm fun ar aw _ _ => do
        return .i .xclr [← opR ar 0, ← opW aw 0, .u8 (a 0), .u32 (a 1), .u32 (a 2)]
    | .xtest =>
      op 1 1 0 1 noImm fun ar aw _ rw => do
        return .i .xtest [fw rw[0]!, ← opR ar 0, ← opW aw 0, .u32 (a 1), .u32 (a 2), .u8 (a 0)] (some 0)
    | .xref =>
      op 1 1 1 0 noImm fun ar aw rr _ => do
        return .i .xref [fr rr[0]!, ← opR ar 0, ← opW aw 0, .u32 (a 1), .u32 (a 2), .u32 (a 0)] (some 0)
    | .xview =>
      op 2 0 0 0 noImm fun ar _ _ _ => do
        return .i .xview [← opR ar 0, ← opR ar 1, .u32 (a 1), .u32 (a 2)]
    | .aget =>
      let (mr, mw) := res1 (isRef 0)
      op 1 1 mr mw noImm fun ar aw rr rw => do
        return .i (.aget (ld 0)) [dst rr rw, ← opR ar 0, ← opW aw 0] (some 0)
    | .aput =>
      let (kr, kw) := if isRef 0 then (2, 1) else (1, 2)
      op kr kw 0 0 noImm fun ar aw _ _ => do
        let v ← val (isRef 0) ar aw 0 0
        return .i (.aput (sw 0)) [v, ← opR ar (kr - 1), ← opW aw (kw - 1)]
    | .aclr =>
      op 1 1 0 0 noImm fun ar aw _ _ => do
        return .i .aclr [← opR ar 0, ← opW aw 0, .u8 (a 0)]
    | .atest =>
      op 1 1 0 1 noImm fun ar aw _ rw => do
        return .i .atest [fw rw[0]!, ← opR ar 0, ← opW aw 0, .u8 (a 0)] (some 0)
    | .aref =>
      op 1 1 1 0 noImm fun ar aw rr _ => do
        return .i .aref [fr rr[0]!, ← opR ar 0, ← opW aw 0, .u32 (a 0)] (some 0)
    | .alen =>
      op 1 0 0 1 noImm fun ar _ _ rw => do return .i .alen [fw rw[0]!, ← opR ar 0] (some 0)
    | .ainit =>
      op 1 0 0 1 noImm fun ar _ _ rw => do return .i .ainit [fw rw[0]!, ← opR ar 0] (some 0)
    | .asub =>
      -- ( off len a b -- ): b becomes a view of a's elements.
      op 2 2 0 0 noImm fun ar aw _ _ => do
        return .i .asub [← opR ar 1, ← opR ar 0, ← opW aw 0, ← opW aw 1, .u32 (a 0)]
    | .acopy =>
      op 2 0 0 0 noImm fun ar _ _ _ => do
        return .i .acopy [← opR ar 1, ← opR ar 0, .u32 (a 0)]
    | .new =>
      let isConst : Bool → Nat → Loc → Bool := fun _ _ l => match l with
        | .kr c => c < 65536
        | _ => false
      op 1 0 1 0 isConst fun ar _ rr _ => do
        match ar[0]! with
        | .kr c => return .i .newk [fr rr[0]!, .u16 c] (some 0)
        | _ => return .i .new [fr rr[0]!, ← opR ar 0] (some 0)
    | .amake | .makein =>
      -- The array stays where it was: the result is the same object.
      let kr := if o == .amake then 1 else 2
      op kr 1 0 0 noImm fun ar aw _ _ => do
        if o == .amake then return .i .amake [← opR ar 0, ← opW aw 0]
        else return .i .makein [← opR ar 0, ← opW aw 0, ← opR ar 1]
      -- `op` consumed the array: put its location back, as the result.
      let out := (← get).out.back?
      match out with
      | some (.i _ (.r n :: _) _) => push true (.slot n)
      | _ => throw "amake without an array"
    | .newin =>
      op 2 0 1 0 noImm fun ar _ rr _ => do
        return .i .newin [fr rr[0]!, ← opR ar 0, ← opR ar 1] (some 0)
    | .scat =>
      op 2 0 1 0 noImm fun ar _ rr _ => do
        return .i .scat [fr rr[0]!, ← opR ar 0, ← opR ar 1] (some 0)
    | .tostr =>
      let (kr, kw) := res1 (isRef 0)
      op kr kw 1 0 noImm fun ar aw rr _ => do
        return .i .tostr [fr rr[0]!, ← val (isRef 0) ar aw 0 0, .u8 (a 0)] (some 0)
    | .ibin =>
      let k := a 0
      -- An immediate for + and - of a small constant.
      let immOk : Bool → Nat → Loc → Bool := fun _ j l => match l with
        | .kw v => j == 1 && (k == 0 || k == 1) && Fld.fits 8 v
        | _ => false
      op 0 2 0 1 immOk fun _ aw _ rw => do
        match aw[1]! with
        | .kw v => return .i (.ibini k) [fw rw[0]!, ← opW aw 0, .s8 v] (some 0)
        | _ => return .i (.ibin k) [fw rw[0]!, ← opW aw 0, ← opW aw 1] (some 0)
    | .iun =>
      op 0 1 0 1 noImm fun _ aw _ rw => do return .i (.iun (a 0)) [fw rw[0]!, ← opW aw 0] (some 0)
    | .icmp =>
      let immOk : Bool → Nat → Loc → Bool := fun _ j l => match l with
        | .kw v => j == 1 && Fld.fits 8 v
        | _ => false
      op 0 2 0 1 immOk fun _ aw _ rw => do
        match aw[1]! with
        | .kw v => return .i (.icmpi (a 0)) [fw rw[0]!, ← opW aw 0, .s8 v] (some 0)
        | _ => return .i (.icmp (a 0)) [fw rw[0]!, ← opW aw 0, ← opW aw 1] (some 0)
    | .ishift =>
      op 0 2 0 1 noImm fun _ aw _ rw => do
        return .i (.ishift (a 0)) [fw rw[0]!, ← opW aw 0, ← opW aw 1] (some 0)
    | .idivmod =>
      op 0 2 0 2 noImm fun _ aw _ rw => do return .i .idivmod [fw rw[0]!, ← opW aw 0, ← opW aw 1]
    | .wbin =>
      op 0 2 0 1 noImm fun _ aw _ rw => do
        return .i (.wbin (a 0) (a 1)) [fw rw[0]!, ← opW aw 0, ← opW aw 1] (some 0)
    | .wun =>
      op 0 1 0 1 noImm fun _ aw _ rw => do
        return .i (.wun (a 0) (a 1)) [fw rw[0]!, ← opW aw 0] (some 0)
    | .wcmp =>
      op 0 2 0 1 noImm fun _ aw _ rw => do
        return .i (.wcmp (a 0) (a 1)) [fw rw[0]!, ← opW aw 0, ← opW aw 1] (some 0)
    | .wshift =>
      op 0 2 0 1 noImm fun _ aw _ rw => do
        return .i (.wshift (a 0) (a 1)) [fw rw[0]!, ← opW aw 0, ← opW aw 1] (some 0)
    | .wcount =>
      op 0 1 0 1 noImm fun _ aw _ rw => do
        return .i .wcount [fw rw[0]!, ← opW aw 0, .u8 (a 0 * 4 + a 1)] (some 0)
    | .wdivmod =>
      op 0 2 0 2 noImm fun _ aw _ rw => do
        return .i .wdivmod [fw rw[0]!, ← opW aw 0, ← opW aw 1, .u8 (a 0)]
    | .mulx =>
      op 0 2 0 1 noImm fun _ aw _ rw => do
        return .i .mulx [fw rw[0]!, ← opW aw 0, ← opW aw 1, .u8 (a 0)] (some 0)
    | .mulhl =>
      op 0 2 0 2 noImm fun _ aw _ rw => do
        return .i .mulhl [fw rw[0]!, ← opW aw 0, ← opW aw 1, .u8 (a 0)]
    | .conv =>
      let src := stoOfCode (a 0)
      let dstS := stoOfCode (a 1)
      let (lo, hi) := stoRange tg src
      let (lo', hi') := stoRange tg dstS
      let top ← pop false
      if lo' ≤ lo && hi ≤ hi' then
        -- Every value of the source is one of the destination, as it is.
        push false top
      else
        match top with
        | .kw bits =>
          -- A word constant is its 64 bits; as a value of its class, a u64
          -- is unsigned.
          let v : Int := if src == .word .u64 then Fld.bitsOf 64 bits else bits
          if dstS != .int || (lo' ≤ v && v ≤ hi') then
            push false (.kw (signedBits 64 (canonical tg dstS v)))
          else
            push false top
            op 0 1 0 1 noImm fun _ aw _ rw => do
              return .i .conv [fw rw[0]!, ← opW aw 0, .u8 (a 0), .u8 (a 1)] (some 0)
        | _ =>
          push false top
          op 0 1 0 1 noImm fun _ aw _ rw => do
            return .i .conv [fw rw[0]!, ← opW aw 0, .u8 (a 0), .u8 (a 1)] (some 0)
    | .eq =>
      if isRef 0 then
        op 2 0 0 1 noImm fun ar _ _ rw => do
          return .i .eqr [fw rw[0]!, ← opR ar 0, ← opR ar 1] (some 0)
      else
        let immOk : Bool → Nat → Loc → Bool := fun _ j l => match l with
          | .kw v => j == 1 && Fld.fits 8 v
          | _ => false
        op 0 2 0 1 immOk fun _ aw _ rw => do
          match aw[1]! with
          | .kw v => return .i .eqwi [fw rw[0]!, ← opW aw 0, .s8 v] (some 0)
          | _ => return .i .eqw [fw rw[0]!, ← opW aw 0, ← opW aw 1] (some 0)
    | .bool =>
      if a 0 == 0 then
        op 0 1 0 1 noImm fun _ aw _ rw => do return .i .bnot [fw rw[0]!, ← opW aw 0] (some 0)
      else
        op 0 2 0 1 noImm fun _ aw _ rw => do
          return .i (.bbin (a 0)) [fw rw[0]!, ← opW aw 0, ← opW aw 1] (some 0)
    | .call =>
      let f := a 0
      let (npr, npw, nrr, nrw) := (← read).sig f
      let framed := if (← read).frame f then 1 else 0
      callLike npr npw nrr nrw fun br bw =>
        .i (if framed == 1 then .callf else .call) [fr br, fw bw, .u8 framed, .fnAt f]
    | .extern =>
      let (ps, rs) := (← read).ext (a 0)
      let npr := ps.countP id
      let npw := ps.length - npr
      let nrr := rs.countP id
      let nrw := rs.length - nrr
      callLike npr npw nrr nrw fun br bw => .i .extern [fr br, fw bw, .u32 (a 0)]
    | .ret =>
      -- The results go to the first slots, where the caller finds them.
      let r ← stack true
      let w ← stack false
      let soFar := (← get).results
      let want := match (← read).rets with
        | some d => some d
        | none => soFar
      match want with
      | some (rr, rw) =>
        unless rr == r.size && rw == w.size do
          -- Returning in another shape cannot happen.
          emitMain (.i .trap [])
          modify fun s => { s with dead := true }
          return
      | none => pure ()
      modify fun s => { s with results := some (r.size, w.size) }
      pmove true ((List.range r.size).map fun i => (i, r[i]!))
      pmove false ((List.range w.size).map fun i => (i, w[i]!))
      modify fun s => { s with r := #[], w := #[] }
      emitMain (.i (if (← read).framed then .retf else .ret) [])
      modify fun s => { s with dead := true }
    | .typeof =>
      op 1 0 1 0 noImm fun ar _ rr _ => do return .i .typeof [fr rr[0]!, ← opR ar 0] (some 0)
    | .subtype =>
      op 2 0 0 1 noImm fun ar _ _ rw => do
        return .i .subtype [fw rw[0]!, ← opR ar 0, ← opR ar 1] (some 0)
    | .print | .println =>
      let (kr, kw) := res1 (isRef 0)
      op kr kw 0 0 noImm fun ar aw _ _ => do
        return .i (if o == .print then .print else .println) [← val (isRef 0) ar aw 0 0, .u8 (a 0)]
    | .fail =>
      op 1 0 0 0 noImm fun ar _ _ _ => do return .i .fail [← opR ar 0]
      modify fun s => { s with dead := true }
    | .trap =>
      emitMain (.i .trap [])
      modify fun s => { s with dead := true }
    | .readb => op 0 0 0 1 noImm fun _ _ _ rw => return .i .readb [fw rw[0]!] (some 0)
    | .eof => op 0 0 0 1 noImm fun _ _ _ rw => return .i .eof [fw rw[0]!] (some 0)
    | .writeb => op 0 1 0 0 noImm fun _ aw _ _ => do return .i .writeb [← opW aw 0]
    | .writeeb => op 0 1 0 0 noImm fun _ aw _ _ => do return .i .writeeb [← opW aw 0]
    | .yield => emitMain (.i .yield [])
    | .exit =>
      op 0 1 0 0 noImm fun _ aw _ _ => do return .i .exit [← opW aw 0]
      modify fun s => { s with dead := true }
    | .jmp | .jz | .jnz | .tcase => throw "a jump without a label"
where
  /-- A call, of a compiled function or of an extern: the arguments in
  their canonical slots, the top ones, nothing else in the callee's way;
  the results where the arguments were. -/
  callLike (npr npw nrr nrw : Nat) (mk : Nat → Nat → RInstr) : LowerM Unit := do
    let r ← stack true
    let w ← stack false
    unless npr ≤ r.size && npw ≤ w.size do throw "a call takes more than the stack holds"
    let br ← canonR (r.size - npr)
    let bw ← canonW (w.size - npw)
    -- Entries below the arguments in the callee's window move home first.
    let inWay (a : Array Loc) (n b : Nat) : Bool := (a.toList.take (a.size - n)).any fun
      | .slot s => s ≥ b
      | .scr _ => true
      | _ => false
    if inWay r npr br || inWay w npw bw then flushAll
    else
      let r ← stack true
      let w ← stack false
      pmove true ((List.range npr).map fun i => (br + i, r[r.size - npr + i]!))
      pmove false ((List.range npw).map fun i => (bw + i, w[w.size - npw + i]!))
    let r ← stack true
    let w ← stack false
    setStack true (r.extract 0 (r.size - npr))
    setStack false (w.extract 0 (w.size - npw))
    emitMain (mk br bw)
    for i in [0:nrr] do push true (.slot (br + i))
    for i in [0:nrw] do push false (.slot (bw + i))

/-- Register code of a function, from its stack code. -/
structure RFn where
  code : Array RInstr
  /-- The sizes of its windows. -/
  nr : Nat
  nw : Nat
  /-- Its results, objects and words. -/
  nrr : Nat
  nrw : Nat
  deriving Inhabited

/-- Lowers a function's stack code: the virtual stacks start with its
parameters, in its first slots. -/
def lower (ctx : LowerIn) (code : Array Instr) : Except String RFn := do
  let init : LState :=
    { r := (List.range ctx.npr).toArray.map Loc.slot, w := (List.range ctx.npw).toArray.map Loc.slot,
      maxR := ctx.npr, maxW := ctx.npw }
  let ((), s) ← ((code.toList.forM lowerOne).run ctx).run init
  let depthR := Nat.max s.maxR (ctx.npr)
  let depthW := Nat.max s.maxW (ctx.npw)
  let scrBaseR := ctx.s0r + depthR
  let scrBaseW := ctx.s0w + depthW
  let nr := scrBaseR + s.scrR
  let nw := scrBaseW + s.scrW
  unless nr ≤ 256 && nw ≤ 256 do
    throw s!"a frame of {nr} object slots and {nw} word slots: the VM has 256 of each"
  -- Scratch slots after the canonical ones.
  let fix : Fld → Fld
    | .rs k => .r (scrBaseR + k)
    | .ws k => .w (scrBaseW + k)
    | f => f
  let out := s.out.map fun
    | .i o fs d => .i o (fs.map fix) d
    | ri => ri
  let (nrr, nrw) := s.results.getD (0, 0)
  return { code := out, nr, nw, nrr, nrw }

end T1k.Gen
