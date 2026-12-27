-- SPDX-FileCopyrightText: © 2026 Austin Seipp
-- SPDX-License-Identifier: Apache-2.0

import T1k.Dispatch

open T1k

-- What no program can observe. Resolution, the precision order and the
-- registry's refusals are tested by the shared tests (tests/dispatch/).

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
def B := setup.2.2.1
def C := setup.2.2.2.1
def D := setup.2.2.2.2

def reg (types : List TypeId) (fn : FnId) : Reg := { types := types.toArray, fn }
def res (regs : List Reg) (stack : List TypeId) : Option FnId :=
  (Dispatch.resolve ts "f" regs.toArray stack.toArray).toOption

-- Several registrations of one function count once (every registration a
-- program makes is a function of its own).
#guard res [reg [B] 0, reg [C] 0] [D] == some 0
