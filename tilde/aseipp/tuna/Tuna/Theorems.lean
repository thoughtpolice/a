-- SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
-- SPDX-License-Identifier: Apache-2.0

module

public import Tuna.Proofs.Oraat
public import Tuna.Proofs.OraatTree
public import Tuna.Proofs.Flatten
public import Tuna.Proofs.Refinement
public import Tuna.Proofs.Spec
public import Tuna.Proofs.Compile

/-!
# The theorems

Every metatheorem of the project in one place, each restated with its
hypotheses and proved by a direct reference to where it is proved, so that
this file reads as the list of what Tuna guarantees ("Theorems" in
`notes/design.md`):

- **ORAAT** (Kôika's Theorem 1) for flat designs: `oraat`, `oraat_run`,
  `oraat_value`, and with externs `oraat_externs`, `oraat_externs_run`,
  `oraat_externs_value` (`Tuna.Proofs.Oraat`); for every design through
  flatten: `oraat_tree`, `oraat_tree_run`, `oraat_tree_value`, and with
  externs `oraat_tree_externs`, `oraat_tree_externs_run`,
  `oraat_tree_externs_value` (`Tuna.Proofs.OraatTree`); and that the
  steps replayed are the rules, reads and inputs the tick reports:
  `tickSteps_fired`, `tickSteps_value`, `tickSteps_action` for flat
  designs, `tickSteps_fired_tree`, `tickSteps_value_tree`,
  `tickSteps_action_tree` for every design;
- **Flatten**: `flatten_tick`, `flatten_denot`, `flatten_isFlat`
  (`Tuna.Proofs.Flatten`, `Tuna.Flat.Flatten`);
- **Refinement** (Fjfj §6): `refines_refl`, `refines_trans`,
  `body_refines`, `replace_refines`, `refines_behaviors`
  (`Tuna.Proofs.Refinement`);
- **Relational specifications** (`Tuna.Spec`): `refinesSpec_ofDenot`,
  `refinesSpec_refl`, `spec_refines_refl`, `spec_refines_trans`,
  `refinesSpec_trans`, `refinesSpec_behaviors`, `spec_behaviors`, and the
  congruence with relational children, `body_refinesSpec`,
  `body_spec_refines`, `evalRel_ofDenot`, `body_denotRel_ofDenot`,
  `replace_refinesSpec` (`Tuna.Proofs.Spec`);
- **Compiler** (Kôika's Theorem 2): `compile_step`, `compile_outputs`,
  `compile_fired` (`Tuna.Proofs.Compile`).

Nothing is left to prove: a theorem still to prove would be stated here
as a proposition (`def … : Prop`), with what it is waiting for, and the
last one, `SpecRefinement`, is now the theorems on relational
specifications. `Test/Theorems.lean` checks that the
theorems here use no axioms beyond Lean's (`propext`, `Classical.choice`,
`Quot.sound`).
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
externs: see `oraat_externs` for what externs need), well formed, its
rules have distinct names, the clock is declared, and every asserted
reset is a reset of that clock. Either mode. -/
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

/-- **ORAAT for module trees** (`Design.oraat_tree`,
`Tuna.Proofs.OraatTree`): `oraat` for every well-formed design without
externs, whatever its nesting, in `Mode.fjfj`, with rules of distinct
path-qualified names, a declared clock and only resets of that clock
asserted: `oraat_tree_externs` without externs. Proved by applying the
flat theorem to the flattening and carrying the run back along
`flatten_tick` and `flatten_denot`. -/
theorem oraat_tree (O : Oracle) (D : Design) (hno : D.externs = []) (hwf : D.WF)
    (hnames : D.ruleNames.Nodup) {c : String} (hc : c ∈ D.clocks) {resets : String → Bool}
    (hres : ∀ d ∈ D.resets, resets d.name = true → d.clock = c) (env : TickEnv D.iface)
    (R : D.State O) :
    D.Replays .fjfj O (D.tickSteps .fjfj O c env R resets) R (D.tick .fjfj O c env R resets).1 :=
  Design.oraat_tree O D hno hwf hnames hc hres env R

/-- **ORAAT for module trees, as a kernel run** (`Design.oraat_tree_run`):
`oraat_run` for every design without externs, whatever its nesting: under
`oraat_tree`'s hypotheses, the kernel events of a tick run from the state
the tick starts in to the state it commits. -/
theorem oraat_tree_run (O : Oracle) (D : Design) (hno : D.externs = []) (hwf : D.WF)
    (hnames : D.ruleNames.Nodup) {c : String} (hc : c ∈ D.clocks) {resets : String → Bool}
    (hres : ∀ d ∈ D.resets, resets d.name = true → d.clock = c) (env : TickEnv D.iface)
    (R : D.State O) :
    D.run .fjfj O (D.tickEvents .fjfj O c env R resets) R =
      .ok (D.tick .fjfj O c env R resets).1 :=
  Design.oraat_tree_run O D hno hwf hnames hc hres env R

/-- **ORAAT for module trees, the outputs** (`Design.oraat_tree_value`):
`oraat_value` for every design without externs, whatever its nesting:
under `oraat_tree`'s hypotheses, every output the environment reads
successfully in a tick returns the same in the kernel, in the state that
the kernel events before the read reach. -/
theorem oraat_tree_value (O : Oracle) (D : Design) (hno : D.externs = []) (hwf : D.WF)
    (hnames : D.ruleNames.Nodup) {c : String} (hc : c ∈ D.clocks) {resets : String → Bool}
    (hres : ∀ d ∈ D.resets, resets d.name = true → d.clock = c) (env : TickEnv D.iface)
    (R : D.State O) {m : Fin D.iface.values.length} {v : D.iface.values[m].ret.denote}
    (h : (D.tick .fjfj O c env R resets).2.out.values m = some (.ok v)) :
    ∃ pre post s, D.tickSteps .fjfj O c env R resets = pre ++ .value m (env.values m) v :: post ∧
      D.run .fjfj O (pre.filterMap D.stepEvent) R = .ok s ∧
      D.callValue .fjfj O m (env.values m) s = .ok v :=
  Design.oraat_tree_value O D hno hwf hnames hc hres env R h

/-- **ORAAT with externs** (`Design.oraat_externs`): `oraat` for flat
designs whose leaves may be externs (`Module.flatExt`: a node over
registers, memories, externs and childless nodes without rules; it is
`Module.IsFlat` without rules below the top, `Module.flatExt_of_isFlat`).
The cycle semantics gives an extern's methods Kôika's rules for ports, in
the order of its interface, value methods first (`Module.externInvoker`).
A value call aborts after an action call of an earlier rule of the cycle
(`Failure.externValueAfterAction`, as Read0), and an action call after a
call of the same or a later action method, earlier in the cycle or in the
same rule (`externActionTwice`, `externActionOrder`, as Write0). So when a
value call succeeds, no earlier rule of the cycle called an action method,
and the state the tick reads, the one the cycle started in, is the one the
kernel reads, the one the earlier rules left; and the action calls of a
cycle, which take effect at its end in method order (`ExternLog.apply`),
were made in that order, the order in which the kernel applies them.

A tick of `c` then presents the asserted resets of `c` to every extern
with a method on `c`, after its calls, in declaration order
(`Module.commitExtern`): since every asserted reset is of `c`, these are
the kernel's reset steps, which come after the rules, and they reach the
same externs there, a reset reaching an extern exactly when it is
declared on a clock of one of its methods (`Module.reset`); so an
extern's `reset` may do anything.

What the theorem needs of the oracle is that the design's externs change
state between resets only through their calls (`Oracle.CallDrivenOn`,
with the fields of `Denot.CallDriven`): `tick c` is the identity, since a
kernel run has no cycles; and ordered readiness: a call of action method
`m` that the extern accepts on a state, it still accepts after a
successful call of a method `m' < m` on that state, since a tick checks
every call against the state the cycle started in and `ExternLog.apply`
skips a call that fails at the commit, while the kernel makes the call on
the state the earlier rules left and aborts the rule if it fails. Either
mode. -/
theorem oraat_externs (mode : Mode) (O : Oracle) (D : Design) (hflat : D.top.flatExt)
    (hwf : D.WF) (hnames : (D.rules.map (·.2.1)).Nodup) (hO : O.CallDrivenOn D) {c : String}
    (hc : c ∈ D.clocks) {resets : String → Bool}
    (hres : ∀ d ∈ D.resets, resets d.name = true → d.clock = c) (env : TickEnv D.iface)
    (R : D.State O) :
    D.Replays mode O (D.tickSteps mode O c env R resets) R (D.tick mode O c env R resets).1 :=
  Design.oraat_externs mode O D hflat hwf hnames hO hc hres env R

/-- **ORAAT with externs, as a kernel run** (`Design.oraat_externs_run`):
under `oraat_externs`'s hypotheses, the kernel events of a tick run from
the state the tick starts in to the state it commits. -/
theorem oraat_externs_run (mode : Mode) (O : Oracle) (D : Design) (hflat : D.top.flatExt)
    (hwf : D.WF) (hnames : (D.rules.map (·.2.1)).Nodup) (hO : O.CallDrivenOn D) {c : String}
    (hc : c ∈ D.clocks) {resets : String → Bool}
    (hres : ∀ d ∈ D.resets, resets d.name = true → d.clock = c) (env : TickEnv D.iface)
    (R : D.State O) :
    D.run mode O (D.tickEvents mode O c env R resets) R = .ok (D.tick mode O c env R resets).1 :=
  Design.oraat_externs_run mode O D hflat hwf hnames hO hc hres env R

/-- **ORAAT with externs, the outputs** (`Design.oraat_externs_value`):
under `oraat_externs`'s hypotheses, every output the environment reads
successfully in a tick returns the same in the kernel, in the state that
the kernel events before the read reach. -/
theorem oraat_externs_value (mode : Mode) (O : Oracle) (D : Design) (hflat : D.top.flatExt)
    (hwf : D.WF) (hnames : (D.rules.map (·.2.1)).Nodup) (hO : O.CallDrivenOn D) {c : String}
    (hc : c ∈ D.clocks) {resets : String → Bool}
    (hres : ∀ d ∈ D.resets, resets d.name = true → d.clock = c) (env : TickEnv D.iface)
    (R : D.State O) {m : Fin D.iface.values.length} {v : D.iface.values[m].ret.denote}
    (h : (D.tick mode O c env R resets).2.out.values m = some (.ok v)) :
    ∃ pre post s, D.tickSteps mode O c env R resets = pre ++ .value m (env.values m) v :: post ∧
      D.run mode O (pre.filterMap D.stepEvent) R = .ok s ∧
      D.callValue mode O m (env.values m) s = .ok v :=
  Design.oraat_externs_value mode O D hflat hwf hnames hO hc hres env R h

/-- **ORAAT for module trees with externs** (`Design.oraat_tree_externs`,
`Tuna.Proofs.OraatTree`): `oraat_externs` for every well-formed design,
whatever its nesting, in `Mode.fjfj`, when the design's externs are
call-driven (`Oracle.CallDrivenOn`: `tick c` the identity, and ordered
readiness; their resets may do anything, since a tick resets an extern
after its calls as the kernel's reset steps do) and have no rules of their
own (which the flattening lists after the design's, as `flatten_denot`
assumes), with rules of distinct path-qualified names, a declared clock
and only resets of that clock asserted. Proved by applying the flat
theorem to the flattening, whose leaves are the tree's registers, memories
and externs and the tokens of its sub-modules. -/
theorem oraat_tree_externs (O : Oracle) (D : Design) (hO : O.CallDrivenOn D)
    (hrules : ∀ p e J args, (p, e, J, args) ∈ D.externs → (O.denot e J args).rules = []) (hwf : D.WF)
    (hnames : D.ruleNames.Nodup) {c : String} (hc : c ∈ D.clocks) {resets : String → Bool}
    (hres : ∀ d ∈ D.resets, resets d.name = true → d.clock = c) (env : TickEnv D.iface)
    (R : D.State O) :
    D.Replays .fjfj O (D.tickSteps .fjfj O c env R resets) R (D.tick .fjfj O c env R resets).1 :=
  Design.oraat_tree_externs O D hO hrules hwf hnames hc hres env R

/-- **ORAAT for module trees with externs, as a kernel run**
(`Design.oraat_tree_externs_run`): `oraat_externs_run` for every design,
whatever its nesting: under `oraat_tree_externs`'s hypotheses, the kernel
events of a tick run from the state the tick starts in to the state it
commits. -/
theorem oraat_tree_externs_run (O : Oracle) (D : Design) (hO : O.CallDrivenOn D)
    (hrules : ∀ p e J args, (p, e, J, args) ∈ D.externs → (O.denot e J args).rules = []) (hwf : D.WF)
    (hnames : D.ruleNames.Nodup) {c : String} (hc : c ∈ D.clocks) {resets : String → Bool}
    (hres : ∀ d ∈ D.resets, resets d.name = true → d.clock = c) (env : TickEnv D.iface)
    (R : D.State O) :
    D.run .fjfj O (D.tickEvents .fjfj O c env R resets) R =
      .ok (D.tick .fjfj O c env R resets).1 :=
  Design.oraat_tree_externs_run O D hO hrules hwf hnames hc hres env R

/-- **ORAAT for module trees with externs, the outputs**
(`Design.oraat_tree_externs_value`): `oraat_externs_value` for every
design, whatever its nesting: under `oraat_tree_externs`'s hypotheses,
every output the environment reads successfully in a tick returns the
same in the kernel, in the state that the kernel events before the read
reach. -/
theorem oraat_tree_externs_value (O : Oracle) (D : Design) (hO : O.CallDrivenOn D)
    (hrules : ∀ p e J args, (p, e, J, args) ∈ D.externs → (O.denot e J args).rules = []) (hwf : D.WF)
    (hnames : D.ruleNames.Nodup) {c : String} (hc : c ∈ D.clocks) {resets : String → Bool}
    (hres : ∀ d ∈ D.resets, resets d.name = true → d.clock = c) (env : TickEnv D.iface)
    (R : D.State O) {m : Fin D.iface.values.length} {v : D.iface.values[m].ret.denote}
    (h : (D.tick .fjfj O c env R resets).2.out.values m = some (.ok v)) :
    ∃ pre post s, D.tickSteps .fjfj O c env R resets = pre ++ .value m (env.values m) v :: post ∧
      D.run .fjfj O (pre.filterMap D.stepEvent) R = .ok s ∧
      D.callValue .fjfj O m (env.values m) s = .ok v :=
  Design.oraat_tree_externs_value O D hO hrules hwf hnames hc hres env R h

/-- **The steps fire the tick's rules** (`Design.tickSteps_fired`): the
rules a tick of a flat design reports as fired are, in order, the rules
its steps (`Design.tickSteps`) fire, so the ORAAT theorems replay every
rule the tick fires and no other. For a flat design whose leaves may be
externs (`Module.flatExt`), in either mode, with every oracle, clock,
environment, state and resets. -/
theorem tickSteps_fired (mode : Mode) (O : Oracle) (D : Design) (hflat : D.top.flatExt)
    (c : String) (env : TickEnv D.iface) (R : D.State O) (resets : String → Bool) :
    (D.tickSteps mode O c env R resets).filterMap TickStep.rule? =
      (D.tick mode O c env R resets).2.fired.fired :=
  Design.tickSteps_fired mode O D hflat c env R resets

/-- **The steps read the tick's outputs** (`Design.tickSteps_value`): every
output a tick of a flat design reads successfully is a read among its
steps, with the argument the environment gave and the result the tick
returned. Under `tickSteps_fired`'s hypotheses. -/
theorem tickSteps_value (mode : Mode) (O : Oracle) (D : Design) (hflat : D.top.flatExt)
    (c : String) (env : TickEnv D.iface) (R : D.State O) (resets : String → Bool)
    {m : Fin D.iface.values.length} {v : D.iface.values[m].ret.denote}
    (h : (D.tick mode O c env R resets).2.out.values m = some (.ok v)) :
    TickStep.value m (env.values m) v ∈ D.tickSteps mode O c env R resets :=
  Design.tickSteps_value mode O D hflat c env R resets h

/-- **The steps drive the tick's inputs** (`Design.tickSteps_action`):
every input a tick of a flat design takes successfully is an action among
its steps, with the argument the environment gave. Under
`tickSteps_fired`'s hypotheses. -/
theorem tickSteps_action (mode : Mode) (O : Oracle) (D : Design) (hflat : D.top.flatExt)
    (c : String) (env : TickEnv D.iface) (R : D.State O) (resets : String → Bool)
    {m : Fin D.iface.actions.length}
    (h : (D.tick mode O c env R resets).2.out.actions m = some (.ok ())) :
    ∃ v, env.actions m = some v ∧ TickStep.action m v ∈ D.tickSteps mode O c env R resets :=
  Design.tickSteps_action mode O D hflat c env R resets h

/-- **The steps fire the tick's rules, for module trees**
(`Design.tickSteps_fired_tree`): `tickSteps_fired` for every design,
whatever its nesting, in `Mode.fjfj`, with every oracle, clock,
environment, state and resets; a sub-module's rules are named with their
paths. -/
theorem tickSteps_fired_tree (O : Oracle) (D : Design) (c : String) (env : TickEnv D.iface)
    (R : D.State O) (resets : String → Bool) :
    (D.tickSteps .fjfj O c env R resets).filterMap TickStep.rule? =
      (D.tick .fjfj O c env R resets).2.fired.fired :=
  Design.tickSteps_fired_tree O D c env R resets

/-- **The steps read the tick's outputs, for module trees**
(`Design.tickSteps_value_tree`): `tickSteps_value` for every design,
whatever its nesting, in `Mode.fjfj`. No other hypotheses. -/
theorem tickSteps_value_tree (O : Oracle) (D : Design) (c : String) (env : TickEnv D.iface)
    (R : D.State O) (resets : String → Bool) {m : Fin D.iface.values.length}
    {v : D.iface.values[m].ret.denote}
    (h : (D.tick .fjfj O c env R resets).2.out.values m = some (.ok v)) :
    TickStep.value m (env.values m) v ∈ D.tickSteps .fjfj O c env R resets :=
  Design.tickSteps_value_tree O D c env R resets h

/-- **The steps drive the tick's inputs, for module trees**
(`Design.tickSteps_action_tree`): `tickSteps_action` for every design,
whatever its nesting, in `Mode.fjfj`. No other hypotheses. -/
theorem tickSteps_action_tree (O : Oracle) (D : Design) (c : String) (env : TickEnv D.iface)
    (R : D.State O) (resets : String → Bool) {m : Fin D.iface.actions.length}
    (h : (D.tick .fjfj O c env R resets).2.out.actions m = some (.ok ())) :
    ∃ v, env.actions m = some v ∧ TickStep.action m v ∈ D.tickSteps .fjfj O c env R resets :=
  Design.tickSteps_action_tree O D c env R resets h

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
theorem flatten_denot (D : Design) (O : Oracle) (hO : ∀ e I args, (O.denot e I args).rules = []) :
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

/-! ## Relational specifications -/

/-- **Denotations as relational specifications**
(`refinesSpec_ofDenot_iff`): a denotation refines another exactly when it
refines it as a relational specification (`Spec.ofDenot`), so refinement
of relational specifications (`Spec.Refines`, simulation with stuttering
and with relations) extends refinement of denotations. -/
theorem refinesSpec_ofDenot {I : Interface} {impl spec : Denot I} :
    RefinesSpec impl (Spec.ofDenot spec) ↔ impl.Refines spec :=
  refinesSpec_ofDenot_iff

/-- **Every denotation refines its specification** (`RefinesSpec.refl`). -/
theorem refinesSpec_refl {I : Interface} (d : Denot I) : RefinesSpec d (Spec.ofDenot d) :=
  RefinesSpec.refl d

/-- **Refinement of specifications is reflexive** (`Spec.Refines.refl`). -/
theorem spec_refines_refl {I : Interface} (sp : Spec I) : sp.Refines sp :=
  Spec.Refines.refl sp

/-- **Refinement of specifications is transitive** (`Spec.Refines.trans`):
with `spec_refines_refl`, a preorder on the relational specifications of
an interface. -/
theorem spec_refines_trans {I : Interface} {sp₁ sp₂ sp₃ : Spec I} (h₁₂ : sp₁.Refines sp₂)
    (h₂₃ : sp₂.Refines sp₃) : sp₁.Refines sp₃ :=
  Spec.Refines.trans h₁₂ h₂₃

/-- **A refinement of a refinement** (`RefinesSpec.trans`): a denotation
that refines a specification refines every specification that one
refines. -/
theorem refinesSpec_trans {I : Interface} {impl : Denot I} {sp₁ sp₂ : Spec I}
    (h₁ : RefinesSpec impl sp₁) (h₂ : sp₁.Refines sp₂) : RefinesSpec impl sp₂ :=
  RefinesSpec.trans h₁ h₂

/-- **Trace inclusion with a relational specification**
(`RefinesSpec.behaviors`): every behavior of an implementation from its
initial state is a behavior of a relational specification it refines,
from one of the specification's initial states. -/
theorem refinesSpec_behaviors {I : Interface} {impl : Denot I} {spec : Spec I}
    (h : RefinesSpec impl spec) {l : List (Denot.Interaction I)} {e₁ : impl.State}
    (hb : impl.Behavior l impl.init e₁) : ∃ s e₂, spec.init s ∧ spec.Behavior l s e₂ :=
  RefinesSpec.behaviors h hb

/-- **Trace inclusion between specifications** (`Spec.Refines.behaviors`):
every behavior of a specification from one of its initial states is a
behavior of a specification it refines, from one of that one's. -/
theorem spec_behaviors {I : Interface} {sp₁ sp₂ : Spec I} (h : sp₁.Refines sp₂)
    {l : List (Denot.Interaction I)} {s₁ e₁ : sp₁.State} (hi : sp₁.init s₁)
    (hb : sp₁.Behavior l s₁ e₁) : ∃ s₂ e₂, sp₂.init s₂ ∧ sp₂.Behavior l s₂ e₂ :=
  Spec.Refines.behaviors h hi hb

/-- **Refinement is a congruence with relational children** (Fjfj Theorem
6.2 with axiomatic children, `Body.denotRel_refines`): if every child's
denotation refines a relational specification, the body over the
denotations refines the body's relational denotation over the
specifications (`Body.denotRel`). Either mode. -/
theorem body_refinesSpec (mode : Mode) {S : Scope} (body : Body S)
    (subs : (j : Fin S.length) → Denot S[j].2) (specs : (j : Fin S.length) → Spec S[j].2)
    (h : ∀ j, RefinesSpec (subs j) (specs j)) :
    RefinesSpec (body.denot mode subs) (body.denotRel mode specs) :=
  Body.denotRel_refines mode body subs specs h

/-- **The congruence over relational children**
(`Body.denotRel_refines_denotRel`): if every child's specification refines
another, the body's relational denotation over the first refines the one
over the others. Either mode. -/
theorem body_spec_refines (mode : Mode) {S : Scope} (body : Body S)
    (specs₁ specs₂ : (j : Fin S.length) → Spec S[j].2)
    (h : ∀ j, (specs₁ j).Refines (specs₂ j)) :
    (body.denotRel mode specs₁).Refines (body.denotRel mode specs₂) :=
  Body.denotRel_refines_denotRel mode body specs₁ specs₂ h

/-- **The relational semantics of bodies is the functional one over
deterministic children** (`Body.evalRel_ofDenot`): over the children's
specifications (`Spec.ofDenot`), the outcomes `Body.evalRel` relates an
action to are exactly `Body.eval`'s outcome, up to why a child failed
(`Failure.forgetCallee`, since a relation has no reasons). -/
theorem evalRel_ofDenot (mode : Mode) {S : Scope} (subs : (j : Fin S.length) → Denot S[j].2)
    (s : Body.State subs) {Γ : Ctx} {τ : Ty} (a : Action S Γ τ) (ρ : Env Γ)
    (α : Body.Written subs) (β : Body.Called S)
    (o : Except Failure (τ.denote × Body.Written subs × Body.Called S)) :
    Body.evalRel mode (fun j => Spec.ofDenot (subs j)) s a ρ α β o ↔
      o = (Body.eval mode subs s a ρ α β).mapError Failure.forgetCallee :=
  Body.evalRel_ofDenot mode subs s a ρ α β o

/-- **The two denotations of a body agree over deterministic children**
(`Body.denot_refinesSpec_ofDenot`, `Body.denotRel_ofDenot_refines`): a
body's denotation and its relational denotation over its children's
specifications refine each other, with equality of states as the
simulation both ways. Either mode. -/
theorem body_denotRel_ofDenot (mode : Mode) {S : Scope} (body : Body S)
    (subs : (j : Fin S.length) → Denot S[j].2) :
    RefinesSpec (body.denot mode subs) (body.denotRel mode fun j => Spec.ofDenot (subs j)) ∧
      (body.denotRel mode fun j => Spec.ofDenot (subs j)).Refines
        (Spec.ofDenot (body.denot mode subs)) :=
  ⟨Body.denot_refinesSpec_ofDenot mode body subs, Body.denotRel_ofDenot_refines mode body subs⟩

/-- **Replacing a child by a relational specification**
(`Module.denotRel_replace_refines`): a node refines its body's relational
denotation over its children's specifications with child `k`'s replaced
by any relational specification that child refines. Either mode, every
oracle. -/
theorem replace_refinesSpec (mode : Mode) (O : Oracle) {S : Scope} (body : Body S)
    (children : (j : Fin S.length) → Module S[j].2) (k : Fin S.length) (sp : Spec S[k].2)
    (h : RefinesSpec ((children k).denot mode O) sp) :
    RefinesSpec ((Module.node body children).denot mode O)
      (body.denotRel mode (updateAt (fun j => Spec.ofDenot ((children j).denot mode O)) k sp)) :=
  Module.denotRel_replace_refines mode O body children k sp h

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
