-- SPDX-FileCopyrightText: © 2026 Austin Seipp
-- SPDX-License-Identifier: Apache-2.0

import Std.Data.HashMap
import T1k.Gen.Layout
import T1k.Machine

/-!
# Static data

Objects created while interpreting and reachable from compiled code become
`const` C data with the layouts of `T1k.Gen.Layout` (`docs/design.md`,
section 6.1). The interpreter's heap keeps embedded instances and the
storage of arrays as objects of their own; in C they are inline, so every
reachable object gets a *home*, the C expression that designates it:

* a structure or array instance that nothing embeds is a top-level object
  `t1o_N`;
* the storage of an array that no structure embeds is a C array `t1c_N`;
* an embedded instance, or the storage of an embedded array, is a member
  of its owner's home, `.mJ` for element `J`, indexed `[K]` within an
  embedded array of instances or the storage of an array of instances.

A view designates storage by its home and an offset.
-/

namespace T1k.Gen

/-- Where a static object is in the C file: a top-level object or storage,
or a member (element `elt` of a structure of type `ty`), or a position. -/
inductive Home
  | top (a : Addr)
  | chunk (c : Addr)
  | member (owner : Home) (ty : TypeId) (elt : Nat)
  | index (h : Home) (k : Nat)
  deriving Inhabited, Repr, BEq

/-- How an object is held by another. -/
inductive Owner
  /-- Element `elt` of a structure of type `ty`, at position `k` if it is an
  array. -/
  | elt (o : Addr) (ty : TypeId) (elt : Nat) (k : Option Nat)
  /-- Position `k` of the storage of an array of instances. -/
  | slot (c : Addr) (k : Nat)
  deriving Inhabited, Repr

/-- The static objects of a program. -/
structure Image where
  /-- Every reachable structure, array instance and storage, in the order
  found. -/
  objs : Array Addr := #[]
  owners : Std.HashMap Addr Owner := {}
  /-- For storage: its element type and whether it holds instances. -/
  chunks : Std.HashMap Addr (TypeId × Bool) := {}
  deriving Inhabited

namespace Image

/-- Collects the objects reachable from some roots, each once, with their
owners. The fuel, the square of the heap's size, bounds the pushes. -/
def collect (m : Machine) (roots : List Addr) : Except String Image := do
  let h := m.heap
  let ts := m.types
  let n := h.objs.size
  let mut img : Image := {}
  let mut seen : Std.HashMap Addr Unit := {}
  let mut todo := roots
  for _ in [0:n * n + roots.length + 1] do
    match todo with
    | [] => return img
    | a :: rest =>
      todo := rest
      if seen.contains a then continue
      seen := seen.insert a ()
      img := { img with objs := img.objs.push a }
      let refs (slots : Array Slot) : List Addr :=
        slots.toList.filterMap fun | some (.ref r _) => some r | _ => none
      match ← h.get a with
      | .struct t fields embeds arrays =>
        todo := refs fields ++ todo
        let elts := (ts.get t).elts
        for j in [0:elts.size] do
          let e := elts[j]!
          match e.kind with
          | .embed _ _ =>
            let x := embeds[e.off]!
            img := { img with owners := img.owners.insert x (.elt a t j none) }
            todo := x :: todo
          | .fields _ ft =>
            let c := arrays[e.off]!
            img := { img with owners := img.owners.insert c (.elt a t j none),
                              chunks := img.chunks.insert c (ft, false) }
            todo := c :: todo
          | .embeds _ et =>
            let c := arrays[e.off]!
            let xs := refs (← h.chunkSlots c)
            img := { img with owners := img.owners.insert c (.elt a t j none),
                              chunks := img.chunks.insert c (et, true) }
            for k in [0:xs.length] do
              img := { img with owners := img.owners.insert xs[k]! (.elt a t j (some k)) }
            -- The storage is the member itself; its instances are visited here.
            seen := seen.insert c ()
            todo := xs ++ todo
          | .field _ => pure ()
      | .array t view =>
        if let some v := view then
          match (ts.get t).kind with
          | .array e emb =>
            unless img.chunks.contains v.chunk do
              img := { img with chunks := img.chunks.insert v.chunk (e, emb) }
            todo := v.chunk :: todo
          | _ => throw "array of a non-array type"
      | .arena t _ =>
        throw s!"an arena ({ts.name t}) made while interpreting cannot be part of compiled code"
      -- Not shown by `get`, and holding no references anyway.
      | .bytes _ => pure ()
      | .chunk slots =>
        match img.chunks[a]? with
        | some (_, true) =>
          let xs := refs slots
          for k in [0:xs.length] do
            unless img.owners.contains xs[k]! do
              img := { img with owners := img.owners.insert xs[k]! (.slot a k) }
          todo := xs ++ todo
        | _ => todo := refs slots ++ todo
  throw "static data walk did not finish"

/-- The home of an object; `fuel` bounds the nesting. -/
def home (img : Image) (a : Addr) : Home :=
  go (img.objs.size + 1) a
where
  go : Nat → Addr → Home
    | 0, a => .top a
    | fuel + 1, a =>
      match img.owners[a]? with
      | some (.elt o t j none) => .member (go fuel o) t j
      | some (.elt o t j (some k)) => .index (.member (go fuel o) t j) k
      | some (.slot c k) => .index (go fuel c) k
      | none => if img.chunks.contains a then .chunk a else .top a

/-- Whether an object is defined at the top level of the C file. -/
def isTop (img : Image) (a : Addr) : Bool := !img.owners.contains a

/-- The top-level object or storage that holds an object. -/
def topOf (img : Image) (a : Addr) : Addr :=
  go (img.objs.size + 1) a
where
  go : Nat → Addr → Addr
    | 0, a => a
    | fuel + 1, a =>
      match img.owners[a]? with
      | some (.elt o _ _ _) | some (.slot o _) => go fuel o
      | none => a

end Image

/-- A C integer constant of a class. -/
def cNum (tg : Target) (s : Sto) (n : Int) : String :=
  match s.kind? tg with
  | some k =>
    if k.width == 64 then
      if k.signed then
        if n == -(2 ^ 63 : Int) then "(-INT64_C(9223372036854775807) - 1)" else s!"INT64_C({n})"
      else s!"UINT64_C({n})"
    else if k.width == 32 then
      if k.signed then
        if n == -(2 ^ 31 : Int) then "(-2147483647 - 1)" else toString n
      else s!"{n}u"
    else toString n
  | none => "0"

/-- The C type of a slot of a class. -/
def cType (tg : Target) (s : Sto) : String :=
  match s.kind? tg with
  | some k => if k.signed then s!"int{k.width}_t" else s!"uint{k.width}_t"
  | none => "void *"

end T1k.Gen
