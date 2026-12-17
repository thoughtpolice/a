-- SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
-- SPDX-License-Identifier: Apache-2.0

module

public import Tuna.Semantics.Kernel

/-!
# What the tests share

The registers of a state as numbers by name, which the tests of the
semantics compare, the oracle for designs without externs, and outcomes
compared as values.
-/

-- Exposed, as the tests' own definitions are, so that their proofs see
-- through these as through those.
@[expose] public section

namespace Tuna.Test

-- Outcomes are compared as values.
deriving instance BEq for Except

/-- The registers, the first sixteen entries of every memory and the
reset levels of a state of a module tree, by dotted path from the module,
an entry as `rf[2]`, as numbers, a level `0` or `1`. Externs have none. -/
def regValues (O : Oracle) : {I : Interface} → (M : Module I) → M.State O → List (String × Nat)
  | _, .reg r, s => [("", (s : r.ty.denote).toNat)]
  | _, .mem m, s =>
    (List.range (min (2 ^ m.addr) 16)).map fun i =>
      (s!"[{i}]", ((s : m.Contents) (BitVec.ofNat m.addr i)).toNat)
  | _, .extern _ _ _, _ => []
  | _, .rst _ _, s => [("", (s : Bool).toNat)]
  | _, @Module.node S _ children, s =>
    (List.finRange S.length).flatMap fun j =>
      (regValues O (children j) (s j)).map fun (p, v) =>
        (if p.isEmpty then S[j].1 else if p.startsWith "[" then S[j].1 ++ p
         else S[j].1 ++ "." ++ p, v)

/-- The registers of a state of a design. -/
def regs (O : Oracle) (D : Design) (s : D.State O) : List (String × Nat) := regValues O D.top s

/-- The registers after a kernel outcome, or its failure. -/
def after (O : Oracle) (D : Design) (r : Except Failure (D.State O)) :
    Except Failure (List (String × Nat)) :=
  r.map (regs O D)

/-- The oracle for designs without externs. -/
abbrev O₀ : Oracle := .empty

end Tuna.Test

end
