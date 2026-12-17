-- SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
-- SPDX-License-Identifier: Apache-2.0

module

public import Tuna.Semantics.ForceState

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
action calls it received, then the end of the cycle and each of its reset
ports among the asserted resets of the clock, as the oracle says. A reset reaches the externs connected to it only, at a
tick of its clock and, for an asynchronous one, at once
(`Design.asyncReset`), as in the kernel (`Module.reset`). The commit walks
the tree by predicates over the ports of the module it reaches, the
clocks that tick and the resets asserted, composed with each child's
binding at a node (`Body.binds`). Before the schedule the tick sets the levels of
the resets of its clock, which code reads as values (`Module.rst`), and
after the commit it raises those of the asynchronous resets it asserts,
which take effect at its edge (`Design.sampledLevels`,
`Design.raisedLevels`).

The semantics is compositional, like the kernel's: a node evaluates its
code against its children's *invokers* (`Invoker`), which say what a call
of each method does to the child's part of the log, and never against
their syntax. A register's invoker is Kôika's Figure 2, and a memory's is
Figure 2 with the memory as the unit of conflicts and forwarding by
address; an extern's is given by the oracle; a node's runs the method's
body against its own children's invokers (`Module.invoker`). Logs follow
the module tree as states do (`Module.Log`), so nothing is flattened: a
rule of a sub-instance runs where the parent's schedule says
(`SchedItem.inst`) against the sub-instance's part of the state and log,
in the schedules of its clock ports that its binding connects to the
tick's clock (`Body.binds`, `Binding.ticking`).

`Body.cycleEval` mirrors the kernel's `Body.eval` case by case, with logs
in place of pending states: the same evaluation order, the same α check
and the same β check (in `Mode.strict`). As in the kernel, a rule never
reads its own writes: a port-1 read forwards only what earlier rules of
the cycle wrote through port 0.

The compiled code settles with the state forced after every pass
(`Design.settleAllForced`, with the tables of `Tuna.Semantics.ForceState`),
so that `Design.start`, `Design.tick` and `Design.asyncReset` here and
every later module run the forced settle; a tick's logs are forced in
`Tuna.Semantics.Force`, and so are `Design.runCycles` and `Design.cycles`,
which come after it there.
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
`ℓ` and returns `R`. No rule checks `rd0` afterwards: the mark is for the
circuits' `wf` only, as an extern's `rd` is. -/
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

end ExternLog

/-! ## Module logs -/

namespace Module

/-- The log of a module tree for one cycle, shaped like its state: a
`RegLog` at a register, a `MemLog` at a memory, an `ExternLog` at an
extern, nothing at a reset level, which no call changes and no read of
which conflicts with anything, one log per child at a node. Unlike the
state, it does not depend on the oracle. -/
def Log : {I : Interface} → Module I → Type
  | _, reg r => RegLog r.ty
  | _, mem m => MemLog m
  | _, extern _ I _ => ExternLog I
  | _, rst _ _ => Unit
  | _, @node S _ children => (j : Fin S.length) → (children j).Log

/-- The log with nothing in it. -/
def Log.empty : {I : Interface} → (M : Module I) → M.Log
  | _, reg _ => RegLog.empty
  | _, mem _ => MemLog.empty
  | _, extern _ _ _ => ExternLog.empty
  | _, rst _ _ => ()
  | _, node _ children => fun j => Log.empty (children j)

/-- The log of `older` followed by `newer`, pointwise. -/
def Log.append : {I : Interface} → {M : Module I} → M.Log → M.Log → M.Log
  | _, reg _, older, newer => RegLog.append older newer
  | _, mem _, older, newer => MemLog.append older newer
  | _, extern _ _ _, older, newer => ExternLog.append older newer
  | _, rst _ _, _, _ => ()
  | _, node _ children, older, newer => fun j => Log.append (M := children j) (older j) (newer j)

/-- What the log records, as (path from the module, what happened there),
for every register or memory read or written and every extern called, in
scope order. -/
def Log.entries : {I : Interface} → {M : Module I} → M.Log → List (List String × Std.Format)
  | _, reg _, l => if RegLog.isEmpty l then [] else [([], RegLog.format l)]
  | _, mem _, l => if MemLog.isEmpty l then [] else [([], MemLog.format l)]
  | _, extern _ _ _, l =>
    match ExternLog.calls l with
    | [] => []
    | calls => [([], Std.Format.joinSep calls ", ")]
  | _, rst _ _, _ => []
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
def externInvoker (O : Oracle) (name e : String) (I : Interface) (args : ExternArgs) :
    Invoker O (extern e I args) where
  value m v R L ℓ :=
    if ExternLog.anyAction L then .error (.externValueAfterAction name I.values[m].name)
    else
      match (O.denot e I args).value m R v with
      | .error f => .error (.inMethod name I.values[m].name f)
      | .ok r => .ok (ExternLog.markRead ℓ m, r)
  action m v R L ℓ :=
    match ExternLog.actionFrom (ExternLog.append L ℓ) m with
    | some k =>
      if k = m then .error (.externActionTwice name I.actions[m].name)
      else .error (.externActionOrder name I.actions[m].name I.actions[k].name)
    | none =>
      match (O.denot e I args).action m R v with
      | .error f => .error (.inMethod name I.actions[m].name f)
      | .ok _ => .ok (ExternLog.markWrite ℓ m v)

/-- The invoker of the level of the reset `rs` on `clock`:
`asserted` returns the level the cycle reads, `R`, and records nothing,
since a level changes only between cycles and before a tick's schedule
(`Design.tick`), so that no rule's read of it conflicts with anything. It
has no action method. -/
def rstInvoker (O : Oracle) (rs clock : String) : Invoker O (rst rs clock) where
  value
    | ⟨0, _⟩, _, R, _, ℓ => .ok (ℓ, BitVec.ofBool R)
    | ⟨_ + 1, h⟩, _, _, _, _ => absurd h (by simp [Interface.resetLevel])
  action m := absurd m.isLt (by simp [Interface.resetLevel])

/-- The invoker of a module tree called `name` in its parent's scope: a
register's, a memory's, an extern's or a reset level's as above, and at a
node the method
bodies run by `Body.cycleValue` and `Body.cycleAction` over its children's
invokers, their failures wrapped in `Failure.inMethod`. -/
def invoker (mode : Mode) (O : Oracle) : {I : Interface} → String → (M : Module I) → Invoker O M
  | _, name, reg r => regInvoker O name r
  | _, name, mem m => memInvoker O name m
  | _, name, extern e I args => externInvoker O name e I args
  | _, _, rst rs clock => rstInvoker O rs clock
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

/-! ## Derived resets

A derived reset's condition is read as a value is read, on a fixed state:
the state a tick's commit starts from, or the state a settle starts from,
never one that the same step has partly changed (see "Semantics 2" in
`notes/design.md`). -/

namespace DerivedReset

variable {S : Scope}

/-- Whether the derived reset `d` of a node over `children` is asserted on
the state `R`: its condition, evaluated as a value method with no argument
is from an empty log (`Body.cycleEval`, in `Mode.fjfj`), is the reset's
wire, and the reset is asserted when the wire is at its polarity's
asserted level. A condition that fails, or that makes an action call,
which a condition may not (`Problem.derivedResetWrites`), is not
asserted. -/
def asserted (O : Oracle) (children : (j : Fin S.length) → Module S[j].2)
    (R : Body.ChildState O children) (d : DerivedReset S) : Bool :=
  match Body.cycleEval .fjfj (fun j => Module.invoker .fjfj O S[j].1 (children j)) R
      Body.ChildLog.empty d.cond .nil Body.ChildLog.empty [] [] with
  | .ok (v, _, [], _) => v == BitVec.ofBool d.polarity.assertedLevel
  | _ => false

end DerivedReset

namespace Body

variable {S : Scope}

/-- The names of the derived resets of `body` over `children` asserted on
the state `R`, among those `join` takes by their clock and kind, in
declaration order: each condition evaluated on `R` (`DerivedReset.asserted`). -/
def derivedAsserted (O : Oracle) (body : Body S) (children : (j : Fin S.length) → Module S[j].2)
    (join : String → ResetKind → Bool) (R : ChildState O children) : List String :=
  (body.derived.filter fun d => join d.clock d.kind && d.asserted O children R).map (·.name)

end Body

namespace Module

/-- The names of the derived resets of a module tree asserted on the state
`s`, among those `join` takes by their clock, as the tree's root sees it
(through the bindings along the path), and their kind, each named by its
path joined with dots (`q.srst`), in pre-order: what a kernel event of
reset names (`Design.Event.reset`). -/
def derivedAssertedNames (O : Oracle) : (join : String → ResetKind → Bool) →
    {I : Interface} → (M : Module I) → M.State O → List String
  | _, _, reg _, _ => []
  | _, _, mem _, _ => []
  | _, _, extern _ _ _, _ => []
  | _, _, rst _ _, _ => []
  | join, _, @node S body children, s =>
    body.derivedAsserted O children join s ++
      (List.finRange S.length).flatMap fun j =>
        ((children j).derivedAssertedNames O (fun c k => join ((body.binds j).clock c) k) (s j)).map
          (S[j].1 ++ "." ++ ·)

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

/-- The environment's results, every failure told as `abort`. -/
def TickOut.forget {I : Interface} (out : TickOut I) : TickOut I :=
  ⟨fun m => (out.values m).map (Except.mapError fun _ => .abort),
   fun m => (out.actions m).map (Except.mapError fun _ => .abort)⟩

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

/-- The rules that fired and failed, every failure told as `abort`. -/
def forget (f : Fired) : Fired := ⟨f.fired, f.failed.map fun e => (e.1, .abort)⟩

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
- `inst j` runs child `j`'s schedules (`sub`: those of its clock ports
  bound to the tick's clock, `Module.runSchedule`) against its part of the
  state and of the log, and puts the log it returns (which extends the
  one it was given) at `j`;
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
`L`), the environment's results and the rules run. A register, a memory,
an extern or a reset level has no schedule and does nothing; a node runs
its items in order (`Body.runItem`), and where an `inst j` item says, the
schedules of child `j`'s clock ports that its binding connects to `c`, in
the child's port order (`Binding.ticking`, `runTicking`): a child with two
ports on `c` runs both schedules, one after the other, and a child with
none on `c` runs nothing. -/
def runSchedule (mode : Mode) (O : Oracle) : (c : String) →
    {I : Interface} → (M : Module I) → Option (TickEnv I) → List String → M.State O → M.Log →
      M.Log × TickOut I × Fired
  | _, _, reg _, _, _, _, L => (L, TickOut.empty _, Fired.empty)
  | _, _, mem _, _, _, _, L => (L, TickOut.empty _, Fired.empty)
  | _, _, extern _ _ _, _, _, _, L => (L, TickOut.empty _, Fired.empty)
  | _, _, rst _ _, _, _, _, L => (L, TickOut.empty _, Fired.empty)
  | c, _, @node S body children, env, path, R, L =>
    (body.schedule c).foldl
      (fun acc item =>
        body.runItem mode (fun j => invoker mode O S[j].1 (children j))
          (fun j Rj Lj =>
            ((body.binds j).ticking S[j].2 c).foldl
              (fun (acc : (children j).Log × Fired) c' =>
                match runSchedule mode O c' (children j) none (path ++ [S[j].1]) Rj acc.1 with
                | (Lj, _, fj) => (Lj, acc.2 ++ fj))
              (Lj, Fired.empty))
          env path R item acc)
      (L, TickOut.empty _, Fired.empty)

/-- Runs the schedules of the clocks `cs` of a module tree, one after the
other, from the state `R` the cycle started in and the log `L`, as an
`inst` item of its parent runs it (`runSchedule`): the log afterwards and
the rules run, in order. -/
def runTicking (mode : Mode) (O : Oracle) (cs : List String) {I : Interface} (M : Module I)
    (path : List String) (R : M.State O) (L : M.Log) : M.Log × Fired :=
  cs.foldl
    (fun (acc : M.Log × Fired) c' =>
      match runSchedule mode O c' M none path R acc.1 with
      | (Lj, _, fj) => (Lj, acc.2 ++ fj))
    (L, Fired.empty)

/-- The register `r`'s value at the end of a tick of the clocks `cs`, the
predicate over the names of the clock ports of its parent that holds of
those that tick, that left the log `L`, if it held `R`: the latest value
written if its clock ticks (`RegLog.latest`), its initial value instead if
its reset is among the resets `resets` asserted in the tick, and `R` if
its clock does not tick. -/
def commitReg (r : Reg) (cs resets : String → Bool) (L : RegLog r.ty)
    (R : r.ty.denote) : r.ty.denote :=
  if cs r.clock then
    match r.reset with
    | some rs => if resets rs then r.init else L.latest R
    | none => L.latest R
  else R

/-- The memory `m`'s contents at the end of a tick of the clocks `cs` that
left the log `L`, if they were `R`: the writes of the cycle applied
(`MemLog.apply`) if its clock ticks, and `R` otherwise. A memory has no
reset to sample. -/
def commitMem (m : Mem) (cs : String → Bool) (L : MemLog m) (R : m.Contents) : m.Contents :=
  if cs m.clock then L.apply R else R

/-- The state of an extern with meaning `d` and interface `I` at the end of
a tick of the clocks `cs` that left the log `L`, if it was `R`, with the
resets `resets` asserted: its action calls applied in method order
(`ExternLog.apply`), then the oracle's `tick cs`, then the oracle's
`reset` of each of its reset ports that is asserted (`Denot.resetPorts`),
so that a reset wins over the cycle's calls, as a register's reset wins
over its writes. Every extern sees `tick cs`, whatever its clock ports:
what a clock means to an extern is the oracle's business, and the
library's ignore the ticks of clocks other than theirs. A reset is
presented to an extern only if it is one of the extern's reset ports
(`Interface.resets`), which are explicit: nothing about the extern's
clocks or methods connects it to one. -/
def commitExtern {I : Interface} (d : Denot I) (cs resets : String → Bool) (L : ExternLog I)
    (R : d.State) : d.State :=
  d.resetPorts resets (d.tick cs (ExternLog.apply d L R))

/-- The resets asserted at the commit of a tick of the clocks `cs` at a
node whose body is `body` over `children`, which the cycle started in `R`,
with the reset ports `resets` asserted, over the node's reset namespace:
its reset ports as `resets` says, and its derived resets on a clock that
ticks, synchronous or asynchronous, whose conditions hold on `R`, the state
the cycle started in (`Body.derivedAsserted`): the commit samples a derived
reset as it samples a port. -/
def commitResets (O : Oracle) {S : Scope} (body : Body S)
    (children : (j : Fin S.length) → Module S[j].2) (cs resets : String → Bool)
    (R : Body.ChildState O children) : String → Bool :=
  let ds := body.derivedAsserted O children (fun c _ => cs c) R
  body.resetPred resets (fun x => ds.contains x)

/-- The resets a module's commit presents to its children, over its reset
namespace: at a node, `commitResets`, its derived resets joining; a leaf
has no children, and it is `resets`. -/
def commitPred (O : Oracle) : {I : Interface} → (M : Module I) → (cs resets : String → Bool) →
    M.State O → String → Bool
  | _, node body children, cs, resets, R => commitResets O body children cs resets R
  | _, _, _, resets, _ => resets

/-- The state of a module tree at the end of a tick of the clocks `cs` that
started in `R` and left the log `L`, with the resets `resets` asserted,
both predicates over the names of the tree's ports, given to each child
of a node through its binding (`Body.binds`), as `Module.reset` gives
resets, a node's derived resets on a clock that ticks joining them as its
conditions say on `R` (`commitResets`): every register as `commitReg` says
(it samples its own reset only), every memory as `commitMem` says, every
extern as `commitExtern` says (its action calls, the oracle's `tick cs`,
then its asserted reset ports), and every reset level as it is: the tick
sets the levels around its schedule and commit (`Design.tick`). -/
def commit (O : Oracle) : (cs resets : String → Bool) →
    {I : Interface} → (M : Module I) → M.State O → M.Log → M.State O
  | cs, resets, _, reg r, R, L => commitReg r cs resets L R
  | cs, _, _, mem m, R, L => commitMem m cs L R
  | cs, resets, _, extern e I args, R, L => commitExtern (O.denot e I args) cs resets L R
  | _, _, _, rst _ _, R, _ => R
  | cs, resets, _, node body children, R, L =>
    let rs := commitResets O body children cs resets R
    fun j =>
      commit O (fun x => cs ((body.binds j).clock x)) (fun x => rs ((body.binds j).reset x))
        (children j) (R j) (L j)

/-- The state `s` of a module tree after a *settle* that started from
`s₀`: the asynchronous derived resets take effect and every derived
reset's levels are set, each derived reset's condition evaluated on `s₀`
(`Body.derivedAsserted`), never on a state the settle has partly changed,
so that no evaluation order is needed. `p` is the resets asserted and `lv`
the levels set, over the names of the tree's ports, given to each child of
a node through its binding as `Module.reset` gives them, a node's
asynchronous derived resets joining `p` and every one of its derived
resets setting the levels of the ports bound to it (`Body.levelPred`):
every register with an asserted reset goes back to `init`, every extern
takes the oracle's `reset` of each of its asserted reset ports
(`Denot.resetPorts`), every reset level with a level set takes it, and
nothing else changes. At the top nothing is asserted and no level is set
(`Design.settle`): a settle is the derived resets' only, a tick or an
asynchronous reset having taken care of the ports. It is level-triggered:
an asynchronous derived reset asserted takes effect at every settle, not
only when it rises, as a register held in reset stays at `init`. -/
def settle (O : Oracle) : (p : String → Bool) → (lv : String → Option Bool) →
    {I : Interface} → (M : Module I) → (s₀ s : M.State O) → M.State O
  | p, _, _, reg r, _, s => r.denot.reset p s
  | _, _, _, mem _, _, s => s
  | p, _, _, extern e I args, _, s => (O.denot e I args).resetPorts p s
  | _, lv, _, rst name _, _, s => (lv name).getD s
  | p, lv, _, node body children, s₀, s =>
    let asyncs := body.derivedAsserted O children (fun _ k => k == .async) s₀
    let all := body.derivedAsserted O children (fun _ _ => true) s₀
    let p' := body.resetPred p (fun x => asyncs.contains x)
    let lv' := body.levelPred lv (fun x => all.contains x)
    fun j => settle O (fun x => p' ((body.binds j).reset x)) (fun x => lv' ((body.binds j).reset x))
      (children j) (s₀ j) (s j)

/-! ### Settles and commits as the compiled code runs them

The state `settle` and `commit` build at a node is a function of the
child, and the compiler takes an alternative whose value is a function an
argument more: what `settle` computes before `fun j`, the derived resets
asserted, it would compute again for every child, and `commitResets`,
itself a function of the reset's name, at every reset a child asks about.
Each condition would be evaluated once per child, or per reset of a
child, rather than once per node, and a flattened design, one node over
all its leaves, would evaluate every condition once per leaf. The copies
below take what a node's conditions say as an argument, data the node's
parent computes for each child (`settleAsserted`, `commitAsserted`) when
it builds the child's state, so that each condition is evaluated once per
node and pass; `@[csimp]` makes them what runs. -/

/-- The names of the derived resets of `M` itself asserted on `s₀`, the
asynchronous ones and all of them, which a settle of `M` reads
(`settle`): at a node, every condition evaluated once on `s₀`; nothing at
a leaf. -/
def settleAsserted (O : Oracle) : {I : Interface} → (M : Module I) → M.State O →
    List String × List String
  | _, reg _, _ => ([], [])
  | _, mem _, _ => ([], [])
  | _, extern _ _ _, _ => ([], [])
  | _, rst _ _, _ => ([], [])
  | _, node body children, s₀ =>
    let ds := body.derived.filter fun d => d.asserted O children s₀
    ((ds.filter fun d => d.kind == .async).map (·.name), ds.map (·.name))

/-- `settle` with what `M`'s own conditions say on `s₀` given, `a`
(`settleAsserted`), and each child's computed as its state is. -/
def settleWith (O : Oracle) : (p : String → Bool) → (lv : String → Option Bool) →
    {I : Interface} → (M : Module I) → List String × List String → (s₀ s : M.State O) →
    M.State O
  | p, _, _, reg r, _, _, s => r.denot.reset p s
  | _, _, _, mem _, _, _, s => s
  | p, _, _, extern e I args, _, _, s => (O.denot e I args).resetPorts p s
  | _, lv, _, rst name _, _, _, s => (lv name).getD s
  | p, lv, _, node body children, a, s₀, s =>
    let p' := body.resetPred p (fun x => a.1.contains x)
    let lv' := body.levelPred lv (fun x => a.2.contains x)
    fun j => settleWith O (fun x => p' ((body.binds j).reset x))
      (fun x => lv' ((body.binds j).reset x)) (children j) ((children j).settleAsserted O (s₀ j))
      (s₀ j) (s j)

/-- `settle` as the compiled code runs it (`settle_eq_fast`): each node's
conditions evaluated once (`settleWith`). -/
def settleFast (O : Oracle) (p : String → Bool) (lv : String → Option Bool) {I : Interface}
    (M : Module I) (s₀ s : M.State O) : M.State O :=
  M.settleWith O p lv (M.settleAsserted O s₀) s₀ s

theorem settleWith_eq (O : Oracle) : (p : String → Bool) → (lv : String → Option Bool) →
    {I : Interface} → (M : Module I) → (s₀ s : M.State O) →
    M.settleWith O p lv (M.settleAsserted O s₀) s₀ s = M.settle O p lv s₀ s
  | _, _, _, reg _, _, _ => rfl
  | _, _, _, mem _, _, _ => rfl
  | _, _, _, extern _ _ _, _, _ => rfl
  | _, _, _, rst _ _, _, _ => rfl
  | p, lv, _, node body children, s₀, s => by
    have h : (node body children).settleAsserted O s₀ =
        (body.derivedAsserted O children (fun _ k => k == .async) s₀,
          body.derivedAsserted O children (fun _ _ => true) s₀) := by
      simp only [settleAsserted, Body.derivedAsserted, List.filter_filter, Bool.true_and]
    funext j
    simp only [settleWith, settle]
    rw [h]
    exact settleWith_eq O _ _ (children j) (s₀ j) (s j)

/-- The compiled code settles with each node's conditions evaluated once. -/
@[csimp] theorem settle_eq_fast : @settle = @settleFast := by
  funext O p lv I M s₀ s
  exact (settleWith_eq O p lv M s₀ s).symm

/-- The names of the derived resets of `M` itself asserted at the commit
of a tick of the clocks `cs` that started in `R`, which the commit of `M`
reads (`commitResets`): at a node, every condition on a clock that ticks
evaluated once on `R`; nothing at a leaf. -/
def commitAsserted (O : Oracle) : {I : Interface} → (M : Module I) → (cs : String → Bool) →
    M.State O → List String
  | _, reg _, _, _ => []
  | _, mem _, _, _ => []
  | _, extern _ _ _, _, _ => []
  | _, rst _ _, _, _ => []
  | _, node body children, cs, R => body.derivedAsserted O children (fun c _ => cs c) R

/-- `commit` with what `M`'s own conditions say on `R` given, `ds`
(`commitAsserted`), and each child's computed as its state is. -/
def commitWith (O : Oracle) : (cs resets : String → Bool) →
    {I : Interface} → (M : Module I) → List String → M.State O → M.Log → M.State O
  | cs, resets, _, reg r, _, R, L => commitReg r cs resets L R
  | cs, _, _, mem m, _, R, L => commitMem m cs L R
  | cs, resets, _, extern e I args, _, R, L => commitExtern (O.denot e I args) cs resets L R
  | _, _, _, rst _ _, _, R, _ => R
  | cs, resets, _, node body children, ds, R, L =>
    let rs := body.resetPred resets (fun x => ds.contains x)
    fun j =>
      let cs' := fun x => cs ((body.binds j).clock x)
      commitWith O cs' (fun x => rs ((body.binds j).reset x)) (children j)
        ((children j).commitAsserted O cs' (R j)) (R j) (L j)

/-- `commit` as the compiled code runs it (`commit_eq_fast`): each node's
conditions evaluated once (`commitWith`). -/
def commitFast (O : Oracle) (cs resets : String → Bool) {I : Interface} (M : Module I)
    (R : M.State O) (L : M.Log) : M.State O :=
  M.commitWith O cs resets (M.commitAsserted O cs R) R L

theorem commitWith_eq (O : Oracle) : (cs resets : String → Bool) →
    {I : Interface} → (M : Module I) → (R : M.State O) → (L : M.Log) →
    M.commitWith O cs resets (M.commitAsserted O cs R) R L = M.commit O cs resets R L
  | _, _, _, reg _, _, _ => rfl
  | _, _, _, mem _, _, _ => rfl
  | _, _, _, extern _ _ _, _, _ => rfl
  | _, _, _, rst _ _, _, _ => rfl
  | cs, resets, _, node body children, R, L => by
    funext j
    simp only [commitWith, commitAsserted, commit, commitResets]
    exact commitWith_eq O _ _ (children j) (R j) (L j)

/-- The compiled code commits with each node's conditions evaluated once. -/
@[csimp] theorem commit_eq_fast : @commit = @commitFast := by
  funext O cs resets I M R L
  exact (commitWith_eq O cs resets M R L).symm

end Module

/-! ## Designs -/

/-- What a tick of a design did: the cycle's log, the environment's
results, and the rules that fired and failed. -/
structure TickResult (D : Design) where
  log : D.top.Log
  out : TickOut D.iface
  fired : Fired

namespace Design

/-- The schedule and the commit of a tick of clock `c` from the state `s`
its schedule reads, with the environment `env` and the resets `resets`
asserted: the top module's schedule for `c` (`Module.runSchedule`) from an
empty log, then the commit (`Module.commit`) of the clock `c` and the
resets of `c` that the tick asserts (`Design.sampledPred`), which are what
it samples: a reset port of another clock is sampled at a tick of that
clock. `Design.tick` is this between the levels of the resets of `c` it
sets. Returns the state after the commit and what happened. -/
def tickCore (mode : Mode) (O : Oracle) (D : Design) (c : String) (env : TickEnv D.iface)
    (s : D.State O) (resets : String → Bool := fun _ => false) : D.State O × TickResult D :=
  match D.top.runSchedule mode O c (some env) [] s (Module.Log.empty D.top) with
  | (L, out, fired) => (D.top.commit O (· == c) (D.sampledPred c resets) s L, ⟨L, out, fired⟩)

/-- A settle of the design (`Module.settle`) from the state `s`: its
asynchronous derived resets whose conditions hold on `s` take effect, and
the levels of the ports bound to its derived resets take what their
conditions say on `s`. A design without derived resets is left as it is. -/
def settle (O : Oracle) (D : Design) (s : D.State O) : D.State O :=
  D.top.settle O (fun _ => false) (fun _ => none) s s

/-- The design settled: `Design.settle` again and again, `settlePasses`
times, one pass more than the design has asynchronous derived resets, and
none if it has no derived resets, which a pass would leave as it is. Each
pass evaluates every condition on the state the pass starts from and then
applies them, so the passes reach what the RTL's wires reach at once: an
asynchronous derived reset whose condition reads what another one resets
is asserted on the state the other's pass leaves, along a cascade of any
depth, which a well-formed design keeps acyclic and so shorter than its
asynchronous derived resets (`Design.settlePasses`), the last pass setting
every level from the settled state. A pass more changes nothing: a
register reset again stays at `init`, an extern's `reset` presented again
is idempotent (as `notes/design.md`, "Agreement", requires), and a level
set again takes the same value. -/
def settleAll (O : Oracle) (D : Design) (s : D.State O) : D.State O :=
  Nat.iterate (D.settle O) D.settlePasses s

/-- `settleAll` with the state forced after every pass (`Module.force`,
memories up to `Module.tickMems`), so that a pass reads the state the one
before it left as a lookup, rather than through every earlier pass's
closures, two reads each; with no passes, the state forced once, so that
a settle always leaves a forced state (`Design.tickForced` relies on it)
and never forces one twice in a row. It is `settleAll`
(`settleAll_eq_forced`), which everything compiled after it runs as this:
`start`, `tick` and `asyncReset` below, and every later module. -/
def settleAllForced (O : Oracle) (D : Design) (s : D.State O) : D.State O :=
  match D.settlePasses with
  | 0 => D.top.force O Module.tickMems s
  | n => Nat.iterate (fun s => D.top.force O Module.tickMems (D.settle O s)) n s

/-- The compiled code runs a settle with its state forced after every pass. -/
@[csimp] theorem settleAll_eq_forced : @settleAll = @settleAllForced := by
  funext O D s
  unfold settleAll settleAllForced
  cases D.settlePasses with
  | zero => exact (Module.force_eq O _ D.top s).symm
  | succ n =>
    show Nat.iterate (D.settle O) (n + 1) s =
      Nat.iterate (fun s => D.top.force O Module.tickMems (D.settle O s)) (n + 1) s
    simp only [show ∀ x : D.State O, D.top.force O Module.tickMems x = x from
      Module.force_eq O _ D.top]
    rfl

/-- The state a simulation starts in: the initial state (`Design.init`)
settled (`Design.settleAll`), so that the derived resets' levels and the
asynchronous ones asserted at the start hold before the first event, as
they do in the RTL at time 0. `Design.init` is the kernel's start. -/
def start (O : Oracle) (D : Design) : D.State O := D.settleAll O (D.init O)

/-- One tick of clock `c` from the state `s`, with the environment `env`
and the resets `resets` asserted: the levels of the resets of `c` set from
what the tick asserts (`sampledLevels`) and the design settled
(`Design.settleAll`), so that the derived resets' levels are current and
the asynchronous ones asserted have taken effect before the schedule reads
the state; then the schedule and the commit (`tickCore`), the commit
sampling the derived resets of `c` on the state the schedule read; then
the levels of the asynchronous resets it asserts raised (`raisedLevels`),
which take effect at the edge, and the design settled again, the wires
after the edge. Returns the state after the tick and what happened. -/
def tick (mode : Mode) (O : Oracle) (D : Design) (c : String) (env : TickEnv D.iface)
    (s : D.State O) (resets : String → Bool := fun _ => false) : D.State O × TickResult D :=
  let r := D.tickCore mode O c env (D.settleAll O (D.setLevels O (D.sampledLevels c resets) s))
    resets
  (D.settleAll O (D.setLevels O (D.raisedLevels c resets) r.1), r.2)

/-- The asynchronous reset `rs` asserted between ticks: if `rs` is an
asynchronous reset port of the design, its level raised (`Design.level`)
and then `Design.reset`, so every register with that reset goes back to
its initial value and every extern connected to it does what the oracle's
`reset` says, then the design settled, the derived resets that read it
taking effect, in a cascade too (`Design.settleAll`); the level stays
raised until the next tick of the reset's clock sets it (`sampledLevels`). A synchronous reset only takes
effect when a tick samples it, so here it changes nothing. -/
def asyncReset (O : Oracle) (D : Design) (rs : String) (s : D.State O) : D.State O :=
  if D.isAsync rs then D.settleAll O (D.reset O (· == rs) (D.level O rs true s)) else s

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

end Tuna
