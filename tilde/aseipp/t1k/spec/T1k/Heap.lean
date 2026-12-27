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
  chunk, only views of it. The chunk of an array of `std::u8` (a string, a
  buffer) holds bytes rather than values (`Obj.bytes`): its elements are
  never uninitialized nor anything but `std::u8`, so the two are the same
  chunk, the first a byte instead of a boxed value per element. `get` shows
  it as values, and only the operations on elements look at the bytes;
* an **arena** records how many of its bytes it has handed out. What it
  allocates is ordinary heap objects: the arena only accounts for them,
  as compiled code would lay them out, so that interpretation runs out of
  room exactly where the target would.

The machine never frees an object; the driver collects the ones nothing
can reach between batches of steps (`T1k.Collect`), and allocation reuses
their addresses. The heap is used linearly by the machine, so Lean updates
it in place.

Ported from `XObject*.cs`, `XArray.cs` and `XBuffer.cs` of the T1 bootstrap
(© 2019 Thomas Pornin, MIT; see `LICENSE-T1.md`). Typed chunks start at
zero or false (bootstrap defect 8), and element tests honour the view's
offset (defect 9).
-/

namespace T1k

/-- The part of a chunk an array instance designates. A view made from a
read-only reference (`sub`, `x*`) is read-only: writing an element through
it aborts, and the references read through it are read-only. -/
structure View where
  chunk : Addr
  off : Nat
  len : Nat
  ro : Bool := false
  deriving DecidableEq, Repr, Inhabited

private instance : Repr ByteArray := ⟨fun b _ => repr b.toList⟩

inductive Obj
  | struct (ty : TypeId) (fields : Array Slot) (embeds : Array Addr) (arrays : Array Addr)
  | array (ty : TypeId) (view : Option View)
  | chunk (slots : Array Slot)
  /-- A chunk of `std::u8` elements, which is `chunk` with `some (.word .u8
  b)` for each byte `b`. -/
  | bytes (data : ByteArray)
  | arena (ty : TypeId) (used : Nat)
  deriving Repr, Inhabited

structure Heap where
  objs : Array Obj := #[]
  /-- Addresses that hold nothing (the empty chunk) since the last
  collection, which allocation reuses, last first. -/
  free : Array Addr := #[]
  /-- Objects allocated since the last collection. -/
  allocs : Nat := 0
  deriving Inhabited

namespace Heap

def alloc (h : Heap) (o : Obj) : Heap × Addr :=
  if h.free.isEmpty then
    -- The address is read first: read after the push, it would keep the
    -- array alive through it, and the push would copy it.
    let n := h.objs.size
    ({ h with objs := h.objs.push o, allocs := h.allocs + 1 }, n)
  else
    let a := h.free.back!
    ({ h with objs := h.objs.set! a o, free := h.free.pop, allocs := h.allocs + 1 }, a)

/-- The values of a chunk of bytes. -/
def byteSlots (b : ByteArray) : Array Slot :=
  b.toList.toArray.map fun x => some (Value.ofInt .u8 x.toNat)

/-- The object at an address, a chunk of bytes shown as the chunk of values
it stands for. -/
def get (h : Heap) (a : Addr) : Except String Obj :=
  match h.objs[a]? with
  | some (.bytes b) => .ok (.chunk (byteSlots b))
  | some o => .ok o
  | none => .error s!"invalid address {a}"

/-- A new chunk of `n` elements of type `elem`, at their initial values:
bytes for `std::u8`. -/
def newChunk (elem : TypeId) (n : Nat) : Obj :=
  if elem == TypeId.ofKind .u8 then .bytes (ByteArray.mk (Array.replicate n 0))
  else .chunk (Array.replicate n (Slot.init elem))

/-- The number of elements of the chunk at `c`. -/
def chunkSize (h : Heap) (c : Addr) : Except String Nat :=
  match h.objs[c]? with
  | some (.chunk s) => .ok s.size
  | some (.bytes b) => .ok b.size
  | _ => .error "invalid chunk"

/-- Element `j` of the chunk at `c`. -/
def slotAt (h : Heap) (c : Addr) (j : Nat) : Except String Slot :=
  match h.objs[c]? with
  | some (.chunk s) => match s[j]? with
    | some x => .ok x
    | none => .error "invalid chunk index"
  | some (.bytes b) => if h : j < b.size then .ok (some (Value.ofByte b[j]))
                       else .error "invalid chunk index"
  | _ => .error "invalid chunk"

def set (h : Heap) (a : Addr) (o : Obj) : Heap :=
  { h with objs := h.objs.set! a o }

/-- The object at `a`, and the heap with `default` in its place, so that
both can be updated in place. Out of line, so that the compiler cannot move
the read after the write, where it would be a second reference again. -/
@[noinline] private def take (h : Heap) (a : Addr) : Obj × Heap :=
  (h.objs[a]!, { h with objs := h.objs.set! a default })

/-- Replaces the object at `a` by what `f` makes of it, in place when the
heap is not shared: `f` gets the only reference to the object. -/
@[inline] def modify (h : Heap) (a : Addr) (f : Obj → Except String Obj) : Except String Heap :=
  if a < h.objs.size then
    let (o, h) := h.take a
    match f o with
    | .ok o => .ok (h.set a o)
    | .error e => .error e
  else .error s!"invalid address {a}"

/-- Sets slot `j` of the chunk at `c`. -/
def setSlot (h : Heap) (c : Addr) (j : Nat) (x : Slot) : Except String Heap :=
  h.modify c fun
    | .chunk s => if j < s.size then .ok (.chunk (s.set! j x)) else .error "invalid chunk index"
    | .bytes b =>
      if j < b.size then
        match x with
        | some (.word .u8 v) => .ok (.bytes (b.set! j v.toNat.toUInt8))
        | _ => .error "a chunk of bytes holds only std::u8"
      else .error "invalid chunk index"
    | _ => .error "invalid chunk"

/-- Sets field `off` of the structure instance at `a`. -/
def setField (h : Heap) (a : Addr) (off : Nat) (x : Slot) : Except String Heap :=
  h.modify a fun
    | .struct t fs e arr => if off < fs.size then .ok (.struct t (fs.set! off x) e arr)
                            else .error "invalid field"
    | _ => .error "not a structure"

/-- The type of the object at an address; chunks are not T1 objects. -/
def typeOf (h : Heap) (a : Addr) : Except String TypeId := do
  match ← h.get a with
  | .struct t .. | .array t _ | .arena t _ => return t
  | .chunk _ | .bytes _ => throw s!"address {a} is not an object"

/-- The type of any value. -/
def valueType (h : Heap) (v : Value) : Except String TypeId :=
  match v.basicType? with
  | some t => .ok t
  | none => match v with
    | .ref a _ => h.typeOf a
    | _ => .error "unreachable"

/-- The type of a value plus one, or 0 where `valueType` fails (a reference
to no object), without building an `Except`. -/
@[inline] def typeCode (h : Heap) (v : Value) : Nat :=
  match v with
  | .bool _ => TypeId.bool + 1
  | .int _ => TypeId.int + 1
  | .word k _ => TypeId.ofKind k + 1
  | .type _ => TypeId.type + 1
  | .ref a _ =>
    match h.objs[a]? with
    | some (.struct t ..) | some (.array t _) | some (.arena t _) => t + 1
    | _ => 0

/-- The key of the types of the values of `s` from index `i` up, given
`k` for those below `i` (1 for none): each type plus one (`typeCode`) is a
digit in base `b`, which must exceed every type, after a leading 1, so that
lists of different lengths have different keys too. 0 if a value has no
type. -/
def typesKey (h : Heap) (s : Array Value) (b i k : Nat) : Nat :=
  if hi : i < s.size then
    match h.typeCode s[i] with
    | 0 => 0
    | c => typesKey h s b (i + 1) (k * b + c)
  else k
termination_by s.size - i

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
      | .arena _ => return h.alloc (.arena t 0)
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
            let (h', c) := h.alloc (newChunk ft n)
            h := h'; arrays := arrays.push c
          | .embed et _ =>
            let (h', a) ← go fuel h et
            h := h'; embeds := embeds.push a
          | .embeds n et =>
            let mut refs : Array Slot := #[]
            for _ in [0:n] do
              let (h', a) ← go fuel h et
              h := h'; refs := refs.push (some (.ref a false))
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
  /-- Whether the instance was reached through a read-only reference. -/
  ro : Bool := false

/-- The structure instance holding the elements of `target` in `a`. An
instance of `target` itself, the usual case, is read once. -/
def structOf (ts : Types) (h : Heap) (a : Addr) (target : TypeId) : Except String Parts :=
  match h.objs[a]? with
  | some (.struct t fields embeds arrays) =>
    if t == target then .ok { addr := a, fields, embeds, arrays } else extended
  | _ => extended
where
  extended : Except String Parts := do
    let a ← h.findExtended ts a target
    match ← h.get a with
    | .struct _ fields embeds arrays => return { addr := a, fields, embeds, arrays }
    | _ => throw s!"accessor of type {ts.name target} applied to a non-structure"

/-! ## Arrays -/

/-- The array instance holding the elements of array type `target` in `a`
(arrays can be extended like structures), with its view. An instance of
`target` itself, the usual case, is read once. -/
def arrayOf (ts : Types) (h : Heap) (a : Addr) (target : TypeId) :
    Except String (Addr × Option View) :=
  match h.objs[a]? with
  | some (.array t v) => if t == target then .ok (a, v) else extended
  | _ => extended
where
  extended : Except String (Addr × Option View) := do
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
    let mut chunk := newChunk elem n
    if embedded then
      let mut slots : Array Slot := #[]
      for _ in [0:n] do
        let (h', e) ← newInstance ts h elem
        h := h'; slots := slots.push (some (.ref e false))
      chunk := .chunk slots
    let (h', c) := h.alloc chunk
    return h'.set a (.array t (some { chunk := c, off := 0, len := n }))
  | _ => throw "make on a non-array"

/-- `sub`: points `dst` to `len` elements of `src` starting at `off`; the
new view is read-only if `src` is, or if `ro`, the capability `src` was
reached with. -/
def sub (h : Heap) (dst : Addr) (src : View) (off len : Int) (ro : Bool) : Except String Heap := do
  if off < 0 || len < 0 || off > src.len || len > src.len - off then
    throw s!"sub-array ({off}, {len}) does not fit in length {src.len}"
  match ← h.get dst with
  | .array t _ =>
    return h.set dst (.array t (some { src with off := src.off + off.toNat, len := len.toNat,
                                                ro := src.ro || ro }))
  | _ => throw "sub on a non-array"

def getElem (h : Heap) (v : View) (i : Int) : Except String Slot := do
  h.slotAt v.chunk (← index v i)

def setElem (h : Heap) (v : View) (i : Int) (x : Slot) : Except String Heap := do
  h.setSlot v.chunk (← index v i) x

/-- `copy`: copies the elements of structure `t` from the instance at `src`
over those of the instance at `dst`, both of type `t`: the fields, the
elements of the embedded arrays, the contents of the embedded instances,
recursively, and the views of embedded array instances. References are
copied, not what they designate; they become read-only if `ro`, the
capability `src` was reached with. `fuel` bounds the embedding depth. -/
def copy (ts : Types) (h : Heap) (t : TypeId) (src dst : Addr) (ro : Bool) : Except String Heap :=
  go (ts.infos.size + 1) h t src dst
where
  go : Nat → Heap → TypeId → Addr → Addr → Except String Heap
    | 0, _, t, _, _ => .error s!"embedding too deep at type {ts.name t}"
    | fuel + 1, h, t, s, d => do
      match ← h.get s, ← h.get d with
      | .array _ v, .array dt _ =>
        return h.set d (.array dt (v.map fun v => { v with ro := v.ro || ro }))
      | .struct _ sf se sa, .struct dt _ de da =>
        let mut h := h.set d (.struct dt (sf.map (·.map (·.through ro))) de da)
        for e in (ts.get t).elts do
          match e.kind with
          | .field _ => pure ()
          | .embed et _ => h ← go fuel h et se[e.off]! de[e.off]!
          | .fields .. =>
            -- Values are copied as they are, bytes included, references
            -- through `ro`.
            match h.objs[sa[e.off]!]? with
            | some (.bytes b) => h := h.set da[e.off]! (.bytes b)
            | _ =>
              let slots ← h.chunkSlots sa[e.off]!
              h := h.set da[e.off]! (.chunk (slots.map (·.map (·.through ro))))
          | .embeds _ et =>
            let srcs ← h.chunkSlots sa[e.off]!
            let dsts ← h.chunkSlots da[e.off]!
            for (x, y) in srcs.zip dsts do
              match x, y with
              | some (.ref a _), some (.ref b _) => h ← go fuel h et a b
              | _, _ => throw "invalid embedded instance"
        return h
      | _, _ => throw s!"copy of {ts.name t} between objects of different shapes"

/-! ## Strings -/

/-- A view of a whole chunk, as `x*` makes for an embedded array, read-only
if the array's owner was reached through a read-only reference. -/
def viewChunk (h : Heap) (dst : Addr) (c : Addr) (ro : Bool := false) : Except String Heap := do
  let n ← h.chunkSize c
  match ← h.get dst with
  | .array t _ => return h.set dst (.array t (some { chunk := c, off := 0, len := n, ro }))
  | _ => throw "array view of a non-array"

/-- A new string: an array of bytes of the given type, which the caller
looks up (it is `(std::u8 std::array)`). -/
def allocBytes (h : Heap) (strType : TypeId) (b : ByteArray) : Heap × Addr :=
  let (h, c) := h.alloc (.bytes b)
  h.alloc (.array strType (some { chunk := c, off := 0, len := b.size }))

/-- The elements of an initialized array view. -/
def viewSlots (h : Heap) (v : View) : Except String (Array Slot) := do
  let s ← h.chunkSlots v.chunk
  return s.extract v.off (v.off + v.len)

/-- The bytes of a byte array. -/
def readBytes (h : Heap) (a : Addr) : Except String ByteArray := do
  match ← h.get a with
  | .array _ (some v) =>
    if let some (.bytes b) := h.objs[v.chunk]? then
      if v.off + v.len ≤ b.size then return b.extract v.off (v.off + v.len)
    let s ← h.viewSlots v
    let bs ← s.mapM fun
      | some (.word .u8 x) => pure x.toNat.toUInt8
      | _ => throw "not a byte array"
    return ByteArray.mk bs
  | .array _ none => throw "uninitialized array"
  | _ => throw "not an array"

/-- `copy` on arrays: the first elements of `src` over those of `dst`, as
many as the shorter view has: for an array of instances their contents
(`copy`), else the values, read-only if `ro`. Views of one chunk may
overlap: values are read before any is written, and instances are copied
from the far end when the destination comes after the source, as
`memmove` does. -/
def copyElems (ts : Types) (h : Heap) (t : TypeId) (src dst : View) (ro : Bool) :
    Except String Heap := do
  let n := Nat.min src.len dst.len
  -- Bytes over bytes: one copy, of the source's bytes taken first.
  if let some (.bytes sb) := h.objs[src.chunk]? then
    if src.off + n ≤ sb.size then
      let piece := sb.extract src.off (src.off + n)
      if let some (.bytes _) := h.objs[dst.chunk]? then
        return ← h.modify dst.chunk fun
          | .bytes db =>
            if dst.off + n ≤ db.size then .ok (.bytes (piece.copySlice 0 db dst.off n))
            else .error "invalid chunk index"
          | _ => .error "invalid chunk"
  let ss ← h.viewSlots { src with len := n }
  match (ts.get t).kind with
  | .array e true =>
    let ds ← h.viewSlots { dst with len := n }
    let order := if dst.chunk == src.chunk && dst.off > src.off then (List.range n).reverse
      else List.range n
    let mut h := h
    for i in order do
      match ss[i]!, ds[i]! with
      | some (.ref a _), some (.ref b _) => h ← h.copy ts e a b ro
      | _, _ => throw "invalid embedded instance"
    return h
  | _ =>
    h.modify dst.chunk fun
      | .chunk c => Id.run do
        let mut c := c
        for i in [0:n] do c := c.set! (dst.off + i) (ss[i]!.map (·.through ro))
        return .ok (.chunk c)
      | .bytes b => do
        let mut b := b
        for i in [0:n] do
          match ss[i]! with
          | some (.word .u8 v) => b := b.set! (dst.off + i) v.toNat.toUInt8
          | _ => throw "a chunk of bytes holds only std::u8"
        return .bytes b
      | _ => .error "invalid chunk"

end Heap

end T1k
