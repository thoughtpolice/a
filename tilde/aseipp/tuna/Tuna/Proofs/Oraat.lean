-- SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
-- SPDX-License-Identifier: Apache-2.0

module

public import Tuna.Kernel
public import Tuna.Cycle
public import Tuna.WellFormed

/-!
# One rule at a time

Kôika's Theorem 1 for flat designs, in the strengthened form of its
Lemma 1 (`Design.oraat`): the rules a tick of the cycle semantics fires,
run one at a time in schedule order in the kernel, with the inputs the
environment drives successfully at their places in the schedule and the
resets asserted in the tick after them, reach the state the tick commits;
and every output the environment reads in the tick returns, in the kernel,
what it returns in the tick, in the state the events before it reach.

A flat design's top module is a node whose children are registers and
memories (`Module.flat`). The proof is Kôika's:

- `Module.applyLog R L` is the state the kernel reaches from `R` by running
  the rules whose writes the cycle log `L` records (Kôika's `update(R, L)`).
- `Body.cycleEval_sim` is Lemma 1: an action that succeeds in the cycle
  semantics against the log `L` of the earlier rules succeeds in the kernel
  from `applyLog R L`, with the same value; `Body.Pending` relates the
  rule's log and α in the cycle to the kernel's α. Each port check of the
  cycle semantics is what makes one case go through (`Module.value_sim`,
  `Module.action_sim`).
- `Body.stepSchedule_sim` folds that over a schedule (`Body.stepSchedule`
  says which steps each item stands for), and `Body.runSchedule_fst` shows
  that the cycle's own fold leaves the same log.
- `Module.commit_leaf`: the commit is `applyLog` followed by the asserted
  resets, given well-formedness (only leaves on the tick's clock are
  written, and a register's reset is on its clock).

`Design.oraat_run`, `Design.oraat_value`, `Design.tickSteps_fired`,
`Design.tickSteps_value` and `Design.tickSteps_action` are the corollaries:
the events run, the outputs, and that the steps are the rules, reads and
inputs the tick reports.
-/

@[expose] public section

namespace Tuna

/-! ## Definitions

They come before every theorem: a public definition must not reuse an
auxiliary proof that Lean abstracted while elaborating a (private) proof
body, so the definitions also take their implicit arguments as binders of
their own rather than from a `variable`. -/

namespace Module

/-- Whether the module is a register or a memory (not an extern or a node). -/
def isRegOrMem : {I : Interface} → Module I → Bool
  | _, reg _ => true
  | _, mem _ => true
  | _, extern _ _ => false
  | _, node _ _ => false

/-- Whether the module is a node whose children are all registers and
memories: no externs and no sub-modules. -/
def flat : {I : Interface} → Module I → Bool
  | _, @node S _ children => (List.finRange S.length).all fun j => (children j).isRegOrMem
  | _, reg _ => false
  | _, mem _ => false
  | _, extern _ _ => false

/-- The state the kernel reaches from `R` by running, one at a time, the
rules whose writes the cycle log `L` records: a register's latest write, a
memory's port-0 write then its port-1 write. At an extern, its recorded
calls in method order, and at a node, pointwise; only the leaves matter
here. -/
def applyLog (O : Oracle) : {I : Interface} → (M : Module I) → M.State O → M.Log → M.State O
  | _, reg _, R, L => RegLog.latest L R
  | _, mem _, R, L => MemLog.apply L R
  | _, extern e I, R, L => ExternLog.apply (O.denot e I) L R
  | _, node _ children, R, L => fun j => applyLog O (children j) (R j) (L j)

/-- The log records no write. -/
def NoWrites : {I : Interface} → (M : Module I) → M.Log → Prop
  | _, reg r, L => (L : RegLog r.ty).wr0 = none ∧ (L : RegLog r.ty).wr1 = none
  | _, mem m, L => (L : MemLog m).wr0 = none ∧ (L : MemLog m).wr1 = none
  | _, extern _ I, L => ∀ m, (L : ExternLog I) m = none
  | _, node _ children, L => ∀ j, NoWrites (children j) (L j)

end Module

/-! ## Kernel runs with outputs -/

/-- One step of a kernel run that a tick stands for: a rule fires, the
environment drives an input with an argument, the environment reads an
output with an argument and gets `ret`, or a reset is asserted. The steps
other than reads are `Design.Event`s (`Design.stepEvent`). -/
inductive TickStep (I : Interface) where
  | fire (rule : String)
  | action (m : Fin I.actions.length) (arg : I.actions[m].arg.denote)
  | value (m : Fin I.values.length) (arg : I.values[m].arg.denote) (ret : I.values[m].ret.denote)
  | reset (rs : String)

/-- The rule a step fires, if it fires one. -/
def TickStep.rule? {I : Interface} : TickStep I → Option String
  | .fire name => some name
  | .action _ _ => none
  | .value _ _ _ => none
  | .reset _ => none

namespace Body

/-- `Module.applyLog` for every child. -/
def applyLog {S : Scope} {children : (j : Fin S.length) → Module S[j].2} (O : Oracle)
    (R : ChildState O children) (L : ChildLog children) : ChildState O children :=
  fun j => (children j).applyLog O (R j) (L j)

/-- How a rule's log `ℓ` and the cycle's α relate to the kernel's α while
the rule runs, the cycle from `R` after the earlier rules' log `L`, the
kernel from `applyLog O R L`: a child not yet written has no write in `ℓ`;
a written one is in α, and the kernel holds for it the state that applying
`ℓ` after `L` gives. -/
def Pending {S : Scope} {children : (j : Fin S.length) → Module S[j].2} (mode : Mode)
    (O : Oracle) (R : ChildState O children) (L ℓ : ChildLog children)
    (α : List (Fin S.length)) (αk : Written (fun j => (children j).denot mode O)) : Prop :=
  ∀ j, (αk j = none → j ∉ α ∧ (children j).NoWrites (ℓ j)) ∧
    (∀ s, αk j = some s → j ∈ α ∧ s = (children j).applyLog O (R j) ((L j).append (ℓ j)))

/-- What one item of a module's schedule stands for in the kernel, run
against the log `L` of the cycle so far, and the log after it: a rule that
succeeds fires; an input driven successfully is an action; an output read
successfully is a read with its result. `inst` items run nothing here:
they matter only for modules with sub-modules, which have rules of their
own. -/
def stepItem {S : Scope} {O : Oracle} {children : (j : Fin S.length) → Module S[j].2}
    (mode : Mode) (body : Body S) (inv : (j : Fin S.length) → Invoker O (children j))
    (env : Option (TickEnv body.iface)) (R : ChildState O children) :
    SchedItem S body.iface body.rules.length → ChildLog children →
      List (TickStep body.iface) × ChildLog children
  | .rule i, L =>
    match cycleEval mode inv R L body.rules[i].body .nil ChildLog.empty [] [] with
    | .ok (_, ℓ, _, _) => ([.fire body.rules[i].name], L.append ℓ)
    | .error _ => ([], L)
  | .inst _, L => ([], L)
  | .value m, L =>
    match env with
    | none => ([], L)
    | some e =>
      match body.cycleValue mode inv m (e.values m) R L ChildLog.empty with
      | .ok (ℓ, r) => ([.value m (e.values m) r], L.append ℓ)
      | .error _ => ([], L)
  | .action m, L =>
    match env with
    | none => ([], L)
    | some e =>
      match e.actions m with
      | none => ([], L)
      | some v =>
        match body.cycleAction mode inv m v R L ChildLog.empty with
        | .ok ℓ => ([.action m v], L.append ℓ)
        | .error _ => ([], L)

/-- `stepItem` for each item of a schedule in order, each against the log
the items before it left: the steps, and the final log. -/
def stepSchedule {S : Scope} {O : Oracle} {children : (j : Fin S.length) → Module S[j].2}
    (mode : Mode) (body : Body S) (inv : (j : Fin S.length) → Invoker O (children j))
    (env : Option (TickEnv body.iface)) (R : ChildState O children) :
    List (SchedItem S body.iface body.rules.length) → ChildLog children →
      List (TickStep body.iface) × ChildLog children
  | [], L => ([], L)
  | item :: items, L =>
    ((body.stepItem mode inv env R item L).1 ++
        (stepSchedule mode body inv env R items (body.stepItem mode inv env R item L).2).1,
      (stepSchedule mode body inv env R items (body.stepItem mode inv env R item L).2).2)

/-- Every action call in the syntax of `a` is of a method on clock `c`. -/
def ActsOn {S : Scope} (c : String) {Γ : Ctx} {τ : Ty} (a : Action S Γ τ) : Prop :=
  ∀ (j : Fin S.length) (mm : Fin S[j].2.actions.length), (j, mm.val) ∈ a.actionCalls →
    S[j].2.actions[mm].clock = c

/-- Every child either has no write in `L` or has an action method on
clock `c` (for a register or a memory, all of them are on its clock). -/
def ClockOK {S : Scope} {children : (j : Fin S.length) → Module S[j].2} (c : String)
    (L : ChildLog children) : Prop :=
  ∀ j, (children j).NoWrites (L j) ∨
    ∃ mm : Fin S[j].2.actions.length, S[j].2.actions[mm].clock = c

/-- How the environment's results and the rules run so far in a tick of a
top module relate to the steps so far: the rules that fired are those the
steps fire, an output read successfully is a read among the steps with its
result, and an input taken successfully is an action among the steps. -/
def OutOK {I : Interface} {α : Type} (env : TickEnv I) (acc : α × TickOut I × Fired)
    (steps : List (TickStep I)) : Prop :=
  acc.2.2.fired = steps.filterMap TickStep.rule? ∧
    (∀ m v, acc.2.1.values m = some (.ok v) → TickStep.value m (env.values m) v ∈ steps) ∧
    ∀ m, acc.2.1.actions m = some (.ok ()) →
      ∃ v, env.actions m = some v ∧ TickStep.action m v ∈ steps

end Body

namespace Module

/-- The kernel steps a tick of clock `c` of a flat module stands for, from
the state `R` with the environment `env`: its schedule's items in order,
as `Body.stepSchedule` says, from the empty log. Nothing for a leaf. -/
def tickSteps (mode : Mode) (O : Oracle) (c : String) :
    {I : Interface} → (M : Module I) → TickEnv I → M.State O → List (TickStep I)
  | _, @node S body children, env, R =>
    (body.stepSchedule mode (fun j => (children j).invoker mode O S[j].1) (some env) R
      (body.schedule c) (Log.empty (node body children))).1
  | _, reg _, _, _ => []
  | _, mem _, _, _ => []
  | _, extern _ _, _, _ => []

end Module

namespace Design

/-- The kernel event of a step, if it is one: reading an output is not. -/
def stepEvent (D : Design) : TickStep D.iface → Option D.Event
  | .fire name => some (.fire name)
  | .action m arg => some (.action m arg)
  | .value _ _ _ => none
  | .reset rs => some (.reset rs)

/-- `D.Replays mode O steps s s'`: the kernel runs the events of `steps`
in order from `s` to `s'`, each succeeding, and every output read in
`steps` returns, in the state the events before it reached, what the step
says. -/
inductive Replays (mode : Mode) (O : Oracle) (D : Design) :
    List (TickStep D.iface) → D.State O → D.State O → Prop
  | nil (s : D.State O) : Replays mode O D [] s s
  | fire {name : String} {s s' s'' : D.State O} {rest : List (TickStep D.iface)} :
      D.fire mode O name s = .ok s' → Replays mode O D rest s' s'' →
      Replays mode O D (.fire name :: rest) s s''
  | action {m : Fin D.iface.actions.length} {arg : D.iface.actions[m].arg.denote}
      {s s' s'' : D.State O} {rest : List (TickStep D.iface)} :
      D.callAction mode O m arg s = .ok s' → Replays mode O D rest s' s'' →
      Replays mode O D (.action m arg :: rest) s s''
  | value {m : Fin D.iface.values.length} {arg : D.iface.values[m].arg.denote}
      {ret : D.iface.values[m].ret.denote} {s s'' : D.State O} {rest : List (TickStep D.iface)} :
      D.callValue mode O m arg s = .ok ret → Replays mode O D rest s s'' →
      Replays mode O D (.value m arg ret :: rest) s s''
  | reset {rs : String} {s s'' : D.State O} {rest : List (TickStep D.iface)} :
      Replays mode O D rest (D.reset O rs s) s'' → Replays mode O D (.reset rs :: rest) s s''

/-- The resets asserted in a tick, by name: the declared resets for which
`resets` holds, in declaration order. -/
def assertedResets (D : Design) (resets : String → Bool) : List String :=
  (D.resets.filter fun d => resets d.name).map (·.name)

/-- The kernel steps a tick of clock `c` from `s` stands for: those of the
top module's schedule (`Module.tickSteps`), then a reset for every reset
asserted in the tick. -/
def tickSteps (mode : Mode) (O : Oracle) (D : Design) (c : String) (env : TickEnv D.iface)
    (s : D.State O) (resets : String → Bool := fun _ => false) : List (TickStep D.iface) :=
  D.top.tickSteps mode O c env s ++ (D.assertedResets resets).map TickStep.reset

/-- The kernel events of `tickSteps`: in schedule order, a `fire` for every
rule that fired and an `action` for every input driven successfully, then
a `reset` for every reset asserted. -/
def tickEvents (mode : Mode) (O : Oracle) (D : Design) (c : String) (env : TickEnv D.iface)
    (s : D.State O) (resets : String → Bool := fun _ => false) : List D.Event :=
  (D.tickSteps mode O c env s resets).filterMap D.stepEvent

end Design

/-! ## Leaves -/

namespace Module

variable {O : Oracle}

theorem noWrites_empty : {I : Interface} → (M : Module I) → M.NoWrites (Log.empty M)
  | _, reg _ => ⟨rfl, rfl⟩
  | _, mem _ => ⟨rfl, rfl⟩
  | _, extern _ _ => fun _ => rfl
  | _, node _ children => fun j => noWrites_empty (children j)

theorem applyLog_empty {I : Interface} (M : Module I) (hM : M.isRegOrMem) (R : M.State O) :
    M.applyLog O R (Log.empty M) = R := by
  cases M <;> simp [isRegOrMem] at hM <;> rfl

theorem noWrites_append {I : Interface} (M : Module I) (hM : M.isRegOrMem) {L ℓ : M.Log}
    (hL : M.NoWrites L) (hℓ : M.NoWrites ℓ) : M.NoWrites (L.append ℓ) := by
  cases M <;> simp [isRegOrMem] at hM
  · obtain ⟨h0, h1⟩ := hL
    obtain ⟨h0', h1'⟩ := hℓ
    simp [NoWrites, Log.append, RegLog.append, h0, h1, h0', h1'] at *
  · obtain ⟨h0, h1⟩ := hL
    obtain ⟨h0', h1'⟩ := hℓ
    simp [NoWrites, Log.append, MemLog.append, h0, h1, h0', h1'] at *

/-- A log without writes changes nothing when it is applied after another. -/
theorem applyLog_append_noWrites {I : Interface} (M : Module I) (hM : M.isRegOrMem) (R : M.State O)
    (L : M.Log) {ℓ : M.Log} (hℓ : M.NoWrites ℓ) :
    M.applyLog O R (L.append ℓ) = M.applyLog O R L := by
  cases M <;> simp [isRegOrMem] at hM
  · obtain ⟨h0, h1⟩ := hℓ
    show RegLog.latest (RegLog.append L ℓ) R = RegLog.latest L R
    simp [RegLog.latest, RegLog.append, h0, h1]
  · obtain ⟨h0, h1⟩ := hℓ
    show MemLog.apply (MemLog.append L ℓ) R = MemLog.apply L R
    simp [MemLog.append, MemLog.apply, h0, h1]

/-- A log without writes is applied as the empty log. -/
theorem applyLog_noWrites {I : Interface} (M : Module I) (hM : M.isRegOrMem) (R : M.State O)
    {L : M.Log} (hL : M.NoWrites L) : M.applyLog O R L = R := by
  have := applyLog_append_noWrites M hM R (Log.empty M) hL
  rwa [Log.empty_append, applyLog_empty M hM] at this

/-- A call of a leaf's value method in a cycle returns what the kernel's
value method returns in the state the earlier rules of the cycle left
(`applyLog`), and records a read, no write. -/
theorem value_sim (mode : Mode) (name : String) {I : Interface} (M : Module I) (hM : M.isRegOrMem)
    (m : Fin I.values.length) (v : I.values[m].arg.denote) (R : M.State O) (L ℓ ℓ' : M.Log)
    (x : I.values[m].ret.denote) (h : (M.invoker mode O name).value m v R L ℓ = .ok (ℓ', x)) :
    (M.denot mode O).value m (M.applyLog O R L) v = .ok x ∧
      M.applyLog O R (L.append ℓ') = M.applyLog O R (L.append ℓ) ∧
      (M.NoWrites ℓ → M.NoWrites ℓ') := by
  cases M <;> simp [isRegOrMem] at hM
  case reg r =>
    obtain ⟨r0, r1, w0, w1⟩ := L
    obtain ⟨s0, s1, u0, u1⟩ := ℓ
    rcases m with ⟨_ | _ | k, hk⟩
    · simp only [invoker, regInvoker, RegLog.read0] at h
      split at h
      · cases h
      · rename_i hw
        simp only [Bool.or_eq_true, Option.isSome_iff_ne_none, ne_eq, not_or,
          Decidable.not_not] at hw
        obtain ⟨rfl, rfl⟩ := hw
        obtain ⟨h1, h2⟩ := Prod.mk.inj (Except.ok.inj h)
        subst h1 h2
        refine ⟨rfl, rfl, fun h => h⟩
    · simp only [invoker, regInvoker, RegLog.read1] at h
      split at h
      · cases h
      · rename_i hw
        simp only [Option.isSome_iff_ne_none, ne_eq, Decidable.not_not] at hw
        subst hw
        obtain ⟨h1, h2⟩ := Prod.mk.inj (Except.ok.inj h)
        subst h1 h2
        refine ⟨rfl, rfl, fun h => h⟩
    · exfalso; simp [Reg.iface] at hk; omega
  case mem mm =>
    obtain ⟨r0, r1, w0, w1⟩ := L
    obtain ⟨s0, s1, u0, u1⟩ := ℓ
    rcases m with ⟨_ | _ | k, hk⟩
    · simp only [invoker, memInvoker, MemLog.read0] at h
      split at h
      · cases h
      · rename_i hw
        simp only [Bool.or_eq_true, Option.isSome_iff_ne_none, ne_eq, not_or,
          Decidable.not_not] at hw
        obtain ⟨rfl, rfl⟩ := hw
        obtain ⟨h1, h2⟩ := Prod.mk.inj (Except.ok.inj h)
        subst h1 h2
        refine ⟨rfl, rfl, fun h => h⟩
    · simp only [invoker, memInvoker, MemLog.read1] at h
      split at h
      · cases h
      · rename_i hw
        simp only [Option.isSome_iff_ne_none, ne_eq, Decidable.not_not] at hw
        subst hw
        obtain ⟨h1, h2⟩ := Prod.mk.inj (Except.ok.inj h)
        subst h1 h2
        refine ⟨?_, rfl, fun h => h⟩
        show Except.ok (MemLog.apply _ R v) = Except.ok (MemLog.forward R v _)
        rcases w0 with _ | ⟨a, d⟩
        · rfl
        · simp only [MemLog.apply, MemLog.forward, Mem.update]
          by_cases hav : a = v
          · subst hav; simp
          · simp [hav, Ne.symm hav]
    · exfalso; simp [Mem.iface] at hk; omega

/-- A call of a leaf's action method in a cycle, by a rule that has not
written the leaf yet, records the write the kernel's action method makes
in the state the earlier rules of the cycle left. -/
theorem action_sim (mode : Mode) (name : String) {I : Interface} (M : Module I) (hM : M.isRegOrMem)
    (m : Fin I.actions.length) (v : I.actions[m].arg.denote) (R : M.State O) (L ℓ ℓ' : M.Log)
    (hℓ : M.NoWrites ℓ) (h : (M.invoker mode O name).action m v R L ℓ = .ok ℓ') :
    (M.denot mode O).action m (M.applyLog O R L) v = .ok (M.applyLog O R (L.append ℓ')) := by
  cases M <;> simp [isRegOrMem] at hM
  case reg r =>
    obtain ⟨r0, r1, w0, w1⟩ := L
    obtain ⟨s0, s1, u0, u1⟩ := ℓ
    obtain ⟨rfl, rfl⟩ := hℓ
    rcases m with ⟨_ | _ | k, hk⟩
    · simp only [invoker, regInvoker, RegLog.write0] at h
      split at h
      · cases h
      · rename_i hw
        simp only [RegLog.append, Bool.or_eq_true, Option.isSome_iff_ne_none,
          ne_eq, not_or, Decidable.not_not] at hw
        obtain ⟨⟨rfl, rfl⟩, -⟩ := hw
        cases h
        rfl
    · simp only [invoker, regInvoker, RegLog.write1] at h
      split at h
      · cases h
      · rename_i hw
        simp only [RegLog.append, Option.isSome_iff_ne_none, ne_eq,
          Decidable.not_not] at hw
        subst hw
        cases h
        rfl
    · exfalso; simp [Reg.iface] at hk; omega
  case mem mm =>
    obtain ⟨r0, r1, w0, w1⟩ := L
    obtain ⟨s0, s1, u0, u1⟩ := ℓ
    obtain ⟨rfl, rfl⟩ := hℓ
    rcases m with ⟨_ | _ | k, hk⟩
    · simp only [invoker, memInvoker, MemLog.write0] at h
      split at h
      · cases h
      · rename_i hw
        simp only [MemLog.append, Bool.or_eq_true, Option.isSome_iff_ne_none,
          ne_eq, not_or, Decidable.not_not] at hw
        obtain ⟨⟨rfl, rfl⟩, -⟩ := hw
        cases h
        rfl
    · simp only [invoker, memInvoker, MemLog.write1] at h
      split at h
      · cases h
      · rename_i hw
        simp only [MemLog.append, Option.isSome_iff_ne_none, ne_eq,
          Decidable.not_not] at hw
        subst hw
        cases h
        rfl
    · exfalso; simp [Mem.iface] at hk; omega

/-- A leaf has no schedule: running it changes nothing. -/
theorem runSchedule_leaf (mode : Mode) (c : String) {I : Interface} (M : Module I)
    (hM : M.isRegOrMem) (env : Option (TickEnv I)) (path : List String) (R : M.State O) (L : M.Log) :
    M.runSchedule mode O c env path R L = (L, TickOut.empty I, Fired.empty) := by
  cases M <;> simp [isRegOrMem] at hM <;> rfl

end Module

/-! ## A rule of a flat module -/

namespace Body

variable {S : Scope} {O : Oracle} {children : (j : Fin S.length) → Module S[j].2}

theorem pending_empty (mode : Mode) (R : ChildState O children) (L : ChildLog children) :
    Pending mode O R L ChildLog.empty [] (fun _ => none) := fun j =>
  ⟨fun _ => ⟨List.not_mem_nil, Module.noWrites_empty (children j)⟩, fun _ h => nomatch h⟩

/-- Kôika's Lemma 1, for one action of a flat module: if it succeeds in the
cycle semantics against the earlier rules' log `L`, it succeeds in the
kernel from the state `applyLog O R L` with the same value and the same β,
and the two α are related as `Pending` says. -/
theorem cycleEval_sim (mode : Mode) (hleaf : ∀ j, (children j).isRegOrMem)
    (R : ChildState O children) (L : ChildLog children) {Γ : Ctx} {τ : Ty} (a : Action S Γ τ) :
    ∀ (ρ : Env Γ) (ℓ : ChildLog children) (α : List (Fin S.length)) (β : Called S)
      (αk : Written (fun j => (children j).denot mode O)) (v : τ.denote) (ℓ' : ChildLog children)
      (α' : List (Fin S.length)) (β' : Called S),
      Pending mode O R L ℓ α αk →
      cycleEval mode (fun j => (children j).invoker mode O S[j].1) R L a ρ ℓ α β =
        .ok (v, ℓ', α', β') →
      ∃ αk', eval mode (fun j => (children j).denot mode O) (applyLog O R L) a ρ αk β =
        .ok (v, αk', β') ∧
        Pending mode O R L ℓ' α' αk' := by
  induction a with
  | const v₀ =>
    intro ρ ℓ α β αk v ℓ' α' β' hP h
    simp only [cycleEval] at h
    cases h
    exact ⟨αk, by simp only [eval], hP⟩
  | var x =>
    intro ρ ℓ α β αk v ℓ' α' β' hP h
    simp only [cycleEval] at h
    cases h
    exact ⟨αk, by simp only [eval], hP⟩
  | abort =>
    intro ρ ℓ α β αk v ℓ' α' β' hP h
    simp only [cycleEval] at h
    cases h
  | let_ x e body ihe ihb =>
    intro ρ ℓ α β αk v ℓ' α' β' hP h
    simp only [cycleEval] at h
    split at h
    · cases h
    · rename_i v₁ ℓ₁ α₁ β₁ he
      obtain ⟨αk₁, hk₁, hP₁⟩ := ihe ρ ℓ α β αk _ _ _ _ hP he
      obtain ⟨αk₂, hk₂, hP₂⟩ := ihb (.cons v₁ ρ) ℓ₁ α₁ β₁ αk₁ _ _ _ _ hP₁ h
      exact ⟨αk₂, by simp only [eval, hk₁, hk₂], hP₂⟩
  | seq a b iha ihb =>
    intro ρ ℓ α β αk v ℓ' α' β' hP h
    simp only [cycleEval] at h
    split at h
    · cases h
    · rename_i v₁ ℓ₁ α₁ β₁ he
      obtain ⟨αk₁, hk₁, hP₁⟩ := iha ρ ℓ α β αk _ _ _ _ hP he
      obtain ⟨αk₂, hk₂, hP₂⟩ := ihb ρ ℓ₁ α₁ β₁ αk₁ _ _ _ _ hP₁ h
      exact ⟨αk₂, by simp only [eval, hk₁, hk₂], hP₂⟩
  | ite c t e ihc iht ihe =>
    intro ρ ℓ α β αk v ℓ' α' β' hP h
    simp only [cycleEval] at h
    split at h
    · cases h
    · rename_i v₁ ℓ₁ α₁ β₁ hc
      obtain ⟨αk₁, hk₁, hP₁⟩ := ihc ρ ℓ α β αk _ _ _ _ hP hc
      by_cases hv : v₁ = 1#1
      · simp only [hv, ↓reduceIte] at h
        obtain ⟨αk₂, hk₂, hP₂⟩ := iht ρ ℓ₁ α₁ β₁ αk₁ _ _ _ _ hP₁ h
        exact ⟨αk₂, by simp only [eval, hk₁, hv, ↓reduceIte, hk₂], hP₂⟩
      · simp only [hv, ↓reduceIte] at h
        obtain ⟨αk₂, hk₂, hP₂⟩ := ihe ρ ℓ₁ α₁ β₁ αk₁ _ _ _ _ hP₁ h
        exact ⟨αk₂, by simp only [eval, hk₁, hv, ↓reduceIte, hk₂], hP₂⟩
  | unop op a iha =>
    intro ρ ℓ α β αk v ℓ' α' β' hP h
    simp only [cycleEval] at h
    split at h
    · cases h
    · rename_i v₁ ℓ₁ α₁ β₁ he
      cases h
      obtain ⟨αk₁, hk₁, hP₁⟩ := iha ρ ℓ α β αk _ _ _ _ hP he
      exact ⟨αk₁, by simp only [eval, hk₁], hP₁⟩
  | binop op a b iha ihb =>
    intro ρ ℓ α β αk v ℓ' α' β' hP h
    simp only [cycleEval] at h
    split at h
    · cases h
    · rename_i v₁ ℓ₁ α₁ β₁ he
      obtain ⟨αk₁, hk₁, hP₁⟩ := iha ρ ℓ α β αk _ _ _ _ hP he
      split at h
      · cases h
      · rename_i v₂ ℓ₂ α₂ β₂ he₂
        cases h
        obtain ⟨αk₂, hk₂, hP₂⟩ := ihb ρ ℓ₁ α₁ β₁ αk₁ _ _ _ _ hP₁ he₂
        exact ⟨αk₂, by simp only [eval, hk₁, hk₂], hP₂⟩
  | callValue j m arg ih =>
    intro ρ ℓ α β αk v ℓ' α' β' hP h
    simp only [cycleEval] at h
    split at h
    · cases h
    · rename_i v₁ ℓ₁ α₁ β₁ he
      obtain ⟨αk₁, hk₁, hP₁⟩ := ih ρ ℓ α β αk _ _ _ _ hP he
      split at h
      · cases h
      · rename_i hβ
        split at h
        · cases h
        · rename_i ℓj _ hv
          cases h
          obtain ⟨hval, happ, hnw⟩ :=
            Module.value_sim mode S[j].1 (children j) (hleaf j) m v₁ (R j) (L j) (ℓ₁ j) ℓj _ hv
          refine ⟨αk₁, ?_, ?_⟩
          · simp only [eval, hk₁, hβ, ↓reduceIte, applyLog, hval]
          · intro k
            by_cases hkj : k = j
            · subst hkj
              obtain ⟨hn, hs⟩ := hP₁ k
              simp only [updateAt_same]
              exact ⟨fun h0 => ⟨(hn h0).1, hnw (hn h0).2⟩,
                fun s hs' => ⟨(hs s hs').1, (hs s hs').2.trans happ.symm⟩⟩
            · simp only [updateAt_ne _ _ hkj]
              exact hP₁ k
  | callAction j m arg ih =>
    intro ρ ℓ α β αk v ℓ' α' β' hP h
    simp only [cycleEval] at h
    split at h
    · cases h
    · rename_i v₁ ℓ₁ α₁ β₁ he
      obtain ⟨αk₁, hk₁, hP₁⟩ := ih ρ ℓ α β αk _ _ _ _ hP he
      split at h
      · cases h
      · rename_i hjα
        split at h
        · cases h
        · rename_i ℓj hact
          cases h
          have hnone : αk₁ j = none := by
            cases hαj : αk₁ j with
            | none => rfl
            | some s => exact absurd ((hP₁ j).2 s hαj).1 hjα
          have hnw := ((hP₁ j).1 hnone).2
          have hk := Module.action_sim mode S[j].1 (children j) (hleaf j) m v₁ (R j) (L j)
            (ℓ₁ j) ℓj hnw hact
          refine ⟨updateAt αk₁ j (some ((children j).applyLog O (R j) ((L j).append ℓj))), ?_, ?_⟩
          · simp only [eval, hk₁, hnone, applyLog, hk]
          · intro k
            by_cases hkj : k = j
            · subst hkj
              constructor
              · intro h0
                simp only [updateAt_same] at h0
                cases h0
              · intro s hs
                simp only [updateAt_same] at hs
                refine ⟨by simp, ?_⟩
                simp only [updateAt_same]
                exact (Option.some.inj hs).symm
            · simp only [updateAt_ne _ _ hkj, List.mem_cons, hkj, false_or]
              exact hP₁ k

/-- Every instance an action records in α received an action call that is
in the action's syntax (`Action.actionCalls`), for any invokers. This is
what lets well-formedness, a statement about syntax, bound what a rule
writes. -/
theorem cycleEval_alpha (mode : Mode) (inv : (j : Fin S.length) → Invoker O (children j))
    (R : ChildState O children) (L : ChildLog children) {Γ : Ctx} {τ : Ty} (a : Action S Γ τ) :
    ∀ (ρ : Env Γ) (ℓ : ChildLog children) (α : List (Fin S.length)) (β : Called S) (v : τ.denote)
      (ℓ' : ChildLog children) (α' : List (Fin S.length)) (β' : Called S),
      cycleEval mode inv R L a ρ ℓ α β = .ok (v, ℓ', α', β') →
      ∀ j ∈ α', j ∈ α ∨ ∃ mm : Fin S[j].2.actions.length, (j, mm.val) ∈ a.actionCalls := by
  induction a with
  | const v₀ =>
    intro ρ ℓ α β v ℓ' α' β' h j hj
    simp only [cycleEval] at h
    cases h
    exact .inl hj
  | var x =>
    intro ρ ℓ α β v ℓ' α' β' h j hj
    simp only [cycleEval] at h
    cases h
    exact .inl hj
  | abort =>
    intro ρ ℓ α β v ℓ' α' β' h
    simp only [cycleEval] at h
    cases h
  | let_ x e body ihe ihb =>
    intro ρ ℓ α β v ℓ' α' β' h j hj
    simp only [cycleEval] at h
    split at h
    · cases h
    · rename_i v₁ ℓ₁ α₁ β₁ he
      rcases ihb _ _ _ _ _ _ _ _ h j hj with h1 | ⟨mm, hmm⟩
      · rcases ihe _ _ _ _ _ _ _ _ he j h1 with h2 | ⟨mm, hmm⟩
        · exact .inl h2
        · exact .inr ⟨mm, by simp [Action.actionCalls, hmm]⟩
      · exact .inr ⟨mm, by simp [Action.actionCalls, hmm]⟩
  | seq a b iha ihb =>
    intro ρ ℓ α β v ℓ' α' β' h j hj
    simp only [cycleEval] at h
    split at h
    · cases h
    · rename_i v₁ ℓ₁ α₁ β₁ he
      rcases ihb _ _ _ _ _ _ _ _ h j hj with h1 | ⟨mm, hmm⟩
      · rcases iha _ _ _ _ _ _ _ _ he j h1 with h2 | ⟨mm, hmm⟩
        · exact .inl h2
        · exact .inr ⟨mm, by simp [Action.actionCalls, hmm]⟩
      · exact .inr ⟨mm, by simp [Action.actionCalls, hmm]⟩
  | ite c t e ihc iht ihe =>
    intro ρ ℓ α β v ℓ' α' β' h j hj
    simp only [cycleEval] at h
    split at h
    · cases h
    · rename_i v₁ ℓ₁ α₁ β₁ hc
      by_cases hv : v₁ = 1#1
      · simp only [hv, ↓reduceIte] at h
        rcases iht _ _ _ _ _ _ _ _ h j hj with h1 | ⟨mm, hmm⟩
        · rcases ihc _ _ _ _ _ _ _ _ hc j h1 with h2 | ⟨mm, hmm⟩
          · exact .inl h2
          · exact .inr ⟨mm, by simp [Action.actionCalls, hmm]⟩
        · exact .inr ⟨mm, by simp [Action.actionCalls, hmm]⟩
      · simp only [hv, ↓reduceIte] at h
        rcases ihe _ _ _ _ _ _ _ _ h j hj with h1 | ⟨mm, hmm⟩
        · rcases ihc _ _ _ _ _ _ _ _ hc j h1 with h2 | ⟨mm, hmm⟩
          · exact .inl h2
          · exact .inr ⟨mm, by simp [Action.actionCalls, hmm]⟩
        · exact .inr ⟨mm, by simp [Action.actionCalls, hmm]⟩
  | unop op a iha =>
    intro ρ ℓ α β v ℓ' α' β' h j hj
    simp only [cycleEval] at h
    split at h
    · cases h
    · rename_i v₁ ℓ₁ α₁ β₁ he
      cases h
      exact iha _ _ _ _ _ _ _ _ he j hj
  | binop op a b iha ihb =>
    intro ρ ℓ α β v ℓ' α' β' h j hj
    simp only [cycleEval] at h
    split at h
    · cases h
    · rename_i v₁ ℓ₁ α₁ β₁ he
      split at h
      · cases h
      · rename_i v₂ ℓ₂ α₂ β₂ he₂
        cases h
        rcases ihb _ _ _ _ _ _ _ _ he₂ j hj with h1 | ⟨mm, hmm⟩
        · rcases iha _ _ _ _ _ _ _ _ he j h1 with h2 | ⟨mm, hmm⟩
          · exact .inl h2
          · exact .inr ⟨mm, by simp [Action.actionCalls, hmm]⟩
        · exact .inr ⟨mm, by simp [Action.actionCalls, hmm]⟩
  | callValue i m arg ih =>
    intro ρ ℓ α β v ℓ' α' β' h j hj
    simp only [cycleEval] at h
    split at h
    · cases h
    · rename_i v₁ ℓ₁ α₁ β₁ he
      split at h
      · cases h
      · split at h
        · cases h
        · cases h
          rcases ih _ _ _ _ _ _ _ _ he j hj with h1 | ⟨mm, hmm⟩
          · exact .inl h1
          · exact .inr ⟨mm, by simp [Action.actionCalls, hmm]⟩
  | callAction i m arg ih =>
    intro ρ ℓ α β v ℓ' α' β' h j hj
    simp only [cycleEval] at h
    split at h
    · cases h
    · rename_i v₁ ℓ₁ α₁ β₁ he
      split at h
      · cases h
      · split at h
        · cases h
        · cases h
          rcases List.mem_cons.mp hj with rfl | hj
          · exact .inr ⟨m, by simp [Action.actionCalls]⟩
          · rcases ih _ _ _ _ _ _ _ _ he j hj with h1 | ⟨mm, hmm⟩
            · exact .inl h1
            · exact .inr ⟨mm, by simp [Action.actionCalls, hmm]⟩

/-- A rule of a flat module that succeeds in the cycle semantics fires in
the kernel, from the state the earlier rules of the cycle left, and leaves
the state their logs and its own give. It writes only instances it calls
an action method of in its syntax. -/
theorem runRule_sim (mode : Mode) (hleaf : ∀ j, (children j).isRegOrMem)
    (R : ChildState O children) (L : ChildLog children) (r : Rule S) {u : Ty.unit.denote}
    {ℓ : ChildLog children} {α : List (Fin S.length)} {β : Called S}
    (h : cycleEval mode (fun j => (children j).invoker mode O S[j].1) R L r.body .nil
      ChildLog.empty [] [] = .ok (u, ℓ, α, β)) :
    runRule mode (fun j => (children j).denot mode O) r (applyLog O R L) =
        .ok (applyLog O R (L.append ℓ)) ∧
      ∀ j, (children j).NoWrites (ℓ j) ∨
        ∃ mm : Fin S[j].2.actions.length, (j, mm.val) ∈ r.body.actionCalls := by
  obtain ⟨αk, hk, hP⟩ := cycleEval_sim mode hleaf R L r.body .nil ChildLog.empty [] []
    (fun _ => none) u ℓ α β (pending_empty mode R L) h
  have hα := cycleEval_alpha mode _ R L r.body .nil ChildLog.empty [] [] u ℓ α β h
  refine ⟨?_, ?_⟩
  · simp only [runRule, hk]
    congr 1
    funext j
    simp only [commit, applyLog, ChildLog.append]
    cases hj : αk j with
    | none =>
      exact (Module.applyLog_append_noWrites _ (hleaf j) _ _ ((hP j).1 hj).2).symm
    | some s => exact ((hP j).2 s hj).2
  · intro j
    cases hj : αk j with
    | none => exact .inl ((hP j).1 hj).2
    | some s =>
      rcases hα j ((hP j).2 s hj).1 with h0 | h1
      · cases h0
      · exact .inr h1

/-- A call of an action method of a flat module that succeeds in the cycle
semantics succeeds in the kernel from the state the earlier rules of the
cycle left, as a rule does (`runRule_sim`). -/
theorem runAction_sim (mode : Mode) (body : Body S) (hleaf : ∀ j, (children j).isRegOrMem)
    (R : ChildState O children) (L : ChildLog children) (m : Fin body.iface.actions.length)
    (arg : body.iface.actions[m].arg.denote) {ℓ : ChildLog children}
    (h : body.cycleAction mode (fun j => (children j).invoker mode O S[j].1) m arg R L
      ChildLog.empty = .ok ℓ) :
    body.runAction mode (fun j => (children j).denot mode O) m (applyLog O R L) arg =
        .ok (applyLog O R (L.append ℓ)) ∧
      ∀ j, (children j).NoWrites (ℓ j) ∨
        ∃ mm : Fin S[j].2.actions.length, (j, mm.val) ∈ (body.actions m).actionCalls := by
  simp only [cycleAction] at h
  split at h
  · cases h
  · rename_i u ℓ₁ α₁ β₁ he
    cases h
    obtain ⟨αk, hk, hP⟩ := cycleEval_sim mode hleaf R L (body.actions m) _ ChildLog.empty [] []
      (fun _ => none) _ _ _ _ (pending_empty mode R L) he
    have hα := cycleEval_alpha mode _ R L (body.actions m) _ ChildLog.empty [] [] _ _ _ _ he
    refine ⟨?_, ?_⟩
    · simp only [runAction, hk]
      congr 1
      funext j
      simp only [commit, applyLog, ChildLog.append]
      cases hj : αk j with
      | none =>
        exact (Module.applyLog_append_noWrites _ (hleaf j) _ _ ((hP j).1 hj).2).symm
      | some s => exact ((hP j).2 s hj).2
    · intro j
      cases hj : αk j with
      | none => exact .inl ((hP j).1 hj).2
      | some s =>
        rcases hα j ((hP j).2 s hj).1 with h0 | h1
        · cases h0
        · exact .inr h1

/-- A call of a value method of a flat module that succeeds in the cycle
semantics returns the same in the kernel, from the state the earlier rules
of the cycle left, and records no write. -/
theorem runValue_sim (mode : Mode) (body : Body S) (hleaf : ∀ j, (children j).isRegOrMem)
    (R : ChildState O children) (L : ChildLog children) (m : Fin body.iface.values.length)
    (arg : body.iface.values[m].arg.denote) {ℓ : ChildLog children}
    {x : body.iface.values[m].ret.denote}
    (h : body.cycleValue mode (fun j => (children j).invoker mode O S[j].1) m arg R L
      ChildLog.empty = .ok (ℓ, x)) :
    body.runValue mode (fun j => (children j).denot mode O) m (applyLog O R L) arg = .ok x ∧
      ∀ j, (children j).NoWrites (ℓ j) := by
  simp only [cycleValue] at h
  split at h
  · cases h
  · rename_i v ℓ₁ α₁ β₁ he
    split at h
    · cases h
    · rename_i hfirst
      cases h
      obtain ⟨αk, hk, hP⟩ := cycleEval_sim mode hleaf R L (body.values m) _ ChildLog.empty [] []
        (fun _ => none) _ _ _ _ (pending_empty mode R L) he
      have hα : ∀ j, j ∉ α₁ := by
        intro j hj
        have := List.find?_eq_none.mp hfirst j (List.mem_finRange j)
        simp [hj] at this
      have hnone : ∀ j, αk j = none := by
        intro j
        cases hj : αk j with
        | none => rfl
        | some s => exact absurd ((hP j).2 s hj).1 (hα j)
      refine ⟨?_, fun j => ((hP j).1 (hnone j)).2⟩
      have hw : firstWritten αk = none :=
        List.find?_eq_none.mpr fun j _ => by simp [hnone j]
      simp only [runValue, hk, hw]

end Body

namespace Design

namespace Replays

variable {mode : Mode} {O : Oracle} {D : Design}

theorem append {xs ys : List (TickStep D.iface)} {s s' s'' : D.State O}
    (h₁ : Replays mode O D xs s s') (h₂ : Replays mode O D ys s' s'') :
    Replays mode O D (xs ++ ys) s s'' := by
  induction h₁ with
  | nil => exact h₂
  | fire hf _ ih => exact .fire hf (ih h₂)
  | action ha _ ih => exact .action ha (ih h₂)
  | value hv _ ih => exact .value hv (ih h₂)
  | reset _ ih => exact .reset (ih h₂)

/-- The events of a replayed run run in the kernel. -/
theorem run {steps : List (TickStep D.iface)} {s s' : D.State O}
    (h : Replays mode O D steps s s') : D.run mode O (steps.filterMap D.stepEvent) s = .ok s' := by
  induction h with
  | nil => rfl
  | fire hf _ ih => simp only [List.filterMap_cons, stepEvent, Design.run, Design.step, hf, ih]
  | action ha _ ih => simp only [List.filterMap_cons, stepEvent, Design.run, Design.step, ha, ih]
  | value _ _ ih => simpa only [List.filterMap_cons, stepEvent] using ih
  | reset _ ih => simp only [List.filterMap_cons, stepEvent, Design.run, Design.step, ih]

/-- Asserting resets one after the other. -/
theorem resets (rss : List String) (s : D.State O) :
    Replays mode O D (rss.map .reset) s (rss.foldl (fun s rs => D.reset O rs s) s) := by
  induction rss generalizing s with
  | nil => exact .nil s
  | cons rs rss ih => exact .reset (ih _)

/-- An output read in a replayed run returns what the step says, in the
state that the events before it reach in the kernel. -/
theorem value_of {pre post : List (TickStep D.iface)} {m : Fin D.iface.values.length}
    {arg : D.iface.values[m].arg.denote} {ret : D.iface.values[m].ret.denote}
    {s s'' : D.State O} (h : Replays mode O D (pre ++ .value m arg ret :: post) s s'') :
    ∃ s', D.run mode O (pre.filterMap D.stepEvent) s = .ok s' ∧
      D.callValue mode O m arg s' = .ok ret := by
  induction pre generalizing s with
  | nil =>
    cases h with
    | value hv _ => exact ⟨s, rfl, hv⟩
  | cons x pre ih =>
    cases h with
    | fire hf h =>
      obtain ⟨s', hr, hv⟩ := ih h
      exact ⟨s', by simp only [List.filterMap_cons, stepEvent, Design.run, Design.step, hf, hr], hv⟩
    | action ha h =>
      obtain ⟨s', hr, hv⟩ := ih h
      exact ⟨s', by simp only [List.filterMap_cons, stepEvent, Design.run, Design.step, ha, hr], hv⟩
    | value _ h =>
      obtain ⟨s', hr, hv⟩ := ih h
      exact ⟨s', by simpa only [List.filterMap_cons, stepEvent] using hr, hv⟩
    | reset h =>
      obtain ⟨s', hr, hv⟩ := ih h
      exact ⟨s', by simp only [List.filterMap_cons, stepEvent, Design.run, Design.step, hr], hv⟩

end Replays

end Design

/-! ## The steps of a tick -/

/-- Replacing a value by itself changes nothing. -/
theorem updateAt_self {n : Nat} {β : Fin n → Sort _} (f : (k : Fin n) → β k) (j : Fin n) :
    updateAt f j (f j) = f := by
  funext k
  by_cases h : k = j
  · subst h; exact updateAt_same f k (f k)
  · exact updateAt_ne f (f j) h

namespace Body

variable {S : Scope} {O : Oracle} {children : (j : Fin S.length) → Module S[j].2}

/-- When running a child's schedule leaves its log alone, as for a
register or a memory, an item of the schedule leaves the cycle's log as
`stepItem` says. -/
theorem runItem_fst (mode : Mode) (body : Body S)
    (inv : (j : Fin S.length) → Invoker O (children j))
    (sub : (j : Fin S.length) → (children j).State O → (children j).Log → (children j).Log × Fired)
    (hsub : ∀ j Rj Lj, (sub j Rj Lj).1 = Lj) (env : Option (TickEnv body.iface))
    (path : List String) (R : ChildState O children)
    (item : SchedItem S body.iface body.rules.length)
    (acc : ChildLog children × TickOut body.iface × Fired) :
    (body.runItem mode inv sub env path R item acc).1 =
      (body.stepItem mode inv env R item acc.1).2 := by
  obtain ⟨L, out, fired⟩ := acc
  cases item with
  | rule i =>
    simp only [runItem, stepItem]
    split <;> rename_i h <;> simp only [h]
  | inst j =>
    simp only [runItem, stepItem]
    have := hsub j (R j) (L j)
    revert this
    rcases sub j (R j) (L j) with ⟨Lj, fj⟩
    rintro rfl
    exact updateAt_self L j
  | value m =>
    cases env with
    | none => rfl
    | some e =>
      simp only [runItem, stepItem]
      split <;> rename_i h <;> simp only [h]
  | action m =>
    cases env with
    | none => rfl
    | some e =>
      simp only [runItem, stepItem]
      cases e.actions m with
      | none => rfl
      | some v =>
        simp only
        split <;> rename_i h <;> simp only [h]

/-- The cycle's log after a schedule, when running children's schedules
leaves their logs alone, is `stepSchedule`'s. -/
theorem foldl_runItem_fst (mode : Mode) (body : Body S)
    (inv : (j : Fin S.length) → Invoker O (children j))
    (sub : (j : Fin S.length) → (children j).State O → (children j).Log → (children j).Log × Fired)
    (hsub : ∀ j Rj Lj, (sub j Rj Lj).1 = Lj) (env : Option (TickEnv body.iface))
    (path : List String) (R : ChildState O children) :
    ∀ (items : List (SchedItem S body.iface body.rules.length))
      (acc : ChildLog children × TickOut body.iface × Fired),
      (items.foldl (fun acc item => body.runItem mode inv sub env path R item acc) acc).1 =
        (body.stepSchedule mode inv env R items acc.1).2
  | [], _ => rfl
  | item :: items, acc => by
    simp only [List.foldl_cons, stepSchedule]
    rw [foldl_runItem_fst mode body inv sub hsub env path R items, runItem_fst mode body inv sub
      hsub env path R item acc]

/-- An item of a top module's schedule keeps `OutOK`, when running a
child's schedule does nothing. -/
theorem runItem_out (mode : Mode) (body : Body S)
    (inv : (j : Fin S.length) → Invoker O (children j))
    (sub : (j : Fin S.length) → (children j).State O → (children j).Log → (children j).Log × Fired)
    (hsub : ∀ j Rj Lj, sub j Rj Lj = (Lj, Fired.empty)) (env : TickEnv body.iface)
    (R : ChildState O children) (item : SchedItem S body.iface body.rules.length)
    (acc : ChildLog children × TickOut body.iface × Fired) (steps : List (TickStep body.iface))
    (h : OutOK env acc steps) :
    OutOK env (body.runItem mode inv sub (some env) [] R item acc)
      (steps ++ (body.stepItem mode inv (some env) R item acc.1).1) := by
  obtain ⟨L, out, fired⟩ := acc
  obtain ⟨hf, hv, ha⟩ := h
  dsimp only at hf hv ha
  cases item with
  | rule i =>
    rcases h' : cycleEval mode inv R L body.rules[i].body .nil ChildLog.empty [] [] with
      f | ⟨u, ℓ, α, β⟩
    · simp only [runItem, stepItem, h', List.append_nil]
      exact ⟨hf, hv, ha⟩
    · simp only [runItem, stepItem, h']
      refine ⟨?_, fun m v hm => List.mem_append_left _ (hv m v hm),
        fun m hm => (ha m hm).imp fun _ h => ⟨h.1, List.mem_append_left _ h.2⟩⟩
      simp [Fired.fire, hf, TickStep.rule?, String.intercalate_singleton]
  | inst j =>
    simp only [runItem, stepItem, hsub, List.append_nil]
    exact ⟨(List.append_nil _).trans hf, hv, ha⟩
  | value m' =>
    rcases h' : body.cycleValue mode inv m' (env.values m') R L ChildLog.empty with f | ⟨ℓ, r⟩
    · simp only [runItem, stepItem, h', List.append_nil]
      refine ⟨hf, fun m v hm => ?_, ha⟩
      by_cases hmm : m = m'
      · subst hmm; simp at hm
      · exact hv m v (by simpa [updateAt_ne _ _ hmm] using hm)
    · simp only [runItem, stepItem, h']
      refine ⟨?_, fun m v hm => ?_,
        fun m hm => (ha m hm).imp fun _ h => ⟨h.1, List.mem_append_left _ h.2⟩⟩
      · simp only [List.filterMap_append]
        exact hf.trans (List.append_nil _).symm
      by_cases hmm : m = m'
      · subst hmm
        simp only [updateAt_same, Option.some.injEq, Except.ok.injEq] at hm
        subst hm
        simp
      · exact List.mem_append_left _ (hv m v (by simpa [updateAt_ne _ _ hmm] using hm))
  | action m' =>
    rcases hav : env.actions m' with _ | v'
    · simp only [runItem, stepItem, hav, List.append_nil]
      exact ⟨hf, hv, ha⟩
    · rcases h' : body.cycleAction mode inv m' v' R L ChildLog.empty with f | ℓ
      · simp only [runItem, stepItem, hav, h', List.append_nil]
        refine ⟨hf, hv, fun m hm => ?_⟩
        by_cases hmm : m = m'
        · subst hmm; simp at hm
        · exact ha m (by simpa [updateAt_ne _ _ hmm] using hm)
      · simp only [runItem, stepItem, hav, h']
        refine ⟨?_, fun m v hm => List.mem_append_left _ (hv m v hm), fun m hm => ?_⟩
        · simp only [List.filterMap_append]
          exact hf.trans (List.append_nil _).symm
        by_cases hmm : m = m'
        · subst hmm
          exact ⟨v', hav, by simp⟩
        · exact (ha m (by simpa [updateAt_ne _ _ hmm] using hm)).imp
            fun _ h => ⟨h.1, List.mem_append_left _ h.2⟩

/-- A top module's schedule keeps `OutOK` (`runItem_out`). -/
theorem foldl_runItem_out (mode : Mode) (body : Body S)
    (inv : (j : Fin S.length) → Invoker O (children j))
    (sub : (j : Fin S.length) → (children j).State O → (children j).Log → (children j).Log × Fired)
    (hsub : ∀ j Rj Lj, sub j Rj Lj = (Lj, Fired.empty)) (env : TickEnv body.iface)
    (R : ChildState O children) :
    ∀ (items : List (SchedItem S body.iface body.rules.length))
      (acc : ChildLog children × TickOut body.iface × Fired) (steps : List (TickStep body.iface)),
      OutOK env acc steps →
      OutOK env
        (items.foldl (fun acc item => body.runItem mode inv sub (some env) [] R item acc) acc)
        (steps ++ (body.stepSchedule mode inv (some env) R items acc.1).1)
  | [], _, steps, h => by simpa [stepSchedule] using h
  | item :: items, acc, steps, h => by
    have h₁ := runItem_out mode body inv sub hsub env R item acc steps h
    have h₂ := foldl_runItem_out mode body inv sub hsub env R items _ _ h₁
    rw [runItem_fst mode body inv sub (fun j Rj Lj => by rw [hsub]) (some env) [] R item acc,
      List.append_assoc] at h₂
    simpa only [List.foldl_cons, stepSchedule] using h₂

/-- The cycle's log after a flat module's schedule is `stepSchedule`'s. -/
theorem runSchedule_fst (mode : Mode) (c : String) (body : Body S)
    (hleaf : ∀ j, (children j).isRegOrMem) (env : Option (TickEnv body.iface)) (path : List String)
    (R : ChildState O children) (L : ChildLog children) :
    ((Module.node body children).runSchedule mode O c env path R L).1 =
      (body.stepSchedule mode (fun j => (children j).invoker mode O S[j].1) env R
        (body.schedule c) L).2 := by
  simp only [Module.runSchedule]
  exact foldl_runItem_fst mode body _ _
    (fun j Rj Lj => by rw [Module.runSchedule_leaf mode c (children j) (hleaf j)]) env path R _ _

/-- One item of a flat module's schedule, as `stepItem` runs it, replays
in the kernel from the state the earlier items left, provided its rules
and its input write only on clock `c`; afterwards, every child still
either has no write or is on `c`. -/
theorem stepItem_sim (mode : Mode) (dname : String) (clocks : List String)
    (rdecls : List ResetDecl) (body : Body S) (hleaf : ∀ j, (children j).isRegOrMem)
    (hfire : ∀ (i : Fin body.rules.length) (s : (Module.node body children).State O),
      Design.fire mode O ⟨dname, clocks, rdecls, body.iface, .node body children⟩
        body.rules[i].name s = runRule mode (fun j => (children j).denot mode O) body.rules[i] s)
    (c : String) (env : Option (TickEnv body.iface)) (R : ChildState O children)
    (item : SchedItem S body.iface body.rules.length) (L : ChildLog children)
    (hr : ∀ i, item = .rule i → ActsOn c body.rules[i].body)
    (ha : ∀ m, item = .action m → ActsOn c (body.actions m)) (hL : ClockOK c L) :
    Design.Replays mode O ⟨dname, clocks, rdecls, body.iface, .node body children⟩
        (body.stepItem mode (fun j => (children j).invoker mode O S[j].1) env R item L).1
        (applyLog O R L)
        (applyLog O R (body.stepItem mode (fun j => (children j).invoker mode O S[j].1) env R
          item L).2) ∧
      ClockOK c
        (body.stepItem mode (fun j => (children j).invoker mode O S[j].1) env R item L).2 := by
  cases item with
  | rule i =>
    rcases h : cycleEval mode (fun j => (children j).invoker mode O S[j].1) R L body.rules[i].body
      .nil ChildLog.empty [] [] with f | ⟨u, ℓ, α, β⟩
    · simp only [stepItem, h]
      exact ⟨.nil _, hL⟩
    · simp only [stepItem, h]
      obtain ⟨hrun, hw⟩ := runRule_sim mode hleaf R L body.rules[i] h
      refine ⟨.fire ((hfire i _).trans hrun) (.nil _), fun j => ?_⟩
      rcases hL j with h1 | h1
      · rcases hw j with h2 | ⟨mm, hmm⟩
        · exact .inl (Module.noWrites_append _ (hleaf j) h1 h2)
        · exact .inr ⟨mm, hr i rfl j mm hmm⟩
      · exact .inr h1
  | inst j =>
    exact ⟨.nil _, hL⟩
  | value m =>
    cases env with
    | none => exact ⟨.nil _, hL⟩
    | some e =>
      rcases h : body.cycleValue mode (fun j => (children j).invoker mode O S[j].1) m (e.values m)
        R L ChildLog.empty with f | ⟨ℓ, x⟩
      · simp only [stepItem, h]
        exact ⟨.nil _, hL⟩
      · simp only [stepItem, h]
        obtain ⟨hrun, hw⟩ := runValue_sim mode body hleaf R L m (e.values m) h
        have happ : applyLog O R (L.append ℓ) = applyLog O R L :=
          funext fun j => Module.applyLog_append_noWrites _ (hleaf j) _ _ (hw j)
        rw [happ]
        refine ⟨.value hrun (.nil _), fun j => ?_⟩
        rcases hL j with h1 | h1
        · exact .inl (Module.noWrites_append _ (hleaf j) h1 (hw j))
        · exact .inr h1
  | action m =>
    cases env with
    | none => exact ⟨.nil _, hL⟩
    | some e =>
      rcases hv : e.actions m with _ | v
      · simp only [stepItem, hv]
        exact ⟨.nil _, hL⟩
      · rcases h : body.cycleAction mode (fun j => (children j).invoker mode O S[j].1) m v R L
          ChildLog.empty with f | ℓ
        · simp only [stepItem, hv, h]
          exact ⟨.nil _, hL⟩
        · simp only [stepItem, hv, h]
          obtain ⟨hrun, hw⟩ := runAction_sim mode body hleaf R L m v h
          refine ⟨.action hrun (.nil _), fun j => ?_⟩
          rcases hL j with h1 | h1
          · rcases hw j with h2 | ⟨mm, hmm⟩
            · exact .inl (Module.noWrites_append _ (hleaf j) h1 h2)
            · exact .inr ⟨mm, ha m rfl j mm hmm⟩
          · exact .inr h1

/-- A flat module's schedule, as `stepSchedule` runs it, replays in the
kernel item by item (`stepItem_sim`). -/
theorem stepSchedule_sim (mode : Mode) (dname : String) (clocks : List String)
    (rdecls : List ResetDecl) (body : Body S) (hleaf : ∀ j, (children j).isRegOrMem)
    (hfire : ∀ (i : Fin body.rules.length) (s : (Module.node body children).State O),
      Design.fire mode O ⟨dname, clocks, rdecls, body.iface, .node body children⟩
        body.rules[i].name s = runRule mode (fun j => (children j).denot mode O) body.rules[i] s)
    (c : String) (env : Option (TickEnv body.iface)) (R : ChildState O children) :
    ∀ (items : List (SchedItem S body.iface body.rules.length)) (L : ChildLog children),
      (∀ i, .rule i ∈ items → ActsOn c body.rules[i].body) →
      (∀ m, .action m ∈ items → ActsOn c (body.actions m)) → ClockOK c L →
      Design.Replays mode O ⟨dname, clocks, rdecls, body.iface, .node body children⟩
          (body.stepSchedule mode (fun j => (children j).invoker mode O S[j].1) env R items L).1
          (applyLog O R L)
          (applyLog O R (body.stepSchedule mode (fun j => (children j).invoker mode O S[j].1) env R
            items L).2) ∧
        ClockOK c
          (body.stepSchedule mode (fun j => (children j).invoker mode O S[j].1) env R items L).2
  | [], L, _, _, hL => ⟨.nil _, hL⟩
  | item :: items, L, hr, ha, hL => by
    obtain ⟨h₁, hL₁⟩ := stepItem_sim mode dname clocks rdecls body hleaf hfire c env R item L
      (fun i h => hr i (h ▸ List.mem_cons_self)) (fun m h => ha m (h ▸ List.mem_cons_self)) hL
    obtain ⟨h₂, hL₂⟩ := stepSchedule_sim mode dname clocks rdecls body hleaf hfire c env R items _
      (fun i h => hr i (List.mem_cons_of_mem _ h)) (fun m h => ha m (List.mem_cons_of_mem _ h))
      hL₁
    exact ⟨h₁.append h₂, hL₂⟩

end Body

/-! ## Commit and resets -/

namespace Module

variable {O : Oracle}

theorem reset_reg (r : Reg) (rs : String) (s : (reg r).State O) :
    (reg r).reset O rs s = if r.reset = some rs then r.init else s := rfl

/-- Resets one after the other on a register: `init` if any of them is the
register's reset. -/
theorem foldl_reset_reg (r : Reg) (rss : List String) (s : (reg r).State O) :
    rss.foldl (fun s rs => (reg r).reset O rs s) s =
      match r.reset with
      | some rs => if rs ∈ rss then r.init else s
      | none => s := by
  induction rss generalizing s with
  | nil => cases r.reset <;> rfl
  | cons x rss ih =>
    simp only [List.foldl_cons]
    rw [ih, reset_reg]
    rcases hr : r.reset with _ | rs
    · simp
    · by_cases h₁ : rs ∈ rss
      · simp [h₁] <;> rfl
      · by_cases h₂ : rs = x
        · subst h₂; simp [h₁] <;> rfl
        · simp [h₁, h₂]

/-- Resets do nothing to a memory. -/
theorem foldl_reset_mem (m : Mem) (rss : List String) (s : (mem m).State O) :
    rss.foldl (fun s rs => (mem m).reset O rs s) s = s := by
  induction rss generalizing s with
  | nil => rfl
  | cons x rss ih => exact ih s

/-- The commit of a leaf that is well formed, where every asserted reset
that the design declares is on the tick's clock and the log writes only
leaves on that clock: the writes of the log applied (`applyLog`), then the
asserted resets one after the other, as the kernel's events do. -/
theorem commit_leaf (D : Design) {c : String} {resets : String → Bool}
    (hres : ∀ d ∈ D.resets, resets d.name = true → d.clock = c)
    {I : Interface} (M : Module I) (hM : M.isRegOrMem) (path : List String) (name : String)
    (hp : M.leafProblems D path name = []) (R : M.State O) (L : M.Log)
    (hw : M.NoWrites L ∨ ∃ mm : Fin I.actions.length, I.actions[mm].clock = c) :
    M.commit O c resets R L =
      (D.assertedResets resets).foldl (fun s rs => M.reset O rs s) (M.applyLog O R L) := by
  cases M <;> simp [isRegOrMem] at hM
  case reg r =>
    rw [foldl_reset_reg]
    have hw' : r.clock = c ∨ (reg r).NoWrites L := by
      rcases hw with h | ⟨mm, hmm⟩
      · exact .inr h
      · left
        rcases mm with ⟨_ | _ | k, hk⟩
        · exact hmm
        · exact hmm
        · exfalso; simp [Reg.iface] at hk; omega
    have hdecl : ∀ rs, r.reset = some rs → ∃ d ∈ D.resets, d.name = rs ∧ d.clock = r.clock := by
      intro rs hrs
      simp only [leafProblems, Problems.reg, hrs, List.append_eq_nil_iff] at hp
      obtain ⟨_, hp⟩ := hp
      split at hp
      · cases hp
      · rename_i decl hfind
        split at hp
        · rename_i hcl
          exact ⟨decl, List.mem_of_find?_eq_some hfind, by simpa using List.find?_some hfind, hcl⟩
        · cases hp
    have hmem : ∀ rs, rs ∈ D.assertedResets resets ↔
        ∃ d ∈ D.resets, resets d.name = true ∧ d.name = rs := by
      intro rs
      simp [Design.assertedResets, and_assoc]
    by_cases hrc : r.clock = c
    · simp only [commit, commitReg, hrc, ↓reduceIte]
      rcases hr : r.reset with _ | rs
      · rfl
      · obtain ⟨d, hd, hdn, -⟩ := hdecl rs hr
        have : resets rs = true ↔ rs ∈ D.assertedResets resets := by
          rw [hmem]
          constructor
          · intro h; exact ⟨d, hd, hdn ▸ h, hdn⟩
          · rintro ⟨d', -, h, rfl⟩; exact h
        by_cases hrs : resets rs = true
        · simp [hrs, this.mp hrs] <;> rfl
        · have h' : rs ∉ D.assertedResets resets := fun h => hrs (this.mpr h)
          simp [hrs, h']
          rfl
    · have hnw : (reg r).NoWrites L := hw'.resolve_left hrc
      simp only [commit, commitReg, hrc, ↓reduceIte]
      rw [applyLog_noWrites (reg r) rfl R hnw]
      rcases hr : r.reset with _ | rs
      · rfl
      · have h' : rs ∉ D.assertedResets resets := by
          rw [hmem]
          rintro ⟨d', -, hd', rfl⟩
          obtain ⟨d, hd, hdn, hdc⟩ := hdecl _ hr
          exact hrc (hdc ▸ hres d hd (hdn ▸ hd'))
        simp [h']
  case mem m =>
    rw [foldl_reset_mem]
    simp only [commit, commitMem]
    by_cases hmc : m.clock = c
    · simp only [hmc, ↓reduceIte]
      rfl
    · simp only [hmc, ↓reduceIte]
      have hnw : (mem m).NoWrites L := by
        rcases hw with h | ⟨mm, hmm⟩
        · exact h
        · exfalso
          rcases mm with ⟨_ | _ | k, hk⟩
          · exact hmc hmm
          · exact hmc hmm
          · simp [Mem.iface] at hk; omega
      exact (applyLog_noWrites (mem m) rfl R hnw).symm

end Module

/-! ## What well-formedness gives -/

namespace Body

variable {S : Scope}

/-- No `actionOnOtherClock` problem: every action call is on the clock. -/
theorem actsOn_of_actionClocks {Γ : Ctx} {τ : Ty} {path : List String} {caller clock : String}
    {a : Action S Γ τ} (h : Problems.actionClocks path caller clock a = []) : ActsOn clock a := by
  intro j mm hmem
  have h' := List.flatMap_eq_nil_iff.mp h (j, mm.val) (List.mem_eraseDups.mpr hmem)
  simp only [List.getElem?_eq_getElem mm.isLt] at h'
  split at h'
  · assumption
  · cases h'

/-- No schedule problem on `c`: a rule in `c`'s schedule is on `c`. -/
theorem rule_clock {children : (j : Fin S.length) → Module S[j].2} {body : Body S} {c : String}
    (h : Problems.schedule [] body children c = []) (i : Fin body.rules.length)
    (hi : .rule i ∈ body.schedule c) : body.rules[i].clock = c := by
  simp only [Problems.schedule, List.append_eq_nil_iff, List.flatMap_eq_nil_iff] at h
  have h' := h.1.1.1 i (List.mem_finRange i)
  by_cases hne : body.rules[i].clock = c
  · exact hne
  · exfalso
    simp only [hne, ↓reduceIte] at h'
    split at h'
    · rename_i hzero
      have := List.countP_eq_zero.mp hzero _ hi
      simp at this
    · cases h'

/-- No schedule problem on `c`: an input in `c`'s schedule is on `c`. -/
theorem action_clock {children : (j : Fin S.length) → Module S[j].2} {body : Body S} {c : String}
    (h : Problems.schedule [] body children c = []) (m : Fin body.iface.actions.length)
    (hm : .action m ∈ body.schedule c) : body.iface.actions[m].clock = c := by
  simp only [Problems.schedule, List.append_eq_nil_iff, List.flatMap_eq_nil_iff] at h
  have h' := h.2 m (List.mem_finRange m)
  simp only [Problems.methodItems] at h'
  by_cases hne : body.iface.actions[m].clock = c
  · exact hne
  · exfalso
    split at h'
    · rename_i hzero
      have := List.countP_eq_zero.mp hzero _ hm
      simp at this
    · simp at h'

end Body

namespace Design

/-- What a well-formed design whose top module is a node guarantees on a
declared clock `c`: the rules and the inputs in `c`'s schedule make action
calls on `c` only, and every register's reset is declared on the
register's clock. -/
theorem wf_node {S : Scope} {dname : String} {clocks : List String} {rdecls : List ResetDecl}
    {body : Body S} {children : (j : Fin S.length) → Module S[j].2}
    (hwf : Design.WF ⟨dname, clocks, rdecls, body.iface, .node body children⟩) {c : String}
    (hc : c ∈ clocks) :
    (∀ i, .rule i ∈ body.schedule c → Body.ActsOn c body.rules[i].body) ∧
      (∀ m, .action m ∈ body.schedule c → Body.ActsOn c (body.actions m)) ∧
      ∀ j, (children j).leafProblems ⟨dname, clocks, rdecls, body.iface, .node body children⟩ []
        S[j].1 = [] := by
  simp only [WF, problems, Module.leafProblems, Module.problems, List.nil_append,
    List.append_eq_nil_iff, List.flatMap_eq_nil_iff] at hwf
  obtain ⟨⟨⟨⟨⟨⟨-, hleafP⟩, hruleP⟩, -⟩, hactP⟩, hschedP⟩, -⟩ := hwf
  have hsched := hschedP c (List.mem_eraseDups.mpr hc)
  refine ⟨fun i hi => ?_, fun m hm => ?_, fun j => hleafP j (List.mem_finRange j)⟩
  · have hr := hruleP body.rules[i] (List.getElem_mem _)
    simp only [Problems.rule, List.append_eq_nil_iff] at hr
    rw [← Body.rule_clock hsched i hi]
    exact Body.actsOn_of_actionClocks hr.1.2
  · have ha := hactP m (List.mem_finRange m)
    simp only [Problems.actionMethod, List.append_eq_nil_iff] at ha
    rw [← Body.action_clock hsched m hm]
    exact Body.actsOn_of_actionClocks ha.1

end Design

/-- Looking a rule up by name among rules with distinct names finds it. -/
theorem lookup_rules {S : Scope} {β : Type} (rules : List (Rule S)) (f : Rule S → β)
    (l : List (String × β)) (hnd : (rules.map (·.name)).Nodup) (i : Fin rules.length) :
    ((rules.map fun r => (r.name, f r)) ++ l).lookup rules[i].name = some (f rules[i]) := by
  induction rules with
  | nil => exact i.elim0
  | cons r rs ih =>
    rcases i with ⟨_ | k, hk⟩
    · simp
    · have hk' : k < rs.length := Nat.lt_of_succ_lt_succ hk
      simp only [List.map_cons, List.nodup_cons, List.mem_map, not_exists, not_and] at hnd
      have hb : (rs[k].name == r.name) = false := by
        simpa using fun h => hnd.1 rs[k] (List.getElem_mem _) h
      have e : (r :: rs)[(⟨k + 1, hk⟩ : Fin (r :: rs).length)] = rs[k] := rfl
      rw [e]
      simp only [List.map_cons, List.cons_append, List.lookup, hb]
      exact ih hnd.2 ⟨k, hk'⟩

/-! ## The theorem -/

namespace Design

/-- The state after a tick is the commit of the schedule's log. -/
theorem tick_fst (mode : Mode) (O : Oracle) (D : Design) (c : String) (env : TickEnv D.iface)
    (s : D.State O) (resets : String → Bool) :
    (D.tick mode O c env s resets).1 =
      D.top.commit O c resets s
        (D.top.runSchedule mode O c (some env) [] s (Module.Log.empty D.top)).1 :=
  rfl

/-- Resets one after the other on a design whose top module is a node act
on each child separately. -/
theorem foldl_reset_node {O : Oracle} {S : Scope} {dname : String} {clocks : List String}
    {rdecls : List ResetDecl} {body : Body S} {children : (j : Fin S.length) → Module S[j].2}
    (rss : List String) (s : (Module.node body children).State O) (j : Fin S.length) :
    (rss.foldl
      (fun s rs => Design.reset O ⟨dname, clocks, rdecls, body.iface, .node body children⟩ rs s)
      s) j = rss.foldl (fun x rs => (children j).reset O rs x) (s j) := by
  induction rss generalizing s with
  | nil => rfl
  | cons rs rss ih => exact ih _

/-- **One rule at a time** (Kôika, Theorem 1, in the strengthened form of
its Lemma 1), for a flat design: a node whose children are registers and
memories. A tick of a declared clock `c` is explained by the kernel: the
rules that fire in the tick, run one at a time in schedule order, with the
inputs the environment drives successfully at their places in the
schedule and then the resets asserted in the tick, succeed in the kernel
and reach the state the tick commits; and every output the environment
reads in the tick returns, in the kernel, what it returns in the tick, in
the state the events before it in the schedule reach (`Design.Replays`).

The hypotheses: the design is well formed (so the rules and inputs of
`c`'s schedule write only registers and memories on `c`, which are the
ones `c`'s tick commits), `c` is declared (its schedule is checked), the
rules have distinct names (kernel events name rules), and every declared
reset asserted in the tick is a reset of `c` (the tick resets only
registers on `c`, the kernel's `reset` every register with that reset).
Any mode: the modes differ only in the β check, which the two semantics
make alike.

Externs are excluded, and not only for simplicity: an extern's value
method reads the state the cycle started in, while in the kernel it reads
the state the earlier rules left, and nothing in the cycle semantics makes
a value call after an action call on the same extern in one cycle abort,
as Kôika's Read0 does for a register written earlier in the cycle. So the
theorem is false for stateful externs until the cycle semantics has that
conflict rule. -/
theorem oraat (mode : Mode) (O : Oracle) (D : Design) (hflat : D.top.flat) (hwf : D.WF)
    (hnames : (D.rules.map (·.2.1)).Nodup) {c : String} (hc : c ∈ D.clocks) {resets : String → Bool}
    (hres : ∀ d ∈ D.resets, resets d.name = true → d.clock = c) (env : TickEnv D.iface)
    (R : D.State O) :
    D.Replays mode O (D.tickSteps mode O c env R resets) R (D.tick mode O c env R resets).1 := by
  obtain ⟨dname, clocks, rdecls, I, top⟩ := D
  cases top with
  | reg r => simp [Module.flat] at hflat
  | mem m => simp [Module.flat] at hflat
  | extern e J => simp [Module.flat] at hflat
  | @node S body children =>
    have hleaf : ∀ j, (children j).isRegOrMem := by simpa [Module.flat] using hflat
    obtain ⟨hrule, haction, hleafP⟩ := wf_node hwf hc
    have hnd : (body.rules.map (·.name)).Nodup := by
      simp only [Design.rules, Module.rules, List.map_append, List.map_map] at hnames
      exact (List.nodup_append.mp hnames).1
    have hfire : ∀ (i : Fin body.rules.length) (s : (Module.node body children).State O),
        Design.fire mode O ⟨dname, clocks, rdecls, body.iface, .node body children⟩
          body.rules[i].name s = Body.runRule mode (fun j => (children j).denot mode O)
            body.rules[i] s := by
      intro i s
      have hl : (Design.denot mode O
            ⟨dname, clocks, rdecls, body.iface, .node body children⟩).rules.lookup
          body.rules[i].name =
            some (Body.runRule mode (fun j => (children j).denot mode O) body.rules[i]) :=
        lookup_rules body.rules (Body.runRule mode (fun j => (children j).denot mode O))
          (Body.liftedRules fun j => (children j).denot mode O) hnd i
      unfold Design.fire
      rw [hl]
    rw [tick_fst]
    erw [Body.runSchedule_fst mode c body hleaf]
    have hclk0 : Body.ClockOK c (Module.Log.empty (Module.node body children)) :=
      fun j => .inl (Module.noWrites_empty (children j))
    obtain ⟨hrep, hclk⟩ := Body.stepSchedule_sim mode dname clocks rdecls body hleaf hfire c
      (some env) R (body.schedule c) (Module.Log.empty (.node body children)) hrule haction hclk0
    have happ0 : Body.applyLog O R (Module.Log.empty (Module.node body children)) = R :=
      funext fun j => Module.applyLog_empty (children j) (hleaf j) (R j)
    rw [happ0] at hrep
    have hcommit : Module.commit O c resets (Module.node body children) R
        (body.stepSchedule mode (fun j => (children j).invoker mode O S[j].1) (some env) R
          (body.schedule c) (Module.Log.empty (.node body children))).2 =
        (Design.assertedResets ⟨dname, clocks, rdecls, body.iface, .node body children⟩
            resets).foldl
          (fun s rs => Design.reset O ⟨dname, clocks, rdecls, body.iface, .node body children⟩ rs s)
          (Body.applyLog O R (body.stepSchedule mode (fun j => (children j).invoker mode O S[j].1)
            (some env) R (body.schedule c) (Module.Log.empty (.node body children))).2) := by
      funext j
      erw [foldl_reset_node]
      exact Module.commit_leaf _ hres (children j) (hleaf j) [] S[j].1 (hleafP j) (R j) _ (hclk j)
    rw [hcommit]
    exact hrep.append (Replays.resets _ _)

/-- The kernel events of a tick run from the state the tick started in to
the state it commits (`oraat`). -/
theorem oraat_run (mode : Mode) (O : Oracle) (D : Design) (hflat : D.top.flat) (hwf : D.WF)
    (hnames : (D.rules.map (·.2.1)).Nodup) {c : String} (hc : c ∈ D.clocks) {resets : String → Bool}
    (hres : ∀ d ∈ D.resets, resets d.name = true → d.clock = c) (env : TickEnv D.iface)
    (R : D.State O) :
    D.run mode O (D.tickEvents mode O c env R resets) R = .ok (D.tick mode O c env R resets).1 :=
  (oraat mode O D hflat hwf hnames hc hres env R).run

end Design

namespace Module

/-- For a flat module, what its schedule's run reports (the rules that
fired, the outputs read and the inputs taken) is what its steps say. -/
theorem runSchedule_outOK (mode : Mode) (O : Oracle) {I : Interface} (M : Module I)
    (hflat : M.flat) (c : String) (env : TickEnv I) (R : M.State O) :
    Body.OutOK env (M.runSchedule mode O c (some env) [] R (Log.empty M))
      (M.tickSteps mode O c env R) := by
  cases M with
  | reg r => simp [flat] at hflat
  | mem m => simp [flat] at hflat
  | extern e J => simp [flat] at hflat
  | node body children =>
    have hleaf : ∀ j, (children j).isRegOrMem := by simpa [flat] using hflat
    simp only [runSchedule, tickSteps]
    exact Body.foldl_runItem_out mode body _ _
      (fun j Rj Lj => by simp only [runSchedule_leaf mode c (children j) (hleaf j)]) env R
      (body.schedule c) _ [] ⟨rfl, fun m v h => by simp [TickOut.empty] at h,
        fun m h => by simp [TickOut.empty] at h⟩

end Module

namespace Design

/-- The rules a flat design's tick reports as fired are, in order, those its
steps fire. -/
theorem tickSteps_fired (mode : Mode) (O : Oracle) (D : Design) (hflat : D.top.flat) (c : String)
    (env : TickEnv D.iface) (R : D.State O) (resets : String → Bool) :
    (D.tickSteps mode O c env R resets).filterMap TickStep.rule? =
      (D.tick mode O c env R resets).2.fired.fired := by
  have h := (Module.runSchedule_outOK mode O D.top hflat c env R).1
  have hr : ((D.assertedResets resets).map TickStep.reset).filterMap
      (TickStep.rule? (I := D.iface)) = [] := by
    simp [List.filterMap_map, Function.comp_def, TickStep.rule?]
  simp only [tickSteps, List.filterMap_append, hr, List.append_nil]
  exact h.symm

/-- Every output a flat design's tick reports as read successfully is a
read among its steps, with the argument the environment gave. -/
theorem tickSteps_value (mode : Mode) (O : Oracle) (D : Design) (hflat : D.top.flat) (c : String)
    (env : TickEnv D.iface) (R : D.State O) (resets : String → Bool)
    {m : Fin D.iface.values.length} {v : D.iface.values[m].ret.denote}
    (h : (D.tick mode O c env R resets).2.out.values m = some (.ok v)) :
    TickStep.value m (env.values m) v ∈ D.tickSteps mode O c env R resets :=
  List.mem_append_left _ ((Module.runSchedule_outOK mode O D.top hflat c env R).2.1 m v h)

/-- Every input a flat design's tick reports as taken is an action among
its steps, with the argument the environment gave. -/
theorem tickSteps_action (mode : Mode) (O : Oracle) (D : Design) (hflat : D.top.flat)
    (c : String) (env : TickEnv D.iface) (R : D.State O) (resets : String → Bool)
    {m : Fin D.iface.actions.length}
    (h : (D.tick mode O c env R resets).2.out.actions m = some (.ok ())) :
    ∃ v, env.actions m = some v ∧ TickStep.action m v ∈ D.tickSteps mode O c env R resets :=
  ((Module.runSchedule_outOK mode O D.top hflat c env R).2.2 m h).imp
    fun _ h => ⟨h.1, List.mem_append_left _ h.2⟩

/-- **The outputs of a tick**, under `oraat`'s hypotheses: every output the
environment reads successfully in a tick returns the same in the kernel,
in the state that the tick's kernel events before the read reach. -/
theorem oraat_value (mode : Mode) (O : Oracle) (D : Design) (hflat : D.top.flat) (hwf : D.WF)
    (hnames : (D.rules.map (·.2.1)).Nodup) {c : String} (hc : c ∈ D.clocks) {resets : String → Bool}
    (hres : ∀ d ∈ D.resets, resets d.name = true → d.clock = c) (env : TickEnv D.iface)
    (R : D.State O) {m : Fin D.iface.values.length} {v : D.iface.values[m].ret.denote}
    (h : (D.tick mode O c env R resets).2.out.values m = some (.ok v)) :
    ∃ pre post s, D.tickSteps mode O c env R resets = pre ++ .value m (env.values m) v :: post ∧
      D.run mode O (pre.filterMap D.stepEvent) R = .ok s ∧
      D.callValue mode O m (env.values m) s = .ok v := by
  obtain ⟨pre, post, hsplit⟩ := List.append_of_mem (tickSteps_value mode O D hflat c env R resets h)
  have hrep := oraat mode O D hflat hwf hnames hc hres env R
  rw [hsplit] at hrep
  obtain ⟨s, hs, hv⟩ := hrep.value_of
  exact ⟨pre, post, s, hsplit, hs, hv⟩

end Design

end Tuna
