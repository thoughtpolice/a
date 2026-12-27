-- SPDX-FileCopyrightText: © 2026 Austin Seipp
-- SPDX-License-Identifier: Apache-2.0

import T1k.Gen.Layout

open T1k Gen

def u8 : TypeId := TypeId.ofKind .u8
def u64 : TypeId := TypeId.ofKind .u64

/-- `point` has two `int` fields; `named` has a reference field, extends
`point`, then has a `u8` field and an embedded array of three `u64`;
`pair` embeds two points as an array. -/
def setup : Except String (Types × TypeId × TypeId × TypeId) := do
  let (ts, point, _) := Types.init.lookupOrCreate "def::point"
  let (ts, named, _) := ts.lookupOrCreate "def::named"
  let (ts, pair, _) := ts.lookupOrCreate "def::pair"
  let ts ← ts.open point
  let ts ← ts.addField point "def::x" TypeId.int
  let ts ← ts.addField point "def::y" TypeId.int
  let ts ← ts.open named
  let ts ← ts.addField named "def::label" TypeId.object
  let ts ← ts.addExtension named point
  let ts ← ts.addField named "def::tag" u8
  let ts ← ts.addFields named "def::w" 3 u64
  let ts ← ts.open pair
  let ts ← ts.addEmbeds pair "def::ends" 2 point
  let (ts, _) ← ts.close named
  let (ts, _) ← ts.close pair
  return (ts, point, named, pair)

def p32 : Target := {}
def p64 : Target := { ptrBytes := 8, ptrAlign := 8 }

def layoutsOn (tg : Target) : Except String (Layouts × TypeId × TypeId × TypeId) := do
  let (ts, point, named, pair) ← setup
  return (Layouts.make tg ts, point, named, pair)

-- Storage classes and their sizes.
#guard Sto.ofType TypeId.int == .int && Sto.ofType u8 == .word .u8 &&
  Sto.ofType TypeId.object == .ref && Sto.ofType TypeId.type == .ref
#guard Sto.size p32 .int == 4 && Sto.size { p32 with intBits := 16 } .int == 2 &&
  Sto.size p64 .int == 4 && Sto.size p64 .ref == 8 && Sto.size p32 .bool == 1
#guard Sto.cells p32 (.word .u64) == (0, 2) && Sto.cells p32 .ref == (1, 0) &&
  Sto.cells { p32 with intBits := 64 } .int == (0, 2)
#guard Sto.align { p32 with align64 := 4 } (.word .i64) == 4
#guard (List.range 11).all fun c =>
  ([Sto.bool, Sto.int, Sto.ref] ++ IntKind.all.map Sto.word).any (·.code == c)

-- Targets.
#guard (checkTarget p32).toOption.isSome && (checkTarget p64).toOption.isSome
#guard (checkTarget { p32 with ptrBytes := 3 }).toOption.isNone
#guard (checkTarget { p32 with intBits := 65 }).toOption.isNone
#guard (checkTarget { p32 with ptrAlign := 8 }).toOption.isNone

-- Placing: C rules, and packing by decreasing alignment.
#guard place 4 4 #[(1, 1), (8, 8), (2, 2)] == { size := 24, align := 8, offsets := #[4, 8, 16] }
#guard pack #[(1, 1), (8, 8), (2, 2)] == { size := 16, align := 8, offsets := #[10, 0, 8] }

-- 32-bit pointers: point is header, x, y.
#guard match layoutsOn p32 with
  | .ok (L, point, named, pair) =>
    L.struct? point == some { size := 12, align := 4, offsets := #[4, 8] } &&
    -- label at 4, the point at 8 (12 bytes), tag at 20, w aligned to 8: 24.
    L.struct? named == some { size := 48, align := 8, offsets := #[4, 8, 20, 24] } &&
    L.struct? pair == some { size := 28, align := 4, offsets := #[4] } &&
    (L.fieldOffset named 1).toOption == some 20 &&
    (L.embedOffset named 0).toOption == some 8 &&
    (L.arrayOffset named 0).toOption == some 24 &&
    (L.extOffset named point).toOption == some 8 &&
    (L.extOffset point point).toOption == some 0 &&
    (L.extOffset point named).toOption.isNone &&
    (L.embedded pair).toOption == some #[(4, point, 2, 12)] &&
    L.array.size == 12 &&
    L.struct? TypeId.int == none
  | .error _ => false

-- 64-bit pointers: the header and the reference grow.
#guard match layoutsOn p64 with
  | .ok (L, point, named, _) =>
    L.struct? point == some { size := 16, align := 8, offsets := #[8, 12] } &&
    L.struct? named == some { size := 64, align := 8, offsets := #[8, 16, 32, 40] } &&
    L.array.size == 24
  | .error _ => false

-- Arrays: element sizes of references, integers and instances.
#guard match (do
    let (L, point, _, _) ← layoutsOn p32
    let (ts, ap, _) ← L.types.arrayOf point true
    let (ts, ab, _) ← ts.arrayOf u8 false
    let (ts, ar, _) ← ts.arrayOf point false
    let L := Layouts.make p32 ts
    return (← L.elementSize ap, ← L.elementSize ab, ← L.elementSize ar, ← L.instanceSize ap)) with
  | .ok r => r == ((12, 4), (1, 1), (4, 4), (12, 4))
  | .error _ => false

-- An embedded array instance (as lists embed their buffer) is a view: a
-- header, a pointer and a length, inline.
#guard match (do
    let (ts, a, _) := Types.init.lookupOrCreate "def::holder"
    let (ts, arr, _) ← ts.arrayOf u8 false
    let ts ← ts.open a
    let ts ← ts.addEmbed a "def::buf" arr
    let ts ← ts.addField a "def::n" TypeId.int
    let (ts, _) ← ts.close a
    let L := Layouts.make p32 ts
    return (L.struct? a, ← L.embedded a)) with
  | .ok (l, emb) => l == some { size := 20, align := 4, offsets := #[4, 16] } &&
      emb.map (·.1) == #[4]
  | .error _ => false
