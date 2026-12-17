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
info: 'Tuna.Theorems.flatten_isFlat' depends on axioms: [propext, Classical.choice, Quot.sound]
-/
#guard_msgs in
#print axioms Theorems.flatten_isFlat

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
