-- SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
-- SPDX-License-Identifier: Apache-2.0

module

public import Tuna.Semantics.Equiv
public import Tuna.Opt.Local
public import Tuna.Proofs.Semantics

/-!
# Equivalences within a cycle

The cycle half of the framework of "Optimizations" in `notes/design.md`:
each relation of `Tuna.Semantics.Equiv` on the cycle semantics
(`Mode.fjfj`) is a congruence for the contexts above it, up to a tick of
the design and a run of cycle events.

- Actions: `Action.CycleEquiv` is an equivalence (`refl`, `symm`,
  `trans`) and a congruence for every context of `Action` (`let_`, `seq`,
  `ite`, `unop`, `binop`, the arguments of `callValue` and `callAction`),
  since a run in `Mode.fjfj` does not depend on β (`cycleEval_beta`); so
  `Action.rewrite f` is a cycle equivalence when `f` is one at every node
  (`Action.rewrite_cycleEquiv`).
- Bodies over the same children: parts with rules of the same names and
  equivalent bodies, equivalent method bodies, and the same schedules up to
  the rule indices' cast (`SchedItem.castRules`) run every item of a
  schedule the same (`Body.runItem_congr`, under `Body.SameAcc`: the same
  log, results and rules run up to failures), hence every schedule
  (`Body.Parts.runSchedule_congr`), so they are tick-equivalent and run
  the same rules (`Body.Parts.tickEquiv_of_congr`, `sameFired_of_congr`);
  `Body.Parts.mapActions` by a cycle equivalence makes such parts
  (`mapActions_tickEquiv`, `mapActions_sameFired`).
- The design: a node top with tick-equivalent parts ticks to the same
  state, log and results (`Design.applyTop_tick_node`), reports the same
  rules with `SameFired` (`applyTop_fired_node`), starts in the same state
  and resets the same, so it runs the same over any list of cycle events
  (`Design.runCycles_node`); for any design and an optimization that is a
  tick equivalence everywhere, `Design.applyTop_tick` and
  `Design.applyTop_fired` (states related by `HEq`, since the two state
  types agree only after a case on the top module).
- Constant folding: each `Opt.foldStep` is a cycle equivalence, so
  `Opt.foldConsts` makes tick-equivalent parts that run the same rules
  (`Opt.foldConsts_tickEquiv`, `Opt.foldConsts_sameFired`).

The kernel half (`Action.EvalEquiv`, `Body.KernelEquiv`) is in
`Tuna.Proofs.KernelEquiv`, and commuting schedule items in
`Tuna.Proofs.Schedule`.
-/

@[expose] public section

namespace Tuna

/-! ## Actions -/

namespace Action

variable {S : Scope}

/-- What `CycleEquiv` compares of two runs: the value, the log and α, not β. -/
abbrev SameRun {V L A B : Type} (r r' : V × L × A × B) : Prop :=
  r.1 = r'.1 ∧ r.2.1 = r'.2.1 ∧ r.2.2.1 = r'.2.2.1

theorem SameRun.agree_trans {ε V L A B : Type} {x y z : Except ε (V × L × A × B)}
    (h₁ : Agree SameRun x y) (h₂ : Agree SameRun y z) : Agree SameRun x z := by
  cases x <;> cases y <;> cases z <;> simp only [Agree] at * <;> grind

/-- Two runs that agree up to β, each followed by a continuation that
does not tell β apart, agree. -/
theorem SameRun.agree_bind {ε V L A B C D : Type} {r : C → D → Prop}
    {x y : Except ε (V × L × A × B)} (h : Agree SameRun x y)
    {f : V × L × A × B → Except ε C} {g : V × L × A × B → Except ε D}
    (k : ∀ v l a b b', Agree r (f (v, l, a, b)) (g (v, l, a, b'))) :
    Agree r (x.bind f) (y.bind g) := by
  refine h.bind fun ⟨v, l, a, b⟩ ⟨v', l', a', b'⟩ ⟨h₁, h₂, h₃⟩ => ?_
  simp only at h₁ h₂ h₃
  subst h₁ h₂ h₃
  exact k _ _ _ _ _

/-- In `Mode.fjfj` an action's run does not depend on β, which it only
records. -/
theorem cycleEval_beta {O : Oracle} {children : (j : Fin S.length) → Module S[j].2}
    (inv : (j : Fin S.length) → Invoker O (children j)) (R : Body.ChildState O children)
    (L : Body.ChildLog children) {Γ : Ctx} {τ : Ty} (a : Action S Γ τ) :
    ∀ (ρ : Env Γ) (ℓ : Body.ChildLog children) (α : List (Fin S.length))
      (β β' : List (Fin S.length × Nat)),
      Agree SameRun (Body.cycleEval .fjfj inv R L a ρ ℓ α β)
        (Body.cycleEval .fjfj inv R L a ρ ℓ α β') := by
  induction a with
  | const | var | abort => intros; simp [Body.cycleEval, Agree, SameRun]
  | let_ x e body ihe ihb =>
    intro ρ ℓ α β β'
    rw [Body.cycleEval_let, Body.cycleEval_let]
    exact SameRun.agree_bind (ihe ρ ℓ α β β') fun _ _ _ _ _ => ihb ..
  | seq a b iha ihb =>
    intro ρ ℓ α β β'
    rw [Body.cycleEval_seq, Body.cycleEval_seq]
    exact SameRun.agree_bind (iha ρ ℓ α β β') fun _ _ _ _ _ => ihb ..
  | ite c t e ihc iht ihe =>
    intro ρ ℓ α β β'
    rw [Body.cycleEval_ite, Body.cycleEval_ite]
    refine SameRun.agree_bind (ihc ρ ℓ α β β') fun v _ _ _ _ => ?_
    split
    · exact iht ..
    · exact ihe ..
  | unop op a iha =>
    intro ρ ℓ α β β'
    rw [Body.cycleEval_unop, Body.cycleEval_unop]
    exact (iha ρ ℓ α β β').map fun _ _ ⟨h₁, h₂, h₃⟩ => by simp [SameRun, h₁, h₂, h₃]
  | binop op a b iha ihb =>
    intro ρ ℓ α β β'
    rw [Body.cycleEval_binop, Body.cycleEval_binop]
    refine SameRun.agree_bind (iha ρ ℓ α β β') fun _ _ _ _ _ => ?_
    exact (ihb ..).map fun _ _ ⟨h₁, h₂, h₃⟩ => by simp [SameRun, h₁, h₂, h₃]
  | callValue j m arg ih =>
    intro ρ ℓ α β β'
    rw [Body.cycleEval_callValue, Body.cycleEval_callValue]
    exact SameRun.agree_bind (ih ρ ℓ α β β') fun _ _ _ _ _ =>
      (Agree.refl _).map fun _ _ h => by subst h; exact ⟨rfl, rfl, rfl⟩
  | callAction j m arg ih =>
    intro ρ ℓ α β β'
    rw [Body.cycleEval_callAction, Body.cycleEval_callAction]
    refine SameRun.agree_bind (ih ρ ℓ α β β') fun _ _ _ _ _ => ?_
    split
    · trivial
    · exact (Agree.refl _).map fun _ _ h => by subst h; exact ⟨rfl, rfl, rfl⟩

namespace CycleEquiv

variable {Γ : Ctx} {τ : Ty}

@[refl] theorem refl (a : Action S Γ τ) : CycleEquiv a a := by
  intro O children inv R L ρ ℓ α β
  exact (Agree.refl _).mono fun _ _ h => by subst h; exact ⟨rfl, rfl, rfl⟩

theorem symm {a a' : Action S Γ τ} (h : CycleEquiv a a') : CycleEquiv a' a := by
  intro O children inv R L ρ ℓ α β
  exact (h O children inv R L ρ ℓ α β).swap.mono fun _ _ ⟨h₁, h₂, h₃⟩ =>
    ⟨h₁.symm, h₂.symm, h₃.symm⟩

theorem trans {a a' a'' : Action S Γ τ} (h₁ : CycleEquiv a a') (h₂ : CycleEquiv a' a'') :
    CycleEquiv a a'' := by
  intro O children inv R L ρ ℓ α β
  exact SameRun.agree_trans (h₁ O children inv R L ρ ℓ α β) (h₂ O children inv R L ρ ℓ α β)

/-! ### A congruence for every context -/

theorem let_ {σ : Ty} (x : String) {e e' : Action S Γ σ} {body body' : Action S ((x, σ) :: Γ) τ}
    (he : CycleEquiv e e') (hb : CycleEquiv body body') :
    CycleEquiv (.let_ x e body) (.let_ x e' body') := by
  intro O children inv R L ρ ℓ α β
  rw [Body.cycleEval_let, Body.cycleEval_let]
  exact SameRun.agree_bind (he ..) fun v ℓ α β β' =>
    SameRun.agree_trans (hb O children inv R L (.cons v ρ) ℓ α β) (cycleEval_beta ..)

theorem seq {a a' : Action S Γ .unit} {b b' : Action S Γ τ} (ha : CycleEquiv a a')
    (hb : CycleEquiv b b') : CycleEquiv (.seq a b) (.seq a' b') := by
  intro O children inv R L ρ ℓ α β
  rw [Body.cycleEval_seq, Body.cycleEval_seq]
  exact SameRun.agree_bind (ha ..) fun _ ℓ α β β' =>
    SameRun.agree_trans (hb O children inv R L ρ ℓ α β) (cycleEval_beta ..)

theorem ite {c c' : Action S Γ .bool} {t t' e e' : Action S Γ τ} (hc : CycleEquiv c c')
    (ht : CycleEquiv t t') (he : CycleEquiv e e') : CycleEquiv (.ite c t e) (.ite c' t' e') := by
  intro O children inv R L ρ ℓ α β
  rw [Body.cycleEval_ite, Body.cycleEval_ite]
  refine SameRun.agree_bind (hc ..) fun v ℓ α β β' => ?_
  split
  · exact SameRun.agree_trans (ht O children inv R L ρ ℓ α β) (cycleEval_beta ..)
  · exact SameRun.agree_trans (he O children inv R L ρ ℓ α β) (cycleEval_beta ..)

theorem unop {σ : Ty} (op : Unop σ τ) {a a' : Action S Γ σ} (ha : CycleEquiv a a') :
    CycleEquiv (.unop op a) (.unop op a') := by
  intro O children inv R L ρ ℓ α β
  rw [Body.cycleEval_unop, Body.cycleEval_unop]
  exact (ha ..).map fun _ _ ⟨h₁, h₂, h₃⟩ => by simp [h₁, h₂, h₃]

theorem binop {σ₁ σ₂ : Ty} (op : Binop σ₁ σ₂ τ) {a a' : Action S Γ σ₁} {b b' : Action S Γ σ₂}
    (ha : CycleEquiv a a') (hb : CycleEquiv b b') :
    CycleEquiv (.binop op a b) (.binop op a' b') := by
  intro O children inv R L ρ ℓ α β
  rw [Body.cycleEval_binop, Body.cycleEval_binop]
  refine SameRun.agree_bind (ha ..) fun v ℓ α β β' => ?_
  exact (SameRun.agree_trans (hb O children inv R L ρ ℓ α β) (cycleEval_beta ..)).map
    fun _ _ ⟨h₁, h₂, h₃⟩ => by simp [h₁, h₂, h₃]

theorem callValue (i : Fin S.length) (m : Fin S[i].2.values.length)
    {arg arg' : Action S Γ S[i].2.values[m].arg} (h : CycleEquiv arg arg') :
    CycleEquiv (.callValue i m arg) (.callValue i m arg') := by
  intro O children inv R L ρ ℓ α β
  rw [Body.cycleEval_callValue, Body.cycleEval_callValue]
  exact SameRun.agree_bind (h ..) fun _ _ _ _ _ =>
    (Agree.refl _).map fun _ _ h => by subst h; exact ⟨rfl, rfl, rfl⟩

theorem callAction (i : Fin S.length) (m : Fin S[i].2.actions.length)
    {arg arg' : Action S Γ S[i].2.actions[m].arg} (h : CycleEquiv arg arg') :
    CycleEquiv (.callAction i m arg) (.callAction i m arg') := by
  intro O children inv R L ρ ℓ α β
  rw [Body.cycleEval_callAction, Body.cycleEval_callAction]
  refine SameRun.agree_bind (h ..) fun _ _ _ _ _ => ?_
  split
  · trivial
  · exact (Agree.refl _).map fun _ _ h => by subst h; exact ⟨rfl, rfl, rfl⟩

end CycleEquiv

/-- A rewrite that is a cycle equivalence at every node is one everywhere:
`rewrite` applies it children first, so the rewritten children are
equivalent to the originals (induction), the node with them is equivalent
to the original node (congruence), and `f` keeps it so. -/
theorem rewrite_cycleEquiv (f : {Γ : Ctx} → {τ : Ty} → Action S Γ τ → Action S Γ τ)
    (hf : ∀ {Γ : Ctx} {τ : Ty} (a : Action S Γ τ), CycleEquiv a (f a)) {Γ : Ctx} {τ : Ty}
    (a : Action S Γ τ) : CycleEquiv a (rewrite f a) := by
  induction a with
  | const | var | abort => exact hf _
  | let_ x e body ihe ihb => exact (CycleEquiv.let_ x ihe ihb).trans (hf _)
  | seq a b iha ihb => exact (CycleEquiv.seq iha ihb).trans (hf _)
  | ite c t e ihc iht ihe => exact (CycleEquiv.ite ihc iht ihe).trans (hf _)
  | unop op a iha => exact (CycleEquiv.unop op iha).trans (hf _)
  | binop op a b iha ihb => exact (CycleEquiv.binop op iha ihb).trans (hf _)
  | callValue i m arg ih => exact (CycleEquiv.callValue i m ih).trans (hf _)
  | callAction i m arg ih => exact (CycleEquiv.callAction i m ih).trans (hf _)

end Action

/-! ## Bodies over the same children -/

/-! ### What a tick reports -/

namespace Fired

theorem forget_append (a b : Fired) : (a ++ b).forget = a.forget ++ b.forget := by
  show (append a b).forget = append a.forget b.forget
  simp [forget, append]

theorem forget_fire (a : Fired) (n : String) : (a.fire n).forget = a.forget.fire n := by
  simp [forget, fire]

theorem forget_fail (a : Fired) (n : String) (f : Failure) :
    (a.fail n f).forget = a.forget.fail n .abort := by
  simp [forget, fail]

end Fired

namespace TickOut

variable {I : Interface}

theorem forget_values {out out' : TickOut I} (h : out.forget = out'.forget)
    (m : Fin I.values.length) {x y : Except Failure I.values[m].ret.denote}
    (hxy : Agree Eq x y) :
    ({ out with values := updateAt out.values m (some x) } : TickOut I).forget =
      ({ out' with values := updateAt out'.values m (some y) } : TickOut I).forget := by
  simp only [forget, mk.injEq] at h ⊢
  refine ⟨funext fun m' => ?_, h.2⟩
  by_cases hm : m' = m
  · subst hm
    cases x <;> cases y <;> simp_all [Agree, Except.mapError]
  · simp [updateAt_ne _ _ hm, congrFun h.1 m']

theorem forget_actions {out out' : TickOut I} (h : out.forget = out'.forget)
    (m : Fin I.actions.length) {x y : Except Failure Unit} (hxy : Agree (fun _ _ => True) x y) :
    ({ out with actions := updateAt out.actions m (some x) } : TickOut I).forget =
      ({ out' with actions := updateAt out'.actions m (some y) } : TickOut I).forget := by
  simp only [forget, mk.injEq] at h ⊢
  refine ⟨h.1, funext fun m' => ?_⟩
  by_cases hm : m' = m
  · subst hm
    cases x <;> cases y <;> simp_all [Agree, Except.mapError]
  · simp [updateAt_ne _ _ hm, congrFun h.2 m']

end TickOut

/-! ### Schedules with their rules cast -/

namespace SchedItem

variable {S : Scope} {I : Interface}

/-- The item over `n'` rules that is `x` over `n = n'`: rule items keep
their position. -/
def castRules {n n' : Nat} (h : n = n') : SchedItem S I n → SchedItem S I n'
  | rule i => rule (i.cast h)
  | inst j => inst j
  | value m => value m
  | action m => action m

/-- Remapping every rule to its own position is a cast. -/
theorem mapRules_id {n n' : Nat} (h : n = n') (x : SchedItem S I n) :
    x.mapRules n' (fun i => [i.val]) = [x.castRules h] := by
  subst h
  cases x <;> simp [mapRules, castRules, rulesAt]

theorem flatMap_mapRules_id {n n' : Nat} (h : n = n') (l : List (SchedItem S I n)) :
    l.flatMap (mapRules n' fun i => [i.val]) = l.map (castRules h) := by
  induction l <;> simp_all [mapRules_id h]

end SchedItem

/-! ### A node's schedule, item by item -/

/-- A node runs its schedule item by item (`Body.runItem`), its children's
invokers for the calls and their schedules for the `inst` items. -/
theorem Module.runSchedule_node {S : Scope} (mode : Mode) (O : Oracle) (c : String) (b : Body S)
    (cs : (j : Fin S.length) → Module S[j].2) (env : Option (TickEnv b.iface))
    (path : List String) (R : Body.ChildState O cs) (L : Body.ChildLog cs) :
    (Module.node b cs).runSchedule mode O c env path R L =
      (b.schedule c).foldl
        (fun acc item => b.runItem mode (Module.childInvokers mode O cs)
          (Module.childRun mode O c cs path) env path R item acc)
        (L, TickOut.empty _, Fired.empty) := rfl

namespace Body

variable {S : Scope} {I : Interface}

/-- What runs of schedules are compared by: the same log, the same results
for the environment and the same rules run, failures told apart only up to
their reasons. -/
def SameAcc {Lg : Type} (a b : Lg × TickOut I × Fired) : Prop :=
  a.1 = b.1 ∧ a.2.1.forget = b.2.1.forget ∧ a.2.2.forget = b.2.2.forget

theorem SameAcc.refl {Lg : Type} (a : Lg × TickOut I × Fired) : SameAcc a a :=
  ⟨rfl, rfl, rfl⟩

/-- Folds of related steps over a list and its cast keep `SameAcc`. -/
theorem SameAcc.foldl {Lg X Y : Type} (l : List X) (cast : X → Y)
    {g : Lg × TickOut I × Fired → X → Lg × TickOut I × Fired}
    {g' : Lg × TickOut I × Fired → Y → Lg × TickOut I × Fired}
    (hg : ∀ x a a', SameAcc a a' → SameAcc (g a x) (g' a' (cast x))) :
    ∀ a a', SameAcc a a' → SameAcc (l.foldl g a) ((l.map cast).foldl g' a') := by
  induction l with
  | nil => exact fun _ _ h => h
  | cons x l ih => exact fun a a' h => ih _ _ (hg x a a' h)

variable {O : Oracle} {children : (j : Fin S.length) → Module S[j].2}

/-- Value methods with equivalent bodies give the same results. -/
theorem cycleValue_congr (inv : (j : Fin S.length) → Invoker O (children j)) {p p' : Parts S I}
    (m : Fin I.values.length) (h : Action.CycleEquiv (p.values m) (p'.values m))
    (arg : I.values[m].arg.denote) (R : ChildState O children) (L ℓ : ChildLog children) :
    Agree Eq ((ofParts I p).cycleValue .fjfj inv m arg R L ℓ)
      ((ofParts I p').cycleValue .fjfj inv m arg R L ℓ) := by
  have h := h O children inv R L (.cons arg .nil) ℓ [] []
  unfold cycleValue
  dsimp only [ofParts]
  revert h
  generalize cycleEval .fjfj inv R L (p.values m) (.cons arg .nil) ℓ [] [] = x
  generalize cycleEval .fjfj inv R L (p'.values m) (.cons arg .nil) ℓ [] [] = y
  intro h
  rcases x with _ | ⟨v, l, a, b⟩ <;> rcases y with _ | ⟨v', l', a', b'⟩ <;>
    simp only [Agree] at h ⊢
  obtain ⟨rfl, rfl, rfl⟩ := h
  exact Agree.refl _

/-- Action methods with equivalent bodies give the same results. -/
theorem cycleAction_congr (inv : (j : Fin S.length) → Invoker O (children j)) {p p' : Parts S I}
    (m : Fin I.actions.length) (h : Action.CycleEquiv (p.actions m) (p'.actions m))
    (arg : I.actions[m].arg.denote) (R : ChildState O children) (L ℓ : ChildLog children) :
    Agree Eq ((ofParts I p).cycleAction .fjfj inv m arg R L ℓ)
      ((ofParts I p').cycleAction .fjfj inv m arg R L ℓ) := by
  have h := h O children inv R L (.cons arg .nil) ℓ [] []
  unfold cycleAction
  dsimp only [ofParts]
  revert h
  generalize cycleEval .fjfj inv R L (p.actions m) (.cons arg .nil) ℓ [] [] = x
  generalize cycleEval .fjfj inv R L (p'.actions m) (.cons arg .nil) ℓ [] [] = y
  intro h
  rcases x with _ | ⟨v, l, a, b⟩ <;> rcases y with _ | ⟨v', l', a', b'⟩ <;>
    simp only [Agree] at h ⊢
  exact h.2.1

/-- Parts over the same number of rules, with rules of the same names
whose bodies are equivalent, equivalent method bodies, and the same
schedules, run each item of a schedule the same, up to failures. -/
theorem runItem_congr (inv : (j : Fin S.length) → Invoker O (children j))
    (sub : (j : Fin S.length) → (children j).State O → (children j).Log → (children j).Log × Fired)
    {p p' : Parts S I} (hn : (ofParts I p).rules.length = (ofParts I p').rules.length)
    (hr : ∀ i : Fin (ofParts I p).rules.length,
      (ofParts I p').rules[i.cast hn].name = (ofParts I p).rules[i].name ∧
        Action.CycleEquiv (ofParts I p).rules[i].body (ofParts I p').rules[i.cast hn].body)
    (hv : ∀ m, Action.CycleEquiv (p.values m) (p'.values m))
    (ha : ∀ m, Action.CycleEquiv (p.actions m) (p'.actions m))
    (env : Option (TickEnv I)) (path : List String) (R : ChildState O children)
    (x : SchedItem S I p.rules.length) (acc acc' : ChildLog children × TickOut I × Fired)
    (h : SameAcc acc acc') :
    SameAcc ((ofParts I p).runItem .fjfj inv sub env path R x acc)
      ((ofParts I p').runItem .fjfj inv sub env path R (x.castRules hn) acc') := by
  obtain ⟨L, out, fd⟩ := acc
  obtain ⟨L', out', fd'⟩ := acc'
  obtain ⟨hL, hout, hfd⟩ := h
  simp only at hL hout hfd
  subst hL
  cases x with
  | rule i =>
    -- A rule: equivalent bodies both fail, or both succeed with the same log.
    obtain ⟨hname, hb⟩ := hr i
    have hb := hb O children inv R L .nil ChildLog.empty [] []
    simp only [SchedItem.castRules, runItem]
    rw [hname]
    revert hb
    generalize cycleEval .fjfj inv R L _ .nil ChildLog.empty [] [] = x
    generalize cycleEval .fjfj inv R L _ .nil ChildLog.empty [] [] = y
    intro hb
    rcases x with _ | ⟨v, l, a, b⟩ <;> rcases y with _ | ⟨v', l', a', b'⟩ <;>
      simp only [Agree] at hb
    · exact ⟨rfl, hout, by simp [Fired.forget_fail, hfd]⟩
    · obtain ⟨-, rfl, -⟩ := hb
      exact ⟨rfl, hout, by simp [Fired.forget_fire, hfd]⟩
  | inst j =>
    -- A child's schedule: the same run on both sides.
    simp only [SchedItem.castRules, runItem]
    exact ⟨rfl, hout, by simp [Fired.forget_append, hfd]⟩
  | value m =>
    -- The environment reads a value method: equivalent bodies, the same result.
    simp only [SchedItem.castRules, runItem]
    rcases env with _ | e
    · exact ⟨rfl, hout, hfd⟩
    dsimp only
    have hc := cycleValue_congr inv m (hv m) (e.values m) R L ChildLog.empty
    revert hc
    generalize (ofParts I p).cycleValue .fjfj inv m (e.values m) R L ChildLog.empty = x
    generalize (ofParts I p').cycleValue .fjfj inv m (e.values m) R L ChildLog.empty = y
    intro hc
    rcases x with _ | ⟨l, r⟩ <;> rcases y with _ | ⟨l', r'⟩ <;> simp only [Agree] at hc
    · exact ⟨rfl, TickOut.forget_values hout m (x := .error _) (y := .error _) trivial, hfd⟩
    · cases hc
      exact ⟨rfl, TickOut.forget_values hout m rfl, hfd⟩
  | action m =>
    -- The environment calls an action method: equivalent bodies, the same log.
    simp only [SchedItem.castRules, runItem]
    rcases env with _ | e
    · exact ⟨rfl, hout, hfd⟩
    dsimp only
    rcases e.actions m with _ | v
    · exact ⟨rfl, hout, hfd⟩
    dsimp only
    have hc := cycleAction_congr inv m (ha m) v R L ChildLog.empty
    revert hc
    generalize (ofParts I p).cycleAction .fjfj inv m v R L ChildLog.empty = x
    generalize (ofParts I p').cycleAction .fjfj inv m v R L ChildLog.empty = y
    intro hc
    rcases x with _ | l <;> rcases y with _ | l' <;> simp only [Agree] at hc
    · exact ⟨rfl, TickOut.forget_actions hout m (x := .error _) (y := .error _) trivial, hfd⟩
    · cases hc
      exact ⟨rfl, TickOut.forget_actions hout m trivial, hfd⟩

/-! ### Parts that run the same -/

namespace Parts

variable (O : Oracle) (cs : (j : Fin S.length) → Module S[j].2) {p p' : Parts S I}
  (hn : (ofParts I p).rules.length = (ofParts I p').rules.length)
  (hr : ∀ i : Fin (ofParts I p).rules.length,
    (ofParts I p').rules[i.cast hn].name = (ofParts I p).rules[i].name ∧
      Action.CycleEquiv (ofParts I p).rules[i].body (ofParts I p').rules[i.cast hn].body)
  (hv : ∀ m, Action.CycleEquiv (p.values m) (p'.values m))
  (ha : ∀ m, Action.CycleEquiv (p.actions m) (p'.actions m))
  (hs : ∀ c, (ofParts I p').schedule c = ((ofParts I p).schedule c).map (SchedItem.castRules hn))
include hr hv ha hs

/-- Parts with rules of the same names and equivalent bodies, equivalent
methods and the same schedules run every schedule the same, as the top
module's or as an `inst` item at any path. -/
theorem runSchedule_congr (c : String) (env : Option (TickEnv I)) (path : List String)
    (R : ChildState O cs) (L : ChildLog cs) :
    SameAcc ((Module.node (ofParts I p) cs).runSchedule .fjfj O c env path R L)
      ((Module.node (ofParts I p') cs).runSchedule .fjfj O c env path R L) := by
  have h := SameAcc.foldl ((ofParts I p).schedule c) (SchedItem.castRules hn)
    (g := fun acc x => (ofParts I p).runItem .fjfj (Module.childInvokers .fjfj O cs)
      (Module.childRun .fjfj O c cs path) env path R x acc)
    (g' := fun acc x => (ofParts I p').runItem .fjfj (Module.childInvokers .fjfj O cs)
      (Module.childRun .fjfj O c cs path) env path R x acc)
    (fun x a a' h => runItem_congr (Module.childInvokers .fjfj O cs)
      (Module.childRun .fjfj O c cs path) hn hr hv ha env path R x a a' h)
    (L, TickOut.empty _, Fired.empty) _ (SameAcc.refl _)
  rw [← hs c] at h
  exact h

theorem tickEquiv_of_congr : TickEquiv O cs p p' where
  value m := cycleValue_congr _ m (hv m)
  action m := cycleAction_congr _ m (ha m)
  schedule c env path R L :=
    let h := runSchedule_congr O cs hn hr hv ha hs c env path R L
    ⟨h.1, h.2.1⟩

theorem sameFired_of_congr : SameFired O cs p p' := fun c env path R L =>
  (runSchedule_congr O cs hn hr hv ha hs c env path R L).2.2

end Parts

/-! ### Rewriting every action of the parts -/

namespace Parts

private theorem mapActions_length (f : {Γ : Ctx} → {τ : Ty} → Action S Γ τ → Action S Γ τ)
    (p : Parts S I) :
    (ofParts I p).rules.length = (ofParts I (p.mapActions f)).rules.length := by
  simp [ofParts, mapActions, withRules]

variable (O : Oracle) (cs : (j : Fin S.length) → Module S[j].2)
  {f : {Γ : Ctx} → {τ : Ty} → Action S Γ τ → Action S Γ τ}
  (hf : ∀ {Γ : Ctx} {τ : Ty} (a : Action S Γ τ), Action.CycleEquiv a (f a)) (p : Parts S I)
include hf

private theorem mapActions_congr :
    (∀ i : Fin (ofParts I p).rules.length,
      (ofParts I (p.mapActions f)).rules[i.cast (mapActions_length f p)].name =
          (ofParts I p).rules[i].name ∧
        Action.CycleEquiv (ofParts I p).rules[i].body
          (ofParts I (p.mapActions f)).rules[i.cast (mapActions_length f p)].body) ∧
      (∀ m, Action.CycleEquiv (p.values m) ((p.mapActions f).values m)) ∧
      (∀ m, Action.CycleEquiv (p.actions m) ((p.mapActions f).actions m)) ∧
      (∀ c, (ofParts I (p.mapActions f)).schedule c =
        ((ofParts I p).schedule c).map (SchedItem.castRules (mapActions_length f p))) := by
  refine ⟨fun i => ?_, fun m => hf _, fun m => hf _, fun c =>
    SchedItem.flatMap_mapRules_id (mapActions_length f p) (p.schedule c)⟩
  simp only [ofParts, mapActions, withRules, Fin.getElem_fin, List.getElem_map]
  exact ⟨rfl, hf _⟩

/-- Rewriting every rule and method body by a cycle equivalence makes the
parts tick the same. -/
theorem mapActions_tickEquiv : TickEquiv O cs p (p.mapActions f) :=
  let ⟨hr, hv, ha, hs⟩ := mapActions_congr hf p
  tickEquiv_of_congr O cs _ hr hv ha hs

/-- Rewriting every rule and method body keeps the rules run, by name and
in order. -/
theorem mapActions_sameFired : SameFired O cs p (p.mapActions f) :=
  let ⟨hr, hv, ha, hs⟩ := mapActions_congr hf p
  sameFired_of_congr O cs _ hr hv ha hs

end Parts

end Body

/-! ## The design -/

namespace Design

variable {O : Oracle}

variable {S : Scope} {I : Interface} (name : String) (clocks : List String)
  (resets : List ResetDecl) (cs : (j : Fin S.length) → Module S[j].2)

/-- The design with the node of parts `p` over `cs` at the top: what
`Design.applyTop` makes of a design whose top is a node. -/
abbrev ofTopParts (p : Body.Parts S I) : Design :=
  ⟨name, clocks, resets, I, .node (Body.ofParts I p) cs⟩

/-- A tick of a design whose top is a node with tick-equivalent parts in
place of its own ends in the same state, with the same log and the same
results for the environment up to failures: the states and logs of the
two designs are their children's, so of the same type by definition. -/
theorem applyTop_tick_node {p p' : Body.Parts S I} (h : Body.TickEquiv O cs p p') (c : String)
    (env : TickEnv I) (s : (ofTopParts name clocks resets cs p).State O) (rs : String → Bool) :
    let D := ofTopParts name clocks resets cs p
    let D' := ofTopParts name clocks resets cs p'
    (D.tick .fjfj O c env s rs).1 = (D'.tick .fjfj O c env s rs).1 ∧
      (D.tick .fjfj O c env s rs).2.log = (D'.tick .fjfj O c env s rs).2.log ∧
      (D.tick .fjfj O c env s rs).2.out.forget = (D'.tick .fjfj O c env s rs).2.out.forget := by
  -- The schedule leaves the same log, so the commit, a function of the children's, is the same.
  obtain ⟨hL, hout⟩ := h.schedule c (some env) [] s Body.ChildLog.empty
  exact ⟨congrArg (Module.commit O c resets rs (.node (Body.ofParts I p) cs) s) hL, hL, hout⟩

/-- With the same rules run (`Body.SameFired`), the tick reports the same
rules fired and failed, up to why they failed. -/
theorem applyTop_fired_node {p p' : Body.Parts S I} (h : Body.SameFired O cs p p') (c : String)
    (env : TickEnv I) (s : (ofTopParts name clocks resets cs p).State O) (rs : String → Bool) :
    ((ofTopParts name clocks resets cs p).tick .fjfj O c env s rs).2.fired.forget =
      ((ofTopParts name clocks resets cs p').tick .fjfj O c env s rs).2.fired.forget :=
  h c (some env) [] s Body.ChildLog.empty

/-- The two designs start in the same state. -/
theorem applyTop_init_node (p p' : Body.Parts S I) :
    (ofTopParts name clocks resets cs p).init O = (ofTopParts name clocks resets cs p').init O :=
  rfl

/-- An asynchronous reset does the same to both designs. -/
theorem applyTop_asyncReset_node (p p' : Body.Parts S I) (rs : String)
    (s : (ofTopParts name clocks resets cs p).State O) :
    (ofTopParts name clocks resets cs p).asyncReset O rs s =
      (ofTopParts name clocks resets cs p').asyncReset O rs s :=
  rfl

/-- An event of the design with parts `p` at the top as one of the design
with parts `p'`: the two have the same interface. -/
def CycleEvent.toParts {p p' : Body.Parts S I} :
    CycleEvent (ofTopParts name clocks resets cs p) →
      CycleEvent (ofTopParts name clocks resets cs p')
  | .tick c env rs => .tick c env rs
  | .asyncReset rs => .asyncReset rs

omit name clocks resets cs in
theorem runCycles_cons_tick (mode : Mode) (D : Design) (c : String) (env : TickEnv D.iface)
    (rs : String → Bool) (es : List (CycleEvent D)) (s : D.State O) :
    D.runCycles mode O (.tick c env rs :: es) s =
      ((D.runCycles mode O es (D.tick mode O c env s rs).1).1,
        ⟨some (D.tick mode O c env s rs).2, (D.tick mode O c env s rs).1⟩ ::
          (D.runCycles mode O es (D.tick mode O c env s rs).1).2) := rfl

omit name clocks resets cs in
theorem runCycles_cons_asyncReset (mode : Mode) (D : Design) (rs : String)
    (es : List (CycleEvent D)) (s : D.State O) :
    D.runCycles mode O (.asyncReset rs :: es) s =
      ((D.runCycles mode O es (D.asyncReset O rs s)).1,
        ⟨none, D.asyncReset O rs s⟩ :: (D.runCycles mode O es (D.asyncReset O rs s)).2) := rfl

/-- **Runs.** Over any list of cycle events, the design with
tick-equivalent parts at the top ends in the same state, and passes
through the same states with the same results for the environment, up
to failures. -/
theorem runCycles_node {p p' : Body.Parts S I} (h : Body.TickEquiv O cs p p')
    (es : List (CycleEvent (ofTopParts name clocks resets cs p)))
    (s : (ofTopParts name clocks resets cs p).State O) :
    ((ofTopParts name clocks resets cs p).runCycles .fjfj O es s).1 =
        ((ofTopParts name clocks resets cs p').runCycles .fjfj O
          (es.map (CycleEvent.toParts name clocks resets cs)) s).1 ∧
      ((ofTopParts name clocks resets cs p).runCycles .fjfj O es s).2.map
          (fun st => (st.state, st.result.map (·.out.forget))) =
        ((ofTopParts name clocks resets cs p').runCycles .fjfj O
          (es.map (CycleEvent.toParts name clocks resets cs)) s).2.map
          (fun st => (st.state, st.result.map (·.out.forget))) := by
  induction es generalizing s with
  | nil => exact ⟨rfl, rfl⟩
  | cons e es ih =>
    cases e with
    | tick c env rs =>
      -- A tick: the same state and results, then the rest of the run from the same state.
      obtain ⟨h₁, -, h₃⟩ := applyTop_tick_node name clocks resets cs h c env s rs
      obtain ⟨ih₁, ih₂⟩ := ih ((ofTopParts name clocks resets cs p').tick .fjfj O c env s rs).1
      simp only [List.map_cons, CycleEvent.toParts, runCycles_cons_tick, Option.map_some]
      rw [h₁, h₃]
      exact ⟨ih₁, by rw [ih₂]; rfl⟩
    | asyncReset rs =>
      -- An asynchronous reset does the same to both.
      obtain ⟨ih₁, ih₂⟩ := ih ((ofTopParts name clocks resets cs p).asyncReset O rs s)
      simp only [List.map_cons, CycleEvent.toParts, runCycles_cons_asyncReset]
      exact ⟨ih₁, by rw [ih₂]; rfl⟩

omit name clocks resets cs in
/-- **A tick-equivalent top body ticks the same.** If an optimization
makes tick-equivalent parts of every body, a tick of the optimized design
from the same state (the states' types are the same only after a case on
the top module, hence `HEq`) ends in the same state, with the same log
and the same results for the environment up to failures. A leaf top is
left alone; a node top is `applyTop_tick_node`. -/
theorem applyTop_tick (o : BodyOpt)
    (ho : ∀ {S : Scope} {I : Interface} (p : Body.Parts S I)
      (cs : (j : Fin S.length) → Module S[j].2), Body.TickEquiv O cs p (o p))
    (D : Design) (c : String) (env : TickEnv D.iface) (rs : String → Bool) (s : D.State O)
    (s' : (D.applyTop o).State O) (hs : HEq s s') :
    HEq (D.tick .fjfj O c env s rs).1 ((D.applyTop o).tick .fjfj O c env s' rs).1 ∧
      HEq (D.tick .fjfj O c env s rs).2.log ((D.applyTop o).tick .fjfj O c env s' rs).2.log ∧
      (D.tick .fjfj O c env s rs).2.out.forget =
        ((D.applyTop o).tick .fjfj O c env s' rs).2.out.forget := by
  obtain ⟨name, clocks, resets, I, top⟩ := D
  cases top with
  | node b cs =>
    -- The node's body is `ofParts` of its own parts.
    obtain ⟨iface, rules, values, actions, schedule⟩ := b
    obtain rfl := eq_of_heq hs
    obtain ⟨h₁, h₂, h₃⟩ := applyTop_tick_node name clocks resets cs
      (ho ⟨rules, values, actions, schedule⟩ cs) c env s rs
    exact ⟨heq_of_eq h₁, heq_of_eq h₂, h₃⟩
  | _ =>
    -- A leaf is left alone.
    obtain rfl := eq_of_heq hs
    exact ⟨HEq.rfl, HEq.rfl, rfl⟩

omit name clocks resets cs in
/-- With an optimization that keeps the rules run (`Body.SameFired`), the
optimized design's tick reports the same rules fired and failed, up to
why they failed. -/
theorem applyTop_fired (o : BodyOpt)
    (ho : ∀ {S : Scope} {I : Interface} (p : Body.Parts S I)
      (cs : (j : Fin S.length) → Module S[j].2), Body.SameFired O cs p (o p))
    (D : Design) (c : String) (env : TickEnv D.iface) (rs : String → Bool) (s : D.State O)
    (s' : (D.applyTop o).State O) (hs : HEq s s') :
    (D.tick .fjfj O c env s rs).2.fired.forget =
      ((D.applyTop o).tick .fjfj O c env s' rs).2.fired.forget := by
  obtain ⟨name, clocks, resets, I, top⟩ := D
  cases top with
  | node b cs =>
    -- The node's body is `ofParts` of its own parts.
    obtain ⟨iface, rules, values, actions, schedule⟩ := b
    obtain rfl := eq_of_heq hs
    exact applyTop_fired_node name clocks resets cs (ho ⟨rules, values, actions, schedule⟩ cs) c
      env s rs
  | _ =>
    -- A leaf is left alone.
    obtain rfl := eq_of_heq hs
    rfl

end Design

/-! ## Constant folding -/

namespace Opt

variable {S : Scope}

/-- Each rewrite of constant folding runs as the action it replaces. -/
theorem foldStep_cycleEquiv {Γ : Ctx} {τ : Ty} (a : Action S Γ τ) :
    Action.CycleEquiv a (foldStep a) := by
  unfold foldStep
  split
  -- Every arm that leaves the action as it is.
  all_goals try exact Action.CycleEquiv.refl _
  -- An operator on constants is its value, and `skip` before an action is
  -- that action, by the equations of `cycleEval`.
  all_goals intro O children inv R L ρ ℓ α β
  all_goals simp only [Body.cycleEval]
  -- A conditional on a constant is the branch it takes.
  split <;> exact Action.CycleEquiv.refl _ O children inv R L ρ ℓ α β

/-- Constant folding makes tick-equivalent parts. -/
theorem foldConsts_tickEquiv {I : Interface} (O : Oracle) (cs : (j : Fin S.length) → Module S[j].2)
    (p : Body.Parts S I) : Body.TickEquiv O cs p (foldConsts p) :=
  Body.Parts.mapActions_tickEquiv O cs (Action.rewrite_cycleEquiv foldStep foldStep_cycleEquiv) p

/-- Constant folding keeps the rules run, by name and in order. -/
theorem foldConsts_sameFired {I : Interface} (O : Oracle) (cs : (j : Fin S.length) → Module S[j].2)
    (p : Body.Parts S I) : Body.SameFired O cs p (foldConsts p) :=
  Body.Parts.mapActions_sameFired O cs (Action.rewrite_cycleEquiv foldStep foldStep_cycleEquiv) p

end Opt

end Tuna

/-! ## Axioms -/

/--
info: 'Tuna.Opt.foldConsts_tickEquiv' depends on axioms: [propext, Classical.choice, Quot.sound]
-/
#guard_msgs in
#print axioms Tuna.Opt.foldConsts_tickEquiv

/--
info: 'Tuna.Design.applyTop_tick_node' depends on axioms: [propext, Classical.choice, Quot.sound]
-/
#guard_msgs in
#print axioms Tuna.Design.applyTop_tick_node
