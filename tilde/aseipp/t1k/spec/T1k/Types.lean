-- SPDX-FileCopyrightText: © 2026 Austin Seipp
-- SPDX-License-Identifier: MIT AND Apache-2.0

import Std.Data.HashMap
import T1k.Name
import T1k.Value

/-!
# Types

The type registry: every type by index and by name, with its state,
direct super-types and, for structures, its elements.

**Structures** go through the states of the bootstrap. A type is *named*
when its name is first mentioned (in a field declaration, say); `struct`
*opens* it, after which elements can be added; it is *closed* when it is
instantiated, when a structure embedding it closes, or explicitly. Closing
assigns element offsets (fields, embedded instances and embedded arrays are
numbered separately), closes the embedded types first (a type met again
while *closing* is an embedding cycle), and computes the *extension paths*:
for every type that the structure extends directly or indirectly, the
sequence of embedded-instance indices that leads to it, or nothing if it is
reached along two different paths (multiple extension of a common base,
which makes its accessors ambiguous on this type). A type that was named
but never opened cannot be closed.

**Sub-typing** is a DAG of direct super-type edges plus the implicit edge
from every type to `std::object`. Basic types cannot be sub-typed, nor
made strict sub-types of anything but `std::object`. An edge that would
close a cycle is refused.

**Arrays** of a type are created on demand, closed from the start. Every
array-of-references type is a sub-type of `std::any-array`, and every
array-of-instances type of `std::any-array&`, so that generic functions
over arrays (element-wise `=`, say) are written once, in the kernel.

**Arenas** (`docs/design.md`, section 4.1) are types too, created on demand:
`(n std::arena)` holds `n` bytes, and every arena type is a sub-type of
`std::any-arena`. An arena is only ever a local instance of a function,
whose allocations die with it: it cannot be embedded in a structure or an
array, nor created by `new`.

Ported from `XType.cs` of the T1 bootstrap (© 2019 Thomas Pornin, MIT;
see `LICENSE-T1.md`).
-/

namespace T1k

inductive TypeState
  | named | «open» | closing | closed
  deriving DecidableEq, Repr, Inhabited

/-- An element of a structure. -/
inductive EltKind
  /-- A field holding a value of the type or a sub-type. -/
  | field (ty : TypeId)
  /-- An embedded instance; `ext` for an extension (embedding plus sub-typing). -/
  | embed (ty : TypeId) (ext : Bool)
  /-- An embedded array of `n` fields. -/
  | fields (n : Nat) (ty : TypeId)
  /-- An embedded array of `n` instances. -/
  | embeds (n : Nat) (ty : TypeId)
  deriving DecidableEq, Repr, Inhabited

structure Elt where
  /-- The element's qualified name. -/
  name : String
  kind : EltKind
  /-- Set when closing: the index of a field among the fields, of an embedded
  instance among the embedded instances, or of an array (of fields or of
  instances) among the arrays. -/
  off : Nat := 0
  /-- The full name of each accessor, by prefix and suffix (`->` and `""`
  for `->x`), as completed where the structure was defined. An accessor
  missing here decorates `name`. -/
  accessors : Array (String × String × String) := #[]
  deriving Repr, Inhabited

/-- The prefixes and suffixes of the accessors of an element. -/
def EltKind.decorations : EltKind → List (String × String)
  | .field _ => [("", ""), ("->", ""), ("Z->", ""), ("", "?")]
  | .embed _ _ => [("", "&")]
  | .fields _ _ => [("", "@"), ("->", "@"), ("Z->", "@"), ("", "@?"), ("", "*")]
  | .embeds _ _ => [("", "@&"), ("", "*")]

/-- The name of the accessor of an element with a prefix and suffix. -/
def Elt.accessor (e : Elt) (pre suf : String) : String :=
  match e.accessors.find? fun (p, s, _) => p == pre && s == suf with
  | some (_, _, n) => n
  | none => Name.decorate pre e.name suf

inductive TypeKind
  /-- `std::object`, `std::bool`, `std::int`, the modular types, `std::type`,
  and the abstract array roots: no instances, no elements. -/
  | basic
  | struct
  | array (elem : TypeId) (embedded : Bool)
  /-- An arena of `cap` bytes. -/
  | arena (cap : Nat)
  deriving DecidableEq, Repr, Inhabited

structure TypeInfo where
  name : String
  kind : TypeKind
  state : TypeState
  /-- Whether other types may become sub-types of this one. -/
  allowsSub : Bool := true
  supers : Array TypeId := #[]
  elts : Array Elt := #[]
  numFields : Nat := 0
  numEmbeds : Nat := 0
  numArrays : Nat := 0
  /-- For each type this one extends: the path of embedded-instance indices
  to its instance, or `none` if it is extended more than once. -/
  extPaths : Array (TypeId × Option (Array Nat)) := #[]
  deriving Repr, Inhabited

/-- The type registry. -/
structure Types where
  infos : Array TypeInfo
  byName : Std.HashMap String TypeId
  /-- Sub-typing edges added by `addSuper`: with the number of types, what
  changes whenever the sub-typing may (`M.resolve`'s cache). -/
  edges : Nat := 0
  deriving Inhabited

namespace TypeId

/-- The abstract roots of array types (after the basic types). -/
def anyArray : TypeId := 12
def anyArrayEmbed : TypeId := 13
/-- The root of the arena types. -/
def anyArena : TypeId := 14

end TypeId

namespace Types

def get (ts : Types) (t : TypeId) : TypeInfo := ts.infos[t]!

def name (ts : Types) (t : TypeId) : String := (ts.get t).name

/-- The name of a structure element, for messages: the field or embedded
instance numbered `off`, or the array numbered `off`. -/
def eltName (ts : Types) (owner : TypeId) (off : Nat) (array : Bool) : String :=
  let e? := (ts.get owner).elts.find? fun e =>
    e.off == off && match e.kind with
      | .field _ | .embed .. => !array
      | _ => array
  e?.map (·.name) |>.getD s!"#{off}"

def lookup? (ts : Types) (n : String) : Option TypeId := ts.byName[n]?

/-- Adds a type; the caller has checked that the name is free. -/
def add (ts : Types) (info : TypeInfo) : Types × TypeId :=
  let t := ts.infos.size
  ({ ts with infos := ts.infos.push info, byName := ts.byName.insert info.name t }, t)

def modify (ts : Types) (t : TypeId) (f : TypeInfo → TypeInfo) : Types :=
  { ts with infos := ts.infos.modify t f }

/-- The registry with the basic types, at their fixed indices. -/
def init : Types :=
  let basic (n : String) (allowsSub : Bool) : TypeInfo :=
    { name := n, kind := .basic, state := .closed, allowsSub }
  let names : List (String × Bool) :=
    [("std::object", true), ("std::bool", false), ("std::int", false), ("std::type", false)] ++
    IntKind.all.map (fun k => ("std::" ++ k.name, false)) ++
    [("std::any-array", true), ("std::any-array&", true), ("std::any-arena", true)]
  names.foldl (fun ts (n, s) => (ts.add (basic n s)).1) { infos := #[], byName := {} }

/-- The type of a name, created in the named state if it is new. -/
def lookupOrCreate (ts : Types) (n : String) : Types × TypeId × Bool :=
  match ts.lookup? n with
  | some t => (ts, t, false)
  | none =>
    let (ts, t) := ts.add { name := n, kind := .struct, state := .named }
    (ts, t, true)

def isBasic (ts : Types) (t : TypeId) : Bool := (ts.get t).kind == .basic

def isArena (ts : Types) (t : TypeId) : Bool :=
  match (ts.get t).kind with
  | .arena _ => true
  | _ => false

/-- Whether instances of the type can be embedded (and created by `new`):
not basic types, nor arenas, which are only local instances. -/
def isEmbeddable (ts : Types) (t : TypeId) : Bool := !ts.isBasic t && !ts.isArena t

def isArray (ts : Types) (t : TypeId) : Bool :=
  match (ts.get t).kind with
  | .array .. => true
  | _ => false

/-! ## Sub-typing -/

/-- Whether `a` is a sub-type of `b`: reflexive, `std::object` on top, and
the transitive closure of the super-type edges. A depth-first search with
the number of types as fuel, which bounds the length of any path in the
DAG. -/
def isSubtype (ts : Types) (a b : TypeId) : Bool :=
  b == TypeId.object || go (ts.infos.size + 1) [a] []
where
  go : Nat → List TypeId → List TypeId → Bool
    | 0, _, _ => false
    | _, [], _ => false
    | fuel + 1, t :: todo, seen =>
      if t == b then true
      else if seen.contains t then go fuel todo seen
      else go fuel ((ts.get t).supers.toList ++ todo) (t :: seen)

/-- Makes `sub` a sub-type of `super`. -/
def addSuper (ts : Types) (sub super : TypeId) : Except String Types := do
  if ts.isSubtype sub super then return ts
  if !(ts.get super).allowsSub then
    throw s!"type {ts.name super} cannot have sub-types"
  if ts.isBasic sub then
    throw s!"basic type {ts.name sub} cannot become a sub-type of {ts.name super}"
  if ts.isSubtype super sub then
    throw s!"sub-typing cycle: {ts.name super} is already a sub-type of {ts.name sub}"
  return { ts.modify sub fun i => { i with supers := i.supers.push super } with edges := ts.edges + 1 }

/-! ## Structures -/

/-- Opens a named type for elements; reopening an open type is allowed. -/
def «open» (ts : Types) (t : TypeId) : Except String Types :=
  match (ts.get t).state with
  | .named => .ok (ts.modify t fun i => { i with state := .open })
  | .open => .ok ts
  | _ => .error s!"cannot reopen type {ts.name t}"

def addElt (ts : Types) (t : TypeId) (e : Elt) : Except String Types := do
  let i := ts.get t
  let fail (why : String) : Except String Types :=
    throw s!"cannot add element {e.name} to type {i.name}: {why}"
  match i.state with
  | .named => fail "type is not open"
  | .closing | .closed => fail "type is closed"
  | .open =>
    if i.elts.any (·.name == e.name) then fail "duplicate element name"
    else
      match e.kind with
      | .embed et _ | .embeds _ et =>
        if !ts.isEmbeddable et then fail s!"cannot embed type {ts.name et}" else
        return ts.modify t fun i => { i with elts := i.elts.push e }
      | _ => return ts.modify t fun i => { i with elts := i.elts.push e }

def addField (ts : Types) (t : TypeId) (n : String) (ft : TypeId) : Except String Types :=
  ts.addElt t { name := n, kind := .field ft }

def addEmbed (ts : Types) (t : TypeId) (n : String) (et : TypeId) : Except String Types :=
  ts.addElt t { name := n, kind := .embed et false }

def addFields (ts : Types) (t : TypeId) (n : String) (size : Nat) (ft : TypeId) :
    Except String Types :=
  if size == 0 then .error "array size must be positive"
  else ts.addElt t { name := n, kind := .fields size ft }

def addEmbeds (ts : Types) (t : TypeId) (n : String) (size : Nat) (et : TypeId) :
    Except String Types :=
  if size == 0 then .error "array size must be positive"
  else ts.addElt t { name := n, kind := .embeds size et }

/-- `&& base`: embeds `base` under its own name and makes `t` a sub-type. -/
def addExtension (ts : Types) (t base : TypeId) : Except String Types := do
  if (ts.get t).state != .open then
    throw s!"cannot extend type {ts.name t}: it is not open"
  let ts ← ts.addSuper t base
  ts.addElt t { name := ts.name base, kind := .embed base true }

/-- Extension paths of a type, from those of the types it extends. -/
def extPathsOf (ts : Types) (elts : Array Elt) : Array (TypeId × Option (Array Nat)) :=
  elts.foldl (init := #[]) fun acc e =>
    match e.kind with
    | .embed base true =>
      let set (acc : Array (TypeId × Option (Array Nat))) (target : TypeId)
          (p : Option (Array Nat)) :=
        match acc.findIdx? (·.1 == target) with
        | some j => acc.set! j (target, none)
        | none => acc.push (target, p)
      let acc := set acc base (some #[e.off])
      (ts.get base).extPaths.foldl (init := acc) fun acc (target, p) =>
        set acc target (p.map (#[e.off] ++ ·))
    | _ => acc

/-- Closes a type and, first, every type it embeds. Returns the types that
became closed, in the order they did, so that the caller can register their
accessors. `fuel` bounds the embedding depth, which cannot exceed the number
of types without a cycle being detected first. -/
def close (ts : Types) (t : TypeId) : Except String (Types × Array TypeId) :=
  go (ts.infos.size + 1) ts #[] t
where
  go : Nat → Types → Array TypeId → TypeId → Except String (Types × Array TypeId)
    | 0, _, _, t => .error s!"embedding too deep at type {ts.name t}"
    | fuel + 1, ts, done, t => do
      let i := ts.get t
      match i.state with
      | .closed => return (ts, done)
      | .closing => throw s!"embedding cycle through type {i.name}"
      | .named => throw s!"type {i.name} was referenced but never defined"
      | .open =>
        let mut ts := ts.modify t fun i => { i with state := .closing }
        let mut done := done
        let mut elts : Array Elt := #[]
        let mut nf := 0
        let mut ne := 0
        let mut na := 0
        for e in i.elts do
          match e.kind with
          | .field _ => elts := elts.push { e with off := nf }; nf := nf + 1
          | .fields _ _ => elts := elts.push { e with off := na }; na := na + 1
          | .embed et _ =>
            (ts, done) ← go fuel ts done et
            elts := elts.push { e with off := ne }; ne := ne + 1
          | .embeds _ et =>
            (ts, done) ← go fuel ts done et
            elts := elts.push { e with off := na }; na := na + 1
        let paths := ts.extPathsOf elts
        ts := ts.modify t fun i =>
          { i with state := .closed, elts, numFields := nf, numEmbeds := ne, numArrays := na,
                   extPaths := paths }
        return (ts, done.push t)

/-- The embedded-instance path from an instance of `t` to its part of type
`target`: empty if they are the same type, an error if `t` does not extend
`target` or extends it ambiguously. -/
def extPath (ts : Types) (t target : TypeId) : Except String (Array Nat) :=
  if t == target then .ok #[]
  else match (ts.get t).extPaths.find? (·.1 == target) with
    | some (_, some p) => .ok p
    | some (_, none) =>
      .error s!"type {ts.name t} extends type {ts.name target} ambiguously"
    | none => .error s!"type {ts.name t} does not extend type {ts.name target}"

/-! ## Arrays -/

/-- The name of an array type: `(T std::array)` or `(T std::array&)`. -/
def arrayName (ts : Types) (elem : TypeId) (embedded : Bool) : String :=
  s!"({ts.name elem} {if embedded then "std::array&" else "std::array"})"

/-- The array type of an element type, created if needed; the flag says it
is new, in which case the caller registers its accessors. -/
def arrayOf (ts : Types) (elem : TypeId) (embedded : Bool) :
    Except String (Types × TypeId × Bool) := do
  let n := ts.arrayName elem embedded
  match ts.lookup? n with
  | some t =>
    match (ts.get t).kind with
    | .array e emb =>
      if e == elem && emb == embedded then return (ts, t, false)
      else throw s!"type {n} exists and is not that array type"
    | _ => throw s!"type {n} exists and is not an array type"
  | none =>
    if embedded && !ts.isEmbeddable elem then
      throw s!"type {ts.name elem} cannot be embedded"
    let root := if embedded then TypeId.anyArrayEmbed else TypeId.anyArray
    let (ts, t) := ts.add
      { name := n, kind := .array elem embedded, state := .closed, supers := #[root] }
    return (ts, t, true)

/-- The arena type of `cap` bytes, created if needed; the flag says it is
new. The capacity is a positive multiple of 8, the granule that arenas
allocate by (`t1k_arena_alloc`, `rt/t1k.h`). -/
def arenaOf (ts : Types) (cap : Int) : Except String (Types × TypeId × Bool) := do
  unless 0 < cap && cap % 8 == 0 do
    throw s!"arena capacity {cap} is not a positive multiple of 8"
  let n := s!"({cap} std::arena)"
  match ts.lookup? n with
  | some t => return (ts, t, false)
  | none =>
    let (ts, t) := ts.add { name := n, kind := .arena cap.toNat, state := .closed,
                            allowsSub := false, supers := #[TypeId.anyArena] }
    return (ts, t, true)

/-- Gives a type a second name (`std::string` for `(std::u8 std::array)`). -/
def alias (ts : Types) (n : String) (t : TypeId) : Types :=
  { ts with byName := ts.byName.insert n t }

end Types

end T1k
