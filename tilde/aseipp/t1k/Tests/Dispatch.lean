-- SPDX-FileCopyrightText: © 2026 Austin Seipp
-- SPDX-License-Identifier: Apache-2.0

import T1k.Dispatch

open T1k

/-- `A`, `B <: A`, `C <: A`, and `D <: B, C`. -/
def setup : Types × TypeId × TypeId × TypeId × TypeId := Id.run do
  let (ts, a, _) := Types.init.lookupOrCreate "def::A"
  let (ts, b, _) := ts.lookupOrCreate "def::B"
  let (ts, c, _) := ts.lookupOrCreate "def::C"
  let (ts, d, _) := ts.lookupOrCreate "def::D"
  let ts := (do
    let ts ← ts.addSuper b a
    let ts ← ts.addSuper c a
    let ts ← ts.addSuper d b
    ts.addSuper d c).toOption.get!
  return (ts, a, b, c, d)

def ts := setup.1
def A := setup.2.1
def B := setup.2.2.1
def C := setup.2.2.2.1
def D := setup.2.2.2.2
def O := TypeId.object

def reg (types : List TypeId) (fn : FnId) : Reg := { types := types.toArray, fn }
def res (regs : List Reg) (stack : List TypeId) : Option FnId :=
  (Dispatch.resolve ts "f" regs.toArray stack.toArray).toOption

-- The precision order.
#guard Dispatch.compare ts #[B] #[A] == .more
#guard Dispatch.compare ts #[A] #[B] == .less
#guard Dispatch.compare ts #[A] #[A] == .same
#guard Dispatch.compare ts #[B] #[C] == .incomparable
#guard Dispatch.compare ts #[O, B] #[B] == .more
#guard Dispatch.compare ts #[B] #[O, B] == .less
#guard Dispatch.compare ts #[O, A] #[B] == .incomparable
#guard Dispatch.compare ts #[] #[A] == .less

-- The NorthSec example: dispatch on every argument, the most precise wins.
def foo := [reg [A, A] 0, reg [A, B] 1, reg [B, A] 2, reg [B, B] 3]
#guard res foo [B, B] == some 3
#guard res foo [A, B] == some 1
#guard res foo [B, A] == some 2
#guard res foo [D, D] == some 3
#guard res foo [A] == none
#guard res foo [O, A, A] == some 0

-- Incomparable matches fail; a more precise one resolves them.
#guard res [reg [B] 0, reg [C] 1] [D] == none
#guard res [reg [B] 0, reg [C] 1, reg [D] 2] [D] == some 2
#guard res [reg [B] 0, reg [C] 1] [B] == some 0
-- Longer registrations are more precise; registration types do not need
-- to cover every argument.
#guard res [reg [O] 0, reg [O, O] 1] [A, A] == some 1
#guard res [reg [O] 0, reg [O, O] 1] [A] == some 0
#guard res [reg [] 0, reg [A] 1] [] == some 0
-- Several registrations of one function count once.
#guard res [reg [B] 0, reg [C] 0] [D] == some 0
#guard (Dispatch.resolve ts "g" #[] #[A]).toOption == none

-- The registry refuses duplicates.
#guard
  let r : Except String Registry := do
    let r ← ({} : Registry).register ts "f" (reg [A] 0)
    let r ← r.register ts "f" (reg [B] 1)
    r.register ts "f" { types := #[], fn := 2, immediate := true }
  match r with
  | .ok r =>
    r.immediate? "f" == some 2 && r.noArgs? "f" == some 2 &&
    (r.register ts "f" (reg [A] 3)).toOption.isNone &&
    (r.register ts "f" (reg [] 4)).toOption.isNone
  | .error _ => false
