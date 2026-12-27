-- SPDX-FileCopyrightText: © 2026 Austin Seipp
-- SPDX-License-Identifier: Apache-2.0

import T1k.Code

open T1k

def b0 : Builder := { auto := false, name := "test" }

def targets (ops : Array Op) : List (Option Nat) :=
  ops.toList.map fun
    | .jump t | .jumpIf t | .jumpIfNot t => some t
    | _ => none

def isRet : Op → Bool | .ret => true | _ => false

-- if ... else ... then, the way the kernel builds it: ahead-ifnot; then
-- ahead, cs-roll 1, resolve; then resolve.
#guard
  let r : Except String (Array Op) := do
    let b := b0.ahead (.jumpIfNot 0)
    let b := b.append (.call "a")
    let b := b.ahead (.jump 0)
    let b ← b.csRoll 1
    let b ← b.resolve
    let b := b.append (.call "b")
    let b ← b.resolve
    b.finalCode
  match r with
  | .ok ops => targets ops == [some 3, none, some 4, none, none] && ops.size == 5 && isRet ops[4]!
  | .error _ => false

-- begin ... while ... repeat: mark; ahead-ifnot, cs-roll 1; again, resolve.
#guard
  let r : Except String (Array Op) := do
    let b := b0.mark
    let b := b.append (.call "cond")
    let b := b.ahead (.jumpIfNot 0)
    let b ← b.csRoll 1
    let b := b.append (.call "body")
    let b ← b.again .jump
    let b ← b.resolve
    b.finalCode
  match r with
  | .ok ops => targets ops == [none, some 4, none, some 0, none]
  | .error _ => false

-- No final ret after an unconditional jump or ret that nothing targets.
#guard match (b0.append .ret).finalCode with
  | .ok ops => ops.size == 1
  | .error _ => false
#guard match ((b0.mark.append (.call "x")).again .jump >>= Builder.finalCode) with
  | .ok ops => ops.size == 2
  | .error _ => false
#guard match b0.finalCode with
  | .ok ops => ops.size == 1 && isRet ops[0]!
  | .error _ => false

-- Unclosed structures, unresolved jumps and stack mismatches are errors.
#guard ((b0.ahead (.jump 0)).finalCode).toOption.isNone
#guard (((b0.ahead (.jump 0)).csDrop) >>= Builder.finalCode).toOption.isNone
#guard (b0.mark.resolve).toOption.isNone
#guard ((b0.ahead (.jump 0)).again .jump).toOption.isNone
#guard (b0.resolve).toOption.isNone
#guard ((do let b ← (b0.ahead (.jump 0)).csPick 0; let b ← b.resolve; b.resolve)).toOption.isNone

-- Automatic builders hand over complete code only, and keep their locals.
#guard
  let b : Builder := { auto := true, name := "auto", locals := #[("x", .getLocal 0)] }
  (b.takeAuto).isNone && ((b.ahead (.jumpIf 0)).takeAuto).isNone &&
  match (b.append (.call "f")).takeAuto with
  | some (c, b') => c.ops.size == 2 && b'.code.isEmpty && (b'.local? "x").isSome
  | none => false
