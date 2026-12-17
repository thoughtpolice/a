-- SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
-- SPDX-License-Identifier: Apache-2.0

module

public import Tuna.Semantics.Cycle

/-!
# Forcing states and logs

A state or a log of a module tree is a function at every node, and the
semantics builds each one from the one before it: the state after a tick
is `fun j => commit … (R j) (L j)` over the state `R` the tick started in
(`Module.commit`), and the log after a rule is `fun j => (L j).append (ℓ j)`
over the log `L` before it (`Body.runItem`). Nothing remembers what such a
function returned, so a read of the state after `t` ticks replays the `t`
commits before it, each of which walks the logs of every rule of its tick,
and a read of the log in a tick walks those of every rule before it.

The compiled code forces them instead, the log after each item of a
schedule and the state after each tick: the function at every node, and
an extern log's, is tabulated once (`FinTable`) and read back from the
table, and so are the contents of a memory small enough to enumerate
(`MemTable`), which the commit otherwise wraps in the writes of every tick
(`Mem.update`). Forcing is the identity (`Module.force_eq`,
`Module.Log.force_eq`),
and `Module.runSchedule` and `Design.tick` are computed as
`Module.runScheduleForced` and `Design.tickForced`, which force
(`@[csimp]`), so what runs is the semantics the proofs are about, each value
computed once.

Forcing takes two steps, a table and then the function that reads it
(`Module.forced`, `Module.ofForced`), because the compiler eta-expands a
function whose result is a function: one that built the table and returned
its reader would build it again at every read. A leaf's state that is not
tabulated is taken as it is, never passed through such a function, which
would wrap it in a new closure at every tick. -/

@[expose] public section

namespace Tuna

/-- A dependent function on `Fin n` as data: its value at every point, in
order, each with its point. -/
structure FinTable (n : Nat) (β : Fin n → Type) where
  entries : Array ((j : Fin n) × β j)
  size_eq : entries.size = n
  point_eq : ∀ (i : Nat) (h : i < entries.size), (entries[i]'h).1.val = i

namespace FinTable

variable {n : Nat} {β : Fin n → Type}

/-- The table of `f`. -/
def ofFn (f : (j : Fin n) → β j) : FinTable n β :=
  ⟨Array.ofFn fun j => ⟨j, f j⟩, by simp, by simp⟩

/-- The value at `j`: the entry at position `j`, which is `j`'s. -/
def get (t : FinTable n β) (j : Fin n) : β j :=
  cast (congrArg β (Fin.ext (t.point_eq j.val (Nat.lt_of_lt_of_eq j.isLt t.size_eq.symm))))
    (t.entries[j.val]'(Nat.lt_of_lt_of_eq j.isLt t.size_eq.symm)).2

/-- The table of `f` reads as `f`. -/
@[simp] theorem get_ofFn (f : (j : Fin n) → β j) : (ofFn f).get = f := by
  funext j
  have key : ∀ (p : (j : Fin n) × β j) (e : p.1 = j), p = ⟨j, f j⟩ →
      cast (congrArg β e) p.2 = f j := by
    rintro p e rfl
    exact cast_eq _ _
  exact key _ (by simp [ofFn]) (by simp [ofFn])

end FinTable

/-- The contents of the memory `m` as data: the entry at every address, in
address order. -/
structure MemTable (m : Mem) where
  entries : Array (BitVec m.data)
  size_eq : entries.size = 2 ^ m.addr

namespace MemTable

variable {m : Mem}

/-- The table of the contents `f`. -/
def ofFn (f : m.Contents) : MemTable m :=
  ⟨Array.ofFn fun i : Fin (2 ^ m.addr) => f (BitVec.ofFin i), by simp⟩

/-- The entry at `a`. -/
def get (t : MemTable m) (a : BitVec m.addr) : BitVec m.data :=
  t.entries[a.toNat]'(Nat.lt_of_lt_of_eq a.isLt t.size_eq.symm)

/-- The table of `f` reads as `f`. -/
@[simp] theorem get_ofFn (f : m.Contents) : (ofFn f).get = f := by
  funext a
  simp only [ofFn, get, Array.getElem_ofFn]
  rfl

end MemTable

/-- The calls `l` records, forced: both functions tabulated. -/
def ExternLog.force {I : Interface} (l : ExternLog I) : ExternLog I :=
  ⟨(FinTable.ofFn (β := fun _ => Bool) l.rd).get,
    (FinTable.ofFn (β := fun m => Option I.actions[m].arg.denote) l.wr).get⟩

theorem ExternLog.force_eq {I : Interface} (l : ExternLog I) : l.force = l := by
  cases l
  simp [force]

namespace Module

/-- Whether forcing tabulates a state of the module: a node's, and a
memory's whose addresses have at most `mems` bits. -/
def forces (mems : Nat) {I : Interface} : Module I → Bool
  | node _ _ => true
  | mem m => m.addr ≤ mems
  | _ => false

/-- A state of `M` as forcing it gives it: the table of the children's at a
node (`FinTable`), of the entries at a memory (`MemTable`), and the state
itself at a register or an extern. -/
def Forced (O : Oracle) : {I : Interface} → Module I → Type
  | _, reg r => r.ty.denote
  | _, mem m => MemTable m
  | _, extern name I args => (O.denot name I args).State
  | _, @node S _ children => FinTable S.length fun j => (children j).State O

/-- The state a forced state stands for: at a node or a memory, the
function that reads the table. -/
def ofForced (O : Oracle) : {I : Interface} → (M : Module I) → M.Forced O → M.State O
  | _, reg _, v => v
  | _, mem _, t => t.get
  | _, extern _ _ _, x => x
  | _, node _ _, t => t.get

/-- The state `s` forced: a memory's entries tabulated, and at a node the
table of its children's states, each forced if forcing tabulates it
(`forces mems`) and taken as it is otherwise. -/
def forced (O : Oracle) (mems : Nat) : {I : Interface} → (M : Module I) → M.State O → M.Forced O
  | _, reg _, v => v
  | _, mem _, f => MemTable.ofFn f
  | _, extern _ _ _, x => x
  | _, node _ children, s =>
    FinTable.ofFn fun j =>
      if (children j).forces mems then (children j).ofForced O ((children j).forced O mems (s j))
      else s j

theorem ofForced_forced (O : Oracle) (mems : Nat) : {I : Interface} → (M : Module I) →
    (s : M.State O) → M.ofForced O (M.forced O mems s) = s
  | _, reg _, _ => rfl
  | _, mem _, f => MemTable.get_ofFn f
  | _, extern _ _ _, _ => rfl
  | _, node _ children, s => by
    show (FinTable.ofFn fun j => if (children j).forces mems then
      (children j).ofForced O ((children j).forced O mems (s j)) else s j).get = s
    rw [FinTable.get_ofFn]
    funext j
    split
    · exact ofForced_forced O mems (children j) (s j)
    · rfl

/-- The state `s` of a module tree, forced (`forced`): the function at
every node tabulated, and the contents of every memory whose addresses
have at most `mems` bits, so that reading them is a lookup. -/
def force (O : Oracle) (mems : Nat) {I : Interface} (M : Module I) (s : M.State O) :
    M.State O :=
  if M.forces mems then M.ofForced O (M.forced O mems s) else s

theorem force_eq (O : Oracle) (mems : Nat) {I : Interface} (M : Module I) (s : M.State O) :
    M.force O mems s = s := by
  unfold force
  split
  · exact ofForced_forced O mems M s
  · rfl

/-- The address width up to which a tick forces a memory's contents
(`Design.tickForced`): 256 entries, few enough to tabulate at every tick,
so that the reads of a small memory stay lookups however long the run. A
larger one keeps its contents as the commits leave them, the writes of a
tick over the contents before it, unless the run forces them itself
(`Stimulus.run`). -/
def tickMems : Nat := 8

/-- A log of `M` as forcing it gives it: the table of the children's at a
node (`FinTable`), and the log itself at a leaf, which holds no function
but an extern's, forced (`ExternLog.force`). -/
def LogForced : {I : Interface} → Module I → Type
  | _, reg r => RegLog r.ty
  | _, mem m => MemLog m
  | _, extern _ I _ => ExternLog I
  | _, @node S _ children => FinTable S.length fun j => (children j).Log

/-- The log a forced log stands for: at a node, the function that reads
the table. -/
def Log.ofForced : {I : Interface} → (M : Module I) → M.LogForced → M.Log
  | _, reg _, l => l
  | _, mem _, l => l
  | _, extern _ _ _, l => l
  | _, node _ _, t => t.get

/-- The log `l` forced: an extern's functions tabulated, and at a node the
table of its children's logs, each forced. -/
def Log.forced : {I : Interface} → (M : Module I) → M.Log → M.LogForced
  | _, reg _, l => l
  | _, mem _, l => l
  | _, extern _ _ _, l => ExternLog.force l
  | _, node _ children, l =>
    FinTable.ofFn fun j => Log.ofForced (children j) (Log.forced (children j) (l j))

theorem Log.ofForced_forced : {I : Interface} → (M : Module I) → (l : M.Log) →
    Log.ofForced M (Log.forced M l) = l
  | _, reg _, _ => rfl
  | _, mem _, _ => rfl
  | _, extern _ _ _, l => ExternLog.force_eq l
  | _, node _ children, l => by
    show (FinTable.ofFn fun j => Log.ofForced (children j) (Log.forced (children j) (l j))).get = l
    rw [FinTable.get_ofFn]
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
def runScheduleForced (mode : Mode) (O : Oracle) (c : String) :
    {I : Interface} → (M : Module I) → Option (TickEnv I) → List String → M.State O → M.Log →
      M.Log × TickOut I × Fired
  | _, reg _, _, _, _, L => (L, TickOut.empty _, Fired.empty)
  | _, mem _, _, _, _, L => (L, TickOut.empty _, Fired.empty)
  | _, extern _ _ _, _, _, _, L => (L, TickOut.empty _, Fired.empty)
  | _, @node S body children, env, path, R, L =>
    (body.schedule c).foldl
      (fun acc item =>
        let r := body.runItem mode (fun j => invoker mode O S[j].1 (children j))
          (fun j Rj Lj =>
            match runScheduleForced mode O c (children j) none (path ++ [S[j].1]) Rj Lj with
            | (Lj, _, fj) => (Lj, fj))
          env path R item acc
        (Log.force (node body children) r.1, r.2))
      (L, TickOut.empty _, Fired.empty)

theorem runSchedule_eq_forced_at (mode : Mode) (O : Oracle) (c : String) :
    {I : Interface} → (M : Module I) → (env : Option (TickEnv I)) → (path : List String) →
      (R : M.State O) → (L : M.Log) →
      M.runSchedule mode O c env path R L = M.runScheduleForced mode O c env path R L
  | _, reg _, _, _, _, _ => rfl
  | _, mem _, _, _, _, _ => rfl
  | _, extern _ _ _, _, _, _, _ => rfl
  | _, @node S body children, env, path, R, L => by
    have ih : ∀ (j : Fin S.length) (p : List String) (Rj : (children j).State O)
        (Lj : (children j).Log),
        (children j).runSchedule mode O c none p Rj Lj =
          (children j).runScheduleForced mode O c none p Rj Lj :=
      fun j p Rj Lj => runSchedule_eq_forced_at mode O c (children j) none p Rj Lj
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
(`Module.runScheduleForced`) and the state after the commit
(`Module.force`, memories up to `Module.tickMems`). It is `tick`
(`tick_eq_forced`), which the compiled code runs as this, so that a run of
ticks reads each state as a lookup. -/
def tickForced (mode : Mode) (O : Oracle) (D : Design) (c : String) (env : TickEnv D.iface)
    (s : D.State O) (resets : String → Bool := fun _ => false) : D.State O × TickResult D :=
  match D.top.runScheduleForced mode O c (some env) [] s (Module.Log.empty D.top) with
  | (L, out, fired) =>
    (D.top.force O Module.tickMems (D.top.commit O c D.resets resets s L), ⟨L, out, fired⟩)

/-- The compiled code runs a tick with its log and its state forced. -/
@[csimp] theorem tick_eq_forced : @tick = @tickForced := by
  funext mode O D c env s resets
  simp only [tick, tickForced, Module.runSchedule_eq_forced, Module.force_eq]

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
