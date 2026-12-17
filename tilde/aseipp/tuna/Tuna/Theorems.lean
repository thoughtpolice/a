-- SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
-- SPDX-License-Identifier: Apache-2.0

module

public import Tuna.Proofs.Oraat
public import Tuna.Proofs.Flatten
public import Tuna.Proofs.Refinement
public import Tuna.Proofs.Compile

/-!
# The theorems

Every metatheorem of the project in one place, each restated with its
hypotheses and proved by a direct reference to where it is proved, so that
this file reads as the list of what Tuna guarantees ("Theorems" in
`notes/design.md`):

- **ORAAT** (Kôika's Theorem 1) for flat designs: `oraat`, `oraat_run`,
  `oraat_value` (`Tuna.Proofs.Oraat`);
- **Flatten**: `flatten_tick`, `flatten_denot`, `flatten_isFlat`
  (`Tuna.Proofs.Flatten`, `Tuna.Flatten`);
- **Refinement** (Fjfj §6): `refines_refl`, `refines_trans`,
  `body_refines`, `replace_refines`, `refines_behaviors`
  (`Tuna.Proofs.Refinement`);
- **Compiler** (Kôika's Theorem 2): `compile_step`, `compile_outputs`,
  `compile_fired` (`Tuna.Proofs.Compile`).

The theorems still to prove are stated as propositions (`def … : Prop`),
with what they are waiting for: `OraatTree`, `OraatExterns` and
`SpecRefinement`. `Test/Theorems.lean` checks that the theorems here use
no axioms beyond Lean's (`propext`, `Classical.choice`, `Quot.sound`).
-/

@[expose] public section

namespace Tuna.Theorems

/-! ## One rule at a time (Kôika's Theorem 1) -/

/-- **ORAAT** for flat designs (`Design.oraat`): a tick of the cycle
semantics is explained by the kernel. The steps the tick stands for
(`Design.tickSteps`: in schedule order, the rules that fire, the inputs
the environment drives successfully and the outputs it reads successfully
with their results, then the resets asserted) succeed one at a time in the
kernel from the state the tick starts in and reach the state the tick
commits, and every output read returns in the kernel what it returned in
the tick (`Design.Replays`).

Hypotheses: the design is flat (a node over registers and memories, no
externs: the theorem is false for stateful externs, see `OraatExterns`),
well formed, its rules have distinct names, the clock is declared, and
every asserted reset is a reset of that clock. Either mode. -/
theorem oraat (mode : Mode) (O : Oracle) (D : Design) (hflat : D.top.flat) (hwf : D.WF)
    (hnames : (D.rules.map (·.2.1)).Nodup) {c : String} (hc : c ∈ D.clocks)
    {resets : String → Bool} (hres : ∀ d ∈ D.resets, resets d.name = true → d.clock = c)
    (env : TickEnv D.iface) (R : D.State O) :
    D.Replays mode O (D.tickSteps mode O c env R resets) R (D.tick mode O c env R resets).1 :=
  Design.oraat mode O D hflat hwf hnames hc hres env R

/-- **ORAAT, as a kernel run** (`Design.oraat_run`): under `oraat`'s
hypotheses, the kernel events of a tick (`Design.tickEvents`: the rules
that fire and the inputs driven successfully, then the resets) run from
the state the tick starts in to the state it commits. -/
theorem oraat_run (mode : Mode) (O : Oracle) (D : Design) (hflat : D.top.flat) (hwf : D.WF)
    (hnames : (D.rules.map (·.2.1)).Nodup) {c : String} (hc : c ∈ D.clocks)
    {resets : String → Bool} (hres : ∀ d ∈ D.resets, resets d.name = true → d.clock = c)
    (env : TickEnv D.iface) (R : D.State O) :
    D.run mode O (D.tickEvents mode O c env R resets) R = .ok (D.tick mode O c env R resets).1 :=
  Design.oraat_run mode O D hflat hwf hnames hc hres env R

/-- **ORAAT, the outputs** (`Design.oraat_value`): under `oraat`'s
hypotheses, every output the environment reads successfully in a tick
returns the same in the kernel, in the state that the kernel events before
the read reach. -/
theorem oraat_value (mode : Mode) (O : Oracle) (D : Design) (hflat : D.top.flat) (hwf : D.WF)
    (hnames : (D.rules.map (·.2.1)).Nodup) {c : String} (hc : c ∈ D.clocks)
    {resets : String → Bool} (hres : ∀ d ∈ D.resets, resets d.name = true → d.clock = c)
    (env : TickEnv D.iface) (R : D.State O) {m : Fin D.iface.values.length}
    {v : D.iface.values[m].ret.denote}
    (h : (D.tick mode O c env R resets).2.out.values m = some (.ok v)) :
    ∃ pre post s, D.tickSteps mode O c env R resets = pre ++ .value m (env.values m) v :: post ∧
      D.run mode O (pre.filterMap D.stepEvent) R = .ok s ∧
      D.callValue mode O m (env.values m) s = .ok v :=
  Design.oraat_value mode O D hflat hwf hnames hc hres env R h

/-- **ORAAT for module trees** (not yet proved here; the proof is under
way, as `Design.oraat_tree`, by applying `oraat` to the flattening and
carrying the run back along the flatten theorems). For a well-formed
design without externs, whatever its nesting, in `Mode.fjfj`, with rules
of distinct (path-qualified) names, a declared clock and only resets of
that clock asserted: the rules that fire in a tick, named with their
paths in the order the tick reports them, are the rule steps of a run of
steps that the kernel replays from the state the tick starts in to the
state it commits (`Design.Replays`). `Design.tickSteps` does not yet
descend into sub-modules' schedules, so the steps are existential
here. -/
def OraatTree : Prop :=
  ∀ (O : Oracle) (D : Design), D.externs = [] → D.WF → D.ruleNames.Nodup →
    ∀ (c : String), c ∈ D.clocks →
    ∀ (resets : String → Bool), (∀ d ∈ D.resets, resets d.name = true → d.clock = c) →
    ∀ (env : TickEnv D.iface) (R : D.State O),
      ∃ steps : List (TickStep D.iface),
        steps.filterMap TickStep.rule? = (D.tick .fjfj O c env R resets).2.fired.fired ∧
          D.Replays .fjfj O steps R (D.tick .fjfj O c env R resets).1

/-- **ORAAT with externs** (intended; false today). `oraat` for flat
designs whose leaves may be externs (`Module.IsFlat`), for an oracle
whose externs do nothing at a tick of the clock but apply their calls
(`Denot.tick` the identity). It is false today for stateful externs: in a
tick an extern's value method reads the state the cycle started in, in the
kernel the state the earlier rules left, and the cycle semantics has no
conflict rule that aborts a value call after an action call on the same
extern in one cycle, as Kôika's Read0 does for a register written earlier
in the cycle. It is the theorem that rule is to make true. -/
def OraatExterns : Prop :=
  ∀ (mode : Mode) (O : Oracle) (D : Design), D.top.IsFlat → D.WF →
    (D.rules.map (·.2.1)).Nodup → ∀ (c : String), c ∈ D.clocks →
    (∀ (name : String) (I : Interface) (s : (O.denot name I).State), (O.denot name I).tick c s = s) →
    ∀ (resets : String → Bool), (∀ d ∈ D.resets, resets d.name = true → d.clock = c) →
    ∀ (env : TickEnv D.iface) (R : D.State O),
      D.Replays mode O (D.tickSteps mode O c env R resets) R (D.tick mode O c env R resets).1

/-! ## Flattening -/

/-- **Flatten, cycle semantics** (`Design.flatten_tick`): a tick of the
flattened design (`Design.flatten`) from the flattened state is the tick
of the design: it ends in the flattened state and log, fires the same
rules and fails the same rules in the same order, and gives the
environment the same results, up to why something failed
(`TickOut.forget`). In `Mode.fjfj`, for every design, oracle, clock,
environment, state and resets; it is false in `Mode.strict`, where an
inlined method shares its caller's β. -/
theorem flatten_tick (D : Design) (O : Oracle) (c : String) (env : TickEnv D.iface)
    (R : D.State O) (resets : String → Bool) :
    (D.flatten.tick .fjfj O c env (D.flatState O R) resets).1 =
        D.flatState O (D.tick .fjfj O c env R resets).1 ∧
      (D.flatten.tick .fjfj O c env (D.flatState O R) resets).2.log =
        D.flatLog (D.tick .fjfj O c env R resets).2.log ∧
      (D.flatten.tick .fjfj O c env (D.flatState O R) resets).2.fired.fired =
        (D.tick .fjfj O c env R resets).2.fired.fired ∧
      (D.flatten.tick .fjfj O c env (D.flatState O R) resets).2.fired.failed.map Prod.fst =
        (D.tick .fjfj O c env R resets).2.fired.failed.map Prod.fst ∧
      (D.flatten.tick .fjfj O c env (D.flatState O R) resets).2.out.forget =
        (D.tick .fjfj O c env R resets).2.out.forget :=
  Design.flatten_tick D O c env R resets

/-- **Flatten, kernel** (`Design.flatten_denot`): in the kernel, the
flattened design starts in the flattened initial state, has the same rules
by name and in order, and firing a rule, reading an output, driving an
input and resetting from a flattened state agree with the design's up to
why something failed (`Agree`), ending in the flattened state. In
`Mode.fjfj`; the oracle's externs have no rules of their own (which the
flattening would otherwise list last). -/
theorem flatten_denot (D : Design) (O : Oracle) (hO : ∀ e I, (O.denot e I).rules = []) :
    (D.flatten.denot .fjfj O).init = D.flatState O (D.denot .fjfj O).init ∧
      (D.flatten.denot .fjfj O).rules.map Prod.fst = (D.denot .fjfj O).rules.map Prod.fst ∧
      (∀ name s, Agree (fun s₁ s₂ => s₁ = D.flatState O s₂)
        (D.flatten.fire .fjfj O name (D.flatState O s)) (D.fire .fjfj O name s)) ∧
      (∀ m arg s, Agree Eq (D.flatten.callValue .fjfj O m arg (D.flatState O s))
        (D.callValue .fjfj O m arg s)) ∧
      (∀ m arg s, Agree (fun s₁ s₂ => s₁ = D.flatState O s₂)
        (D.flatten.callAction .fjfj O m arg (D.flatState O s)) (D.callAction .fjfj O m arg s)) ∧
      ∀ rs s, D.flatten.reset O rs (D.flatState O s) = D.flatState O (D.reset O rs s) :=
  Design.flatten_denot D O hO

/-- **The flattening is flat** (`Module.flatten_isFlat`): every module's
flattening is a leaf or a node whose children have no children (registers,
memories, externs, and the tokens of former sub-modules), so every
flattened design compiles to circuits. No hypotheses. -/
theorem flatten_isFlat {I : Interface} (M : Module I) : M.flatten.IsFlat :=
  Module.flatten_isFlat M

/-! ## Refinement (Fjfj §6) -/

/-- **Refinement is reflexive** (`Denot.Refines.refl`). -/
theorem refines_refl {I : Interface} (d : Denot I) : d.Refines d :=
  Denot.Refines.refl d

/-- **Refinement is transitive** (`Denot.Refines.trans`): with
`refines_refl`, refinement is a preorder on the denotations of an
interface. -/
theorem refines_trans {I : Interface} {d₁ d₂ d₃ : Denot I} (h₁₂ : d₁.Refines d₂)
    (h₂₃ : d₂.Refines d₃) : d₁.Refines d₃ :=
  Denot.Refines.trans h₁₂ h₂₃

/-- **Refinement is a congruence for module bodies** (Fjfj Theorem 6.2,
`Body.denot_refines`): if every child's implementation refines its
specification, the body over the implementations refines the body over
the specifications. Either mode. -/
theorem body_refines (mode : Mode) {S : Scope} (body : Body S)
    (subs₁ subs₂ : (j : Fin S.length) → Denot S[j].2) (h : ∀ j, (subs₁ j).Refines (subs₂ j)) :
    (body.denot mode subs₁).Refines (body.denot mode subs₂) :=
  Body.denot_refines mode body subs₁ subs₂ h

/-- **Replacing a child by a refinement** (`Module.denot_replace_refines`):
a node in which child `k` is replaced by a module that refines it refines
the node. Either mode, every oracle. -/
theorem replace_refines (mode : Mode) (O : Oracle) {S : Scope} (body : Body S)
    (children : (j : Fin S.length) → Module S[j].2) (k : Fin S.length) (M : Module S[k].2)
    (h : (M.denot mode O).Refines ((children k).denot mode O)) :
    ((Module.node body (updateAt children k M)).denot mode O).Refines
      ((Module.node body children).denot mode O) :=
  Module.denot_replace_refines mode O body children k M h

/-- **Trace inclusion** (Fjfj §6.3, `Denot.Refines.behaviors`): every
behavior of an implementation from its initial state (interactions with
the environment, with rules interleaved) is a behavior of a specification
it refines, from the specification's initial state. -/
theorem refines_behaviors {I : Interface} {impl spec : Denot I} (h : impl.Refines spec)
    {l : List (Denot.Interaction I)} {e₁ : impl.State} (hb : impl.Behavior l impl.init e₁) :
    ∃ e₂, spec.Behavior l spec.init e₂ :=
  Denot.Refines.behaviors h hb

/-! ## Relational specifications (intended) -/

/-- A relational specification of an instance offering `I` (intended): an
axiomatic, possibly nondeterministic module, given by its initial states
and relations for its rule steps, its value methods' results, its action
methods' successor states and its resets. Not yet part of the
development; it is here to state `SpecRefinement`. -/
structure Spec (I : Interface) where
  State : Type
  init : State → Prop
  step : State → State → Prop
  value : (m : Fin I.values.length) → State → I.values[m].arg.denote →
    I.values[m].ret.denote → Prop
  action : (m : Fin I.actions.length) → State → I.actions[m].arg.denote → State → Prop
  reset : String → State → State → Prop

/-- Zero or more rule steps of a relational specification. -/
inductive Spec.Steps {I : Interface} (sp : Spec I) : sp.State → sp.State → Prop
  | refl (s : sp.State) : Spec.Steps sp s s
  | step {s t u : sp.State} : sp.step s t → Spec.Steps sp t u → Spec.Steps sp s u

/-- A behavior of a relational specification, as `Denot.Behavior`: the
interactions happen in order from a state, rule steps interleaved. -/
inductive Spec.Behavior {I : Interface} (sp : Spec I) :
    List (Denot.Interaction I) → sp.State → sp.State → Prop
  | nil {s s' : sp.State} : sp.Steps s s' → Spec.Behavior sp [] s s'
  | action {s s₁ s₂ e : sp.State} {l : List (Denot.Interaction I)} {m : Fin I.actions.length}
      {arg : I.actions[m].arg.denote} :
      sp.Steps s s₁ → sp.action m s₁ arg s₂ → Spec.Behavior sp l s₂ e →
      Spec.Behavior sp (.action m arg :: l) s e
  | value {s s₁ e : sp.State} {l : List (Denot.Interaction I)} {m : Fin I.values.length}
      {arg : I.values[m].arg.denote} {ret : I.values[m].ret.denote} :
      sp.Steps s s₁ → sp.value m s₁ arg ret → Spec.Behavior sp l s₁ e →
      Spec.Behavior sp (.value m arg ret :: l) s e
  | reset {s s₁ s₂ e : sp.State} {l : List (Denot.Interaction I)} {rs : String} :
      sp.Steps s s₁ → sp.reset rs s₁ s₂ → Spec.Behavior sp l s₂ e →
      Spec.Behavior sp (.reset rs :: l) s e

/-- A deterministic denotation as a relational specification: its
relations are the graphs of its functions. -/
def Spec.ofDenot {I : Interface} (d : Denot I) : Spec I where
  State := d.State
  init s := s = d.init
  step s t := ∃ r ∈ d.rules, r.2 s = .ok t
  value m s a v := d.value m s a = .ok v
  action m s a t := d.action m s a = .ok t
  reset rs s t := t = d.reset rs s

/-- `impl` refines the relational `spec` (`Denot.Refines` with relations):
some relation between their states holds initially, and matches value
results, rule steps (by zero or more of `spec`'s), action calls (followed
by zero or more rule steps) and resets. -/
def RefinesSpec {I : Interface} (impl : Denot I) (spec : Spec I) : Prop :=
  ∃ φ : impl.State → spec.State → Prop,
    (∃ s, spec.init s ∧ φ impl.init s) ∧
    (∀ s₁ s₂ m arg v, φ s₁ s₂ → impl.value m s₁ arg = .ok v → spec.value m s₂ arg v) ∧
    (∀ s₁ s₂ name f s₁', φ s₁ s₂ → (name, f) ∈ impl.rules → f s₁ = .ok s₁' →
      ∃ s₂', spec.Steps s₂ s₂' ∧ φ s₁' s₂') ∧
    (∀ s₁ s₂ m arg s₁', φ s₁ s₂ → impl.action m s₁ arg = .ok s₁' →
      ∃ s₂' s₂'', spec.action m s₂ arg s₂' ∧ spec.Steps s₂' s₂'' ∧ φ s₁' s₂'') ∧
    (∀ s₁ s₂ rs, φ s₁ s₂ → ∃ t, spec.reset rs s₂ t ∧ φ (impl.reset rs s₁) t)

/-- **Relational specifications** (intended; "Next steps" in
`notes/design.md`): refinement of a denotation extends to relational
specifications, as their deterministic special case, and keeps trace
inclusion: a denotation that refines another refines it as a relational
specification, and every behavior of an implementation that refines a
relational specification is one of the specification's from one of its
initial states. What it is for is the congruence with axiomatic children
(`body_refines` with children given as `Spec`s), which needs a relational
semantics of bodies that does not exist yet. -/
def SpecRefinement : Prop :=
  (∀ (I : Interface) (impl spec : Denot I), impl.Refines spec → RefinesSpec impl (Spec.ofDenot spec)) ∧
  ∀ (I : Interface) (impl : Denot I) (spec : Spec I), RefinesSpec impl spec →
    ∀ (l : List (Denot.Interaction I)) (e₁ : impl.State), impl.Behavior l impl.init e₁ →
      ∃ s e₂, spec.init s ∧ spec.Behavior l s e₂

/-! ## The compiler (Kôika's Theorem 2) -/

/-- **The compiler is correct** (`Design.compile_step`): for a design that
compiles (`Design.compile`, which every flattened design does,
`flatten_isFlat`) and an oracle total on the design's externs
(`Oracle.TotalOn`: their value methods never fail; implied by
`Oracle.Total`, and true of every oracle for a design without externs),
evaluating the circuits of clock `c` (`Compiled.step`) from any state,
with any environment and resets, gives the state that a tick of the cycle
semantics in `Mode.fjfj` commits. -/
theorem compile_step {D : Design} {C : Compiled D} (hC : D.compile = some C) {O : Oracle}
    (hO : O.TotalOn D) (c : String) (env : TickEnv D.iface) (resets : String → Bool)
    (R : D.State O) :
    C.step O c env resets R = (D.tick .fjfj O c env R resets).1 :=
  Design.compile_step hC hO c env resets R

/-- **The compiled outputs** (`Design.compile_outputs`): under
`compile_step`'s hypotheses, what the circuits give the environment
(`Compiled.outputs`: each output's result if it succeeds, and whether each
input's call succeeds) is what the tick gives it, without the reasons of
failures (`TickOut.observe`). -/
theorem compile_outputs {D : Design} {C : Compiled D} (hC : D.compile = some C) {O : Oracle}
    (hO : O.TotalOn D) (c : String) (env : TickEnv D.iface) (resets : String → Bool)
    (R : D.State O) :
    C.outputs O c env resets R = (D.tick .fjfj O c env R resets).2.out.observe :=
  Design.compile_outputs hC hO c env resets R

/-- **The compiled `fire` wires** (`Design.compile_fired`): under
`compile_step`'s hypotheses, the rules whose `fire` wire evaluates to `1`
are the rules the tick fires, and the others are those that fail, each in
schedule order. -/
theorem compile_fired {D : Design} {C : Compiled D} (hC : D.compile = some C) {O : Oracle}
    (hO : O.TotalOn D) (c : String) (env : TickEnv D.iface) (resets : String → Bool)
    (R : D.State O) :
    ((C.fired O c env resets R).filter (·.2)).map (·.1) =
        (D.tick .fjfj O c env R resets).2.fired.fired ∧
      ((C.fired O c env resets R).filter (!·.2)).map (·.1) =
        (D.tick .fjfj O c env R resets).2.fired.failed.map (·.1) :=
  Design.compile_fired hC hO c env resets R

end Tuna.Theorems
