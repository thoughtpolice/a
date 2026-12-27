-- SPDX-FileCopyrightText: © 2026 Austin Seipp
-- SPDX-License-Identifier: Apache-2.0

import T1k.Types

/-!
# Layouts

How compiled code stores values (`docs/design.md`, section 6.1).

Every slot has a **storage class**: one of the restricted types, stored as
a machine integer (`bool` as a byte, `std::int` as the smallest signed
integer that holds the target's width), or a reference, stored as a
pointer. On the VM's stacks, a reference takes one cell of the object
stack, a 64-bit integer two cells of the word stack, any other integer one.

A **structure instance** is a header (a pointer to the type descriptor)
followed by its elements in declaration order, each at its natural
alignment, and padded to a multiple of its alignment: the C rules, so that
the generated C structures have exactly these offsets, which the C
compiler checks with static assertions. An embedded instance is inline,
with its header; an embedded array is its elements, inline. An **array
instance** is a view: header, pointer to the first element, length. An
**arena** is a header, the number of bytes it has handed out (32 bits),
then its bytes from the next multiple of 8: blocks laid out as the heap's,
a 16-byte header then the contents, rounded up to 8 bytes
(`docs/vm.md`, "Arenas").

All sizes come from the `Target`, which the analysis and the interpreter
share.
-/

namespace T1k.Gen

/-- Checks that a target describes a machine the VM supports. -/
def checkTarget (tg : Target) : Except String Unit := do
  unless [2, 4, 8].contains tg.ptrBytes do
    throw s!"pointers of {tg.ptrBytes} bytes are not supported (2, 4 or 8)"
  unless [1, 2, 4, 8].contains tg.ptrAlign && tg.ptrAlign ≤ tg.ptrBytes do
    throw s!"invalid pointer alignment {tg.ptrAlign}"
  unless [1, 2, 4].contains tg.align32 do throw s!"invalid 32-bit alignment {tg.align32}"
  unless [1, 2, 4, 8].contains tg.align64 do throw s!"invalid 64-bit alignment {tg.align64}"
  unless 2 ≤ tg.intBits && tg.intBits ≤ 64 do
    throw s!"std::int of {tg.intBits} bits is not supported (2 to 64)"

/-- The machine integer that holds a `std::int`. -/
def intKind (tg : Target) : IntKind :=
  if tg.intBits ≤ 8 then .i8
  else if tg.intBits ≤ 16 then .i16
  else if tg.intBits ≤ 32 then .i32
  else .i64

def kindAlign (tg : Target) (k : IntKind) : Nat :=
  match k.width with
  | 8 => 1
  | 16 => 2
  | 32 => tg.align32
  | _ => tg.align64

def roundUp (n a : Nat) : Nat :=
  if a ≤ 1 then n else (n + a - 1) / a * a

/-- The storage class of a slot in compiled code. -/
inductive Sto
  | bool
  | int
  | word (k : IntKind)
  | ref
  deriving DecidableEq, Repr, Inhabited, Hashable

namespace Sto

def ofType (t : TypeId) : Sto :=
  if t == TypeId.bool then .bool
  else if t == TypeId.int then .int
  else match TypeId.kind? t with
    | some k => .word k
    | none => .ref

/-- The number the VM knows a class by: the modular types in `IntKind.all`
order, then `bool`, `int` and references. -/
def code : Sto → Nat
  | .word .u8 => 0 | .word .u16 => 1 | .word .u32 => 2 | .word .u64 => 3
  | .word .i8 => 4 | .word .i16 => 5 | .word .i32 => 6 | .word .i64 => 7
  | .bool => 8 | .int => 9 | .ref => 10

/-- The machine integer a restricted class is stored as. -/
def kind? (tg : Target) : Sto → Option IntKind
  | .bool => some .u8
  | .int => some (intKind tg)
  | .word k => some k
  | .ref => none

def size (tg : Target) (s : Sto) : Nat :=
  match s.kind? tg with
  | some k => k.width / 8
  | none => tg.ptrBytes

def align (tg : Target) (s : Sto) : Nat :=
  match s.kind? tg with
  | some k => kindAlign tg k
  | none => tg.ptrAlign

/-- The cells a value takes on the object stack and on the word stack. -/
def cells (tg : Target) (s : Sto) : Nat × Nat :=
  match s.kind? tg with
  | some k => (0, if k.width == 64 then 2 else 1)
  | none => (1, 0)

end Sto

/-- Where the elements of a structure are, or the slots of a frame. -/
structure Layout where
  size : Nat
  align : Nat
  /-- Byte offset of each item, in the order given. -/
  offsets : Array Nat
  deriving Repr, Inhabited, DecidableEq

/-- Places items, each a size and an alignment, in order after `start`
bytes, with the C rules; `align0` is the alignment of what is at `start`. -/
def place (start align0 : Nat) (items : Array (Nat × Nat)) : Layout :=
  let (offsets, endAt, align) := items.foldl (init := (#[], start, align0))
    fun (offs, at_, al) (sz, a) =>
      let o := roundUp at_ a
      (offs.push o, o + sz, Nat.max al a)
  { size := roundUp endAt align, align, offsets }

/-- Places items in decreasing order of alignment, which leaves no padding
between them when sizes are multiples of alignments; the offsets are
still given in the order of the items. For frames, which C never sees. -/
def pack (items : Array (Nat × Nat)) : Layout :=
  let order := (List.range items.size).toArray.qsort fun i j =>
    items[i]!.2 > items[j]!.2 || (items[i]!.2 == items[j]!.2 && i < j)
  let l := place 0 1 (order.map (items[·]!))
  let offsets := (List.range items.size).toArray.map fun i =>
    match order.findIdx? (· == i) with
    | some j => l.offsets[j]!
    | none => 0
  { l with offsets }

/-- Where an arena's bytes start. -/
def arenaData (tg : Target) : Nat := roundUp (tg.ptrBytes + 4) 8

/-- The bytes an arena block of `bytes` of contents takes: the heap's
16-byte block header, and the contents rounded up to 8. -/
def arenaBlock (bytes : Nat) : Nat := 16 + roundUp bytes 8

/-- The layouts of a program's types on a target. -/
structure Layouts where
  target : Target
  types : Types
  /-- By type: the layout of a closed structure, with one offset per element. -/
  structs : Array (Option Layout)
  deriving Inhabited

namespace Layouts

/-- The layout of every array instance: header, data pointer, length. -/
def arrayLayout (tg : Target) : Layout :=
  let p := (tg.ptrBytes, tg.ptrAlign)
  place 0 1 #[p, p, p]

/-- The size and alignment of an element, if the layouts of the types it
embeds are known. An embedded instance may be an array instance. -/
def elemSize (tg : Target) (ts : Types) (ls : Array (Option Layout)) :
    EltKind → Option (Nat × Nat) :=
  let inst (t : TypeId) : Option Layout :=
    if ts.isArray t then some (arrayLayout tg) else ls[t]?.getD none
  fun
  | .field ft => let s := Sto.ofType ft; some (s.size tg, s.align tg)
  | .fields n ft => let s := Sto.ofType ft; some (n * s.size tg, s.align tg)
  | .embed et _ => (inst et).map fun l => (l.size, l.align)
  | .embeds n et => (inst et).map fun l => (n * l.size, l.align)

/-- The layouts of every closed structure. A structure is laid out once the
types it embeds are, which takes at most one pass per type, as embedding
is acyclic. -/
def make (tg : Target) (ts : Types) : Layouts := Id.run do
  let n := ts.infos.size
  let mut ls : Array (Option Layout) := Array.replicate n none
  for _ in [0:n + 1] do
    let mut changed := false
    for t in [0:n] do
      let i := ts.get t
      if ls[t]!.isNone && i.kind == .struct && i.state == .closed then
        if let some items := i.elts.mapM (elemSize tg ts ls ·.kind) then
          ls := ls.set! t (some (place tg.ptrBytes tg.ptrAlign items))
          changed := true
    if !changed then break
  return { target := tg, types := ts, structs := ls }

def struct? (L : Layouts) (t : TypeId) : Option Layout := L.structs[t]?.getD none

def struct (L : Layouts) (t : TypeId) : Except String Layout :=
  match L.struct? t with
  | some l => .ok l
  | none => .error s!"type {L.types.name t} has no layout (it is not a closed structure)"

def array (L : Layouts) : Layout := arrayLayout L.target

/-- The size and alignment of an instance of a structure, array or arena
type. -/
def instanceSize (L : Layouts) (t : TypeId) : Except String (Nat × Nat) :=
  match (L.types.get t).kind with
  | .array .. => .ok (L.array.size, L.array.align)
  | .arena cap => .ok (arenaData L.target + cap, 8)
  | _ => do let l ← L.struct t; return (l.size, l.align)

/-- The size and alignment of one element of an array type. -/
def elementSize (L : Layouts) (t : TypeId) : Except String (Nat × Nat) :=
  match (L.types.get t).kind with
  | .array e true => L.instanceSize e
  | .array e false => let s := Sto.ofType e; .ok (s.size L.target, s.align L.target)
  | _ => .error s!"{L.types.name t} is not an array type"

/-- The byte offset of an element of a structure, by its kind and the
index the type registry gave it among its fellows. -/
def offsetOf (L : Layouts) (t : TypeId) (isKind : EltKind → Bool) (idx : Nat) :
    Except String Nat := do
  let l ← L.struct t
  let elts := (L.types.get t).elts
  match (List.range elts.size).find? fun j => isKind elts[j]!.kind && elts[j]!.off == idx with
  | some j => return l.offsets[j]!
  | none => throw s!"type {L.types.name t} has no such element"

def fieldOffset (L : Layouts) (t : TypeId) (i : Nat) : Except String Nat :=
  L.offsetOf t (fun | .field _ => true | _ => false) i

def embedOffset (L : Layouts) (t : TypeId) (i : Nat) : Except String Nat :=
  L.offsetOf t (fun | .embed .. => true | _ => false) i

def arrayOffset (L : Layouts) (t : TypeId) (i : Nat) : Except String Nat :=
  L.offsetOf t (fun | .fields .. | .embeds .. => true | _ => false) i

/-- The byte offset of the part of type `target` of an instance of `t`: zero
for `t` itself, else the sum along the extension path. -/
def extOffset (L : Layouts) (t target : TypeId) : Except String Nat := do
  let path ← L.types.extPath t target
  let mut cur := t
  let mut off := 0
  for i in path do
    off := off + (← L.embedOffset cur i)
    match (L.types.get cur).elts.find? fun e =>
        match e.kind with | .embed .. => e.off == i | _ => false with
    | some { kind := .embed et _, .. } => cur := et
    | _ => throw "invalid extension path"
  return off

/-- The instances embedded directly in a structure: offset, type, count and
distance between consecutive ones. -/
def embedded (L : Layouts) (t : TypeId) : Except String (Array (Nat × TypeId × Nat × Nat)) := do
  let l ← L.struct t
  let elts := (L.types.get t).elts
  let mut out := #[]
  for j in [0:elts.size] do
    match elts[j]!.kind with
    | .embed et _ => out := out.push (l.offsets[j]!, et, 1, 0)
    | .embeds n et => out := out.push (l.offsets[j]!, et, n, (← L.instanceSize et).1)
    | _ => pure ()
  return out

end Layouts

/-- The size of an instance of a closed type, computed for that type alone
(what an arena charges for it, in the interpreter); `Layouts.make` does
all types at once, for the code generator. `fuel` bounds the embedding
depth. -/
def instanceBytes (tg : Target) (ts : Types) (t : TypeId) : Except String (Nat × Nat) :=
  go (ts.infos.size + 1) t
where
  go : Nat → TypeId → Except String (Nat × Nat)
    | 0, t => .error s!"embedding too deep at type {ts.name t}"
    | fuel + 1, t => do
      match (ts.get t).kind with
      | .array .. => let l := Layouts.arrayLayout tg; return (l.size, l.align)
      | .arena cap => return (arenaData tg + cap, 8)
      | .basic => throw s!"type {ts.name t} has no instances"
      | .struct =>
        let items ← (ts.get t).elts.mapM fun e => do
          match e.kind with
          | .field ft => let s := Sto.ofType ft; pure (s.size tg, s.align tg)
          | .fields n ft => let s := Sto.ofType ft; pure (n * s.size tg, s.align tg)
          | .embed et _ => go fuel et
          | .embeds n et => do let (sz, al) ← go fuel et; pure (n * sz, al)
        let l := place tg.ptrBytes tg.ptrAlign items
        return (l.size, l.align)

/-- The size of one element of an array type. -/
def elementBytes (tg : Target) (ts : Types) (t : TypeId) : Except String Nat :=
  match (ts.get t).kind with
  | .array e true => return (← instanceBytes tg ts e).1
  | .array e false => return (Sto.ofType e).size tg
  | _ => .error s!"{ts.name t} is not an array type"

end T1k.Gen
