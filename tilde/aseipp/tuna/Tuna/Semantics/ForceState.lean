-- SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
-- SPDX-License-Identifier: Apache-2.0

module

public import Tuna.Semantics.State

/-!
# Forcing states

A state of a module tree is a function at every node, and the semantics
builds each one from the one before it: the state after a tick is
`fun j => commit … (R j) (L j)` over the state `R` the tick started in
(`Module.commit`), and a settle's pass builds on the state the pass before
it left (`Module.settle`). Nothing remembers what such a function
returned, so a read of the state after `t` ticks replays the `t` commits
before it, and a read after a settle every pass of it.

The compiled code forces them instead: the function at every node is
tabulated once (`FinTable`) and read back from the table, and so are the
contents of a memory small enough to enumerate (`MemTable`), which the
commit otherwise wraps in the writes of every tick (`Mem.update`).
Forcing is the identity (`Module.force_eq`). It comes before the cycle
semantics, whose settle is computed forced (`Design.settleAllForced`,
`@[csimp]`, in `Tuna.Semantics.Cycle` right after `Design.settleAll`),
so that everything compiled after it, the start of a run, an asynchronous
reset and a tick among them, runs the forced settle. Logs are forced in
`Tuna.Semantics.Force`.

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

namespace Module

/-- Whether forcing tabulates a state of the module: a node's, and a
memory's whose addresses have at most `mems` bits. -/
def forces (mems : Nat) {I : Interface} : Module I → Bool
  | node _ _ => true
  | mem m => m.addr ≤ mems
  | _ => false

/-- A state of `M` as forcing it gives it: the table of the children's at a
node (`FinTable`), of the entries at a memory (`MemTable`), and the state
itself at a register, an extern or a reset level. -/
def Forced (O : Oracle) : {I : Interface} → Module I → Type
  | _, reg r => r.ty.denote
  | _, mem m => MemTable m
  | _, extern name I args => (O.denot name I args).State
  | _, rst _ _ => Bool
  | _, @node S _ children => FinTable S.length fun j => (children j).State O

/-- The state a forced state stands for: at a node or a memory, the
function that reads the table. -/
def ofForced (O : Oracle) : {I : Interface} → (M : Module I) → M.Forced O → M.State O
  | _, reg _, v => v
  | _, mem _, t => t.get
  | _, extern _ _ _, x => x
  | _, rst _ _, b => b
  | _, node _ _, t => t.get

/-- The state `s` forced: a memory's entries tabulated, and at a node the
table of its children's states, each forced if forcing tabulates it
(`forces mems`) and taken as it is otherwise. -/
def forced (O : Oracle) (mems : Nat) : {I : Interface} → (M : Module I) → M.State O → M.Forced O
  | _, reg _, v => v
  | _, mem _, f => MemTable.ofFn f
  | _, extern _ _ _, x => x
  | _, rst _ _, b => b
  | _, node _ children, s =>
    FinTable.ofFn fun j =>
      if (children j).forces mems then (children j).ofForced O ((children j).forced O mems (s j))
      else s j

theorem ofForced_forced (O : Oracle) (mems : Nat) : {I : Interface} → (M : Module I) →
    (s : M.State O) → M.ofForced O (M.forced O mems s) = s
  | _, reg _, _ => rfl
  | _, mem _, f => MemTable.get_ofFn f
  | _, extern _ _ _, _ => rfl
  | _, rst _ _, _ => rfl
  | _, node _ children, s => by
    simp only [ofForced, forced, FinTable.get_ofFn]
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
  split <;> simp [ofForced_forced]

/-- The address width up to which a settle, and so a tick, forces a
memory's contents (`Design.settleAllForced`): 256 entries, few enough to
tabulate at every tick, so that the reads of a small memory stay lookups
however long the run. A larger one keeps its contents as the commits
leave them, the writes of a tick over the contents before it, unless the
run forces them itself (`Stimulus.run`). -/
def tickMems : Nat := 8

end Module

end Tuna
