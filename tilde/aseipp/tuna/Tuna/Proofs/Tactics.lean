-- SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
-- SPDX-License-Identifier: Apache-2.0

module

public import Tuna.IR.Types

/-!
# Tactics of the proofs

Four tactics for the case analyses that recur across the proof modules,
each a macro over the tactics it stands for, so that the proofs read as
what they do: `split_ok` and `split_result` split a hypothesis on the
`match` of a semantics, `past_end` and `ports` dispose of the method
indices of a concrete interface. They are declared once here, since
declaring syntax costs a module about half a second of elaboration
(its parser tables), and imported by `Tuna.Proofs.Semantics` for every
proof module.
-/

public section

/-- `split_ok h`, for `h : (match … with …) = .ok …`: one goal per arm of
the `match`, the arms that fail closed, since a failure is not `.ok`. -/
syntax "split_ok " ident : tactic

macro_rules
  | `(tactic| split_ok $h:ident) => `(tactic| (split at $h:ident <;> try (cases $h:ident; done)))

/-- `split_result h`, for a hypothesis `h` about a `match` on a result:
one goal per arm, in each of which the result is rewritten to the arm's
constructor in the goal too, so that a `match` of the goal on the same
result reduces. -/
syntax "split_result " ident : tactic

macro_rules
  | `(tactic| split_result $h:ident) =>
    let hE := Lean.mkIdent `hE
    `(tactic| (split at $h:ident <;> rename_i $hE:ident <;> (try simp only [$hE:ident])))

/-- `past_end hk [d₁, …]` closes the case of a method or instance index
past the end of a concrete interface or scope: `hk : k + n < (…).length`
is false once `simp` unfolds the definitions `dᵢ` of the list. -/
syntax "past_end " ident " [" Lean.Parser.Tactic.simpLemma,* "]" : tactic

macro_rules
  | `(tactic| past_end $hk:ident [$ds,*]) =>
    `(tactic| (exfalso; simp [$ds,*] at $hk:ident <;> omega))

/-- `ports m` splits the method index `m` of a register or a memory into
its two ports: the interfaces of both have two value methods and two
action methods, so an index of 2 or more is past the end. -/
syntax "ports " ident : tactic

macro_rules
  | `(tactic| ports $m:ident) =>
    `(tactic| (rcases $m:ident with ⟨_ | _ | k, hk⟩ <;>
        try past_end hk [Tuna.Reg.iface, Tuna.Mem.iface]))

end
