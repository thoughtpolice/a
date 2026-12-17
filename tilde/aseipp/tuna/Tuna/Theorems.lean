-- SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
-- SPDX-License-Identifier: Apache-2.0

module

public import Tuna.Proofs.Oraat
public import Tuna.Proofs.OraatTree
public import Tuna.Proofs.Flatten
public import Tuna.Proofs.Refinement
public import Tuna.Proofs.Spec
public import Tuna.Proofs.Compile
public import Tuna.Proofs.Certify
public import Tuna.Proofs.NetlistWF
public import Tuna.Proofs.NetlistExpr
public import Tuna.Proofs.NetlistDerived
public import Tuna.Proofs.NetlistReady
public import Tuna.Proofs.Equiv
public import Tuna.Proofs.KernelEquiv
public import Tuna.Proofs.Schedule
public import Tuna.Proofs.Reads
public import Tuna.Proofs.Guard
public import Tuna.Proofs.Reorder
public import Tuna.Proofs.Assume
public import Tuna.Proofs.Lift
public import Tuna.Proofs.Scheduler
public import Tuna.Proofs.NetlistNames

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
- **Flatten**: `flatten_tick`, `flatten_denot`, `flatten_settleAll`,
  `flatten_isFlat`, `flatten_toFlat?`, `flatten_compile`
  (`Tuna.Proofs.Flatten`, `Tuna.Proofs.Flat`); a tick's settle, its
  passes replayed by the kernel's settles, `settle_replays`
  (`Tuna.Proofs.Oraat`);
- **Refinement** (Fjfj §6): `refines_refl`, `refines_trans`,
  `body_refines`, `replace_refines`, `refines_behaviors`
  (`Tuna.Proofs.Refinement`);
- **Relational specifications** (`Tuna.Spec`): `refinesSpec_ofDenot`,
  `refinesSpec_refl`, `spec_refines_refl`, `spec_refines_trans`,
  `refinesSpec_trans`, `refinesSpec_behaviors`, `spec_behaviors`, and the
  congruence with relational children, `body_refinesSpec`,
  `body_spec_refines`, `evalRel_ofDenot`, `body_denotRel_ofDenot`,
  `replace_refinesSpec` (`Tuna.Proofs.Spec`);
- **Compiler** (Kôika's Theorem 2): under any flags (`Flags`) whose
  certificate of the checks it leaves out is sound, whichever merge and
  fold they ask for, `compileWith_step`, `compileWith_outputs`,
  `compileWith_fired` (`Tuna.Proofs.Compile`); the two certificates,
  `static_sound` (`Tuna.Proofs.Certify`) and `dynamic_sound`
  (`Tuna.Proofs.Certificate`); and so the compiler as it is used,
  `compile_step`, `compile_outputs`, `compile_fired`, and Kôika's as it
  was, with none of the optimizations, `compilePlain_step`;
- **The SystemVerilog emitter's netlist**: for a well-formed design, the
  netlist the emitter prints (`Verilog.buildAll`) is the cycle semantics,
  `netlist_step`, `netlist_outputs`, `netlist_fired`
  (`Tuna.Proofs.NetlistWF`), because it computes what the circuits do,
  `netlist_build_step`, `netlist_build_outputs`, `netlist_build_fired`
  (`Tuna.Proofs.NetlistBuild`), with nodes added by the peephole rules,
  `mkNode_sound` (`Tuna.Proofs.NetlistRules`); the expressions the
  printer writes mean the netlist's nodes, `expr_ofNode`, `expr_define`,
  `printed_wires` (`Tuna.Proofs.NetlistExpr`); its derived reset wires
  are their resets' assertions on every clock, and the inputs the
  circuits read on the tick's, `netlist_derived`, `printed_derived`, so
  that the netlist's own settles, from the wires, are the semantics',
  `netlist_settle`; so the printed module, reading a derived reset from
  its wire as its text does and settling from the wires, is the cycle
  semantics, `printed_step`, `printed_outputs`, `printed_fired`, its
  wire equations have the netlist's values as their only solution,
  `printed_solution_unique`, and it is under any reading of its names,
  `printed_step_any`, `printed_outputs_any`, `printed_fired_any`
  (`Tuna.Proofs.NetlistDerived`), all of the netlist the emitter prints,
  `buildAll`'s with the readiness of the library's instances that accept
  every call the constant 1, under an oracle where they do
  (`Tuna.Proofs.NetlistReady`); and the names the printer invents are
  distinct and no reserved words, `names_fresh`
  (`Tuna.Proofs.NetlistNames`);
- **Optimizations** (*Optimizations* in the notes): `rewrite_equiv`,
  `opt_tick_node`, `opt_tick`, `opt_fired`, `opt_compile`, `opt_denot`,
  `oraat_opt`, `itemsCommute_of_disjoint`, `itemsCommute_of_exclusive`,
  the static conflict analysis over leaf children,
  `itemsCommute_of_independent`, `exclusive_of_guards`,
  `itemsCommute_of_conflictFree`, and the passes, `foldConsts_sound`,
  `dropDeadRules_sound`, `assumeConds_sound` and `liftCalls_sound` (over
  leaf children),
  `reorder_sound` and the rules a reordered
  schedule reports, `reorder_fired`; the scheduler, which changes the
  schedules only, `schedule_scheduleOnly`, each into a permutation of
  itself, `schedule_permutes`, which keeps well-formedness, `opt_wf`, and
  ORAAT with externs through a change of the schedule, `oraat_opt_externs`
  (`Tuna.Proofs.Equiv`, `Tuna.Proofs.KernelEquiv`, `Tuna.Proofs.Schedule`,
  `Tuna.Proofs.Reads`, `Tuna.Proofs.Guard`, `Tuna.Proofs.Reorder`,
  `Tuna.Proofs.Scheduler`, `Tuna.Proofs.Assume`, `Tuna.Proofs.Lift`).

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
(`Design.tickSteps`: the levels of the resets of the clock that the tick
sets before its schedule, `Design.sampledLevels`; in schedule order, the
rules that fire, the inputs the environment drives successfully and the
outputs it reads successfully with their results; then the resets
asserted; then the levels of the asynchronous ones it asserts raised,
`Design.raisedLevels`; and a settle per pass of the tick's settles after
the levels set and raised, none for a design without derived resets,
`Design.settleSteps`) succeed one at a time in the kernel from the state
the tick starts in and reach the state the tick commits, and every output
read returns in the kernel what it returned in the tick
(`Design.Replays`). A level is set as a kernel event of its own
(`Design.Event.level`), which no rule could be, since nothing in a design
writes one.

Hypotheses: the design is flat (a node over registers and memories, no
externs: see `oraat_externs` for what externs need), well formed, its
rules have distinct names, and the clock is declared. A tick samples the
resets of its clock only (`Design.sampledPred`), so whatever the
environment asserts, the steps replay what the tick does. Either mode. -/
theorem oraat (mode : Mode) (O : Oracle) (D : Design) (hflat : D.top.flat) (hwf : D.WF)
    (hnames : (D.rules.map (·.2.1)).Nodup) {c : String} (hc : c ∈ D.clocks)
    {resets : String → Bool}
    (env : TickEnv D.iface) (R : D.State O) :
    D.Replays mode O (D.tickSteps mode O c env R resets) R (D.tick mode O c env R resets).1 :=
  Design.oraat mode O D hflat hwf hnames hc env R

/-- **ORAAT, as a kernel run** (`Design.oraat_run`): under `oraat`'s
hypotheses, the kernel events of a tick (`Design.tickEvents`: the levels
it sets, the rules that fire and the inputs driven successfully, then the
resets and the levels it raises) run from the state the tick starts in to
the state it commits. -/
theorem oraat_run (mode : Mode) (O : Oracle) (D : Design) (hflat : D.top.flat) (hwf : D.WF)
    (hnames : (D.rules.map (·.2.1)).Nodup) {c : String} (hc : c ∈ D.clocks)
    {resets : String → Bool}
    (env : TickEnv D.iface) (R : D.State O) :
    D.run mode O (D.tickEvents mode O c env R resets) R = .ok (D.tick mode O c env R resets).1 :=
  Design.oraat_run mode O D hflat hwf hnames hc env R

/-- **ORAAT, the outputs** (`Design.oraat_value`): under `oraat`'s
hypotheses, every output the environment reads successfully in a tick
returns the same in the kernel, in the state that the kernel events before
the read reach. -/
theorem oraat_value (mode : Mode) (O : Oracle) (D : Design) (hflat : D.top.flat) (hwf : D.WF)
    (hnames : (D.rules.map (·.2.1)).Nodup) {c : String} (hc : c ∈ D.clocks)
    {resets : String → Bool}
    (env : TickEnv D.iface) (R : D.State O) {m : Fin D.iface.values.length}
    {v : D.iface.values[m].ret.denote}
    (h : (D.tick mode O c env R resets).2.out.values m = some (.ok v)) :
    ∃ pre post s, D.tickSteps mode O c env R resets = pre ++ .value m (env.values m) v :: post ∧
      D.run mode O (pre.filterMap D.stepEvent) R = .ok s ∧
      D.callValue mode O m (env.values m) s = .ok v :=
  Design.oraat_value mode O D hflat hwf hnames hc env R h

/-- **ORAAT for module trees** (`Design.oraat_tree`,
`Tuna.Proofs.OraatTree`): `oraat` for every well-formed design without
externs, whatever its nesting, in `Mode.fjfj`, with rules of distinct
path-qualified names and a declared clock: `oraat_tree_externs` without
externs. Proved by applying the
flat theorem to the flattening and carrying the run back along
`flatten_tick` and `flatten_denot`. -/
theorem oraat_tree (O : Oracle) (D : Design) (hno : D.externs = []) (hwf : D.WF)
    (hnames : D.ruleNames.Nodup) {c : String} (hc : c ∈ D.clocks) {resets : String → Bool}
    (env : TickEnv D.iface)
    (R : D.State O) :
    D.Replays .fjfj O (D.tickSteps .fjfj O c env R resets) R (D.tick .fjfj O c env R resets).1 :=
  Design.oraat_tree O D hno hwf hnames hc env R

/-- **ORAAT for module trees, as a kernel run** (`Design.oraat_tree_run`):
`oraat_run` for every design without externs, whatever its nesting: under
`oraat_tree`'s hypotheses, the kernel events of a tick run from the state
the tick starts in to the state it commits. -/
theorem oraat_tree_run (O : Oracle) (D : Design) (hno : D.externs = []) (hwf : D.WF)
    (hnames : D.ruleNames.Nodup) {c : String} (hc : c ∈ D.clocks) {resets : String → Bool}
    (env : TickEnv D.iface)
    (R : D.State O) :
    D.run .fjfj O (D.tickEvents .fjfj O c env R resets) R =
      .ok (D.tick .fjfj O c env R resets).1 :=
  Design.oraat_tree_run O D hno hwf hnames hc env R

/-- **ORAAT for module trees, the outputs** (`Design.oraat_tree_value`):
`oraat_value` for every design without externs, whatever its nesting:
under `oraat_tree`'s hypotheses, every output the environment reads
successfully in a tick returns the same in the kernel, in the state that
the kernel events before the read reach. -/
theorem oraat_tree_value (O : Oracle) (D : Design) (hno : D.externs = []) (hwf : D.WF)
    (hnames : D.ruleNames.Nodup) {c : String} (hc : c ∈ D.clocks) {resets : String → Bool}
    (env : TickEnv D.iface)
    (R : D.State O) {m : Fin D.iface.values.length} {v : D.iface.values[m].ret.denote}
    (h : (D.tick .fjfj O c env R resets).2.out.values m = some (.ok v)) :
    ∃ pre post s, D.tickSteps .fjfj O c env R resets = pre ++ .value m (env.values m) v :: post ∧
      D.run .fjfj O (pre.filterMap D.stepEvent) R = .ok s ∧
      D.callValue .fjfj O m (env.values m) s = .ok v :=
  Design.oraat_tree_value O D hno hwf hnames hc env R h

/-- **ORAAT with externs** (`Design.oraat_externs`): `oraat` for flat
designs whose leaves may be externs (`Module.flatExt`: a node over
registers, memories, externs, reset levels and childless nodes without rules; it is
`Module.IsFlat` without rules or derived resets below the top,
`Module.flatExt_of_isFlat`).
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

A tick of `c` then presents the resets it samples, those of `c`
(`Design.sampledPred`) and the derived resets of `c` asserted, to every
extern with a method on `c`, after its calls, in declaration order
(`Module.commitExtern`): these are the kernel's reset step, which comes
after the rules, and they reach the same externs there, a reset reaching
an extern exactly when it is declared on a clock of one of its methods
(`Module.reset`); so an extern's `reset` may do anything.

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
    (env : TickEnv D.iface)
    (R : D.State O) :
    D.Replays mode O (D.tickSteps mode O c env R resets) R (D.tick mode O c env R resets).1 :=
  Design.oraat_externs mode O D hflat hwf hnames hO hc env R

/-- **ORAAT with externs, as a kernel run** (`Design.oraat_externs_run`):
under `oraat_externs`'s hypotheses, the kernel events of a tick run from
the state the tick starts in to the state it commits. -/
theorem oraat_externs_run (mode : Mode) (O : Oracle) (D : Design) (hflat : D.top.flatExt)
    (hwf : D.WF) (hnames : (D.rules.map (·.2.1)).Nodup) (hO : O.CallDrivenOn D) {c : String}
    (hc : c ∈ D.clocks) {resets : String → Bool}
    (env : TickEnv D.iface)
    (R : D.State O) :
    D.run mode O (D.tickEvents mode O c env R resets) R = .ok (D.tick mode O c env R resets).1 :=
  Design.oraat_externs_run mode O D hflat hwf hnames hO hc env R

/-- **ORAAT with externs, the outputs** (`Design.oraat_externs_value`):
under `oraat_externs`'s hypotheses, every output the environment reads
successfully in a tick returns the same in the kernel, in the state that
the kernel events before the read reach. -/
theorem oraat_externs_value (mode : Mode) (O : Oracle) (D : Design) (hflat : D.top.flatExt)
    (hwf : D.WF) (hnames : (D.rules.map (·.2.1)).Nodup) (hO : O.CallDrivenOn D) {c : String}
    (hc : c ∈ D.clocks) {resets : String → Bool}
    (env : TickEnv D.iface)
    (R : D.State O) {m : Fin D.iface.values.length} {v : D.iface.values[m].ret.denote}
    (h : (D.tick mode O c env R resets).2.out.values m = some (.ok v)) :
    ∃ pre post s, D.tickSteps mode O c env R resets = pre ++ .value m (env.values m) v :: post ∧
      D.run mode O (pre.filterMap D.stepEvent) R = .ok s ∧
      D.callValue mode O m (env.values m) s = .ok v :=
  Design.oraat_externs_value mode O D hflat hwf hnames hO hc env R h

/-- **ORAAT for module trees with externs** (`Design.oraat_tree_externs`,
`Tuna.Proofs.OraatTree`): `oraat_externs` for every well-formed design,
whatever its nesting, in `Mode.fjfj`, when the design's externs are
call-driven (`Oracle.CallDrivenOn`: `tick c` the identity, and ordered
readiness; their resets may do anything, since a tick resets an extern
after its calls as the kernel's reset steps do) and have no rules of their
own (which the flattening lists after the design's, as `flatten_denot`
assumes), with rules of distinct path-qualified names and a declared
clock. Proved by applying the flat
theorem to the flattening, whose leaves are the tree's registers, memories
and externs and the tokens of its sub-modules. -/
theorem oraat_tree_externs (O : Oracle) (D : Design) (hO : O.CallDrivenOn D)
    (hrules : ∀ p e J args, (p, e, J, args) ∈ D.externs → (O.denot e J args).rules = []) (hwf : D.WF)
    (hnames : D.ruleNames.Nodup) {c : String} (hc : c ∈ D.clocks) {resets : String → Bool}
    (env : TickEnv D.iface)
    (R : D.State O) :
    D.Replays .fjfj O (D.tickSteps .fjfj O c env R resets) R (D.tick .fjfj O c env R resets).1 :=
  Design.oraat_tree_externs O D hO hrules hwf hnames hc env R

/-- **ORAAT for module trees with externs, as a kernel run**
(`Design.oraat_tree_externs_run`): `oraat_externs_run` for every design,
whatever its nesting: under `oraat_tree_externs`'s hypotheses, the kernel
events of a tick run from the state the tick starts in to the state it
commits. -/
theorem oraat_tree_externs_run (O : Oracle) (D : Design) (hO : O.CallDrivenOn D)
    (hrules : ∀ p e J args, (p, e, J, args) ∈ D.externs → (O.denot e J args).rules = []) (hwf : D.WF)
    (hnames : D.ruleNames.Nodup) {c : String} (hc : c ∈ D.clocks) {resets : String → Bool}
    (env : TickEnv D.iface)
    (R : D.State O) :
    D.run .fjfj O (D.tickEvents .fjfj O c env R resets) R =
      .ok (D.tick .fjfj O c env R resets).1 :=
  Design.oraat_tree_externs_run O D hO hrules hwf hnames hc env R

/-- **ORAAT for module trees with externs, the outputs**
(`Design.oraat_tree_externs_value`): `oraat_externs_value` for every
design, whatever its nesting: under `oraat_tree_externs`'s hypotheses,
every output the environment reads successfully in a tick returns the
same in the kernel, in the state that the kernel events before the read
reach. -/
theorem oraat_tree_externs_value (O : Oracle) (D : Design) (hO : O.CallDrivenOn D)
    (hrules : ∀ p e J args, (p, e, J, args) ∈ D.externs → (O.denot e J args).rules = []) (hwf : D.WF)
    (hnames : D.ruleNames.Nodup) {c : String} (hc : c ∈ D.clocks) {resets : String → Bool}
    (env : TickEnv D.iface)
    (R : D.State O) {m : Fin D.iface.values.length} {v : D.iface.values[m].ret.denote}
    (h : (D.tick .fjfj O c env R resets).2.out.values m = some (.ok v)) :
    ∃ pre post s, D.tickSteps .fjfj O c env R resets = pre ++ .value m (env.values m) v :: post ∧
      D.run .fjfj O (pre.filterMap D.stepEvent) R = .ok s ∧
      D.callValue .fjfj O m (env.values m) s = .ok v :=
  Design.oraat_tree_externs_value O D hO hrules hwf hnames hc env R h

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
environment, state and resets, when its derived resets are apart
(`Design.DerivedApart`, which well-formedness gives, and a design without
derived resets has); a sub-module's rules are named with their paths. -/
theorem tickSteps_fired_tree (O : Oracle) (D : Design) (c : String) (env : TickEnv D.iface)
    (R : D.State O) (resets : String → Bool) (hap : D.DerivedApart) :
    (D.tickSteps .fjfj O c env R resets).filterMap TickStep.rule? =
      (D.tick .fjfj O c env R resets).2.fired.fired :=
  Design.tickSteps_fired_tree O D c env R resets hap

/-- **The steps read the tick's outputs, for module trees**
(`Design.tickSteps_value_tree`): `tickSteps_value` for every design,
whatever its nesting, in `Mode.fjfj`, its derived resets apart
(`Design.DerivedApart`). -/
theorem tickSteps_value_tree (O : Oracle) (D : Design) (c : String) (env : TickEnv D.iface)
    (R : D.State O) (resets : String → Bool) (hap : D.DerivedApart) {m : Fin D.iface.values.length}
    {v : D.iface.values[m].ret.denote}
    (h : (D.tick .fjfj O c env R resets).2.out.values m = some (.ok v)) :
    TickStep.value m (env.values m) v ∈ D.tickSteps .fjfj O c env R resets :=
  Design.tickSteps_value_tree O D c env R resets hap h

/-- **The steps drive the tick's inputs, for module trees**
(`Design.tickSteps_action_tree`): `tickSteps_action` for every design,
whatever its nesting, in `Mode.fjfj`, its derived resets apart
(`Design.DerivedApart`). -/
theorem tickSteps_action_tree (O : Oracle) (D : Design) (c : String) (env : TickEnv D.iface)
    (R : D.State O) (resets : String → Bool) (hap : D.DerivedApart)
    {m : Fin D.iface.actions.length}
    (h : (D.tick .fjfj O c env R resets).2.out.actions m = some (.ok ())) :
    ∃ v, env.actions m = some v ∧ TickStep.action m v ∈ D.tickSteps .fjfj O c env R resets :=
  Design.tickSteps_action_tree O D c env R resets hap h

/-! ## Flattening -/

/-- **Flatten, cycle semantics** (`Design.flatten_tick`): a tick of the
flattened design (`Design.flatten`) from the flattened state is the tick
of the design: it ends in the flattened state and log, fires the same
rules and fails the same rules in the same order, and gives the
environment the same results, up to why something failed
(`TickOut.forget`). In `Mode.fjfj`, for every design whose derived resets
are apart (`Design.DerivedApart`: the flattening names them by their
paths, which must not meet each other or the resets the design names
otherwise; well-formedness gives it), oracle, clock, environment, state
and resets; it is false in `Mode.strict`, where an inlined method shares
its caller's β. -/
theorem flatten_tick (D : Design) (O : Oracle) (c : String) (env : TickEnv D.iface)
    (R : D.State O) (resets : String → Bool) (hap : D.DerivedApart) :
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
  Design.flatten_tick D O c env R resets (Design.derivedApart_top hap)

/-- **Flatten, kernel** (`Design.flatten_denot`): in the kernel, the
flattened design starts in the flattened initial state, has the same rules
by name and in order, and firing a rule, reading an output, driving an
input, resetting reset ports and derived resets, setting the level of a
reset and settling from a flattened state agree with the design's up to
why something failed (`Agree`), ending in the flattened state. In
`Mode.fjfj`; the design's externs have no rules of their own under the
oracle (which the flattening would otherwise list last), which holds of
every oracle for a design without externs, and its derived resets are
apart (`Design.DerivedApart`). -/
theorem flatten_denot (D : Design) (O : Oracle)
    (hO : ∀ p e J args, (p, e, J, args) ∈ D.externs → (O.denot e J args).rules = [])
    (hap : D.DerivedApart) :
    (D.flatten.denot .fjfj O).init = D.flatState O (D.denot .fjfj O).init ∧
      (D.flatten.denot .fjfj O).rules.map Prod.fst = (D.denot .fjfj O).rules.map Prod.fst ∧
      (∀ name s, Agree (fun s₁ s₂ => s₁ = D.flatState O s₂)
        (D.flatten.fire .fjfj O name (D.flatState O s)) (D.fire .fjfj O name s)) ∧
      (∀ m arg s, Agree Eq (D.flatten.callValue .fjfj O m arg (D.flatState O s))
        (D.callValue .fjfj O m arg s)) ∧
      (∀ m arg s, Agree (fun s₁ s₂ => s₁ = D.flatState O s₂)
        (D.flatten.callAction .fjfj O m arg (D.flatState O s)) (D.callAction .fjfj O m arg s)) ∧
      (∀ rs ds s, D.flatten.reset O rs (D.flatState O s) ds = D.flatState O (D.reset O rs s ds)) ∧
      (∀ rs b s, D.flatten.level O rs b (D.flatState O s) = D.flatState O (D.level O rs b s)) ∧
      ∀ s, D.flatten.settle O (D.flatState O s) = D.flatState O (D.settle O s) :=
  Design.flatten_denot D O hO (Design.derivedApart_top hap)

/-- **Flatten, settles** (`Design.flatten_settleAll`): the design settled,
every pass of `Design.settleAll`, then flattened, is its flattening
settled, which makes as many passes (`Design.flatten_settlePasses`: the
flattening has the design's derived resets, of the same kinds), when its
derived resets are apart. -/
theorem flatten_settleAll (D : Design) (O : Oracle) (s : D.State O) (hap : D.DerivedApart) :
    D.flatten.settlePasses = D.settlePasses ∧
      D.flatten.settleAll O (D.flatState O s) = D.flatState O (D.settleAll O s) :=
  ⟨D.flatten_settlePasses, D.flatten_settleAll O s (Design.derivedApart_top hap)⟩

/-- **A settle is its passes, in the kernel** (`Design.Replays.settleSteps`):
the kernel's `settle` events of `Design.settleSteps`, one per pass, run
from `s` to the design settled, `Design.settleAll`, in every mode; none for
a design without derived resets, which makes no passes. -/
theorem settle_replays (mode : Mode) (O : Oracle) (D : Design) (s : D.State O) :
    D.Replays mode O D.settleSteps s (D.settleAll O s) :=
  Design.Replays.settleSteps s

/-- **The flattening is flat** (`Module.flatten_isFlat`): every module's
flattening is a leaf or a node whose children have no children (registers,
memories, externs, reset levels, and the tokens of former sub-modules). No
hypotheses. -/
theorem flatten_isFlat {I : Interface} (M : Module I) : M.flatten.IsFlat :=
  Module.flatten_isFlat M

/-- **The flattening is a flat module** (`Module.flatten_toFlat?`): a
node's flattening converts to a `FlatModule`, the circuit compiler's
input, since its children, registers, memories, externs, reset levels and
tokens, are all leaves (`Module.toLeaf?`); a register, a memory, an extern
or a reset level flattens to itself, which is not a node and does not. -/
theorem flatten_toFlat? {I : Interface} (M : Module I) :
    M.flatten.toFlat?.isSome = match M with | .node _ _ => true | _ => false :=
  Module.flatten_toFlat? M

/-- **Every flattened design compiles** (`Design.flatten_compile`): a
design whose top module is a node compiles to circuits after flattening.
No other hypotheses. -/
theorem flatten_compile (D : Design) :
    D.flatten.compile.isSome =
      match D.iface, D.top with | _, .node _ _ => true | _, _ => false :=
  Design.flatten_compile D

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
compiles (`Design.compile`, which every flattened design with a node at
the top does, `flatten_compile`) and an oracle total on the design's externs
(`Oracle.TotalOn`: their value methods never fail; implied by
`Oracle.Total`, and true of every oracle for a design without externs),
evaluating the circuits of clock `c` (`Compiled.step`) from any state,
with any environment and resets, gives the state that a tick of the cycle
semantics in `Mode.fjfj` commits. The circuits are the optimized ones
(`Flags.optimized`): they leave out the checks of a rule against the
earlier items it is conflict-free with (`Certificate.static`,
*Certificates* in the notes), merge a port's writes one-hot and fold a
rule's own write flag out of its checks: `compileWith_step` with
`static_sound`. -/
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

/-- **The compiler is correct under any flags with a sound certificate**
(`Design.compileWith_step`): `compile_step` for the circuits compiled
under the flags `f` (`Design.compileWith`, `Flags`: the checks a
certificate names left out, a port's writes merged one-hot or by
priority, a rule's own write flag folded out of its checks or not),
provided the certificate is sound (`Certificate.Sound`: after the items
before a rule, if the rule's condition holds as the circuits read it, a
leaf it names has nothing written if the rule calls it, and nothing at
all if the rule writes it); the merge and the fold need nothing. The
static conflict analysis is sound (`static_sound`) and gives
`compile_step` (`Flags.optimized`); keeping every check is sound
(`dynamic_sound`) and gives `compilePlain_step` (`Flags.plain`). -/
theorem compileWith_step {D : Design} {f : Flags} (hcert : f.cert.Sound) {C : Compiled D}
    (hC : D.compileWith f = some C) {O : Oracle} (hO : O.TotalOn D) (c : String)
    (env : TickEnv D.iface) (resets : String → Bool) (R : D.State O) :
    C.step O c env resets R = (D.tick .fjfj O c env R resets).1 :=
  Design.compileWith_step hcert hC hO c env resets R

/-- **The compiled outputs under any flags with a sound certificate**
(`Design.compileWith_outputs`): `compile_outputs` under
`compileWith_step`'s hypotheses. -/
theorem compileWith_outputs {D : Design} {f : Flags} (hcert : f.cert.Sound)
    {C : Compiled D} (hC : D.compileWith f = some C) {O : Oracle} (hO : O.TotalOn D)
    (c : String) (env : TickEnv D.iface) (resets : String → Bool) (R : D.State O) :
    C.outputs O c env resets R = (D.tick .fjfj O c env R resets).2.out.observe :=
  Design.compileWith_outputs hcert hC hO c env resets R

/-- **The compiled `fire` wires under any flags with a sound certificate**
(`Design.compileWith_fired`): `compile_fired` under `compileWith_step`'s
hypotheses. -/
theorem compileWith_fired {D : Design} {f : Flags} (hcert : f.cert.Sound)
    {C : Compiled D} (hC : D.compileWith f = some C) {O : Oracle} (hO : O.TotalOn D)
    (c : String) (env : TickEnv D.iface) (resets : String → Bool) (R : D.State O) :
    ((C.fired O c env resets R).filter (·.2)).map (·.1) =
        (D.tick .fjfj O c env R resets).2.fired.fired ∧
      ((C.fired O c env resets R).filter (!·.2)).map (·.1) =
        (D.tick .fjfj O c env R resets).2.fired.failed.map (·.1) :=
  Design.compileWith_fired hcert hC hO c env resets R

/-- **The static conflict analysis is a sound certificate**
(`Certificate.static_sound`): after the items before a rule in a
schedule, over any leaves, when `Body.skipCheck` names a leaf for the
rule (every earlier item that calls it is a rule conflict-free with it,
or one of the environment's items independent of it, `Action.Independent`,
and no port-0 write between two rules exclusive by their guards reaches
an instance both guards read through port 1) and the rule's condition
holds as the circuits read it, the earlier items wrote nothing at the
leaf, and nothing at all if the rule writes it. -/
theorem static_sound : Certificate.static.Sound := Certificate.static_sound

/-- **Keeping every check is a sound certificate**
(`Certificate.dynamic_sound`): it names no leaf. -/
theorem dynamic_sound : Certificate.dynamic.Sound := Certificate.dynamic_sound

/-- **Kôika's compiler is correct** (`Design.compilePlain_step`):
`compile_step` for the circuits with none of the optimizations
(`Design.compilePlain`, `Flags.plain`: every check kept, a port's writes
merged by priority, nothing folded; `tuna verilog --no-opt`). -/
theorem compilePlain_step {D : Design} {C : Compiled D} (hC : D.compilePlain = some C)
    {O : Oracle} (hO : O.TotalOn D) (c : String) (env : TickEnv D.iface) (resets : String → Bool)
    (R : D.State O) :
    C.step O c env resets R = (D.tick .fjfj O c env R resets).1 :=
  Design.compilePlain_step hC hO c env resets R

/-! ## The netlist of the SystemVerilog emitter

Every theorem here is about what the emitter prints: `Verilog.buildAll`,
the hash-consed netlist of the design's circuits (`Verilog.build`, nodes
added by `mkNode`) with the wires of the derived resets' signals appended,
and the plan of it the printer writes. The proof modules state them for
every netlist that extends `build`'s (`Verilog.Built.Extending`), well
formed as a builder where the printer's expressions are concerned, of
which `buildAll` is one (`Verilog.buildAll_extending`,
`Verilog.buildAll_wf`). -/

/-- **The netlist is the cycle semantics** (`Design.netlist_step_wf`): for
a well-formed design that compiles (`Design.compile`), an oracle total on
its externs and a declared clock `c`, the netlist that the SystemVerilog
emitter prints (`Verilog.buildAll`) steps, in a tick of `c`, each leaf as
its root node says (`Built.step`: a register to the value of its
next-state node, a memory and an extern by their port nodes), and the
state it gives is the one a tick of the cycle semantics in `Mode.fjfj`
commits. The expressions the printer writes of the nodes mean them
(`printed_step`); what is not proved is the text it makes of them. The
netlist takes a derived reset's assertion as the circuits do, as an input
the tick's settles and commit give (`Compiled.start`, `Compiled.resetsAt`),
and `netlist_derived` says that the wire it computes for each one is its
assertion, that input on the tick's clock; the printed module reads the
wire there (`printed_step`). -/
theorem netlist_step {D : Design} {C : Compiled D} (hwf : D.WF) (hC : D.compile = some C)
    {O : Oracle} (hO : O.TotalOn D) {c : String} (hc : c ∈ D.clocks) (env : TickEnv D.iface)
    (resets : String → Bool) (R : D.State O) :
    (Verilog.buildAll D C).step C O c env resets R = (D.tick .fjfj O c env R resets).1 :=
  Design.netlist_step_wf (Verilog.buildAll_extending D C) hwf hC hO hc env resets R

/-- **The netlist's outputs** (`Design.netlist_outputs_wf`): under
`netlist_step`'s hypotheses, what the environment sees of the netlist's
tick (`Built.outputs`: a value method's `ret` node if its `ok` node is
`1`, and whether an action method's `ok` node is `1`) is what it sees of
the cycle semantics', without the reasons of failures. -/
theorem netlist_outputs {D : Design} {C : Compiled D} (hwf : D.WF) (hC : D.compile = some C)
    {O : Oracle} (hO : O.TotalOn D) {c : String} (hc : c ∈ D.clocks) (env : TickEnv D.iface)
    (resets : String → Bool) (R : D.State O) :
    (Verilog.buildAll D C).outputs C O c env resets R =
      (D.tick .fjfj O c env R resets).2.out.observe :=
  Design.netlist_outputs_wf (Verilog.buildAll_extending D C) hwf hC hO hc env resets R

/-- **The netlist's fire nodes** (`Design.netlist_fired`): for a design
that compiles, an oracle total on its externs and a declared clock `c`,
the rules whose `fire` node is `1` in the netlist are the rules the tick
fires, and the others those that fail, each in schedule order. Unlike
`netlist_step` and `netlist_outputs`, this needs no well-formedness:
each rule has its own `fire` node. -/
theorem netlist_fired {D : Design} {C : Compiled D} (hC : D.compile = some C) {O : Oracle}
    (hO : O.TotalOn D) {c : String} (hc : c ∈ D.clocks) (env : TickEnv D.iface)
    (resets : String → Bool) (R : D.State O) :
    (((Verilog.buildAll D C).fired C O c env resets R).filter (·.2)).map (·.1) =
        (D.tick .fjfj O c env R resets).2.fired.fired ∧
      (((Verilog.buildAll D C).fired C O c env resets R).filter (!·.2)).map (·.1) =
        (D.tick .fjfj O c env R resets).2.fired.failed.map (·.1) :=
  Design.netlist_fired (Verilog.buildAll_extending D C) hC hO hc env resets R

/-- **The derived reset wires are their assertions, on every clock**
(`Design.netlist_derived`): for a well-formed design compiled to `C` and
an oracle total on its externs, the derived roots of the netlist the
emitter prints (`Verilog.buildAll`) are the flat module's derived resets,
by name and in order, and for each one, whatever its clock, on every
state `R`, the netlist's node of its signal is at the reset's asserted
level exactly when the reset's condition holds on `R`
(`DerivedReset.asserted`), whatever environment and resets the node is
evaluated with: it reads neither (`Verilog.derivedSignal_correct`,
`Verilog.buildAll_derived`). For one on a clock `c`, the reset the
circuits of a tick of `c` read for it (`Compiled.resetsAt`,
`Circuit.inputReset`, which `netlist_step` and its kin take as an input)
is that wire (`Compiled.resetsAt_derived`): on `R := C.start O c resets
R₀`, the state a tick's circuits read, the wire the printed module
computes is the input the theorems give the registers and externs it
resets. -/
theorem netlist_derived {D : Design} {C : Compiled D} (hwf : D.WF) {O : Oracle}
    (hO : O.TotalOn D) (R : D.State O) (env : TickEnv D.iface) (rs : String → Bool) :
    (Verilog.buildAll D C).derived.map (·.1) = C.flat.body.derived.map (·.name) ∧
      ∀ d ∈ C.flat.body.derived, ∀ i, (d.name, i) ∈ (Verilog.buildAll D C).derived →
        (decide ((Verilog.buildAll D C).val C O
            (cast (C.flat.state_eq_leaves O) (cast (C.state_eq O) R)) env rs i % 2 = 1) ==
              d.polarity.assertedLevel) =
          d.asserted O (fun j => (C.flat.leaves j).toModule)
            (cast (C.flat.state_eq_leaves O) (cast (C.state_eq O) R)) ∧
        ∀ (c : String) (resets : String → Bool), d.clock = c →
          C.resetsAt O c resets R d.name =
            (decide ((Verilog.buildAll D C).val C O
              (cast (C.flat.state_eq_leaves O) (cast (C.state_eq O) R)) env rs i % 2 = 1) ==
                d.polarity.assertedLevel) :=
  Design.netlist_derived hwf hO R env rs

/-- **The netlist's settles are the semantics'**
(`Verilog.Built.DerivedWires.settleAll_eq`, `start_eq`, `asyncReset_eq`,
with `Verilog.buildAll_derivedWires`): for a design compiled to `C` and an
oracle total on its externs, the settle of the netlist the emitter
prints, its derived wires evaluated on the state the pass starts from and
the asynchronous derived resets they assert applied, of whatever clock,
and every level bound to a derived reset set from its wire
(`Verilog.Built.settle`), repeated as many times as the design settles
(`Verilog.Built.settleAll`), is the design's (`Design.settleAll`); so are
the state a tick's circuits read (`Verilog.Built.start`,
`Compiled.start`) and an asynchronous reset between ticks
(`Verilog.Built.asyncReset`, `Design.asyncReset`). The printed module's
tick (`printed_step`) settles so. -/
theorem netlist_settle {D : Design} (C : Compiled D) {O : Oracle} (hO : O.TotalOn D) :
    (∀ s, (Verilog.buildAll D C).settleAll C O s = D.settleAll O s) ∧
      (∀ c resets R, (Verilog.buildAll D C).start C O c resets R = C.start O c resets R) ∧
      ∀ rs s, (Verilog.buildAll D C).asyncReset C O rs s = D.asyncReset O rs s :=
  ⟨(Verilog.buildAll_derivedWires D C).settleAll_eq (C.valueTotal hO),
    (Verilog.buildAll_derivedWires D C).start_eq (C.valueTotal hO),
    (Verilog.buildAll_derivedWires D C).asyncReset_eq (C.valueTotal hO)⟩

/-- **The netlist computes what the circuits do**
(`Verilog.Built.step_of_extending`, with `Compiled.externsIdle_of_wf`):
for a well-formed design compiled under any flags and a declared clock
`c`, on every oracle, the printed netlist's tick of `c` steps the state as
the circuits do (`Compiled.step`). The netlist drives an extern's action
port from its method's clock only, where the circuits of a tick present
every port; a well-formed design calls an action method only from its
clock's schedule, so that the two agree. -/
theorem netlist_build_step {D : Design} {f : Flags} {C : Compiled D} (hwf : D.WF)
    (hC : D.compileWith f = some C) {c : String} (hc : c ∈ D.clocks) (O : Oracle)
    (env : TickEnv D.iface) (resets : String → Bool) (R : D.State O) :
    (Verilog.buildAll D C).step C O c env resets R = C.step O c env resets R :=
  Verilog.Built.step_of_extending (Verilog.buildAll_extending D C) hC hc
    (C.externsIdle_of_wf hwf hC hc) O env resets R

/-- **The netlist's outputs are the circuits'**
(`Verilog.Built.outputs_of_extending`, with `Compiled.methodsApart_of_wf`):
under `netlist_build_step`'s hypotheses, what the environment sees of the
netlist's tick is `Compiled.outputs`. The netlist has one port per method,
converted from the first clock whose schedule calls it; a well-formed
design puts a method in its clock's schedule only. -/
theorem netlist_build_outputs {D : Design} {f : Flags} {C : Compiled D} (hwf : D.WF)
    (hC : D.compileWith f = some C) {c : String} (hc : c ∈ D.clocks) (O : Oracle)
    (env : TickEnv D.iface) (resets : String → Bool) (R : D.State O) :
    (Verilog.buildAll D C).outputs C O c env resets R = C.outputs O c env resets R :=
  Verilog.Built.outputs_of_extending (Verilog.buildAll_extending D C) hc
    (C.methodsApart_of_wf hwf hC hc) O env resets R

/-- **The netlist's fire nodes are the circuits'**
(`Verilog.Built.fired_of_extending`): for any compiled design and
declared clock `c`, the rules of `c`'s schedule with whether each one's
`fire` node is `1` are `Compiled.fired`'s. -/
theorem netlist_build_fired {D : Design} {C : Compiled D} {c : String} (hc : c ∈ D.clocks)
    (O : Oracle) (env : TickEnv D.iface) (resets : String → Bool) (R : D.State O) :
    (Verilog.buildAll D C).fired C O c env resets R = C.fired O c env resets R :=
  Verilog.Built.fired_of_extending (Verilog.buildAll_extending D C) hc O env resets R

/-- **The peephole rules are sound** (`Verilog.mkNode_sound`): the way
the emitter adds a node (`mkNode`: constant folding, algebraic identities
and hash-consing, `simplify` with the nodes a rule builds simplified to
depth four) gives, from a well-formed
netlist and a node whose operands are in it, a well-formed netlist that
extends it and the position of a node whose value, on every state,
environment and resets, is the value the node would have had added as it
is (`MkSound`). -/
theorem mkNode_sound : Verilog.MkSound Verilog.mkNode := Verilog.mkNode_sound

/-! ## The printed expressions mean the netlist -/

/-- **An unfolded node means its node** (`Verilog.Expr.width_ofNode`,
`Verilog.Expr.eval_ofNode`): the expression the printer writes for node
`i` of a netlist (`Expr.ofNode`: the tree of the gates it reads, down to
the nodes with a name of their own, whichever those are, and the atoms)
has the node's width, and in a well-formed netlist, given more fuel than
`i` (the printer gives `i + 1`) and with every name read as its node's
value, evaluates (`Expr.eval`) to the node's value. -/
theorem expr_ofNode {S : Scope} {I : Interface} (O : Oracle)
    (leaves : (j : Fin S.length) → Leaf S[j].2) (R : (j : Fin S.length) → (leaves j).State O)
    (env : TickEnv I) (resets : String → Bool) {b : Verilog.Builder} (named : Nat → Bool)
    (hwf : b.Wf) {fuel i : Nat} (hi : i < b.nodes.size) (hfuel : i < fuel) :
    (Verilog.Expr.ofNode b named fuel i).width = b.width i ∧
      (Verilog.Expr.ofNode b named fuel i).eval O leaves R env resets
          (fun k => (Verilog.Netlist.values O leaves R env resets b.nodes)[k]?.getD 0) =
        (Verilog.Netlist.values O leaves R env resets b.nodes)[i]?.getD 0 :=
  ⟨Verilog.Expr.width_ofNode b named fuel i, Verilog.Expr.eval_ofNode hwf hi hfuel⟩

/-- **A wire's definition means its node** (`Verilog.Expr.width_define`,
`Verilog.Expr.eval_define`): the expression the printer assigns to the
wire of node `i` (`Expr.define`: its own gate or memory read on the
unfoldings of its operands) has the node's width and, under
`expr_ofNode`'s hypotheses, evaluates to the node's value, so that the
netlist's values solve the module's wire equations. -/
theorem expr_define {S : Scope} {I : Interface} (O : Oracle)
    (leaves : (j : Fin S.length) → Leaf S[j].2) (R : (j : Fin S.length) → (leaves j).State O)
    (env : TickEnv I) (resets : String → Bool) {b : Verilog.Builder} (named : Nat → Bool)
    (hwf : b.Wf) {fuel i : Nat} (hi : i < b.nodes.size) (hfuel : i < fuel) :
    (Verilog.Expr.define b named fuel i).width = b.width i ∧
      (Verilog.Expr.define b named fuel i).eval O leaves R env resets
          (fun k => (Verilog.Netlist.values O leaves R env resets b.nodes)[k]?.getD 0) =
        (Verilog.Netlist.values O leaves R env resets b.nodes)[i]?.getD 0 :=
  ⟨Verilog.Expr.width_define b named fuel i, Verilog.Expr.eval_define hwf hi hfuel⟩

/-- **The plan's expressions mean the netlist** (`Verilog.Plan.eval_unfold`,
`Verilog.Plan.wires_sound`, `Verilog.Plan.calls_sound`, with
`Verilog.printed_wf`): in the expressions the printer writes for the
netlist it prints for the externs of `lib` (`Verilog.printed`, `buildAll`'s
with the readiness of the instances whose actions accept every call the
constant 1) and its plan (`Verilog.plan`), on every state, environment
and resets, every root (`Built.unfold`: a register's next value, a
memory's or an extern's port, an output, a `fire`, a derived reset's
wire) evaluates to its node's value, every wire's definition to its
node's value, and every extern call's argument to the value of the call
node's operand. -/
theorem printed_wires {D : Design} (C : Compiled D) (lib : List Externs.Extern) (O : Oracle)
    (R : (j : Fin C.flat.S.length) → (C.flat.leaves j).State O) (env : TickEnv D.iface)
    (resets : String → Bool) :
    let B := Verilog.printed D C lib
    (∀ i, Verilog.Plan.eval B C O R env resets (B.unfold i) = B.val C O R env resets i) ∧
      (∀ p ∈ (Verilog.plan B).wires,
        Verilog.Plan.eval B C O R env resets p.2 = B.val C O R env resets p.1) ∧
      ∀ p ∈ (Verilog.plan B).calls, ∃ a ∈ (B.builder.get p.1).args,
        Verilog.Plan.eval B C O R env resets p.2 = B.val C O R env resets a :=
  ⟨Verilog.Plan.eval_unfold (Verilog.printed_wf (C := C) lib) C O R env resets,
    Verilog.Plan.wires_sound (Verilog.printed_wf (C := C) lib),
    Verilog.Plan.calls_sound (Verilog.printed_wf (C := C) lib)⟩

/-- **The printed module is the cycle semantics** (`Design.printed_ready_step`,
from `Design.printed_step_wf` and `Verilog.Plan.specialize_step`): under
`netlist_step`'s hypotheses and an oracle under which the instances that
the printed module binds to library modules whose readiness is `1'b1`
accept every call (`Verilog.ReadyOracle`, what those modules do), the tick
of `c` that the printed module computes from the plan's expressions
(`Plan.step`: each leaf as its root expressions say, with every name read
as its node's value, which `printed_wires` shows the module's wires and
calls agree with, and `printed_solution_unique` the only reading that
solves its equations) gives the state a tick of the cycle semantics
commits. The printed netlist is `buildAll`'s with those readinesses the
constant 1 and every node that reads one added again by the peephole
rules (`Verilog.Built.specialize`); where they are 1 it computes what
`buildAll`'s does (`Verilog.Built.specialize_stepCore` and its kin), and
its derived resets' wires are `buildAll`'s own nodes, on every oracle.
The module reads the resets as its text does: a register's reset and an
`inputReset` of a derived reset as its wire at the reset's asserted level
(`Verilog.Plan.readAt`, `Verilog.Built.readReset`), of a port as the tick
samples it, and the externs' reset ports as the tick's commit presents
them (`Compiled.resetsAt`: the instances' `rst` and `arst`, scaffolding);
and it settles around the tick from its wires (`Verilog.Built.start`,
`Verilog.Built.settleAll`, `netlist_settle`), so that the asynchronous
derived resets of every clock, before and after the tick, are the wires'
doing. A register reads only resets of its own clock
(`Design.resetOnClock_of_wf`), where the wire is the commit's input
(`netlist_derived`), and the circuits read a reset nowhere else
(`FlatModule.compile_log`). What is not proved is the text:
`Expr.print`, the names, the sensitivity lists, and the scaffolding of
registers, memories and instances. -/
theorem printed_step {D : Design} {C : Compiled D} (lib : List Externs.Extern) (hwf : D.WF)
    (hC : D.compile = some C) {O : Oracle} (hO : O.TotalOn D) (hR : Verilog.ReadyOracle lib C O)
    {c : String} (hc : c ∈ D.clocks) (env : TickEnv D.iface) (resets : String → Bool)
    (R : D.State O) :
    (Verilog.plan (Verilog.printed D C lib)).step (Verilog.printed D C lib) C O c env resets R =
      (D.tick .fjfj O c env R resets).1 :=
  Design.printed_ready_step lib hwf hC hO hR hc env resets R

/-- **The printed module's outputs** (`Design.printed_ready_outputs`): under
`printed_step`'s hypotheses, what the environment sees of the printed
module's tick (`Plan.outputs`, from the `ret` and `ok` expressions, on the
state the netlist's start leaves) is what it sees of the cycle
semantics'. -/
theorem printed_outputs {D : Design} {C : Compiled D} (lib : List Externs.Extern) (hwf : D.WF)
    (hC : D.compile = some C) {O : Oracle} (hO : O.TotalOn D) (hR : Verilog.ReadyOracle lib C O)
    {c : String} (hc : c ∈ D.clocks) (env : TickEnv D.iface) (resets : String → Bool)
    (R : D.State O) :
    (Verilog.plan (Verilog.printed D C lib)).outputs (Verilog.printed D C lib) C O c env resets R =
      (D.tick .fjfj O c env R resets).2.out.observe :=
  Design.printed_ready_outputs lib hwf hC hO hR hc env resets R

/-- **The printed module's fire expressions** (`Design.printed_ready_fired`):
under `netlist_fired`'s hypotheses and `printed_step`'s on the oracle,
the rules whose `fire` expression is `1` in the printed module are the
rules the tick fires, and the others those that fail, each in schedule
order. -/
theorem printed_fired {D : Design} {C : Compiled D} (lib : List Externs.Extern)
    (hC : D.compile = some C) {O : Oracle} (hO : O.TotalOn D) (hR : Verilog.ReadyOracle lib C O)
    {c : String} (hc : c ∈ D.clocks) (env : TickEnv D.iface) (resets : String → Bool)
    (R : D.State O) :
    (((Verilog.plan (Verilog.printed D C lib)).fired (Verilog.printed D C lib) C O c env resets
        R).filter (·.2)).map (·.1) = (D.tick .fjfj O c env R resets).2.fired.fired ∧
      (((Verilog.plan (Verilog.printed D C lib)).fired (Verilog.printed D C lib) C O c env resets
        R).filter (!·.2)).map (·.1) = (D.tick .fjfj O c env R resets).2.fired.failed.map (·.1) :=
  Design.printed_ready_fired lib hC hO hR hc env resets R

/-- **The printed module's wire equations have one solution**
(`Verilog.Plan.solutionAt_unique`, from `Verilog.Plan.solution_val` and
`Verilog.Plan.solution_unique`, with `Verilog.printed_wf` and
`Verilog.printed_derivedWires`): in the printed module of the netlist of
a compiled design, with an oracle total on its externs, on every state
and environment, the netlist's values solve its equations as its text
reads them (`Plan.SolutionAt`: every wire is its definition's value,
`wire n_i = e_i;`, every derived reset's wire its expression's, every
extern call, a name an instance drives, reads as the netlist says, and
the expressions read a derived reset as its wire and a port as `ports`
says), and every solution reads every name, a wire, an extern call or a
derived reset's wire, as its node's value. The equations are acyclic and
in order: each wire's expression reads only earlier names
(`Verilog.Expr.refs_define_lt`), so by strong induction on the node each
wire's expression evaluates in any solution as on the netlist's values
(`Verilog.Expr.eval_congr`); and a derived reset's wire reads no reset
(`Verilog.Built.DerivedWires.val_congr`), so the resets the expressions
read are the same in every solution. -/
theorem printed_solution_unique {D : Design} (C : Compiled D) (lib : List Externs.Extern)
    {O : Oracle} (hO : O.TotalOn D)
    (R : (j : Fin C.flat.S.length) → (C.flat.leaves j).State O) (env : TickEnv D.iface)
    (ports : String → Bool) :
    let B := Verilog.printed D C lib
    let rd := B.readReset C (B.val C O R env ports) ports
    (Verilog.plan B).SolutionAt B C O R env ports (B.val C O R env rd) ∧
      ∀ wire, (Verilog.plan B).SolutionAt B C O R env ports wire →
        ∀ i, ((Verilog.plan B).named i = true ∨ i ∈ B.derived.map (·.2)) →
          wire i = B.val C O R env rd i :=
  let h := Verilog.Plan.solutionAt_unique (Verilog.printed_wf (C := C) lib)
    (Verilog.printed_derivedWires (C := C) lib) (C.valueTotal hO) R env ports
  ⟨h.1, fun wire hsol i hi => h.2 wire hsol i (hi.elim .inl (.inr ∘ .inr))⟩

/-- **The printed module is the cycle semantics under any reading of its
names** (`Design.printed_ready_step_any`): under `printed_step`'s
hypotheses, for any solution `wire` of the printed module's equations as
its text reads them (`printed_solution_unique`), the derived resets'
wires among them, on the state of the leaves the netlist's start leaves
(`Verilog.Built.start`: the tick's levels set, which the module reads as
its reset ports, and the netlist settled from its wires) and with the
ports read as the tick samples them, the tick of `c` that the module
computes with its names read by `wire` (`Plan.stepWith`, a derived reset
read as its wire in `wire`) gives the state a tick of the cycle
semantics commits. -/
theorem printed_step_any {D : Design} {C : Compiled D} (lib : List Externs.Extern) (hwf : D.WF)
    (hC : D.compile = some C) {O : Oracle} (hO : O.TotalOn D) (hR : Verilog.ReadyOracle lib C O)
    {c : String} (hc : c ∈ D.clocks) (env : TickEnv D.iface) (resets : String → Bool)
    (R : D.State O) {wire : Nat → Nat}
    (hsol : (Verilog.plan (Verilog.printed D C lib)).SolutionAt (Verilog.printed D C lib) C O
      (cast (C.flat.state_eq_leaves O) (cast (C.state_eq O)
        ((Verilog.printed D C lib).start C O c resets R))) env
      (C.resetsAt O c resets ((Verilog.printed D C lib).start C O c resets R)) wire) :
    (Verilog.plan (Verilog.printed D C lib)).stepWith (Verilog.printed D C lib) C O c env resets R
        wire = (D.tick .fjfj O c env R resets).1 :=
  Design.printed_ready_step_any lib hwf hC hO hR hc env resets R hsol

/-- **The printed module's outputs under any reading of its names**
(`Design.printed_ready_outputs_any`): under `printed_step_any`'s
hypotheses, what the environment sees of the printed module's tick
(`Plan.outputsWith`) is what it sees of the cycle semantics'. -/
theorem printed_outputs_any {D : Design} {C : Compiled D} (lib : List Externs.Extern) (hwf : D.WF)
    (hC : D.compile = some C) {O : Oracle} (hO : O.TotalOn D) (hR : Verilog.ReadyOracle lib C O)
    {c : String} (hc : c ∈ D.clocks) (env : TickEnv D.iface) (resets : String → Bool)
    (R : D.State O) {wire : Nat → Nat}
    (hsol : (Verilog.plan (Verilog.printed D C lib)).SolutionAt (Verilog.printed D C lib) C O
      (cast (C.flat.state_eq_leaves O) (cast (C.state_eq O)
        ((Verilog.printed D C lib).start C O c resets R))) env
      (C.resetsAt O c resets ((Verilog.printed D C lib).start C O c resets R)) wire) :
    (Verilog.plan (Verilog.printed D C lib)).outputsWith (Verilog.printed D C lib) C O c env resets
        R wire = (D.tick .fjfj O c env R resets).2.out.observe :=
  Design.printed_ready_outputs_any lib hwf hC hO hR hc env resets R hsol

/-- **The printed module's fire expressions under any reading of its
names** (`Design.printed_ready_fired_any`): under `printed_step_any`'s
hypotheses but well-formedness, the rules whose `fire` expression is `1`
(`Plan.firedWith`) are the rules the tick fires, and the others those
that fail, each in schedule order. -/
theorem printed_fired_any {D : Design} {C : Compiled D} (lib : List Externs.Extern)
    (hC : D.compile = some C) {O : Oracle} (hO : O.TotalOn D) (hR : Verilog.ReadyOracle lib C O)
    {c : String} (hc : c ∈ D.clocks) (env : TickEnv D.iface) (resets : String → Bool)
    (R : D.State O) {wire : Nat → Nat}
    (hsol : (Verilog.plan (Verilog.printed D C lib)).SolutionAt (Verilog.printed D C lib) C O
      (cast (C.flat.state_eq_leaves O) (cast (C.state_eq O)
        ((Verilog.printed D C lib).start C O c resets R))) env
      (C.resetsAt O c resets ((Verilog.printed D C lib).start C O c resets R)) wire) :
    (((Verilog.plan (Verilog.printed D C lib)).firedWith (Verilog.printed D C lib) C O c env resets
        R wire).filter (·.2)).map (·.1) = (D.tick .fjfj O c env R resets).2.fired.fired ∧
      (((Verilog.plan (Verilog.printed D C lib)).firedWith (Verilog.printed D C lib) C O c env resets
        R wire).filter (!·.2)).map (·.1) =
          (D.tick .fjfj O c env R resets).2.fired.failed.map (·.1) :=
  Design.printed_ready_fired_any lib hC hO hR hc env resets R hsol

/-- **The printed derived wires are their assertions, on every clock**
(`Design.printed_ready_derived`): in any solution of the printed module's
wire equations, on any state, the expression the printer gives a derived
reset's wire (`plan`'s derived root, the unfolding of its node, one of
`buildAll`'s, which the printed netlist keeps) evaluates to the node's
value, at the reset's asserted level exactly when the reset's condition
holds, whatever its clock, so that for each derived reset on `c` the
reset the circuits of a tick of `c` read for it (`Compiled.resetsAt`) is
whether the printed wire is at its asserted level (`netlist_derived`). No
hypothesis on the readiness: the wires read `buildAll`'s nodes. -/
theorem printed_derived {D : Design} {C : Compiled D} (lib : List Externs.Extern) (hwf : D.WF)
    {O : Oracle} (hO : O.TotalOn D) (R : D.State O) (env : TickEnv D.iface) (rs : String → Bool)
    {wire : Nat → Nat}
    (hsol : (Verilog.plan (Verilog.printed D C lib)).Solution (Verilog.printed D C lib) C O
      (cast (C.flat.state_eq_leaves O) (cast (C.state_eq O) R)) env rs wire) :
    (Verilog.plan (Verilog.printed D C lib)).derived =
        (Verilog.printed D C lib).derived.map
          (fun p => (p.1, (Verilog.printed D C lib).unfold p.2)) ∧
      ∀ d ∈ C.flat.body.derived, ∀ i, (d.name, i) ∈ (Verilog.printed D C lib).derived →
        (decide (((Verilog.printed D C lib).unfold i).eval O C.flat.leaves
            (cast (C.flat.state_eq_leaves O) (cast (C.state_eq O) R)) env rs wire % 2 = 1) ==
              d.polarity.assertedLevel) =
          d.asserted O (fun j => (C.flat.leaves j).toModule)
            (cast (C.flat.state_eq_leaves O) (cast (C.state_eq O) R)) ∧
        ∀ (c : String) (resets : String → Bool), d.clock = c →
          C.resetsAt O c resets R d.name =
            (decide (((Verilog.printed D C lib).unfold i).eval O C.flat.leaves
              (cast (C.flat.state_eq_leaves O) (cast (C.state_eq O) R)) env rs wire % 2 = 1) ==
                d.polarity.assertedLevel) :=
  Design.printed_ready_derived lib hwf hO R env rs hsol

/-! ## Optimizations -/

/-- **A local rewrite that is sound at every node is sound everywhere**
(`Action.rewrite_cycleEquiv`, `Action.rewrite_evalEquiv`): if `f` returns
an action equivalent to its argument, in a cycle and in the kernel
(`Action.Equiv`), so does `Action.rewrite f`, which applies it at every
node, children first. -/
theorem rewrite_equiv {S : Scope} (f : {Γ : Ctx} → {τ : Ty} → Action S Γ τ → Action S Γ τ)
    (hf : ∀ {Γ : Ctx} {τ : Ty} (a : Action S Γ τ), Action.Equiv a (f a)) {Γ : Ctx} {τ : Ty}
    (a : Action S Γ τ) : Action.Equiv a (Action.rewrite f a) :=
  ⟨Action.rewrite_evalEquiv f (fun a => (hf a).1) a,
    Action.rewrite_cycleEquiv f (fun a => (hf a).2) a⟩

/-- **A tick-equivalent top body ticks the same** (`Design.applyTop_tick_node`):
for a design whose top module is a node over `cs`, replacing the node's
parts by tick-equivalent ones (`Body.TickEquiv`, what every pass of
`Tuna.Opt` is proved to produce) keeps every tick's state, log and
results for the environment, failures told apart only up to their
reasons. The states and logs of the two designs are the same type by
definition. No other hypotheses. -/
theorem opt_tick_node {S : Scope} {I : Interface} (O : Oracle) (name : String)
    (cs : (j : Fin S.length) → Module S[j].2)
    {p p' : Body.Parts S I} (h : Body.TickEquiv O cs p p') (c : String) (env : TickEnv I)
    (s : (Design.ofTopParts name cs p).State O) (rs : String → Bool) :
    let D := Design.ofTopParts name cs p
    let D' := Design.ofTopParts name cs p'
    (D.tick .fjfj O c env s rs).1 = (D'.tick .fjfj O c env s rs).1 ∧
      (D.tick .fjfj O c env s rs).2.log = (D'.tick .fjfj O c env s rs).2.log ∧
      (D.tick .fjfj O c env s rs).2.out.forget = (D'.tick .fjfj O c env s rs).2.out.forget :=
  Design.applyTop_tick_node name cs h c env s rs

/-- **An optimization ticks the same** (`Design.applyTop_tick`): an
optimization that makes tick-equivalent parts of every body keeps every
tick of every design: the same state and log (`HEq`, since the states'
types are the same only after a case on the top module: a leaf at the
top is left alone) and the same results up to failures. -/
theorem opt_tick (O : Oracle) (o : BodyOpt)
    (ho : ∀ {S : Scope} {I : Interface} (p : Body.Parts S I)
      (cs : (j : Fin S.length) → Module S[j].2), Body.TickEquiv O cs p (o p))
    (D : Design) (c : String) (env : TickEnv D.iface) (rs : String → Bool) (s : D.State O)
    (s' : (D.applyTop o).State O) (hs : HEq s s') :
    HEq (D.tick .fjfj O c env s rs).1 ((D.applyTop o).tick .fjfj O c env s' rs).1 ∧
      HEq (D.tick .fjfj O c env s rs).2.log ((D.applyTop o).tick .fjfj O c env s' rs).2.log ∧
      (D.tick .fjfj O c env s rs).2.out.forget =
        ((D.applyTop o).tick .fjfj O c env s' rs).2.out.forget :=
  Design.applyTop_tick o ho D c env rs s s' hs

/-- **An optimization that keeps every rule reports the same rules**
(`Design.applyTop_fired`): with `Body.SameFired`, a tick of the
optimized design reports the same rules fired and failed, up to why they
failed. -/
theorem opt_fired (O : Oracle) (o : BodyOpt)
    (ho : ∀ {S : Scope} {I : Interface} (p : Body.Parts S I)
      (cs : (j : Fin S.length) → Module S[j].2), Body.SameFired O cs p (o p))
    (D : Design) (c : String) (env : TickEnv D.iface) (rs : String → Bool) (s : D.State O)
    (s' : (D.applyTop o).State O) (hs : HEq s s') :
    (D.tick .fjfj O c env s rs).2.fired.forget =
      ((D.applyTop o).tick .fjfj O c env s' rs).2.fired.forget :=
  Design.applyTop_fired o ho D c env rs s s' hs

/-- **An optimized design compiles when the design did**
(`Design.applyTop_compile`): an optimization keeps the children of the
top node, which is all the circuit compiler asks of it. -/
theorem opt_compile (o : BodyOpt) (D : Design) :
    (D.applyTop o).compile.isSome = D.compile.isSome :=
  Design.applyTop_compile o D

/-- **An optimization of the schedule alone keeps the kernel**
(`Design.denot_applyTop`): the kernel never reads a schedule, so the
optimized design's denotation is the design's, in both modes. -/
theorem opt_denot (o : BodyOpt) (ho : o.ScheduleOnly) (mode : Mode) (O : Oracle) (D : Design) :
    (D.applyTop o).denot mode O = D.denot mode O :=
  Design.denot_applyTop o ho mode O D

/-- **ORAAT through an optimization of the schedule** (`Design.oraat_tree_applyTop`):
every tick of a node-shaped design whose top body's schedule an
optimization changed is replayed by the original's kernel, under
`oraat_tree`'s hypotheses for the optimized design (no externs, well
formed, the rule names distinct, a declared clock), from the state the tick starts in to the state it commits: a
reordered schedule changes which rules fire together, never what the
rules do. -/
theorem oraat_opt (o : BodyOpt) (ho : o.ScheduleOnly) (O : Oracle) {S : Scope} {I : Interface}
    (name : String) (p : Body.Parts S I)
    (cs : (j : Fin S.length) → Module S[j].2)
    (hno : (Design.ofTopParts name cs p).externs = [])
    (hwf : ((Design.ofTopParts name cs p).applyTop o).WF)
    (hnames : (Design.ofTopParts name cs p).ruleNames.Nodup) {c : String}
    (hc : c ∈ I.clocks) {rs : String → Bool}
    (env : TickEnv I) (R : (j : Fin S.length) → (cs j).State O) :
    Design.Replays .fjfj O (Design.ofTopParts name cs p)
      (((Design.ofTopParts name cs p).applyTop o).tickSteps .fjfj O c env R rs)
      R (((Design.ofTopParts name cs p).applyTop o).tick .fjfj O c env R rs).1 :=
  Design.oraat_tree_applyTop o ho O name p cs hno hwf hnames hc env R

/-- **Constant folding is sound** (`Opt.foldConsts_tickEquiv`,
`Opt.foldConsts_kernelEquiv`, `Opt.foldConsts_sameFired`): over any
children, the folded parts tick as the parts do and mean the same to the
kernel, and report the same rules. -/
theorem foldConsts_sound {S : Scope} {I : Interface} (O : Oracle)
    (cs : (j : Fin S.length) → Module S[j].2) (p : Body.Parts S I) :
    Body.Equiv O cs p (Opt.foldConsts p) ∧ Body.SameFired O cs p (Opt.foldConsts p) :=
  ⟨⟨Opt.foldConsts_tickEquiv O cs p, Opt.foldConsts_kernelEquiv _ p⟩,
    Opt.foldConsts_sameFired O cs p⟩

/-- **Rules that call no instance in common commute in a schedule**
(`Body.itemsCommute_of_disjoint`): a rule's run within a cycle depends on
the log at the instances it calls only and leaves the other logs as they
were, so two such rules leave the same log and results in either order
(`Body.ItemsCommute`), whatever the children. -/
theorem itemsCommute_of_disjoint {S : Scope} (O : Oracle) (cs : (j : Fin S.length) → Module S[j].2)
    (b : Body S) (c : String) (i j : Fin b.rules.length)
    (hij : b.rules[i].Disjoint b.rules[j] = true) :
    Body.ItemsCommute O cs b c (.rule i) (.rule j) :=
  Body.itemsCommute_of_disjoint O cs b c i j hij

/-- **Exclusive rules commute in a schedule** (`Body.itemsCommute_of_exclusive`):
two rules of which at most one can fire from any log, and after one of
which the other fails (`Body.Exclusive`), leave the same log and results
in either order. -/
theorem itemsCommute_of_exclusive {S : Scope} (O : Oracle) (cs : (j : Fin S.length) → Module S[j].2)
    (b : Body S) (c : String) (i j : Fin b.rules.length) (h : Body.Exclusive O cs b i j) :
    Body.ItemsCommute O cs b c (.rule i) (.rule j) :=
  Body.itemsCommute_of_exclusive O cs b c i j h

/-- **Dropping the rules that always fail is sound**
(`Opt.dropDeadRules_tickEquiv`, `Opt.dropDeadRules_kernelEquiv`,
`Opt.dropDeadRules_fired`): over any children, the parts without them
tick as the parts do and mean the same to the kernel, and every tick
fires the same rules; only the dropped rules' failures go unreported. -/
theorem dropDeadRules_sound {S : Scope} {I : Interface} (O : Oracle)
    (cs : (j : Fin S.length) → Module S[j].2) (p : Body.Parts S I) :
    Body.Equiv O cs p (Opt.dropDeadRules p) ∧
      ∀ (c : String) (env : Option (TickEnv I)) (path : List String) (R : Body.ChildState O cs)
        (L : Body.ChildLog cs),
        ((Module.node (Body.ofParts I p) cs).runSchedule .fjfj O c env path R L).2.2.fired =
          ((Module.node (Body.ofParts I (Opt.dropDeadRules p)) cs).runSchedule .fjfj O c env path
            R L).2.2.fired :=
  ⟨⟨Opt.dropDeadRules_tickEquiv O cs p, Opt.dropDeadRules_kernelEquiv _ p⟩,
    Opt.dropDeadRules_fired O cs p⟩

/-- **Conditions already decided are sound** (`Opt.assumeConds_tickEquiv`,
`Opt.assumeConds_sameFired`, `Opt.assumeConds_kernelEquiv`,
`Tuna.Proofs.Assume`): over leaf children, the parts with every condition
that an enclosing test or a guard already passed decides replaced by its
value (`Opt.assumeConds`) tick as the parts do and report the same rules,
and over any children they mean the same to the kernel. A fact is learned
only of a condition without action calls, and used only later in the same
run of the same body, where it runs again to the same value, succeeds and
changes nothing but β: a leaf's read looks at the state the cycle started
in and at the earlier rules' log, never at the rule's own, and finds its
mark already in the rule's log; a kernel's value call reads the state the
rule started in. -/
theorem assumeConds_sound {S : Scope} {I : Interface} (O : Oracle)
    (cs : (j : Fin S.length) → Module S[j].2) (hcs : Module.LeafChildren cs) (p : Body.Parts S I) :
    Body.Equiv O cs p (Opt.assumeConds p) ∧ Body.SameFired O cs p (Opt.assumeConds p) :=
  ⟨⟨Opt.assumeConds_tickEquiv O cs hcs p, Opt.assumeConds_kernelEquiv _ p⟩,
    Opt.assumeConds_sameFired O cs hcs p⟩

/-- **Calls merged across exclusive branches are sound**
(`Opt.liftCalls_tickEquiv`, `Opt.liftCalls_sameFired`,
`Opt.liftCalls_kernelEquiv`, `Tuna.Proofs.Lift`): over leaf children, the
parts with the calls of one method in the two branches of a conditional
merged into one call on the multiplexer of the arguments (`Opt.liftCalls`)
tick as the parts do and report the same rules, and over any children they
mean the same to the kernel. Exactly one branch runs, so one call happens
either way, with the argument of the branch taken and in the same place
among the rule's other calls; where the branches are split at the calls
they share, the condition is evaluated again before each part, and a
condition without action calls run again gives its value and changes
nothing but β, as for `assumeConds_sound`. -/
theorem liftCalls_sound {S : Scope} {I : Interface} (O : Oracle)
    (cs : (j : Fin S.length) → Module S[j].2) (hcs : Module.LeafChildren cs) (p : Body.Parts S I) :
    Body.Equiv O cs p (Opt.liftCalls p) ∧ Body.SameFired O cs p (Opt.liftCalls p) :=
  ⟨⟨Opt.liftCalls_tickEquiv O cs hcs p, Opt.liftCalls_kernelEquiv _ p⟩,
    Opt.liftCalls_sameFired O cs hcs p⟩

/-- **Independent rules commute in a schedule**
(`Body.itemsCommute_of_independent`, `Tuna.Proofs.Reads`): over leaf
children (`Module.LeafChildren`: registers, memories, externs, reset levels
and childless nodes, what the top of a flattened design has,
`Module.flatChildren_leafChildren`), two rules that share only instances
both of them merely read (`Rule.Independent`) leave the same log and
results in either order. A read of a leaf returns what the state and the
earlier rules' writes say and marks itself only, so each rule runs as it
would have alone and the two logs append in either order. -/
theorem itemsCommute_of_independent {S : Scope} (O : Oracle)
    (cs : (j : Fin S.length) → Module S[j].2) (hcs : Module.LeafChildren cs) (b : Body S)
    (c : String) (i j : Fin b.rules.length) (h : b.rules[i].Independent b.rules[j] = true) :
    Body.ItemsCommute O cs b c (.rule i) (.rule j) :=
  Body.itemsCommute_of_independent O cs hcs b c i j h

/-- **Rules with exclusive guards are exclusive** (`Body.exclusive_of_guards`,
`Tuna.Proofs.Guard`): over leaf children, two rules written `when g`
(`Action.guard?`) whose guards read only and can never both hold by their
syntax (`Action.disjoint`: `g` and `¬g`; two unsigned comparisons of one
expression `e` with constants, or their negations, whose intervals of `e`
do not meet (`Action.bound?`: `e == 3` and `e == 5`, `e <u 3` and `5 <u
e`); a conjunction with such a conjunct against the other; a disjunction
with every disjunct against the other; the shared expression found by the
structural equality `Action.beqHet`, sound by `Action.beqHet_spec`) are
exclusive (`Body.Exclusive`): at most one of them
fires from any log, and after it fires the other's guard fails or is false,
since a port-1 read the guard made forbade a port-0 write of the body, and
a port-0 read or an extern's read after a write fails. -/
theorem exclusive_of_guards {S : Scope} (O : Oracle)
    (cs : (j : Fin S.length) → Module S[j].2) (hcs : Module.LeafChildren cs) (b : Body S)
    (i j : Fin b.rules.length) (h : b.rules[i].ExclusiveGuards b.rules[j] = true) :
    Body.Exclusive O cs b i j :=
  Body.exclusive_of_guards O cs hcs b i j h

/-- **Conflict-free rules commute in a schedule**
(`Body.itemsCommute_of_conflictFree`, `Tuna.Proofs.Reorder`): Bluespec's
conflict-free relation, independent or with exclusive guards
(`Rule.ConflictFree`), over leaf children. -/
theorem itemsCommute_of_conflictFree {S : Scope} (O : Oracle)
    (cs : (j : Fin S.length) → Module S[j].2) (hcs : Module.LeafChildren cs) (b : Body S)
    (c : String) (i j : Fin b.rules.length) (h : b.rules[i].ConflictFree b.rules[j] = true) :
    Body.ItemsCommute O cs b c (.rule i) (.rule j) :=
  Body.itemsCommute_of_conflictFree O cs hcs b c i j h

/-- **Reordering a schedule is sound** (`Opt.reorder_tickEquiv`,
`Opt.reorder_kernelEquiv`, `Tuna.Proofs.Reorder`): over leaf children, the
parts with the schedule of `c` put in the order `order` asks for as far as
conflict freedom allows (`Opt.reorder`: a stable insertion in which an item
passes the items it should precede while both are conflict-free rules, each
pass a swap of two commuting items, `Opt.sortBy_foldl`) tick as the parts
do and mean the same to the kernel (the schedule alone changed); the rules
are reported in the new order, the same rules fired and failed
(`reorder_fired`). `Design.flatten_reorder` says it of a flattened
design's ticks, at the same state type, with nothing to assume. -/
theorem reorder_sound {S : Scope} {I : Interface} (O : Oracle)
    (cs : (j : Fin S.length) → Module S[j].2) (hcs : Module.LeafChildren cs) (c : String)
    (order : List Nat) (p : Body.Parts S I) : Body.Equiv O cs p (Opt.reorder c order p) :=
  ⟨Opt.reorder_tickEquiv_of_leafChildren O cs hcs c order p,
    Opt.reorder_kernelEquiv _ c order p⟩

/-- **Reordering a schedule reports the same rules**
(`Opt.reorder_permFired`, `Tuna.Proofs.Reorder`): over leaf children,
the schedules `Opt.reorder` leaves fire the same rules and fail the same
rules as before, in their own order (`Body.PermFired`, `Fired.Perm`: the
lists of rules fired, and of the names of those failed, are permutations
of each other), since each swap of two commuting items reports the two
in the other order. A failure's reason may change: a rule that fails
after one whose guard excludes its own may fail for another reason than
before it. `Design.flatten_reorder_fired` says it of a flattened design's
ticks. -/
theorem reorder_fired {S : Scope} {I : Interface} (O : Oracle)
    (cs : (j : Fin S.length) → Module S[j].2) (hcs : Module.LeafChildren cs) (c : String)
    (order : List Nat) (p : Body.Parts S I) : Body.PermFired O cs p (Opt.reorder c order p) :=
  Opt.reorder_permFired_of_leafChildren O cs hcs c order p

/-- **ORAAT with externs through an optimization of the schedule**
(`Design.oraat_externs_applyTop`): every tick of a node-shaped design whose
top body's schedule an optimization changed is replayed by the original's
kernel, under `oraat_externs`'s hypotheses for the optimized design (flat
with externs, well formed, the rule names distinct, the externs
call-driven, a declared clock), from the state the tick starts in to the
state it commits, in either mode. With `opt_denot`, the kernel replaying it
is the optimized design's as well. -/
theorem oraat_opt_externs (o : BodyOpt) (ho : o.ScheduleOnly) (mode : Mode) (O : Oracle)
    {S : Scope} {I : Interface} (name : String) (p : Body.Parts S I)
    (cs : (j : Fin S.length) → Module S[j].2)
    (hflat : ((Design.ofTopParts name cs p).applyTop o).top.flatExt)
    (hwf : ((Design.ofTopParts name cs p).applyTop o).WF)
    (hnames : (((Design.ofTopParts name cs p).applyTop o).rules.map (·.2.1)).Nodup)
    (hO : O.CallDrivenOn ((Design.ofTopParts name cs p).applyTop o)) {c : String}
    (hc : c ∈ I.clocks) {rs : String → Bool}
    (env : TickEnv I) (R : (j : Fin S.length) → (cs j).State O) :
    Design.Replays mode O (Design.ofTopParts name cs p)
      (((Design.ofTopParts name cs p).applyTop o).tickSteps mode O c env R rs)
      R (((Design.ofTopParts name cs p).applyTop o).tick mode O c env R rs).1 :=
  Design.oraat_externs_applyTop o ho mode O name p cs hflat hwf hnames hO hc env R

/-- **An optimization that permutes the schedules keeps well-formedness**
(`Design.wf_applyTop`): a design's problems read a schedule only through
how often each rule, instance and method occurs in it, so a design with its
top's schedules permuted (`BodyOpt.Permutes`) has the design's problems. -/
theorem opt_wf (o : BodyOpt) (ho : o.Permutes) (D : Design) : (D.applyTop o).WF ↔ D.WF :=
  Design.wf_applyTop o ho D

/-- **The scheduler changes the schedules only** (`Opt.schedule_scheduleOnly`,
`Tuna.Opt.Schedule`): whatever order its analysis of the ports chooses,
for whatever kinds of children, so `opt_denot`, `oraat_opt` and
`oraat_opt_externs` apply to it. -/
theorem schedule_scheduleOnly (kind : Nat → Opt.ChildKind) :
    BodyOpt.ScheduleOnly (Opt.schedule kind) :=
  Opt.schedule_scheduleOnly kind

/-- **The scheduler permutes each schedule** (`Opt.schedule_permutes`): the
order chosen is applied by a stable sort of the items, so each schedule of
a clock port is a permutation of itself and every other is kept, and
`opt_wf` applies: `Design.schedule` keeps well-formedness. -/
theorem schedule_permutes (kind : Nat → Opt.ChildKind) :
    BodyOpt.Permutes (Opt.schedule kind) :=
  Opt.schedule_permutes kind

end Tuna.Theorems

namespace Tuna.Theorems

/-! ## The printer's names -/

/-- **The names the printer invents are distinct and no reserved words**
(`Verilog.names_fresh`, `Tuna.Proofs.NetlistNames`): the identifiers
`emitBuilt` declares in its module are made by `Verilog.fresh` in two
blocks, `Verilog.portNames` (the clock and reset ports, the value and
action methods' ports and the leaves, whose names are those of the
registers, memories and instances; from no name taken) and
`Verilog.wireNames` (the wires of the registers', memories' and externs'
inputs, of the rules' `fire`s, of the extern calls' results, the other
wires, and the variable of the loops that fill memories; from the names the
first block took); and whatever the bases, every name the two make
(`portNames.all`, `wireNames.all`) is distinct from the others and from
SystemVerilog's reserved words (`Verilog.keywords`). So the module declares
no identifier twice and no reserved word as one.

Not covered: the identifiers the printer writes that are not of the
module's scope, and so cannot clash with these: the module's own name and
the modules it instantiates (the definitions' name space), the ports and
parameters of an instance (`ExtPort.name`, the library modules'
`libraryPorts` and parameters: the instantiated module's names, whose
clashes the emitter reports as errors), and the files of `$readmemh`
(strings); nor the fallbacks `emitBuilt` would print for a position out of
range (`leaf<j>`, `n<i>`, `ext<i>`), not proved to be unreached; nor that
`emitBuilt` prints these names and no others, which is its definition, not
a theorem. -/
theorem names_fresh {α β : Type} (clocks resets : List String) (I : Interface)
    (leaves : List (Option String)) (inputs fires : List (α × String))
    (calls : List (β × String)) (others : List (Nat × String)) :
    let ports := (Verilog.portNames clocks resets I leaves).run {}
    let wires := ((Verilog.wireNames inputs fires calls others).run ports.2).1
    (Verilog.portNames.all ports.1 ++ Verilog.wireNames.all wires).Nodup ∧
      ∀ n ∈ Verilog.portNames.all ports.1 ++ Verilog.wireNames.all wires,
        n ∉ Verilog.keywords :=
  Verilog.names_fresh clocks resets I leaves inputs fires calls others

end Tuna.Theorems
