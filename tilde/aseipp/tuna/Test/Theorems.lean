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
