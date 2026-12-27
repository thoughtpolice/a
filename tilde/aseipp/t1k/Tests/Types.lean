-- SPDX-FileCopyrightText: © 2026 Austin Seipp
-- SPDX-License-Identifier: Apache-2.0

import T1k.Types

open T1k

def mk (names : List String) : Types × List TypeId :=
  names.foldl (fun (ts, ids) n => let (ts, t, _) := ts.lookupOrCreate n; (ts, ids ++ [t]))
    (Types.init, [])

def run (f : Types → Except String Types) (ts : Types) : Option Types := (f ts).toOption

-- The basic types sit at their fixed indices.
#guard Types.init.lookup? "std::int" == some TypeId.int
#guard Types.init.lookup? "std::i64" == some (TypeId.ofKind .i64)
#guard Types.init.lookup? "std::any-array&" == some TypeId.anyArrayEmbed
#guard Types.init.infos.size == 14

-- Sub-typing: reflexive, object on top, transitive, acyclic.
#guard
  let (ts, ids) := mk ["def::a", "def::b", "def::c"]
  match ids with
  | [a, b, c] =>
    match (ts.addSuper b a >>= (·.addSuper c b)) with
    | .ok ts =>
      ts.isSubtype c a && ts.isSubtype c c && ts.isSubtype a TypeId.object &&
      !ts.isSubtype a c && (ts.addSuper a c).toOption.isNone
    | .error _ => false
  | _ => false

-- Basic types cannot be sub-typed or become sub-types.
#guard
  let (ts, ids) := mk ["def::a"]
  (ts.addSuper ids[0]! TypeId.int).toOption.isNone &&
  (ts.addSuper TypeId.int ids[0]!).toOption.isNone &&
  (ts.addSuper (TypeId.ofKind .u8) ids[0]!).toOption.isNone

-- Structures: elements only while open; offsets assigned on close.
#guard
  let (ts, ids) := mk ["def::foo", "def::bar"]
  let foo := ids[0]!
  let bar := ids[1]!
  let r : Except String (Types × Array TypeId) := do
    let ts ← ts.open bar
    let ts ← ts.addField bar "def::y" TypeId.int
    let ts ← ts.open foo
    let ts ← ts.addField foo "def::x" TypeId.int
    let ts ← ts.addFields foo "def::v" 12 (TypeId.ofKind .u8)
    let ts ← ts.addEmbed foo "def::q" bar
    let ts ← ts.addEmbeds foo "def::b" 5 bar
    let ts ← ts.addField foo "def::z" bar
    ts.close foo
  match r with
  | .ok (ts, closed) =>
    let i := ts.get foo
    closed == #[bar, foo] && i.state == .closed && i.numFields == 2 && i.numEmbeds == 1 &&
    i.numArrays == 2 && i.elts.map (·.off) == #[0, 0, 0, 1, 1] &&
    (ts.addField foo "def::w" TypeId.int).toOption.isNone
  | .error _ => false

-- Duplicate names, unopened types, and embedding basic types are refused.
#guard
  let (ts, ids) := mk ["def::foo"]
  let foo := ids[0]!
  (ts.addField foo "def::x" TypeId.int).toOption.isNone &&
  (do let ts ← ts.open foo; let ts ← ts.addField foo "def::x" TypeId.int
      ts.addField foo "def::x" TypeId.bool).toOption.isNone &&
  (do let ts ← ts.open foo; ts.addEmbed foo "def::e" TypeId.int).toOption.isNone

-- Embedding cycles and never-defined types are detected when closing.
#guard
  let (ts, ids) := mk ["def::a", "def::b", "def::c"]
  let a := ids[0]!
  let b := ids[1]!
  let c := ids[2]!
  let cyc : Except String _ := do
    let ts ← ts.open a; let ts ← ts.addEmbed a "def::x" b
    let ts ← ts.open b; let ts ← ts.addEmbed b "def::y" a
    ts.close a
  let undef : Except String _ := do
    let ts ← ts.open a; let ts ← ts.addEmbed a "def::x" c
    ts.close a
  cyc.toOption.isNone && undef.toOption.isNone

-- Extension paths, with a diamond making the shared base ambiguous.
#guard
  let (ts, ids) := mk ["def::A", "def::B", "def::C", "def::D"]
  let (a, b, c, d) := (ids[0]!, ids[1]!, ids[2]!, ids[3]!)
  let r : Except String Types := do
    let ts ← ts.open a; let ts ← ts.addField a "def::x" TypeId.int
    let ts ← ts.open b; let ts ← ts.addField b "def::bx" TypeId.int
    let ts ← ts.addExtension b a
    let ts ← ts.open c; let ts ← ts.addExtension c a
    let ts ← ts.open d; let ts ← ts.addExtension d b; let ts ← ts.addExtension d c
    return (← ts.close d).1
  match r with
  | .ok ts =>
    (ts.extPath b a).toOption == some #[0] && (ts.extPath d b).toOption == some #[0] &&
    (ts.extPath d c).toOption == some #[1] &&
    (ts.extPath d a).toOption.isNone && (ts.extPath a a).toOption == some #[] &&
    ts.isSubtype d a && (ts.extPath a b).toOption.isNone
  | .error _ => false

-- Array types are created once, closed, under the abstract roots.
#guard
  match Types.init.arrayOf (TypeId.ofKind .u8) false with
  | .ok (ts, t, true) =>
    ts.name t == "(std::u8 std::array)" && ts.isSubtype t TypeId.anyArray &&
    (match ts.arrayOf (TypeId.ofKind .u8) false with
     | .ok (_, t', false) => t' == t
     | _ => false) &&
    (ts.arrayOf TypeId.int true).toOption.isNone
  | _ => false
