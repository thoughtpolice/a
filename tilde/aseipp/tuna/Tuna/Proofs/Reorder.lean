-- SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
-- SPDX-License-Identifier: Apache-2.0

module

public import Tuna.Semantics.Equiv
public import Tuna.Opt.Local
public import Tuna.Flat.Basic
public import Tuna.Proofs.Schedule
public import Tuna.Proofs.KernelEquiv
public import Tuna.Proofs.Equiv
public import Tuna.Proofs.Flat
public import Tuna.Proofs.Reads
public import Tuna.Proofs.Guard

/-!
# Reordering a schedule

Why `Opt.reorder` is sound, given that conflict-free rules commute
(`Body.ItemsCommute`, proved over leaf children in `Tuna.Proofs.Reads` and
`Tuna.Proofs.Guard`):

- `Opt.bubble` moves an item left past items it may pass only, each step a
  swap of two adjacent commuting items (`Body.foldl_swap_adjacent`), so it
  keeps the log and the results of a schedule (`Opt.bubble_foldl`), and so
  does `Opt.sortBy`, a `bubble` per item (`Opt.sortBy_foldl`);
- `Opt.reorder` sorts a schedule with `ok` the static conflict analysis
  (`Body.Parts.conflictFree`), so it is a tick equivalence when
  conflict-free rules commute (`Opt.reorder_tickEquiv`), and it changes the
  schedule only, so it keeps the kernel (`Opt.reorder_kernelEquiv`);
- a design whose top is a node ticks the same with its top's schedule
  reordered (`Design.reorder_tick`), and so does a flattened one
  (`Design.flatten_reorder_tick`), whose children are leaves
  (`Module.flatChildren_leafChildren`) as the conflict analysis assumes;
- over leaf children conflict-free rules do commute
  (`Body.itemsCommute_of_conflictFree`: independent ones by
  `Tuna.Proofs.Reads`, ones with exclusive guards by `Tuna.Proofs.Guard`),
  so the pass is a tick equivalence with nothing else to assume
  (`Opt.reorder_tickEquiv_of_leafChildren`), and a flattened design ticks
  the same reordered (`Design.flatten_reorder`).

The reordered schedule reports the rules fired in its own order, which
`Body.TickEquiv` does not compare: the same rules fire, and the same fail,
in another order (`Opt.reorder_permFired`, `Body.PermFired`), since each
swap of two commuting items reports the two rules in the other order
(`Body.ItemsCommute`, `Fired.Perm`); and so a flattened design reports the
same rules reordered (`Design.flatten_reorder_fired`). The failures are
compared by name: a rule that fails after one whose guard excludes its
own may fail for another reason than before it.
-/

@[expose] public section

namespace Tuna

namespace Opt

variable {S : Scope}

/-- Moving `x` left through `rev` (the items before it, reversed) with
`bubble`, when every pass is of two commuting items, leaves the same log
and results, and reports the same rules in another order: each pass is a
swap of adjacent commuting items. -/
theorem bubble_foldl (O : Oracle) (cs : (j : Fin S.length) → Module S[j].2) (b : Body S)
    (c : String) {A : Type} (f : A → SchedItem S b.iface b.rules.length) (ok before : A → A → Bool)
    (hok : ∀ x y, ok x y = true → Body.ItemsCommute O cs b c (f x) (f y))
    (env : Option (TickEnv b.iface)) (path : List String) (R : Body.ChildState O cs) (x : A)
    (rev : List A) :
    let run := fun acc item =>
      b.runItem .fjfj (Module.childInvokers .fjfj O cs) (Module.childRun .fjfj O c cs path) env
        path R item acc
    ∀ (rest : List A) (acc : Body.ChildLog cs × TickOut b.iface × Fired),
      (((rev.reverse ++ [x] ++ rest).map f).foldl run acc).1 =
          (((bubble ok before x rev).reverse ++ rest).map f |>.foldl run acc).1 ∧
        (((rev.reverse ++ [x] ++ rest).map f).foldl run acc).2.1 =
          (((bubble ok before x rev).reverse ++ rest).map f |>.foldl run acc).2.1 ∧
        (((rev.reverse ++ [x] ++ rest).map f).foldl run acc).2.2.Perm
          (((bubble ok before x rev).reverse ++ rest).map f |>.foldl run acc).2.2 := by
  intro run
  induction rev with
  | nil => intro rest acc; exact ⟨rfl, rfl, .refl _⟩
  | cons y rev ih =>
    intro rest acc
    unfold bubble
    split
    · -- `x` passes `y`: swap the two, then move on with `y` after `x`
      rename_i h
      have hc := hok y x (Bool.and_eq_true_iff.mp h).2
      have hs := Body.foldl_swap_adjacent O cs b c hc env path R ((rev.reverse).map f)
        (rest.map f) acc
      have ih' := ih (y :: rest) acc
      simp only [List.reverse_cons, List.map_append, List.map_cons,
        List.append_assoc, List.cons_append, List.nil_append] at hs ih' ⊢
      exact ⟨hs.1.trans ih'.1, hs.2.1.trans ih'.2.1, hs.2.2.trans ih'.2.2⟩
    · -- `x` stays: the same list
      simp only [List.reverse_cons, List.append_assoc, List.cons_append, List.nil_append, true_and]
      exact .refl _

/-- Inserting the items one by one with `bubble`, from the reversed prefix
`rev`, leaves the same log and results as running `rev` then the items,
and reports the same rules in another order. -/
theorem foldl_bubble_foldl (O : Oracle) (cs : (j : Fin S.length) → Module S[j].2) (b : Body S)
    (c : String) {A : Type} (f : A → SchedItem S b.iface b.rules.length) (ok before : A → A → Bool)
    (hok : ∀ x y, ok x y = true → Body.ItemsCommute O cs b c (f x) (f y))
    (env : Option (TickEnv b.iface)) (path : List String) (R : Body.ChildState O cs)
    (items : List A) :
    let run := fun acc item =>
      b.runItem .fjfj (Module.childInvokers .fjfj O cs) (Module.childRun .fjfj O c cs path) env
        path R item acc
    ∀ (rev : List A) (acc : Body.ChildLog cs × TickOut b.iface × Fired),
      (((rev.reverse ++ items).map f).foldl run acc).1 =
          (((items.foldl (fun rev x => bubble ok before x rev) rev).reverse.map f).foldl run
            acc).1 ∧
        (((rev.reverse ++ items).map f).foldl run acc).2.1 =
          (((items.foldl (fun rev x => bubble ok before x rev) rev).reverse.map f).foldl run
            acc).2.1 ∧
        (((rev.reverse ++ items).map f).foldl run acc).2.2.Perm
          (((items.foldl (fun rev x => bubble ok before x rev) rev).reverse.map f).foldl run
            acc).2.2 := by
  intro run
  induction items with
  | nil => intro rev acc; simp only [List.append_nil, List.foldl_nil, true_and]; exact .refl _
  | cons x items ih =>
    -- `x` inserted into `rev`, then the rest
    intro rev acc
    have hb := bubble_foldl O cs b c f ok before hok env path R x rev items acc
    have ih' := ih (bubble ok before x rev) acc
    simp only [List.append_assoc, List.cons_append, List.nil_append, List.foldl_cons] at hb ih' ⊢
    exact ⟨hb.1.trans ih'.1, hb.2.1.trans ih'.2.1, hb.2.2.trans ih'.2.2⟩

/-- **Sorting by passes of commuting items.** A schedule sorted with
`sortBy`, which only ever passes two items `ok` allows, leaves the same
log and results as the schedule itself, and reports the same rules in
another order (`Fired.Perm`), when `ok` allows commuting items only. -/
theorem sortBy_foldl (O : Oracle) (cs : (j : Fin S.length) → Module S[j].2) (b : Body S)
    (c : String) {A : Type} (f : A → SchedItem S b.iface b.rules.length) (ok before : A → A → Bool)
    (hok : ∀ x y, ok x y = true → Body.ItemsCommute O cs b c (f x) (f y))
    (env : Option (TickEnv b.iface)) (path : List String) (R : Body.ChildState O cs)
    (items : List A) (acc : Body.ChildLog cs × TickOut b.iface × Fired) :
    let run := fun acc item =>
      b.runItem .fjfj (Module.childInvokers .fjfj O cs) (Module.childRun .fjfj O c cs path) env
        path R item acc
    (((sortBy ok before items).map f).foldl run acc).1 = ((items.map f).foldl run acc).1 ∧
      (((sortBy ok before items).map f).foldl run acc).2.1 = ((items.map f).foldl run acc).2.1 ∧
      (((sortBy ok before items).map f).foldl run acc).2.2.Perm ((items.map f).foldl run acc).2.2 :=
  have h := foldl_bubble_foldl O cs b c f ok before hok env path R items [] acc
  ⟨h.1.symm, h.2.1.symm, h.2.2.symm⟩

end Opt

/-- **Reordering is a tick equivalence.** When conflict-free rules commute,
`Opt.reorder` leaves every schedule's log and results as they were: on
the clock it reorders, the sort only passes conflict-free rules, and the
other clocks' schedules are kept. -/
theorem Opt.reorder_tickEquiv {S : Scope} {I : Interface} (O : Oracle)
    (cs : (j : Fin S.length) → Module S[j].2) (c : String) (order : List Nat)
    (p : Body.Parts S I)
    (hcomm : ∀ i j : Fin p.rules.length, p.rules[i].ConflictFree p.rules[j] = true →
      Body.ItemsCommute O cs (Body.ofParts I p) c (.rule i) (.rule j)) :
    Body.TickEquiv O cs p (Opt.reorder c order p) := by
  have hok : ∀ x y : SchedItem S I p.rules.length × Nat, p.conflictFree x.1 y.1 = true →
      Body.ItemsCommute O cs (Body.ofParts I p) c x.1 y.1 := by
    rintro ⟨x, _⟩ ⟨y, _⟩ h
    -- only two rules are conflict-free
    cases x <;> cases y <;> simp only [Body.Parts.conflictFree, Bool.false_eq_true] at h
    exact hcomm _ _ h
  unfold Opt.reorder
  dsimp only
  refine Body.TickEquiv.of_schedule O cs _ _ rfl rfl fun c' env path R L => ?_
  rw [Body.runSchedule_ofParts, Body.runSchedule_ofParts]
  have hrun := fun acc item => Body.runItem_withSchedule .fjfj p
    (fun c'' => if c'' = c then
      ((Opt.sortBy (fun x y => p.conflictFree x.1 y.1)
        (fun x y => decide (order.idxOf x.2 < order.idxOf y.2))
        (p.schedule c).zipIdx).map Prod.fst)
      else p.schedule c'')
    (Module.childInvokers .fjfj O cs) (Module.childRun .fjfj O c' cs path) env path R item acc
  by_cases hc : c' = c
  · -- the sorted schedule: passes of conflict-free, so commuting, rules
    subst hc
    dsimp only
    simp only [↓reduceIte]
    have h := Opt.sortBy_foldl O cs (Body.ofParts I p) c' Prod.fst _
      (fun x y => decide (order.idxOf x.2 < order.idxOf y.2)) hok env path R
      (p.schedule c').zipIdx (L, TickOut.empty _, Fired.empty)
    -- the projection's item type is the body's, equal to the parts' only by unfolding
    erw [List.zipIdx_map_fst] at h
    exact ⟨h.1.symm.trans (congrArg Prod.fst (List.foldl_eq_of_eq hrun _ _)),
      h.2.1.symm.trans (congrArg (·.2.1) (List.foldl_eq_of_eq hrun _ _))⟩
  · -- every other clock's schedule is unchanged
    dsimp only
    simp only [hc, ↓reduceIte]
    exact ⟨congrArg Prod.fst (List.foldl_eq_of_eq hrun _ _),
      congrArg (·.2.1) (List.foldl_eq_of_eq hrun _ _)⟩

/-- **Reordering reports the same rules.** When conflict-free rules
commute, the schedules `Opt.reorder` leaves fire the same rules as before
and fail the same rules, in another order (`Body.PermFired`): the sort
only swaps adjacent commuting items, and each swap reports the two rules
in the other order. The failures are compared by name only: a rule whose
guard excludes an earlier one's may fail, after that rule fired, for
another reason than it fails for before it. -/
theorem Opt.reorder_permFired {S : Scope} {I : Interface} (O : Oracle)
    (cs : (j : Fin S.length) → Module S[j].2) (c : String) (order : List Nat)
    (p : Body.Parts S I)
    (hcomm : ∀ i j : Fin p.rules.length, p.rules[i].ConflictFree p.rules[j] = true →
      Body.ItemsCommute O cs (Body.ofParts I p) c (.rule i) (.rule j)) :
    Body.PermFired O cs p (Opt.reorder c order p) := by
  have hok : ∀ x y : SchedItem S I p.rules.length × Nat, p.conflictFree x.1 y.1 = true →
      Body.ItemsCommute O cs (Body.ofParts I p) c x.1 y.1 := by
    rintro ⟨x, _⟩ ⟨y, _⟩ h
    -- only two rules are conflict-free
    cases x <;> cases y <;> simp only [Body.Parts.conflictFree, Bool.false_eq_true] at h
    exact hcomm _ _ h
  unfold Opt.reorder
  dsimp only
  intro c' env path R L
  rw [Body.runSchedule_ofParts, Body.runSchedule_ofParts]
  have hrun := fun acc item => Body.runItem_withSchedule .fjfj p
    (fun c'' => if c'' = c then
      ((Opt.sortBy (fun x y => p.conflictFree x.1 y.1)
        (fun x y => decide (order.idxOf x.2 < order.idxOf y.2))
        (p.schedule c).zipIdx).map Prod.fst)
      else p.schedule c'')
    (Module.childInvokers .fjfj O cs) (Module.childRun .fjfj O c' cs path) env path R item acc
  by_cases hc : c' = c
  · -- the sorted schedule: passes of conflict-free, so commuting, rules
    subst hc
    dsimp only
    simp only [↓reduceIte]
    have h := Opt.sortBy_foldl O cs (Body.ofParts I p) c' Prod.fst _
      (fun x y => decide (order.idxOf x.2 < order.idxOf y.2)) hok env path R
      (p.schedule c').zipIdx (L, TickOut.empty _, Fired.empty)
    -- the projection's item type is the body's, equal to the parts' only by unfolding
    erw [List.zipIdx_map_fst] at h
    exact h.2.2.symm.trans (Fired.Perm.of_eq (congrArg (·.2.2) (List.foldl_eq_of_eq hrun _ _)))
  · -- every other clock's schedule is unchanged
    dsimp only
    simp only [hc, ↓reduceIte]
    exact Fired.Perm.of_eq (congrArg (·.2.2) (List.foldl_eq_of_eq hrun _ _))

/-- `Opt.reorder` changes the schedule only. -/
theorem Opt.reorder_scheduleOnly (c : String) (order : List Nat) :
    BodyOpt.ScheduleOnly (Opt.reorder c order) :=
  fun _ => ⟨_, rfl⟩

/-- Reordering keeps the kernel's meaning: it changes the schedule only. -/
theorem Opt.reorder_kernelEquiv {S : Scope} {I : Interface}
    (subs : (j : Fin S.length) → Denot S[j].2) (c : String) (order : List Nat)
    (p : Body.Parts S I) : Body.KernelEquiv subs p (Opt.reorder c order p) :=
  Body.kernelEquiv_schedule subs p _

/-! ## Designs -/

/-- **A reordered top ticks the same.** A tick of a design whose top is the
node `b` over `cs` ends, with the schedule of `c` reordered, in the same
state, with the same log and the same results for the environment up to
failures, when `b`'s conflict-free rules commute. The design is written
out, so that its state is the reordered design's by definition. -/
theorem Design.reorder_tick (O : Oracle) (name : String) (clocks : List String)
    (resets : List ResetDecl) {S : Scope} (b : Body S) (cs : (j : Fin S.length) → Module S[j].2)
    (c : String) (order : List Nat)
    (hcomm : ∀ i j : Fin b.rules.length, b.rules[i].ConflictFree b.rules[j] = true →
      Body.ItemsCommute O cs b c (.rule i) (.rule j))
    (c' : String) (env : TickEnv b.iface)
    (s : (⟨name, clocks, resets, b.iface, .node b cs⟩ : Design).State O) (rs : String → Bool) :
    let D : Design := ⟨name, clocks, resets, b.iface, .node b cs⟩
    let D' := D.applyTop (Opt.reorder c order)
    (D.tick .fjfj O c' env s rs).1 = (D'.tick .fjfj O c' env s rs).1 ∧
      (D.tick .fjfj O c' env s rs).2.log = (D'.tick .fjfj O c' env s rs).2.log ∧
      (D.tick .fjfj O c' env s rs).2.out.forget = (D'.tick .fjfj O c' env s rs).2.out.forget :=
  -- `b` is `ofParts` of its own parts by structure eta.
  Design.applyTop_tick_node name clocks resets cs
    (Opt.reorder_tickEquiv O cs c order b.parts hcomm) c' env s rs

/-- **A flattened design ticks the same reordered.** For a design whose
top is the node `b` over `cs`, the flattened design, whose children are
leaves (`Module.flatChildren_leafChildren`), ticks the same with the
schedule of `c` of its top reordered, when the flat body's conflict-free
rules commute. -/
theorem Design.flatten_reorder_tick (O : Oracle) (name : String) (clocks : List String)
    (resets : List ResetDecl) {S : Scope} (b : Body S) (cs : (j : Fin S.length) → Module S[j].2)
    (c : String) (order : List Nat)
    (hcomm : ∀ i j : Fin (flatBody b cs).rules.length,
      (flatBody b cs).rules[i].ConflictFree (flatBody b cs).rules[j] = true →
      Body.ItemsCommute O (flatChildren cs) (flatBody b cs) c (.rule i) (.rule j))
    (c' : String) (env : TickEnv b.iface)
    (s : (⟨name, clocks, resets, b.iface, .node b cs⟩ : Design).flatten.State O)
    (rs : String → Bool) :
    let D : Design := (⟨name, clocks, resets, b.iface, .node b cs⟩ : Design).flatten
    let D' := D.applyTop (Opt.reorder c order)
    (D.tick .fjfj O c' env s rs).1 = (D'.tick .fjfj O c' env s rs).1 ∧
      (D.tick .fjfj O c' env s rs).2.log = (D'.tick .fjfj O c' env s rs).2.log ∧
      (D.tick .fjfj O c' env s rs).2.out.forget = (D'.tick .fjfj O c' env s rs).2.out.forget :=
  Design.reorder_tick O name clocks resets (flatBody b cs) (flatChildren cs) c order hcomm c' env
    s rs

/-- **A reordered top reports the same rules**, in another order: under
`Design.reorder_tick`'s hypotheses, the tick fires the same rules and
fails the same rules, by name (`Fired.Perm`). -/
theorem Design.reorder_fired (O : Oracle) (name : String) (clocks : List String)
    (resets : List ResetDecl) {S : Scope} (b : Body S) (cs : (j : Fin S.length) → Module S[j].2)
    (c : String) (order : List Nat)
    (hcomm : ∀ i j : Fin b.rules.length, b.rules[i].ConflictFree b.rules[j] = true →
      Body.ItemsCommute O cs b c (.rule i) (.rule j))
    (c' : String) (env : TickEnv b.iface)
    (s : (⟨name, clocks, resets, b.iface, .node b cs⟩ : Design).State O) (rs : String → Bool) :
    let D : Design := ⟨name, clocks, resets, b.iface, .node b cs⟩
    let D' := D.applyTop (Opt.reorder c order)
    (D.tick .fjfj O c' env s rs).2.fired.Perm (D'.tick .fjfj O c' env s rs).2.fired :=
  -- `b` is `ofParts` of its own parts by structure eta.
  Opt.reorder_permFired O cs c order b.parts hcomm c' (some env) [] s Body.ChildLog.empty

/-! ## Over leaf children -/

/-- Conflict-free rules commute over leaf children: independent ones
because their reads leave each other alone, ones with exclusive guards
because at most one of them fires and the other then fails. -/
theorem Body.itemsCommute_of_conflictFree {S : Scope} (O : Oracle)
    (cs : (j : Fin S.length) → Module S[j].2) (hcs : Module.LeafChildren cs) (b : Body S)
    (c : String) (i j : Fin b.rules.length) (h : b.rules[i].ConflictFree b.rules[j] = true) :
    Body.ItemsCommute O cs b c (.rule i) (.rule j) := by
  unfold Rule.ConflictFree at h
  rcases Bool.or_eq_true_iff.mp h with h | h
  · exact Body.itemsCommute_of_independent O cs hcs b c i j h
  · exact Body.itemsCommute_of_exclusiveGuards O cs hcs b c i j h

/-- **Reordering is a tick equivalence over leaf children**, with nothing
else to assume: the rules it lets pass each other commute. -/
theorem Opt.reorder_tickEquiv_of_leafChildren {S : Scope} {I : Interface} (O : Oracle)
    (cs : (j : Fin S.length) → Module S[j].2) (hcs : Module.LeafChildren cs) (c : String)
    (order : List Nat) (p : Body.Parts S I) : Body.TickEquiv O cs p (Opt.reorder c order p) :=
  Opt.reorder_tickEquiv O cs c order p fun i j h =>
    Body.itemsCommute_of_conflictFree O cs hcs (Body.ofParts I p) c i j h

/-- **A flattened design ticks the same reordered**, with nothing to
assume: its children are leaves. -/
theorem Design.flatten_reorder (O : Oracle) (name : String) (clocks : List String)
    (resets : List ResetDecl) {S : Scope} (b : Body S) (cs : (j : Fin S.length) → Module S[j].2)
    (c : String) (order : List Nat) (c' : String) (env : TickEnv b.iface)
    (s : (⟨name, clocks, resets, b.iface, .node b cs⟩ : Design).flatten.State O)
    (rs : String → Bool) :
    let D : Design := (⟨name, clocks, resets, b.iface, .node b cs⟩ : Design).flatten
    let D' := D.applyTop (Opt.reorder c order)
    (D.tick .fjfj O c' env s rs).1 = (D'.tick .fjfj O c' env s rs).1 ∧
      (D.tick .fjfj O c' env s rs).2.log = (D'.tick .fjfj O c' env s rs).2.log ∧
      (D.tick .fjfj O c' env s rs).2.out.forget = (D'.tick .fjfj O c' env s rs).2.out.forget :=
  Design.flatten_reorder_tick O name clocks resets b cs c order
    (fun i j h => Body.itemsCommute_of_conflictFree O (flatChildren cs)
      (Module.flatChildren_leafChildren cs) (flatBody b cs) c i j h) c' env s rs

/-- **Reordering reports the same rules over leaf children**, with nothing
else to assume. -/
theorem Opt.reorder_permFired_of_leafChildren {S : Scope} {I : Interface} (O : Oracle)
    (cs : (j : Fin S.length) → Module S[j].2) (hcs : Module.LeafChildren cs) (c : String)
    (order : List Nat) (p : Body.Parts S I) : Body.PermFired O cs p (Opt.reorder c order p) :=
  Opt.reorder_permFired O cs c order p fun i j h =>
    Body.itemsCommute_of_conflictFree O cs hcs (Body.ofParts I p) c i j h

/-- **A flattened design reports the same rules reordered**, in another
order, with nothing to assume: its children are leaves. -/
theorem Design.flatten_reorder_fired (O : Oracle) (name : String) (clocks : List String)
    (resets : List ResetDecl) {S : Scope} (b : Body S) (cs : (j : Fin S.length) → Module S[j].2)
    (c : String) (order : List Nat) (c' : String) (env : TickEnv b.iface)
    (s : (⟨name, clocks, resets, b.iface, .node b cs⟩ : Design).flatten.State O)
    (rs : String → Bool) :
    let D : Design := (⟨name, clocks, resets, b.iface, .node b cs⟩ : Design).flatten
    let D' := D.applyTop (Opt.reorder c order)
    (D.tick .fjfj O c' env s rs).2.fired.Perm (D'.tick .fjfj O c' env s rs).2.fired :=
  Design.reorder_fired O name clocks resets (flatBody b cs) (flatChildren cs) c order
    (fun i j h => Body.itemsCommute_of_conflictFree O (flatChildren cs)
      (Module.flatChildren_leafChildren cs) (flatBody b cs) c i j h) c' env s rs

/-! ## Axioms -/

/--
info: 'Tuna.Opt.sortBy_foldl' depends on axioms: [propext, Classical.choice, Quot.sound]
-/
#guard_msgs in
#print axioms Opt.sortBy_foldl

/--
info: 'Tuna.Opt.reorder_tickEquiv' depends on axioms: [propext, Classical.choice, Quot.sound]
-/
#guard_msgs in
#print axioms Opt.reorder_tickEquiv

/--
info: 'Tuna.Opt.reorder_kernelEquiv' depends on axioms: [propext, Classical.choice, Quot.sound]
-/
#guard_msgs in
#print axioms Opt.reorder_kernelEquiv

/--
info: 'Tuna.Design.flatten_reorder' depends on axioms: [propext, Classical.choice, Quot.sound]
-/
#guard_msgs in
#print axioms Design.flatten_reorder

/--
info: 'Tuna.Opt.reorder_permFired' depends on axioms: [propext, Classical.choice, Quot.sound]
-/
#guard_msgs in
#print axioms Opt.reorder_permFired

/--
info: 'Tuna.Design.flatten_reorder_fired' depends on axioms: [propext, Classical.choice, Quot.sound]
-/
#guard_msgs in
#print axioms Design.flatten_reorder_fired

end Tuna
