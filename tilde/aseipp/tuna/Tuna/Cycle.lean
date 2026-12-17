-- SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
-- SPDX-License-Identifier: Apache-2.0

module

public import Tuna.State

/-!
# The cycle semantics

"Semantics 2: cycles (Kôika)" of `notes/design.md`: what one tick of a
clock does to a design. The items of the clock's schedule run in order,
each rule against the state the cycle started in (`R`) and the log of the
rules that ran before it in the cycle (`L`). A rule builds its own log
(`ℓ`) of the reads and writes it makes; it aborts when one of them would
break the illusion that the rules ran one at a time, and then nothing it
did counts (Kôika's Figures 1 and 2). At the end of the tick, every
register on the clock takes the latest value written to it, or its initial
value if its reset is asserted, every memory on the clock applies its
port-0 write and then its port-1 write, and every extern applies the
action calls it received, then the end of the cycle and, if one of its
methods is on the clock, the asserted resets of the clock, as the oracle
says. A reset reaches the externs of its clock's domain only, at a tick
and, for an asynchronous one, at once (`Design.asyncReset`), as in the
kernel (`Module.reset`).

The semantics is compositional, like the kernel's: a node evaluates its
code against its children's *invokers* (`Invoker`), which say what a call
of each method does to the child's part of the log, and never against
their syntax. A register's invoker is Kôika's Figure 2, and a memory's is
Figure 2 with the memory as the unit of conflicts and forwarding by
address; an extern's is given by the oracle; a node's runs the method's
body against its own children's invokers (`Module.invoker`). Logs follow
the module tree as states do (`Module.Log`), so nothing is flattened: a
rule of a sub-instance runs where the parent's schedule says
(`SchedItem.inst`) against the sub-instance's part of the state and log.

`Body.cycleEval` mirrors the kernel's `Body.eval` case by case, with logs
in place of pending states: the same evaluation order, the same α check
and the same β check (in `Mode.strict`). As in the kernel, a rule never
reads its own writes: a port-1 read forwards only what earlier rules of
the cycle wrote through port 0.
-/

@[expose] public section

namespace Tuna

/-! ## Register logs -/

/-- What the rules of a cycle did to one register: whether they read it
through port 0 and through port 1, and what they wrote through each port.
This is Kôika's log for one register in the form of its circuits (§6); it
is exact, because the rules of Figure 2 only ask whether a read or a write
through a port happened, and never let a register be written twice through
one port in a cycle. -/
structure RegLog (τ : Ty) where
  rd0 : Bool
  rd1 : Bool
  wr0 : Option τ.denote
  wr1 : Option τ.denote
  deriving DecidableEq, Repr

namespace RegLog

variable {τ : Ty}

/-- Nothing read, nothing written. -/
def empty : RegLog τ := ⟨false, false, none, none⟩

/-- The log of `older` followed by `newer`, Kôika's `L ++ ℓ`: a read
happened if it happened in either, and a write in `newer` hides one in
`older`. (Figure 2 lets the two logs write a port at most once between
them, so nothing is lost when the logs are those of a run.) -/
def append (older newer : RegLog τ) : RegLog τ where
  rd0 := older.rd0 || newer.rd0
  rd1 := older.rd1 || newer.rd1
  wr0 := newer.wr0.or older.wr0
  wr1 := newer.wr1.or older.wr1

/-- The value the register holds after the cycle that wrote `l`, if it
held `old` before: the port-1 write, else the port-0 write, else `old`. -/
def latest (l : RegLog τ) (old : τ.denote) : τ.denote := (l.wr1.or l.wr0).getD old

/-- Whether the log records nothing. -/
def isEmpty (l : RegLog τ) : Bool := !l.rd0 && !l.rd1 && l.wr0.isNone && l.wr1.isNone

/-- Kôika's Read0 for the register called `name` holding `R` at the start
of the cycle: it aborts if an earlier rule wrote the register through
either port, since the value read would not be the one a rule running
alone after it would see. Otherwise it marks the read in the rule's log
`ℓ` and returns `R`. -/
def read0 (name : String) (R : τ.denote) (L ℓ : RegLog τ) : Except Failure (RegLog τ × τ.denote) :=
  if L.wr0.isSome || L.wr1.isSome then .error (.read0AfterWrite name)
  else .ok ({ ℓ with rd0 := true }, R)

/-- Kôika's Read1: it aborts if an earlier rule wrote the register through
port 1. Otherwise it marks the read and returns the value an earlier rule
wrote through port 0 (`L`), if any, else `R`. The paper also forwards the
rule's own port-0 write (`L ++ ℓ`); here, as in the kernel, a rule's reads
see the state it started in, and never its own writes. -/
def read1 (name : String) (R : τ.denote) (L ℓ : RegLog τ) :
    Except Failure (RegLog τ × τ.denote) :=
  if L.wr1.isSome then .error (.read1AfterWrite1 name)
  else .ok ({ ℓ with rd1 := true }, L.wr0.getD R)

/-- Kôika's Write0 of `v`: it aborts if the cycle so far, this rule
included (`L ++ ℓ`), wrote the register through either port or read it
through port 1. Otherwise it records the write in `ℓ`. -/
def write0 (name : String) (v : τ.denote) (L ℓ : RegLog τ) : Except Failure (RegLog τ) :=
  if (L.append ℓ).wr0.isSome || (L.append ℓ).wr1.isSome || (L.append ℓ).rd1 then
    .error (.write0Conflict name)
  else .ok { ℓ with wr0 := some v }

/-- Kôika's Write1 of `v`: it aborts if the cycle so far, this rule
included, wrote the register through port 1. Otherwise it records the
write in `ℓ`. -/
def write1 (name : String) (v : τ.denote) (L ℓ : RegLog τ) : Except Failure (RegLog τ) :=
  if (L.append ℓ).wr1.isSome then .error (.write1Conflict name)
  else .ok { ℓ with wr1 := some v }

/-- Prints what the log records, as `rd0, rd1, wr0 := v, wr1 := v` with
the parts that did not happen left out. -/
def format (l : RegLog τ) : Std.Format :=
  Std.Format.joinSep
    ((if l.rd0 then [Std.Format.text "rd0"] else []) ++
      (if l.rd1 then [Std.Format.text "rd1"] else []) ++
      (match l.wr0 with
       | some v => [Std.Format.text "wr0 := " ++ repr v]
       | none => []) ++
      (match l.wr1 with
       | some v => [Std.Format.text "wr1 := " ++ repr v]
       | none => []))
    ", "

@[simp] theorem append_empty (l : RegLog τ) : l.append empty = l := by
  cases l; simp [append, empty]

@[simp] theorem empty_append (l : RegLog τ) : empty.append l = l := by
  cases l; simp [append, empty]

theorem append_assoc (a b c : RegLog τ) : (a.append b).append c = a.append (b.append c) := by
  cases a; cases b; cases c; simp [append, Bool.or_assoc, Option.or_assoc]

end RegLog

/-! ## Memory logs -/

/-- What the rules of a cycle did to one memory: whether they read it
through port 0 and through port 1, at any address, and the address and
data they wrote through each port. The memory as a whole is the unit of
conflicts, as a register is (Kôika's rules with a register for the
memory), so a cycle writes it at most once per port and the log is exact
in the same way as `RegLog`: the conflict rules only ask whether a port
was used, and forwarding asks only for the port-0 write's address. -/
structure MemLog (m : Mem) where
  rd0 : Bool
  rd1 : Bool
  wr0 : Option (BitVec m.addr × BitVec m.data)
  wr1 : Option (BitVec m.addr × BitVec m.data)
  deriving DecidableEq, Repr

namespace MemLog

variable {m : Mem}

/-- Nothing read, nothing written. -/
def empty : MemLog m := ⟨false, false, none, none⟩

/-- The log of `older` followed by `newer`, as `RegLog.append`: a read
happened if it happened in either, and a write in `newer` hides one in
`older`. -/
def append (older newer : MemLog m) : MemLog m where
  rd0 := older.rd0 || newer.rd0
  rd1 := older.rd1 || newer.rd1
  wr0 := newer.wr0.or older.wr0
  wr1 := newer.wr1.or older.wr1

/-- Whether the log records nothing. -/
def isEmpty (l : MemLog m) : Bool := !l.rd0 && !l.rd1 && l.wr0.isNone && l.wr1.isNone

/-- Kôika's Read0 at the address `a`, for the memory called `name` holding
`R` at the start of the cycle: it aborts if an earlier rule wrote the
memory through either port, at any address. Otherwise it marks the read
in the rule's log `ℓ` and returns the entry of `R` at `a`. -/
def read0 (name : String) (R : m.Contents) (a : BitVec m.addr) (L ℓ : MemLog m) :
    Except Failure (MemLog m × BitVec m.data) :=
  if L.wr0.isSome || L.wr1.isSome then .error (.read0AfterWrite name)
  else .ok ({ ℓ with rd0 := true }, R a)

/-- The entry at `a` as port 1 sees it after the earlier rules' log `L`:
what `L`'s port-0 write wrote, if it wrote at `a`, else the entry of
`R`. -/
def forward (R : m.Contents) (a : BitVec m.addr) (L : MemLog m) : BitVec m.data :=
  match L.wr0 with
  | some (a', d) => if a' = a then d else R a
  | none => R a

/-- Kôika's Read1 at the address `a`: it aborts if an earlier rule wrote
the memory through port 1, at any address. Otherwise it marks the read and
returns the entry at `a` as the earlier rules' port-0 write left it
(`forward`). As for a register, the rule's own port-0 write is not
forwarded. -/
def read1 (name : String) (R : m.Contents) (a : BitVec m.addr) (L ℓ : MemLog m) :
    Except Failure (MemLog m × BitVec m.data) :=
  if L.wr1.isSome then .error (.read1AfterWrite1 name)
  else .ok ({ ℓ with rd1 := true }, forward R a L)

/-- Kôika's Write0 of `w`, an address and data: it aborts if the cycle so
far, this rule included (`L ++ ℓ`), wrote the memory through either port
or read it through port 1, at any address. Otherwise it records the write
in `ℓ`. -/
def write0 (name : String) (w : BitVec m.addr × BitVec m.data) (L ℓ : MemLog m) :
    Except Failure (MemLog m) :=
  if (L.append ℓ).wr0.isSome || (L.append ℓ).wr1.isSome || (L.append ℓ).rd1 then
    .error (.write0Conflict name)
  else .ok { ℓ with wr0 := some w }

/-- Kôika's Write1 of `w`: it aborts if the cycle so far, this rule
included, wrote the memory through port 1. Otherwise it records the
write in `ℓ`. -/
def write1 (name : String) (w : BitVec m.addr × BitVec m.data) (L ℓ : MemLog m) :
    Except Failure (MemLog m) :=
  if (L.append ℓ).wr1.isSome then .error (.write1Conflict name)
  else .ok { ℓ with wr1 := some w }

/-- The contents after the cycle that wrote `l`, if they were `R` before:
the port-0 write, then the port-1 write. Both apply when their addresses
differ, and the port-1 write wins at the same address. -/
def apply (l : MemLog m) (R : m.Contents) : m.Contents :=
  let R := match l.wr0 with
    | some (a, d) => Mem.update R a d
    | none => R
  match l.wr1 with
  | some (a, d) => Mem.update R a d
  | none => R

/-- Prints what the log records, as `rd0, rd1, wr0[0x0#2] := 0x05#8,
wr1[0x1#2] := 0x07#8` with the parts that did not happen left out. -/
def format (l : MemLog m) : Std.Format :=
  let write (port : String) : Option (BitVec m.addr × BitVec m.data) → List Std.Format
    | some (a, d) => [Std.Format.text (port ++ "[") ++ repr a ++ "] := " ++ repr d]
    | none => []
  Std.Format.joinSep
    ((if l.rd0 then [Std.Format.text "rd0"] else []) ++
      (if l.rd1 then [Std.Format.text "rd1"] else []) ++ write "wr0" l.wr0 ++ write "wr1" l.wr1)
    ", "

@[simp] theorem append_empty (l : MemLog m) : l.append empty = l := by
  cases l; simp [append, empty]

@[simp] theorem empty_append (l : MemLog m) : empty.append l = l := by
  cases l; simp [append, empty]

theorem append_assoc (a b c : MemLog m) : (a.append b).append c = a.append (b.append c) := by
  cases a; cases b; cases c; simp [append, Bool.or_assoc, Option.or_assoc]

/-- A cycle that wrote nothing leaves the contents as they were. -/
@[simp] theorem apply_empty (R : m.Contents) : (empty : MemLog m).apply R = R := rfl

end MemLog

/-! ## Extern logs -/

/-- What the rules of a cycle did to an extern: which of its value methods
they called (`rd`), and the argument of each of its action methods they
called (`wr`), by method. An extern's methods are its ports, in the order
of its interface: its value methods come before its action methods, as a
register's `rd0` comes before its writes, and its action methods in the
order they are declared, as `wr0` comes before `wr1`. So a value call
aborts after an action call of an earlier rule of the cycle, and an action
call after a call of the same or a later action method, in an earlier
rule or the same one (`Module.externInvoker`): the calls of a cycle are
made in method order, the order in which they take effect at its end
(`Module.commit`). As with Kôika's `rd0`, the value calls are recorded for
the circuits only, which check them at the end of the rule (`Leaf.wf`); no
conflict rule asks for them. -/
@[ext] structure ExternLog (I : Interface) where
  rd : (m : Fin I.values.length) → Bool
  wr : (m : Fin I.actions.length) → Option I.actions[m].arg.denote

namespace ExternLog

variable {I : Interface}

/-- No calls. -/
def empty : ExternLog I := ⟨fun _ => false, fun _ => none⟩

/-- The calls of `older` and then `newer`: a value method was called if it
was in either, and an action call in `newer` hides one of the same method
in `older`. -/
def append (older newer : ExternLog I) : ExternLog I :=
  ⟨fun m => older.rd m || newer.rd m, fun m => (newer.wr m).or (older.wr m)⟩

/-- `l` with value method `m` called. -/
def markRead (l : ExternLog I) (m : Fin I.values.length) : ExternLog I :=
  { l with rd := updateAt l.rd m true }

/-- `l` with action method `m` called with `v`. -/
def markWrite (l : ExternLog I) (m : Fin I.actions.length) (v : I.actions[m].arg.denote) :
    ExternLog I :=
  { l with wr := updateAt (β := fun m => Option I.actions[m].arg.denote) l.wr m (some v) }

/-- Whether `l` has a call of an action method. -/
def anyAction (l : ExternLog I) : Bool :=
  (List.finRange I.actions.length).any fun k => (l.wr k).isSome

/-- The first action method from `m` on, in method order, that `l` has a
call of: `m` itself if it was called. -/
def actionFrom (l : ExternLog I) (m : Fin I.actions.length) : Option (Fin I.actions.length) :=
  (List.finRange I.actions.length).find? fun k => decide (m ≤ k) && (l.wr k).isSome

/-- Prints the calls: the value methods called, by name, then the action
calls as `meth(arg)`, each in method order. -/
def calls (l : ExternLog I) : List Std.Format :=
  (List.finRange I.values.length).filterMap (fun m =>
      if l.rd m then some (Std.Format.text I.values[m].name) else none) ++
    (List.finRange I.actions.length).filterMap fun m =>
      (l.wr m).map fun v => Std.Format.text (I.actions[m].name ++ "(") ++ repr v ++ ")"

/-- The state of the extern with meaning `d` after the action calls of
`l`, from `s`: the calls in method order, each applied to the state the
previous left; a call that fails on that state is skipped. -/
def apply (d : Denot I) (l : ExternLog I) (s : d.State) : d.State :=
  (List.finRange I.actions.length).foldl
    (fun s m =>
      match l.wr m with
      | none => s
      | some v =>
        match d.action m s v with
        | .ok s' => s'
        | .error _ => s)
    s

@[simp] theorem append_empty (l : ExternLog I) : l.append empty = l := by
  cases l; simp [append, empty]

@[simp] theorem empty_append (l : ExternLog I) : empty.append l = l := by
  cases l; simp [append, empty]

theorem append_assoc (a b c : ExternLog I) : (a.append b).append c = a.append (b.append c) := by
  cases a; cases b; cases c; simp [append, Bool.or_assoc, Option.or_assoc]

theorem anyAction_eq_false (l : ExternLog I) : l.anyAction = false ↔ ∀ k, l.wr k = none := by
  simp [anyAction]

theorem actionFrom_eq_none (l : ExternLog I) (m : Fin I.actions.length) :
    l.actionFrom m = none ↔ ∀ k, m ≤ k → l.wr k = none := by
  simp [actionFrom]

end ExternLog

/-! ## Module logs -/

namespace Module

/-- The log of a module tree for one cycle, shaped like its state: a
`RegLog` at a register, a `MemLog` at a memory, an `ExternLog` at an
extern, one log per child at a node. Unlike the state, it does not depend
on the oracle. -/
def Log : {I : Interface} → Module I → Type
  | _, reg r => RegLog r.ty
  | _, mem m => MemLog m
  | _, extern _ I => ExternLog I
  | _, @node S _ children => (j : Fin S.length) → (children j).Log

/-- The log with nothing in it. -/
def Log.empty : {I : Interface} → (M : Module I) → M.Log
  | _, reg _ => RegLog.empty
  | _, mem _ => MemLog.empty
  | _, extern _ _ => ExternLog.empty
  | _, node _ children => fun j => Log.empty (children j)

/-- The log of `older` followed by `newer`, pointwise. -/
def Log.append : {I : Interface} → {M : Module I} → M.Log → M.Log → M.Log
  | _, reg _, older, newer => RegLog.append older newer
  | _, mem _, older, newer => MemLog.append older newer
  | _, extern _ _, older, newer => ExternLog.append older newer
  | _, node _ children, older, newer => fun j => Log.append (M := children j) (older j) (newer j)

/-- What the log records, as (path from the module, what happened there),
for every register or memory read or written and every extern called, in
scope order. -/
def Log.entries : {I : Interface} → {M : Module I} → M.Log → List (List String × Std.Format)
  | _, reg _, l => if RegLog.isEmpty l then [] else [([], RegLog.format l)]
  | _, mem _, l => if MemLog.isEmpty l then [] else [([], MemLog.format l)]
  | _, extern _ _, l =>
    match ExternLog.calls l with
    | [] => []
    | calls => [([], Std.Format.joinSep calls ", ")]
  | _, @node S _ children, l =>
    (List.finRange S.length).flatMap fun j =>
      (Log.entries (M := children j) (l j)).map fun (p, f) => (S[j].1 :: p, f)

/-- Prints a log one line per register, memory or extern touched, as
`q.valid: rd0, wr0 := 0x0#1`, `rf: rd1, wr0[0x0#2] := 0x2a#8` or, for
an extern, the value methods called and the action calls,
`acc: peek, add(0x01#8)`: the simulator's view of what a cycle did. -/
def Log.format {I : Interface} {M : Module I} (l : M.Log) : Std.Format :=
  match l.entries with
  | [] => "nothing read or written"
  | es =>
    Std.Format.joinSep
      (es.map fun (p, f) =>
        (if p.isEmpty then Std.Format.nil else Std.Format.text (String.intercalate "." p ++ ": ")) ++
          f)
      Std.Format.line

theorem Log.append_empty : {I : Interface} → (M : Module I) → (l : M.Log) →
    l.append (Log.empty M) = l
  | _, reg _, l => RegLog.append_empty l
  | _, mem _, l => MemLog.append_empty l
  | _, extern _ _, l => ExternLog.append_empty l
  | _, node _ children, l => funext fun j => Log.append_empty (children j) (l j)

theorem Log.empty_append : {I : Interface} → (M : Module I) → (l : M.Log) →
    (Log.empty M).append l = l
  | _, reg _, l => RegLog.empty_append l
  | _, mem _, l => MemLog.empty_append l
  | _, extern _ _, l => ExternLog.empty_append l
  | _, node _ children, l => funext fun j => Log.empty_append (children j) (l j)

theorem Log.append_assoc : {I : Interface} → (M : Module I) → (a b c : M.Log) →
    (a.append b).append c = a.append (b.append c)
  | _, reg _, a, b, c => RegLog.append_assoc a b c
  | _, mem _, a, b, c => MemLog.append_assoc a b c
  | _, extern _ _, a, b, c => ExternLog.append_assoc a b c
  | _, node _ children, a, b, c => funext fun j => Log.append_assoc (children j) (a j) (b j) (c j)

end Module

/-! ## Invoking methods within a cycle -/

/-- What calling a method of the module `M` does within a cycle, given the
state `R` the cycle started in, the log `L` of the rules that ran earlier
in the cycle and the log `ℓ` of the current rule so far: the current
rule's log after the call and the call's result, or why the call aborts
the rule. A call never changes `R` or `L`. -/
structure Invoker (O : Oracle) {I : Interface} (M : Module I) where
  value : (m : Fin I.values.length) → I.values[m].arg.denote → M.State O → M.Log → M.Log →
    Except Failure (M.Log × I.values[m].ret.denote)
  action : (m : Fin I.actions.length) → I.actions[m].arg.denote → M.State O → M.Log → M.Log →
    Except Failure M.Log

namespace Body

variable {S : Scope} {O : Oracle} {children : (j : Fin S.length) → Module S[j].2}

/-- The state of a node over `children`: one state per child. It is
`(Module.node body children).State O` by definition. -/
abbrev ChildState (O : Oracle) (children : (j : Fin S.length) → Module S[j].2) : Type :=
  (j : Fin S.length) → (children j).State O

/-- The log of a node over `children`: one log per child. It is
`(Module.node body children).Log` by definition. -/
abbrev ChildLog (children : (j : Fin S.length) → Module S[j].2) : Type :=
  (j : Fin S.length) → (children j).Log

/-- The log with nothing in it. -/
def ChildLog.empty : ChildLog children := fun j => Module.Log.empty (children j)

/-- The log of `older` followed by `newer`, pointwise. -/
def ChildLog.append (older newer : ChildLog children) : ChildLog children :=
  fun j => (older j).append (newer j)

/-- The first child, in scope order, that is in `α`. -/
def firstCalled (α : List (Fin S.length)) : Option (Fin S.length) :=
  (List.finRange S.length).find? fun j => α.contains j

/-- Evaluates an action of a body over `children` within a cycle, with
`inv j` saying what calls of child `j`'s methods do, the state `R` the
cycle started in, the log `L` of the rules that ran earlier in the cycle,
the environment `ρ`, the current invocation's log `ℓ`, and Fjfj's α
(the children that received an action call, latest first) and β (the
value methods called, as (child, method position), latest first) so far.
Returns the action's value and the new `ℓ`, α and β, or why it failed.
It is the kernel's `Body.eval` with logs for pending states:

- `callValue j m arg` evaluates `arg` to `v`; in `Mode.strict` it fails if
  `(j, m)` is in β; it calls `(inv j).value m v` against `R j`, `L j` and
  `ℓ j`, puts the log it returns at `j`, records `(j, m)` in β and returns
  the result;
- `callAction j m arg` evaluates `arg` to `v`; it fails if `j` is in α
  (so `wr0` then `wr1` on one register fails here, before the ports are
  asked); it calls `(inv j).action m v` the same way, puts the log it
  returns at `j` and records `j` in α;
- a failure inside a call is the callee's to describe: a register, a
  memory or an extern whose ports conflict names itself, and an extern's
  oracle or a node wraps its failure in `Failure.inMethod`;
- `abort` fails; `ite` takes the first branch on `1#1`; `let_` binds;
  `seq` discards the unit its first action returns. -/
def cycleEval (mode : Mode) (inv : (j : Fin S.length) → Invoker O (children j))
    (R : ChildState O children) (L : ChildLog children) :
    {Γ : Ctx} → {τ : Ty} → Action S Γ τ → Env Γ → ChildLog children → List (Fin S.length) →
      List (Fin S.length × Nat) →
      Except Failure (τ.denote × ChildLog children × List (Fin S.length) × List (Fin S.length × Nat))
  | _, _, .const v, _, ℓ, α, β => .ok (v, ℓ, α, β)
  | _, _, .var x, ρ, ℓ, α, β => .ok (ρ.lookup x, ℓ, α, β)
  | _, _, .abort, _, _, _, _ => .error .abort
  | _, _, .let_ _ e body, ρ, ℓ, α, β =>
    match cycleEval mode inv R L e ρ ℓ α β with
    | .error f => .error f
    | .ok (v, ℓ, α, β) => cycleEval mode inv R L body (.cons v ρ) ℓ α β
  | _, _, .seq a b, ρ, ℓ, α, β =>
    match cycleEval mode inv R L a ρ ℓ α β with
    | .error f => .error f
    | .ok (_, ℓ, α, β) => cycleEval mode inv R L b ρ ℓ α β
  | _, _, .ite c t e, ρ, ℓ, α, β =>
    match cycleEval mode inv R L c ρ ℓ α β with
    | .error f => .error f
    | .ok (v, ℓ, α, β) =>
      if v = 1#1 then cycleEval mode inv R L t ρ ℓ α β else cycleEval mode inv R L e ρ ℓ α β
  | _, _, .unop op a, ρ, ℓ, α, β =>
    match cycleEval mode inv R L a ρ ℓ α β with
    | .error f => .error f
    | .ok (v, ℓ, α, β) => .ok (op.eval v, ℓ, α, β)
  | _, _, .binop op a b, ρ, ℓ, α, β =>
    match cycleEval mode inv R L a ρ ℓ α β with
    | .error f => .error f
    | .ok (v₁, ℓ, α, β) =>
      match cycleEval mode inv R L b ρ ℓ α β with
      | .error f => .error f
      | .ok (v₂, ℓ, α, β) => .ok (op.eval v₁ v₂, ℓ, α, β)
  | _, _, .callValue j m arg, ρ, ℓ, α, β =>
    match cycleEval mode inv R L arg ρ ℓ α β with
    | .error f => .error f
    | .ok (v, ℓ, α, β) =>
      if mode = .strict ∧ (j, m.val) ∈ β then
        .error (.repeatedValueCall S[j].1 S[j].2.values[m].name)
      else
        match (inv j).value m v (R j) (L j) (ℓ j) with
        | .error f => .error f
        | .ok (ℓj, r) => .ok (r, updateAt ℓ j ℓj, α, (j, m.val) :: β)
  | _, _, .callAction j m arg, ρ, ℓ, α, β =>
    match cycleEval mode inv R L arg ρ ℓ α β with
    | .error f => .error f
    | .ok (v, ℓ, α, β) =>
      if j ∈ α then .error (.repeatedActionCall S[j].1)
      else
        match (inv j).action m v (R j) (L j) (ℓ j) with
        | .error f => .error f
        | .ok ℓj => .ok (0#0, updateAt ℓ j ℓj, j :: α, β)

/-- Calls value method `m` of a body over `children` within a cycle:
evaluates its body with the argument bound to `arg` and nothing called
yet. It fails with `Failure.valueMethodWrites` if the body made an action
call, since a value method changes nothing. -/
def cycleValue (mode : Mode) (body : Body S) (inv : (j : Fin S.length) → Invoker O (children j))
    (m : Fin body.iface.values.length) (arg : body.iface.values[m].arg.denote)
    (R : ChildState O children) (L ℓ : ChildLog children) :
    Except Failure (ChildLog children × body.iface.values[m].ret.denote) :=
  match cycleEval mode inv R L (body.values m) (.cons arg .nil) ℓ [] [] with
  | .error f => .error f
  | .ok (v, ℓ, α, _) =>
    match firstCalled α with
    | some j => .error (.valueMethodWrites S[j].1 body.iface.values[m].name)
    | none => .ok (ℓ, v)

/-- Calls action method `m` of a body over `children` within a cycle:
evaluates its body with the argument bound to `arg` and nothing called
yet, and returns the log it leaves. -/
def cycleAction (mode : Mode) (body : Body S) (inv : (j : Fin S.length) → Invoker O (children j))
    (m : Fin body.iface.actions.length) (arg : body.iface.actions[m].arg.denote)
    (R : ChildState O children) (L ℓ : ChildLog children) : Except Failure (ChildLog children) :=
  match cycleEval mode inv R L (body.actions m) (.cons arg .nil) ℓ [] [] with
  | .error f => .error f
  | .ok (_, ℓ, _, _) => .ok ℓ

end Body

namespace Module

/-- The invoker of the register `r`, called `name` in its parent's scope:
Kôika's Figure 2. Its methods are in port order: values `rd0`, `rd1`,
actions `wr0`, `wr1`. -/
def regInvoker (O : Oracle) (name : String) (r : Reg) : Invoker O (reg r) where
  value
    | ⟨0, _⟩, _, R, L, ℓ => RegLog.read0 name R L ℓ
    | ⟨1, _⟩, _, R, L, ℓ => RegLog.read1 name R L ℓ
    | ⟨_ + 2, h⟩, _, _, _, _ => absurd h (by simp [Reg.iface])
  action
    | ⟨0, _⟩, v, _, L, ℓ => RegLog.write0 name v L ℓ
    | ⟨1, _⟩, v, _, L, ℓ => RegLog.write1 name v L ℓ
    | ⟨_ + 2, h⟩, _, _, _, _ => absurd h (by simp [Reg.iface])

/-- The invoker of the memory `m`, called `name` in its parent's scope:
Kôika's Figure 2 with the memory as the unit of conflicts (`MemLog`). Its
methods are in port order: values `rd0`, `rd1`, taking an address, and
actions `wr0`, `wr1`, taking an address above the data
(`Mem.splitWrite`). -/
def memInvoker (O : Oracle) (name : String) (m : Mem) : Invoker O (mem m) where
  value
    | ⟨0, _⟩, a, R, L, ℓ => MemLog.read0 name R a L ℓ
    | ⟨1, _⟩, a, R, L, ℓ => MemLog.read1 name R a L ℓ
    | ⟨_ + 2, h⟩, _, _, _, _ => absurd h (by simp [Mem.iface])
  action
    | ⟨0, _⟩, v, _, L, ℓ => MemLog.write0 name (m.splitWrite v) L ℓ
    | ⟨1, _⟩, v, _, L, ℓ => MemLog.write1 name (m.splitWrite v) L ℓ
    | ⟨_ + 2, h⟩, _, _, _, _ => absurd h (by simp [Mem.iface])

/-- The invoker of the extern `e` at interface `I`, called `name` in its
parent's scope, with the oracle's meaning. The extern's methods are ports
in the order of its interface, value methods first (`ExternLog`), with
Kôika's rules for ports:

- a value call aborts (`externValueAfterAction`) if a rule earlier in the
  cycle called an action method (`L`; as Kôika's Read0, it asks the
  earlier rules only, since a rule's value calls see the state it started
  in, in the kernel too). Otherwise it is the oracle's value method on the
  state the cycle started in, and it is recorded;
- an action call of method `m` aborts if the cycle so far, this rule
  included (`L ++ ℓ`), called `m` (`externActionTwice`) or an action
  method declared after `m` (`externActionOrder`): the calls of a cycle
  take effect in method order (`ExternLog.apply`), and in the kernel in
  the order they are made, so the two orders must agree. Otherwise the
  oracle's method must accept the call on the state the cycle started in,
  as in the kernel, and it is recorded, to take effect at the end of the
  cycle.

Failures of the oracle's methods are wrapped in `Failure.inMethod`. -/
def externInvoker (O : Oracle) (name e : String) (I : Interface) : Invoker O (extern e I) where
  value m v R L ℓ :=
    if ExternLog.anyAction L then .error (.externValueAfterAction name I.values[m].name)
    else
      match (O.denot e I).value m R v with
      | .error f => .error (.inMethod name I.values[m].name f)
      | .ok r => .ok (ExternLog.markRead ℓ m, r)
  action m v R L ℓ :=
    match ExternLog.actionFrom (ExternLog.append L ℓ) m with
    | some k =>
      if k = m then .error (.externActionTwice name I.actions[m].name)
      else .error (.externActionOrder name I.actions[m].name I.actions[k].name)
    | none =>
      match (O.denot e I).action m R v with
      | .error f => .error (.inMethod name I.actions[m].name f)
      | .ok _ => .ok (ExternLog.markWrite ℓ m v)

/-- The invoker of a module tree called `name` in its parent's scope: a
register's, a memory's or an extern's as above, and at a node the method
bodies run by `Body.cycleValue` and `Body.cycleAction` over its children's
invokers, their failures wrapped in `Failure.inMethod`. -/
def invoker (mode : Mode) (O : Oracle) : {I : Interface} → String → (M : Module I) → Invoker O M
  | _, name, reg r => regInvoker O name r
  | _, name, mem m => memInvoker O name m
  | _, name, extern e I => externInvoker O name e I
  | _, name, @node S body children =>
    { value := fun m v R L ℓ =>
        match body.cycleValue mode (fun j => invoker mode O S[j].1 (children j)) m v R L ℓ with
        | .error f => .error (.inMethod name body.iface.values[m].name f)
        | .ok r => .ok r
      action := fun m v R L ℓ =>
        match body.cycleAction mode (fun j => invoker mode O S[j].1 (children j)) m v R L ℓ with
        | .error f => .error (.inMethod name body.iface.actions[m].name f)
        | .ok ℓ => .ok ℓ }

end Module

/-! ## Schedules -/

/-- The environment's side of a tick of a design: an argument for every
value method of the top module (an output read wherever the schedule has
a `value` item), and for every action method (an input), the argument it
is driven with in this tick, or `none` if it is not driven. -/
structure TickEnv (I : Interface) where
  values : (m : Fin I.values.length) → I.values[m].arg.denote
  actions : (m : Fin I.actions.length) → Option I.actions[m].arg.denote

/-- The environment that drives no input and reads every output with
argument 0. -/
def TickEnv.silent (I : Interface) : TickEnv I := ⟨fun _ => 0, fun _ => none⟩

/-- What the environment got back from a tick: for every value method of
the top module, its result, and for every action method, whether the call
succeeded. `none` means the method was not called: it is not in the
schedule, or the input was not driven. -/
structure TickOut (I : Interface) where
  values : (m : Fin I.values.length) → Option (Except Failure I.values[m].ret.denote)
  actions : (m : Fin I.actions.length) → Option (Except Failure Unit)

/-- Nothing called. -/
def TickOut.empty (I : Interface) : TickOut I := ⟨fun _ => none, fun _ => none⟩

/-- Which rules ran in a tick, in schedule order, each named with the
path of the instance it belongs to, `q.rule`: those that took effect
(`fired`), and those that aborted with why (`failed`). A rule that writes
nothing still fires. -/
structure Fired where
  fired : List String
  failed : List (String × Failure)
  deriving DecidableEq, Repr, Inhabited

namespace Fired

/-- No rules. -/
def empty : Fired := ⟨[], []⟩

/-- The rules of `a`, then those of `b`. -/
def append (a b : Fired) : Fired := ⟨a.fired ++ b.fired, a.failed ++ b.failed⟩

instance : Append Fired := ⟨append⟩

/-- Records that the rule `name` fired. -/
def fire (r : Fired) (name : String) : Fired := ⟨r.fired ++ [name], r.failed⟩

/-- Records that the rule `name` aborted with `f`. -/
def fail (r : Fired) (name : String) (f : Failure) : Fired := ⟨r.fired, r.failed ++ [(name, f)]⟩

end Fired

namespace Body

variable {S : Scope} {O : Oracle} {children : (j : Fin S.length) → Module S[j].2}

/-- Runs one item of a body's schedule within a tick, given what calls of
its children's methods do (`inv`), what running a child's schedule does
(`sub`), the environment's calls if the body is the top module's (`env`),
the body's path from the top, and the state `R` the cycle started in. It
takes and returns the log of the cycle so far, the environment's results
and the rules run so far:

- `rule i` runs the rule's body with an empty log, nothing called and no
  variables; if it succeeds its log is appended to the cycle's, and
  otherwise the cycle's log stays as it was (Kôika's SeqLog and SeqFail);
- `inst j` runs child `j`'s schedule against its part of the state and of
  the log, and puts the log it returns (which extends the one it was
  given) at `j`;
- `value m` and `action m` call the body's method with the environment's
  argument, if there is one, as a rule would, and record the result; a
  successful call's log is appended to the cycle's like a rule's. -/
def runItem (mode : Mode) (body : Body S) (inv : (j : Fin S.length) → Invoker O (children j))
    (sub : (j : Fin S.length) → (children j).State O → (children j).Log → (children j).Log × Fired)
    (env : Option (TickEnv body.iface)) (path : List String) (R : ChildState O children) :
    SchedItem S body.iface body.rules.length → ChildLog children × TickOut body.iface × Fired →
      ChildLog children × TickOut body.iface × Fired
  | .rule i, (L, out, fired) =>
    match cycleEval mode inv R L body.rules[i].body .nil ChildLog.empty [] [] with
    | .error f => (L, out, fired.fail (String.intercalate "." (path ++ [body.rules[i].name])) f)
    | .ok (_, ℓ, _, _) =>
      (L.append ℓ, out, fired.fire (String.intercalate "." (path ++ [body.rules[i].name])))
  | .inst j, (L, out, fired) =>
    match sub j (R j) (L j) with
    | (Lj, fj) => (updateAt L j Lj, out, fired ++ fj)
  | .value m, (L, out, fired) =>
    match env with
    | none => (L, out, fired)
    | some e =>
      match body.cycleValue mode inv m (e.values m) R L ChildLog.empty with
      | .error f => (L, { out with values := updateAt out.values m (some (.error f)) }, fired)
      | .ok (ℓ, r) => (L.append ℓ, { out with values := updateAt out.values m (some (.ok r)) }, fired)
  | .action m, (L, out, fired) =>
    match env with
    | none => (L, out, fired)
    | some e =>
      match e.actions m with
      | none => (L, out, fired)
      | some v =>
        match body.cycleAction mode inv m v R L ChildLog.empty with
        | .error f => (L, { out with actions := updateAt out.actions m (some (.error f)) }, fired)
        | .ok ℓ => (L.append ℓ, { out with actions := updateAt out.actions m (some (.ok ())) }, fired)

end Body

namespace Module

/-- Runs the schedule of clock `c` of a module tree within a tick, from
the state `R` the cycle started in and the log `L` of the cycle so far;
`env` is the environment's calls if the module is the top one, and `path`
its path from the top. Returns the cycle's log afterwards (which extends
`L`), the environment's results and the rules run. A register, a memory
or an extern has no schedule and does nothing; a node runs its items in
order (`Body.runItem`), its children's schedules where `inst` items
say. -/
def runSchedule (mode : Mode) (O : Oracle) (c : String) :
    {I : Interface} → (M : Module I) → Option (TickEnv I) → List String → M.State O → M.Log →
      M.Log × TickOut I × Fired
  | _, reg _, _, _, _, L => (L, TickOut.empty _, Fired.empty)
  | _, mem _, _, _, _, L => (L, TickOut.empty _, Fired.empty)
  | _, extern _ _, _, _, _, L => (L, TickOut.empty _, Fired.empty)
  | _, @node S body children, env, path, R, L =>
    (body.schedule c).foldl
      (fun acc item =>
        body.runItem mode (fun j => invoker mode O S[j].1 (children j))
          (fun j Rj Lj =>
            match runSchedule mode O c (children j) none (path ++ [S[j].1]) Rj Lj with
            | (Lj, _, fj) => (Lj, fj))
          env path R item acc)
      (L, TickOut.empty _, Fired.empty)

/-- The register `r`'s value at the end of a tick of clock `c` that left
the log `L`, if it held `R`: the latest value written if it is on `c`
(`RegLog.latest`), its initial value instead if its reset is asserted in
the tick, and `R` if it is on another clock. -/
def commitReg (r : Reg) (c : String) (resets : String → Bool) (L : RegLog r.ty)
    (R : r.ty.denote) : r.ty.denote :=
  if r.clock = c then
    match r.reset with
    | some rs => if resets rs then r.init else L.latest R
    | none => L.latest R
  else R

/-- A register no rule touched keeps its value when no reset is asserted,
whatever the clock. -/
theorem commitReg_empty (r : Reg) (c : String) (R : r.ty.denote) :
    commitReg r c (fun _ => false) RegLog.empty R = R := by
  unfold commitReg
  split
  · split <;> rfl
  · rfl

/-- The memory `m`'s contents at the end of a tick of clock `c` that left
the log `L`, if they were `R`: the writes of the cycle applied
(`MemLog.apply`) if it is on `c`, and `R` if it is on another clock. A
memory has no reset to sample. -/
def commitMem (m : Mem) (c : String) (L : MemLog m) (R : m.Contents) : m.Contents :=
  if m.clock = c then L.apply R else R

/-- A memory no rule wrote keeps its contents, whatever the clock. -/
theorem commitMem_empty (m : Mem) (c : String) (R : m.Contents) :
    commitMem m c MemLog.empty R = R := by
  unfold commitMem
  split <;> rfl

/-- The resets a tick of clock `c` samples: those of the declarations
`rdecls` that are on `c` and asserted in the tick (`resets`), by name, in
declaration order. -/
def sampledResets (rdecls : List ResetDecl) (c : String) (resets : String → Bool) :
    List String :=
  (rdecls.filter fun d => d.clock == c && resets d.name).map (·.name)

/-- The resets a tick of clock `c` presents to an extern with interface
`I`: the resets it samples (`sampledResets`) if `I` has a method on `c`,
and none otherwise. A reset reaches an extern exactly when it is declared
on a clock that one of the extern's methods is on, as in the kernel
(`Module.reset`), the circuits, the C++ simulator and the SystemVerilog
(`externResets_eq`: the asserted resets of `c` declared on the clocks of
`I`'s methods). -/
def externResets (I : Interface) (rdecls : List ResetDecl) (c : String)
    (resets : String → Bool) : List String :=
  if I.hasClock c then sampledResets rdecls c resets else []

/-- The resets a tick presents to an extern are the asserted resets of the
tick's clock among those declared on the clocks of the extern's methods. -/
theorem externResets_eq (I : Interface) (rdecls : List ResetDecl) (c : String)
    (resets : String → Bool) :
    externResets I rdecls c resets =
      sampledResets (rdecls.filter fun d => I.hasClock d.clock) c resets := by
  unfold externResets sampledResets
  rw [List.filter_filter]
  split
  · rename_i h
    congr 1
    apply List.filter_congr
    intro d _
    by_cases hc : d.clock = c
    · subst hc; simp [h]
    · simp [hc]
  · rename_i h
    symm
    apply List.map_eq_nil_iff.mpr
    apply List.filter_eq_nil_iff.mpr
    intro d _
    by_cases hc : d.clock = c
    · subst hc; simp [h]
    · simp [hc]

/-- The state of an extern with meaning `d` at the end of a tick of clock
`c` that left the log `L`, if it was `R`, with the resets `resets` of the
declarations `rdecls` asserted: its action calls applied in method order
(`ExternLog.apply`), then the oracle's `tick c`, then the oracle's `reset`
of every reset the tick presents to it (`externResets`: the asserted
resets on `c`, in declaration order, if one of its methods is on `c`), so
that a reset wins over the cycle's calls, as a register's reset wins over
its writes. Every extern sees `tick c`, whatever the clocks of its
methods: what a clock means to an extern is the oracle's business, and the
library's ignore the ticks of other clocks. A reset is presented only
within its clock's domain. -/
def commitExtern {I : Interface} (d : Denot I) (c : String) (rdecls : List ResetDecl)
    (resets : String → Bool) (L : ExternLog I) (R : d.State) : d.State :=
  (externResets I rdecls c resets).foldl (fun s rs => d.reset rs s)
    (d.tick c (ExternLog.apply d L R))

/-- The state of a module tree at the end of a tick of clock `c` that
started in `R` and left the log `L`, with the resets `resets` of the
design's reset declarations `rdecls` asserted: every register as
`commitReg` says (it samples its own reset only), every memory as
`commitMem` says, every extern as `commitExtern` says (its action calls,
the oracle's `tick c`, then the asserted resets of `c` if one of its
methods is on `c`). -/
def commit (O : Oracle) (c : String) (rdecls : List ResetDecl) (resets : String → Bool) :
    {I : Interface} → (M : Module I) → M.State O → M.Log → M.State O
  | _, reg r, R, L => commitReg r c resets L R
  | _, mem m, R, L => commitMem m c L R
  | _, extern e I, R, L => commitExtern (O.denot e I) c rdecls resets L R
  | _, node _ children, R, L => fun j => commit O c rdecls resets (children j) (R j) (L j)

/-- Committing a memory's empty log leaves its contents as they were, for
every clock and whatever resets are asserted. -/
theorem commit_mem_empty (O : Oracle) (c : String) (rdecls : List ResetDecl)
    (resets : String → Bool) (m : Mem) (R : (mem m).State O) :
    (mem m).commit O c rdecls resets R (Log.empty (mem m)) = R :=
  commitMem_empty m c R

end Module

/-! ## Designs -/

/-- What a tick of a design did: the cycle's log, the environment's
results, and the rules that fired and failed. -/
structure TickResult (D : Design) where
  log : D.top.Log
  out : TickOut D.iface
  fired : Fired

namespace Design

/-- One tick of clock `c` from the state `s`, with the environment `env`
and the resets `resets` asserted: the top module's schedule for `c`
(`Module.runSchedule`) from an empty log, then the commit
(`Module.commit`, with the design's reset declarations). Returns the state
after the tick and what happened. -/
def tick (mode : Mode) (O : Oracle) (D : Design) (c : String) (env : TickEnv D.iface)
    (s : D.State O) (resets : String → Bool := fun _ => false) : D.State O × TickResult D :=
  match D.top.runSchedule mode O c (some env) [] s (Module.Log.empty D.top) with
  | (L, out, fired) => (D.top.commit O c D.resets resets s L, ⟨L, out, fired⟩)

/-- The asynchronous reset `rs` asserted between ticks: if the design
declares `rs` asynchronous, `Design.reset`, so every register with that
reset goes back to its initial value and every extern with a method on the
reset's clock does what the oracle's `reset` says; a synchronous reset
only takes effect when a tick samples it, so here it changes nothing. -/
def asyncReset (O : Oracle) (D : Design) (rs : String) (s : D.State O) : D.State O :=
  if D.resets.any fun d => d.name = rs ∧ d.kind = .async then D.reset O rs s else s

/-- One thing that can happen to a design in the cycle semantics. Clocks
interleave arbitrarily, so a run is any list of these. -/
inductive CycleEvent (D : Design) where
  /-- A tick of clock `c` with the environment `env` and the resets
  `resets` asserted (`Design.tick`). -/
  | tick (c : String) (env : TickEnv D.iface) (resets : String → Bool)
  /-- The asynchronous reset `rs` (`Design.asyncReset`). -/
  | asyncReset (rs : String)

/-- A tick of clock `c` with no inputs and no resets. -/
def CycleEvent.silent {D : Design} (c : String := "clk") : CycleEvent D :=
  .tick c (TickEnv.silent D.iface) fun _ => false

/-- An event of a cycle run and what came of it: the tick's result (`none`
for an asynchronous reset) and the state after the event. -/
structure CycleStep (O : Oracle) (D : Design) where
  result : Option (TickResult D)
  state : D.State O

/-- Prints a log of the design (`Module.Log.format`). -/
def formatLog (D : Design) (L : D.top.Log) : Std.Format := L.format

end Design

/-! ## Forcing states and logs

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
  | _, extern name I => (O.denot name I).State
  | _, @node S _ children => FinTable S.length fun j => (children j).State O

/-- The state a forced state stands for: at a node or a memory, the
function that reads the table. -/
def ofForced (O : Oracle) : {I : Interface} → (M : Module I) → M.Forced O → M.State O
  | _, reg _, v => v
  | _, mem _, t => t.get
  | _, extern _ _, x => x
  | _, node _ _, t => t.get

/-- The state `s` forced: a memory's entries tabulated, and at a node the
table of its children's states, each forced if forcing tabulates it
(`forces mems`) and taken as it is otherwise. -/
def forced (O : Oracle) (mems : Nat) : {I : Interface} → (M : Module I) → M.State O → M.Forced O
  | _, reg _, v => v
  | _, mem _, f => MemTable.ofFn f
  | _, extern _ _, x => x
  | _, node _ children, s =>
    FinTable.ofFn fun j =>
      if (children j).forces mems then (children j).ofForced O ((children j).forced O mems (s j))
      else s j

theorem ofForced_forced (O : Oracle) (mems : Nat) : {I : Interface} → (M : Module I) →
    (s : M.State O) → M.ofForced O (M.forced O mems s) = s
  | _, reg _, _ => rfl
  | _, mem _, f => MemTable.get_ofFn f
  | _, extern _ _, _ => rfl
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
  | _, extern _ I => ExternLog I
  | _, @node S _ children => FinTable S.length fun j => (children j).Log

/-- The log a forced log stands for: at a node, the function that reads
the table. -/
def Log.ofForced : {I : Interface} → (M : Module I) → M.LogForced → M.Log
  | _, reg _, l => l
  | _, mem _, l => l
  | _, extern _ _, l => l
  | _, node _ _, t => t.get

/-- The log `l` forced: an extern's functions tabulated, and at a node the
table of its children's logs, each forced. -/
def Log.forced : {I : Interface} → (M : Module I) → M.Log → M.LogForced
  | _, reg _, l => l
  | _, mem _, l => l
  | _, extern _ _, l => ExternLog.force l
  | _, node _ children, l =>
    FinTable.ofFn fun j => Log.ofForced (children j) (Log.forced (children j) (l j))

theorem Log.ofForced_forced : {I : Interface} → (M : Module I) → (l : M.Log) →
    Log.ofForced M (Log.forced M l) = l
  | _, reg _, _ => rfl
  | _, mem _, _ => rfl
  | _, extern _ _, l => ExternLog.force_eq l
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
  | _, extern _ _, _, _, _, L => (L, TickOut.empty _, Fired.empty)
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
  | _, extern _ _, _, _, _, _ => rfl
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
