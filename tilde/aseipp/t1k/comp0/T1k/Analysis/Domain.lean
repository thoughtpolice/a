-- SPDX-FileCopyrightText: © 2026 Austin Seipp
-- SPDX-License-Identifier: MIT AND Apache-2.0

import T1k.Types

/-!
# The abstract domain of the flow analysis

The analysis runs every function reachable from the entry points on
abstract values. An abstract value says what a run-time value may be: its
type, and, for an object, its *region*, the allocation point of
`docs/design.md` section 4.1:

* `static`: created while interpreting, emitted as constant data;
* `heap`: allocated by compiled code;
* `frame n k`: local instance (or local array) `k` of call-tree node `n`,
  which dies when that call returns.

Booleans and integers have no region (`value`). A `std::type` value also
records which type it denotes, which `new` needs, and an integer constant
its value.

A slot (a stack entry, a local, a field) holds a *set* of abstract values,
the ones it may hold over all executions reaching that point. Sets are
sorted arrays without duplicates, so that equal sets are equal arrays.
Booleans, `std::int` and each modular type have their own storage size
in compiled code (they are *restricted*), so a set holding one of them
holds nothing else: joining it with anything different is the analysis
error *forbidden merge*. The empty set means "nothing yet", which is also
how the analysis says a slot is unreachable.

Ported from `CCType.cs` of the T1 bootstrap (© 2019 Thomas Pornin, MIT;
see `LICENSE-T1.md`).
-/

namespace T1k.Analysis

/-- A node of the call tree. -/
abbrev NodeId := Nat

inductive Region
  | value
  | static
  | heap
  | frame (node : NodeId) (slot : Nat)
  deriving DecidableEq, Repr, Inhabited, Ord, Hashable

structure AVal where
  ty : TypeId
  region : Region := .value
  /-- For a `std::type` value, the type it denotes, when known. -/
  ofType : Option TypeId := none
  /-- For a `std::int`, its value when it is a constant (what `pick` and
  `roll` need to know the shape of the stack). -/
  lit : Option Int := none
  deriving DecidableEq, Repr, Inhabited, Ord, Hashable

instance : LT AVal := ltOfOrd
instance : ToString Region where
  toString
    | .value => "value"
    | .static => "static"
    | .heap => "heap"
    | .frame n k => s!"frame({n},{k})"

/-- Whether values of this type need storage of their own: booleans and
integers. -/
def restricted (t : TypeId) : Bool :=
  t == TypeId.bool || t == TypeId.int || (TypeId.kind? t).isSome

/-- A set of abstract values, sorted, without duplicates. -/
structure ASet where
  vals : Array AVal := #[]
  deriving DecidableEq, Repr, Inhabited, Hashable

namespace ASet

def empty : ASet := {}

def single (v : AVal) : ASet := { vals := #[v] }

def ofType (t : TypeId) : ASet := single { ty := t }

def isEmpty (s : ASet) : Bool := s.vals.isEmpty

def types (s : ASet) : Array TypeId := (s.vals.map (·.ty)).toList.eraseDups.toArray

def contains (s : ASet) (v : AVal) : Bool := s.vals.contains v

/-- Inserts in order. -/
def insert (s : ASet) (v : AVal) : ASet :=
  if s.contains v then s
  else { vals := (s.vals.push v).qsort (· < ·) }

def subset (a b : ASet) : Bool := a.vals.all b.contains

/-- The restricted type of a set, if it holds one. -/
def restrictedType? (s : ASet) : Option TypeId :=
  s.vals.find? (restricted ·.ty) |>.map (·.ty)

/-- The union of two sets, or the forbidden-merge error, which names the
types (`ts`). -/
def join (ts : Types) (a b : ASet) : Except String ASet := do
  if a.isEmpty then return b
  if b.isEmpty then return a
  let names (s : ASet) := ", ".intercalate (s.types.toList.map ts.name)
  match a.restrictedType?, b.restrictedType? with
  | some x, some y =>
    if x != y then throw s!"forbidden merge of types {ts.name x} and {ts.name y}"
  | some x, none => throw s!"forbidden merge of restricted type {ts.name x} with {names b}"
  | none, some y => throw s!"forbidden merge of restricted type {ts.name y} with {names a}"
  | none, none => pure ()
  return b.vals.foldl insert a

/-- Keeps the values whose type is `t` or a sub-type of it. -/
def filterSub (ts : Types) (s : ASet) (t : TypeId) : ASet :=
  { vals := s.vals.filter fun v => ts.isSubtype v.ty t }

def describe (ts : Types) (s : ASet) : String :=
  "{" ++ ", ".intercalate (s.vals.toList.map fun v =>
    match v.region with
    | .value => ts.name v.ty
    | r => s!"{ts.name v.ty}@{r}") ++ "}"

end ASet

/-- Whether objects of region `a` outlive those of region `b`, so that a
reference to an `a` object may be stored in a `b` object. `ancestor m n`
says whether call node `m` is `n` or one of its ancestors. -/
def outlives (ancestor : NodeId → NodeId → Bool) : Region → Region → Bool
  | .value, _ | .static, _ | .heap, _ => true
  | .frame n _, .frame m _ => ancestor n m
  | .frame .., _ => false

end T1k.Analysis
