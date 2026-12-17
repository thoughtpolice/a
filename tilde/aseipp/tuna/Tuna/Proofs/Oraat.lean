-- SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
-- SPDX-License-Identifier: Apache-2.0

module

public import Tuna.Semantics.Kernel
public import Tuna.Proofs.Semantics
public import Tuna.Semantics.Cycle
public import Tuna.Check.WellFormed

/-!
# One rule at a time

Kôika's Theorem 1 for flat designs, in the strengthened form of its
Lemma 1 (`Design.oraat`, and `Design.oraat_externs` with externs): the
rules a tick of the cycle semantics fires, run one at a time in schedule
order in the kernel, with the inputs the environment drives successfully
at their places in the schedule and the resets asserted in the tick after
them, reach the state the tick commits; and every output the environment
reads in the tick returns, in the kernel, what it returns in the tick, in
the state the events before it reach. `Tuna.Proofs.OraatTree` extends it,
through `flatten`, to every design.

The steps a tick stands for (`Module.tickSteps`) are read off the tick
itself, item by item of the top module's schedule (`Body.itemSteps`): the
rules that fired while the item ran, the output it read, the input it
took. They are defined for every design.

A flat design's top module is a node whose children are leaves:
registers, memories, externs, and nodes with neither children nor rules,
such as the tokens of a flattening (`Module.flatExt`,
`Module.isFlatLeaf`; `Module.flat` and `Module.isPlainLeaf` without
externs). An extern's meaning must change its state between resets only
through its calls (`Denot.CallDriven`, which `Module.LeafOK` and
`Module.FlatOK` ask of every extern leaf). The proof is Kôika's:

- `Module.applyLog R L` is the state the kernel reaches from `R` by running
  the rules whose writes the cycle log `L` records (Kôika's `update(R, L)`);
  at an extern, the commit's application of its calls in method order
  (`ExternLog.apply`).
- `Body.cycleEval_sim` is Lemma 1: an action that succeeds in the cycle
  semantics against the log `L` of the earlier rules succeeds in the kernel
  from `applyLog R L`, with the same value; `Body.Pending` relates the
  rule's log and α in the cycle to the kernel's α. Each port check of the
  cycle semantics is what makes one case go through (`Module.value_sim`,
  `Module.action_sim`); a childless node calls nothing, so its methods do
  the same in both semantics (`Body.cycleEval_nil`). At an extern, a value
  call succeeds only after no action call of an earlier rule, so it reads
  in the kernel what it reads in the cycle (`ExternLog.apply_of_none`), and
  an action call only after no call of the same or a later method, so the
  kernel accepts it too, by ordered readiness, and applying it last is the
  commit's order (`ExternLog.action_apply_markWrite`).
- `Body.stepSchedule_sim` folds that over a schedule (`Body.stepSchedule`
  says which steps each item stands for, and `Module.tickSteps_flat` that
  they are the tick's), and `Body.runSchedule_fst` shows that the cycle's
  own fold leaves the same log.
- `Module.commit_leaf`: the commit is `applyLog` followed by the asserted
  resets, given the clock discipline of the schedule (`Module.ActsOnClock`:
  only leaves on the tick's clock are written) and that a register's reset
  is on its clock (`Module.ResetsDeclared`); an extern's `tick c` changes
  nothing, and the resets the tick presents to it, the asserted resets of
  `c` in declaration order if one of its methods is on `c` and none
  otherwise, are the kernel's reset steps that reach it: every asserted
  reset is of `c` (`Module.sampledResets_eq`), so it reaches an extern in
  the kernel exactly when one of the extern's methods is on `c`
  (`Module.resetClocks_any`). Well-formedness
  gives the first two (`Design.treeWF`, `Design.resetsDeclared`);
  `Design.oraat_of` takes them as hypotheses, so that the flattening of a
  well-formed design, whose well-formedness is not proved, qualifies.

`Design.oraat_run`, `Design.oraat_value`, their `_externs` forms,
`Design.tickSteps_fired`, `Design.tickSteps_value` and
`Design.tickSteps_action` are the corollaries: the events run, the
outputs, and that the steps are the rules, reads and inputs the tick
reports.
-/

@[expose] public section

namespace Tuna

/-! ## Definitions

They come before every theorem: a public definition must not reuse an
auxiliary proof that Lean abstracted while elaborating a (private) proof
body, so the definitions also take their implicit arguments as binders of
their own rather than from a `variable`. -/

namespace Module

/-- Whether the module is a leaf the theorem without externs covers: a
register, a memory, or a node with neither children nor rules, such as a
flattening's token (`Module.token`), which has no state and no log and
calls nothing, so its methods only compute. Not an extern, and not a node
with children. -/
def isPlainLeaf : {I : Interface} → Module I → Bool
  | _, reg _ => true
  | _, mem _ => true
  | _, extern _ _ _ => false
  | _, @node S body _ => S.isEmpty && body.rules.isEmpty

/-- Whether the module is flat for the theorem: a node whose children are
all plain leaves (`isPlainLeaf`: no externs, no sub-modules but childless
ones without rules), or a register or a memory on its own. The flattening
of a design without externs is (`Module.flatten_flat`). -/
def flat : {I : Interface} → Module I → Bool
  | _, @node S _ children => (List.finRange S.length).all fun j => (children j).isPlainLeaf
  | _, reg _ => true
  | _, mem _ => true
  | _, extern _ _ _ => false

/-- Whether the module is a leaf the theorem with externs covers: a plain
leaf (`isPlainLeaf`) or an extern. -/
def isFlatLeaf : {I : Interface} → Module I → Bool
  | _, reg _ => true
  | _, mem _ => true
  | _, extern _ _ _ => true
  | _, node body children => (node body children).isPlainLeaf

/-- Whether the module is flat for the theorem with externs: a node whose
children are all leaves (`isFlatLeaf`: registers, memories, externs, and
nodes with neither children nor rules), or a register, a memory or an
extern on its own. Every flattening is (`Module.flatten_flatExt`). It is
`Module.IsFlat` without rules below the top (`Module.flatExt_of_isFlat`).
A childless child with rules is excluded: the kernel fires its rule `r` by
its path, `q.r`, which the rule names of the theorem's hypothesis do not
keep apart from a rule of the top named `q.r`. -/
def flatExt : {I : Interface} → Module I → Bool
  | _, @node S _ children => (List.finRange S.length).all fun j => (children j).isFlatLeaf
  | _, reg _ => true
  | _, mem _ => true
  | _, extern _ _ _ => true

/-- What the proof needs of a leaf (`isFlatLeaf`) under the oracle `O`: an
extern's meaning changes its state only through its calls
(`Denot.CallDriven`); a node has neither children nor rules. -/
def LeafOK (O : Oracle) : {I : Interface} → Module I → Prop
  | _, reg _ => True
  | _, mem _ => True
  | _, extern e I args => (O.denot e I args).CallDriven
  | _, node body children => (node body children).isPlainLeaf = true

/-- What the proof needs of a flat module (`flatExt`) under the oracle `O`:
a node whose children are leaves that satisfy `LeafOK`, or such a leaf on
its own. -/
def FlatOK (O : Oracle) : {I : Interface} → Module I → Prop
  | _, node _ children => ∀ j, LeafOK O (children j)
  | _, reg _ => True
  | _, mem _ => True
  | _, extern e I args => (O.denot e I args).CallDriven

/-- Every register of the tree has its reset, if it has one, declared in
`rdecls` on the register's own clock: what well-formedness says about
resets (`Module.resetsDeclared_of_problems`), and what makes the resets of
a tick, which reset the registers on the tick's clock only, the kernel's. -/
def ResetsDeclared (rdecls : List ResetDecl) : {I : Interface} → Module I → Prop
  | _, reg r => ∀ rs, r.reset = some rs → ∃ d ∈ rdecls, d.name = rs ∧ d.clock = r.clock
  | _, mem _ => True
  | _, extern _ _ _ => True
  | _, node _ children => ∀ j, ResetsDeclared rdecls (children j)

/-- The state the kernel reaches from `R` by running, one at a time, the
rules whose writes the cycle log `L` records: a register's latest write, a
memory's port-0 write then its port-1 write. At an extern, its recorded
calls in method order, and at a node, pointwise; only the leaves matter
here. -/
def applyLog (O : Oracle) : {I : Interface} → (M : Module I) → M.State O → M.Log → M.State O
  | _, reg _, R, L => RegLog.latest L R
  | _, mem _, R, L => MemLog.apply L R
  | _, extern e I args, R, L => ExternLog.apply (O.denot e I args) L R
  | _, node _ children, R, L => fun j => applyLog O (children j) (R j) (L j)

/-- The log records no write. -/
def NoWrites : {I : Interface} → (M : Module I) → M.Log → Prop
  | _, reg r, L => (L : RegLog r.ty).wr0 = none ∧ (L : RegLog r.ty).wr1 = none
  | _, mem m, L => (L : MemLog m).wr0 = none ∧ (L : MemLog m).wr1 = none
  | _, extern _ I _, L => ∀ m, (L : ExternLog I).wr m = none
  | _, node _ children, L => ∀ j, NoWrites (children j) (L j)

end Module

/-- One step of `ExternLog.apply`: the call of action method `k` that `l`
records, if any, applied to `s`, unless it fails there. -/
def ExternLog.applyStep {I : Interface} (d : Denot I) (l : ExternLog I) (s : d.State)
    (k : Fin I.actions.length) : d.State :=
  match l.wr k with
  | none => s
  | some v =>
    match d.action k s v with
    | .ok s' => s'
    | .error _ => s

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

/-- What one item of a flat module's schedule stands for in the kernel, run
against the log `L` of the cycle so far, and the log after it: a rule that
succeeds fires; an input driven successfully is an action; an output read
successfully is a read with its result. `inst` items run nothing here: the
children of a flat module have no rules. These are the steps the tick
reads off (`Module.tickSteps_flat`), in the form the proof of `oraat`
folds over. -/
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

/-- The steps one item of a top module's schedule stands for in the kernel,
read off the tick: `b` is the run before the item and `a` after it. A rule
or a child's schedule stands for a `fire` of every rule that fired while it
ran (the rules `Fired.fired` gained); an output read, for the read with its
result if it succeeded; an input, for the call with the environment's
argument if it succeeded. -/
def itemSteps {S : Scope} {I : Interface} {n : Nat} {X : Type} (env : TickEnv I) :
    SchedItem S I n → X × TickOut I × Fired → X × TickOut I × Fired → List (TickStep I)
  | .rule _, b, a => (a.2.2.fired.drop b.2.2.fired.length).map TickStep.fire
  | .inst _, b, a => (a.2.2.fired.drop b.2.2.fired.length).map TickStep.fire
  | .value m, _, a =>
    match a.2.1.values m with
    | some (.ok r) => [.value m (env.values m) r]
    | _ => []
  | .action m, _, a =>
    match env.actions m, a.2.1.actions m with
    | some v, some (.ok _) => [.action m v]
    | _, _ => []

/-- The steps of a run of schedule items, each run by `f` from what the
items before it left, starting from `acc`: each item's `itemSteps`, in
order. -/
def runSteps {S : Scope} {I : Interface} {n : Nat} {X : Type} (env : TickEnv I)
    (f : X × TickOut I × Fired → SchedItem S I n → X × TickOut I × Fired) :
    List (SchedItem S I n) → X × TickOut I × Fired → List (TickStep I)
  | [], _ => []
  | item :: items, acc => itemSteps env item acc (f acc item) ++ runSteps env f items (f acc item)

end Body

namespace Module

/-- The rules and the inputs of a node's schedule for `c` make action calls
on `c` only (`Body.ActsOn`); nothing for a leaf. What the theorem needs of
the clock discipline, which well-formedness gives
(`Module.actsOnClock_of_treeWF`). -/
def ActsOnClock (c : String) : {I : Interface} → Module I → Prop
  | _, @node _ body _ =>
    (∀ i, .rule i ∈ body.schedule c → Body.ActsOn c body.rules[i].body) ∧
      ∀ m, .action m ∈ body.schedule c → Body.ActsOn c (body.actions m)
  | _, reg _ => True
  | _, mem _ => True
  | _, extern _ _ _ => True

/-- What well-formedness says about clocks at every node of a tree, for the
declared clock `c` (`Module.treeWF_of_problems`): the rules and the inputs
in the schedule of `c` are on `c`, a rule's action calls are on its clock,
and an action method's are on the method's. -/
def TreeWF (c : String) : {I : Interface} → Module I → Prop
  | _, @node _ body children =>
    ((∀ i, .rule i ∈ body.schedule c → body.rules[i].clock = c) ∧
      (∀ m, .action m ∈ body.schedule c → body.iface.actions[m].clock = c) ∧
      (∀ i : Fin body.rules.length, Body.ActsOn body.rules[i].clock body.rules[i].body) ∧
      ∀ m, Body.ActsOn body.iface.actions[m].clock (body.actions m)) ∧
    ∀ j, TreeWF c (children j)
  | _, reg _ => True
  | _, mem _ => True
  | _, extern _ _ _ => True

/-- One item of a top node's schedule in a tick of `c`, with the
environment `env`, from the state `R`, as `Module.runSchedule` runs it
(`Module.runSchedule_top`). -/
abbrev topItem (mode : Mode) (O : Oracle) (c : String) {S : Scope} (body : Body S)
    (children : (j : Fin S.length) → Module S[j].2) (env : TickEnv body.iface)
    (R : Body.ChildState O children) (acc : Body.ChildLog children × TickOut body.iface × Fired)
    (item : SchedItem S body.iface body.rules.length) :
    Body.ChildLog children × TickOut body.iface × Fired :=
  body.runItem mode (fun j => invoker mode O S[j].1 (children j))
    (fun j Rj Lj =>
      match runSchedule mode O c (children j) none ([] ++ [S[j].1]) Rj Lj with
      | (Lj, _, fj) => (Lj, fj))
    (some env) [] R item acc

/-- The kernel steps a tick of clock `c` of a module stands for, from the
state `R` with the environment `env`, read off the tick: the top node's
schedule run as the tick runs it, each item standing for what
`Body.itemSteps` reads off it (the rules that fired while it ran, the
output it read, the input it took). Nothing for a leaf, which has no
schedule. For a flat module these are the steps `Body.stepSchedule`
simulates (`Module.tickSteps_flat`). -/
def tickSteps (mode : Mode) (O : Oracle) (c : String) :
    {I : Interface} → (M : Module I) → TickEnv I → M.State O → List (TickStep I)
  | _, node body children, env, R =>
    Body.runSteps env (topItem mode O c body children env R) (body.schedule c)
      (Log.empty (node body children), TickOut.empty _, Fired.empty)
  | _, reg _, _, _ => []
  | _, mem _, _, _ => []
  | _, extern _ _ _, _, _ => []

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

namespace Body

/-- An action of a body without children calls nothing, so it does the same
in both semantics: if it succeeds in the cycle semantics, it leaves the log
and α as they were, and it succeeds in the kernel with the same value and
β, leaving the kernel's α as it was. -/
theorem cycleEval_nil (mode : Mode) {O : Oracle}
    {children : (j : Fin ([] : Scope).length) → Module ([] : Scope)[j].2}
    (inv : (j : Fin ([] : Scope).length) → Invoker O (children j)) (R : ChildState O children)
    (L : ChildLog children) (subs : (j : Fin ([] : Scope).length) → Denot ([] : Scope)[j].2)
    (s : State subs) {Γ : Ctx} {τ : Ty} (a : Action [] Γ τ) :
    ∀ (ρ : Env Γ) (ℓ : ChildLog children) (α : List (Fin ([] : Scope).length)) (β : Called [])
      (αk : Written subs) (v : τ.denote) (ℓ' : ChildLog children)
      (α' : List (Fin ([] : Scope).length)) (β' : Called []),
      cycleEval mode inv R L a ρ ℓ α β = .ok (v, ℓ', α', β') →
      ℓ' = ℓ ∧ α' = α ∧ eval mode subs s a ρ αk β = .ok (v, αk, β') := by
  induction a with
  | const v₀ =>
    intro ρ ℓ α β αk v ℓ' α' β' h
    simp only [cycleEval] at h
    cases h
    exact ⟨rfl, rfl, rfl⟩
  | var x =>
    intro ρ ℓ α β αk v ℓ' α' β' h
    simp only [cycleEval] at h
    cases h
    exact ⟨rfl, rfl, rfl⟩
  | abort =>
    intro ρ ℓ α β αk v ℓ' α' β' h
    simp only [cycleEval] at h
    cases h
  | let_ x e body ihe ihb =>
    intro ρ ℓ α β αk v ℓ' α' β' h
    simp only [cycleEval] at h
    split at h
    · cases h
    · rename_i v₁ ℓ₁ α₁ β₁ he
      obtain ⟨h₁, h₂, hk₁⟩ := ihe ρ ℓ α β αk _ _ _ _ he
      obtain ⟨h₃, h₄, hk₂⟩ := ihb (.cons v₁ ρ) ℓ₁ α₁ β₁ αk _ _ _ _ h
      exact ⟨h₃.trans h₁, h₄.trans h₂, by simp only [eval, hk₁, hk₂]⟩
  | seq a b iha ihb =>
    intro ρ ℓ α β αk v ℓ' α' β' h
    simp only [cycleEval] at h
    split at h
    · cases h
    · rename_i v₁ ℓ₁ α₁ β₁ he
      obtain ⟨h₁, h₂, hk₁⟩ := iha ρ ℓ α β αk _ _ _ _ he
      obtain ⟨h₃, h₄, hk₂⟩ := ihb ρ ℓ₁ α₁ β₁ αk _ _ _ _ h
      exact ⟨h₃.trans h₁, h₄.trans h₂, by simp only [eval, hk₁, hk₂]⟩
  | ite c t e ihc iht ihe =>
    intro ρ ℓ α β αk v ℓ' α' β' h
    simp only [cycleEval] at h
    split at h
    · cases h
    · rename_i v₁ ℓ₁ α₁ β₁ hc
      obtain ⟨h₁, h₂, hk₁⟩ := ihc ρ ℓ α β αk _ _ _ _ hc
      by_cases hv : v₁ = 1#1
      · simp only [hv, ↓reduceIte] at h
        obtain ⟨h₃, h₄, hk₂⟩ := iht ρ ℓ₁ α₁ β₁ αk _ _ _ _ h
        exact ⟨h₃.trans h₁, h₄.trans h₂, by simp only [eval, hk₁, hv, ↓reduceIte, hk₂]⟩
      · simp only [hv, ↓reduceIte] at h
        obtain ⟨h₃, h₄, hk₂⟩ := ihe ρ ℓ₁ α₁ β₁ αk _ _ _ _ h
        exact ⟨h₃.trans h₁, h₄.trans h₂, by simp only [eval, hk₁, hv, ↓reduceIte, hk₂]⟩
  | unop op a iha =>
    intro ρ ℓ α β αk v ℓ' α' β' h
    simp only [cycleEval] at h
    split at h
    · cases h
    · rename_i v₁ ℓ₁ α₁ β₁ he
      cases h
      obtain ⟨h₁, h₂, hk₁⟩ := iha ρ ℓ α β αk _ _ _ _ he
      exact ⟨h₁, h₂, by simp only [eval, hk₁]⟩
  | binop op a b iha ihb =>
    intro ρ ℓ α β αk v ℓ' α' β' h
    simp only [cycleEval] at h
    split at h
    · cases h
    · rename_i v₁ ℓ₁ α₁ β₁ he
      obtain ⟨h₁, h₂, hk₁⟩ := iha ρ ℓ α β αk _ _ _ _ he
      split at h
      · cases h
      · rename_i v₂ ℓ₂ α₂ β₂ he₂
        cases h
        obtain ⟨h₃, h₄, hk₂⟩ := ihb ρ ℓ₁ α₁ β₁ αk _ _ _ _ he₂
        exact ⟨h₃.trans h₁, h₄.trans h₂, by simp only [eval, hk₁, hk₂]⟩
  | callValue j _ _ _ => exact j.elim0
  | callAction j _ _ _ => exact j.elim0

end Body

/-! ### The calls of an extern

What the conflict rules of an extern's ports (`Module.externInvoker`) make
of `ExternLog.apply`, the commit's application of a cycle's action calls in
method order. A log without action calls applies as nothing
(`apply_of_none`), so a value call, which succeeds only when the earlier
rules of the cycle made no action call on the extern, reads in the cycle
what the kernel reads. An action call of method `m` succeeds only when the
cycle so far called no method from `m` on: then the kernel, which makes it
on the state the earlier calls left, accepts it there as the cycle did on
the state the cycle started in, by ordered readiness
(`Denot.CallDriven.ready`) chained along the earlier calls, all of methods
before `m` (`foldl_applyStep_ready`); and applying the cycle's calls with it
is applying them without it, then it, since it comes last in method order
(`foldl_applyStep_last`). -/

namespace ExternLog

variable {I : Interface}

theorem apply_eq_foldl (d : Denot I) (l : ExternLog I) (s : d.State) :
    apply d l s = (List.finRange I.actions.length).foldl (applyStep d l) s :=
  rfl

theorem applyStep_of_none (d : Denot I) (l : ExternLog I) (s : d.State)
    {k : Fin I.actions.length} (h : l.wr k = none) : applyStep d l s k = s := by
  simp only [applyStep, h]

theorem applyStep_congr (d : Denot I) {l l' : ExternLog I} (s : d.State)
    {k : Fin I.actions.length} (h : l.wr k = l'.wr k) : applyStep d l s k = applyStep d l' s k := by
  simp only [applyStep, h]

/-- Calls of methods that `l` records none of change nothing. -/
theorem foldl_applyStep_none (d : Denot I) (l : ExternLog I) :
    ∀ (ks : List (Fin I.actions.length)), (∀ k ∈ ks, l.wr k = none) →
      ∀ s, ks.foldl (applyStep d l) s = s
  | [], _, _ => rfl
  | k :: ks, h, s => by
    rw [List.foldl_cons, applyStep_of_none d l s (h k List.mem_cons_self)]
    exact foldl_applyStep_none d l ks (fun k' hk' => h k' (List.mem_cons_of_mem _ hk')) s

/-- A log without action calls applies as nothing. -/
theorem apply_of_none (d : Denot I) (l : ExternLog I) (s : d.State) (h : ∀ k, l.wr k = none) :
    apply d l s = s :=
  foldl_applyStep_none d l _ (fun k _ => h k) s

/-- `apply` reads only the action calls of a log. -/
theorem apply_congr (d : Denot I) {l l' : ExternLog I} (h : ∀ k, l.wr k = l'.wr k)
    (s : d.State) : apply d l s = apply d l' s := by
  rw [apply_eq_foldl, apply_eq_foldl]
  congr 1
  funext s k
  exact applyStep_congr d s (h k)

/-- A call of method `m` that an extern with ordered readiness accepts on a
state, it still accepts after calls of earlier methods only, each applied
unless it fails. -/
theorem foldl_applyStep_ready (d : Denot I) (hd : d.CallDriven) (l : ExternLog I)
    (m : Fin I.actions.length) (v : I.actions[m].arg.denote)
    (hl : ∀ k, m ≤ k → l.wr k = none) :
    ∀ (ks : List (Fin I.actions.length)) (s : d.State), (∃ t, d.action m s v = .ok t) →
      ∃ t, d.action m (ks.foldl (applyStep d l) s) v = .ok t
  | [], _, h => h
  | k :: ks, s, h => by
    rw [List.foldl_cons]
    refine foldl_applyStep_ready d hd l m v hl ks _ ?_
    unfold applyStep
    split
    · exact h
    · rename_i v' hv'
      have hk : k < m := Fin.not_le.mp fun hmk => by simp [hl k hmk] at hv'
      split
      · rename_i s' hs'
        exact hd.ready k m hk s s' v' v hs' h
      · exact h

/-- Applying, in method order, the calls of `l'`, which are those of `l` and
a call of `m`, where `l` has none of a method from `m` on: the calls of `l`,
then the call of `m`. -/
theorem foldl_applyStep_last (d : Denot I) (l l' : ExternLog I) (m : Fin I.actions.length)
    (hl : ∀ k, m ≤ k → l.wr k = none) (hk : ∀ k, k ≠ m → l'.wr k = l.wr k) :
    ∀ (ks : List (Fin I.actions.length)), ks.Pairwise (· < ·) → ∀ s,
      ks.foldl (applyStep d l') s =
        if m ∈ ks then applyStep d l' (ks.foldl (applyStep d l) s) m
        else ks.foldl (applyStep d l) s
  | [], _, _ => rfl
  | k :: ks, hs, s => by
    obtain ⟨hlt, hs⟩ := List.pairwise_cons.mp hs
    rw [List.foldl_cons, List.foldl_cons]
    by_cases hkm : k = m
    · subst hkm
      have hnot : k ∉ ks := fun h => Fin.lt_irrefl k (hlt k h)
      have hnone : ∀ k' ∈ ks, l.wr k' = none := fun k' h => hl k' (Fin.le_of_lt (hlt k' h))
      rw [foldl_applyStep_last d l l' k hl hk ks hs, ite_eq_right hnot,
        ite_eq_left List.mem_cons_self,
        applyStep_of_none d l s (hl k (Fin.le_refl k)), foldl_applyStep_none d l ks hnone,
        foldl_applyStep_none d l ks hnone]
    · rw [applyStep_congr d s (hk k hkm), foldl_applyStep_last d l l' m hl hk ks hs]
      have hiff : m ∈ k :: ks ↔ m ∈ ks := by
        simp only [List.mem_cons]
        exact ⟨fun h => h.resolve_left fun h' => hkm h'.symm, Or.inr⟩
      by_cases hm : m ∈ ks
      · rw [ite_eq_left hm, ite_eq_left (hiff.mpr hm)]
      · rw [ite_eq_right hm, ite_eq_right (fun h => hm (hiff.mp h))]

/-- **An action call of an extern, in both semantics.** Let `L` be the
earlier rules' calls, with none of a method from `m` on, and `ℓ` the
current rule's, with no action call: if the extern accepts the call of
`m` with `v` on the state `R` the cycle started in, it accepts it on the
state the earlier calls leave, the kernel's, and the state it leaves there
is the one the commit's application of the calls with it gives. -/
theorem action_apply_markWrite (d : Denot I) (hd : d.CallDriven) (L ℓ : ExternLog I)
    (m : Fin I.actions.length) (v : I.actions[m].arg.denote) (R : d.State)
    (hℓ : ∀ k, ℓ.wr k = none) (hL : ∀ k, m ≤ k → L.wr k = none)
    (hR : ∃ t, d.action m R v = .ok t) :
    d.action m (apply d L R) v = .ok (apply d (L.append (ℓ.markWrite m v)) R) := by
  have hm : (L.append (ℓ.markWrite m v)).wr m = some v := by
    simp [append, markWrite]
  have hk : ∀ k, k ≠ m → (L.append (ℓ.markWrite m v)).wr k = L.wr k := by
    intro k hkm
    simp [append, markWrite, updateAt_ne _ _ hkm, hℓ k]
  obtain ⟨t, ht⟩ := foldl_applyStep_ready d hd L m v hL (List.finRange _) R hR
  have ht' : d.action m (apply d L R) v = .ok t := ht
  rw [ht', apply_eq_foldl d (L.append _),
    foldl_applyStep_last d L _ m hL hk _ (List.pairwise_lt_finRange _) R,
    ite_eq_left (List.mem_finRange m), ← apply_eq_foldl]
  simp only [applyStep, hm, ht']

end ExternLog

namespace Module

variable {O : Oracle}

theorem noWrites_empty : {I : Interface} → (M : Module I) → M.NoWrites (Log.empty M)
  | _, reg _ => ⟨rfl, rfl⟩
  | _, mem _ => ⟨rfl, rfl⟩
  | _, extern _ _ _ => fun _ => rfl
  | _, node _ children => fun j => noWrites_empty (children j)

/-- A plain leaf that is a node has no children. -/
theorem scope_nil {S : Scope} {body : Body S} {children : (j : Fin S.length) → Module S[j].2}
    (h : (node body children).isPlainLeaf) : S = [] := by
  simp only [isPlainLeaf, Bool.and_eq_true, List.isEmpty_iff] at h
  exact h.1

/-- A plain leaf is a leaf the proof takes, under every oracle. -/
theorem isPlainLeaf_leafOK {I : Interface} (M : Module I) (h : M.isPlainLeaf) : M.LeafOK O := by
  cases M with
  | reg r => trivial
  | mem m => trivial
  | extern e J args => simp [isPlainLeaf] at h
  | node body children => exact h

theorem leafOK_isFlatLeaf {I : Interface} (M : Module I) (h : M.LeafOK O) : M.isFlatLeaf := by
  cases M with
  | reg r => rfl
  | mem m => rfl
  | extern e J args => rfl
  | node body children => exact h

/-- A leaf whose externs are call-driven is a leaf the proof takes. -/
theorem leafOK_of_isFlatLeaf {I : Interface} (M : Module I) (h : M.isFlatLeaf)
    (hO : ∀ p e J args, (p, e, J, args) ∈ M.externs → (O.denot e J args).CallDriven) : M.LeafOK O := by
  cases M with
  | reg r => trivial
  | mem m => trivial
  | extern e _ args => exact hO [] e I args (List.mem_singleton_self _)
  | node body children => exact h

/-- A flat module without externs is a flat module the proof takes, under
every oracle. -/
theorem flat_flatOK {I : Interface} (M : Module I) (h : M.flat) : M.FlatOK O := by
  cases M with
  | reg r => trivial
  | mem m => trivial
  | extern e J args => simp [flat] at h
  | node body children =>
    simp only [flat, List.all_eq_true, List.mem_finRange, true_implies] at h
    exact fun j => isPlainLeaf_leafOK (children j) (h j)

/-- A flat module whose externs are call-driven is a flat module the proof
takes. -/
theorem flatOK_of_flatExt {I : Interface} (M : Module I) (h : M.flatExt)
    (hO : ∀ p e J args, (p, e, J, args) ∈ M.externs → (O.denot e J args).CallDriven) : M.FlatOK O := by
  cases M with
  | reg r => trivial
  | mem m => trivial
  | extern e _ args => exact hO [] e I args (List.mem_singleton_self _)
  | @node S body children =>
    simp only [flatExt, List.all_eq_true, List.mem_finRange, true_implies] at h
    refine fun j => leafOK_of_isFlatLeaf (children j) (h j) fun p e J args hm =>
      hO (S[j].1 :: p) e J args ?_
    simp only [externs, List.mem_flatMap, List.mem_finRange, true_and, List.mem_map]
    exact ⟨j, (p, e, J, args), hm, rfl⟩

theorem flatOK_flatExt {I : Interface} (M : Module I) (h : M.FlatOK O) : M.flatExt := by
  cases M with
  | reg r => rfl
  | mem m => rfl
  | extern e J args => rfl
  | node body children =>
    simp only [flatExt, List.all_eq_true, List.mem_finRange, true_implies]
    exact fun j => leafOK_isFlatLeaf (children j) (h j)

theorem flat_flatExt {I : Interface} (M : Module I) (h : M.flat) : M.flatExt :=
  flatOK_flatExt (O := .empty) M (flat_flatOK M h)

theorem applyLog_empty {I : Interface} (M : Module I) (hM : M.LeafOK O) (R : M.State O) :
    M.applyLog O R (Log.empty M) = R := by
  cases M with
  | reg r => rfl
  | mem m => rfl
  | extern e J args => exact ExternLog.apply_of_none _ _ _ fun _ => rfl
  | node body children =>
    obtain rfl := scope_nil (body := body) (children := children) hM
    funext j; exact j.elim0

theorem noWrites_append {I : Interface} (M : Module I) (hM : M.LeafOK O) {L ℓ : M.Log}
    (hL : M.NoWrites L) (hℓ : M.NoWrites ℓ) : M.NoWrites (L.append ℓ) := by
  cases M with
  | reg r =>
    obtain ⟨h0, h1⟩ := hL
    obtain ⟨h0', h1'⟩ := hℓ
    simp [NoWrites, Log.append, RegLog.append, h0, h1, h0', h1'] at *
  | mem m =>
    obtain ⟨h0, h1⟩ := hL
    obtain ⟨h0', h1'⟩ := hℓ
    simp [NoWrites, Log.append, MemLog.append, h0, h1, h0', h1'] at *
  | extern e =>
    intro k
    have h0 : (L : ExternLog I).wr k = none := hL k
    have h1 : (ℓ : ExternLog I).wr k = none := hℓ k
    show (ExternLog.append L ℓ).wr k = none
    simp [ExternLog.append, h0, h1]
  | node body children =>
    obtain rfl := scope_nil (body := body) (children := children) hM
    exact fun j => j.elim0

/-- A log without writes changes nothing when it is applied after another. -/
theorem applyLog_append_noWrites {I : Interface} (M : Module I) (hM : M.LeafOK O)
    (R : M.State O) (L : M.Log) {ℓ : M.Log} (hℓ : M.NoWrites ℓ) :
    M.applyLog O R (L.append ℓ) = M.applyLog O R L := by
  cases M with
  | reg r =>
    obtain ⟨h0, h1⟩ := hℓ
    show RegLog.latest (RegLog.append L ℓ) R = RegLog.latest L R
    simp [RegLog.latest, RegLog.append, h0, h1]
  | mem m =>
    obtain ⟨h0, h1⟩ := hℓ
    show MemLog.apply (MemLog.append L ℓ) R = MemLog.apply L R
    simp [MemLog.append, MemLog.apply, h0, h1]
  | extern e J args =>
    show ExternLog.apply _ (ExternLog.append L ℓ) R = ExternLog.apply _ L R
    refine ExternLog.apply_congr _ (fun k => ?_) R
    have h0 : (ℓ : ExternLog I).wr k = none := hℓ k
    simp [ExternLog.append, h0]
  | node body children =>
    obtain rfl := scope_nil (body := body) (children := children) hM
    funext j; exact j.elim0

/-- A log without writes is applied as the empty log. -/
theorem applyLog_noWrites {I : Interface} (M : Module I) (hM : M.LeafOK O) (R : M.State O)
    {L : M.Log} (hL : M.NoWrites L) : M.applyLog O R L = R := by
  have := applyLog_append_noWrites M hM R (Log.empty M) hL
  rwa [Log.empty_append, applyLog_empty M hM] at this

/-- A call of a leaf's value method in a cycle returns what the kernel's
value method returns in the state the earlier rules of the cycle left
(`applyLog`), and records a read, no write. -/
theorem value_sim (mode : Mode) (name : String) {I : Interface} (M : Module I)
    (hM : M.LeafOK O) (m : Fin I.values.length) (v : I.values[m].arg.denote) (R : M.State O)
    (L ℓ ℓ' : M.Log) (x : I.values[m].ret.denote)
    (h : (M.invoker mode O name).value m v R L ℓ = .ok (ℓ', x)) :
    (M.denot mode O).value m (M.applyLog O R L) v = .ok x ∧
      M.applyLog O R (L.append ℓ') = M.applyLog O R (L.append ℓ) ∧
      (M.NoWrites ℓ → M.NoWrites ℓ') := by
  cases M
  case extern e args =>
    change ExternLog I at L ℓ ℓ'
    change (O.denot e I args).State at R
    -- The call succeeds only if the earlier rules made no action call on
    -- the extern (Read0), so the kernel reads the state the cycle started in.
    simp only [invoker, externInvoker] at h
    split at h
    · cases h
    · rename_i hany
      split at h
      · cases h
      · rename_i r hr
        cases h
        have hnone : ∀ k, (L : ExternLog I).wr k = none :=
          (ExternLog.anyAction_eq_false L).mp (by simpa using hany)
        refine ⟨?_, ExternLog.apply_congr _ (fun _ => rfl) R, fun h k => h k⟩
        show (O.denot e I args).value m (ExternLog.apply (O.denot e I args) L R) v = _
        rw [ExternLog.apply_of_none _ _ _ hnone]
        exact hr
  case node S body children =>
    obtain rfl := scope_nil (body := body) (children := children) hM
    have hcv : body.cycleValue mode (fun j => invoker mode O ([] : Scope)[j].1 (children j)) m v
        R L ℓ = .ok (ℓ', x) := by
      revert h
      simp only [invoker]
      split
      · intro h; cases h
      · rename_i r hr; intro h; cases h; exact hr
    simp only [Body.cycleValue] at hcv
    split at hcv
    · cases hcv
    · rename_i v₁ ℓ₁ α₁ β₁ he
      split at hcv
      · cases hcv
      · cases hcv
        obtain ⟨-, -, hk⟩ := Body.cycleEval_nil mode _ R L (fun j => (children j).denot mode O)
          (applyLog O (node body children) R L) (body.values m) _ _ _ _ (fun _ => none) _ _ _ _ he
        refine ⟨?_, funext fun j => j.elim0, fun _ j => j.elim0⟩
        show body.runValue mode (fun j => (children j).denot mode O) m _ v = _
        unfold Body.runValue
        rw [hk]
        rfl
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
theorem action_sim (mode : Mode) (name : String) {I : Interface} (M : Module I)
    (hM : M.LeafOK O) (m : Fin I.actions.length) (v : I.actions[m].arg.denote) (R : M.State O)
    (L ℓ ℓ' : M.Log) (hℓ : M.NoWrites ℓ) (h : (M.invoker mode O name).action m v R L ℓ = .ok ℓ') :
    (M.denot mode O).action m (M.applyLog O R L) v = .ok (M.applyLog O R (L.append ℓ')) := by
  cases M
  case extern e args =>
    change ExternLog I at L ℓ ℓ'
    change (O.denot e I args).State at R
    -- The call succeeds only if the cycle so far called no method from `m`
    -- on (Write0), and if the extern accepts it on the state the cycle
    -- started in; then the kernel accepts it on the state the earlier calls
    -- left (`ExternLog.action_apply_markWrite`).
    simp only [invoker, externInvoker] at h
    split at h
    · split at h <;> cases h
    · rename_i hfrom
      split at h
      · cases h
      · rename_i t ht
        cases h
        have hℓ' : ∀ k, (ℓ : ExternLog I).wr k = none := hℓ
        have hL : ∀ k, m ≤ k → (L : ExternLog I).wr k = none := by
          intro k hk
          have := (ExternLog.actionFrom_eq_none _ m).mp hfrom k hk
          simpa [ExternLog.append, hℓ' k] using this
        exact ExternLog.action_apply_markWrite (O.denot e I args) hM L ℓ m v R hℓ' hL ⟨t, ht⟩
  case node S body children =>
    obtain rfl := scope_nil (body := body) (children := children) hM
    have hca : body.cycleAction mode (fun j => invoker mode O ([] : Scope)[j].1 (children j)) m v
        R L ℓ = .ok ℓ' := by
      revert h
      simp only [invoker]
      split
      · intro h; cases h
      · rename_i r hr; intro h; cases h; exact hr
    simp only [Body.cycleAction] at hca
    split at hca
    · cases hca
    · rename_i u ℓ₁ α₁ β₁ he
      cases hca
      obtain ⟨-, -, hk⟩ := Body.cycleEval_nil mode _ R L (fun j => (children j).denot mode O)
        (applyLog O (node body children) R L) (body.actions m) _ _ _ _ (fun _ => none) _ _ _ _ he
      show body.runAction mode (fun j => (children j).denot mode O) m _ v = _
      simp only [Body.runAction, hk]
      exact congrArg Except.ok (funext fun j => j.elim0)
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

/-- A leaf has no schedule to speak of: running it below the top, where
the environment calls nothing, changes nothing. -/
theorem runSchedule_leaf (mode : Mode) (c : String) {I : Interface} (M : Module I)
    (hM : M.isFlatLeaf) (path : List String) (R : M.State O) (L : M.Log) :
    M.runSchedule mode O c none path R L = (L, TickOut.empty I, Fired.empty) := by
  cases M with
  | reg r => rfl
  | mem m => rfl
  | extern e J args => rfl
  | @node S body children =>
    have hr : body.rules = [] := by
      simp only [isFlatLeaf, isPlainLeaf, Bool.and_eq_true, List.isEmpty_iff] at hM
      exact hM.2
    obtain rfl := scope_nil (body := body) (children := children) hM
    simp only [runSchedule]
    suffices h : ∀ (items : List (SchedItem [] body.iface body.rules.length))
        (acc : Body.ChildLog children × TickOut body.iface × Fired),
        items.foldl (fun acc item => body.runItem mode (fun j => invoker mode O ([] : Scope)[j].1
          (children j)) (fun j Rj Lj =>
            match runSchedule mode O c (children j) none (path ++ [([] : Scope)[j].1]) Rj Lj with
            | (Lj, _, fj) => (Lj, fj)) none path R item acc) acc = acc from h _ _
    intro items
    induction items with
    | nil => intro acc; rfl
    | cons item items ih =>
      intro acc
      rw [List.foldl_cons]
      refine Eq.trans ?_ (ih acc)
      congr 1
      obtain ⟨L, out, fired⟩ := acc
      cases item with
      | rule i => exact absurd i.isLt (by simp [hr])
      | inst j => exact j.elim0
      | value m => rfl
      | action m => rfl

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
theorem cycleEval_sim (mode : Mode) (hleaf : ∀ j, (children j).LeafOK O)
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
theorem runRule_sim (mode : Mode) (hleaf : ∀ j, (children j).LeafOK O)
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
theorem runAction_sim (mode : Mode) (body : Body S) (hleaf : ∀ j, (children j).LeafOK O)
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
theorem runValue_sim (mode : Mode) (body : Body S) (hleaf : ∀ j, (children j).LeafOK O)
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
    (hleaf : ∀ j, (children j).isFlatLeaf) (env : Option (TickEnv body.iface)) (path : List String)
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
    (rdecls : List ResetDecl) (body : Body S) (hleaf : ∀ j, (children j).LeafOK O)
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
    (rdecls : List ResetDecl) (body : Body S) (hleaf : ∀ j, (children j).LeafOK O)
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

/-! ## The steps, read off the tick -/

@[simp] theorem Fired.fired_append (a b : Fired) : (a ++ b).fired = a.fired ++ b.fired := rfl

namespace Body

variable {S : Scope} {O : Oracle} {children : (j : Fin S.length) → Module S[j].2}

theorem runSteps_append {I : Interface} {n : Nat} {X : Type} (env : TickEnv I)
    (f : X × TickOut I × Fired → SchedItem S I n → X × TickOut I × Fired) :
    ∀ (xs ys : List (SchedItem S I n)) (acc : X × TickOut I × Fired),
      runSteps env f (xs ++ ys) acc = runSteps env f xs acc ++ runSteps env f ys (xs.foldl f acc)
  | [], _, _ => rfl
  | x :: xs, ys, acc => by
    simp only [List.cons_append, runSteps, List.foldl_cons, runSteps_append env f xs ys,
      List.append_assoc]

/-- An item of a schedule only adds rules after those run before it. -/
theorem runItem_fired (mode : Mode) (body : Body S)
    (inv : (j : Fin S.length) → Invoker O (children j))
    (sub : (j : Fin S.length) → (children j).State O → (children j).Log → (children j).Log × Fired)
    (env : Option (TickEnv body.iface)) (path : List String) (R : ChildState O children)
    (item : SchedItem S body.iface body.rules.length)
    (acc : ChildLog children × TickOut body.iface × Fired) :
    ∃ xs, (body.runItem mode inv sub env path R item acc).2.2.fired = acc.2.2.fired ++ xs := by
  obtain ⟨L, out, fired⟩ := acc
  cases item with
  | rule i =>
    simp only [runItem]
    split
    · exact ⟨[], by simp [Fired.fail]⟩
    · exact ⟨_, rfl⟩
  | inst j =>
    simp only [runItem]
    cases sub j (R j) (L j) with
    | mk Lj fj => exact ⟨fj.fired, rfl⟩
  | value m =>
    cases env with
    | none => exact ⟨[], by simp [runItem]⟩
    | some e =>
      simp only [runItem]
      split <;> exact ⟨[], by simp⟩
  | action m =>
    cases env with
    | none => exact ⟨[], by simp [runItem]⟩
    | some e =>
      simp only [runItem]
      split
      · exact ⟨[], by simp⟩
      · split <;> exact ⟨[], by simp⟩

/-- A run of items each of which only adds rules only adds rules. -/
theorem foldl_fired {I : Interface} {n : Nat} {X : Type}
    (f : X × TickOut I × Fired → SchedItem S I n → X × TickOut I × Fired)
    (hf : ∀ acc item, ∃ xs, (f acc item).2.2.fired = acc.2.2.fired ++ xs) :
    ∀ (items : List (SchedItem S I n)) (acc : X × TickOut I × Fired),
      ∃ ys, (items.foldl f acc).2.2.fired = acc.2.2.fired ++ ys
  | [], _ => ⟨[], by simp⟩
  | item :: items, acc => by
    obtain ⟨xs, hxs⟩ := hf acc item
    obtain ⟨ys, hys⟩ := foldl_fired f hf items (f acc item)
    exact ⟨xs ++ ys, by rw [List.foldl_cons, hys, hxs, List.append_assoc]⟩

/-- The steps of a run of rules are a `fire` of every rule that fired, in
order. -/
theorem runSteps_fires {I : Interface} {n : Nat} {X : Type} (env : TickEnv I)
    (f : X × TickOut I × Fired → SchedItem S I n → X × TickOut I × Fired)
    (hf : ∀ acc item, ∃ xs, (f acc item).2.2.fired = acc.2.2.fired ++ xs) :
    ∀ (items : List (SchedItem S I n)) (acc : X × TickOut I × Fired),
      (∀ x ∈ items, ∃ k, x = .rule k) →
      runSteps env f items acc =
        ((items.foldl f acc).2.2.fired.drop acc.2.2.fired.length).map TickStep.fire
  | [], acc, _ => by simp [runSteps]
  | item :: items, acc, h => by
    obtain ⟨k, rfl⟩ := h item List.mem_cons_self
    simp only [runSteps, itemSteps, List.foldl_cons]
    rw [runSteps_fires env f hf items _ fun x hx => h x (List.mem_cons_of_mem _ hx)]
    obtain ⟨xs, hxs⟩ := hf acc (.rule k)
    obtain ⟨ys, hys⟩ := foldl_fired f hf items (f acc (.rule k))
    rw [hys, hxs]
    simp [List.append_assoc]

/-- At the top of a flat module, the steps an item stands for are those
`stepItem` says, when running a child's schedule does nothing. -/
theorem itemSteps_runItem (mode : Mode) (body : Body S)
    (inv : (j : Fin S.length) → Invoker O (children j))
    (sub : (j : Fin S.length) → (children j).State O → (children j).Log → (children j).Log × Fired)
    (hsub : ∀ j Rj Lj, sub j Rj Lj = (Lj, Fired.empty)) (env : TickEnv body.iface)
    (R : ChildState O children) (item : SchedItem S body.iface body.rules.length)
    (acc : ChildLog children × TickOut body.iface × Fired) :
    itemSteps env item acc (body.runItem mode inv sub (some env) [] R item acc) =
      (body.stepItem mode inv (some env) R item acc.1).1 := by
  obtain ⟨L, out, fired⟩ := acc
  cases item with
  | rule i =>
    simp only [runItem, stepItem]
    split <;> rename_i h <;> simp only [h] <;> simp [itemSteps, Fired.fire, Fired.fail]
  | inst j =>
    simp only [runItem, stepItem, hsub]
    simp [itemSteps, Fired.empty]
  | value m =>
    simp only [runItem, stepItem]
    split <;> rename_i h <;> simp only [h] <;> simp [itemSteps]
  | action m =>
    simp only [runItem, stepItem]
    cases hv : env.actions m with
    | none => simp [itemSteps, hv]
    | some v =>
      simp only
      split <;> rename_i h <;> simp only [h] <;> simp [itemSteps, hv]

/-- At the top of a flat module, the steps of a schedule are those
`stepSchedule` says (`itemSteps_runItem`). -/
theorem runSteps_runItem (mode : Mode) (body : Body S)
    (inv : (j : Fin S.length) → Invoker O (children j))
    (sub : (j : Fin S.length) → (children j).State O → (children j).Log → (children j).Log × Fired)
    (hsub : ∀ j Rj Lj, sub j Rj Lj = (Lj, Fired.empty)) (env : TickEnv body.iface)
    (R : ChildState O children) :
    ∀ (items : List (SchedItem S body.iface body.rules.length))
      (acc : ChildLog children × TickOut body.iface × Fired),
      runSteps env (fun acc item => body.runItem mode inv sub (some env) [] R item acc) items acc =
        (body.stepSchedule mode inv (some env) R items acc.1).1
  | [], _ => rfl
  | item :: items, acc => by
    simp only [runSteps, stepSchedule]
    rw [runSteps_runItem mode body inv sub hsub env R items,
      itemSteps_runItem mode body inv sub hsub env R item acc,
      runItem_fst mode body inv sub (fun j Rj Lj => by rw [hsub]) (some env) [] R item acc]

end Body

namespace Module

/-- A tick runs the top node's schedule with `topItem`. -/
theorem runSchedule_top (mode : Mode) (O : Oracle) (c : String) {S : Scope} (body : Body S)
    (children : (j : Fin S.length) → Module S[j].2) (env : TickEnv body.iface)
    (R : (node body children).State O) (L : (node body children).Log) :
    (node body children).runSchedule mode O c (some env) [] R L =
      (body.schedule c).foldl (topItem mode O c body children env R)
        (L, TickOut.empty _, Fired.empty) :=
  rfl

/-- The steps of a tick of a flat module are those `Body.stepSchedule`
says, which `Body.stepSchedule_sim` replays. -/
theorem tickSteps_flat (mode : Mode) (O : Oracle) (c : String) {S : Scope} (body : Body S)
    (children : (j : Fin S.length) → Module S[j].2) (hleaf : ∀ j, (children j).isFlatLeaf)
    (env : TickEnv body.iface) (R : (node body children).State O) :
    (node body children).tickSteps mode O c env R =
      (body.stepSchedule mode (fun j => (children j).invoker mode O S[j].1) (some env) R
        (body.schedule c) (Log.empty (node body children))).1 :=
  Body.runSteps_runItem mode body _ _
    (fun j Rj Lj => by simp only [runSchedule_leaf mode c (children j) (hleaf j)]) env R _ _

end Module

/-! ## Commit and resets -/

namespace Module

variable {O : Oracle}

theorem reset_reg (r : Reg) (cs : List String) (rs : String) (s : (reg r).State O) :
    (reg r).reset O cs rs s = if r.reset = some rs then r.init else s := rfl

/-- Resets one after the other on a register, each declared on the clocks
`cs` says: `init` if any of them is the register's reset. -/
theorem foldl_reset_reg (r : Reg) (cs : String → List String) (rss : List String)
    (s : (reg r).State O) :
    rss.foldl (fun s rs => (reg r).reset O (cs rs) rs s) s =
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
theorem foldl_reset_mem (m : Mem) (cs : String → List String) (rss : List String)
    (s : (mem m).State O) :
    rss.foldl (fun s rs => (mem m).reset O (cs rs) rs s) s = s := by
  induction rss generalizing s with
  | nil => rfl
  | cons x rss ih => exact ih s

/-- A fold of functions that agree on the elements of the list. -/
theorem foldl_congr_mem {α β : Type _} {f g : β → α → β} :
    ∀ (l : List α) (b : β), (∀ a ∈ l, ∀ b, f b a = g b a) → l.foldl f b = l.foldl g b
  | [], _, _ => rfl
  | a :: l, b, h => by
    simp only [List.foldl_cons]
    rw [h a List.mem_cons_self b]
    exact foldl_congr_mem l _ fun a' ha' => h a' (List.mem_cons_of_mem _ ha')

/-- A fold that changes nothing. -/
theorem foldl_id {α β : Type _} : ∀ (l : List α) (b : β), l.foldl (fun b _ => b) b = b
  | [], _ => rfl
  | _ :: l, b => foldl_id l b

/-- When every asserted reset that the design declares is on `c`, an
asserted reset is declared on `c` and on no other clock, so it reaches an
extern (`Module.reset`) exactly when one of the extern's methods is on
`c`, as a tick of `c` presents it (`externResets`). -/
theorem resetClocks_any (D : Design) {c : String} {resets : String → Bool}
    (hres : ∀ d ∈ D.resets, resets d.name = true → d.clock = c) {rs : String}
    (hrs : rs ∈ D.assertedResets resets) (I : Interface) :
    (D.resetClocks rs).any I.hasClock = I.hasClock c := by
  simp only [Design.assertedResets, List.mem_map, List.mem_filter] at hrs
  obtain ⟨d, ⟨hd, hdr⟩, rfl⟩ := hrs
  have hall : ∀ x ∈ D.resetClocks d.name, x = c := by
    intro x hx
    simp only [Design.resetClocks, List.mem_map, List.mem_filter, beq_iff_eq] at hx
    obtain ⟨d', ⟨hd', hn⟩, rfl⟩ := hx
    exact hres d' hd' (hn ▸ hdr)
  have hmem : c ∈ D.resetClocks d.name := by
    simp only [Design.resetClocks, List.mem_map, List.mem_filter, beq_iff_eq]
    exact ⟨d, ⟨hd, rfl⟩, hres d hd hdr⟩
  cases h : I.hasClock c
  · rw [List.any_eq_false]
    intro x hx
    rw [hall x hx, h]
    exact Bool.false_ne_true
  · rw [List.any_eq_true]
    exact ⟨c, hmem, h⟩

/-- When every asserted reset that `rdecls` declares is on `c`, the
resets a tick of `c` presents to an extern are all the asserted ones, in
declaration order. -/
theorem sampledResets_eq (rdecls : List ResetDecl) {c : String} {resets : String → Bool}
    (hres : ∀ d ∈ rdecls, resets d.name = true → d.clock = c) :
    sampledResets rdecls c resets = (rdecls.filter fun d => resets d.name).map (·.name) := by
  unfold sampledResets
  congr 1
  apply List.filter_congr
  intro d hd
  by_cases h : resets d.name = true
  · simp [h, hres d hd h]
  · simp [h]

/-- The commit of a leaf that is well formed, where every asserted reset
that the design declares is on the tick's clock and the log writes only
leaves on that clock: the writes of the log applied (`applyLog`), then the
asserted resets one after the other, as the kernel's events do. At an
extern, whatever its clock: its calls applied, then `tick c`, which
changes nothing (`Denot.CallDriven`), then the resets the tick presents to
it, which are the asserted ones if one of its methods is on `c`
(`sampledResets_eq`) and none otherwise, as the kernel's resets reach it
(`resetClocks_any`: the asserted resets are declared on `c`). -/
theorem commit_leaf (D : Design) {c : String} {resets : String → Bool}
    (hres : ∀ d ∈ D.resets, resets d.name = true → d.clock = c)
    {I : Interface} (M : Module I) (hM : M.LeafOK O) (hrst : M.ResetsDeclared D.resets)
    (R : M.State O) (L : M.Log)
    (hw : M.NoWrites L ∨ ∃ mm : Fin I.actions.length, I.actions[mm].clock = c) :
    M.commit O c D.resets resets R L =
      (D.assertedResets resets).foldl (fun s rs => M.reset O (D.resetClocks rs) rs s)
        (M.applyLog O R L) := by
  cases M
  case extern e args =>
    have hd : (O.denot e I args).CallDriven := hM
    show (externResets I D.resets c resets).foldl (fun s rs => (O.denot e I args).reset rs s)
        ((O.denot e I args).tick c (ExternLog.apply (O.denot e I args) L R)) =
      (D.assertedResets resets).foldl
        (fun s rs => if (D.resetClocks rs).any I.hasClock then (O.denot e I args).reset rs s else s)
        (ExternLog.apply (O.denot e I args) L R)
    have hk : (D.assertedResets resets).foldl
        (fun s rs => if (D.resetClocks rs).any I.hasClock then (O.denot e I args).reset rs s else s)
        (ExternLog.apply (O.denot e I args) L R) =
      (D.assertedResets resets).foldl
        (fun s rs => if I.hasClock c then (O.denot e I args).reset rs s else s)
        (ExternLog.apply (O.denot e I args) L R) :=
      foldl_congr_mem _ _ fun rs hrs s => by rw [resetClocks_any D hres hrs I]
    rw [hd.tick c, hk]
    unfold externResets
    cases h : I.hasClock c
    · simp only [Bool.false_eq_true, ↓reduceIte]
      exact (foldl_id _ _).symm
    · simp only [↓reduceIte]
      rw [sampledResets_eq D.resets hres]
      rfl
  case node S body children =>
    obtain rfl := scope_nil (body := body) (children := children) hM
    funext j; exact j.elim0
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
    have hdecl : ∀ rs, r.reset = some rs → ∃ d ∈ D.resets, d.name = rs ∧ d.clock = r.clock :=
      hrst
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
      rw [applyLog_noWrites (reg r) trivial R hnw]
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
      exact (applyLog_noWrites (mem m) trivial R hnw).symm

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
    {path : List String} (h : Problems.schedule path body children c = [])
    (i : Fin body.rules.length)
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
    {path : List String} (h : Problems.schedule path body children c = [])
    (m : Fin body.iface.actions.length)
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

namespace Module

/-- The clock discipline of a tree whose problems are none, at every node
(`TreeWF`), for a declared clock `c`. -/
theorem treeWF_of_problems (D : Design) {c : String} (hc : c ∈ D.clocks) :
    ∀ {I : Interface} (M : Module I) (path : List String), M.problems D path = [] → M.TreeWF c
  | _, reg _, _, _ => trivial
  | _, mem _, _, _ => trivial
  | _, extern _ _ _, _, _ => trivial
  | _, @node S body children, path, h => by
    simp only [problems, List.append_eq_nil_iff, List.flatMap_eq_nil_iff] at h
    obtain ⟨⟨⟨⟨⟨⟨-, -⟩, hruleP⟩, -⟩, hactP⟩, hschedP⟩, hkids⟩ := h
    have hsched := hschedP c (List.mem_eraseDups.mpr hc)
    refine ⟨⟨fun i hi => Body.rule_clock hsched i hi, fun m hm => Body.action_clock hsched m hm,
      fun i => ?_, fun m => ?_⟩,
      fun j => treeWF_of_problems D hc (children j) _ (hkids j (List.mem_finRange j))⟩
    · have hr := hruleP body.rules[i] (List.getElem_mem _)
      simp only [Problems.rule, List.append_eq_nil_iff] at hr
      exact Body.actsOn_of_actionClocks hr.1.2
    · have ha := hactP m (List.mem_finRange m)
      simp only [Problems.actionMethod, List.append_eq_nil_iff] at ha
      exact Body.actsOn_of_actionClocks ha.1

/-- No problem with a register's own declarations: its reset is declared,
on its clock. -/
theorem resetsDeclared_reg (D : Design) (path : List String) (name : String) (r : Reg)
    (hp : (reg r).leafProblems D path name = []) : (reg r).ResetsDeclared D.resets := by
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

/-- Every register of a tree whose problems are none has its reset declared
on its clock. -/
theorem resetsDeclared_of_problems (D : Design) :
    ∀ {I : Interface} (M : Module I) (path path' : List String) (name : String),
      M.leafProblems D path name = [] → M.problems D path' = [] → M.ResetsDeclared D.resets
  | _, reg r, path, _, name, hp, _ => resetsDeclared_reg D path name r hp
  | _, mem _, _, _, _, _, _ => trivial
  | _, extern _ _ _, _, _, _, _, _ => trivial
  | _, @node S body children, _, _, _, _, h => by
    simp only [problems, List.append_eq_nil_iff, List.flatMap_eq_nil_iff] at h
    obtain ⟨⟨⟨⟨⟨⟨-, hleafP⟩, -⟩, -⟩, -⟩, -⟩, hkids⟩ := h
    exact fun j => resetsDeclared_of_problems D (children j) _ _ _ (hleafP j (List.mem_finRange j))
      (hkids j (List.mem_finRange j))

/-- The clock discipline at every node gives the theorem's at the top. -/
theorem actsOnClock_of_treeWF {c : String} {I : Interface} (M : Module I) (h : M.TreeWF c) :
    M.ActsOnClock c := by
  cases M with
  | reg r => trivial
  | mem m => trivial
  | extern e J args => trivial
  | node body children =>
    obtain ⟨⟨hr, ha, hra, haa⟩, -⟩ := h
    refine ⟨fun i hi => ?_, fun m hm => ?_⟩
    · rw [← hr i hi]; exact hra i
    · rw [← ha m hm]; exact haa m

end Module

namespace Design

/-- A well-formed design's clock discipline, at every node, for a declared
clock. -/
theorem treeWF {D : Design} (hwf : D.WF) {c : String} (hc : c ∈ D.clocks) : D.top.TreeWF c :=
  Module.treeWF_of_problems D hc D.top []
    (List.append_eq_nil_iff.mp (List.append_eq_nil_iff.mp (show Problems.declarations D ++
      (D.top.leafProblems D [] D.name ++ D.top.problems D []) = [] from hwf)).2).2

/-- A well-formed design's registers have their resets declared on their
clocks. -/
theorem resetsDeclared {D : Design} (hwf : D.WF) : D.top.ResetsDeclared D.resets :=
  have h := List.append_eq_nil_iff.mp (List.append_eq_nil_iff.mp
    (show Problems.declarations D ++ (D.top.leafProblems D [] D.name ++ D.top.problems D []) = []
      from hwf)).2
  Module.resetsDeclared_of_problems D D.top [] [] D.name h.1 h.2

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
      D.top.commit O c D.resets resets s
        (D.top.runSchedule mode O c (some env) [] s (Module.Log.empty D.top)).1 :=
  rfl

/-- Resets one after the other on a design whose top module is a node act
on each child separately, each declared on the clocks the design declares
it on. -/
theorem foldl_reset_node {O : Oracle} {S : Scope} {dname : String} {clocks : List String}
    {rdecls : List ResetDecl} {body : Body S} {children : (j : Fin S.length) → Module S[j].2}
    (rss : List String) (s : (Module.node body children).State O) (j : Fin S.length) :
    (rss.foldl
      (fun s rs => Design.reset O ⟨dname, clocks, rdecls, body.iface, .node body children⟩ rs s)
      s) j = rss.foldl (fun x rs => (children j).reset O
        (Design.resetClocks ⟨dname, clocks, rdecls, body.iface, .node body children⟩ rs) rs x)
        (s j) := by
  induction rss generalizing s with
  | nil => rfl
  | cons rs rss ih => exact ih _

/-- **One rule at a time** (`Design.oraat`, `Design.oraat_externs`) under
the exact hypotheses the proof uses: the design is flat, and its externs
change their state between resets only through their calls
(`Module.FlatOK`); the rules and the inputs of `c`'s schedule act on `c`
only (`Module.ActsOnClock`);
every register's reset is declared on its clock (`Module.ResetsDeclared`);
the rules have distinct names; and every declared reset asserted in the
tick is a reset of `c`. Well-formedness gives the second and the third
(`Design.oraat`); the flattening of a design, whose well-formedness is not
proved, has them too (`Tuna.Proofs.OraatTree`). -/
theorem oraat_of (mode : Mode) (O : Oracle) (D : Design) (hflat : D.top.FlatOK O) {c : String}
    (hclk : D.top.ActsOnClock c) (hrst : D.top.ResetsDeclared D.resets)
    (hnames : (D.rules.map (·.2.1)).Nodup) {resets : String → Bool}
    (hres : ∀ d ∈ D.resets, resets d.name = true → d.clock = c) (env : TickEnv D.iface)
    (R : D.State O) :
    D.Replays mode O (D.tickSteps mode O c env R resets) R (D.tick mode O c env R resets).1 := by
  obtain ⟨dname, clocks, rdecls, I, top⟩ := D
  cases top with
  | reg r =>
    have h := Module.commit_leaf (O := O) (c := c) ⟨dname, clocks, rdecls, _, .reg r⟩ hres
      (.reg r) trivial hrst R _ (.inl (Module.noWrites_empty _))
    show Replays mode O _ ([] ++ _) R
      ((Module.reg r).commit O c rdecls resets R (Module.Log.empty (Module.reg r)))
    refine Eq.mpr (congrArg (Replays mode O _ _ R) h) ?_
    exact Replays.resets _ _
  | mem m =>
    have h := Module.commit_leaf (O := O) (c := c) ⟨dname, clocks, rdecls, _, .mem m⟩ hres
      (.mem m) trivial hrst R _ (.inl (Module.noWrites_empty _))
    show Replays mode O _ ([] ++ _) R
      ((Module.mem m).commit O c rdecls resets R (Module.Log.empty (Module.mem m)))
    refine Eq.mpr (congrArg (Replays mode O _ _ R) h) ?_
    exact Replays.resets _ _
  | extern e _ args =>
    have hd : (O.denot e I args).CallDriven := hflat
    have h := Module.commit_leaf (O := O) (c := c) ⟨dname, clocks, rdecls, _, .extern e I args⟩ hres
      (.extern e I args) hd hrst R _ (.inl (Module.noWrites_empty _))
    show Replays mode O _ ([] ++ _) R
      ((Module.extern e I args).commit O c rdecls resets R (Module.Log.empty (Module.extern e I args)))
    refine Eq.mpr (congrArg (Replays mode O _ _ R) h) ?_
    rw [Module.applyLog_empty (Module.extern e I args) hd R]
    exact Replays.resets _ _
  | @node S body children =>
    have hleaf : ∀ j, (children j).LeafOK O := hflat
    have hleaf' : ∀ j, (children j).isFlatLeaf :=
      fun j => Module.leafOK_isFlatLeaf (children j) (hleaf j)
    obtain ⟨hrule, haction⟩ := hclk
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
    erw [Body.runSchedule_fst mode c body hleaf']
    show Replays mode O _ (Module.tickSteps mode O c (.node body children) env R ++ _) R _
    rw [Module.tickSteps_flat mode O c body children hleaf' env R]
    have hclk0 : Body.ClockOK c (Module.Log.empty (Module.node body children)) :=
      fun j => .inl (Module.noWrites_empty (children j))
    obtain ⟨hrep, hclk⟩ := Body.stepSchedule_sim mode dname clocks rdecls body hleaf hfire c
      (some env) R (body.schedule c) (Module.Log.empty (.node body children)) hrule haction hclk0
    have happ0 : Body.applyLog O R (Module.Log.empty (Module.node body children)) = R :=
      funext fun j => Module.applyLog_empty (children j) (hleaf j) (R j)
    rw [happ0] at hrep
    have hcommit : Module.commit O c rdecls resets (Module.node body children) R
        (body.stepSchedule mode (fun j => (children j).invoker mode O S[j].1) (some env) R
          (body.schedule c) (Module.Log.empty (.node body children))).2 =
        (Design.assertedResets ⟨dname, clocks, rdecls, body.iface, .node body children⟩
            resets).foldl
          (fun s rs => Design.reset O ⟨dname, clocks, rdecls, body.iface, .node body children⟩ rs s)
          (Body.applyLog O R (body.stepSchedule mode (fun j => (children j).invoker mode O S[j].1)
            (some env) R (body.schedule c) (Module.Log.empty (.node body children))).2) := by
      funext j
      erw [foldl_reset_node]
      exact Module.commit_leaf _ hres (children j) (hleaf j) (hrst j) (R j) _ (hclk j)
    rw [hcommit]
    exact hrep.append (Replays.resets _ _)

/-- **One rule at a time** (Kôika, Theorem 1, in the strengthened form of
its Lemma 1), for a flat design: a node whose children are registers,
memories and childless nodes without rules (or a register or a memory on
its own). A tick of a declared clock `c` is explained by the kernel: the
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
make alike. `Design.oraat_of` is the theorem under the consequences of
well-formedness it uses, `Design.oraat_externs` the theorem for flat
designs with externs, and `Design.oraat_tree_externs` the theorem for
every design, in `Mode.fjfj`. -/
theorem oraat (mode : Mode) (O : Oracle) (D : Design) (hflat : D.top.flat) (hwf : D.WF)
    (hnames : (D.rules.map (·.2.1)).Nodup) {c : String} (hc : c ∈ D.clocks) {resets : String → Bool}
    (hres : ∀ d ∈ D.resets, resets d.name = true → d.clock = c) (env : TickEnv D.iface)
    (R : D.State O) :
    D.Replays mode O (D.tickSteps mode O c env R resets) R (D.tick mode O c env R resets).1 :=
  oraat_of mode O D (D.top.flat_flatOK hflat) (D.top.actsOnClock_of_treeWF (treeWF hwf hc))
    (resetsDeclared hwf) hnames hres env R

/-- The kernel events of a tick run from the state the tick started in to
the state it commits (`oraat`). -/
theorem oraat_run (mode : Mode) (O : Oracle) (D : Design) (hflat : D.top.flat) (hwf : D.WF)
    (hnames : (D.rules.map (·.2.1)).Nodup) {c : String} (hc : c ∈ D.clocks) {resets : String → Bool}
    (hres : ∀ d ∈ D.resets, resets d.name = true → d.clock = c) (env : TickEnv D.iface)
    (R : D.State O) :
    D.run mode O (D.tickEvents mode O c env R resets) R = .ok (D.tick mode O c env R resets).1 :=
  (oraat mode O D hflat hwf hnames hc hres env R).run

/-- **One rule at a time with externs**: `oraat` for a flat design whose
leaves may be externs (`Module.flatExt`), when the oracle's meaning of each
of them changes its state between resets only through its calls
(`Oracle.CallDrivenOn`, `Denot.CallDriven`). The cycle semantics gives an
extern's methods Kôika's rules for ports, in the order of its interface
(`Module.externInvoker`): a value call succeeds only if no earlier rule of
the cycle made an action call on the extern, so the state it reads, the
one the cycle started in, is the one the kernel reads, the one the earlier
rules left; an action call succeeds only if the cycle so far made no call
of the same or a later method, so the cycle's calls, which the commit
applies in method order (`ExternLog.apply`), are made in that order, the
kernel's. The commit then presents the asserted resets of `c` to every
extern, in declaration order (`Module.commitExtern`), which are all the
asserted resets, as the kernel's reset steps after the rules are. What the
oracle must add: `tick c` changes nothing, since a kernel run has no
cycles; and ordered readiness, since the cycle checks every call on the
state the cycle started in and the kernel on the state the earlier calls
left (`ExternLog.action_apply_markWrite`). Its resets may do anything.
Either mode, the other hypotheses as `oraat`'s. -/
theorem oraat_externs (mode : Mode) (O : Oracle) (D : Design) (hflat : D.top.flatExt)
    (hwf : D.WF) (hnames : (D.rules.map (·.2.1)).Nodup) (hO : O.CallDrivenOn D) {c : String}
    (hc : c ∈ D.clocks) {resets : String → Bool}
    (hres : ∀ d ∈ D.resets, resets d.name = true → d.clock = c) (env : TickEnv D.iface)
    (R : D.State O) :
    D.Replays mode O (D.tickSteps mode O c env R resets) R (D.tick mode O c env R resets).1 :=
  oraat_of mode O D (D.top.flatOK_of_flatExt hflat hO)
    (D.top.actsOnClock_of_treeWF (treeWF hwf hc)) (resetsDeclared hwf) hnames hres env R

/-- The kernel events of a tick of a flat design with call-driven externs
run from the state the tick started in to the state it commits
(`oraat_externs`). -/
theorem oraat_externs_run (mode : Mode) (O : Oracle) (D : Design) (hflat : D.top.flatExt)
    (hwf : D.WF) (hnames : (D.rules.map (·.2.1)).Nodup) (hO : O.CallDrivenOn D) {c : String}
    (hc : c ∈ D.clocks) {resets : String → Bool}
    (hres : ∀ d ∈ D.resets, resets d.name = true → d.clock = c) (env : TickEnv D.iface)
    (R : D.State O) :
    D.run mode O (D.tickEvents mode O c env R resets) R = .ok (D.tick mode O c env R resets).1 :=
  (oraat_externs mode O D hflat hwf hnames hO hc hres env R).run

end Design

namespace Module

/-- For a flat module, what its schedule's run reports (the rules that
fired, the outputs read and the inputs taken) is what its steps say. -/
theorem runSchedule_outOK (mode : Mode) (O : Oracle) {I : Interface} (M : Module I)
    (hflat : M.flatExt) (c : String) (env : TickEnv I) (R : M.State O) :
    Body.OutOK env (M.runSchedule mode O c (some env) [] R (Log.empty M))
      (M.tickSteps mode O c env R) := by
  cases M with
  | reg r => exact ⟨rfl, fun m v h => by simp [runSchedule, TickOut.empty] at h,
      fun m h => by simp [runSchedule, TickOut.empty] at h⟩
  | mem m => exact ⟨rfl, fun m v h => by simp [runSchedule, TickOut.empty] at h,
      fun m h => by simp [runSchedule, TickOut.empty] at h⟩
  | extern e J args => exact ⟨rfl, fun m v h => by simp [runSchedule, TickOut.empty] at h,
      fun m h => by simp [runSchedule, TickOut.empty] at h⟩
  | node body children =>
    have hleaf : ∀ j, (children j).isFlatLeaf := by simpa [flatExt] using hflat
    rw [tickSteps_flat mode O c body children hleaf env R]
    simp only [runSchedule]
    exact Body.foldl_runItem_out mode body _ _
      (fun j Rj Lj => by simp only [runSchedule_leaf mode c (children j) (hleaf j)]) env R
      (body.schedule c) _ [] ⟨rfl, fun m v h => by simp [TickOut.empty] at h,
        fun m h => by simp [TickOut.empty] at h⟩

end Module

namespace Design

/-- The rules a flat design's tick reports as fired are, in order, those its
steps fire. Externs allowed, whatever the oracle. -/
theorem tickSteps_fired (mode : Mode) (O : Oracle) (D : Design) (hflat : D.top.flatExt)
    (c : String) (env : TickEnv D.iface) (R : D.State O) (resets : String → Bool) :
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
theorem tickSteps_value (mode : Mode) (O : Oracle) (D : Design) (hflat : D.top.flatExt)
    (c : String) (env : TickEnv D.iface) (R : D.State O) (resets : String → Bool)
    {m : Fin D.iface.values.length} {v : D.iface.values[m].ret.denote}
    (h : (D.tick mode O c env R resets).2.out.values m = some (.ok v)) :
    TickStep.value m (env.values m) v ∈ D.tickSteps mode O c env R resets :=
  List.mem_append_left _ ((Module.runSchedule_outOK mode O D.top hflat c env R).2.1 m v h)

/-- Every input a flat design's tick reports as taken is an action among
its steps, with the argument the environment gave. -/
theorem tickSteps_action (mode : Mode) (O : Oracle) (D : Design) (hflat : D.top.flatExt)
    (c : String) (env : TickEnv D.iface) (R : D.State O) (resets : String → Bool)
    {m : Fin D.iface.actions.length}
    (h : (D.tick mode O c env R resets).2.out.actions m = some (.ok ())) :
    ∃ v, env.actions m = some v ∧ TickStep.action m v ∈ D.tickSteps mode O c env R resets :=
  ((Module.runSchedule_outOK mode O D.top hflat c env R).2.2 m h).imp
    fun _ h => ⟨h.1, List.mem_append_left _ h.2⟩

/-- An output read in a tick is replayed: the read is among the steps, and
returns what it returned in the tick, in the state the steps before it
reach. -/
theorem replays_value {mode : Mode} {O : Oracle} {D : Design} (hflat : D.top.flatExt)
    {c : String} {env : TickEnv D.iface} {R : D.State O} {resets : String → Bool}
    (hrep : D.Replays mode O (D.tickSteps mode O c env R resets) R (D.tick mode O c env R resets).1)
    {m : Fin D.iface.values.length} {v : D.iface.values[m].ret.denote}
    (h : (D.tick mode O c env R resets).2.out.values m = some (.ok v)) :
    ∃ pre post s, D.tickSteps mode O c env R resets = pre ++ .value m (env.values m) v :: post ∧
      D.run mode O (pre.filterMap D.stepEvent) R = .ok s ∧
      D.callValue mode O m (env.values m) s = .ok v := by
  obtain ⟨pre, post, hsplit⟩ := List.append_of_mem (tickSteps_value mode O D hflat c env R resets h)
  rw [hsplit] at hrep
  obtain ⟨s, hs, hv⟩ := hrep.value_of
  exact ⟨pre, post, s, hsplit, hs, hv⟩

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
      D.callValue mode O m (env.values m) s = .ok v :=
  replays_value (D.top.flat_flatExt hflat) (oraat mode O D hflat hwf hnames hc hres env R) h

/-- **The outputs of a tick with externs**, under `oraat_externs`'s
hypotheses: every output the environment reads successfully in a tick
returns the same in the kernel, in the state that the tick's kernel events
before the read reach. -/
theorem oraat_externs_value (mode : Mode) (O : Oracle) (D : Design) (hflat : D.top.flatExt)
    (hwf : D.WF) (hnames : (D.rules.map (·.2.1)).Nodup) (hO : O.CallDrivenOn D) {c : String}
    (hc : c ∈ D.clocks) {resets : String → Bool}
    (hres : ∀ d ∈ D.resets, resets d.name = true → d.clock = c) (env : TickEnv D.iface)
    (R : D.State O) {m : Fin D.iface.values.length} {v : D.iface.values[m].ret.denote}
    (h : (D.tick mode O c env R resets).2.out.values m = some (.ok v)) :
    ∃ pre post s, D.tickSteps mode O c env R resets = pre ++ .value m (env.values m) v :: post ∧
      D.run mode O (pre.filterMap D.stepEvent) R = .ok s ∧
      D.callValue mode O m (env.values m) s = .ok v :=
  replays_value hflat (oraat_externs mode O D hflat hwf hnames hO hc hres env R) h

end Design

end Tuna
