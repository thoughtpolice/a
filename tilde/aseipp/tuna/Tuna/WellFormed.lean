-- SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
-- SPDX-License-Identifier: Apache-2.0

module

public import Tuna.Syntax

/-!
# Well-formedness

What typing does not check and the semantics assume, the section
"Well-formedness" of `notes/design.md`. Typing already guarantees that
every call names a method of an instance in scope with an argument of the
right type; the checks here are about names (clocks and resets), clock
domains, schedules, and the static β check:

1. **Declarations.** The design declares each clock once and each reset
   name once, so that a name means one clock, or one reset on one clock of
   one kind. Every clock that a register, a memory, a method signature (of
   a node's own interface or of an extern) or a rule names is one of
   `Design.clocks`; a register's reset is one of `Design.resets`, on the
   register's clock.
2. **Clock discipline.** An action call in a rule or an action method is
   on the caller's clock. A value method calls no action method. Value
   calls may cross clocks; `Tuna.Lint` reports them.
3. **Schedules.** For every declared clock `c`, a rule is in `schedule c`
   exactly once if `c` is its clock and never otherwise; `inst j` is in it
   exactly once if child `j` has a rule on `c` anywhere below it, and at
   most once otherwise; a `value m` or `action m` item is in it at most
   once, and only if `c` is the method's clock.
4. **Static β.** Along any control-flow path, a rule or method calls a
   given value method of a given instance at most once, unless the
   method's argument is `unit`, in which case every call returns the same
   value (`Action.valueCallCounts`).

`Design.problems` returns every violation, so the one function is both
the decision procedure (`Design.WF`) and the diagnostic. A problem names
the module it was found in by its path from the top, as instance names,
and the rule, method, register or instance involved by name.
-/

@[expose] public section

namespace Tuna

/-! ## Problems -/

/-- A way in which a design is not well formed. Each carries `path`, the
instance names from the top to the module the problem is in (`[]` for the
top module), and the names of what is involved. A register's or a
memory's problems are its parent's: `path` is the parent's and `reg` or
`site` the instance name (the design's name for a design whose top module
is a register or a memory). `caller` is the name of a rule or of a method
of the module at `path`. -/
inductive Problem where
  /-- The design declares the clock `clock` more than once. -/
  | clockDeclaredTwice (clock : String)
  /-- The design declares a reset named `reset` more than once, on one
  clock or on several, of one kind or of both. -/
  | resetDeclaredTwice (reset : String)
  /-- `site`, a register, a memory, a rule or a method signature, names a
  clock that the design does not declare. A method signature of an extern is reported at
  the extern's own path, as one of a node's own interface is at the
  node's. -/
  | undeclaredClock (path : List String) (site : String) (clock : String)
  /-- The register `reg` names a reset that the design does not declare. -/
  | undeclaredReset (path : List String) (reg : String) (reset : String)
  /-- The register `reg` has the reset `reset`, which belongs to a clock
  other than the register's. -/
  | resetOnOtherClock (path : List String) (reg reset : String)
  /-- `caller`, on `callerClock`, calls action method `meth` of instance
  `inst`, which is on `calleeClock`. -/
  | actionOnOtherClock (path : List String) (caller : String) (inst meth : String)
      (callerClock calleeClock : String)
  /-- The body of value method `meth` calls an action method of the
  instance `inst`. -/
  | valueMethodWrites (path : List String) (meth inst : String)
  /-- `rule` is not in the schedule of its clock `clock`. -/
  | ruleNotScheduled (path : List String) (rule clock : String)
  /-- `rule` is in the schedule of its clock `clock` more than once. -/
  | ruleScheduledTwice (path : List String) (rule clock : String)
  /-- `rule` is in the schedule of `clock`, which is not its clock. -/
  | ruleOnOtherSchedule (path : List String) (rule clock : String)
  /-- The instance `inst` has a rule on `clock`, its own or a descendant's,
  but no `inst` item for it is in the schedule of `clock`. -/
  | instNotScheduled (path : List String) (inst clock : String)
  /-- An `inst` item for the instance `inst` is in the schedule of `clock`
  more than once. -/
  | instScheduledTwice (path : List String) (inst clock : String)
  /-- A `value` or `action` item for method `meth` is in the schedule of
  `clock` more than once. -/
  | methodScheduledTwice (path : List String) (meth clock : String)
  /-- A `value` or `action` item for method `meth` is in the schedule of
  `clock`, which is not the method's clock. -/
  | methodOnOtherSchedule (path : List String) (meth clock : String)
  /-- `caller` may call value method `meth` of instance `inst` more than
  once along one control-flow path, and the method takes an argument (the
  static β check). -/
  | repeatedValueCall (path : List String) (caller : String) (inst meth : String)
  deriving DecidableEq, Repr

/-- A path as it is printed: the instance names joined by dots, and
`(top)` for the top module. -/
def formatPath : List String → String
  | [] => "(top)"
  | path => String.intercalate "." path

namespace Problem

/-- A problem as one line, starting with the path of its module. -/
def format : Problem → Std.Format
  | clockDeclaredTwice clock => s!"the design declares clock {clock} more than once"
  | resetDeclaredTwice reset => s!"the design declares reset {reset} more than once"
  | undeclaredClock p site clock =>
    s!"{formatPath p}: {site} names the undeclared clock {clock}"
  | undeclaredReset p reg reset =>
    s!"{formatPath p}: register {reg} names the undeclared reset {reset}"
  | resetOnOtherClock p reg reset =>
    s!"{formatPath p}: register {reg} has the reset {reset}, which is on another clock"
  | actionOnOtherClock p caller inst meth callerClock calleeClock =>
    s!"{formatPath p}: {caller}, on {callerClock}, calls action method {inst}.{meth}, " ++
      s!"on {calleeClock}"
  | valueMethodWrites p meth inst =>
    s!"{formatPath p}: value method {meth} calls an action method of {inst}"
  | ruleNotScheduled p rule clock =>
    s!"{formatPath p}: rule {rule} is not in the schedule of its clock {clock}"
  | ruleScheduledTwice p rule clock =>
    s!"{formatPath p}: rule {rule} is in the schedule of {clock} more than once"
  | ruleOnOtherSchedule p rule clock =>
    s!"{formatPath p}: rule {rule} is in the schedule of {clock}, which is not its clock"
  | instNotScheduled p inst clock =>
    s!"{formatPath p}: instance {inst} has rules on {clock} but is not in its schedule"
  | instScheduledTwice p inst clock =>
    s!"{formatPath p}: instance {inst} is in the schedule of {clock} more than once"
  | methodScheduledTwice p meth clock =>
    s!"{formatPath p}: method {meth} is in the schedule of {clock} more than once"
  | methodOnOtherSchedule p meth clock =>
    s!"{formatPath p}: method {meth} is in the schedule of {clock}, which is not its clock"
  | repeatedValueCall p caller inst meth =>
    s!"{formatPath p}: {caller} may call {inst}.{meth} more than once on one path"

instance : Std.ToFormat Problem := ⟨format⟩

end Problem

/-! ## Counting value calls (static β)

Fjfj allows one call of each value method of each instance per rule or
method invocation (β). The reason is hardware: a value method is one
circuit with one set of argument wires, so a caller can use it with one
argument at a time. The kernel does not enforce β by default (only
`Mode.strict` does), since every read of an invocation sees the state it
started in and a repeated call changes nothing; checking it here, before
anything runs, is what lets `flatten` inline methods without changing what
a design does. A method taking `unit` has one possible argument and is
exempt, which covers every register read. The check is per control-flow
path, so a call in each branch of an `ite` is one call. -/

/-- For each (instance, value method position) an action calls, the most
calls of it along any one control-flow path, in the order in which the
calls first appear. Positions are numbers, as `Action.valueCalls` gives
them. -/
abbrev CallCounts (S : Scope) : Type := List ((Fin S.length × Nat) × Nat)

namespace CallCounts

variable {S : Scope}

/-- Combines `n` into the count of `k` with `f`, or appends `k` with the
count `n` if the table has none. `f` is `+` or `max`, for both of which a
missing count, `0`, combined with `n` is `n`. -/
def insertWith (f : Nat → Nat → Nat) (k : Fin S.length × Nat) (n : Nat) :
    CallCounts S → CallCounts S
  | [] => [(k, n)]
  | (k', n') :: t => if k' = k then (k', f n' n) :: t else (k', n') :: insertWith f k n t

/-- The counts of `t` then `u`, one after the other on a path: counts add. -/
def seq (t u : CallCounts S) : CallCounts S :=
  u.foldl (fun acc (k, n) => insertWith (· + ·) k n acc) t

/-- The counts of a choice between `t` and `u`: a path takes one of them,
so a count is the larger of the two. -/
def alt (t u : CallCounts S) : CallCounts S :=
  u.foldl (fun acc (k, n) => insertWith max k n acc) t

/-- The count of `k`, `0` if the table has none. -/
def get (t : CallCounts S) (k : Fin S.length × Nat) : Nat := (t.lookup k).getD 0

/-- The sum of the counts. -/
def total (t : CallCounts S) : Nat := (t.map (·.2)).sum

theorem total_insertWith_add (k : Fin S.length × Nat) (n : Nat) (t : CallCounts S) :
    total (insertWith (· + ·) k n t) = total t + n := by
  induction t with
  | nil => simp [insertWith, total]
  | cons e t ih =>
    obtain ⟨k', n'⟩ := e
    by_cases h : k' = k
    · simp [insertWith, total, h]; omega
    · simp only [total] at ih
      simp [insertWith, total, h, ih]; omega

theorem total_insertWith_max_le (k : Fin S.length × Nat) (n : Nat) (t : CallCounts S) :
    total (insertWith max k n t) ≤ total t + n := by
  induction t with
  | nil => simp [insertWith, total]
  | cons e t ih =>
    obtain ⟨k', n'⟩ := e
    by_cases h : k' = k
    · simp [insertWith, total, h]; omega
    · simp only [total] at ih
      simp [insertWith, total, h]; omega

theorem total_seq (t u : CallCounts S) : total (seq t u) = total t + total u := by
  induction u generalizing t with
  | nil => simp [seq, total]
  | cons e u ih =>
    obtain ⟨k, n⟩ := e
    have := ih (insertWith (· + ·) k n t)
    simp only [seq, List.foldl_cons] at this ⊢
    rw [this, total_insertWith_add]
    simp [total]; omega

theorem total_alt_le (t u : CallCounts S) : total (alt t u) ≤ total t + total u := by
  induction u generalizing t with
  | nil => simp [alt, total]
  | cons e u ih =>
    obtain ⟨k, n⟩ := e
    have := ih (insertWith max k n t)
    have := total_insertWith_max_le k n t
    simp only [alt, List.foldl_cons] at *
    simp [total] at *; omega

end CallCounts

namespace Action

variable {S : Scope}

/-- The β table of an action (`CallCounts`): sequencing (`let_`, `seq`,
the operands of an operator, a call's argument before the call) adds
counts, and `ite` adds the condition's counts to the larger of the two
branches' counts, since a run takes one branch. An `abort` ends a path,
which can only lower its counts, so it counts nothing. -/
def valueCallCounts {Γ : Ctx} {τ : Ty} : Action S Γ τ → CallCounts S
  | const _ | var _ | abort => []
  | let_ _ e body => CallCounts.seq e.valueCallCounts body.valueCallCounts
  | seq a b => CallCounts.seq a.valueCallCounts b.valueCallCounts
  | ite c t e =>
    CallCounts.seq c.valueCallCounts (CallCounts.alt t.valueCallCounts e.valueCallCounts)
  | unop _ a => a.valueCallCounts
  | binop _ a b => CallCounts.seq a.valueCallCounts b.valueCallCounts
  | callValue i m arg => CallCounts.seq arg.valueCallCounts [((i, m.val), 1)]
  | callAction _ _ arg => arg.valueCallCounts

/-- No path makes more value calls than the action has: the table's total
is at most the length of `valueCalls`. Without an `ite` the two agree, as
the tests check. -/
theorem valueCallCounts_total_le {Γ : Ctx} {τ : Ty} (a : Action S Γ τ) :
    a.valueCallCounts.total ≤ a.valueCalls.length := by
  induction a with
  | const | var | abort => simp [valueCallCounts, valueCalls, CallCounts.total]
  | let_ _ _ _ ihe ihb =>
    simp only [valueCallCounts, valueCalls, CallCounts.total_seq, List.length_append]; omega
  | seq _ _ iha ihb =>
    simp only [valueCallCounts, valueCalls, CallCounts.total_seq, List.length_append]; omega
  | ite c t e ihc iht ihe =>
    have := CallCounts.total_alt_le t.valueCallCounts e.valueCallCounts
    simp only [valueCallCounts, valueCalls, CallCounts.total_seq, List.length_append]; omega
  | unop _ _ ih => simpa [valueCallCounts, valueCalls] using ih
  | binop _ _ _ iha ihb =>
    simp only [valueCallCounts, valueCalls, CallCounts.total_seq, List.length_append]; omega
  | callValue _ _ _ ih =>
    simp only [valueCallCounts, valueCalls, CallCounts.total_seq, List.length_append]
    simp only [CallCounts.total] at ih ⊢
    simp; omega
  | callAction _ _ _ ih => simpa [valueCallCounts, valueCalls] using ih

end Action

/-! ## The checks -/

namespace Problems

variable {S : Scope}

/-- The problems of the design's own declarations: every clock and every
reset name it declares more than once, each once, in the order of their
first declarations. -/
def declarations (D : Design) : List Problem :=
  let twice (names : List String) : List String :=
    names.eraseDups.filter fun n => 2 ≤ names.count n
  (twice D.clocks).map .clockDeclaredTwice ++
    (twice (D.resets.map (·.name))).map .resetDeclaredTwice

/-- The problems of a method signature's clock: `undeclaredClock` if the
design does not declare it. -/
def sigClock (clocks : List String) (path : List String) (name clock : String) :
    List Problem :=
  if clocks.contains clock then [] else [.undeclaredClock path name clock]

/-- The clocks of an interface's method signatures, value methods first,
for a module at `path`. -/
def iface (clocks : List String) (path : List String) (I : Interface) : List Problem :=
  I.values.flatMap (fun sig => sigClock clocks path sig.name sig.clock) ++
    I.actions.flatMap (fun sig => sigClock clocks path sig.name sig.clock)

/-- The problems of the register `r`, whose instance name is `name` in
the module at `path`: its clock is declared, its reset is declared and on
its clock. -/
def reg (D : Design) (path : List String) (name : String) (r : Reg) : List Problem :=
  sigClock D.clocks path name r.clock ++
    match r.reset with
    | none => []
    | some rs =>
      match D.resets.find? (·.name == rs) with
      | none => [.undeclaredReset path name rs]
      | some decl => if decl.clock = r.clock then [] else [.resetOnOtherClock path name rs]

/-- The problems of the memory `m`, whose instance name is `name` in the
module at `path`: its clock is declared. A memory has no reset. -/
def mem (D : Design) (path : List String) (name : String) (m : Mem) : List Problem :=
  sigClock D.clocks path name m.clock

/-- The action calls of `a`, the body of the rule or method `caller` on
`clock` in the module at `path`, that are on another clock, each distinct
(instance, method) once. -/
def actionClocks {Γ : Ctx} {τ : Ty} (path : List String) (caller clock : String)
    (a : Action S Γ τ) : List Problem :=
  a.actionCalls.eraseDups.flatMap fun (i, m) =>
    match S[i].2.actions[m]? with
    | some sig =>
      if sig.clock = clock then []
      else [.actionOnOtherClock path caller S[i].1 sig.name clock sig.clock]
    | none => []

/-- The static β check of `a`, the body of the rule or method `caller` in
the module at `path`: every entry of its `valueCallCounts` above one whose
method takes an argument. -/
def beta {Γ : Ctx} {τ : Ty} (path : List String) (caller : String) (a : Action S Γ τ) :
    List Problem :=
  a.valueCallCounts.flatMap fun ((i, m), n) =>
    match S[i].2.values[m]? with
    | some sig =>
      if 2 ≤ n ∧ sig.arg ≠ .unit then [.repeatedValueCall path caller S[i].1 sig.name] else []
    | none => []

/-- The problems of a rule of the module at `path`: its clock is declared,
its action calls are on its clock, and the β check. -/
def rule (clocks : List String) (path : List String) (r : Rule S) : List Problem :=
  sigClock clocks path r.name r.clock ++ actionClocks path r.name r.clock r.body ++
    beta path r.name r.body

/-- The problems of the body of value method `m`: it makes no action call
(one problem per instance it calls an action method of), and the β check. -/
def valueMethod (path : List String) (body : Body S) (m : Fin body.iface.values.length) :
    List Problem :=
  let sig := body.iface.values[m]
  ((body.values m).actionCalls.map (·.1)).eraseDups.map
      (fun i => .valueMethodWrites path sig.name S[i].1) ++
    beta path sig.name (body.values m)

/-- The problems of the body of action method `m`: its action calls are on
the method's clock, and the β check. -/
def actionMethod (path : List String) (body : Body S) (m : Fin body.iface.actions.length) :
    List Problem :=
  let sig := body.iface.actions[m]
  actionClocks path sig.name sig.clock (body.actions m) ++ beta path sig.name (body.actions m)

/-- The problems of a `value` or `action` item for the method `name` on
`clock` that occurs `k` times in the schedule of `c`. -/
def methodItems (path : List String) (name clock c : String) (k : Nat) : List Problem :=
  if k = 0 then []
  else if clock ≠ c then [.methodOnOtherSchedule path name c]
  else if 2 ≤ k then [.methodScheduledTwice path name c]
  else []

/-- The problems of the schedule of the declared clock `c` of the node
`body` over `children`, at `path`: its rules, then its children, then its
value and action methods, each in order. -/
def schedule (path : List String) (body : Body S) (children : (j : Fin S.length) → Module S[j].2)
    (c : String) : List Problem :=
  let items := body.schedule c
  let rules := (List.finRange body.rules.length).flatMap fun i =>
    let r := body.rules[i]
    let k := items.countP fun | .rule i' => i' == i | _ => false
    if r.clock = c then
      if k = 0 then [.ruleNotScheduled path r.name c]
      else if 2 ≤ k then [.ruleScheduledTwice path r.name c]
      else []
    else if k = 0 then []
    else [.ruleOnOtherSchedule path r.name c]
  let insts := (List.finRange S.length).flatMap fun j =>
    let k := items.countP fun | .inst j' => j' == j | _ => false
    if k = 0 then
      if (children j).rules.any (·.2.2 == c) then [.instNotScheduled path S[j].1 c] else []
    else if 2 ≤ k then [.instScheduledTwice path S[j].1 c]
    else []
  let values := (List.finRange body.iface.values.length).flatMap fun m =>
    let sig := body.iface.values[m]
    methodItems path sig.name sig.clock c (items.countP fun | .value m' => m' == m | _ => false)
  let actions := (List.finRange body.iface.actions.length).flatMap fun m =>
    let sig := body.iface.actions[m]
    methodItems path sig.name sig.clock c (items.countP fun | .action m' => m' == m | _ => false)
  rules ++ insts ++ values ++ actions

end Problems

namespace Module

/-- The problems of a register's or a memory's own declarations, if the
module is one, reported as the problems of the module at `path` that names
it `name`. -/
def leafProblems (D : Design) (path : List String) (name : String) :
    {I : Interface} → Module I → List Problem
  | _, reg r => Problems.reg D path name r
  | _, mem m => Problems.mem D path name m
  | _, extern _ _ => []
  | _, node _ _ => []

/-- The problems of the module tree at `path` in the design `D`, in
pre-order: a node's own, then its children's in scope order. A node's own
are those of its interface's clocks, its register and memory children,
its rules, its value methods, its action methods and its schedules
(declared clocks in order), in that order. An extern's are those of its
interface's clocks; a register's and a memory's are its parent's
(`leafProblems`). -/
def problems (D : Design) : {I : Interface} → List String → Module I → List Problem
  | _, _, reg _ => []
  | _, _, mem _ => []
  | _, path, extern _ I => Problems.iface D.clocks path I
  | _, path, @node S body children =>
    Problems.iface D.clocks path body.iface ++
      (List.finRange S.length).flatMap (fun j => (children j).leafProblems D path S[j].1) ++
      body.rules.flatMap (Problems.rule D.clocks path) ++
      (List.finRange body.iface.values.length).flatMap (Problems.valueMethod path body) ++
      (List.finRange body.iface.actions.length).flatMap (Problems.actionMethod path body) ++
      D.clocks.eraseDups.flatMap (Problems.schedule path body children) ++
      (List.finRange S.length).flatMap fun j => (children j).problems D (path ++ [S[j].1])

end Module

namespace Design

/-- Every way in which the design is not well formed: those of its clock
and reset declarations (`Problems.declarations`), then those of the module
tree in pre-order (`Module.problems`). A design whose top module is a
register or a memory has its problems first, under the design's name. -/
def problems (D : Design) : List Problem :=
  Problems.declarations D ++ (D.top.leafProblems D [] D.name ++ D.top.problems D [])

/-- Whether the design is well formed, as a `Bool`. -/
def wf (D : Design) : Bool := D.problems.isEmpty

/-- The design is well formed: it has no problems. What the theorems about
schedules, clocks and flattening assume. -/
def WF (D : Design) : Prop := D.problems = []

instance (D : Design) : Decidable D.WF := inferInstanceAs (Decidable (D.problems = []))

theorem wf_iff (D : Design) : D.wf = true ↔ D.WF := by
  simp [wf, WF]

end Design

end Tuna
