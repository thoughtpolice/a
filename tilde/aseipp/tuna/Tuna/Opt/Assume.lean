-- SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
-- SPDX-License-Identifier: Apache-2.0

module

public import Tuna.Opt.Basic

/-!
# Optimizations: conditions already decided

`Opt.assumeConds` rewrites a condition to a constant where an enclosing
test or a guard already passed has decided it ("Conditions already
decided" under "Optimizations" in `notes/design.md`). After flattening, a
method's `when g` is an `if g then body else abort` inside its caller, so
a rule that calls `enq` only when the FIFO is not full tests `not(full)`
twice, and its abort, never taken, keeps the rule's fired signal from
being a constant. The pass walks each rule's and method's body in
evaluation order carrying *facts* (`Opt.Facts`), conditions with the
value they are known to have:

- in `if c then t else e`, `c` holds in `t` and fails in `e`; after it,
  whatever held after the branch that a run must have taken, when the
  other always aborts (`Action.alwaysFails`), as after a guard;
- a conjunction that holds gives its conjuncts, a disjunction that fails
  its disjuncts, `not` the opposite of its operand, and a `let` the
  conditions its body gives that read no variable (`Opt.learn`);
- facts flow through `seq`, the operands of an operator and the
  arguments of calls, in evaluation order, into the body of a `let` and
  out of it, those that read no variable (`Action.retarget?`), since a
  `let` changes the context.

A condition of the body is replaced by `1#1` or `0#1` when the facts
decide it (`Opt.Facts.decide`): a fact about the same syntax
(`Action.beq`), or one whose interval of an expression compared with
constants (`Action.bound?`) is disjoint from the condition's, or from
its negation's. `Opt.foldConsts`, run after, folds the conditionals on
the constants away.

**The stability rule**, what makes a fact true where it is used: a fact
is learned only of a condition without action calls
(`Action.hasActionCall`), and it is used only later in the same run of
the same rule or method body. Over leaf children (registers, memories,
externs, reset levels, what the top of a flattened design has) such a
condition, evaluated again later in the run, returns what it returned,
succeeds as it did, and leaves the log as it was: a read through either
port and an extern's value call look at the state the cycle started in
and at the earlier rules' log only, never at the rule's own (a rule
never reads its own writes, Kôika's Read0 and Read1 check the earlier
rules' writes), and the marks a read leaves are already there; in the
kernel, a value call reads the state the rule started in. So replacing
it by its value changes neither the value, nor the log, nor α, only β,
which `Mode.fjfj` never reads. An action call is not stable (a second
call of an instance aborts), and `Mode.strict` aborts a second value
call, which is why the pass is proved for `Mode.fjfj`, the mode
optimizations are for. No fact crosses from one rule to another.
Proved in `Tuna.Proofs.Assume`: a tick equivalence over leaf children
and a kernel equivalence over any children.
-/

@[expose] public section

namespace Tuna

namespace Action

variable {S : Scope}

/-- The action in the context `Γ'` in place of its own, when it reads no
variable: the same syntax, each `let_` binding its name in front of `Γ'`
in place of its own context. An action without variables runs alike in
every environment (`Tuna.Proofs.Assume`). -/
def retarget? : {Γ : Ctx} → {τ : Ty} → Action S Γ τ → (Γ' : Ctx) → Option (Action S Γ' τ)
  | _, _, const v, _ => some (const v)
  | _, _, var _, _ => none
  | _, _, abort, _ => some abort
  | _, _, @let_ _ _ σ _ x e body, Γ' =>
    match e.retarget? Γ', body.retarget? ((x, σ) :: Γ') with
    | some e', some body' => some (let_ x e' body')
    | _, _ => none
  | _, _, seq a b, Γ' =>
    match a.retarget? Γ', b.retarget? Γ' with
    | some a', some b' => some (seq a' b')
    | _, _ => none
  | _, _, ite c t e, Γ' =>
    match c.retarget? Γ', t.retarget? Γ', e.retarget? Γ' with
    | some c', some t', some e' => some (ite c' t' e')
    | _, _, _ => none
  | _, _, unop op a, Γ' => (a.retarget? Γ').map (unop op)
  | _, _, binop op a b, Γ' =>
    match a.retarget? Γ', b.retarget? Γ' with
    | some a', some b' => some (binop op a' b')
    | _, _ => none
  | _, _, callValue i m arg, Γ' => (arg.retarget? Γ').map (callValue i m)
  | _, _, callAction i m arg, Γ' => (arg.retarget? Γ').map (callAction i m)

end Action

namespace Opt

variable {S : Scope}

/-- Conditions with the value each is known to have at a point of an
action, in its context `Γ`. -/
abbrev Facts (S : Scope) (Γ : Ctx) : Type := List (Action S Γ .bool × Bool)

namespace Facts

/-- The facts in the context `Γ'`: those that read no variable
(`Action.retarget?`). -/
def retarget {Γ : Ctx} (F : Facts S Γ) (Γ' : Ctx) : Facts S Γ' :=
  F.filterMap fun p => (p.1.retarget? Γ').map (·, p.2)

/-- The facts that read a variable: those `retarget` drops. -/
def withVars {Γ : Ctx} (F : Facts S Γ) : Facts S Γ :=
  F.filter fun p => (p.1.retarget? []).isNone

end Facts

/-- What a condition `c` with the value `b` says: `c` itself, and the
conditions it decides. A conjunction that holds gives its conjuncts, a
disjunction that fails its disjuncts, `not x` gives `x` with the other
value, and `let y = e in body` what its body gives that reads no
variable. -/
def learn : {Γ : Ctx} → Action S Γ .bool → Bool → Facts S Γ
  | Γ, c, b =>
    (c, b) ::
      match c with
      | .binop .and x y => if b then learn x true ++ learn y true else []
      | .binop .or x y => if b then [] else learn x false ++ learn y false
      | .unop .not x => learn x (!b)
      | .let_ _ _ body => (learn body b).retarget Γ
      | _ => []
termination_by _ c => c.size
decreasing_by all_goals simp_wf <;> simp only [Action.size] <;> omega

namespace Facts

/-- The interval a fact gives an expression (`Action.bound?`): the
condition's if it holds, its negation's if it fails. -/
def bound? {Γ : Ctx} (p : Action S Γ .bool × Bool) :
    Option ((τ : Ty) × Action S Γ τ × Nat × Nat) :=
  if p.2 then p.1.bound? else (Action.unop .not p.1).bound?

/-- Whether the facts make `g` false by intervals: `g` compares an
expression with constants (`Action.bound?`), and a fact bounds the same
expression to an interval disjoint from `g`'s. -/
def refutes {Γ : Ctx} (F : Facts S Γ) (g : Action S Γ .bool) : Bool :=
  match g.bound? with
  | some ⟨_, e, lo, hi⟩ =>
    F.any fun p =>
      match bound? p with
      | some ⟨_, e', lo', hi'⟩ => e'.beqHet e && (hi' < lo || hi < lo')
      | none => false
  | none => false

/-- The value the facts decide `c` to have, if any: a fact about `c`
itself, else `0#1` if the facts' intervals refute `c`, `1#1` if they
refute its negation. -/
def decide {Γ : Ctx} (F : Facts S Γ) (c : Action S Γ .bool) : Option Bool :=
  match F.find? fun p => p.1.beq c with
  | some p => some p.2
  | none =>
    if F.refutes c then some false
    else if F.refutes (.unop .not c) then some true
    else none

/-- `decide` at an action of any type: the constant a condition is decided
to be. -/
def decideAt {Γ : Ctx} {τ : Ty} (F : Facts S Γ) (a : Action S Γ τ) : Option τ.denote :=
  if h : τ = .bool then (F.decide (h ▸ a)).map fun b => h ▸ BitVec.ofBool b else none

end Facts

/-- The action with every condition that the facts `F` (or those learned
on the way) decide replaced by its value, and the facts known after it
runs. Each node is decided first, as a whole; then its parts are
rewritten in evaluation order, the facts of each flowing into the next
(see the module's docstring). -/
def assume : {Γ : Ctx} → {τ : Ty} → Facts S Γ → Action S Γ τ → Action S Γ τ × Facts S Γ
  | Γ, _, F, a =>
    match F.decideAt a with
    | some v => (.const v, F)
    | none =>
      match a with
      | .const v => (.const v, F)
      | .var x => (.var x, F)
      | .abort => (.abort, F)
      | .let_ x e body =>
        let re := assume F e
        let rb := assume (re.2.retarget _) body
        (.let_ x re.1 rb.1, re.2.withVars ++ rb.2.retarget Γ)
      | .seq a b =>
        let ra := assume F a
        let rb := assume ra.2 b
        (.seq ra.1 rb.1, rb.2)
      | .ite c t e =>
        let rc := assume F c
        let pure := !c.hasActionCall
        let rt := assume ((if pure then learn c true else []) ++ rc.2) t
        let re := assume ((if pure then learn c false else []) ++ rc.2) e
        (.ite rc.1 rt.1 re.1,
          if e.alwaysFails then rt.2 else if t.alwaysFails then re.2 else rc.2)
      | .unop op a =>
        let ra := assume F a
        (.unop op ra.1, ra.2)
      | .binop op a b =>
        let ra := assume F a
        let rb := assume ra.2 b
        (.binop op ra.1 rb.1, rb.2)
      | .callValue i m arg =>
        let ra := assume F arg
        (.callValue i m ra.1, ra.2)
      | .callAction i m arg =>
        let ra := assume F arg
        (.callAction i m ra.1, ra.2)

/-- Conditions already decided, in every rule and method body: each body
rewritten by `assume` from no facts. -/
def assumeConds : BodyOpt := Body.Parts.mapActions fun a => (assume [] a).1

end Opt

end Tuna
