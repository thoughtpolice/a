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
them, all between the levels of resets the tick sets before its schedule
and those it raises after its commit (`Design.levelSteps`), reach the
state the tick commits; and every output the environment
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
- `Design.oraat_core` is the theorem for the schedule and the commit
  (`Design.tickCore`), from any state, and `Design.oraat_of` puts the level
  events around it (`Design.Replays.levels`): a reset level is a leaf no
  rule writes, read as a register is (`Module.value_sim`).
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
register, a memory, or a node with neither children nor rules nor derived
resets, such as a flattening's token (`Module.token`), which has no state
and no log and calls nothing, so its methods only compute. Not an extern,
and not a node with children. -/
def isPlainLeaf : {I : Interface} → Module I → Bool
  | _, reg _ => true
  | _, mem _ => true
  | _, extern _ _ _ => false
  | _, rst _ _ => true
  | _, @node S body _ => S.isEmpty && body.rules.isEmpty && body.derived.isEmpty

/-- Whether the module is flat for the theorem: a node whose children are
all plain leaves (`isPlainLeaf`: no externs, no sub-modules but childless
ones without rules), or a register or a memory on its own. The flattening
of a design without externs is (`Module.flatten_flat`). -/
def flat : {I : Interface} → Module I → Bool
  | _, @node S _ children => (List.finRange S.length).all fun j => (children j).isPlainLeaf
  | _, reg _ => true
  | _, mem _ => true
  | _, extern _ _ _ => false
  | _, rst _ _ => true

/-- Whether the module is a leaf the theorem with externs covers: a plain
leaf (`isPlainLeaf`) or an extern. -/
def isFlatLeaf : {I : Interface} → Module I → Bool
  | _, reg _ => true
  | _, mem _ => true
  | _, extern _ _ _ => true
  | _, rst _ _ => true
  | _, node body children => (node body children).isPlainLeaf

/-- Whether the module is flat for the theorem with externs: a node whose
children are all leaves (`isFlatLeaf`: registers, memories, externs, and
nodes with neither children nor rules), or a register, a memory or an
extern on its own. Every flattening is (`Module.flatten_flatExt`). It is
`Module.IsFlat` without rules or derived resets below the top
(`Module.flatExt_of_isFlat`).
A childless child with rules is excluded: the kernel fires its rule `r` by
its path, `q.r`, which the rule names of the theorem's hypothesis do not
keep apart from a rule of the top named `q.r`. -/
def flatExt : {I : Interface} → Module I → Bool
  | _, @node S _ children => (List.finRange S.length).all fun j => (children j).isFlatLeaf
  | _, reg _ => true
  | _, mem _ => true
  | _, extern _ _ _ => true
  | _, rst _ _ => true

/-- What the proof needs of a leaf (`isFlatLeaf`) under the oracle `O`: an
extern's meaning changes its state only through its calls
(`Denot.CallDriven`); a node has neither children nor rules. -/
def LeafOK (O : Oracle) : {I : Interface} → Module I → Prop
  | _, reg _ => True
  | _, mem _ => True
  | _, extern e I args => (O.denot e I args).CallDriven
  | _, rst _ _ => True
  | _, node body children => (node body children).isPlainLeaf = true

/-- What the proof needs of a flat module (`flatExt`) under the oracle `O`:
a node whose children are leaves that satisfy `LeafOK`, or such a leaf on
its own. -/
def FlatOK (O : Oracle) : {I : Interface} → Module I → Prop
  | _, node _ children => ∀ j, LeafOK O (children j)
  | _, reg _ => True
  | _, mem _ => True
  | _, extern e I args => (O.denot e I args).CallDriven
  | _, rst _ _ => True

/-- Every register of the tree, whose ports are connected to those of
`rdecls` by `σ`, has its reset, if it has one, connected to one of the
resets `rdecls` (the reset ports and the derived resets of the module the
tree is in) on the clock its own clock is connected to, and to no reset
of that name on another clock, the children of a node through their
bindings (`Body.binds`): what well-formedness says about resets
(`Module.resetsDeclared_of_problems`), and what makes the resets of a
tick, which reset the registers on the tick's clock only, the
kernel's. -/
def ResetsDeclared (rdecls : List ResetPort) :
    Binding → List String → {I : Interface} → Module I → Prop
  | σ, _, _, reg r =>
    ∀ rs, r.reset = some rs → ∀ d ∈ rdecls, d.name = σ.reset rs → d.clock = σ.clock r.clock
  | _, _, _, mem _ => True
  | _, _, _, extern _ _ _ => True
  | _, _, _, rst _ _ => True
  | σ, path, _, @node S body children =>
    ∀ j, ResetsDeclared rdecls ((σ.withDerived path body.derivedNames).comp (body.binds j))
      (path ++ [S[j].1]) (children j)

/-- Every reset of `rdecls` named `name` is on `clock`. -/
def Determines (rdecls : List ResetPort) (name clock : String) : Prop :=
  ∀ d ∈ rdecls, d.name = name → d.clock = clock

/-- Every derived reset of the tree at `path`, whose ports are connected to
those of `rdecls` by `σ`, is determined in `rdecls` by its name, its path
joined with dots as a flattening names it, to be on the clock its own
clock is connected to (`Determines`), the children of a node through
their bindings as `ResetsDeclared` takes them: what the flattening's
reset namespace says of the derived resets it hoists. -/
def DerivedDeclared (rdecls : List ResetPort) :
    Binding → List String → {I : Interface} → Module I → Prop
  | σ, path, _, @node S body children =>
    (∀ d ∈ body.derived, Determines rdecls (String.intercalate "." (path ++ [d.name]))
      (σ.clock d.clock)) ∧
    ∀ j, DerivedDeclared rdecls ((σ.withDerived path body.derivedNames).comp (body.binds j))
      (path ++ [S[j].1]) (children j)
  | _, _, _, reg _ => True
  | _, _, _, mem _ => True
  | _, _, _, extern _ _ _ => True
  | _, _, _, rst _ _ => True

/-- The resets of a module's reset namespace as reset ports: a node's
ports and derived resets (`Body.resetSpace`), a leaf's ports. -/
def resetSpace : {I : Interface} → Module I → List ResetPort
  | _, node body _ => body.resetSpace.resets
  | _, reg r => r.iface.resets
  | _, mem m => m.iface.resets
  | _, extern _ I _ => I.resets
  | _, rst _ clock => (Interface.resetLevel clock).resets

/-- A register's reset, connected by `σ`, is asserted by `P` only if the
register is on `c`, through `σ`: what makes a tick's commit of `c` and the
kernel's reset agree on a register of another clock. Nothing of the
other modules. -/
def RegResetsOn (P : String → Bool) (σ : Binding) (c : String) : {I : Interface} → Module I → Prop
  | _, reg r => ∀ rs, r.reset = some rs → P (σ.reset rs) = true → σ.clock r.clock = c
  | _, mem _ => True
  | _, extern _ _ _ => True
  | _, rst _ _ => True
  | _, node _ _ => True

/-- The state the kernel reaches from `R` by running, one at a time, the
rules whose writes the cycle log `L` records: a register's latest write, a
memory's port-0 write then its port-1 write. At an extern, its recorded
calls in method order; a reset level, which no rule changes, as it is; and
at a node, pointwise; only the leaves matter here. -/
def applyLog (O : Oracle) : {I : Interface} → (M : Module I) → M.State O → M.Log → M.State O
  | _, reg _, R, L => RegLog.latest L R
  | _, mem _, R, L => MemLog.apply L R
  | _, extern e I args, R, L => ExternLog.apply (O.denot e I args) L R
  | _, rst _ _, R, _ => R
  | _, node _ children, R, L => fun j => applyLog O (children j) (R j) (L j)

/-- The log records no write. -/
def NoWrites : {I : Interface} → (M : Module I) → M.Log → Prop
  | _, reg r, L => (L : RegLog r.ty).wr0 = none ∧ (L : RegLog r.ty).wr1 = none
  | _, mem m, L => (L : MemLog m).wr0 = none ∧ (L : MemLog m).wr1 = none
  | _, extern _ I _, L => ∀ m, (L : ExternLog I).wr m = none
  | _, rst _ _, _ => True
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
output with an argument and gets `ret`, reset ports and derived resets are
asserted, the level of a reset is set, or the design settles. The steps
other than reads are `Design.Event`s (`Design.stepEvent`). -/
inductive TickStep (I : Interface) where
  | fire (rule : String)
  | action (m : Fin I.actions.length) (arg : I.actions[m].arg.denote)
  | value (m : Fin I.values.length) (arg : I.values[m].arg.denote) (ret : I.values[m].ret.denote)
  | reset (rs ds : List String)
  | level (rs : String) (b : Bool)
  | settle

/-- The rule a step fires, if it fires one. -/
def TickStep.rule? {I : Interface} : TickStep I → Option String
  | .fire name => some name
  | .action _ _ => none
  | .value _ _ _ => none
  | .reset _ _ => none
  | .level _ _ => none
  | .settle => none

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

/-- Every action call in the syntax of `a` is of a method on clock `c`, as
the body whose instances are connected by `binds` sees it: the method's
clock through the instance's binding. -/
def ActsOn {S : Scope} (binds : Fin S.length → Binding) (c : String) {Γ : Ctx} {τ : Ty}
    (a : Action S Γ τ) : Prop :=
  ∀ (j : Fin S.length) (mm : Fin S[j].2.actions.length), (j, mm.val) ∈ a.actionCalls →
    (binds j).clock S[j].2.actions[mm].clock = c

/-- Every child either has no write in `L` or has an action method on
clock `c` through its binding (for a register or a memory, all of them are
on its clock). -/
def ClockOK {S : Scope} {children : (j : Fin S.length) → Module S[j].2}
    (binds : Fin S.length → Binding) (c : String) (L : ChildLog children) : Prop :=
  ∀ j, (children j).NoWrites (L j) ∨
    ∃ mm : Fin S[j].2.actions.length, (binds j).clock S[j].2.actions[mm].clock = c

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
    (∀ i, .rule i ∈ body.schedule c → Body.ActsOn body.binds c body.rules[i].body) ∧
      ∀ m, .action m ∈ body.schedule c → Body.ActsOn body.binds c (body.actions m)
  | _, reg _ => True
  | _, mem _ => True
  | _, extern _ _ _ => True
  | _, rst _ _ => True

/-- What well-formedness says about the schedules of every node of a tree
that a tick of its clock port `c` runs (`Module.treeWF_of_problems`): the
rules and the inputs in the schedule of `c` are on `c`; and the same of
each child for each of its clock ports its binding connects to `c`
(`Binding.ticking`), whose schedules the tick runs. -/
def TreeWF : String → {I : Interface} → Module I → Prop
  | c, _, @node S body children =>
    ((∀ i, .rule i ∈ body.schedule c → body.rules[i].clock = c) ∧
      (∀ m, .action m ∈ body.schedule c → body.iface.actions[m].clock = c)) ∧
    ∀ j, ∀ c' ∈ (body.binds j).ticking S[j].2 c, TreeWF c' (children j)
  | _, _, reg _ => True
  | _, _, mem _ => True
  | _, _, extern _ _ _ => True
  | _, _, rst _ _ => True

/-- What well-formedness says about the clocks of the code of every node of
a tree (`Module.methodsOK_of_problems`): a rule's action calls are on its
clock, and an action method's are on the method's, each through the
callee's binding (`Body.ActsOn`). -/
def MethodsOK : {I : Interface} → Module I → Prop
  | _, @node _ body children =>
    ((∀ i : Fin body.rules.length, Body.ActsOn body.binds body.rules[i].clock body.rules[i].body) ∧
      ∀ m, Body.ActsOn body.binds body.iface.actions[m].clock (body.actions m)) ∧
    ∀ j, MethodsOK (children j)
  | _, reg _ => True
  | _, mem _ => True
  | _, extern _ _ _ => True
  | _, rst _ _ => True

/-- One item of a top node's schedule in a tick of `c`, with the
environment `env`, from the state `R`, as `Module.runSchedule` runs it
(`Module.runSchedule_top`). -/
abbrev topItem (mode : Mode) (O : Oracle) (c : String) {S : Scope} (body : Body S)
    (children : (j : Fin S.length) → Module S[j].2) (env : TickEnv body.iface)
    (R : Body.ChildState O children) (acc : Body.ChildLog children × TickOut body.iface × Fired)
    (item : SchedItem S body.iface body.rules.length) :
    Body.ChildLog children × TickOut body.iface × Fired :=
  body.runItem mode (fun j => invoker mode O S[j].1 (children j))
    (childRun mode O c body.binds children []) (some env) [] R item acc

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
  | _, rst _ _, _, _ => []

end Module

namespace Design

/-- The resets of the design's reset namespace as reset ports: its reset
ports, and its top module's derived resets (`Module.resetSpace`). -/
def resetSpace (D : Design) : List ResetPort := D.top.resetSpace

/-- The kernel event of a step, if it is one: reading an output is not. -/
def stepEvent (D : Design) : TickStep D.iface → Option D.Event
  | .fire name => some (.fire name)
  | .action m arg => some (.action m arg)
  | .value _ _ _ => none
  | .reset rs ds => some (.reset rs ds)
  | .level rs b => some (.level rs b)
  | .settle => some .settle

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
  | reset {rs ds : List String} {s s'' : D.State O} {rest : List (TickStep D.iface)} :
      Replays mode O D rest (D.reset O (fun x => rs.contains x) s (fun x => ds.contains x)) s'' →
        Replays mode O D (.reset rs ds :: rest) s s''
  | level {rs : String} {b : Bool} {s s'' : D.State O} {rest : List (TickStep D.iface)} :
      Replays mode O D rest (D.level O rs b s) s'' →
        Replays mode O D (.level rs b :: rest) s s''
  | settle {s s'' : D.State O} {rest : List (TickStep D.iface)} :
      Replays mode O D rest (D.settle O s) s'' → Replays mode O D (.settle :: rest) s s''

/-- The step asserting the reset ports `rs` and the derived resets `ds`
together, if there are any. -/
def resetSteps {I : Interface} (rs ds : List String) : List (TickStep I) :=
  if rs.isEmpty && ds.isEmpty then [] else [.reset rs ds]

/-- The steps settling the design: a `settle` for each pass of
`Design.settleAll`, `settlePasses` of them (none for a design without
derived resets), each a kernel event of its own (`Design.Event.settle`,
one pass). -/
def settleSteps (D : Design) : List (TickStep D.iface) :=
  List.replicate D.settlePasses .settle

/-- The levels `ls` set in order, as steps. -/
def levelSteps {I : Interface} (ls : List (String × Bool)) : List (TickStep I) :=
  ls.map fun l => .level l.1 l.2

/-- The kernel steps the schedule and the commit of a tick of clock `c`
stand for, from the state `s` the schedule reads (`Design.tickCore`):
those of the top module's schedule (`Module.tickSteps`), then, if the tick
samples any reset, one step asserting the reset ports it samples
(`Design.sampledResets`) and the derived resets of `c` whose conditions
hold on `s` (`Module.derivedAssertedNames`), together, as its commit
does. The derived resets are named: the commit reads their conditions on
`s`, the state the rules started from, not on the one the rules before
the step leave. -/
def tickStepsCore (mode : Mode) (O : Oracle) (D : Design) (c : String) (env : TickEnv D.iface)
    (s : D.State O) (resets : String → Bool := fun _ => false) : List (TickStep D.iface) :=
  D.top.tickSteps mode O c env s ++
    resetSteps (D.sampledResets c resets) (D.top.derivedAssertedNames O (fun c' _ => c' == c) s)

/-- The kernel steps a tick of clock `c` from `s` stands for: the levels of
the resets of `c` that it sets before its schedule (`sampledLevels`) and
the settles (`settleSteps`, a pass each), the steps of its schedule and
commit from the state they reach (`tickStepsCore`), then the levels of
the asynchronous resets it asserts raised (`raisedLevels`) and the
settles again. -/
def tickSteps (mode : Mode) (O : Oracle) (D : Design) (c : String) (env : TickEnv D.iface)
    (s : D.State O) (resets : String → Bool := fun _ => false) : List (TickStep D.iface) :=
  levelSteps (D.sampledLevels c resets) ++ D.settleSteps ++
    D.tickStepsCore mode O c env (D.settleAll O (D.setLevels O (D.sampledLevels c resets) s))
      resets ++
    levelSteps (D.raisedLevels c resets) ++ D.settleSteps

/-- The kernel events of `tickSteps`: the levels the tick sets and the
settles, then in schedule order a `fire` for every rule that fired and an
`action` for every input driven successfully, then a `reset` of the resets
it samples, if any, and the levels it raises and the settles; the settles,
one per pass (`Design.settlePasses`). -/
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
  intro ρ ℓ α β αk v ℓ' α' β' h
  -- One case per equation of `cycleEval`. Those that fail, return a value or
  -- call a child (there is none) are immediate; the others chain the
  -- induction hypotheses (over the empty scope `grind` does not see through
  -- `eval`'s matches there).
  fun_induction cycleEval mode inv R L a ρ ℓ α β generalizing ℓ' α' β'
  all_goals try (cases h; done)
  all_goals try (cases h; exact ⟨rfl, rfl, rfl⟩)
  all_goals try exact (‹Fin ([] : Scope).length›).elim0
  · -- `let`
    rename_i he ihe ihb
    obtain ⟨rfl, rfl, h₁⟩ := ihe _ _ _ _ he
    obtain ⟨rfl, rfl, h₂⟩ := ihb _ _ _ _ h
    rw [eval]; simp only [h₁, h₂, and_self]
  · -- `seq`
    rename_i ha iha ihb
    obtain ⟨rfl, rfl, h₁⟩ := iha _ _ _ _ ha
    obtain ⟨rfl, rfl, h₂⟩ := ihb _ _ _ _ h
    rw [eval]; simp only [h₁, h₂, and_self]
  · -- `ite` taking the `then` branch
    rename_i hc ihc iht
    obtain ⟨rfl, rfl, h₁⟩ := ihc _ _ _ _ hc
    obtain ⟨rfl, rfl, h₂⟩ := iht _ _ _ _ h
    rw [eval]; simp only [h₁, ↓reduceIte, h₂, and_self]
  · -- `ite` taking the `else` branch
    rename_i hc hv ihc ihe
    obtain ⟨rfl, rfl, h₁⟩ := ihc _ _ _ _ hc
    obtain ⟨rfl, rfl, h₂⟩ := ihe _ _ _ _ h
    rw [eval]; simp only [h₁, hv, ↓reduceIte, h₂, and_self]
  · -- `unop`
    rename_i ha iha
    cases h
    obtain ⟨rfl, rfl, h₁⟩ := iha _ _ _ _ ha
    rw [eval]; simp only [h₁, and_self]
  · -- `binop`
    rename_i ha _ _ _ _ hb iha ihb
    cases h
    obtain ⟨rfl, rfl, h₁⟩ := iha _ _ _ _ ha
    obtain ⟨rfl, rfl, h₂⟩ := ihb _ _ _ _ hb
    rw [eval]; simp only [h₁, h₂, and_self]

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
      simp [Ne.symm hkm]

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
  | _, rst _ _ => trivial
  | _, node _ children => fun j => noWrites_empty (children j)

/-- A plain leaf that is a node has no children. -/
theorem scope_nil {S : Scope} {body : Body S} {children : (j : Fin S.length) → Module S[j].2}
    (h : (node body children).isPlainLeaf) : S = [] := by
  simp only [isPlainLeaf, Bool.and_eq_true, List.isEmpty_iff] at h
  exact h.1.1

/-- A plain leaf is a leaf the proof takes, under every oracle. -/
theorem isPlainLeaf_leafOK {I : Interface} (M : Module I) (h : M.isPlainLeaf) : M.LeafOK O := by
  cases M with
  | reg r => trivial
  | mem m => trivial
  | extern e J args => simp [isPlainLeaf] at h
  | rst _ _ => trivial
  | node body children => exact h

theorem leafOK_isFlatLeaf {I : Interface} (M : Module I) (h : M.LeafOK O) : M.isFlatLeaf := by
  cases M with
  | reg _ | mem _ | extern _ _ _ | rst _ _ => rfl
  | node body children => exact h

/-- A leaf whose externs are call-driven is a leaf the proof takes. -/
theorem leafOK_of_isFlatLeaf {I : Interface} (M : Module I) (h : M.isFlatLeaf)
    (hO : ∀ p e J args, (p, e, J, args) ∈ M.externs → (O.denot e J args).CallDriven) : M.LeafOK O := by
  cases M with
  | reg r => trivial
  | mem m => trivial
  | extern e _ args => exact hO [] e I args (List.mem_singleton_self _)
  | rst _ _ => trivial
  | node body children => exact h

/-- A flat module without externs is a flat module the proof takes, under
every oracle. -/
theorem flat_flatOK {I : Interface} (M : Module I) (h : M.flat) : M.FlatOK O := by
  cases M with
  | reg r => trivial
  | mem m => trivial
  | extern e J args => simp [flat] at h
  | rst _ _ => trivial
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
  | rst _ _ => trivial
  | @node S body children =>
    simp only [flatExt, List.all_eq_true, List.mem_finRange, true_implies] at h
    refine fun j => leafOK_of_isFlatLeaf (children j) (h j) fun p e J args hm =>
      hO (S[j].1 :: p) e J args ?_
    simp only [externs, List.mem_flatMap, List.mem_finRange, true_and, List.mem_map]
    exact ⟨j, (p, e, J, args), hm, rfl⟩

theorem flatOK_flatExt {I : Interface} (M : Module I) (h : M.FlatOK O) : M.flatExt := by
  cases M with
  | reg _ | mem _ | extern _ _ _ | rst _ _ => rfl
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
  | rst _ _ => rfl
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
  | rst _ _ => trivial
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
  | rst _ _ => rfl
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
    split_ok h
    split_ok h
    rename_i hany _ r hr
    cases h
    have hnone := (ExternLog.anyAction_eq_false L).mp (by simpa using hany)
    refine ⟨?_, ExternLog.apply_congr _ (fun _ => rfl) R, fun h k => h k⟩
    show (O.denot e I args).value m (ExternLog.apply (O.denot e I args) L R) v = _
    rwa [ExternLog.apply_of_none _ _ _ hnone]
  case node S body children =>
    -- A childless node's method calls nothing: it computes the same in the kernel.
    obtain rfl := scope_nil (body := body) (children := children) hM
    simp only [invoker] at h
    split_ok h
    rename_i _ _ hcv
    cases h
    simp only [Body.cycleValue] at hcv
    split at hcv <;> try (cases hcv; done)
    split at hcv <;> try (cases hcv; done)
    rename_i he _ _
    cases hcv
    obtain ⟨-, -, hk⟩ := Body.cycleEval_nil mode _ R L (fun j => (children j).denot mode O)
      (applyLog O (node body children) R L) (body.values m) _ _ _ _ (fun _ => none) _ _ _ _ he
    refine ⟨?_, funext fun j => j.elim0, fun _ j => j.elim0⟩
    show body.runValue mode (fun j => (children j).denot mode O) m _ v = _
    simp only [Body.runValue, hk]
    rfl
  case rst rs clock =>
    -- A level reads the state, which no rule changes, and records nothing.
    obtain ⟨_ | k, hk⟩ := m
    · simp only [invoker, rstInvoker] at h
      cases h
      exact ⟨rfl, rfl, id⟩
    · exact absurd hk (by simp [Interface.resetLevel])
  case reg r =>
    -- `rd0` succeeds only before any write and `rd1` only before a port-1
    -- write: the kernel reads what the earlier writes left.
    obtain ⟨r0, r1, w0, w1⟩ := L
    ports m
    all_goals simp only [invoker, regInvoker, RegLog.read0, RegLog.read1] at h <;>
      split at h <;> cases h <;>
      simp_all [Reg.denot, applyLog, RegLog.latest, Log.append, RegLog.append, NoWrites] <;> grind
  case mem mm =>
    -- As for a register, `rd1` reading what the earlier port-0 write left (`forward`).
    obtain ⟨r0, r1, _ | ⟨a, d⟩, w1⟩ := L
    all_goals ports m
    all_goals simp only [invoker, memInvoker, MemLog.read0, MemLog.read1] at h <;>
      split at h <;> cases h <;>
      simp_all [Mem.denot, applyLog, MemLog.apply, Log.append, MemLog.append, MemLog.forward,
        NoWrites] <;> grind [Mem.update]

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
    -- A childless node's method calls nothing: it computes the same in the kernel.
    obtain rfl := scope_nil (body := body) (children := children) hM
    simp only [invoker] at h
    split_ok h
    rename_i _ _ hca
    cases h
    simp only [Body.cycleAction] at hca
    split at hca <;> try (cases hca; done)
    rename_i he
    cases hca
    obtain ⟨-, -, hk⟩ := Body.cycleEval_nil mode _ R L (fun j => (children j).denot mode O)
      (applyLog O (node body children) R L) (body.actions m) _ _ _ _ (fun _ => none) _ _ _ _ he
    show body.runAction mode (fun j => (children j).denot mode O) m _ v = _
    simp only [Body.runAction, hk]
    exact congrArg Except.ok (funext fun j => j.elim0)
  case rst rs clock => exact absurd m.isLt (by simp [Interface.resetLevel])
  case reg r =>
    -- `wr0` succeeds only before any write and any `rd1`, `wr1` only before
    -- a port-1 write: the kernel's write is the one the log records last.
    obtain ⟨s0, s1, _, _⟩ := ℓ
    obtain ⟨rfl, rfl⟩ := hℓ
    ports m
    all_goals simp only [invoker, regInvoker, RegLog.write0, RegLog.write1] at h <;>
      split at h <;> cases h <;>
      simp_all [Reg.denot, applyLog, RegLog.latest, Log.append, RegLog.append] <;> grind
  case mem mm =>
    -- As for a register.
    obtain ⟨s0, s1, _, _⟩ := ℓ
    obtain ⟨rfl, rfl⟩ := hℓ
    ports m
    all_goals simp only [invoker, memInvoker, MemLog.write0, MemLog.write1] at h <;>
      split at h <;> cases h <;>
      simp_all [Mem.denot, Mem.write, applyLog, MemLog.apply, Log.append, MemLog.append]

/-- A leaf has no rules, so it has no schedule to speak of
(`Module.runSchedule_rules_nil`). -/
theorem rules_nil_of_isFlatLeaf {I : Interface} (M : Module I) (hM : M.isFlatLeaf) :
    M.rules = [] := by
  cases M with
  | reg _ | mem _ | extern _ _ _ | rst _ _ => rfl
  | @node S body children =>
    have hr : body.rules = [] := by
      simp only [isFlatLeaf, isPlainLeaf, Bool.and_eq_true, List.isEmpty_iff] at hM
      exact hM.1.2
    obtain rfl := scope_nil (body := body) (children := children) hM
    simp [rules, hr]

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
  intro ρ ℓ α β αk v ℓ' α' β' hP h
  -- One case per equation of `cycleEval` and per outcome of each call it
  -- makes; `grind` closes every case but the method calls.
  fun_induction cycleEval mode (fun j => (children j).invoker mode O S[j].1) R L a ρ ℓ α β
    generalizing αk ℓ' α' β'
  all_goals try grind only [eval]
  · -- A value call that succeeded: the leaf reads in the kernel what it reads in the cycle.
    rename_i j m arg ρ ℓ α β v₁ ℓ₁ α₁ β₁ he hβ ℓj r hv ih
    cases h
    obtain ⟨αk₁, hk₁, hP₁⟩ := ih _ _ _ _ _ hP he
    obtain ⟨hval, happ, hnw⟩ :=
      Module.value_sim mode S[j].1 (children j) (hleaf j) m v₁ (R j) (L j) (ℓ₁ j) ℓj _ hv
    refine ⟨αk₁, by simp only [eval, hk₁, hβ, ↓reduceIte, applyLog, hval], ?_⟩
    unfold Pending at hP₁ ⊢
    grind
  · -- An action call that succeeded: the kernel's call leaves what the cycle's log gives.
    rename_i j m arg ρ ℓ α β v₁ ℓ₁ α₁ β₁ he hjα ℓj hact ih
    cases h
    obtain ⟨αk₁, hk₁, hP₁⟩ := ih _ _ _ _ _ hP he
    have hnone : αk₁ j = none :=
      Option.eq_none_iff_forall_ne_some.mpr fun s hs => hjα ((hP₁ j).2 s hs).1
    have hk := Module.action_sim mode S[j].1 (children j) (hleaf j) m v₁ (R j) (L j) (ℓ₁ j) ℓj
      ((hP₁ j).1 hnone).2 hact
    refine ⟨updateAt αk₁ j (some ((children j).applyLog O (R j) ((L j).append ℓj))),
      by simp only [eval, hk₁, hnone, applyLog, hk], ?_⟩
    unfold Pending at hP₁ ⊢
    grind

/-- What `runRule_sim` and `runAction_sim` share: a body that succeeds in
the cycle semantics with nothing called yet succeeds in the kernel with the
same value, its commit is the state its log gives after `L`, and it writes
only instances it calls an action method of in its syntax. -/
private theorem eval_commit_sim (mode : Mode) (hleaf : ∀ j, (children j).LeafOK O)
    (R : ChildState O children) (L : ChildLog children) {Γ : Ctx} {τ : Ty} (a : Action S Γ τ)
    (ρ : Env Γ) {v : τ.denote} {ℓ : ChildLog children} {α : List (Fin S.length)}
    {β : Called S}
    (h : cycleEval mode (fun j => (children j).invoker mode O S[j].1) R L a ρ ChildLog.empty
      [] [] = .ok (v, ℓ, α, β)) :
    ∃ αk, eval mode (fun j => (children j).denot mode O) (applyLog O R L) a ρ (fun _ => none)
        [] = .ok (v, αk, β) ∧
      commit (applyLog O R L) αk = applyLog O R (L.append ℓ) ∧
      ∀ j, (children j).NoWrites (ℓ j) ∨
        ∃ mm : Fin S[j].2.actions.length, (j, mm.val) ∈ a.actionCalls := by
  obtain ⟨αk, hk, hP⟩ := cycleEval_sim mode hleaf R L a ρ ChildLog.empty [] []
    (fun _ => none) v ℓ α β (pending_empty mode R L) h
  have hα := cycleEval_alpha mode _ R L a ρ ChildLog.empty [] [] v ℓ α β h
  -- A child the body did not write keeps its state and has no write in `ℓ`;
  -- a written one is in α, so the body calls one of its action methods.
  refine ⟨αk, hk, funext fun j => ?_, fun j => ?_⟩ <;> have := hP j
  · have := Module.applyLog_append_noWrites (children j) (hleaf j) (R j) (L j) (ℓ := ℓ j)
    cases hj : αk j <;> grind [commit, applyLog, ChildLog.append]
  · have := hα j
    cases hj : αk j <;> grind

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
  obtain ⟨αk, hk, hc, hw⟩ := eval_commit_sim mode hleaf R L r.body .nil h
  exact ⟨by simp only [runRule, hk, hc], hw⟩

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
  split_ok h
  rename_i he
  cases h
  obtain ⟨αk, hk, hc, hw⟩ := eval_commit_sim mode hleaf R L (body.actions m) _ he
  exact ⟨by simp only [runAction, hk, hc], hw⟩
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
  split_ok h
  split_ok h
  rename_i v ℓ₁ α₁ β₁ he _ hfirst
  cases h
  obtain ⟨αk, hk, hP⟩ := cycleEval_sim mode hleaf R L (body.values m) _ ChildLog.empty [] []
    (fun _ => none) _ _ _ _ (pending_empty mode R L) he
  -- The body called no action method (`firstCalled`), so the kernel wrote
  -- no child either.
  have hnone : ∀ j, αk j = none := fun j =>
    Option.eq_none_iff_forall_ne_some.mpr fun s hs => by
      have := List.find?_eq_none.mp hfirst j (List.mem_finRange j)
      simp [((hP j).2 s hs).1] at this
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
  | level _ ih => exact .level (ih h₂)
  | settle _ ih => exact .settle (ih h₂)

/-- The events of a replayed run run in the kernel. -/
theorem run {steps : List (TickStep D.iface)} {s s' : D.State O}
    (h : Replays mode O D steps s s') : D.run mode O (steps.filterMap D.stepEvent) s = .ok s' := by
  induction h with
  | nil => rfl
  | fire hf _ ih => simp only [List.filterMap_cons, stepEvent, Design.run, Design.step, hf, ih]
  | action ha _ ih => simp only [List.filterMap_cons, stepEvent, Design.run, Design.step, ha, ih]
  | value _ _ ih => simpa only [List.filterMap_cons, stepEvent] using ih
  | reset _ ih => simp only [List.filterMap_cons, stepEvent, Design.run, Design.step, ih]
  | level _ ih => simp only [List.filterMap_cons, stepEvent, Design.run, Design.step, ih]
  | settle _ ih => simp only [List.filterMap_cons, stepEvent, Design.run, Design.step, ih]

/-- Asserting the reset ports `rs` and the derived resets `ds` together,
if there are any (`resetSteps`): asserting none changes nothing
(`Module.reset_none`). -/
theorem resetSteps (rs ds : List String) (s : D.State O) :
    Replays mode O D (Design.resetSteps rs ds) s
      (D.reset O (fun x => rs.contains x) s (fun x => ds.contains x)) := by
  unfold Design.resetSteps
  split
  · rename_i h
    simp only [Bool.and_eq_true, List.isEmpty_iff] at h
    obtain ⟨rfl, rfl⟩ := h
    exact (congrArg (Replays mode O D [] s) (Module.reset_none D.top s)).mpr (.nil s)
  · exact .reset (.nil _)

/-- Settling the design (`settleSteps`), one `settle` a pass, the last
pass after the ones before it. -/
theorem settleSteps (s : D.State O) : Replays mode O D D.settleSteps s (D.settleAll O s) := by
  unfold Design.settleSteps Design.settleAll
  generalize D.settlePasses = n
  induction n with
  | zero => exact .nil s
  | succ n ih =>
    rw [List.replicate_succ']
    exact ih.append (.settle (.nil _))

/-- Setting levels one after the other (`Design.setLevels`). -/
theorem levels (ls : List (String × Bool)) (s : D.State O) :
    Replays mode O D (levelSteps ls) s (D.setLevels O ls s) := by
  induction ls generalizing s with
  | nil => exact .nil s
  | cons l ls ih => exact .level (ih _)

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
    -- The read is further on: the first step runs (or reads) as the kernel does.
    cases h <;> rename_i h <;> obtain ⟨s', hr, hv⟩ := ih h <;>
      exact ⟨s', by simp_all [List.filterMap_cons, stepEvent, Design.run, Design.step], hv⟩

end Replays

end Design

/-! ## The steps of a tick -/

@[simp] theorem Fired.fired_append (a b : Fired) : (a ++ b).fired = a.fired ++ b.fired := rfl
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
  -- An `inst` item puts back the log its child's schedule leaves alone;
  -- every other item extends the log as `stepItem` does.
  cases item
  case inst j => have := hsub j (R j) (L j); grind [runItem, stepItem]
  all_goals cases env <;> grind [runItem, stepItem]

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
  unfold OutOK at h ⊢
  -- One case per equation of `runItem` and per outcome of the call it makes.
  generalize henv : some env = oenv
  fun_cases runItem mode body inv sub oenv [] R item acc <;>
    simp only [stepItem, *] <;> grind [Fired.fire, Fired.fail, Fired.fired_append, Fired.empty,
      TickStep.rule?, String.intercalate_singleton]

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
  rw [Module.runSchedule_node]
  exact foldl_runItem_fst mode body _ _
    (fun j Rj Lj => by rw [Module.childRun_rules_nil mode O c body.binds children path j
      (Module.rules_nil_of_isFlatLeaf _ (hleaf j))]) env path R _ _
/-- A log on clock `c` stays on `c` after a body's log `ℓ` when the body
writes only instances it calls an action method of in its syntax
(`runRule_sim`), and calls action methods on `c` only. -/
private theorem ClockOK.append {binds : Fin S.length → Binding} {c : String}
    {L ℓ : ChildLog children} {Γ : Ctx} {τ : Ty}
    {a : Action S Γ τ} (hL : ClockOK binds c L) (hleaf : ∀ j, (children j).LeafOK O)
    (hw : ∀ j, (children j).NoWrites (ℓ j) ∨
      ∃ mm : Fin S[j].2.actions.length, (j, mm.val) ∈ a.actionCalls)
    (ha : ActsOn binds c a) : ClockOK binds c (L.append ℓ) := fun j => by
  rcases hL j with h1 | h1
  · rcases hw j with h2 | ⟨mm, hmm⟩
    · exact .inl (Module.noWrites_append _ (hleaf j) h1 h2)
    · exact .inr ⟨mm, ha j mm hmm⟩
  · exact .inr h1

/-- One item of a flat module's schedule, as `stepItem` runs it, replays
in the kernel from the state the earlier items left, provided its rules
and its input write only on clock `c`; afterwards, every child still
either has no write or is on `c`. -/
theorem stepItem_sim (mode : Mode) (dname : String) (body : Body S) (hleaf : ∀ j, (children j).LeafOK O)
    (hfire : ∀ (i : Fin body.rules.length) (s : (Module.node body children).State O),
      Design.fire mode O ⟨dname, body.iface, .node body children⟩
        body.rules[i].name s = runRule mode (fun j => (children j).denot mode O) body.rules[i] s)
    (c : String) (env : Option (TickEnv body.iface)) (R : ChildState O children)
    (item : SchedItem S body.iface body.rules.length) (L : ChildLog children)
    (hr : ∀ i, item = .rule i → ActsOn body.binds c body.rules[i].body)
    (ha : ∀ m, item = .action m → ActsOn body.binds c (body.actions m))
    (hL : ClockOK body.binds c L) :
    Design.Replays mode O ⟨dname, body.iface, .node body children⟩
        (body.stepItem mode (fun j => (children j).invoker mode O S[j].1) env R item L).1
        (applyLog O R L)
        (applyLog O R (body.stepItem mode (fun j => (children j).invoker mode O S[j].1) env R
          item L).2) ∧
      ClockOK body.binds c
        (body.stepItem mode (fun j => (children j).invoker mode O S[j].1) env R item L).2 := by
  -- One case per equation of `stepItem` and per outcome of the call it
  -- makes; nothing happens where the call fails or there is no call.
  fun_cases stepItem mode body (fun j => (children j).invoker mode O S[j].1) env R item L
  all_goals try exact ⟨.nil _, hL⟩
  · -- A rule that succeeded fires in the kernel (`runRule_sim`).
    rename_i i _ ℓ _ _ h
    obtain ⟨hrun, hw⟩ := runRule_sim mode hleaf R L body.rules[i] h
    exact ⟨.fire ((hfire i _).trans hrun) (.nil _), hL.append hleaf hw (hr i rfl)⟩
  · -- An output read successfully returns the same in the kernel and writes nothing.
    rename_i m e ℓ x h
    obtain ⟨hrun, hw⟩ := runValue_sim mode body hleaf R L m (e.values m) h
    have happ : applyLog O R (L.append ℓ) = applyLog O R L :=
      funext fun j => Module.applyLog_append_noWrites _ (hleaf j) _ _ (hw j)
    dsimp only
    rw [happ]
    exact ⟨.value hrun (.nil _), fun j =>
      (hL j).imp_left fun h1 => Module.noWrites_append _ (hleaf j) h1 (hw j)⟩
  · -- An input taken successfully is the kernel's call (`runAction_sim`).
    rename_i m e v _ ℓ h
    obtain ⟨hrun, hw⟩ := runAction_sim mode body hleaf R L m v h
    exact ⟨.action hrun (.nil _), hL.append hleaf hw (ha m rfl)⟩

/-- A flat module's schedule, as `stepSchedule` runs it, replays in the
kernel item by item (`stepItem_sim`). -/
theorem stepSchedule_sim (mode : Mode) (dname : String) (body : Body S) (hleaf : ∀ j, (children j).LeafOK O)
    (hfire : ∀ (i : Fin body.rules.length) (s : (Module.node body children).State O),
      Design.fire mode O ⟨dname, body.iface, .node body children⟩
        body.rules[i].name s = runRule mode (fun j => (children j).denot mode O) body.rules[i] s)
    (c : String) (env : Option (TickEnv body.iface)) (R : ChildState O children) :
    ∀ (items : List (SchedItem S body.iface body.rules.length)) (L : ChildLog children),
      (∀ i, .rule i ∈ items → ActsOn body.binds c body.rules[i].body) →
      (∀ m, .action m ∈ items → ActsOn body.binds c (body.actions m)) →
      ClockOK body.binds c L →
      Design.Replays mode O ⟨dname, body.iface, .node body children⟩
          (body.stepSchedule mode (fun j => (children j).invoker mode O S[j].1) env R items L).1
          (applyLog O R L)
          (applyLog O R (body.stepSchedule mode (fun j => (children j).invoker mode O S[j].1) env R
            items L).2) ∧
        ClockOK body.binds c
          (body.stepSchedule mode (fun j => (children j).invoker mode O S[j].1) env R items L).2
  | [], L, _, _, hL => ⟨.nil _, hL⟩
  | item :: items, L, hr, ha, hL => by
    obtain ⟨h₁, hL₁⟩ := stepItem_sim mode dname body hleaf hfire c env R item L
      (fun i h => hr i (h ▸ List.mem_cons_self)) (fun m h => ha m (h ▸ List.mem_cons_self)) hL
    obtain ⟨h₂, hL₂⟩ := stepSchedule_sim mode dname body hleaf hfire c env R items _
      (fun i h => hr i (List.mem_cons_of_mem _ h)) (fun m h => ha m (List.mem_cons_of_mem _ h))
      hL₁
    exact ⟨h₁.append h₂, hL₂⟩

end Body

/-! ## The steps, read off the tick -/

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
  -- A rule that succeeds adds itself, an `inst` item its child's rules, and
  -- every other outcome nothing.
  fun_cases runItem mode body inv sub env path R item acc <;>
    first | exact ⟨_, rfl⟩ | exact ⟨[], (List.append_nil _).symm⟩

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
  -- One case per equation of `runItem` and per outcome of the call it makes.
  generalize henv : some env = oenv
  fun_cases runItem mode body inv sub oenv [] R item acc <;>
    simp only [stepItem, *] <;> grind [itemSteps, Fired.fire, Fired.fail, Fired.fired_append,
      Fired.empty, String.intercalate_singleton]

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
    (fun j Rj Lj => childRun_rules_nil mode O c body.binds children [] j
      (rules_nil_of_isFlatLeaf _ (hleaf j)) Rj Lj) env R _ _

end Module

/-! ## Commit and resets -/

namespace Module

variable {O : Oracle}

/-- A fold that changes nothing. -/
theorem foldl_id {α β : Type _} : ∀ (l : List α) (b : β), l.foldl (fun b _ => b) b = b
  | [], _ => rfl
  | _ :: l, b => foldl_id l b

/-- A reset port of `c` that the tick samples is asserted (`Design.sampledResets`). -/
theorem sampledPred_asserted (D : Design) {c : String} {resets : String → Bool} {x : String}
    (h : D.sampledPred c resets x = true) : resets x = true := by
  simp only [Design.sampledPred, Design.sampledResets, List.contains_iff_mem, List.mem_map,
    List.mem_filter, Bool.and_eq_true, beq_iff_eq] at h
  obtain ⟨d, ⟨-, -, hd⟩, rfl⟩ := h
  exact hd

/-- When every asserted reset port is on `c`, a declared reset port is
sampled by a tick of `c` exactly when it is asserted. -/
theorem sampledPred_iff (D : Design) {c : String} {resets : String → Bool}
    (hres : ∀ d ∈ D.resets, resets d.name = true → d.clock = c) {d : ResetPort}
    (hd : d ∈ D.resets) : D.sampledPred c resets d.name = resets d.name := by
  cases h : resets d.name
  · cases h' : D.sampledPred c resets d.name
    · rfl
    · exact absurd (sampledPred_asserted D h') (by simp [h])
  · simp only [Design.sampledPred, Design.sampledResets, List.contains_iff_mem, List.mem_map,
      List.mem_filter, Bool.and_eq_true, beq_iff_eq]
    exact ⟨d, ⟨hd, hres d hd h, h⟩, rfl⟩

/-- The commit of a leaf, its ports connected to the design's by `σ`, at a
tick of `c` presenting the resets `P` (over the design's reset namespace)
and whose log writes only leaves on that clock: the writes of the log
applied (`applyLog`), then the resets `P`, together, as the kernel's reset
step does, each presented to the leaf through `σ`, whatever derived resets
`ds` names (a leaf has none of its own). At an extern, whatever its
clock: its calls applied, then its tick, which changes nothing
(`Denot.CallDriven`), then its reset ports among the asserted ones, as the
kernel's reset reaches it (`Denot.resetPorts`). A register on another
clock than `c` is not written, and its reset is not among `P`
(`RegResetsOn`). -/
theorem commit_leaf {c : String} (P ds : String → Bool) (σ : Binding)
    {I : Interface} (M : Module I) (hM : M.LeafOK O) (hP : M.RegResetsOn P σ c)
    (R : M.State O) (L : M.Log)
    (hw : M.NoWrites L ∨ ∃ mm : Fin I.actions.length, σ.clock I.actions[mm].clock = c) :
    M.commit O (fun x => σ.clock x == c) (fun x => P (σ.reset x)) R L =
      M.reset O (fun x => P (σ.reset x)) ds (M.applyLog O R L) := by
  cases M
  case extern e args =>
    have hd : (O.denot e I args).CallDriven := hM
    show (O.denot e I args).resetPorts (fun x => P (σ.reset x))
        ((O.denot e I args).tick (fun x => σ.clock x == c)
          (ExternLog.apply (O.denot e I args) L R)) =
      (O.denot e I args).resetPorts (fun x => P (σ.reset x))
        (ExternLog.apply (O.denot e I args) L R)
    rw [hd.tick]
  case node S body children =>
    obtain rfl := scope_nil (body := body) (children := children) hM
    funext j; exact j.elim0
  case rst rs clock => rfl
  case reg r =>
    have hreg : ∀ rs, r.reset = some rs → P (σ.reset rs) = true → σ.clock r.clock = c := hP
    by_cases hrc : σ.clock r.clock = c
    · -- On `c`: the register's reset, if asserted, or its latest write.
      simp only [commit, commitReg, hrc, beq_self_eq_true, ↓reduceIte]
      show _ = (match r.reset with
        | some x => if P (σ.reset x) = true then r.init else RegLog.latest L R
        | none => RegLog.latest L R)
      rcases r.reset with _ | rs <;> rfl
    · -- On another clock: the log writes nothing (its methods are on the
      -- register's clock), and the register's reset is not asserted.
      have hnw : (reg r).NoWrites L := by
        rcases hw with h | ⟨mm, hmm⟩
        · exact h
        · rcases mm with ⟨_ | _ | k, hk⟩ <;>
            first | exact absurd hmm hrc | (simp [Reg.iface] at hk; omega)
      simp only [commit, commitReg, beq_iff_eq, hrc, ↓reduceIte,
        applyLog_noWrites (reg r) trivial R hnw]
      show R = (match r.reset with
        | some x => if P (σ.reset x) = true then r.init else R
        | none => R)
      rcases hr : r.reset with _ | rs
      · rfl
      · have : P (σ.reset rs) = false := by
          cases h : P (σ.reset rs)
          · rfl
          · exact absurd (hreg rs hr h) hrc
        simp [this]
  case mem m =>
    -- A memory has no reset; on another clock than `c` its log writes nothing.
    simp only [commit, commitMem]
    by_cases hmc : σ.clock m.clock = c
    · simp only [hmc, beq_self_eq_true, ↓reduceIte]
      rfl
    · simp only [beq_iff_eq, hmc, ↓reduceIte]
      have hnw : (mem m).NoWrites L := by
        rcases hw with h | ⟨mm, hmm⟩
        · exact h
        · rcases mm with ⟨_ | _ | k, hk⟩ <;>
            first | exact absurd hmm hmc | (simp [Mem.iface] at hk; omega)
      exact (applyLog_noWrites (mem m) trivial R hnw).symm

/-- A register declared in `rdecls` (`ResetsDeclared`) has its reset
asserted by `P` only on `c` when `P` asserts only resets of `rdecls` on
`c`. -/
theorem regResetsOn_of_declared (rdecls : List ResetPort) (P : String → Bool) (σ : Binding)
    (path : List String) (c : String) {I : Interface} (M : Module I)
    (h : M.ResetsDeclared rdecls σ path)
    (hP : ∀ x, P x = true → ∃ d ∈ rdecls, d.name = x ∧ d.clock = c) : M.RegResetsOn P σ c := by
  cases M with
  | reg r =>
    intro rs hrs hp
    obtain ⟨d, hd, hn, hc⟩ := hP _ hp
    exact (h rs hrs d hd hn).symm.trans hc
  | _ => trivial

/-- A reset port a tick of `c` samples is a reset port of the design on
`c`. -/
theorem sampledPred_on (D : Design) {c : String} {resets : String → Bool} {x : String}
    (h : D.sampledPred c resets x = true) : ∃ d ∈ D.resets, d.name = x ∧ d.clock = c := by
  simp only [Design.sampledPred, Design.sampledResets, List.contains_iff_mem, List.mem_map,
    List.mem_filter, Bool.and_eq_true, beq_iff_eq] at h
  obtain ⟨d, ⟨hd, hc, -⟩, rfl⟩ := h
  exact ⟨d, hd, rfl, hc⟩

/-- A reset the commit of a tick of `c` asserts at a node whose reset ports
are the design's is one of the node's reset namespace on `c`: a reset port
of `c` the tick samples, or a derived reset of `c` whose condition holds. -/
theorem commitResets_on (D : Design) {S : Scope} (body : Body S)
    (children : (j : Fin S.length) → Module S[j].2) (hI : body.iface.resets = D.resets)
    {c : String} {resets : String → Bool} (R : Body.ChildState O children) (x : String)
    (h : commitResets O body children (· == c) (D.sampledPred c resets) R x = true) :
    ∃ d ∈ body.resetSpace.resets, d.name = x ∧ d.clock = c := by
  simp only [commitResets, Body.resetPred] at h
  split at h
  · simp only [Body.derivedAsserted, List.contains_iff_mem, List.mem_map, List.mem_filter,
      Bool.and_eq_true, beq_iff_eq] at h
    obtain ⟨d, ⟨hd, hc, -⟩, rfl⟩ := h
    exact ⟨⟨d.name, d.clock, d.kind, d.polarity⟩,
      List.mem_append_right _ (List.mem_map.mpr ⟨d, hd, rfl⟩), rfl, hc⟩
  · obtain ⟨d, hd, hn, hc⟩ := sampledPred_on D h
    exact ⟨d, List.mem_append_left _ (hI ▸ hd), hn, hc⟩

/-- A leaf of a flat module has no derived resets to assert. -/
theorem derivedAssertedNames_leaf (join : String → ResetKind → Bool) {I : Interface}
    (M : Module I) (hM : M.isFlatLeaf) (s : M.State O) : M.derivedAssertedNames O join s = [] := by
  cases M with
  | reg _ | mem _ | extern _ _ _ | rst _ _ => rfl
  | @node S body children =>
    have hd : body.derived = [] := by
      simp only [isFlatLeaf, isPlainLeaf, Bool.and_eq_true, List.isEmpty_iff] at hM
      exact hM.2
    obtain rfl := scope_nil (body := body) (children := children) hM
    simp [derivedAssertedNames, Body.derivedAsserted, hd]

/-- The derived resets a flat module asserts are its own. -/
theorem derivedAssertedNames_flat (join : String → ResetKind → Bool) {S : Scope} (body : Body S)
    (children : (j : Fin S.length) → Module S[j].2) (hleaf : ∀ j, (children j).isFlatLeaf)
    (R : Body.ChildState O children) :
    (node body children).derivedAssertedNames O join R = body.derivedAsserted O children join R := by
  simp only [derivedAssertedNames]
  rw [List.flatMap_eq_nil_iff.mpr fun j _ => by
    rw [derivedAssertedNames_leaf _ (children j) (hleaf j)]; rfl, List.append_nil]

end Module

/-! ## What well-formedness gives -/

namespace Body

variable {S : Scope}

/-- No `actionOnOtherClock` problem: every action call is on the clock. -/
theorem actsOn_of_actionClocks {Γ : Ctx} {τ : Ty} {path : List String}
    {binds : Fin S.length → Binding} {caller clock : String}
    {a : Action S Γ τ} (h : Problems.actionClocks path binds caller clock a = []) :
    ActsOn binds clock a := by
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
a tick of its clock port `c` reaches (`TreeWF`). -/
theorem treeWF_of_problems (D : Design) :
    ∀ {I : Interface} (M : Module I) (path : List String), M.problems D path = [] →
      ∀ c ∈ I.clocks, M.TreeWF c
  | _, reg _, _, _, _, _ => trivial
  | _, mem _, _, _, _, _ => trivial
  | _, extern _ _ _, _, _, _, _ => trivial
  | _, rst _ _, _, _, _, _ => trivial
  | _, @node S body children, path, h, c, hc => by
    simp only [problems, List.append_eq_nil_iff, List.flatMap_eq_nil_iff] at h
    obtain ⟨⟨⟨⟨⟨⟨-, -⟩, hruleP⟩, -⟩, hactP⟩, hschedP⟩, hkids⟩ := h
    have hsched := hschedP c (List.mem_eraseDups.mpr hc)
    exact ⟨⟨fun i hi => Body.rule_clock hsched i hi, fun m hm => Body.action_clock hsched m hm⟩,
      fun j c' hc' => treeWF_of_problems D (children j) _ (hkids j (List.mem_finRange j)) c'
        (List.mem_filter.mp hc').1⟩

/-- The clocks of the code of a tree whose problems are none, at every
node (`MethodsOK`). -/
theorem methodsOK_of_problems (D : Design) :
    ∀ {I : Interface} (M : Module I) (path : List String), M.problems D path = [] → M.MethodsOK
  | _, reg _, _, _ => trivial
  | _, mem _, _, _ => trivial
  | _, extern _ _ _, _, _ => trivial
  | _, rst _ _, _, _ => trivial
  | _, @node S body children, path, h => by
    simp only [problems, List.append_eq_nil_iff, List.flatMap_eq_nil_iff] at h
    obtain ⟨⟨⟨⟨⟨⟨-, -⟩, hruleP⟩, -⟩, hactP⟩, -⟩, hkids⟩ := h
    refine ⟨⟨fun i => ?_, fun m => ?_⟩,
      fun j => methodsOK_of_problems D (children j) _ (hkids j (List.mem_finRange j))⟩
    · have hr := hruleP body.rules[i] (List.getElem_mem _)
      simp only [Problems.rule, List.append_eq_nil_iff] at hr
      exact Body.actsOn_of_actionClocks hr.1.2
    · have ha := hactP m (List.mem_finRange m)
      simp only [Problems.actionMethod, List.append_eq_nil_iff] at ha
      exact Body.actsOn_of_actionClocks ha.1

theorem resetsDeclared_reg (P P' : Interface) (path : List String) (name : String)
    (σ : Binding) (r : Reg) (hp : (reg r).leafProblems P P' path name σ = []) :
    ∀ rs, r.reset = some rs →
      ∃ d ∈ P'.resets, d.name = σ.reset rs ∧ d.clock = σ.clock r.clock := by
  intro rs hrs
  simp only [leafProblems, Problems.reg, hrs, Problems.siteReset, Interface.resetPort?,
    List.append_eq_nil_iff] at hp
  obtain ⟨_, hp⟩ := hp
  split at hp
  · cases hp
  · rename_i port hfind
    split at hp
    · rename_i hcl
      exact ⟨port, List.mem_of_find?_eq_some hfind, by simpa using List.find?_some hfind, hcl⟩
    · cases hp

/-- No problem with how a sub-module whose ports are `P'` is connected by
`σ` in a module whose reset namespace is `P`: each of its reset ports is
connected to a reset of `P` on the clock its clock is connected to. -/
theorem resets_bound (P P' : Interface) (path : List String) (name : String) (σ : Binding)
    (hb : Problems.bound P path name σ P' = []) :
    ∀ p ∈ P'.resets, ∃ q ∈ P.resets, q.name = σ.reset p.name ∧ q.clock = σ.clock p.clock := by
  intro p hp
  simp only [Problems.bound, Interface.resetPort?, List.append_eq_nil_iff,
    List.flatMap_eq_nil_iff] at hb
  have h := hb.2 p hp
  split at h
  · cases h
  · rename_i q hfind
    split at h
    · rename_i hq
      exact ⟨q, List.mem_of_find?_eq_some hfind, by simpa using List.find?_some hfind, hq.1⟩
    · cases h

/-- An interface without port problems names each of its resets once. -/
theorem resets_nodup_of_iface (path : List String) (I : Interface) (h : Problems.iface path I = []) :
    (I.resets.map (·.name)).Nodup := by
  simp only [Problems.iface, Problems.ports, List.append_eq_nil_iff, List.map_eq_nil_iff,
    List.filter_eq_nil_iff, List.mem_eraseDups, decide_eq_true_eq, Nat.not_le] at h
  have hnd : (I.clocks ++ I.resets.map (·.name)).Nodup :=
    List.nodup_iff_count.mpr fun n => by
      by_cases hn : n ∈ I.clocks ++ I.resets.map (·.name)
      · exact Nat.le_of_lt_succ (h.1.1.1 n hn)
      · rw [List.count_eq_zero_of_not_mem hn]; omega
  exact (List.nodup_append.mp hnd).2.1

/-- The resets of a list that names each once are determined by their
names. -/
theorem determines_of_nodup {rdecls : List ResetPort} (h : (rdecls.map (·.name)).Nodup)
    {p : ResetPort} (hp : p ∈ rdecls) : Determines rdecls p.name p.clock :=
  fun _ hd hn => congrArg ResetPort.clock (eq_of_nodup_map _ h hd hp hn)

/-- Every register of a tree whose problems are none, in a module whose
reset namespace `P'` has its resets connected by `τ` to resets that
`rdecls` determines, whose own ports the module sees through `σ`, and
whose derived resets `rdecls` determines too (`DerivedDeclared`), has its
reset connected to a reset that `rdecls` determines on its clock: a
register's reset is a reset of its parent's namespace, a sub-module's
reset ports are connected to its parent's on the same clocks, and a
node's derived resets are named by their paths. -/
theorem resetsDeclared_of_problems (D : Design) (rdecls : List ResetPort) :
    ∀ {I : Interface} (M : Module I) (P P' : Interface) (τ σ : Binding)
      (path path' dpath : List String) (name : String),
      (∀ p ∈ P'.resets, Determines rdecls (τ.reset p.name) (τ.clock p.clock)) →
      M.DerivedDeclared rdecls (τ.comp σ) dpath →
      M.leafProblems P P' path name σ = [] → M.problems D path' = [] →
        M.ResetsDeclared rdecls (τ.comp σ) dpath
  | _, reg r, P, P', τ, σ, path, _, _, name, hP, _, hp, _ => fun rs hrs => by
    obtain ⟨p, hp, hpn, hc⟩ := resetsDeclared_reg P P' path name σ r hp rs hrs
    intro d hd hn
    exact (hP p hp d hd (hn.trans (congrArg τ.reset hpn.symm))).trans (congrArg τ.clock hc)
  | _, mem _, _, _, _, _, _, _, _, _, _, _, _, _ => trivial
  | _, extern _ _ _, _, _, _, _, _, _, _, _, _, _, _, _ => trivial
  | _, rst _ _, _, _, _, _, _, _, _, _, _, _, _, _ => trivial
  | _, @node S body children, P, P', τ, σ, path, path', dpath, name, hP, hD, hb, h => by
    have hnd := resets_nodup_of_iface path' body.resetSpace (by
      simp only [problems, List.append_eq_nil_iff] at h
      exact h.1.1.1.1.1.1)
    simp only [problems, List.append_eq_nil_iff, List.flatMap_eq_nil_iff] at h
    obtain ⟨⟨⟨⟨⟨⟨-, hleafP⟩, -⟩, -⟩, -⟩, -⟩, hkids⟩ := h
    -- The node's reset namespace through its binding to the top: a port is
    -- its parent's reset it is connected to, a derived reset its path.
    have hsp : body.resetSpace.resets = body.iface.resets ++
        body.derived.map fun d => ⟨d.name, d.clock, d.kind, d.polarity⟩ := rfl
    have hnd' := List.nodup_append.mp (by rw [hsp, List.map_append] at hnd; exact hnd)
    have hP' : ∀ p ∈ body.resetSpace.resets, Determines rdecls
        (((τ.comp σ).withDerived dpath body.derivedNames).reset p.name)
        (((τ.comp σ).withDerived dpath body.derivedNames).clock p.clock) := by
      intro p hp
      rw [hsp] at hp
      rcases List.mem_append.mp hp with hp | hp
      · -- A port, which no derived reset is named as.
        have hnot : body.derivedNames.contains p.name = false := by
          rw [Bool.eq_false_iff]
          intro hc
          obtain ⟨d, hd, hdn⟩ := List.mem_map.mp (List.contains_iff_mem.mp hc)
          exact hnd'.2.2 p.name (List.mem_map_of_mem hp) p.name
            (List.mem_map.mpr ⟨⟨d.name, d.clock, d.kind, d.polarity⟩,
              List.mem_map.mpr ⟨d, hd, rfl⟩, hdn⟩) rfl
        obtain ⟨q, hq, hn, hc⟩ := resets_bound P' body.iface path name σ hb p hp
        have h := hP q hq
        simp only [Binding.withDerived, Binding.comp, hnot, Bool.false_eq_true, ↓reduceIte]
        rw [← hn, ← hc]
        exact h
      · -- A derived reset, named by its path.
        obtain ⟨d, hd, rfl⟩ := List.mem_map.mp hp
        have hin : body.derivedNames.contains d.name = true :=
          List.contains_iff_mem.mpr (List.mem_map.mpr ⟨d, hd, rfl⟩)
        simp only [Binding.withDerived, hin, ↓reduceIte]
        exact hD.1 d hd
    exact fun j => resetsDeclared_of_problems D rdecls (children j) body.iface body.resetSpace
      ((τ.comp σ).withDerived dpath body.derivedNames) (body.binds j) path' _ _ _ hP'
      (hD.2 j) (hleafP j (List.mem_finRange j)) (hkids j (List.mem_finRange j))

/-- The clock discipline at every node gives the theorem's at the top. -/
theorem actsOnClock_of_treeWF {c : String} {I : Interface} (M : Module I) (h : M.TreeWF c)
    (hm : M.MethodsOK) : M.ActsOnClock c := by
  cases M with
  | reg _ | mem _ | extern _ _ _ | rst _ _ => trivial
  | node body children =>
    obtain ⟨⟨hr, ha⟩, -⟩ := h
    obtain ⟨⟨hra, haa⟩, -⟩ := hm
    refine ⟨fun i hi => ?_, fun m hm => ?_⟩
    · rw [← hr i hi]; exact hra i
    · rw [← ha m hm]; exact haa m

end Module

namespace Design

/-- A well-formed design's module tree has no problems: what is left of
its problems without those of its derived resets' conditions and names. -/
theorem problems_tree {D : Design} (hwf : D.WF) :
    D.top.topProblems D.iface D.name ++ D.top.problems D [] = [] :=
  (List.append_eq_nil_iff.mp hwf).1

/-- A well-formed design's clock discipline, at every node a tick of a
declared clock reaches. -/
theorem treeWF {D : Design} (hwf : D.WF) {c : String} (hc : c ∈ D.clocks) : D.top.TreeWF c :=
  Module.treeWF_of_problems D D.top [] (List.append_eq_nil_iff.mp (problems_tree hwf)).2 c hc

/-- A well-formed design's code is on its clocks, at every node. -/
theorem methodsOK {D : Design} (hwf : D.WF) : D.top.MethodsOK :=
  Module.methodsOK_of_problems D D.top [] (List.append_eq_nil_iff.mp (problems_tree hwf)).2

/-- A well-formed design's registers have their resets declared on their
clocks in `rdecls`, when `rdecls` determines the design's reset ports and
its derived resets, these by their paths (`DerivedDeclared`): a top
module that is a node has its ports for the design's. -/
theorem resetsDeclared_of {D : Design} (hwf : D.WF) (rdecls : List ResetPort)
    (hports : ∀ p ∈ D.resets, Module.Determines rdecls p.name p.clock)
    (hder : D.top.DerivedDeclared rdecls .id []) : D.top.ResetsDeclared rdecls .id [] := by
  have h := List.append_eq_nil_iff.mp (problems_tree hwf)
  obtain ⟨name, I, top⟩ := D
  cases top with
  | @node S body children =>
    have h2 := h.2
    simp only [Module.problems, List.append_eq_nil_iff, List.flatMap_eq_nil_iff] at h2
    obtain ⟨⟨⟨⟨⟨⟨-, hleafP⟩, -⟩, -⟩, -⟩, -⟩, hkids⟩ := h2
    have hid : ∀ x, (Binding.id.withDerived [] body.derivedNames).reset x = x := fun x => by
      simp only [Binding.withDerived, Binding.id, List.nil_append,
        String.intercalate_dot_singleton, ite_self]
    have hP : ∀ p ∈ body.resetSpace.resets, Module.Determines rdecls
        ((Binding.id.withDerived [] body.derivedNames).reset p.name)
        ((Binding.id.withDerived [] body.derivedNames).clock p.clock) := by
      intro p hp
      rw [hid]
      rcases List.mem_append.mp hp with hp | hp
      · exact hports p hp
      · obtain ⟨d, hd, rfl⟩ := List.mem_map.mp hp
        have := hder.1 d hd
        simpa [Binding.withDerived] using this
    exact fun j => Module.resetsDeclared_of_problems ⟨name, _, .node body children⟩ rdecls
      (children j) body.iface body.resetSpace _ (body.binds j) [] ([] ++ [S[j].1]) [S[j].1] _ hP
      (hder.2 j) (hleafP j (List.mem_finRange j)) (hkids j (List.mem_finRange j))
  | reg r =>
    exact Module.resetsDeclared_of_problems _ rdecls _ r.iface r.iface .id .id [] [] [] name hports
      hder h.1 h.2
  | mem m =>
    exact Module.resetsDeclared_of_problems _ rdecls _ m.iface m.iface .id .id [] [] [] name hports
      hder h.1 h.2
  | extern e _ args =>
    exact Module.resetsDeclared_of_problems _ rdecls (.extern e I args) I I .id .id [] [] [] name
      hports hder h.1 h.2
  | rst r clock =>
    exact Module.resetsDeclared_of_problems _ rdecls _ (Interface.resetLevel clock)
      (Interface.resetLevel clock) .id .id [] [] [] name hports hder h.1 h.2

/-- A leaf of a flat module has no derived resets to declare. -/
theorem _root_.Tuna.Module.derivedDeclared_leaf (rdecls : List ResetPort) (σ : Binding)
    (path : List String) {I : Interface} (M : Module I) (hM : M.isFlatLeaf) :
    M.DerivedDeclared rdecls σ path := by
  cases M with
  | reg _ | mem _ | extern _ _ _ | rst _ _ => trivial
  | @node S body children =>
    have hd : body.derived = [] := by
      simp only [Module.isFlatLeaf, Module.isPlainLeaf, Bool.and_eq_true, List.isEmpty_iff] at hM
      exact hM.2
    obtain rfl := Module.scope_nil (body := body) (children := children) hM
    exact ⟨fun d hdm => absurd (hd ▸ hdm) List.not_mem_nil, fun j => j.elim0⟩

/-- A well-formed flat design's registers have their resets declared on
their clocks among its reset namespace (`Module.resetSpace`), which names
each reset once. -/
theorem resetsDeclared {D : Design} (hwf : D.WF) (hflat : D.top.flatExt) :
    D.top.ResetsDeclared D.resetSpace .id [] := by
  have h := List.append_eq_nil_iff.mp (problems_tree hwf)
  obtain ⟨name, I, top⟩ := D
  cases top with
  | @node S body children =>
    have h2 := h.2
    simp only [Module.problems, List.append_eq_nil_iff] at h2
    have hnd := Module.resets_nodup_of_iface [] body.resetSpace h2.1.1.1.1.1.1
    refine resetsDeclared_of hwf _ (fun p hp => Module.determines_of_nodup hnd
      (List.mem_append_left _ hp)) ⟨fun d hd => ?_, fun j => ?_⟩
    · have := Module.determines_of_nodup hnd (List.mem_append_right _ (List.mem_map.mpr ⟨d, hd, rfl⟩))
      simpa [Binding.id, Design.resetSpace, Module.resetSpace] using this
    · have hleaf : (children j).isFlatLeaf := by
        simp only [Module.flatExt, List.all_eq_true, List.mem_finRange, true_implies] at hflat
        exact hflat j
      exact Module.derivedDeclared_leaf _ _ _ (children j) hleaf
  | reg r =>
    exact resetsDeclared_of hwf _ (fun p hp => by simp [Design.resets, Reg.iface] at hp) trivial
  | mem m =>
    exact resetsDeclared_of hwf _ (fun p hp => by simp [Design.resets, Mem.iface] at hp) trivial
  | rst r clock =>
    exact resetsDeclared_of hwf _
      (fun p hp => by simp [Design.resets, Interface.resetLevel] at hp) trivial
  | extern e _ args =>
    have hnd := Module.resets_nodup_of_iface [] _ (by
      simpa [Module.problems] using h.2)
    exact resetsDeclared_of hwf _ (fun p hp => Module.determines_of_nodup hnd hp) trivial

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

/-- The state after a tick's schedule and commit is the commit of the
schedule's log, of the clock and the resets the tick samples. -/
theorem tickCore_fst (mode : Mode) (O : Oracle) (D : Design) (c : String) (env : TickEnv D.iface)
    (s : D.State O) (resets : String → Bool) :
    (D.tickCore mode O c env s resets).1 =
      D.top.commit O (· == c) (D.sampledPred c resets) s
        (D.top.runSchedule mode O c (some env) [] s (Module.Log.empty D.top)).1 :=
  rfl

/-- `oraat_core` for a design whose top module is a leaf, which runs no
schedule: the tick is its commit of the empty log, and the steps are the
resets the tick samples (`Module.commit_leaf`). -/
private theorem oraat_leaf (mode : Mode) (O : Oracle) (D : Design) {c : String}
    {resets : String → Bool}
    (hM : D.top.LeafOK O) (hrst : D.top.RegResetsOn (D.sampledPred c resets) .id c)
    (env : TickEnv D.iface) (R : D.State O)
    (hL : (D.top.runSchedule mode O c (some env) [] R (Module.Log.empty D.top)).1 =
      Module.Log.empty D.top)
    (hS : D.top.tickSteps mode O c env R = [])
    (hds : D.top.derivedAssertedNames O (fun c' _ => c' == c) R = []) :
    D.Replays mode O (D.tickStepsCore mode O c env R resets) R
      (D.tickCore mode O c env R resets).1 := by
  have hc := Module.commit_leaf (D.sampledPred c resets) (fun x => ([] : List String).contains x)
    .id D.top hM hrst R _ (.inl (Module.noWrites_empty _))
  rw [tickCore_fst, hL]
  erw [hc]
  rw [Module.applyLog_empty _ hM R]
  simp only [tickStepsCore, hS, List.nil_append, hds]
  exact Replays.resetSteps _ _ _

/-- **One rule at a time, for the schedule and the commit**: `oraat_of`
for a tick's schedule and commit (`Design.tickCore`) from the state they
read, whatever its levels, which no rule changes. -/
theorem oraat_core (mode : Mode) (O : Oracle) (D : Design) (hflat : D.top.FlatOK O) {c : String}
    (hclk : D.top.ActsOnClock c) (hrst : D.top.ResetsDeclared D.resetSpace .id [])
    (hnames : (D.rules.map (·.2.1)).Nodup) {resets : String → Bool} (env : TickEnv D.iface)
    (R : D.State O) :
    D.Replays mode O (D.tickStepsCore mode O c env R resets) R
      (D.tickCore mode O c env R resets).1 := by
  obtain ⟨dname, I, top⟩ := D
  cases top with
  | reg _ | mem _ | extern _ _ _ | rst _ _ =>
    refine oraat_leaf mode O _ ?_ ?_ env R rfl rfl rfl
    · exact hflat
    · exact Module.regResetsOn_of_declared _ _ _ _ c _ hrst fun x hx =>
        Module.sampledPred_on _ hx
  | @node S body children =>
    -- A node over leaves: its schedule replays item by item
    -- (`Body.stepSchedule_sim`), and its commit is the log applied, then
    -- the resets the tick samples, leaf by leaf (`Module.commit_leaf`).
    have hleaf : ∀ j, (children j).LeafOK O := hflat
    have hleaf' : ∀ j, (children j).isFlatLeaf :=
      fun j => Module.leafOK_isFlatLeaf (children j) (hleaf j)
    obtain ⟨hrule, haction⟩ := hclk
    have hnd : (body.rules.map (·.name)).Nodup := by
      simp only [Design.rules, Module.rules, List.map_append, List.map_map] at hnames
      exact (List.nodup_append.mp hnames).1
    have hfire : ∀ (i : Fin body.rules.length) (s : (Module.node body children).State O),
        Design.fire mode O ⟨dname, body.iface, .node body children⟩
          body.rules[i].name s = Body.runRule mode (fun j => (children j).denot mode O)
            body.rules[i] s := fun i s => by
      unfold Design.fire
      erw [lookup_rules body.rules _ _ hnd i]
      rfl
    rw [tickCore_fst]
    erw [Body.runSchedule_fst mode c body hleaf']
    show Replays mode O _ (Module.tickSteps mode O c (.node body children) env R ++ _) R _
    rw [Module.tickSteps_flat mode O c body children hleaf' env R]
    obtain ⟨hrep, hclk⟩ := Body.stepSchedule_sim mode dname body hleaf hfire c
      (some env) R (body.schedule c) (Module.Log.empty (.node body children)) hrule haction
      fun j => .inl (Module.noWrites_empty (children j))
    rw [show Body.applyLog O R (Module.Log.empty (Module.node body children)) = R from
      funext fun j => Module.applyLog_empty (children j) (hleaf j) (R j)] at hrep
    refine (congrArg (Replays mode O _ _ R) ?_).mpr (hrep.append (Replays.resetSteps _ _ _))
    -- The kernel's reset step asserts what the commit does at the node: the
    -- reset ports the tick samples, and the derived resets of `c` whose
    -- conditions hold on `R`, which it names.
    have hpred : (fun x => body.resetPred
        (fun x => ((⟨dname, body.iface, .node body children⟩ : Design).sampledResets c resets).contains x)
        (fun x => ((Module.node body children).derivedAssertedNames O (fun c' _ => c' == c) R).contains x)
        x) =
        Module.commitResets O body children (· == c)
          ((⟨dname, body.iface, .node body children⟩ : Design).sampledPred c resets) R := by
      rw [Module.derivedAssertedNames_flat _ body children hleaf' R]
      rfl
    funext j
    have hon := Module.regResetsOn_of_declared _
      (Module.commitResets O body children (· == c)
        ((⟨dname, body.iface, .node body children⟩ : Design).sampledPred c resets) R)
      (body.binds j) _ c (children j)
      (by
        have h := hrst j
        rwa [show (Binding.id.withDerived [] body.derivedNames).comp (body.binds j) = body.binds j
          from Binding.withDerived_nil_comp _ _] at h)
      (Module.commitResets_on ⟨dname, body.iface, .node body children⟩ body children rfl
        (c := c) (resets := resets) R)
    show _ = (children j).reset O (fun x => body.resetPred _ _ ((body.binds j).reset x)) _ _
    rw [show (fun x => body.resetPred _ _ ((body.binds j).reset x)) = _ from
      congrArg (fun f => fun x => f ((body.binds j).reset x)) hpred]
    exact Module.commit_leaf _ _ (body.binds j) (children j) (hleaf j) hon (R j) _ (hclk j)

/-- **One rule at a time** (`Design.oraat`, `Design.oraat_externs`) under
the exact hypotheses the proof uses: the design is flat, and its externs
change their state between resets only through their calls
(`Module.FlatOK`); the rules and the inputs of `c`'s schedule act on `c`
only (`Module.ActsOnClock`);
every register's reset is declared on its clock (`Module.ResetsDeclared`);
the rules have distinct names; and every declared reset asserted in the
tick is a reset of `c`. Well-formedness gives the second and the third
(`Design.oraat`); the flattening of a design, whose well-formedness is not
proved, has them too (`Tuna.Proofs.OraatTree`). The levels the tick
sets before its schedule and raises after its commit are kernel events
of their own (`Replays.levels`), between which the schedule and the commit
replay (`oraat_core`). -/
theorem oraat_of (mode : Mode) (O : Oracle) (D : Design) (hflat : D.top.FlatOK O) {c : String}
    (hclk : D.top.ActsOnClock c) (hrst : D.top.ResetsDeclared D.resetSpace .id [])
    (hnames : (D.rules.map (·.2.1)).Nodup) {resets : String → Bool} (env : TickEnv D.iface)
    (R : D.State O) :
    D.Replays mode O (D.tickSteps mode O c env R resets) R (D.tick mode O c env R resets).1 :=
  ((((Replays.levels _ R).append (Replays.settleSteps _)).append
    (oraat_core mode O D hflat hclk hrst hnames env _)).append (Replays.levels _ _)).append
    (Replays.settleSteps _)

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
    (env : TickEnv D.iface)
    (R : D.State O) :
    D.Replays mode O (D.tickSteps mode O c env R resets) R (D.tick mode O c env R resets).1 :=
  oraat_of mode O D (D.top.flat_flatOK hflat)
    (D.top.actsOnClock_of_treeWF (treeWF hwf hc) (methodsOK hwf))
    (resetsDeclared hwf (D.top.flat_flatExt hflat)) hnames env R

/-- The kernel events of a tick run from the state the tick started in to
the state it commits (`oraat`). -/
theorem oraat_run (mode : Mode) (O : Oracle) (D : Design) (hflat : D.top.flat) (hwf : D.WF)
    (hnames : (D.rules.map (·.2.1)).Nodup) {c : String} (hc : c ∈ D.clocks) {resets : String → Bool}
    (env : TickEnv D.iface)
    (R : D.State O) :
    D.run mode O (D.tickEvents mode O c env R resets) R = .ok (D.tick mode O c env R resets).1 :=
  (oraat mode O D hflat hwf hnames hc env R).run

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
kernel's. The commit then presents the resets the tick samples, those of
`c` and the derived resets of `c` asserted, to every extern, in
declaration order (`Module.commitExtern`), as the kernel's reset step
after the rules does. What the
oracle must add: `tick c` changes nothing, since a kernel run has no
cycles; and ordered readiness, since the cycle checks every call on the
state the cycle started in and the kernel on the state the earlier calls
left (`ExternLog.action_apply_markWrite`). Its resets may do anything.
Either mode, the other hypotheses as `oraat`'s. -/
theorem oraat_externs (mode : Mode) (O : Oracle) (D : Design) (hflat : D.top.flatExt)
    (hwf : D.WF) (hnames : (D.rules.map (·.2.1)).Nodup) (hO : O.CallDrivenOn D) {c : String}
    (hc : c ∈ D.clocks) {resets : String → Bool}
    (env : TickEnv D.iface)
    (R : D.State O) :
    D.Replays mode O (D.tickSteps mode O c env R resets) R (D.tick mode O c env R resets).1 :=
  oraat_of mode O D (D.top.flatOK_of_flatExt hflat hO)
    (D.top.actsOnClock_of_treeWF (treeWF hwf hc) (methodsOK hwf)) (resetsDeclared hwf hflat)
    hnames env R

/-- The kernel events of a tick of a flat design with call-driven externs
run from the state the tick started in to the state it commits
(`oraat_externs`). -/
theorem oraat_externs_run (mode : Mode) (O : Oracle) (D : Design) (hflat : D.top.flatExt)
    (hwf : D.WF) (hnames : (D.rules.map (·.2.1)).Nodup) (hO : O.CallDrivenOn D) {c : String}
    (hc : c ∈ D.clocks) {resets : String → Bool}
    (env : TickEnv D.iface)
    (R : D.State O) :
    D.run mode O (D.tickEvents mode O c env R resets) R = .ok (D.tick mode O c env R resets).1 :=
  (oraat_externs mode O D hflat hwf hnames hO hc env R).run

end Design

namespace Module

/-- For a flat module, what its schedule's run reports (the rules that
fired, the outputs read and the inputs taken) is what its steps say. -/
theorem runSchedule_outOK (mode : Mode) (O : Oracle) {I : Interface} (M : Module I)
    (hflat : M.flatExt) (c : String) (env : TickEnv I) (R : M.State O) :
    Body.OutOK env (M.runSchedule mode O c (some env) [] R (Log.empty M))
      (M.tickSteps mode O c env R) := by
  cases M with
  | reg _ | mem _ | extern _ _ _ | rst _ _ =>
    -- A leaf runs nothing and reports nothing.
    exact ⟨rfl, fun m v h => by simp [runSchedule, TickOut.empty] at h,
      fun m h => by simp [runSchedule, TickOut.empty] at h⟩
  | node body children =>
    have hleaf : ∀ j, (children j).isFlatLeaf := by simpa [flatExt] using hflat
    rw [tickSteps_flat mode O c body children hleaf env R]
    erw [runSchedule_node]
    exact Body.foldl_runItem_out mode body _ _
      (fun j Rj Lj => childRun_rules_nil mode O c body.binds children [] j
        (rules_nil_of_isFlatLeaf _ (hleaf j)) Rj Lj) env R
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
  have h := (Module.runSchedule_outOK mode O D.top hflat c env
    (D.settleAll O (D.setLevels O (D.sampledLevels c resets) R))).1
  have hr : ∀ rs ds : List String, (resetSteps rs ds).filterMap
      (TickStep.rule? (I := D.iface)) = [] := fun rs ds => by
    unfold resetSteps
    split <;> simp [TickStep.rule?]
  have hl : ∀ ls : List (String × Bool),
      (levelSteps ls).filterMap (TickStep.rule? (I := D.iface)) = [] := fun ls => by
    simp [levelSteps, List.filterMap_map, Function.comp_def, TickStep.rule?]
  have hs : D.settleSteps.filterMap (TickStep.rule? (I := D.iface)) = [] := by
    simp [settleSteps, TickStep.rule?]
  simp only [tickSteps, tickStepsCore, List.filterMap_append, hr, hl, hs, List.append_nil,
    List.nil_append]
  exact h.symm

/-- Every output a flat design's tick reports as read successfully is a
read among its steps, with the argument the environment gave. -/
theorem tickSteps_value (mode : Mode) (O : Oracle) (D : Design) (hflat : D.top.flatExt)
    (c : String) (env : TickEnv D.iface) (R : D.State O) (resets : String → Bool)
    {m : Fin D.iface.values.length} {v : D.iface.values[m].ret.denote}
    (h : (D.tick mode O c env R resets).2.out.values m = some (.ok v)) :
    TickStep.value m (env.values m) v ∈ D.tickSteps mode O c env R resets := by
  have h' := (Module.runSchedule_outOK mode O D.top hflat c env _).2.1 m v h
  simp only [tickSteps, tickStepsCore, List.mem_append]
  exact Or.inl (Or.inl (Or.inr (Or.inl h')))

/-- Every input a flat design's tick reports as taken is an action among
its steps, with the argument the environment gave. -/
theorem tickSteps_action (mode : Mode) (O : Oracle) (D : Design) (hflat : D.top.flatExt)
    (c : String) (env : TickEnv D.iface) (R : D.State O) (resets : String → Bool)
    {m : Fin D.iface.actions.length}
    (h : (D.tick mode O c env R resets).2.out.actions m = some (.ok ())) :
    ∃ v, env.actions m = some v ∧ TickStep.action m v ∈ D.tickSteps mode O c env R resets :=
  ((Module.runSchedule_outOK mode O D.top hflat c env _).2.2 m h).imp fun _ h =>
    ⟨h.1, by
      simp only [tickSteps, tickStepsCore, List.mem_append]
      exact Or.inl (Or.inl (Or.inr (Or.inl h.2)))⟩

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
    (env : TickEnv D.iface)
    (R : D.State O) {m : Fin D.iface.values.length} {v : D.iface.values[m].ret.denote}
    (h : (D.tick mode O c env R resets).2.out.values m = some (.ok v)) :
    ∃ pre post s, D.tickSteps mode O c env R resets = pre ++ .value m (env.values m) v :: post ∧
      D.run mode O (pre.filterMap D.stepEvent) R = .ok s ∧
      D.callValue mode O m (env.values m) s = .ok v :=
  replays_value (D.top.flat_flatExt hflat) (oraat mode O D hflat hwf hnames hc env R) h

/-- **The outputs of a tick with externs**, under `oraat_externs`'s
hypotheses: every output the environment reads successfully in a tick
returns the same in the kernel, in the state that the tick's kernel events
before the read reach. -/
theorem oraat_externs_value (mode : Mode) (O : Oracle) (D : Design) (hflat : D.top.flatExt)
    (hwf : D.WF) (hnames : (D.rules.map (·.2.1)).Nodup) (hO : O.CallDrivenOn D) {c : String}
    (hc : c ∈ D.clocks) {resets : String → Bool}
    (env : TickEnv D.iface)
    (R : D.State O) {m : Fin D.iface.values.length} {v : D.iface.values[m].ret.denote}
    (h : (D.tick mode O c env R resets).2.out.values m = some (.ok v)) :
    ∃ pre post s, D.tickSteps mode O c env R resets = pre ++ .value m (env.values m) v :: post ∧
      D.run mode O (pre.filterMap D.stepEvent) R = .ok s ∧
      D.callValue mode O m (env.values m) s = .ok v :=
  replays_value hflat (oraat_externs mode O D hflat hwf hnames hO hc env R) h

end Design

end Tuna
