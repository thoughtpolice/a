-- SPDX-FileCopyrightText: © 2026 Austin Seipp
-- SPDX-License-Identifier: MIT AND Apache-2.0

import T1k.Types

/-!
# Heap

Objects live in a heap indexed by address. There are three kinds:

* a **structure instance** holds its field slots, the addresses of its
  embedded instances and the chunks of its embedded arrays. An embedded
  instance is a separate heap object, so a reference to it is an ordinary
  reference, and the extension path of a type (`Types.extPath`) is a path
  through `embeds`. An embedded array lives in a chunk of its own, so that
  an array view (`x*`) can designate it; for an array of instances the
  chunk holds references to them;
* an **array instance** is a *view*: it designates a range of a chunk, or
  nothing until it is initialized by `make` or `sub`. Arrays of embedded
  instances keep references to their (pre-allocated) instances in the chunk;
* a **chunk** is the hidden storage behind arrays. T1 code never sees a
  chunk, only views of it.

Interpretation never frees an object. The heap is used linearly by the
machine, so Lean updates it in place.

Ported from `XObject*.cs`, `XArray.cs` and `XBuffer.cs` of the T1 bootstrap
(© 2019 Thomas Pornin, MIT; see `LICENSE-T1.md`). Typed chunks start at
zero or false (bootstrap defect 8), and element tests honour the view's
offset (defect 9).
-/

namespace T1k

/-- The part of a chunk an array instance designates. -/
structure View where
  chunk : Addr
  off : Nat
  len : Nat
  deriving DecidableEq, Repr, Inhabited

inductive Obj
  | struct (ty : TypeId) (fields : Array Slot) (embeds : Array Addr) (arrays : Array Addr)
  | array (ty : TypeId) (view : Option View)
  | chunk (slots : Array Slot)
  deriving Repr, Inhabited

structure Heap where
  objs : Array Obj := #[]
  deriving Inhabited

namespace Heap

def alloc (h : Heap) (o : Obj) : Heap × Addr :=
  ({ objs := h.objs.push o }, h.objs.size)

def get (h : Heap) (a : Addr) : Except String Obj :=
  match h.objs[a]? with
  | some o => .ok o
  | none => .error s!"invalid address {a}"

def set (h : Heap) (a : Addr) (o : Obj) : Heap :=
  { objs := h.objs.set! a o }

/-- The type of the object at an address; chunks are not T1 objects. -/
def typeOf (h : Heap) (a : Addr) : Except String TypeId := do
  match ← h.get a with
  | .struct t .. | .array t _ => return t
  | .chunk _ => throw s!"address {a} is not an object"

/-- The type of any value. -/
def valueType (h : Heap) (v : Value) : Except String TypeId :=
  match v.basicType? with
  | some t => .ok t
  | none => match v with
    | .ref a => h.typeOf a
    | _ => .error "unreachable"

/-! ## Instances -/

/-- A new instance of a closed type: a structure with its fields at their
initial values and its embedded instances created, recursively, or an
uninitialized array view. `fuel` bounds the embedding depth. -/
def newInstance (ts : Types) (h : Heap) (t : TypeId) : Except String (Heap × Addr) :=
  go (ts.infos.size + 1) h t
where
  go : Nat → Heap → TypeId → Except String (Heap × Addr)
    | 0, _, t => .error s!"embedding too deep at type {ts.name t}"
    | fuel + 1, h, t => do
      let i := ts.get t
      match i.kind with
      | .basic => throw s!"cannot create instances of type {i.name}"
      | .array .. => return h.alloc (.array t none)
      | .struct =>
        if i.state != .closed then throw s!"type {i.name} is not closed"
        let mut fields : Array Slot := #[]
        let mut embeds : Array Addr := #[]
        let mut arrays : Array Addr := #[]
        let mut h := h
        for e in i.elts do
          match e.kind with
          | .field ft => fields := fields.push (Slot.init ft)
          | .fields n ft =>
            let (h', c) := h.alloc (.chunk (Array.replicate n (Slot.init ft)))
            h := h'; arrays := arrays.push c
          | .embed et _ =>
            let (h', a) ← go fuel h et
            h := h'; embeds := embeds.push a
          | .embeds n et =>
            let mut refs : Array Slot := #[]
            for _ in [0:n] do
              let (h', a) ← go fuel h et
              h := h'; refs := refs.push (some (.ref a))
            let (h', c) := h.alloc (.chunk refs)
            h := h'; arrays := arrays.push c
        return h.alloc (.struct t fields embeds arrays)

/-- The instance that holds the elements of type `target` in the object at
`a`: the object itself, or the embedded instance its extension path leads
to. Accessors of a type thus work on every type extending it. -/
def findExtended (ts : Types) (h : Heap) (a : Addr) (target : TypeId) : Except String Addr := do
  let t ← h.typeOf a
  let path ← ts.extPath t target
  path.foldlM (init := a) fun a i => do
    match ← h.get a with
    | .struct _ _ embeds _ =>
      match embeds[i]? with
      | some e => return e
      | none => throw "invalid extension path"
    | _ => throw "invalid extension path"



/-- A structure instance seen through an accessor of type `target`: the
instance holding `target`'s elements, with its parts. -/
structure Parts where
  addr : Addr
  fields : Array Slot
  embeds : Array Addr
  arrays : Array Addr

/-- The structure instance holding the elements of `target` in `a`. -/
def structOf (ts : Types) (h : Heap) (a : Addr) (target : TypeId) : Except String Parts := do
  let a ← h.findExtended ts a target
  match ← h.get a with
  | .struct _ fields embeds arrays => return { addr := a, fields, embeds, arrays }
  | _ => throw s!"accessor of type {ts.name target} applied to a non-structure"

/-! ## Arrays -/

/-- The array instance holding the elements of array type `target` in `a`
(arrays can be extended like structures), with its view. -/
def arrayOf (ts : Types) (h : Heap) (a : Addr) (target : TypeId) :
    Except String (Addr × Option View) := do
  let a ← h.findExtended ts a target
  match ← h.get a with
  | .array _ v => return (a, v)
  | _ => throw s!"array accessor of type {ts.name target} applied to a non-array"

def view (v : Option View) : Except String View :=
  match v with
  | some v => .ok v
  | none => .error "access to an uninitialized array"

def chunkSlots (h : Heap) (c : Addr) : Except String (Array Slot) := do
  match ← h.get c with
  | .chunk s => return s
  | _ => throw "invalid chunk"

/-- Checks an index against a view and returns the chunk position. -/
def index (v : View) (i : Int) : Except String Nat :=
  if 0 ≤ i && i < v.len then .ok (v.off + i.toNat)
  else .error s!"array index {i} out of bounds (length {v.len})"

/-- `make`: points an array instance to a new chunk of `len` elements, at
their initial values (instances, for an array of embedded instances). -/
def make (ts : Types) (h : Heap) (a : Addr) (len : Int) : Except String Heap := do
  if len < 0 then throw s!"cannot make an array of negative length {len}"
  let n := len.toNat
  match ← h.get a with
  | .array t _ =>
    let (elem, embedded) ← match (ts.get t).kind with
      | .array e emb => pure (e, emb)
      | _ => throw "make on a non-array type"
    let mut h := h
    let mut slots : Array Slot := #[]
    if embedded then
      for _ in [0:n] do
        let (h', e) ← newInstance ts h elem
        h := h'; slots := slots.push (some (.ref e))
    else
      slots := Array.replicate n (Slot.init elem)
    let (h', c) := h.alloc (.chunk slots)
    return h'.set a (.array t (some { chunk := c, off := 0, len := n }))
  | _ => throw "make on a non-array"

/-- `sub`: points `dst` to `len` elements of `src` starting at `off`. -/
def sub (h : Heap) (dst : Addr) (src : View) (off len : Int) : Except String Heap := do
  if off < 0 || len < 0 || off > src.len || len > src.len - off then
    throw s!"sub-array ({off}, {len}) does not fit in length {src.len}"
  match ← h.get dst with
  | .array t _ =>
    return h.set dst (.array t (some { src with off := src.off + off.toNat, len := len.toNat }))
  | _ => throw "sub on a non-array"

def getElem (h : Heap) (v : View) (i : Int) : Except String Slot := do
  let j ← index v i
  let s ← h.chunkSlots v.chunk
  match s[j]? with
  | some x => return x
  | none => throw "invalid chunk index"

def setElem (h : Heap) (v : View) (i : Int) (x : Slot) : Except String Heap := do
  let j ← index v i
  let s ← h.chunkSlots v.chunk
  return h.set v.chunk (.chunk (s.set! j x))

/-! ## Strings -/

/-- A view of a whole chunk, as `x*` makes for an embedded array. -/
def viewChunk (h : Heap) (dst : Addr) (c : Addr) : Except String Heap := do
  let s ← h.chunkSlots c
  match ← h.get dst with
  | .array t _ => return h.set dst (.array t (some { chunk := c, off := 0, len := s.size }))
  | _ => throw "array view of a non-array"

/-- A new string: an array of bytes of the given type, which the caller
looks up (it is `(std::u8 std::array)`). -/
def allocBytes (h : Heap) (strType : TypeId) (b : ByteArray) : Heap × Addr :=
  let (h, c) := h.alloc (.chunk (b.toList.toArray.map fun x => some (Value.ofInt .u8 x.toNat)))
  h.alloc (.array strType (some { chunk := c, off := 0, len := b.size }))

/-- The elements of an initialized array view. -/
def viewSlots (h : Heap) (v : View) : Except String (Array Slot) := do
  let s ← h.chunkSlots v.chunk
  return s.extract v.off (v.off + v.len)

/-- The bytes of a byte array. -/
def readBytes (h : Heap) (a : Addr) : Except String ByteArray := do
  match ← h.get a with
  | .array _ (some v) =>
    let s ← h.viewSlots v
    let bs ← s.mapM fun
      | some (.word .u8 x) => pure x.toNat.toUInt8
      | _ => throw "not a byte array"
    return ByteArray.mk bs
  | .array _ none => throw "uninitialized array"
  | _ => throw "not an array"

end Heap

end T1k
