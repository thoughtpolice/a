-- SPDX-FileCopyrightText: © 2026 Austin Seipp
-- SPDX-License-Identifier: Apache-2.0

import T1k.Types

open T1k

-- What no program can observe. Sub-typing, structures, embedding,
-- extension and array types are tested by the shared tests (tests/types/).

def mk (names : List String) : Types × List TypeId :=
  names.foldl (fun (ts, ids) n => let (ts, t, _) := ts.lookupOrCreate n; (ts, ids ++ [t]))
    (Types.init, [])

-- The basic types, and nothing else, exist from the start.
#guard Types.init.infos.size == 15

-- Elements, counted by kind, get their offsets when the structure closes,
-- which closes what it embeds first.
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
    i.numArrays == 2 && i.elts.map (·.off) == #[0, 0, 0, 1, 1]
  | .error _ => false

-- A type that was named but never opened takes no elements.
#guard
  let (ts, ids) := mk ["def::foo"]
  (ts.addField ids[0]! "def::x" TypeId.int).toOption.isNone
