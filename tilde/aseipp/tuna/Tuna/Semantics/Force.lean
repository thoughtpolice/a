-- SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
-- SPDX-License-Identifier: Apache-2.0

module

public import Tuna.Semantics.Cycle

/-!
# Forcing logs and ticks

A log of a module tree is a function at every node, and the semantics
builds each one from the one before it: the log after a rule is
`fun j => (L j).append (ℓ j)` over the log `L` before it
(`Body.runItem`). Nothing remembers what such a function returned, so a
read of the log in a tick walks those of every rule before it.

The compiled code forces the log after each item of a schedule: the
function at every node, and an extern log's, is tabulated once
(`FinTable`, `ExternLog.force`) and read back from the table. Forcing is
the identity (`Module.Log.force_eq`), and `Module.runSchedule` and
`Design.tick` are computed as `Module.runScheduleForced` and
`Design.tickForced`, which force (`@[csimp]`), so what runs is the
semantics the proofs are about, each value computed once. States are
forced by the settles (`Design.settleAllForced`, `Tuna.Semantics.Cycle`,
with the tables of `Tuna.Semantics.ForceState`), at the start of a run,
after an asynchronous reset, and before and after the schedule of every
tick. -/

@[expose] public section

namespace Tuna

/-- The calls `l` records, forced: both functions tabulated. -/
def ExternLog.force {I : Interface} (l : ExternLog I) : ExternLog I :=
  ⟨(FinTable.ofFn (β := fun _ => Bool) l.rd).get,
    (FinTable.ofFn (β := fun m => Option I.actions[m].arg.denote) l.wr).get⟩

theorem ExternLog.force_eq {I : Interface} (l : ExternLog I) : l.force = l := by
  cases l
  simp [force]

namespace Module

/-- A log of `M` as forcing it gives it: the table of the children's at a
node (`FinTable`), and the log itself at a leaf, which holds no function
but an extern's, forced (`ExternLog.force`). -/
def LogForced : {I : Interface} → Module I → Type
  | _, reg r => RegLog r.ty
  | _, mem m => MemLog m
  | _, extern _ I _ => ExternLog I
  | _, rst _ _ => Unit
  | _, @node S _ children => FinTable S.length fun j => (children j).Log

/-- The log a forced log stands for: at a node, the function that reads
the table. -/
def Log.ofForced : {I : Interface} → (M : Module I) → M.LogForced → M.Log
  | _, reg _, l => l
  | _, mem _, l => l
  | _, extern _ _ _, l => l
  | _, rst _ _, l => l
  | _, node _ _, t => t.get

/-- The log `l` forced: an extern's functions tabulated, and at a node the
table of its children's logs, each forced. -/
def Log.forced : {I : Interface} → (M : Module I) → M.Log → M.LogForced
  | _, reg _, l => l
  | _, mem _, l => l
  | _, extern _ _ _, l => ExternLog.force l
  | _, rst _ _, l => l
  | _, node _ children, l =>
    FinTable.ofFn fun j => Log.ofForced (children j) (Log.forced (children j) (l j))

theorem Log.ofForced_forced : {I : Interface} → (M : Module I) → (l : M.Log) →
    Log.ofForced M (Log.forced M l) = l
  | _, reg _, _ => rfl
  | _, mem _, _ => rfl
  | _, extern _ _ _, l => ExternLog.force_eq l
  | _, rst _ _, _ => rfl
  | _, node _ children, l => by
    simp only [Log.ofForced, Log.forced, FinTable.get_ofFn]
    exact funext fun j => Log.ofForced_forced (children j) (l j)

/-- The log `l` of a module tree, forced (`Log.forced`): the function at
every node and an extern's tabulated, so that reading it is a lookup. -/
def Log.force {I : Interface} (M : Module I) (l : M.Log) : M.Log :=
  Log.ofForced M (Log.forced M l)

theorem Log.force_eq {I : Interface} (M : Module I) (l : M.Log) : Log.force M l = l :=
  Log.ofForced_forced M l

/-- `Log.force_eq` at a node, for a log of its children as a body's
semantics has it. -/
theorem Log.force_node {S : Scope} {body : Body S}
    {children : (j : Fin S.length) → Module S[j].2} (l : Body.ChildLog children) :
    Log.force (node body children) l = l :=
  Log.force_eq (node body children) l

/-- `runSchedule` with the log forced after every item (`Log.force`), so
that a rule reads the log of the rules before it as a lookup. It is
`runSchedule` (`runSchedule_eq_forced`), which the compiled code runs as
this. -/
def runScheduleForced (mode : Mode) (O : Oracle) : (c : String) →
    {I : Interface} → (M : Module I) → Option (TickEnv I) → List String → M.State O → M.Log →
      M.Log × TickOut I × Fired
  | _, _, reg _, _, _, _, L => (L, TickOut.empty _, Fired.empty)
  | _, _, mem _, _, _, _, L => (L, TickOut.empty _, Fired.empty)
  | _, _, extern _ _ _, _, _, _, L => (L, TickOut.empty _, Fired.empty)
  | _, _, rst _ _, _, _, _, L => (L, TickOut.empty _, Fired.empty)
  | c, _, @node S body children, env, path, R, L =>
    (body.schedule c).foldl
      (fun acc item =>
        let r := body.runItem mode (fun j => invoker mode O S[j].1 (children j))
          (fun j Rj Lj =>
            ((body.binds j).ticking S[j].2 c).foldl
              (fun (acc : (children j).Log × Fired) c' =>
                match runScheduleForced mode O c' (children j) none (path ++ [S[j].1]) Rj acc.1 with
                | (Lj, _, fj) => (Lj, acc.2 ++ fj))
              (Lj, Fired.empty))
          env path R item acc
        (Log.force (node body children) r.1, r.2))
      (L, TickOut.empty _, Fired.empty)

theorem runSchedule_eq_forced_at (mode : Mode) (O : Oracle) :
    (c : String) → {I : Interface} → (M : Module I) → (env : Option (TickEnv I)) →
      (path : List String) → (R : M.State O) → (L : M.Log) →
      M.runSchedule mode O c env path R L = M.runScheduleForced mode O c env path R L
  | _, _, reg _, _, _, _, _ => rfl
  | _, _, mem _, _, _, _, _ => rfl
  | _, _, extern _ _ _, _, _, _, _ => rfl
  | _, _, rst _ _, _, _, _, _ => rfl
  | c, _, @node S body children, env, path, R, L => by
    have ih : ∀ (j : Fin S.length) (c' : String) (p : List String) (Rj : (children j).State O)
        (Lj : (children j).Log),
        (children j).runSchedule mode O c' none p Rj Lj =
          (children j).runScheduleForced mode O c' none p Rj Lj :=
      fun j c' p Rj Lj => runSchedule_eq_forced_at mode O c' (children j) none p Rj Lj
    simp only [runSchedule, runScheduleForced, ih, Log.force_node]
    rfl

/-- The compiled code runs a schedule with its log forced after every
item. -/
@[csimp] theorem runSchedule_eq_forced : @runSchedule = @runScheduleForced := by
  funext mode O c I M env path R L
  exact runSchedule_eq_forced_at mode O c M env path R L

end Module

namespace Design

/-- `tick` with the log forced after every item of the schedule
(`Module.runScheduleForced`). Its two settles are compiled as
`settleAllForced` (`settleAll_eq_forced`), which leaves the state forced
(its last pass forces it, and with no passes it forces it once), so the
state the schedule reads and the one the tick leaves are forced already.
It is `tick` (`tick_eq_forced`), which the compiled code runs as this, so
that a run of ticks reads each state as a lookup. -/
def tickForced (mode : Mode) (O : Oracle) (D : Design) (c : String) (env : TickEnv D.iface)
    (s : D.State O) (resets : String → Bool := fun _ => false) : D.State O × TickResult D :=
  let s := D.settleAll O (D.setLevels O (D.sampledLevels c resets) s)
  match D.top.runScheduleForced mode O c (some env) [] s (Module.Log.empty D.top) with
  | (L, out, fired) =>
    (D.settleAll O (D.setLevels O (D.raisedLevels c resets)
        (D.top.commit O (· == c) (D.sampledPred c resets) s L)),
      ⟨L, out, fired⟩)

/-- The compiled code runs a tick with its log and its state forced. -/
@[csimp] theorem tick_eq_forced : @tick = @tickForced := by
  funext mode O D c env s resets
  simp only [tick, tickCore, tickForced, Module.runSchedule_eq_forced]

/-- Runs events in order from the state `s`: the final state, and a
`CycleStep` for every event. It comes after `tick_eq_forced`, so that its
compiled code runs `tickForced` and reads every state it leaves as a
lookup. -/
def runCycles (mode : Mode) (O : Oracle) (D : Design) :
    List (CycleEvent D) → D.State O → D.State O × List (CycleStep O D)
  | [], s => (s, [])
  | .tick c env resets :: es, s =>
    match D.tick mode O c env s resets with
    | (s', r) =>
      match D.runCycles mode O es s' with
      | (s'', steps) => (s'', ⟨some r, s'⟩ :: steps)
  | .asyncReset rs :: es, s =>
    let s' := D.asyncReset O rs s
    match D.runCycles mode O es s' with
    | (s'', steps) => (s'', ⟨none, s'⟩ :: steps)

/-- `n` ticks of the clock `c` with no inputs and no resets, from `s`: the
final state and every tick's result. The usual way to simulate a design
with one clock. It comes after `tick_eq_forced` for the same reason as
`runCycles`. -/
def cycles (mode : Mode) (O : Oracle) (D : Design) (n : Nat) (s : D.State O)
    (c : String := "clk") : D.State O × List (TickResult D) :=
  go n s
where
  /-- `cycles` of `n` ticks from `s`. -/
  go : Nat → D.State O → D.State O × List (TickResult D)
    | 0, s => (s, [])
    | n + 1, s =>
      match D.tick mode O c (TickEnv.silent D.iface) s with
      | (s', r) =>
        match go n s' with
        | (s'', rs) => (s'', r :: rs)

end Design

end Tuna
