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
- `Opt.reorder c order` puts the schedule of clock `c` in the order
  `order` asks for as far as the static conflict analysis allows: each
  item moves left past the items it should precede while both are
  conflict-free rules (`Rule.ConflictFree`), the freedom a scheduler has
  without changing what any tick does.

`Opt.default` runs the first two, and `Design.optimize` applies it; a
reordering needs an order, so it is a pass of its own.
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

/-! ### Reordering a schedule -/

/-- `x` moved left through `rev`, the items before it in reverse order:
past every item `y` it should come before (`before x y`) and may pass
(`ok y x`), stopping at the first it may not. -/
def bubble {A : Type} (ok before : A → A → Bool) (x : A) : List A → List A
  | [] => [x]
  | y :: rev => if before x y && ok y x then y :: bubble ok before x rev else x :: y :: rev

/-- `items` each moved left as far as `bubble` takes it, in order: a
stable insertion sort toward `before` that only ever swaps adjacent items
`ok` allows (`Opt.sortBy_foldl`, `Tuna.Proofs.Reorder`), so two items
`ok` never allows past each other keep their order. -/
def sortBy {A : Type} (ok before : A → A → Bool) (items : List A) : List A :=
  (items.foldl (fun rev x => bubble ok before x rev) []).reverse

/-- The schedule of clock `c` reordered toward `order`, the positions of
its items in the order wanted, as far as the static conflict analysis
allows: each item moves left past the items it should precede while both
are conflict-free rules (`Body.Parts.conflictFree`), and stops at the
first that is not. A position `order` leaves out comes after every one it
lists, where it was; the other clocks' schedules are kept. When every
pair the order inverts is conflict-free, the result is `order` itself. -/
def reorder (c : String) (order : List Nat) : BodyOpt := fun p =>
  let rank := fun k : Nat => order.idxOf k
  { p with schedule := fun c' =>
      if c' = c then
        (sortBy (fun x y => p.conflictFree x.1 y.1) (fun x y => rank x.2 < rank y.2)
          (p.schedule c).zipIdx).map Prod.fst
      else p.schedule c' }

/-- Every pass: constants folded first, so that a conditional on a false
constant becomes an `abort` that `dropDeadRules` then removes. -/
def default : BodyOpt := foldConsts.comp dropDeadRules

end Opt

/-- The design with `Opt.default` applied to its top module's body; flatten
first (`Design.applyTop`). -/
def Design.optimize (D : Design) : Design := D.applyTop Opt.default

end Tuna
