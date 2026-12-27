-- SPDX-FileCopyrightText: © 2026 Austin Seipp
-- SPDX-License-Identifier: Apache-2.0

import T1k.Gen.Layout

open T1k Gen

-- What no program can observe. Layouts of structures, arrays and frames on
-- each target, storage sizes and cells are tested through the C that t1k
-- writes (tests/c/).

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

def layoutsOn (tg : Target) : Except String (Layouts × TypeId × TypeId × TypeId) := do
  let (ts, point, named, pair) ← setup
  return (Layouts.make tg ts, point, named, pair)

-- Every storage class has its own code, 0 to 10.
#guard (List.range 11).all fun c =>
  ([Sto.bool, Sto.int, Sto.ref] ++ IntKind.all.map Sto.word).any (·.code == c)

-- Targets that no --target names.
#guard (checkTarget { p32 with ptrBytes := 3 }).toOption.isNone
#guard (checkTarget { p32 with ptrAlign := 8 }).toOption.isNone

-- A structure is at offset 0 of itself, a base has no offset to its
-- extension, and basic types have no layout.
#guard match layoutsOn p32 with
  | .ok (L, point, named, _) =>
    (L.extOffset point point).toOption == some 0 &&
    (L.extOffset point named).toOption.isNone &&
    L.struct? TypeId.int == none
  | .error _ => false
