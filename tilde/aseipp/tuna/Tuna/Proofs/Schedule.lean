-- SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
-- SPDX-License-Identifier: Apache-2.0

module

public import Tuna.Semantics.Equiv
public import Tuna.Opt.Local
public import Tuna.Proofs.Semantics

/-!
# Schedules

The schedule side of the optimizations ("Optimizations" in
`notes/design.md`), in `Mode.fjfj`:

- a rule's run within a cycle is local to the instances it calls
  (`Action.instances`, which is a rule's `Rule.footprint`): it leaves the
  rule's log as it was at every other instance (`Body.cycleEval_frame`)
  and depends on the earlier rules' log at those instances only
  (`Body.cycleEval_local`), and logs that are never both nonempty at one
  child append in either order (`Body.ChildLog.append_comm_of_disjoint`);
- so two rules with disjoint footprints commute in a schedule
  (`Body.itemsCommute_of_disjoint`), as do two exclusive rules
  (`Body.itemsCommute_of_exclusive`), and swapping two adjacent commuting
  items keeps the log and the results a schedule leaves
  (`Body.foldl_swap_adjacent`), which is the step every reordering of a
  schedule is made of (`Opt.reorder`, `Tuna.Proofs.Reorder`);
- a rule whose body always fails (`Action.alwaysFails`) fails in every
  run (`Action.cycleEval_alwaysFails`), so dropping such rules with their
  items (`Body.Parts.filterRules`) keeps the log, the results and the rules
  fired of every schedule: `Opt.dropDeadRules` is a tick equivalence
  (`Opt.dropDeadRules_tickEquiv`) that only takes the dead rules' failures
  out of what a tick reports (`Opt.dropDeadRules_fired`).

A swap changes the order in which a tick reports the two rules, which
`Body.TickEquiv` does not compare; `Body.ItemsCommute` says it changes
the order only (`Fired.Perm`), and so does a swap under the schedule's
fold. The lemmas on
bodies built from parts (`cycleValue_ofParts`, `runItem_withSchedule`,
`TickEquiv.of_schedule`) are what a pass of the schedule alone needs.
-/

@[expose] public section

namespace Tuna

/-! ## Rules reported in any order -/

namespace Fired

/-- A report is a permutation of itself. -/
theorem Perm.refl (f : Fired) : f.Perm f := ⟨.refl _, .refl _⟩

/-- Permutations of reports are symmetric. -/
theorem Perm.symm {f f' : Fired} (h : f.Perm f') : f'.Perm f := ⟨h.1.symm, h.2.symm⟩

/-- Permutations of reports compose. -/
theorem Perm.trans {f f' f'' : Fired} (h₁ : f.Perm f') (h₂ : f'.Perm f'') : f.Perm f'' :=
  ⟨h₁.1.trans h₂.1, h₁.2.trans h₂.2⟩

/-- A rule fired after both keeps them permutations of each other. -/
theorem Perm.fire {f f' : Fired} (h : f.Perm f') (n : String) : (f.fire n).Perm (f'.fire n) :=
  ⟨h.1.append_right [n], h.2⟩

/-- A rule failed after both keeps them permutations of each other,
whatever the reasons. -/
theorem Perm.fail {f f' : Fired} (h : f.Perm f') (n : String) (r r' : Failure) :
    (f.fail n r).Perm (f'.fail n r') := by
  refine ⟨h.1, ?_⟩
  simp only [Fired.fail, List.map_append, List.map_cons, List.map_nil]
  exact h.2.append_right _

/-- The same rules run after both keep them permutations of each other. -/
theorem Perm.append {f f' : Fired} (h : f.Perm f') (g : Fired) : (f ++ g).Perm (f' ++ g) := by
  refine ⟨h.1.append_right g.fired, ?_⟩
  change ((f.failed ++ g.failed).map (·.1)).Perm ((f'.failed ++ g.failed).map (·.1))
  simp only [List.map_append]
  exact h.2.append_right _

/-- Equal reports are permutations of each other. -/
theorem Perm.of_eq {f f' : Fired} (h : f = f') : f.Perm f' := h ▸ .refl f

/-- Two rules fired in either order. -/
theorem perm_fire_fire (f : Fired) (a b : String) : ((f.fire a).fire b).Perm ((f.fire b).fire a) :=
  ⟨by simp only [Fired.fire, List.append_assoc, List.cons_append, List.nil_append]
      exact List.Perm.append_left _ (List.Perm.swap _ _ _), .refl _⟩

/-- Two rules failed in either order. -/
theorem perm_fail_fail (f : Fired) (a b : String) (r s : Failure) :
    ((f.fail a r).fail b s).Perm ((f.fail b s).fail a r) := by
  refine ⟨.refl _, ?_⟩
  simp only [Fired.fail, List.map_append, List.map_cons, List.map_nil, List.append_assoc,
    List.cons_append, List.nil_append]
  exact List.Perm.append_left _ (List.Perm.swap _ _ _)

/-- A rule fired and another failed, in either order, the failure for
any reason. -/
theorem perm_fire_fail (f : Fired) (a b : String) (r r' : Failure) :
    ((f.fire a).fail b r).Perm ((f.fail b r').fire a) :=
  ((Perm.refl f).fail b r r').fire a

end Fired

/-! ## Commuting rules -/

/-- Two rules with disjoint footprints call no instance in common. -/
theorem Rule.disjoint_spec {S : Scope} {r₁ r₂ : Rule S} (h : r₁.Disjoint r₂ = true)
    (j : Fin S.length) :
    j ∉ r₁.body.instances ∨ j ∉ r₂.body.instances := by
  unfold Rule.Disjoint Rule.footprint at h
  simp only [List.all_eq_true, Bool.not_eq_eq_eq_not, Bool.not_true] at h
  grind

namespace Body

variable {S : Scope}

/-- Two rules with disjoint footprints commute: each runs as it would
have without the other, and their logs, empty at each other's instances,
append in either order. -/
theorem itemsCommute_of_disjoint (O : Oracle) (cs : (j : Fin S.length) → Module S[j].2)
    (b : Body S) (c : String) (i j : Fin b.rules.length)
    (hij : b.rules[i].Disjoint b.rules[j] = true) : ItemsCommute O cs b c (.rule i) (.rule j) := by
  have hd := Rule.disjoint_spec hij
  unfold ItemsCommute
  intro env path R ⟨L, out, fired⟩
  dsimp only
  rcases hx : cycleEval .fjfj (Module.childInvokers .fjfj O cs) R L b.rules[i].body .nil
      ChildLog.empty [] [] with f₁ | ⟨v₁, ℓ₁, α₁, β₁⟩ <;>
    rcases hy : cycleEval .fjfj (Module.childInvokers .fjfj O cs) R L b.rules[j].body .nil
      ChildLog.empty [] [] with f₂ | ⟨v₂, ℓ₂, α₂, β₂⟩
  · -- both fail
    simp only [runItem, hx, hy, true_and]
    exact Fired.perm_fail_fail _ _ _ _ _
  · -- `i` fails and `j` fires: `i` fails after `j` too
    have h₂ := cycleEval_append_disjoint .fjfj _ R L L _ _ (fun k => (hd k).symm) hy
    simp only [runItem, hx, hy, h₂, true_and]
    exact Fired.Perm.refl _
  · -- `i` fires and `j` fails: `j` fails after `i` too
    have h₁ := cycleEval_append_disjoint .fjfj _ R L L _ _ hd hx
    simp only [runItem, hx, hy, h₁, true_and]
    exact Fired.Perm.refl _
  · -- both fire, each as it would have alone
    have h₁ := cycleEval_append_disjoint .fjfj _ R L L _ _ hd hx
    have h₂ := cycleEval_append_disjoint .fjfj _ R L L _ _ (fun k => (hd k).symm) hy
    simp only [runItem, hx, hy, h₁, h₂, true_and]
    refine ⟨?_, Fired.perm_fire_fire _ _ _⟩
    apply ChildLog.append_comm_of_disjoint
    intro k
    rcases hd k with hk | hk
    · exact .inl (cycleEval_empty_outside .fjfj _ R L _ hx k hk)
    · exact .inr (cycleEval_empty_outside .fjfj _ R L _ hy k hk)

/-- Two exclusive rules commute: whichever fires first, the other fails
after it, so both orders leave the log of the one that fires. -/
theorem itemsCommute_of_exclusive (O : Oracle) (cs : (j : Fin S.length) → Module S[j].2)
    (b : Body S) (c : String) (i j : Fin b.rules.length) (h : Exclusive O cs b i j) :
    ItemsCommute O cs b c (.rule i) (.rule j) := by
  unfold ItemsCommute
  intro env path R ⟨L, out, fired⟩
  have ⟨h0, h1, h2⟩ := h R L
  dsimp only at h0 h1 h2 ⊢
  rcases hx : cycleEval .fjfj (Module.childInvokers .fjfj O cs) R L b.rules[i].body .nil
      ChildLog.empty [] [] with f₁ | ⟨v₁, ℓ₁, α₁, β₁⟩ <;>
    rcases hy : cycleEval .fjfj (Module.childInvokers .fjfj O cs) R L b.rules[j].body .nil
      ChildLog.empty [] [] with f₂ | ⟨v₂, ℓ₂, α₂, β₂⟩
  · -- both fail
    simp only [runItem, hx, hy, true_and]
    exact Fired.perm_fail_fail _ _ _ _ _
  · -- `j` fires, and `i` fails after it, maybe for another reason
    rcases hz : cycleEval .fjfj (Module.childInvokers .fjfj O cs) R (L.append ℓ₂)
        b.rules[i].body .nil ChildLog.empty [] [] with f₃ | r₃
    · simp only [runItem, hx, hy, hz, true_and]
      exact (Fired.perm_fire_fail _ _ _ _ _).symm
    · have := h2 _ hy
      rw [hz] at this
      cases this
  · -- `i` fires, and `j` fails after it, maybe for another reason
    rcases hz : cycleEval .fjfj (Module.childInvokers .fjfj O cs) R (L.append ℓ₁)
        b.rules[j].body .nil ChildLog.empty [] [] with f₃ | r₃
    · simp only [runItem, hx, hy, hz, true_and]
      exact Fired.perm_fire_fail _ _ _ _ _
    · have := h1 _ hx
      rw [hz] at this
      cases this
  · -- both fire: not exclusive
    rw [hx, hy] at h0
    exact absurd ⟨rfl, rfl⟩ h0

/-! ## Running a schedule -/

variable {O : Oracle} {children : (j : Fin S.length) → Module S[j].2}

/-- A schedule run from two accumulators with the same log and results
ends with the same log and results. -/
theorem foldl_runItem_congr (mode : Mode) (b : Body S)
    (inv : (j : Fin S.length) → Invoker O (children j))
    (sub : (j : Fin S.length) → (children j).State O → (children j).Log → (children j).Log × Fired)
    (env : Option (TickEnv b.iface)) (path : List String) (R : ChildState O children)
    (items : List (SchedItem S b.iface b.rules.length)) :
    ∀ acc acc' : ChildLog children × TickOut b.iface × Fired, acc.1 = acc'.1 → acc.2.1 = acc'.2.1 →
      (items.foldl (fun acc item => b.runItem mode inv sub env path R item acc) acc).1 =
          (items.foldl (fun acc item => b.runItem mode inv sub env path R item acc) acc').1 ∧
        (items.foldl (fun acc item => b.runItem mode inv sub env path R item acc) acc).2.1 =
          (items.foldl (fun acc item => b.runItem mode inv sub env path R item acc) acc').2.1 := by
  induction items with
  | nil => intro acc acc' h₁ h₂; exact ⟨h₁, h₂⟩
  | cons item items ih =>
    rintro ⟨L, out, f⟩ ⟨L', out', f'⟩ h₁ h₂
    cases h₁; cases h₂
    exact ih _ _ (runItem_log_out mode b inv sub env path R item L out f f').1
      (runItem_log_out mode b inv sub env path R item L out f f').2

/-- What an item reports of the rules it runs is appended to what was
reported before it, so two reports that are permutations of each other
stay so after it. -/
theorem runItem_perm (mode : Mode) (b : Body S)
    (inv : (j : Fin S.length) → Invoker O (children j))
    (sub : (j : Fin S.length) → (children j).State O → (children j).Log → (children j).Log × Fired)
    (env : Option (TickEnv b.iface)) (path : List String) (R : ChildState O children)
    (item : SchedItem S b.iface b.rules.length) (L : ChildLog children) (out : TickOut b.iface)
    {f f' : Fired} (h : f.Perm f') :
    (b.runItem mode inv sub env path R item (L, out, f)).2.2.Perm
      (b.runItem mode inv sub env path R item (L, out, f')).2.2 := by
  cases item <;> simp only [runItem] <;> repeat' split
  all_goals first | exact h | exact h.fire _ | exact h.fail _ _ _ | exact h.append _

/-- A schedule run from two accumulators with the same log and results,
and reports that are permutations of each other, ends with reports that
are permutations of each other. -/
theorem foldl_runItem_perm (mode : Mode) (b : Body S)
    (inv : (j : Fin S.length) → Invoker O (children j))
    (sub : (j : Fin S.length) → (children j).State O → (children j).Log → (children j).Log × Fired)
    (env : Option (TickEnv b.iface)) (path : List String) (R : ChildState O children)
    (items : List (SchedItem S b.iface b.rules.length)) :
    ∀ acc acc' : ChildLog children × TickOut b.iface × Fired, acc.1 = acc'.1 → acc.2.1 = acc'.2.1 →
      acc.2.2.Perm acc'.2.2 →
      (items.foldl (fun acc item => b.runItem mode inv sub env path R item acc) acc).2.2.Perm
        (items.foldl (fun acc item => b.runItem mode inv sub env path R item acc) acc').2.2 := by
  induction items with
  | nil => intro acc acc' _ _ h; exact h
  | cons item items ih =>
    rintro ⟨L, out, f⟩ ⟨L', out', f'⟩ h₁ h₂ h₃
    cases h₁; cases h₂
    exact ih _ _ (runItem_log_out mode b inv sub env path R item L out f f').1
      (runItem_log_out mode b inv sub env path R item L out f f').2
      (runItem_perm mode b inv sub env path R item L out h₃)

/-- Two adjacent commuting items of a schedule may be swapped: the
schedule leaves the same log and results, and reports the same rules in
another order. -/
theorem foldl_swap_adjacent (O : Oracle) (cs : (j : Fin S.length) → Module S[j].2) (b : Body S)
    (c : String) {x y : SchedItem S b.iface b.rules.length} (h : ItemsCommute O cs b c x y)
    (env : Option (TickEnv b.iface)) (path : List String) (R : ChildState O cs)
    (pre post : List (SchedItem S b.iface b.rules.length))
    (acc : ChildLog cs × TickOut b.iface × Fired) :
    let run := fun acc item =>
      b.runItem .fjfj (Module.childInvokers .fjfj O cs) (Module.childRun .fjfj O c b.binds cs path) env
        path R item acc
    ((pre ++ [x, y] ++ post).foldl run acc).1 = ((pre ++ [y, x] ++ post).foldl run acc).1 ∧
      ((pre ++ [x, y] ++ post).foldl run acc).2.1 =
        ((pre ++ [y, x] ++ post).foldl run acc).2.1 ∧
      ((pre ++ [x, y] ++ post).foldl run acc).2.2.Perm
        ((pre ++ [y, x] ++ post).foldl run acc).2.2 := by
  intro run
  simp only [List.foldl_append, List.foldl_cons, List.foldl_nil]
  have ⟨h₁, h₂, h₃⟩ := h env path R (pre.foldl run acc)
  have ⟨h₁', h₂'⟩ := foldl_runItem_congr .fjfj b (Module.childInvokers .fjfj O cs)
    (Module.childRun .fjfj O c b.binds cs path) env path R post _ _ h₁ h₂
  exact ⟨h₁', h₂', foldl_runItem_perm .fjfj b (Module.childInvokers .fjfj O cs)
    (Module.childRun .fjfj O c b.binds cs path) env path R post _ _ h₁ h₂ h₃⟩

end Body

/-! ## Bodies built from parts -/

namespace Body

variable {S : Scope} {I : Interface}

/-- A node's schedule is its items run in order from the log it is given. -/
theorem runSchedule_ofParts (O : Oracle) (cs : (j : Fin S.length) → Module S[j].2)
    (p : Parts S I) (c : String) (env : Option (TickEnv I)) (path : List String)
    (R : ChildState O cs) (L : ChildLog cs) :
    (Module.node (ofParts I p) cs).runSchedule .fjfj O c env path R L =
      (p.schedule c).foldl (fun acc item => (ofParts I p).runItem .fjfj
        (Module.childInvokers .fjfj O cs) (Module.childRun .fjfj O c p.binds cs path) env path R item acc)
        (L, TickOut.empty _, Fired.empty) :=
  Module.runSchedule_node .fjfj O c (ofParts I p) cs env path R L

/-- A value method of a body runs within a cycle as its body says: parts
with the same value methods run them the same. -/
theorem cycleValue_ofParts {O : Oracle} {cs : (j : Fin S.length) → Module S[j].2} (mode : Mode)
    (inv : (j : Fin S.length) → Invoker O (cs j)) (p p' : Parts S I) (hv : p'.values = p.values)
    (m : Fin I.values.length) (arg : I.values[m].arg.denote) (R : ChildState O cs)
    (L ℓ : ChildLog cs) :
    (ofParts I p').cycleValue mode inv m arg R L ℓ =
      (ofParts I p).cycleValue mode inv m arg R L ℓ := by
  simp only [cycleValue, ofParts, hv]
  -- The two `match`es differ in the body they mention, so they agree once
  -- their discriminant is a constructor.
  cases cycleEval mode inv R L (p.values m) (.cons arg .nil) ℓ [] [] with
  | error => rfl
  | ok r => dsimp only; cases firstCalled r.2.2.1 <;> rfl

/-- An action method of a body runs within a cycle as its body says. -/
theorem cycleAction_ofParts {O : Oracle} {cs : (j : Fin S.length) → Module S[j].2} (mode : Mode)
    (inv : (j : Fin S.length) → Invoker O (cs j)) (p p' : Parts S I) (ha : p'.actions = p.actions)
    (m : Fin I.actions.length) (arg : I.actions[m].arg.denote) (R : ChildState O cs)
    (L ℓ : ChildLog cs) :
    (ofParts I p').cycleAction mode inv m arg R L ℓ =
      (ofParts I p).cycleAction mode inv m arg R L ℓ := by
  simp only [cycleAction, ofParts, ha]

/-- Parts with the same bindings and methods tick the same when their
schedules leave the same log and results. -/
theorem TickEquiv.of_schedule (O : Oracle) (cs : (j : Fin S.length) → Module S[j].2)
    (p p' : Parts S I) (hb : p'.binds = p.binds) (hd : p'.derived = p.derived)
    (hv : p'.values = p.values) (ha : p'.actions = p.actions)
    (hs : ∀ (c : String) (env : Option (TickEnv I)) (path : List String) (R : ChildState O cs)
      (L : ChildLog cs),
      ((Module.node (ofParts I p) cs).runSchedule .fjfj O c env path R L).1 =
          ((Module.node (ofParts I p') cs).runSchedule .fjfj O c env path R L).1 ∧
        ((Module.node (ofParts I p) cs).runSchedule .fjfj O c env path R L).2.1 =
          ((Module.node (ofParts I p') cs).runSchedule .fjfj O c env path R L).2.1) :
    TickEquiv O cs p p' := by
  refine ⟨hb, fun _ _ _ _ _ => ?_, fun _ _ _ _ _ => ?_, fun c env path R L => ?_, hd⟩
  · exact Agree.congr rfl (cycleValue_ofParts .fjfj _ p p' hv _ _ _ _ _) (Agree.refl _)
  · exact Agree.congr rfl (cycleAction_ofParts .fjfj _ p p' ha _ _ _ _ _) (Agree.refl _)
  · exact ⟨(hs c env path R L).1, congrArg TickOut.forget (hs c env path R L).2⟩

/-- An item runs the same in a body with another schedule. -/
theorem runItem_withSchedule {O : Oracle} {cs : (j : Fin S.length) → Module S[j].2} (mode : Mode)
    (p : Parts S I) (s : String → List (SchedItem S I p.rules.length))
    (inv : (j : Fin S.length) → Invoker O (cs j))
    (sub : (j : Fin S.length) → (cs j).State O → (cs j).Log → (cs j).Log × Fired)
    (env : Option (TickEnv I)) (path : List String) (R : ChildState O cs)
    (item : SchedItem S I p.rules.length) (acc : ChildLog cs × TickOut I × Fired) :
    (ofParts I { p with schedule := s }).runItem mode inv sub env path R item acc =
      (ofParts I p).runItem mode inv sub env path R item acc := by
  obtain ⟨L, out, f⟩ := acc
  -- One case per item; the `match`es of `runItem` agree once their
  -- discriminants are constructors.
  cases item with
  | rule i => simp only [runItem, ofParts]
  | inst j => rfl
  | value m =>
    cases env with
    | none => rfl
    | some e =>
      simp only [runItem]
      rw [cycleValue_ofParts mode inv p { p with schedule := s } rfl]
      cases (ofParts I p).cycleValue mode inv m (e.values m) R L ChildLog.empty <;> rfl
  | action m =>
    cases env with
    | none => rfl
    | some e =>
      simp only [runItem]
      cases e.actions m with
      | none => rfl
      | some v =>
        dsimp only
        rw [cycleAction_ofParts mode inv p { p with schedule := s } rfl]
        cases (ofParts I p).cycleAction mode inv m v R L ChildLog.empty <;> rfl

/-- Tick equivalence is reflexive. -/
theorem TickEquiv.refl (O : Oracle) (cs : (j : Fin S.length) → Module S[j].2) (p : Parts S I) :
    TickEquiv O cs p p :=
  ⟨rfl, fun _ _ _ _ _ => Agree.refl _, fun _ _ _ _ _ => Agree.refl _, fun _ _ _ _ _ => ⟨rfl, rfl⟩,
    rfl⟩

end Body

/-! ## Dropping rules that always fail -/

/-- An action that always fails fails in every run within a cycle. -/
theorem Action.cycleEval_alwaysFails {S : Scope} {O : Oracle}
    {children : (j : Fin S.length) → Module S[j].2} (mode : Mode)
    (inv : (j : Fin S.length) → Invoker O (children j)) (R : Body.ChildState O children)
    (L : Body.ChildLog children) {Γ : Ctx} {τ : Ty} (a : Action S Γ τ) (ρ : Env Γ)
    (ℓ : Body.ChildLog children) (α : List (Fin S.length)) (β : Body.Called S)
    (h : a.alwaysFails = true) : ∃ f, Body.cycleEval mode inv R L a ρ ℓ α β = .error f := by
  -- One case per equation of `cycleEval`: a part that succeeds does not always fail.
  fun_induction Body.cycleEval mode inv R L a ρ ℓ α β
  all_goals grind [Action.alwaysFails]

namespace Body

variable {S : Scope} {I : Interface}

/-- The rules a tick fired, as a list. -/
private theorem fired_append (a b : Fired) : (a ++ b).fired = a.fired ++ b.fired := rfl

/-- One item of the schedule of `p`, and the items it becomes in the
schedule of `p.filterRules keep`, when every rule dropped always fails:
both leave the same log, results and rules fired. A kept rule is the rule
at its new position, a dropped one fails, and every other item is as it
was. -/
theorem filterRules_runItem (O : Oracle) (cs : (j : Fin S.length) → Module S[j].2)
    (p : Parts S I) (keep : Fin p.rules.length → Bool)
    (hdead : ∀ i, keep i = false → p.rules[i].body.alwaysFails = true) (c : String)
    (env : Option (TickEnv I)) (path : List String) (R : ChildState O cs)
    (item : SchedItem S I p.rules.length) (acc acc' : ChildLog cs × TickOut I × Fired)
    (h : acc.1 = acc'.1 ∧ acc.2.1 = acc'.2.1 ∧ acc.2.2.fired = acc'.2.2.fired) :
    let r := (ofParts I p).runItem .fjfj (Module.childInvokers .fjfj O cs)
      (Module.childRun .fjfj O c p.binds cs path) env path R item acc
    let r' := (SchedItem.mapRules (p.filterRules keep).rules.length
        (fun i => if keep i then [((List.finRange p.rules.length).take i.val).countP keep] else [])
        item).foldl
      (fun acc item => (ofParts I (p.filterRules keep)).runItem .fjfj
        (Module.childInvokers .fjfj O cs) (Module.childRun .fjfj O c p.binds cs path) env path R item acc)
      acc'
    r.1 = r'.1 ∧ r.2.1 = r'.2.1 ∧ r.2.2.fired = r'.2.2.fired := by
  obtain ⟨L, out, fd⟩ := acc
  obtain ⟨L', out', fd'⟩ := acc'
  obtain ⟨rfl, rfl, hf⟩ := h
  dsimp only at hf
  intro r r'
  cases item with
  | rule i =>
    by_cases hk : keep i
    · -- a kept rule: the rule at its position among the kept ones
      obtain ⟨hlt, hget⟩ := List.getElem_filterMap_countP
        (fun i => if keep i then some p.rules[i] else none) keep
        (fun i => by by_cases keep i <;> simp_all) (List.finRange p.rules.length) i.val
        (by simp) (b := p.rules[i]) (by simp [hk])
      have hlt' : ((List.finRange p.rules.length).take i.val).countP keep <
          (p.filterRules keep).rules.length := hlt
      have hget' : (p.filterRules keep).rules[(⟨_, hlt'⟩ : Fin _)] = p.rules[i] := hget
      have hmap : SchedItem.mapRules (S := S) (I := I) (p.filterRules keep).rules.length
          (fun i => if keep i then [((List.finRange p.rules.length).take i.val).countP keep]
            else []) (.rule i) = [.rule ⟨_, hlt'⟩] := by
        simp [SchedItem.mapRules, SchedItem.rulesAt, hk, hlt']
      simp only [r, r', hmap, List.foldl_cons, List.foldl_nil, runItem, ofParts, hget']
      cases cycleEval .fjfj (Module.childInvokers .fjfj O cs) R L p.rules[i].body .nil
        ChildLog.empty [] [] <;> simp [Fired.fire, Fired.fail, hf]
    · -- a dropped rule: it fails, which changes nothing but the failures
      have hmap : SchedItem.mapRules (S := S) (I := I) (p.filterRules keep).rules.length
          (fun i => if keep i then [((List.finRange p.rules.length).take i.val).countP keep]
            else []) (.rule i) = [] := by
        simp [SchedItem.mapRules, SchedItem.rulesAt, hk]
      obtain ⟨fl, hfl⟩ := Action.cycleEval_alwaysFails .fjfj (Module.childInvokers .fjfj O cs) R L
        p.rules[i].body .nil ChildLog.empty [] [] (hdead i (by simpa using hk))
      simp only [r, r', hmap, List.foldl_nil, runItem, ofParts, hfl, Fired.fail, hf, and_self]
  | inst j =>
    -- a child's schedule: the same run of the child's
    have : r' = (ofParts I (p.filterRules keep)).runItem .fjfj (Module.childInvokers .fjfj O cs)
      (Module.childRun .fjfj O c p.binds cs path) env path R (.inst j) (L, out, fd') := rfl
    rw [this]
    simp only [r, runItem, fired_append, hf]
    exact ⟨trivial, rfl, trivial⟩
  | value m =>
    -- the environment's value call: the same method body
    have : r' = (ofParts I (p.filterRules keep)).runItem .fjfj (Module.childInvokers .fjfj O cs)
      (Module.childRun .fjfj O c p.binds cs path) env path R (.value m) (L, out, fd') := rfl
    rw [this]
    cases env with
    | none => exact ⟨rfl, rfl, hf⟩
    | some e =>
      simp only [r, runItem]
      rw [cycleValue_ofParts .fjfj (Module.childInvokers .fjfj O cs) p (p.filterRules keep) rfl]
      cases (ofParts I p).cycleValue .fjfj (Module.childInvokers .fjfj O cs) m (e.values m) R L
        ChildLog.empty <;> exact ⟨rfl, rfl, hf⟩
  | action m =>
    -- the environment's action call: the same method body
    have : r' = (ofParts I (p.filterRules keep)).runItem .fjfj (Module.childInvokers .fjfj O cs)
      (Module.childRun .fjfj O c p.binds cs path) env path R (.action m) (L, out, fd') := rfl
    rw [this]
    cases env with
    | none => exact ⟨rfl, rfl, hf⟩
    | some e =>
      simp only [r, runItem]
      cases e.actions m with
      | none => exact ⟨rfl, rfl, hf⟩
      | some v =>
        dsimp only
        rw [cycleAction_ofParts .fjfj (Module.childInvokers .fjfj O cs) p (p.filterRules keep) rfl]
        cases (ofParts I p).cycleAction .fjfj (Module.childInvokers .fjfj O cs) m v R L
          ChildLog.empty <;> exact ⟨rfl, rfl, hf⟩

/-- The schedule of `p` and that of `p.filterRules keep`, when every rule
dropped always fails, leave the same log, results and rules fired. -/
theorem filterRules_foldl (O : Oracle) (cs : (j : Fin S.length) → Module S[j].2)
    (p : Parts S I) (keep : Fin p.rules.length → Bool)
    (hdead : ∀ i, keep i = false → p.rules[i].body.alwaysFails = true) (c : String)
    (env : Option (TickEnv I)) (path : List String) (R : ChildState O cs)
    (items : List (SchedItem S I p.rules.length)) :
    ∀ acc acc' : ChildLog cs × TickOut I × Fired,
      acc.1 = acc'.1 ∧ acc.2.1 = acc'.2.1 ∧ acc.2.2.fired = acc'.2.2.fired →
      let r := items.foldl (fun acc item => (ofParts I p).runItem .fjfj
        (Module.childInvokers .fjfj O cs) (Module.childRun .fjfj O c p.binds cs path) env path R item acc)
        acc
      let r' := (items.flatMap (SchedItem.mapRules (p.filterRules keep).rules.length
          (fun i => if keep i then [((List.finRange p.rules.length).take i.val).countP keep]
            else []))).foldl
        (fun acc item => (ofParts I (p.filterRules keep)).runItem .fjfj
          (Module.childInvokers .fjfj O cs) (Module.childRun .fjfj O c p.binds cs path) env path R item acc)
        acc'
      r.1 = r'.1 ∧ r.2.1 = r'.2.1 ∧ r.2.2.fired = r'.2.2.fired := by
  intro acc acc' h
  exact List.foldl_flatMap_rel _ _ _
    (fun (a : ChildLog cs × TickOut I × Fired) (a' : ChildLog cs × TickOut I × Fired) =>
      a.1 = a'.1 ∧ a.2.1 = a'.2.1 ∧ a.2.2.fired = a'.2.2.fired)
    (fun item acc acc' h => filterRules_runItem O cs p keep hdead c env path R item acc acc' h)
    items acc acc' h

/-- Dropping rules that always fail keeps every tick. -/
theorem Parts.filterRules_tickEquiv (O : Oracle) (cs : (j : Fin S.length) → Module S[j].2)
    (p : Parts S I) (keep : Fin p.rules.length → Bool)
    (hdead : ∀ i, keep i = false → p.rules[i].body.alwaysFails = true) :
    TickEquiv O cs p (p.filterRules keep) :=
  TickEquiv.of_schedule O cs _ _ rfl rfl rfl rfl fun c env path R L => by
    rw [runSchedule_ofParts, runSchedule_ofParts]
    have h := filterRules_foldl O cs p keep hdead c env path R (p.schedule c)
      (L, TickOut.empty _, Fired.empty) (L, TickOut.empty _, Fired.empty) ⟨rfl, rfl, rfl⟩
    exact ⟨h.1, h.2.1⟩

/-- Dropping rules that always fail keeps the rules a tick fires; only
the failures of the dropped rules are gone. -/
theorem Parts.filterRules_fired (O : Oracle) (cs : (j : Fin S.length) → Module S[j].2)
    (p : Parts S I) (keep : Fin p.rules.length → Bool)
    (hdead : ∀ i, keep i = false → p.rules[i].body.alwaysFails = true) (c : String)
    (env : Option (TickEnv I)) (path : List String) (R : ChildState O cs) (L : ChildLog cs) :
    ((Module.node (ofParts I p) cs).runSchedule .fjfj O c env path R L).2.2.fired =
      ((Module.node (ofParts I (p.filterRules keep)) cs).runSchedule .fjfj O c env path R
        L).2.2.fired := by
  rw [runSchedule_ofParts, runSchedule_ofParts]
  exact (filterRules_foldl O cs p keep hdead c env path R (p.schedule c)
    (L, TickOut.empty _, Fired.empty) (L, TickOut.empty _, Fired.empty) ⟨rfl, rfl, rfl⟩).2.2

end Body

/-- Dropping the rules that always fail keeps every tick (`Opt.dropDeadRules`). -/
theorem Opt.dropDeadRules_tickEquiv {S : Scope} {I : Interface} (O : Oracle)
    (cs : (j : Fin S.length) → Module S[j].2) (p : Body.Parts S I) :
    Body.TickEquiv O cs p (Opt.dropDeadRules p) :=
  p.filterRules_tickEquiv O cs _ fun _ h => by simpa using h

/-- Dropping the rules that always fail keeps the rules a tick fires. -/
theorem Opt.dropDeadRules_fired {S : Scope} {I : Interface} (O : Oracle)
    (cs : (j : Fin S.length) → Module S[j].2) (p : Body.Parts S I) (c : String)
    (env : Option (TickEnv I)) (path : List String) (R : Body.ChildState O cs)
    (L : Body.ChildLog cs) :
    ((Module.node (Body.ofParts I p) cs).runSchedule .fjfj O c env path R L).2.2.fired =
      ((Module.node (Body.ofParts I (Opt.dropDeadRules p)) cs).runSchedule .fjfj O c env path R
        L).2.2.fired :=
  p.filterRules_fired O cs _ (fun _ h => by simpa using h) c env path R L

/-! ## Axioms -/

/--
info: 'Tuna.Opt.dropDeadRules_tickEquiv' depends on axioms: [propext, Classical.choice, Quot.sound]
-/
#guard_msgs in
#print axioms Opt.dropDeadRules_tickEquiv

end Tuna
