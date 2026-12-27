-- SPDX-FileCopyrightText: © 2026 Austin Seipp
-- SPDX-License-Identifier: Apache-2.0

import T1k.Machine

open T1k

/-- A bare machine with the string type created. -/
def bare : Machine :=
  let init : M Unit := do
    let s ← M.arrayType (TypeId.ofKind .u8) false
    let o ← M.arrayType TypeId.object false
    modify fun m => { m with strType := s, objArrayType := o }
  match init.run default with
  | .ok (_, m) => m
  | .error _ => default

/-- Runs primitives on a stack (bottom first) and returns the stack. -/
def run (ps : List Prim) (init : List Value) (m : Machine := bare) : Option (List Value) :=
  let go : M Unit := do
    for v in init do M.push v
    for p in ps do M.runtime p
  match go.run m with
  | .ok (_, m) => some m.stack.toList
  | .error _ => none

def i (n : Int) : Value := .int n
def u8 (n : Int) : Value := Value.ofInt .u8 n

-- Stack shuffles.
#guard run [.dup] [i 1] == some [i 1, i 1]
#guard run [.swap] [i 1, i 2] == some [i 2, i 1]
#guard run [.over] [i 1, i 2] == some [i 1, i 2, i 1]
#guard run [.rot] [i 1, i 2, i 3] == some [i 2, i 3, i 1]
#guard run [.nrot] [i 1, i 2, i 3] == some [i 3, i 1, i 2]
#guard run [.pick] [i 1, i 2, i 3, i 2] == some [i 1, i 2, i 3, i 1]
#guard run [.roll] [i 1, i 2, i 3, i 2] == some [i 2, i 3, i 1]
#guard run [.drop] [] == none

-- Arithmetic dispatches on the operand kinds; mismatched kinds fail.
#guard run [.intBin .add] [i 2, i 3] == some [i 5]
#guard run [.intBin .add] [i 2147483647, i 1] == none
#guard run [.wordBin .u8 .add] [u8 200, u8 100] == some [u8 44]
#guard run [.wordBin .u8 .add] [u8 1, i 1] == none
#guard run [.intDivMod] [i (-7), i 2] == some [i (-3), i (-1)]
#guard run [.wordShift .u8 .shl] [u8 1, i 3] == some [u8 8]
#guard run [.conv (some .i8) none] [Value.ofInt .i8 (-5)] == some [i (-5)]
#guard run [.conv none (some .u8)] [i 300] == some [u8 44]
#guard run [.conv (some .u32) none] [Value.ofInt .u32 0xFFFFFFFF] == none
#guard run [.mulHL .u8] [u8 200, u8 200] == some [u8 156, u8 64]
#guard run [.eq] [i 1, i 1] == some [.bool true]
#guard run [.eq] [i 1, Value.ofInt .i32 1] == some [.bool false]

-- Arrays: make, write, read, sub-views, bounds, initial values.
def u8arr : TypeId := bare.strType
#guard run [.new, .arrMake u8arr, .arrLength u8arr] [i 4, .type u8arr] == some [i 4]
#guard
  match (do
    M.push (i 4); M.push (.type u8arr); M.runtime .new; M.runtime (.arrMake u8arr)
    let a ← M.pop
    M.push (u8 7); M.push (i 2); M.push a; M.runtime (.arrPut u8arr)
    M.push (i 2); M.push a; M.runtime (.arrGet u8arr)
    M.push (i 0); M.push a; M.runtime (.arrGet u8arr)
    -- A view of elements 1..3 sees the write at index 1.
    M.push (.type u8arr); M.runtime .new
    let v ← M.pop
    M.push (i 1); M.push (i 3); M.push a; M.push v; M.runtime (.arrSub u8arr)
    M.push (i 1); M.push v; M.runtime (.arrGet u8arr)
    M.push (i 3); M.push v; M.runtime (.arrGet u8arr)).run bare with
  | .ok _ => false
  | .error e => e.startsWith "array index 3 out of bounds"
#guard
  match (do
    M.push (i 4); M.push (.type u8arr); M.runtime .new; M.runtime (.arrMake u8arr)
    let a ← M.pop
    M.push (u8 7); M.push (i 2); M.push a; M.runtime (.arrPut u8arr)
    M.push (.type u8arr); M.runtime .new
    let v ← M.pop
    M.push (i 1); M.push (i 3); M.push a; M.push v; M.runtime (.arrSub u8arr)
    M.push (i 1); M.push v; M.runtime (.arrGet u8arr)
    M.push (i 0); M.push a; M.runtime (.arrGet u8arr)).run bare with
  | .ok (_, m) => m.stack == #[u8 7, u8 0]
  | .error _ => false

-- Strings concatenate and print as bytes.
#guard
  match (do
    M.push (← M.newString "foo".toUTF8); M.push (← M.newString "bar".toUTF8)
    M.runtime .strConcat; M.runtime .println; M.push (i 42); M.runtime .print).run bare with
  | .ok (_, m) => m.out == "foobar\n42".toUTF8
  | .error _ => false

-- Nested stacks are private.
#guard
  match (do M.push (i 1); M.pushMark; M.push (i 2); let d ← M.depth
            let xs ← M.popMark; return (d, xs, (← get).stack)).run bare with
  | .ok ((d, xs, s), _) => d == 1 && xs == #[i 2] && s == #[i 1]
  | .error _ => false
#guard (do M.push (i 1); M.pushMark; M.pop).run bare |>.toOption |>.isNone
