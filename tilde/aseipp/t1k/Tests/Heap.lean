-- SPDX-FileCopyrightText: © 2026 Austin Seipp
-- SPDX-License-Identifier: Apache-2.0

import T1k.Heap

open T1k

/-- `B` extends `A` (field `x`), and also has a u8 field and an embedded `A`. -/
def setup : Except String (Types × TypeId × TypeId) := do
  let (ts, a, _) := Types.init.lookupOrCreate "def::A"
  let (ts, b, _) := ts.lookupOrCreate "def::B"
  let ts ← ts.open a
  let ts ← ts.addField a "def::x" TypeId.int
  let ts ← ts.open b
  let ts ← ts.addExtension b a
  let ts ← ts.addField b "def::n" (TypeId.ofKind .u8)
  let ts ← ts.addEmbed b "def::inner" a
  let (ts, _) ← ts.close b
  return (ts, a, b)

-- New instances: fields at their initial values, embedded instances created.
#guard
  match (do
    let (ts, a, b) ← setup
    let (h, o) ← Heap.newInstance ts {} b
    let pa ← h.structOf ts o a
    let pb ← h.structOf ts o b
    return (o, pa.addr, pa.fields, pb.fields, pb.embeds.size, ← h.typeOf pa.addr)) with
  | .ok (o, ext, fields, bfields, ne, extType) =>
    ext != o && fields == #[some (.int 0)] && bfields == #[some (Value.ofInt .u8 0)] && ne == 2 &&
    extType == 14
  | .error _ => false

-- Basic types and unclosed structures have no instances.
#guard (Heap.newInstance Types.init {} TypeId.int).toOption.isNone
#guard
  let (ts, t, _) := Types.init.lookupOrCreate "def::T"
  (Heap.newInstance ts {} t).toOption.isNone

-- Arrays: make, typed initial values, bounds, sub-views sharing storage.
#guard
  match (do
    let (ts, u8a, _) ← Types.init.arrayOf (TypeId.ofKind .u8) false
    let (h, arr) ← Heap.newInstance ts {} u8a
    let h ← h.make ts arr 4
    let (_, v) ← h.arrayOf ts arr u8a
    let v ← Heap.view v
    let first ← h.getElem v 0
    let h ← h.setElem v 2 (some (Value.ofInt .u8 7))
    let (h, sub) ← Heap.newInstance ts h u8a
    let h ← h.sub sub v 1 3
    let (_, sv) ← h.arrayOf ts sub u8a
    let sv ← Heap.view sv
    let shared ← h.getElem sv 1
    let oob := (h.getElem sv 3).toOption.isNone
    let bad := (h.sub sub v 2 3).toOption.isNone
    return (first, shared, oob, bad)) with
  | .ok (first, shared, oob, bad) =>
    first == some (Value.ofInt .u8 0) && shared == some (Value.ofInt .u8 7) && oob && bad
  | .error _ => false

-- Embedded arrays live in chunks of their own, which `x*` views designate.
#guard
  match (do
    let (ts, s, _) := Types.init.lookupOrCreate "def::S"
    let ts ← ts.open s
    let ts ← ts.addFields s "def::buf" 3 (TypeId.ofKind .u8)
    let (ts, _) ← ts.close s
    let (ts, u8a, _) ← ts.arrayOf (TypeId.ofKind .u8) false
    let (h, o) ← Heap.newInstance ts {} s
    let p ← h.structOf ts o s
    let (h, arr) ← Heap.newInstance ts h u8a
    let h ← h.viewChunk arr p.arrays[0]!
    let (_, v) ← h.arrayOf ts arr u8a
    let v ← Heap.view v
    let h ← h.setElem v 1 (some (Value.ofInt .u8 9))
    let slots ← h.chunkSlots p.arrays[0]!
    return (v.len, slots[1]!)) with
  | .ok (len, x) => len == 3 && x == some (Value.ofInt .u8 9)
  | .error _ => false

-- Uninitialized views and negative lengths are errors.
#guard (Heap.view none).toOption.isNone
#guard
  match Types.init.arrayOf TypeId.int false with
  | .ok (ts, t, _) =>
    match Heap.newInstance ts {} t with
    | .ok (h, a) => (h.make ts a (-1)).toOption.isNone
    | .error _ => false
  | .error _ => false

-- Strings are byte arrays.
#guard
  match Types.init.arrayOf (TypeId.ofKind .u8) false with
  | .ok (ts, t, _) =>
    let (h, s) := Heap.allocBytes {} t "héllo".toUTF8
    (h.readBytes s).toOption == some "héllo".toUTF8 && (h.typeOf s).toOption == some t &&
      ts.name t == "(std::u8 std::array)"
  | .error _ => false
