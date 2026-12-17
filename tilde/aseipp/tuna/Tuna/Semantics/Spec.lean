-- SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
-- SPDX-License-Identifier: Apache-2.0

module

public import Tuna.Semantics.Refinement

/-!
# Relational specifications

An axiomatic, possibly nondeterministic module (`Spec I`): states, a set
of initial states, and relations for its internal steps, its value
methods' results, its action methods' successor states, its resets and the
levels of resets. A
`Denot` is the deterministic special case (`Spec.ofDenot`). Refinement
between specifications (`Spec.Refines`) is `Denot.Refines` with
relations: a simulation with stuttering, every initial state of the
implementation related to some initial state of the specification. A
denotation refines a specification (`RefinesSpec`) when its
specification does.

The point of specifications is to stand for a body's children: the
relational semantics of a body over relational children (`Body.evalRel`,
`Body.denotRel`) is `Body.eval` and `Body.denot` with every result a
relation, under the same discipline: value calls read the state the
invocation started in, an action call relates to a successor state that
α records and that replaces the old one when the invocation ends, one
action call per instance per invocation, β checked in `Mode.strict`
only, and every failure as in `eval`. A child that has no
result for a call fails it, with `.abort` as the reason, since a
relation does not say why.

The congruence and the other theorems are in `Tuna.Proofs.Spec`; see
"Theorems" in `notes/design.md`, item 4.
-/

@[expose] public section

namespace Tuna

/-- A relational specification of an instance offering `I`: an
axiomatic, possibly nondeterministic module. It may start in any state
`init` allows, take any internal step `step` allows (Fjfj's rules, which
a specification need not name), answer a value call with any result
`value` relates to the state and the argument, move on an action call to
any state `action` relates to them, and on a reset to any state `reset`
allows. A call with no related result fails, which is how a
specification says that a method is not ready. A value method changes
nothing, as in a `Denot`. Unlike a `Denot`, a specification has no
`tick` or `format`: it is for the kernel and for proofs. -/
structure Spec (I : Interface) where
  /-- What the instance remembers between steps. -/
  State : Type
  /-- The states it may start in. -/
  init : State → Prop
  /-- Its internal steps: `step s t` when it may move from `s` to `t` on
  its own. -/
  step : State → State → Prop
  /-- `value m s a v` when value method `m` called on `a` in `s` may
  return `v`. -/
  value : (m : Fin I.values.length) → State → I.values[m].arg.denote →
    I.values[m].ret.denote → Prop
  /-- `action m s a t` when action method `m` called on `a` in `s` may
  succeed and leave `t`. -/
  action : (m : Fin I.actions.length) → State → I.actions[m].arg.denote → State → Prop
  /-- `reset rs s t` when asserting the resets that satisfy `rs` may take `s`
  to `t`. -/
  reset : (String → Bool) → State → State → Prop
  /-- `level rs b s t` when setting the level of the reset `rs` to `b`
  may take `s` to `t`: by default it changes nothing, as for an instance
  that does not see the levels of resets. -/
  level : (String → Bool) → Bool → State → State → Prop := fun _ _ s t => t = s

namespace Spec

variable {I : Interface}

/-- Zero or more internal steps of a specification, one after the
other. -/
inductive Steps (sp : Spec I) : sp.State → sp.State → Prop
  | refl (s : sp.State) : Steps sp s s
  | step {s t u : sp.State} : sp.step s t → Steps sp t u → Steps sp s u

/-- `sp.Behavior l s e`: the interactions `l` happen in order from the
state `s`, with internal steps interleaved, ending in the state `e`, as
`Denot.Behavior`. -/
inductive Behavior (sp : Spec I) : List (Denot.Interaction I) → sp.State → sp.State → Prop
  | nil {s s' : sp.State} : sp.Steps s s' → Behavior sp [] s s'
  | action {s s₁ s₂ e : sp.State} {l : List (Denot.Interaction I)} {m : Fin I.actions.length}
      {arg : I.actions[m].arg.denote} :
      sp.Steps s s₁ → sp.action m s₁ arg s₂ → Behavior sp l s₂ e →
      Behavior sp (.action m arg :: l) s e
  | value {s s₁ e : sp.State} {l : List (Denot.Interaction I)} {m : Fin I.values.length}
      {arg : I.values[m].arg.denote} {ret : I.values[m].ret.denote} :
      sp.Steps s s₁ → sp.value m s₁ arg ret → Behavior sp l s₁ e →
      Behavior sp (.value m arg ret :: l) s e
  | reset {s s₁ s₂ e : sp.State} {l : List (Denot.Interaction I)} {rs : String → Bool} :
      sp.Steps s s₁ → sp.reset rs s₁ s₂ → Behavior sp l s₂ e →
      Behavior sp (.reset rs :: l) s e
  | level {s s₁ s₂ e : sp.State} {l : List (Denot.Interaction I)} {rs : String → Bool} {b : Bool} :
      sp.Steps s s₁ → sp.level rs b s₁ s₂ → Behavior sp l s₂ e →
      Behavior sp (.level rs b :: l) s e

/-- `φ` is a simulation of `sp₁` by `sp₂`: `Denot.Simulation` with
relations. Every initial state of `sp₁` is related to some initial state
of `sp₂`; related states agree on value methods (every result `sp₁` may
return, `sp₂` may return); every internal step of `sp₁` is matched by
zero or more of `sp₂`'s; every action call that may succeed in `sp₁` may
succeed in `sp₂`, followed by internal steps of `sp₂` that catch up; and
every reset of `sp₁` is matched by the same reset of `sp₂`, and every
setting of a level by the same setting. -/
structure Simulation (sp₁ sp₂ : Spec I) (φ : sp₁.State → sp₂.State → Prop) : Prop where
  init : ∀ s₁, sp₁.init s₁ → ∃ s₂, sp₂.init s₂ ∧ φ s₁ s₂
  value : ∀ s₁ s₂ m arg v, φ s₁ s₂ → sp₁.value m s₁ arg v → sp₂.value m s₂ arg v
  step : ∀ s₁ s₂ s₁', φ s₁ s₂ → sp₁.step s₁ s₁' → ∃ s₂', sp₂.Steps s₂ s₂' ∧ φ s₁' s₂'
  action : ∀ s₁ s₂ m arg s₁', φ s₁ s₂ → sp₁.action m s₁ arg s₁' →
    ∃ s₂' s₂'', sp₂.action m s₂ arg s₂' ∧ sp₂.Steps s₂' s₂'' ∧ φ s₁' s₂''
  reset : ∀ s₁ s₂ rs s₁', φ s₁ s₂ → sp₁.reset rs s₁ s₁' → ∃ s₂', sp₂.reset rs s₂ s₂' ∧ φ s₁' s₂'
  level : ∀ s₁ s₂ rs b s₁', φ s₁ s₂ → sp₁.level rs b s₁ s₁' →
    ∃ s₂', sp₂.level rs b s₂ s₂' ∧ φ s₁' s₂'

/-- `sp₁` refines `sp₂`: some relation between their states is a
simulation. -/
def Refines (sp₁ sp₂ : Spec I) : Prop :=
  ∃ φ : sp₁.State → sp₂.State → Prop, Simulation sp₁ sp₂ φ

/-- A deterministic denotation as a relational specification: one
initial state, an internal step for every rule that succeeds, and the
graphs of its methods, resets and levels. A failure is the absence of a result,
so why a method failed is forgotten. Reducible, so that its state type is
the denotation's for `simp` and `rw` too: a state or an α of a body over
`ofDenot` children is one over the denotations. -/
abbrev ofDenot (d : Denot I) : Spec I where
  State := d.State
  init s := s = d.init
  step s t := ∃ r ∈ d.rules, r.2 s = .ok t
  value m s a v := d.value m s a = .ok v
  action m s a t := d.action m s a = .ok t
  reset rs s t := t = d.reset rs s
  level rs b s t := t = d.level rs b s

end Spec

/-- The denotation `impl` refines the relational specification `spec`:
its specification (`Spec.ofDenot`) does. Unfolded (`refinesSpec_iff`), it
is `Denot.Refines` with relations: some relation between their states
holds between `impl.init` and an initial state of `spec`, and matches
value results, rule steps (by zero or more of `spec`'s steps), action
calls (followed by zero or more steps) and resets. -/
def RefinesSpec {I : Interface} (impl : Denot I) (spec : Spec I) : Prop :=
  (Spec.ofDenot impl).Refines spec

/-- The failure `f` with the reason a child gave for failing a call
replaced by `.abort`: all that the relational semantics can say of a
child's failure (`Body.evalRel`), since a specification has no reasons,
and how its failures over `Spec.ofDenot` children compare with `eval`'s
(`Body.evalRel_ofDenot`). -/
def Failure.forgetCallee : Failure → Failure
  | .inMethod inst meth _ => .inMethod inst meth .abort
  | f => f

/-! ## Bodies over relational children -/

namespace Body

variable {S : Scope}

/-- The state of a body over the specifications `specs` of its
sub-instances: one state per sub-instance, as `Body.State`. -/
abbrev SpecState (specs : (j : Fin S.length) → Spec S[j].2) : Type :=
  (j : Fin S.length) → (specs j).State

/-- Fjfj's α over specifications, as `Body.Written`: for each
sub-instance, the state its action call in this invocation moved to, if it
had one. -/
abbrev SpecWritten (specs : (j : Fin S.length) → Spec S[j].2) : Type :=
  (j : Fin S.length) → Option (specs j).State

/-- `Body.commit` over specifications: each sub-instance that received an
action call takes the state the call moved to, the others keep theirs. -/
def commitRel {specs : (j : Fin S.length) → Spec S[j].2} (s : SpecState specs)
    (α : SpecWritten specs) : SpecState specs :=
  fun j => (α j).getD (s j)

/-- `Body.firstWritten` over specifications: the first sub-instance an
invocation made an action call on, if any. -/
def firstWrittenRel {specs : (j : Fin S.length) → Spec S[j].2} (α : SpecWritten specs) :
    Option (Fin S.length) :=
  (List.finRange S.length).find? fun j => (α j).isSome

/-- `Body.eval` with relational children: `evalRel mode specs s a ρ α β o`
when evaluating `a` over the specifications `specs` in the state `s` the
invocation started in, with the environment `ρ`, the action calls `α` and
the value calls `β` made so far, may have the outcome `o`. The equations
are `eval`'s, each call's result being any the child relates:

- `callValue j m arg` evaluates `arg` to `v`; in `Mode.strict` it fails if
  `(j, m)` is in β; it returns any `r` with `(specs j).value m (s j) v r`
  (never on the state α holds) and records `(j, m)` in β; if the child
  has no such `r`, it fails with `.inMethod` and `.abort`;
- `callAction j m arg` evaluates `arg` to `v`; it fails if `j` is in α;
  it records in α any `t` with `(specs j).action m (s j) v t`, and fails
  with `.inMethod` and `.abort` if there is none;
- `abort` fails; `ite` takes the first branch on `1#1`; `let_` binds;
  `seq` discards the unit its first action returns; a failure stops the
  invocation.

Two calls of one nondeterministic value method in one invocation, which
`Mode.fjfj` allows and well-formedness rejects, choose their results
independently. -/
def evalRel (mode : Mode) (specs : (j : Fin S.length) → Spec S[j].2) (s : SpecState specs) :
    {Γ : Ctx} → {τ : Ty} → Action S Γ τ → Env Γ → SpecWritten specs → Called S →
      Except Failure (τ.denote × SpecWritten specs × Called S) → Prop
  | _, _, .const v, _, α, β, o => o = .ok (v, α, β)
  | _, _, .var x, ρ, α, β, o => o = .ok (ρ.lookup x, α, β)
  | _, _, .abort, _, _, _, o => o = .error .abort
  | _, _, .let_ _ e body, ρ, α, β, o =>
    ∃ o₁, evalRel mode specs s e ρ α β o₁ ∧
      match o₁ with
      | .error f => o = .error f
      | .ok (v, α, β) => evalRel mode specs s body (.cons v ρ) α β o
  | _, _, .seq a b, ρ, α, β, o =>
    ∃ o₁, evalRel mode specs s a ρ α β o₁ ∧
      match o₁ with
      | .error f => o = .error f
      | .ok (_, α, β) => evalRel mode specs s b ρ α β o
  | _, _, .ite c t e, ρ, α, β, o =>
    ∃ o₁, evalRel mode specs s c ρ α β o₁ ∧
      match o₁ with
      | .error f => o = .error f
      | .ok (v, α, β) =>
        if v = 1#1 then evalRel mode specs s t ρ α β o else evalRel mode specs s e ρ α β o
  | _, _, .unop op a, ρ, α, β, o =>
    ∃ o₁, evalRel mode specs s a ρ α β o₁ ∧
      match o₁ with
      | .error f => o = .error f
      | .ok (v, α, β) => o = .ok (op.eval v, α, β)
  | _, _, .binop op a b, ρ, α, β, o =>
    ∃ o₁, evalRel mode specs s a ρ α β o₁ ∧
      match o₁ with
      | .error f => o = .error f
      | .ok (v₁, α, β) =>
        ∃ o₂, evalRel mode specs s b ρ α β o₂ ∧
          match o₂ with
          | .error f => o = .error f
          | .ok (v₂, α, β) => o = .ok (op.eval v₁ v₂, α, β)
  | _, _, .callValue j m arg, ρ, α, β, o =>
    ∃ o₁, evalRel mode specs s arg ρ α β o₁ ∧
      match o₁ with
      | .error f => o = .error f
      | .ok (v, α, β) =>
        if mode = .strict ∧ (j, m.val) ∈ β then
          o = .error (.repeatedValueCall S[j].1 S[j].2.values[m].name)
        else
          (∃ r, (specs j).value m (s j) v r ∧ o = .ok (r, α, (j, m.val) :: β)) ∨
            ((¬∃ r, (specs j).value m (s j) v r) ∧
              o = .error (.inMethod S[j].1 S[j].2.values[m].name .abort))
  | _, _, .callAction j m arg, ρ, α, β, o =>
    ∃ o₁, evalRel mode specs s arg ρ α β o₁ ∧
      match o₁ with
      | .error f => o = .error f
      | .ok (v, α, β) =>
        match α j with
        | some _ => o = .error (.repeatedActionCall S[j].1)
        | none =>
          (∃ t, (specs j).action m (s j) v t ∧ o = .ok (0#0, updateAt α j (some t), β)) ∨
            ((¬∃ t, (specs j).action m (s j) v t) ∧
              o = .error (.inMethod S[j].1 S[j].2.actions[m].name .abort))

/-- `Body.runRule` with relational children: rule `r` fired in `s` may
have the outcome `o`, its body's outcome with its action calls
committed. -/
def runRuleRel (mode : Mode) (specs : (j : Fin S.length) → Spec S[j].2) (r : Rule S)
    (s : SpecState specs) (o : Except Failure (SpecState specs)) : Prop :=
  ∃ o₁, evalRel mode specs s r.body .nil (fun _ => none) [] o₁ ∧
    match o₁ with
    | .error f => o = .error f
    | .ok (_, α, _) => o = .ok (commitRel s α)

/-- `Body.runValue` with relational children: value method `m` called on
`arg` in `s` may have the outcome `o`. It fails with
`Failure.valueMethodWrites` if the body made an action call. -/
def runValueRel (mode : Mode) (body : Body S) (specs : (j : Fin S.length) → Spec S[j].2)
    (m : Fin body.iface.values.length) (s : SpecState specs)
    (arg : body.iface.values[m].arg.denote)
    (o : Except Failure body.iface.values[m].ret.denote) : Prop :=
  ∃ o₁, evalRel mode specs s (body.values m) (.cons arg .nil) (fun _ => none) [] o₁ ∧
    match o₁ with
    | .error f => o = .error f
    | .ok (v, α, _) =>
      match firstWrittenRel α with
      | some j => o = .error (.valueMethodWrites S[j].1 body.iface.values[m].name)
      | none => o = .ok v

/-- `Body.runAction` with relational children: action method `m` called
on `arg` in `s` may have the outcome `o`, its body's outcome with its
action calls committed. -/
def runActionRel (mode : Mode) (body : Body S) (specs : (j : Fin S.length) → Spec S[j].2)
    (m : Fin body.iface.actions.length) (s : SpecState specs)
    (arg : body.iface.actions[m].arg.denote) (o : Except Failure (SpecState specs)) : Prop :=
  ∃ o₁, evalRel mode specs s (body.actions m) (.cons arg .nil) (fun _ => none) [] o₁ ∧
    match o₁ with
    | .error f => o = .error f
    | .ok (_, α, _) => o = .ok (commitRel s α)

/-- The meaning of a body over the specifications `specs` of its
sub-instances, `Body.denot` with relations: the product of their states,
starting in any initial states of theirs; a step is one of the body's
rules run and committed (`runRuleRel`), or an internal step of one child,
the others unchanged (as `Body.denot` lists the children's rules); the
method bodies run by `runValueRel` and `runActionRel`, successful
outcomes only; a reset and a level pointwise, each child given the
predicate through its binding, as `Body.denot` does. -/
def denotRel (mode : Mode) (body : Body S) (specs : (j : Fin S.length) → Spec S[j].2) :
    Spec body.iface where
  State := SpecState specs
  init s := ∀ j, (specs j).init (s j)
  step s t :=
    (∃ r ∈ body.rules, runRuleRel mode specs r s (.ok t)) ∨
      ∃ j u, (specs j).step (s j) u ∧ t = updateAt s j u
  value m s a v := runValueRel mode body specs m s a (.ok v)
  action m s a t := runActionRel mode body specs m s a (.ok t)
  reset rs s t := ∀ j,
    (specs j).reset (fun x => body.resetPred rs (fun _ => false) ((body.binds j).reset x)) (s j) (t j)
  level rs b s t := ∀ j,
    (specs j).level (fun x => body.resetPred rs (fun _ => false) ((body.binds j).reset x)) b (s j)
      (t j)

end Body

end Tuna
