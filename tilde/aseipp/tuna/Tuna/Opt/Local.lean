-- SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
-- SPDX-License-Identifier: Apache-2.0

module

public import Tuna.Opt.Basic

/-!
# Optimizations: the passes

The optimizations themselves, each a `BodyOpt` built from the pieces of
`Tuna.Opt.Basic`, each proved sound in `Tuna.Proofs.Opt`:

- `Opt.foldConsts` folds operators on constants and conditionals on a
  constant condition, and drops `skip` before another action;
- `Opt.dropDeadRules` drops the rules that always abort (`Action.alwaysFails`),
  and their items from the schedules;
- `Opt.swapDisjoint c k` swaps items `k` and `k + 1` of the schedule of
  clock `c` when both are rules that call no instance in common, which is
  what gives a schedule more freedom one step at a time.

`Opt.default` runs them all, and `Design.optimize` applies it.
-/

@[expose] public section

namespace Tuna

namespace Action

variable {S : Scope}

/-- Whether the action aborts whatever happens: it is `abort`, or one of
the parts every run evaluates does. A rule with such a body never fires
and never changes a log. -/
def alwaysFails : {Γ : Ctx} → {τ : Ty} → Action S Γ τ → Bool
  | _, _, const _ | _, _, var _ => false
  | _, _, abort => true
  | _, _, let_ _ e body => e.alwaysFails || body.alwaysFails
  | _, _, seq a b => a.alwaysFails || b.alwaysFails
  | _, _, ite c t e => c.alwaysFails || (t.alwaysFails && e.alwaysFails)
  | _, _, unop _ a => a.alwaysFails
  | _, _, binop _ a b => a.alwaysFails || b.alwaysFails
  | _, _, callValue _ _ arg => arg.alwaysFails
  | _, _, callAction _ _ arg => arg.alwaysFails

end Action

namespace Opt

/-- One step of constant folding at the root of an action: an operator on
constants is its value, a conditional on a constant condition is the
branch taken, and `skip` before an action is that action. Anything else is
left as it is, a concatenation of constants included: it is wires, not
logic, and a memory's write prints as `m.wr0(addr, data)` only while its
argument is one. -/
def foldStep {S : Scope} : {Γ : Ctx} → {τ : Ty} → Action S Γ τ → Action S Γ τ
  | _, _, .unop op (.const a) => .const (op.eval a)
  | _, _, .binop .concat a b => .binop .concat a b
  | _, _, .binop op (.const a) (.const b) => .const (op.eval a b)
  | _, _, .ite (.const c) t e => if c = 1#1 then t else e
  | _, _, .seq (.const _) b => b
  | _, _, a => a

/-- Constant folding, everywhere in every rule and method body. -/
def foldConsts : BodyOpt := Body.Parts.mapActions (Action.rewrite foldStep)

/-- Drops the rules that always abort, and their items from the
schedules. -/
def dropDeadRules : BodyOpt := fun p => p.filterRules fun i => !p.rules[i].body.alwaysFails

/-- Swaps items `k` and `k + 1` of the schedule of clock `c`, if both are
rules with disjoint footprints (`Rule.Disjoint`); otherwise the parts
are left as they are. -/
def swapDisjoint (c : String) (k : Nat) : BodyOpt := fun p =>
  let items := p.schedule c
  match items[k]?, items[k + 1]? with
  | some (.rule i), some (.rule j) =>
    if p.rules[i].Disjoint p.rules[j] then
      { p with schedule := fun c' => if c' = c then
          (items.take k ++ [.rule j, .rule i] ++ items.drop (k + 2)) else p.schedule c' }
    else p
  | _, _ => p

/-- Every pass: constants folded first, so that a conditional on a false
constant becomes an `abort` that `dropDeadRules` then removes. -/
def default : BodyOpt := foldConsts.comp dropDeadRules

end Opt

/-- The design with `Opt.default` applied to its top module's body; flatten
first (`Design.applyTop`). -/
def Design.optimize (D : Design) : Design := D.applyTop Opt.default

end Tuna
