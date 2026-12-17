-- SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
-- SPDX-License-Identifier: Apache-2.0

module

public import Tuna.Theorems

/-!
# The theorems use no axioms of their own

Every theorem of `Tuna.Theorems` depends on Lean's axioms only, `propext`,
`Classical.choice` and `Quot.sound` (some on fewer), and in particular not
on `sorryAx`: `#guard_msgs` fails the build if the axioms of one ever
change.
-/

open Tuna

/-! ## One rule at a time -/

/-- info: 'Tuna.Theorems.oraat' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms Theorems.oraat

/-- info: 'Tuna.Theorems.oraat_run' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms Theorems.oraat_run

/-- info: 'Tuna.Theorems.oraat_value' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms Theorems.oraat_value

/-- info: 'Tuna.Theorems.oraat_tree' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms Theorems.oraat_tree

/-- info: 'Tuna.Theorems.oraat_tree_run' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms Theorems.oraat_tree_run

/--
info: 'Tuna.Theorems.oraat_tree_value' depends on axioms: [propext, Classical.choice, Quot.sound]
-/
#guard_msgs in
#print axioms Theorems.oraat_tree_value

/-- info: 'Tuna.Theorems.oraat_externs' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms Theorems.oraat_externs

/--
info: 'Tuna.Theorems.oraat_externs_run' depends on axioms: [propext, Classical.choice, Quot.sound]
-/
#guard_msgs in
#print axioms Theorems.oraat_externs_run

/--
info: 'Tuna.Theorems.oraat_externs_value' depends on axioms: [propext, Classical.choice, Quot.sound]
-/
#guard_msgs in
#print axioms Theorems.oraat_externs_value

/--
info: 'Tuna.Theorems.oraat_tree_externs' depends on axioms: [propext, Classical.choice, Quot.sound]
-/
#guard_msgs in
#print axioms Theorems.oraat_tree_externs

/--
info: 'Tuna.Theorems.oraat_tree_externs_run' depends on axioms: [propext, Classical.choice, Quot.sound]
-/
#guard_msgs in
#print axioms Theorems.oraat_tree_externs_run

/--
info: 'Tuna.Theorems.oraat_tree_externs_value' depends on axioms: [propext, Classical.choice, Quot.sound]
-/
#guard_msgs in
#print axioms Theorems.oraat_tree_externs_value

/-- info: 'Tuna.Theorems.tickSteps_fired' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms Theorems.tickSteps_fired

/-- info: 'Tuna.Theorems.tickSteps_value' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms Theorems.tickSteps_value

/--
info: 'Tuna.Theorems.tickSteps_action' depends on axioms: [propext, Classical.choice, Quot.sound]
-/
#guard_msgs in
#print axioms Theorems.tickSteps_action

/--
info: 'Tuna.Theorems.tickSteps_fired_tree' depends on axioms: [propext, Classical.choice, Quot.sound]
-/
#guard_msgs in
#print axioms Theorems.tickSteps_fired_tree

/--
info: 'Tuna.Theorems.tickSteps_value_tree' depends on axioms: [propext, Classical.choice, Quot.sound]
-/
#guard_msgs in
#print axioms Theorems.tickSteps_value_tree

/--
info: 'Tuna.Theorems.tickSteps_action_tree' depends on axioms: [propext, Classical.choice, Quot.sound]
-/
#guard_msgs in
#print axioms Theorems.tickSteps_action_tree

/-! ## Flattening -/

/-- info: 'Tuna.Theorems.flatten_tick' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms Theorems.flatten_tick

/-- info: 'Tuna.Theorems.flatten_denot' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms Theorems.flatten_denot

/--
info: 'Tuna.Theorems.flatten_settleAll' depends on axioms: [propext, Classical.choice, Quot.sound]
-/
#guard_msgs in
#print axioms Theorems.flatten_settleAll

/-- info: 'Tuna.Theorems.settle_replays' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms Theorems.settle_replays

/--
info: 'Tuna.Theorems.flatten_isFlat' depends on axioms: [propext, Classical.choice, Quot.sound]
-/
#guard_msgs in
#print axioms Theorems.flatten_isFlat

/--
info: 'Tuna.Theorems.flatten_toFlat?' depends on axioms: [propext, Classical.choice, Quot.sound]
-/
#guard_msgs in
#print axioms Theorems.flatten_toFlat?

/-- info: 'Tuna.Theorems.flatten_compile' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms Theorems.flatten_compile

/-! ## Refinement -/

/-- info: 'Tuna.Theorems.refines_refl' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms Theorems.refines_refl

/--
info: 'Tuna.Theorems.refines_trans' depends on axioms: [propext, Classical.choice, Quot.sound]
-/
#guard_msgs in
#print axioms Theorems.refines_trans

/-- info: 'Tuna.Theorems.body_refines' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms Theorems.body_refines

/-- info: 'Tuna.Theorems.replace_refines' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms Theorems.replace_refines

/--
info: 'Tuna.Theorems.refines_behaviors' depends on axioms: [propext, Classical.choice, Quot.sound]
-/
#guard_msgs in
#print axioms Theorems.refines_behaviors

/-! ## Relational specifications -/

/--
info: 'Tuna.Theorems.refinesSpec_ofDenot' depends on axioms: [propext, Classical.choice, Quot.sound]
-/
#guard_msgs in
#print axioms Theorems.refinesSpec_ofDenot

/--
info: 'Tuna.Theorems.refinesSpec_refl' depends on axioms: [propext, Classical.choice, Quot.sound]
-/
#guard_msgs in
#print axioms Theorems.refinesSpec_refl

/--
info: 'Tuna.Theorems.spec_refines_refl' depends on axioms: [propext, Classical.choice, Quot.sound]
-/
#guard_msgs in
#print axioms Theorems.spec_refines_refl

/--
info: 'Tuna.Theorems.spec_refines_trans' depends on axioms: [propext, Classical.choice, Quot.sound]
-/
#guard_msgs in
#print axioms Theorems.spec_refines_trans

/--
info: 'Tuna.Theorems.refinesSpec_trans' depends on axioms: [propext, Classical.choice, Quot.sound]
-/
#guard_msgs in
#print axioms Theorems.refinesSpec_trans

/--
info: 'Tuna.Theorems.refinesSpec_behaviors' depends on axioms: [propext, Classical.choice, Quot.sound]
-/
#guard_msgs in
#print axioms Theorems.refinesSpec_behaviors

/--
info: 'Tuna.Theorems.spec_behaviors' depends on axioms: [propext, Classical.choice, Quot.sound]
-/
#guard_msgs in
#print axioms Theorems.spec_behaviors

/--
info: 'Tuna.Theorems.body_refinesSpec' depends on axioms: [propext, Classical.choice, Quot.sound]
-/
#guard_msgs in
#print axioms Theorems.body_refinesSpec

/--
info: 'Tuna.Theorems.body_spec_refines' depends on axioms: [propext, Classical.choice, Quot.sound]
-/
#guard_msgs in
#print axioms Theorems.body_spec_refines

/--
info: 'Tuna.Theorems.evalRel_ofDenot' depends on axioms: [propext, Classical.choice, Quot.sound]
-/
#guard_msgs in
#print axioms Theorems.evalRel_ofDenot

/--
info: 'Tuna.Theorems.body_denotRel_ofDenot' depends on axioms: [propext, Classical.choice, Quot.sound]
-/
#guard_msgs in
#print axioms Theorems.body_denotRel_ofDenot

/--
info: 'Tuna.Theorems.replace_refinesSpec' depends on axioms: [propext, Classical.choice, Quot.sound]
-/
#guard_msgs in
#print axioms Theorems.replace_refinesSpec

/-! ## The compiler -/

/-- info: 'Tuna.Theorems.compile_step' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms Theorems.compile_step

/-- info: 'Tuna.Theorems.compile_outputs' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms Theorems.compile_outputs

/-- info: 'Tuna.Theorems.compile_fired' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms Theorems.compile_fired

/--
info: 'Tuna.Theorems.compileWith_step' depends on axioms: [propext, Classical.choice, Quot.sound]
-/
#guard_msgs in
#print axioms Theorems.compileWith_step

/--
info: 'Tuna.Theorems.compileWith_outputs' depends on axioms: [propext, Classical.choice, Quot.sound]
-/
#guard_msgs in
#print axioms Theorems.compileWith_outputs

/--
info: 'Tuna.Theorems.compileWith_fired' depends on axioms: [propext, Classical.choice, Quot.sound]
-/
#guard_msgs in
#print axioms Theorems.compileWith_fired

/-- info: 'Tuna.Theorems.static_sound' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms Theorems.static_sound

/-- info: 'Tuna.Theorems.dynamic_sound' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms Theorems.dynamic_sound

/--
info: 'Tuna.Theorems.compilePlain_step' depends on axioms: [propext, Classical.choice, Quot.sound]
-/
#guard_msgs in
#print axioms Theorems.compilePlain_step

/-! ## The netlist of the SystemVerilog emitter -/

/-- info: 'Tuna.Theorems.netlist_step' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms Theorems.netlist_step

/--
info: 'Tuna.Theorems.netlist_outputs' depends on axioms: [propext, Classical.choice, Quot.sound]
-/
#guard_msgs in
#print axioms Theorems.netlist_outputs

/--
info: 'Tuna.Theorems.netlist_fired' depends on axioms: [propext, Classical.choice, Quot.sound]
-/
#guard_msgs in
#print axioms Theorems.netlist_fired

/--
info: 'Tuna.Theorems.netlist_derived' depends on axioms: [propext, Classical.choice, Quot.sound]
-/
#guard_msgs in
#print axioms Theorems.netlist_derived

/--
info: 'Tuna.Theorems.netlist_settle' depends on axioms: [propext, Classical.choice, Quot.sound]
-/
#guard_msgs in
#print axioms Theorems.netlist_settle

/--
info: 'Tuna.Theorems.netlist_build_step' depends on axioms: [propext, Classical.choice, Quot.sound]
-/
#guard_msgs in
#print axioms Theorems.netlist_build_step

/--
info: 'Tuna.Theorems.netlist_build_outputs' depends on axioms: [propext, Classical.choice, Quot.sound]
-/
#guard_msgs in
#print axioms Theorems.netlist_build_outputs

/--
info: 'Tuna.Theorems.netlist_build_fired' depends on axioms: [propext, Classical.choice, Quot.sound]
-/
#guard_msgs in
#print axioms Theorems.netlist_build_fired

/-- info: 'Tuna.Theorems.mkNode_sound' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms Theorems.mkNode_sound

/-! ## The printed expressions mean the netlist -/

/-- info: 'Tuna.Theorems.expr_ofNode' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms Theorems.expr_ofNode

/-- info: 'Tuna.Theorems.expr_define' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms Theorems.expr_define

/-- info: 'Tuna.Theorems.printed_wires' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms Theorems.printed_wires

/-- info: 'Tuna.Theorems.printed_step' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms Theorems.printed_step

/-- info: 'Tuna.Theorems.printed_outputs' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms Theorems.printed_outputs

/-- info: 'Tuna.Theorems.printed_fired' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms Theorems.printed_fired

/-- info: 'Tuna.Theorems.printed_solution_unique' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms Theorems.printed_solution_unique

/-- info: 'Tuna.Theorems.printed_step_any' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms Theorems.printed_step_any

/-- info: 'Tuna.Theorems.printed_outputs_any' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms Theorems.printed_outputs_any

/-- info: 'Tuna.Theorems.printed_fired_any' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms Theorems.printed_fired_any

/--
info: 'Tuna.Theorems.printed_derived' depends on axioms: [propext, Classical.choice, Quot.sound]
-/
#guard_msgs in
#print axioms Theorems.printed_derived

/-! ## Optimizations -/

/-- info: 'Tuna.Theorems.rewrite_equiv' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms Theorems.rewrite_equiv

/-- info: 'Tuna.Theorems.opt_tick_node' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms Theorems.opt_tick_node

/-- info: 'Tuna.Theorems.opt_tick' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms Theorems.opt_tick

/-- info: 'Tuna.Theorems.opt_fired' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms Theorems.opt_fired

/-- info: 'Tuna.Theorems.opt_compile' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms Theorems.opt_compile

/-- info: 'Tuna.Theorems.opt_denot' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms Theorems.opt_denot

/-- info: 'Tuna.Theorems.oraat_opt' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms Theorems.oraat_opt

/-- info: 'Tuna.Theorems.foldConsts_sound' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms Theorems.foldConsts_sound

/-- info: 'Tuna.Theorems.itemsCommute_of_disjoint' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms Theorems.itemsCommute_of_disjoint

/-- info: 'Tuna.Theorems.itemsCommute_of_exclusive' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms Theorems.itemsCommute_of_exclusive

/-- info: 'Tuna.Theorems.dropDeadRules_sound' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms Theorems.dropDeadRules_sound

/-- info: 'Tuna.Theorems.assumeConds_sound' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms Theorems.assumeConds_sound

/-- info: 'Tuna.Theorems.liftCalls_sound' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms Theorems.liftCalls_sound

/-- info: 'Tuna.Theorems.itemsCommute_of_independent' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms Theorems.itemsCommute_of_independent

/-- info: 'Tuna.Theorems.exclusive_of_guards' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms Theorems.exclusive_of_guards

/-- info: 'Tuna.Theorems.itemsCommute_of_conflictFree' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms Theorems.itemsCommute_of_conflictFree

/-- info: 'Tuna.Theorems.reorder_sound' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms Theorems.reorder_sound

/-- info: 'Tuna.Theorems.reorder_fired' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms Theorems.reorder_fired

/-- info: 'Tuna.Theorems.oraat_opt_externs' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms Theorems.oraat_opt_externs

/-- info: 'Tuna.Theorems.opt_wf' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms Theorems.opt_wf

/--
info: 'Tuna.Theorems.schedule_scheduleOnly' depends on axioms: [propext, Classical.choice, Quot.sound]
-/
#guard_msgs in
#print axioms Theorems.schedule_scheduleOnly

/--
info: 'Tuna.Theorems.schedule_permutes' depends on axioms: [propext, Classical.choice, Quot.sound]
-/
#guard_msgs in
#print axioms Theorems.schedule_permutes

/-! ## The printer's names -/

/-- info: 'Tuna.Theorems.names_fresh' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms Theorems.names_fresh
