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
* `heap f pc`: allocated by compiled code, at opcode `pc` of function `f`
  (the allocation site), or held by an array that such an object views:
  `make` puts the elements of a heap array where the array is, so that a
  list's buffer goes with the list. Telling heap objects apart keeps them
  from sharing abstract contents: a read-only view made at one site does
  not make every view read-only, and `freeze` can tell the buffers of two
  sites apart. Sites are per function, not per node: a program the size
  of a compiler has thousands of nodes, and values that carried a region
  per node would make the analysis quadratic in them;
* `frame n k`: local instance (or local array) `k` of call-graph node `n`,
  which dies when that call returns;
* `arena n k`: allocated (`new-in`, `make-in`) in the arena that is local
  instance `k` of node `n`, which dies with it.

Booleans and integers have no region (`value`). An object also has a
capability, read-write or read-only (section 4.2): a read-only reference
cannot be written through, and what is read through it is read-only. A
`std::type` value also records which type it denotes, which `new` needs,
and an integer constant its value.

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

/-- A node of the call graph: a function analysed in one context. -/
abbrev NodeId := Nat

inductive Region
  | value
  | static
  /-- `fn` is a function's index (`FnId`). -/
  | heap (fn : Nat) (pc : Nat)
  | frame (node : NodeId) (slot : Nat)
  | arena (node : NodeId) (slot : Nat)
  deriving DecidableEq, Repr, Inhabited, Ord, Hashable

structure AVal where
  ty : TypeId
  region : Region := .value
  /-- Whether the reference is read-only. -/
  ro : Bool := false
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
    | .heap f pc => s!"heap({f},{pc})"
    | .frame n k => s!"frame({n},{k})"
    | .arena n k => s!"arena({n},{k})"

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

/-- Inserts in order: before the first greater value. -/
def insert (s : ASet) (v : AVal) : ASet :=
  if s.contains v then s
  else
    let i := (s.vals.findIdx? (v < ·)).getD s.vals.size
    { vals := s.vals.insertIdx! i v }

def subset (a b : ASet) : Bool := a.vals.all b.contains

/-- The set with every object read-only, as seen through a read-only
reference (or `readonly`). -/
def readonly (s : ASet) : ASet :=
  s.vals.foldl (fun acc v => acc.insert (if v.region == .value then v else { v with ro := true })) {}

/-- The set as seen through a reference whose capability is `ro`. -/
def through (ro : Bool) (s : ASet) : ASet := if ro then s.readonly else s

/-- The restricted type of a set, if it holds one. -/
def restrictedType? (s : ASet) : Option TypeId :=
  s.vals.find? (restricted ·.ty) |>.map (·.ty)

/-- The union of two sorted arrays from `i` and `j` on, after `acc`, in
one pass: where `b` holds a value `a` does not, it goes before the first
greater one, as `insert` would put it; inserting `b`'s values one at a
time into `a` costs a comparison with each of `a`'s for every one. -/
def mergeFrom (a b : Array AVal) (i j : Nat) (acc : Array AVal) : Array AVal :=
  if hi : i < a.size then
    if hj : j < b.size then
      if a[i] == b[j] then mergeFrom a b (i + 1) (j + 1) (acc.push a[i])
      else if a[i] < b[j] then mergeFrom a b (i + 1) j (acc.push a[i])
      else mergeFrom a b i (j + 1) (acc.push b[j])
    else mergeFrom a b (i + 1) j (acc.push a[i])
  else if hj : j < b.size then mergeFrom a b i (j + 1) (acc.push b[j])
  else acc
termination_by (a.size - i) + (b.size - j)

/-- How many values of the sorted array `b` from `j` on the sorted array
`a` from `i` on does not hold: what their union adds to `a`. -/
def extraFrom (a b : Array AVal) (i j : Nat) : Nat :=
  if hi : i < a.size then
    if hj : j < b.size then
      if a[i] == b[j] then extraFrom a b (i + 1) (j + 1)
      else if a[i] < b[j] then extraFrom a b (i + 1) j
      else extraFrom a b i (j + 1) + 1
    else 0
  else b.size - j
termination_by (a.size - i) + (b.size - j)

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
  -- Most joins add nothing: those allocate nothing either.
  let extra := extraFrom a.vals b.vals 0 0
  if extra == 0 then return a
  return { vals := mergeFrom a.vals b.vals 0 0 (Array.mkEmpty (a.vals.size + extra)) }

/-- Keeps the values whose type is `t` or a sub-type of it. -/
def filterSub (ts : Types) (s : ASet) (t : TypeId) : ASet :=
  { vals := s.vals.filter fun v => ts.isSubtype v.ty t }

def describe (ts : Types) (s : ASet) : String :=
  "{" ++ ", ".intercalate (s.vals.toList.map fun v =>
    match v.region with
    | .value => ts.name v.ty
    | r => s!"{ts.name v.ty}@{r}{if v.ro then " ro" else ""}") ++ "}"

end ASet

/-- The call node whose return ends a region's objects, if any. -/
def Region.owner? : Region → Option NodeId
  | .frame n _ | .arena n _ => some n
  | _ => none

/-- Whether objects of region `a` outlive those of region `b`, so that a
reference to an `a` object may be stored in a `b` object. `ancestor m n`
says whether call node `m` is `n` or one of its ancestors. -/
def outlives (ancestor : NodeId → NodeId → Bool) (a b : Region) : Bool :=
  match a.owner?, b.owner? with
  | none, _ => true
  | some n, some m => ancestor n m
  | some _, none => false

end T1k.Analysis
