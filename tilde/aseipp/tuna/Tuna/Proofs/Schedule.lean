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
  (`Body.foldl_swap_adjacent`): `Opt.swapDisjoint` is a tick equivalence
  (`Opt.swapDisjoint_tickEquiv`);
- a rule whose body always fails (`Action.alwaysFails`) fails in every
  run (`Action.cycleEval_alwaysFails`), so dropping such rules with their
  items (`Body.Parts.filterRules`) keeps the log, the results and the rules
  fired of every schedule: `Opt.dropDeadRules` is a tick equivalence
  (`Opt.dropDeadRules_tickEquiv`) that only takes the dead rules' failures
  out of what a tick reports (`Opt.dropDeadRules_fired`).

A swap changes the order in which a tick reports the two rules, which
`Body.ItemsCommute` and `Body.TickEquiv` do not compare.
-/

@[expose] public section

namespace Tuna

/-! ## The instances an action calls -/

namespace Action

variable {S : Scope} {Γ : Ctx} {τ : Ty} {j : Fin S.length}

@[grind =] theorem instances_const (v : τ.denote) : (const v : Action S Γ τ).instances = [] := rfl
@[grind =] theorem instances_var (x : Var Γ τ) : (var x : Action S Γ τ).instances = [] := rfl
@[grind =] theorem instances_abort : (abort : Action S Γ τ).instances = [] := rfl

@[grind =] theorem mem_instances_let {σ : Ty} (x : String) (e : Action S Γ σ)
    (body : Action S ((x, σ) :: Γ) τ) :
    j ∈ (let_ x e body).instances ↔ j ∈ e.instances ∨ j ∈ body.instances := by
  simp only [instances, valueCalls, actionCalls, List.map_append, List.mem_append]; grind

@[grind =] theorem mem_instances_seq (a : Action S Γ .unit) (b : Action S Γ τ) :
    j ∈ (seq a b).instances ↔ j ∈ a.instances ∨ j ∈ b.instances := by
  simp only [instances, valueCalls, actionCalls, List.map_append, List.mem_append]; grind

@[grind =] theorem mem_instances_ite (c : Action S Γ .bool) (t e : Action S Γ τ) :
    j ∈ (ite c t e).instances ↔ j ∈ c.instances ∨ j ∈ t.instances ∨ j ∈ e.instances := by
  simp only [instances, valueCalls, actionCalls, List.map_append, List.mem_append]; grind

@[grind =] theorem mem_instances_unop {σ : Ty} (op : Unop σ τ) (a : Action S Γ σ) :
    j ∈ (unop op a).instances ↔ j ∈ a.instances := by
  simp only [instances, valueCalls, actionCalls]

@[grind =] theorem mem_instances_binop {σ₁ σ₂ : Ty} (op : Binop σ₁ σ₂ τ) (a : Action S Γ σ₁)
    (b : Action S Γ σ₂) :
    j ∈ (binop op a b).instances ↔ j ∈ a.instances ∨ j ∈ b.instances := by
  simp only [instances, valueCalls, actionCalls, List.map_append, List.mem_append]; grind

@[grind =] theorem mem_instances_callValue (i : Fin S.length) (m : Fin S[i].2.values.length)
    (arg : Action S Γ S[i].2.values[m].arg) :
    j ∈ (callValue i m arg).instances ↔ j ∈ arg.instances ∨ j = i := by
  simp only [instances, valueCalls, actionCalls, List.map_append, List.mem_append]; grind

@[grind =] theorem mem_instances_callAction (i : Fin S.length) (m : Fin S[i].2.actions.length)
    (arg : Action S Γ S[i].2.actions[m].arg) :
    j ∈ (callAction i m arg).instances ↔ j ∈ arg.instances ∨ j = i := by
  simp only [instances, valueCalls, actionCalls, List.map_append, List.mem_append]; grind

end Action

/-! ## Frames -/

namespace Body

variable {S : Scope} {O : Oracle} {children : (j : Fin S.length) → Module S[j].2}

/-- An action leaves the rule's log as it was at every instance it does
not call. -/
theorem cycleEval_frame (mode : Mode) (inv : (j : Fin S.length) → Invoker O (children j))
    (R : ChildState O children) (L : ChildLog children) {Γ : Ctx} {τ : Ty} (a : Action S Γ τ) :
    ∀ (ρ : Env Γ) (ℓ : ChildLog children) (α : List (Fin S.length)) (β : Called S)
      (v : τ.denote) (ℓ' : ChildLog children) (α' : List (Fin S.length)) (β' : Called S),
      cycleEval mode inv R L a ρ ℓ α β = .ok (v, ℓ', α', β') →
      ∀ j, j ∉ a.instances → ℓ' j = ℓ j := by
  intro ρ ℓ α β v ℓ' α' β' h
  fun_induction cycleEval mode inv R L a ρ ℓ α β generalizing ℓ' α' β'
  all_goals try grind [cycleEval]
  -- The calls that succeed: the log changes at the callee only.
  all_goals cases h; grind

/-- An action's run depends on the log of the earlier rules at the
instances it calls only. -/
theorem cycleEval_local (mode : Mode) (inv : (j : Fin S.length) → Invoker O (children j))
    (R : ChildState O children) (L L' : ChildLog children) {Γ : Ctx} {τ : Ty} (a : Action S Γ τ)
    (ρ : Env Γ) (ℓ : ChildLog children) (α : List (Fin S.length)) (β : Called S)
    (hL : ∀ j ∈ a.instances, L j = L' j) :
    cycleEval mode inv R L a ρ ℓ α β = cycleEval mode inv R L' a ρ ℓ α β := by
  -- One case per equation of `cycleEval`: a call reads the log at its callee only.
  fun_induction cycleEval mode inv R L a ρ ℓ α β
  all_goals try grind [cycleEval]

/-! ## Logs with disjoint supports -/

/-- Two logs that are never both nonempty at one child append to a log in
either order. -/
theorem ChildLog.append_comm_of_disjoint (L ℓ₁ ℓ₂ : ChildLog children)
    (h : ∀ j, ℓ₁ j = Module.Log.empty (children j) ∨ ℓ₂ j = Module.Log.empty (children j)) :
    (L.append ℓ₁).append ℓ₂ = (L.append ℓ₂).append ℓ₁ := by
  funext j
  unfold ChildLog.append
  rcases h j with h | h <;> simp only [h, Module.Log.append_empty]

/-- A rule's log, built from the empty log, is empty at every instance its
body does not call. -/
theorem cycleEval_empty_outside (mode : Mode) (inv : (j : Fin S.length) → Invoker O (children j))
    (R : ChildState O children) (L : ChildLog children) {τ : Ty} (a : Action S [] τ)
    {α β v ℓ' α' β'} (h : cycleEval mode inv R L a .nil ChildLog.empty α β = .ok (v, ℓ', α', β'))
    (j : Fin S.length) (hj : j ∉ a.instances) : ℓ' j = Module.Log.empty (children j) :=
  cycleEval_frame mode inv R L a _ _ _ _ _ _ _ _ h j hj

/-- After a rule that fired with the log `ℓ₁`, an action that calls none
of the instances the rule calls runs as it would have before. -/
theorem cycleEval_append_disjoint (mode : Mode)
    (inv : (j : Fin S.length) → Invoker O (children j)) (R : ChildState O children)
    (L₀ L : ChildLog children) {τ σ : Ty} {Γ : Ctx} (a₁ : Action S [] τ) (a₂ : Action S Γ σ)
    (hd : ∀ j, j ∉ a₁.instances ∨ j ∉ a₂.instances) {α₁ β₁ v₁ ℓ₁ α₁' β₁'}
    (h₁ : cycleEval mode inv R L₀ a₁ .nil ChildLog.empty α₁ β₁ = .ok (v₁, ℓ₁, α₁', β₁'))
    (ρ : Env Γ) (ℓ : ChildLog children) (α : List (Fin S.length)) (β : Called S) :
    cycleEval mode inv R (L.append ℓ₁) a₂ ρ ℓ α β = cycleEval mode inv R L a₂ ρ ℓ α β := by
  apply cycleEval_local
  intro j hj
  have := cycleEval_empty_outside mode inv R L₀ a₁ h₁ j (by grind)
  simp only [ChildLog.append, this, Module.Log.append_empty]

end Body

/-- Two rules with disjoint footprints call no instance in common. -/
theorem Rule.disjoint_spec {S : Scope} {r₁ r₂ : Rule S} (h : r₁.Disjoint r₂ = true)
    (j : Fin S.length) :
    j ∉ r₁.body.instances ∨ j ∉ r₂.body.instances := by
  unfold Rule.Disjoint Rule.footprint at h
  simp only [List.all_eq_true, Bool.not_eq_eq_eq_not, Bool.not_true] at h
  grind

/-! ## Commuting rules -/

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
    simp only [runItem, hx, hy, and_self]
  · -- `i` fails and `j` fires: `i` fails after `j` too
    have h₂ := cycleEval_append_disjoint .fjfj _ R L L _ _ (fun k => (hd k).symm) hy
    simp only [runItem, hx, hy, h₂, and_self]
  · -- `i` fires and `j` fails: `j` fails after `i` too
    have h₁ := cycleEval_append_disjoint .fjfj _ R L L _ _ hd hx
    simp only [runItem, hx, hy, h₁, and_self]
  · -- both fire, each as it would have alone
    have h₁ := cycleEval_append_disjoint .fjfj _ R L L _ _ hd hx
    have h₂ := cycleEval_append_disjoint .fjfj _ R L L _ _ (fun k => (hd k).symm) hy
    simp only [runItem, hx, hy, h₁, h₂, and_true]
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
    simp only [runItem, hx, hy, and_self]
  · -- `j` fires, and `i` fails after it
    rcases hz : cycleEval .fjfj (Module.childInvokers .fjfj O cs) R (L.append ℓ₂)
        b.rules[i].body .nil ChildLog.empty [] [] with f₃ | r₃
    · simp only [runItem, hx, hy, hz, and_self]
    · have := h2 _ hy
      rw [hz] at this
      cases this
  · -- `i` fires, and `j` fails after it
    rcases hz : cycleEval .fjfj (Module.childInvokers .fjfj O cs) R (L.append ℓ₁)
        b.rules[j].body .nil ChildLog.empty [] [] with f₃ | r₃
    · simp only [runItem, hx, hy, hz, and_self]
    · have := h1 _ hx
      rw [hz] at this
      cases this
  · -- both fire: not exclusive
    rw [hx, hy] at h0
    exact absurd ⟨rfl, rfl⟩ h0

/-! ## Running a schedule -/

variable {O : Oracle} {children : (j : Fin S.length) → Module S[j].2}

/-- What an item does to the log and the environment's results does not
depend on the rules run before it. -/
theorem runItem_log_out (mode : Mode) (b : Body S)
    (inv : (j : Fin S.length) → Invoker O (children j))
    (sub : (j : Fin S.length) → (children j).State O → (children j).Log → (children j).Log × Fired)
    (env : Option (TickEnv b.iface)) (path : List String) (R : ChildState O children)
    (item : SchedItem S b.iface b.rules.length) (L : ChildLog children) (out : TickOut b.iface)
    (f f' : Fired) :
    (b.runItem mode inv sub env path R item (L, out, f)).1 =
        (b.runItem mode inv sub env path R item (L, out, f')).1 ∧
      (b.runItem mode inv sub env path R item (L, out, f)).2.1 =
        (b.runItem mode inv sub env path R item (L, out, f')).2.1 := by
  cases item <;> simp only [runItem] <;> repeat' (first | split | simp only [and_self])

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

/-- Two adjacent commuting items of a schedule may be swapped: the
schedule leaves the same log and results. -/
theorem foldl_swap_adjacent (O : Oracle) (cs : (j : Fin S.length) → Module S[j].2) (b : Body S)
    (c : String) {x y : SchedItem S b.iface b.rules.length} (h : ItemsCommute O cs b c x y)
    (env : Option (TickEnv b.iface)) (path : List String) (R : ChildState O cs)
    (pre post : List (SchedItem S b.iface b.rules.length))
    (acc : ChildLog cs × TickOut b.iface × Fired) :
    let run := fun acc item =>
      b.runItem .fjfj (Module.childInvokers .fjfj O cs) (Module.childRun .fjfj O c cs path) env
        path R item acc
    ((pre ++ [x, y] ++ post).foldl run acc).1 = ((pre ++ [y, x] ++ post).foldl run acc).1 ∧
      ((pre ++ [x, y] ++ post).foldl run acc).2.1 =
        ((pre ++ [y, x] ++ post).foldl run acc).2.1 := by
  intro run
  simp only [List.foldl_append, List.foldl_cons, List.foldl_nil]
  have ⟨h₁, h₂⟩ := h env path R (pre.foldl run acc)
  exact foldl_runItem_congr .fjfj b _ _ env path R post _ _ h₁ h₂

end Body

/-! ## Swapping rules -/

namespace Body

variable {S : Scope} {I : Interface}

/-- A node's schedule is its items run in order from the log it is given. -/
private theorem runSchedule_ofParts (O : Oracle) (cs : (j : Fin S.length) → Module S[j].2)
    (p : Parts S I) (c : String) (env : Option (TickEnv I)) (path : List String)
    (R : ChildState O cs) (L : ChildLog cs) :
    (Module.node (ofParts I p) cs).runSchedule .fjfj O c env path R L =
      (p.schedule c).foldl (fun acc item => (ofParts I p).runItem .fjfj
        (Module.childInvokers .fjfj O cs) (Module.childRun .fjfj O c cs path) env path R item acc)
        (L, TickOut.empty _, Fired.empty) := rfl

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

/-- Parts with the same methods tick the same when their schedules leave
the same log and results. -/
theorem TickEquiv.of_schedule (O : Oracle) (cs : (j : Fin S.length) → Module S[j].2)
    (p p' : Parts S I) (hv : p'.values = p.values) (ha : p'.actions = p.actions)
    (hs : ∀ (c : String) (env : Option (TickEnv I)) (path : List String) (R : ChildState O cs)
      (L : ChildLog cs),
      ((Module.node (ofParts I p) cs).runSchedule .fjfj O c env path R L).1 =
          ((Module.node (ofParts I p') cs).runSchedule .fjfj O c env path R L).1 ∧
        ((Module.node (ofParts I p) cs).runSchedule .fjfj O c env path R L).2.1 =
          ((Module.node (ofParts I p') cs).runSchedule .fjfj O c env path R L).2.1) :
    TickEquiv O cs p p' := by
  refine ⟨fun _ _ _ _ _ => ?_, fun _ _ _ _ _ => ?_, fun c env path R L => ?_⟩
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
  ⟨fun _ _ _ _ _ => Agree.refl _, fun _ _ _ _ _ => Agree.refl _, fun _ _ _ _ _ => ⟨rfl, rfl⟩⟩

end Body

/-- Folds with pointwise equal functions are equal. -/
theorem List.foldl_eq_of_eq {α β : Type _} {f g : β → α → β} (h : ∀ b a, g b a = f b a)
    (l : List α) (b : β) : l.foldl f b = l.foldl g b := by
  rw [show g = f from funext fun b => funext fun a => h b a]

/-- A list with `x` at `k` and `y` at `k + 1` is its first `k` elements,
`x`, `y` and the rest. -/
theorem List.eq_take_append_pair {α : Type _} {l : List α} {k : Nat} {x y : α}
    (hx : l[k]? = some x) (hy : l[k + 1]? = some y) :
    l = l.take k ++ [x, y] ++ l.drop (k + 2) := by
  induction l generalizing k with
  | nil => simp at hx
  | cons a l ih =>
    cases k with
    | zero => cases l <;> simp_all
    | succ k => simp_all [← ih hx hy]

/-- Swapping two adjacent rules with disjoint footprints keeps every
tick: the swapped schedule is the original with two commuting items
swapped, and the methods are unchanged. -/
theorem Opt.swapDisjoint_tickEquiv {S : Scope} {I : Interface} (O : Oracle)
    (cs : (j : Fin S.length) → Module S[j].2) (c : String) (k : Nat) (p : Body.Parts S I) :
    Body.TickEquiv O cs p (Opt.swapDisjoint c k p) := by
  unfold Opt.swapDisjoint
  dsimp only
  split
  · rename_i i j hi hj
    split
    · rename_i hd
      refine Body.TickEquiv.of_schedule O cs _ _ rfl rfl fun c' env path R L => ?_
      rw [Body.runSchedule_ofParts, Body.runSchedule_ofParts]
      by_cases hc : c' = c
      · -- the swapped schedule: two commuting items swapped
        subst hc
        dsimp only
        simp only [↓reduceIte]
        have e := List.eq_take_append_pair hi hj
        have hcomm := Body.itemsCommute_of_disjoint O cs (Body.ofParts I p) c' i j hd
        generalize (p.schedule c').take k = pre at e ⊢
        generalize (p.schedule c').drop (k + 2) = post at e ⊢
        rw [e]
        have hrun := fun acc item => Body.runItem_withSchedule .fjfj p
          (fun c'' => if c'' = c' then pre ++ [.rule j, .rule i] ++ post else p.schedule c'')
          (Module.childInvokers .fjfj O cs) (Module.childRun .fjfj O c' cs path) env path R item acc
        exact (Body.foldl_swap_adjacent O cs (Body.ofParts I p) c' hcomm env path R pre post _).imp
          (fun h => h.trans (congrArg Prod.fst (List.foldl_eq_of_eq hrun _ _)))
          (fun h => h.trans (congrArg (·.2.1) (List.foldl_eq_of_eq hrun _ _)))
      · -- every other clock's schedule is unchanged
        dsimp only
        simp only [hc, ↓reduceIte]
        have hrun := fun acc item => Body.runItem_withSchedule .fjfj p
          (fun c'' => if c'' = c then
            (p.schedule c).take k ++ [.rule j, .rule i] ++ (p.schedule c).drop (k + 2)
            else p.schedule c'')
          (Module.childInvokers .fjfj O cs) (Module.childRun .fjfj O c' cs path) env path R item acc
        exact ⟨congrArg Prod.fst (List.foldl_eq_of_eq hrun _ _),
          congrArg (·.2.1) (List.foldl_eq_of_eq hrun _ _)⟩
    · exact Body.TickEquiv.refl O cs p
  · exact Body.TickEquiv.refl O cs p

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

/-- In `l.filterMap g`, the image of the element at `k` is at the position
of the number of elements before `k` that `g` keeps. -/
theorem List.getElem_filterMap_countP {α β : Type _} (g : α → Option β) (q : α → Bool)
    (hq : ∀ a, (g a).isSome = q a) :
    ∀ (l : List α) (k : Nat) (hk : k < l.length) {b : β}, g l[k] = some b →
      ∃ h : (l.take k).countP q < (l.filterMap g).length,
        (l.filterMap g)[(l.take k).countP q] = b
  | [], _, hk, _, _ => absurd hk (Nat.not_lt_zero _)
  | a :: l, 0, _, b, hb => by
    simp only [List.getElem_cons_zero] at hb
    simp [List.filterMap_cons, hb]
  | a :: l, k + 1, hk, b, hb => by
    simp only [List.getElem_cons_succ] at hb
    obtain ⟨h, hget⟩ := getElem_filterMap_countP g q hq l k (by simpa using hk) hb
    have hqa := hq a
    cases hga : g a with
    | none =>
      rw [hga] at hqa
      simp only [List.take_succ_cons, List.countP_cons, List.filterMap_cons, hga, ← hqa,
        Option.isSome_none, Bool.false_eq_true, ↓reduceIte, Nat.add_zero]
      exact ⟨h, hget⟩
    | some b' =>
      rw [hga] at hqa
      simp only [List.take_succ_cons, List.countP_cons, List.filterMap_cons, hga, ← hqa,
        Option.isSome_some, ↓reduceIte, List.length_cons, List.getElem_cons_succ]
      exact ⟨by omega, hget⟩

/-- A fold related step by step to a fold over a `flatMap` is related to it. -/
theorem List.foldl_flatMap_rel {α α' β β' : Type _} (f : β → α → β) (g : β' → α' → β')
    (h : α → List α') (rel : β → β' → Prop)
    (hstep : ∀ x b b', rel b b' → rel (f b x) ((h x).foldl g b')) :
    ∀ (l : List α) (b : β) (b' : β'), rel b b' → rel (l.foldl f b) ((l.flatMap h).foldl g b')
  | [], _, _, hb => hb
  | x :: l, b, b', hb => by
    rw [List.flatMap_cons, List.foldl_append, List.foldl_cons]
    exact foldl_flatMap_rel f g h rel hstep l _ _ (hstep x b b' hb)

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
      (Module.childRun .fjfj O c cs path) env path R item acc
    let r' := (SchedItem.mapRules (p.filterRules keep).rules.length
        (fun i => if keep i then [((List.finRange p.rules.length).take i.val).countP keep] else [])
        item).foldl
      (fun acc item => (ofParts I (p.filterRules keep)).runItem .fjfj
        (Module.childInvokers .fjfj O cs) (Module.childRun .fjfj O c cs path) env path R item acc)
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
      (Module.childRun .fjfj O c cs path) env path R (.inst j) (L, out, fd') := rfl
    rw [this]
    simp only [r, runItem, fired_append, hf]
    exact ⟨trivial, rfl, trivial⟩
  | value m =>
    -- the environment's value call: the same method body
    have : r' = (ofParts I (p.filterRules keep)).runItem .fjfj (Module.childInvokers .fjfj O cs)
      (Module.childRun .fjfj O c cs path) env path R (.value m) (L, out, fd') := rfl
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
      (Module.childRun .fjfj O c cs path) env path R (.action m) (L, out, fd') := rfl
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
        (Module.childInvokers .fjfj O cs) (Module.childRun .fjfj O c cs path) env path R item acc)
        acc
      let r' := (items.flatMap (SchedItem.mapRules (p.filterRules keep).rules.length
          (fun i => if keep i then [((List.finRange p.rules.length).take i.val).countP keep]
            else []))).foldl
        (fun acc item => (ofParts I (p.filterRules keep)).runItem .fjfj
          (Module.childInvokers .fjfj O cs) (Module.childRun .fjfj O c cs path) env path R item acc)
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
  TickEquiv.of_schedule O cs _ _ rfl rfl fun c env path R L => by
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
info: 'Tuna.Opt.swapDisjoint_tickEquiv' depends on axioms: [propext, Classical.choice, Quot.sound]
-/
#guard_msgs in
#print axioms Opt.swapDisjoint_tickEquiv

/--
info: 'Tuna.Opt.dropDeadRules_tickEquiv' depends on axioms: [propext, Classical.choice, Quot.sound]
-/
#guard_msgs in
#print axioms Opt.dropDeadRules_tickEquiv

end Tuna
