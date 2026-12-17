-- SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
-- SPDX-License-Identifier: Apache-2.0

module

public import Tuna.Opt.Basic

/-!
# Optimizations: calls merged across exclusive branches

`Opt.liftCalls` merges the calls of one method in the two branches of a
conditional into one call whose argument is a multiplexer of the two
arguments, Bluespec's ILift ("Calls merged across exclusive branches"
under "Optimizations" in `notes/design.md`). Exactly one branch runs, so
one call happens either way, with the argument of the branch taken, at the
same point of the run relative to every other call. Two forms, at every
conditional, children first (`Action.rewrite`), so that a chain of
conditionals, a `match`, collapses into one call with a tree of
multiplexers:

- `if c then j.m(x) else j.m(y)` is `j.m(if c then x else y)`, for an
  action method or a value method: the run is the same, step for step,
  whatever `c` is (`liftIte`);
- the branches of a unit conditional are sequences of actions
  (`Action.items`), and the calls of one action method in both, at the
  top of each sequence, are lined up in order (`Opt.mergeItems`, greedily:
  each item of the first branch is matched with the first call of the
  same method in what is left of the second). Each match splits both
  branches there:
  `if c then (A; j.m(x); A') else (B; j.m(y); B')` becomes
  `(if c then A else B); j.m(if c then x else y); (if c then A' else B')`,
  and so on for what follows. The calls run in the order they did, and
  `c` is evaluated again before each part, which is sound when `c` has no
  action calls: over leaf children, a condition without action calls run
  again later in the same run returns what it returned and leaves the
  log and α as they are, changing only β, which `Mode.fjfj` never reads
  (the stability rule of `Tuna.Opt.Assume`). The parts keep the context
  of the conditional, so nothing is renamed or bound.

A branch without the call is left alone (`if c then j.m(x)` would call
`j.m` where it did not), as are calls of different instances or of
different methods, a call inside a `let` of a branch, and the second form
under a condition with an action call. Proved sound in `Tuna.Proofs.Lift`.
-/

@[expose] public section

namespace Tuna

namespace Action

variable {S : Scope}

/-- The action method and the argument of `a`, if it is an action call. -/
def asCall? {Γ : Ctx} {τ : Ty} :
    Action S Γ τ → Option ((j : Fin S.length) × (m : Fin S[j].2.actions.length) ×
      Action S Γ S[j].2.actions[m].arg)
  | callAction j m x => some ⟨j, m, x⟩
  | _ => none

/-- The argument of `a`, if it is a call of the action method `m` of `j`. -/
def actionArg? {Γ : Ctx} {τ : Ty} (j : Fin S.length) (m : Fin S[j].2.actions.length) :
    Action S Γ τ → Option (Action S Γ S[j].2.actions[m].arg)
  | callAction j' m' y =>
    if h : j' = j then by
      subst h
      exact if hm : m' = m then some (hm ▸ y) else none
    else none
  | _ => none

/-- The argument of `a`, if it is a call of the value method `m` of `j`. -/
def valueArg? {Γ : Ctx} {τ : Ty} (j : Fin S.length) (m : Fin S[j].2.values.length) :
    Action S Γ τ → Option (Action S Γ S[j].2.values[m].arg)
  | callValue j' m' y =>
    if h : j' = j then by
      subst h
      exact if hm : m' = m then some (hm ▸ y) else none
    else none
  | _ => none

/-- The actions a unit action runs one after the other: the operands of
its `seq`s, the nested ones flattened. -/
def items {Γ : Ctx} : Action S Γ .unit → List (Action S Γ .unit)
  | seq a b => a.items ++ b.items
  | a => [a]

/-- The actions run one after the other: `skip` for none. -/
def seqs {Γ : Ctx} : List (Action S Γ .unit) → Action S Γ .unit
  | [] => skip
  | [a] => a
  | a :: as => seq a (seqs as)

end Action

namespace Opt

variable {S : Scope}

/-- The first of `es` that calls the action method `m` of `j`: the actions
before it, its argument, and the actions after it. -/
def findCall {Γ : Ctx} (j : Fin S.length) (m : Fin S[j].2.actions.length) :
    List (Action S Γ .unit) →
      Option (List (Action S Γ .unit) × Action S Γ S[j].2.actions[m].arg ×
        List (Action S Γ .unit))
  | [] => none
  | e :: es =>
    match e.actionArg? j m with
    | some y => some ([], y, es)
    | none => (findCall j m es).map fun (pre, y, post) => (e :: pre, y, post)

/-- The branches `acc.reverse ++ ts` and `es` of a conditional on `c`, their
calls of one action method lined up: each of `ts` that is an action call
is matched with the first call of the same method in `es`, and both
branches are split there, into a conditional of what comes before in each
(left out when both are empty), then the call with the multiplexer of the
two arguments, then the rest, merged the same way. `acc` holds the
actions of the first branch since the last match, in reverse. What is
left at the end is a conditional of the two rests. -/
def mergeItems {Γ : Ctx} (c : Action S Γ .bool) :
    List (Action S Γ .unit) → List (Action S Γ .unit) → List (Action S Γ .unit) →
      List (Action S Γ .unit)
  | acc, [], es =>
    if acc.isEmpty && es.isEmpty then [] else [.ite c (Action.seqs acc.reverse) (Action.seqs es)]
  | acc, t :: ts, es =>
    match t.asCall? with
    | some ⟨j, m, x⟩ =>
      match findCall j m es with
      | some (pre, y, post) =>
        (if acc.isEmpty && pre.isEmpty then []
          else [.ite c (Action.seqs acc.reverse) (Action.seqs pre)]) ++
          .callAction j m (.ite c x y) :: mergeItems c [] ts post
      | none => mergeItems c (t :: acc) ts es
    | none => mergeItems c (t :: acc) ts es

/-- Whether some action of `ts` is a call of an action method that `es`
calls too, at the top: whether `mergeItems` merges anything. -/
def anyMerge {Γ : Ctx} (ts es : List (Action S Γ .unit)) : Bool :=
  ts.any fun t =>
    match t.asCall? with
    | some ⟨j, m, _⟩ => (findCall j m es).isSome
    | none => false

/-- `if c then t else e`, its branches' calls of one action method merged
(`mergeItems`) when it is a unit conditional, `c` has no action calls and
something merges; else the conditional as it is. -/
def mergeIte {Γ : Ctx} {τ : Ty} (c : Action S Γ .bool) (t e : Action S Γ τ) : Action S Γ τ :=
  if h : τ = .unit then by
    subst h
    exact
      if !c.hasActionCall && anyMerge t.items e.items then
        Action.seqs (mergeItems c [] t.items e.items)
      else .ite c t e
  else .ite c t e

/-- A conditional on `c` merged: if its branches call one method, of an
action or a value, the call on the multiplexer of the arguments; else its
branches' calls lined up (`mergeIte`). -/
def liftIte {Γ : Ctx} {τ : Ty} (c : Action S Γ .bool) (t e : Action S Γ τ) : Action S Γ τ :=
  match t, e with
  | .callAction j m x, e =>
    match e.actionArg? j m with
    | some y => .callAction j m (.ite c x y)
    | none => mergeIte c (.callAction j m x) e
  | .callValue j m x, e =>
    match e.valueArg? j m with
    | some y => .callValue j m (.ite c x y)
    | none => mergeIte c (.callValue j m x) e
  | t, e => mergeIte c t e

/-- One step of merging at the root of an action: a conditional is merged
(`liftIte`); anything else is left as it is. -/
def liftStep {Γ : Ctx} {τ : Ty} : Action S Γ τ → Action S Γ τ
  | .ite c t e => liftIte c t e
  | a => a

/-- Calls merged across exclusive branches, everywhere in every rule and
method body. -/
def liftCalls : BodyOpt := Body.Parts.mapActions (Action.rewrite liftStep)

end Opt

end Tuna
