-- SPDX-FileCopyrightText: © 2026 Austin Seipp
-- SPDX-License-Identifier: MIT AND Apache-2.0

import Std.Data.HashMap
import T1k.Types

/-!
# Function registration and dispatch

A function is only ever called by name. It is *registered* under a name
with a list of parameter types, written in stack order (the last one is
the top of the stack), and several functions may share a name.

A call keeps the registrations under its name that *match* the run-time
types of the stack: a registration with n types matches if the stack holds
at least n values and the type of each of the top n values is a sub-type
of the corresponding registered type. Among the matches it calls the *most
precise* one. Registration f (types r_m ... r_1) is at least as precise as
g (types s_n ... s_1) if m ≥ n and r_i is a sub-type of s_i for i ≤ n. If
no match is more precise than all the others, the call fails, whether
because nothing matches or because several matches are incomparable.

Registering a second function under the same name and the same types is an
error, so two distinct registrations are never equally precise. Immediate
functions have no parameter types and an extra flag; the interpreter runs
them as soon as it reads their name.

Registration types only route calls: they say nothing about how many values
a function takes or returns.

Ported from `Function.cs` of the T1 bootstrap (© 2019 Thomas Pornin, MIT;
see `LICENSE-T1.md`).
-/

namespace T1k

/-- A function, as an index into the machine's function table. -/
abbrev FnId := Nat

structure Reg where
  /-- Parameter types in stack order: the last is the top of the stack. -/
  types : Array TypeId
  fn : FnId
  immediate : Bool := false
  deriving DecidableEq, Repr, Inhabited

/-- How two registrations compare in precision. -/
inductive Prec
  /-- The same parameter types. -/
  | same
  /-- The first is strictly more precise. -/
  | more
  /-- The second is strictly more precise. -/
  | less
  | incomparable
  deriving DecidableEq, Repr

namespace Dispatch

/-- Compares two parameter lists, the precision order of the specification:
the common top part pairwise by sub-typing, then the longer list is the
more precise one, unless the common part already disagrees. -/
def compare (ts : Types) (a b : Array TypeId) : Prec := Id.run do
  let n := Nat.min a.size b.size
  let mut r := Prec.same
  for i in [0:n] do
    let x := a[a.size - 1 - i]!
    let y := b[b.size - 1 - i]!
    let le := ts.isSubtype x y
    let ge := ts.isSubtype y x
    if le && ge then continue
    else if le then
      if r == .less then return .incomparable
      r := .more
    else if ge then
      if r == .more then return .incomparable
      r := .less
    else return .incomparable
  if a.size < b.size then
    if r == .same then return .less
    if r == .more then return .incomparable
  else if a.size > b.size then
    if r == .same then return .more
    if r == .less then return .incomparable
  return r

/-- Whether a registration matches the types of the top of the stack
(given in stack order, top last). -/
def applies (ts : Types) (r : Reg) (stack : Array TypeId) : Bool :=
  let n := r.types.size
  let m := stack.size
  n ≤ m && (List.range n).all fun i => ts.isSubtype stack[m - 1 - i]! r.types[n - 1 - i]!

/-- The registrations that match and that no other match is more precise
than. A single survivor is more precise than every other match. -/
def maximal (ts : Types) (regs : Array Reg) (stack : Array TypeId) : Array Reg :=
  let survivors := regs.foldl (init := #[]) fun acc r =>
    if !applies ts r stack then acc
    else
      let acc := acc.filter fun s => compare ts s.types r.types != .less
      if acc.any fun s => compare ts s.types r.types == .more then acc else acc.push r
  -- Several registrations of one function count once.
  survivors.foldl (init := #[]) fun acc r =>
    if acc.any (·.fn == r.fn) then acc else acc.push r

/-- The longest parameter list among registrations, which bounds how many
stack types a call needs to look at. -/
def maxArity (regs : Array Reg) : Nat :=
  regs.foldl (fun n r => Nat.max n r.types.size) 0

def describeTypes (ts : Types) (xs : Array TypeId) : String :=
  if xs.isEmpty then "<nothing>" else " ".intercalate (xs.toList.map ts.name)

/-- Resolves a call of `name` on a stack whose top types are `stack`. -/
def resolve (ts : Types) (name : String) (regs : Array Reg) (stack : Array TypeId) :
    Except String FnId :=
  if regs.isEmpty then .error s!"no such function: {name}"
  else match maximal ts regs stack with
    | #[r] => .ok r.fn
    | #[] => .error s!"no matching function for call {name} on: {describeTypes ts stack}"
    | rs =>
      .error (s!"ambiguous call {name} on: {describeTypes ts stack}; candidates:" ++
        String.join (rs.toList.map fun r => "\n   " ++ describeTypes ts r.types))

end Dispatch

/-- The registrations of every function name. -/
structure Registry where
  byName : Std.HashMap String (Array Reg) := {}
  /-- Registrations made, which changes whenever a resolution may
  (`M.resolve`'s cache). -/
  count : Nat := 0
  deriving Inhabited

namespace Registry

def get (r : Registry) (name : String) : Array Reg := r.byName.getD name #[]

/-- Registers a function. Registering the same name with the same types
twice is an error; so is an immediate function where a function without
parameters exists, and the converse. -/
def register (r : Registry) (ts : Types) (name : String) (reg : Reg) : Except String Registry := do
  let regs := r.get name
  for old in regs do
    if Dispatch.compare ts old.types reg.types == .same then
      throw s!"duplicate registration of {name} with types: {Dispatch.describeTypes ts reg.types}"
  return { byName := r.byName.insert name (regs.push reg), count := r.count + 1 }

/-- The immediate function of a name, if any. -/
def immediate? (r : Registry) (name : String) : Option FnId :=
  (r.get name).find? (·.immediate) |>.map (·.fn)

/-- The function registered under a name with no parameter types. -/
def noArgs? (r : Registry) (name : String) : Option FnId :=
  (r.get name).find? (·.types.isEmpty) |>.map (·.fn)

end Registry

end T1k
