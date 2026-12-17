-- SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
-- SPDX-License-Identifier: Apache-2.0

module

public import Tuna.IR.Syntax

/-!
# Well-formedness

What typing does not check and the semantics assume, the section
"Well-formedness" of `notes/design.md`. Typing already guarantees that
every call names a method of an instance in scope with an argument of the
right type; the checks here are about names (clocks and resets), clock
domains, schedules, and the static β check:

1. **Ports.** Every interface names each port once, so that a name means
   one clock, or one reset on one clock of one kind, and puts each reset
   port on one of its clock ports. Every clock that a register, a memory,
   a reset level, a rule or a method signature of a node names is one of
   the node's clock ports, and every reset that a register or a level
   names is one of its reset ports, on the register's or the level's
   clock. An extern's own methods are on its clock ports, which are the
   node's, and its reset ports are the node's, of the same clock and kind;
   a sub-module's ports are the node's, the clock ports clocks and the
   reset ports resets of the same clock and kind, through its binding
   (`Body.binds`): a child is checked as its parent sees it.
2. **Clock discipline.** An action call in a rule or an action method is
   on the caller's clock, the callee's method clock taken through its
   binding. A value method calls no action method. Value calls may cross
   clocks; `Tuna.Lint` reports them.
3. **Schedules.** For every clock port `c` of a node, a rule is in
   `schedule c` exactly once if `c` is its clock and never otherwise;
   `inst j` is in it exactly once if child `j` has a rule anywhere below it
   on a clock its binding connects to `c`, and at most once otherwise; a
   `value m` or `action m` item is in it at most once, and only if `c` is
   the method's clock.
4. **Static β.** Along any control-flow path, a rule or method calls a
   given value method of a given instance at most once, unless the
   method's argument is `unit`, in which case every call returns the same
   value (`Action.valueCallCounts`).

`Design.problems` returns every violation, so the one function is both
the decision procedure (`Design.WF`) and the diagnostic. A problem names
the module it was found in by its path from the top, as instance names,
and the rule, method, register or instance involved by name. Each node is
checked against its own ports, and a leaf against its parent's, which it
names.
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
  /-- The interface of the module at `path` names the port `port` more
  than once, among its clock and reset ports, which share one namespace. -/
  | portDeclaredTwice (path : List String) (port : String)
  /-- The reset port `reset` of the interface of the module at `path` is on
  `clock`, which is not one of its clock ports. -/
  | resetOnUndeclaredClock (path : List String) (reset clock : String)
  /-- `site`, a register, a memory, a reset level, a rule, a method
  signature or an extern, names a clock that is not a clock port of the
  module at `path`. A method signature of an extern is reported at the
  extern's own path, against the extern's clock ports, as one of a node's
  own interface is at the node's; an extern's clock port, at its parent's
  path, against the parent's. -/
  | undeclaredClock (path : List String) (site : String) (clock : String)
  /-- `site`, a register, a reset level or an extern, names a reset that is
  not a reset port of the module at `path`. -/
  | undeclaredReset (path : List String) (site : String) (reset : String)
  /-- `site`, a register or a reset level, has the reset `reset`, a reset
  port of the module at `path` on a clock other than the register's or the
  level's. -/
  | resetOnOtherClock (path : List String) (site reset : String)
  /-- The extern `inst` has the reset port `reset`, which the module at
  `path` has on another clock or of another kind. -/
  | resetPortMismatch (path : List String) (inst reset : String)
  /-- The sub-module `inst` of the module at `path` connects its port
  `port` to `target`, which is not a port of the module of the same sort,
  a clock for a clock port and a reset for a reset port. -/
  | unboundPort (path : List String) (inst port target : String)
  /-- The sub-module `inst` of the module at `path` connects its reset port
  `port` to the reset `target`, which the module has on a clock other than
  the one its clock is connected to, of another kind or of another
  polarity. An extern's reset ports are not sub-module ports: the glue the
  backends build for an extern's `rst` and `arst` takes either polarity. -/
  | boundResetMismatch (path : List String) (inst port target : String)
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
  /-- The condition of the derived reset `reset` of the module at `path`
  reads the level `site` (its path from the module, through the value
  methods the condition calls), of a reset bound to a derived reset, this
  module's or an ancestor's. A condition may read the levels of reset
  ports, which the environment sets, but not those that derived resets
  set: so the conditions of a settle read only what no condition decides,
  and the tree, the flattening and the RTL agree without a fixpoint. -/
  | derivedResetReadsDerived (path : List String) (reset site : String)
  /-- The condition of the derived reset `reset` of the module at `path`
  calls an action method of the instance `inst`: a condition is read as a
  value, and changes nothing. -/
  | derivedResetWrites (path : List String) (reset inst : String)
  /-- The design's derived resets, named by their paths joined with dots
  as its flattening names them (`Design.derivedNames`), name `name` twice,
  or one of them is named as one of the design's reset ports, or as a
  reset the design's modules name and do not declare
  (`Module.resetNamesUp`): the flattening would merge them. -/
  | derivedResetNameClash (name : String)
  /-- The asynchronous derived resets `names`, by their paths joined with
  dots, form a loop: each resets a register or an extern that the next
  one's condition reads, itself or through sub-modules' value methods, and
  the last the first's (one name: a reset that resets what its own
  condition reads). A loop is the design's, reported at the top
  (`Design.derivedLoops`), `path` being `[]`. In the RTL it is
  combinational feedback through asynchronous reset inputs, which no
  number of a settle's passes reaches. -/
  | derivedResetLoop (path : List String) (names : List String)
  deriving DecidableEq, Repr

/-- A path as it is printed: the instance names joined by dots, and
`(top)` for the top module. -/
def formatPath : List String → String
  | [] => "(top)"
  | path => String.intercalate "." path

namespace Problem

/-- A problem as one line, starting with the path of its module. -/
def format : Problem → Std.Format
  | portDeclaredTwice p port => s!"{formatPath p}: the port {port} is declared more than once"
  | resetOnUndeclaredClock p reset clock =>
    s!"{formatPath p}: the reset port {reset} is on {clock}, which is not a clock of this module"
  | undeclaredClock p site clock =>
    s!"{formatPath p}: {site} names {clock}, which is not a clock of this module"
  | undeclaredReset p site reset =>
    s!"{formatPath p}: {site} names {reset}, which is not a reset of this module"
  | resetOnOtherClock p site reset =>
    s!"{formatPath p}: {site} has the reset {reset}, which is on another clock"
  | resetPortMismatch p inst reset =>
    s!"{formatPath p}: extern {inst} has the reset port {reset} on another clock or of " ++
      "another kind than this module's"
  | unboundPort p inst port target =>
    s!"{formatPath p}: instance {inst} connects its port {port} to {target}, which is not " ++
      "a port of this module of its sort"
  | boundResetMismatch p inst port target =>
    s!"{formatPath p}: instance {inst} connects its reset {port} to {target}, which is on " ++
      "another clock, of another kind or of another polarity"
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
  | derivedResetReadsDerived p reset site =>
    s!"{formatPath p}: the condition of the derived reset {reset} reads the level {site}, " ++
      "of a reset bound to a derived reset"
  | derivedResetWrites p reset inst =>
    s!"{formatPath p}: the condition of the derived reset {reset} calls an action method of {inst}"
  | derivedResetNameClash name =>
    s!"(design): the derived reset {name} is named as another derived reset or a reset port " ++
      "of the design, by its path"
  | derivedResetLoop p [name] =>
    s!"{formatPath p}: the asynchronous derived reset {name} resets what its own condition reads"
  | derivedResetLoop p names =>
    s!"{formatPath p}: the asynchronous derived resets {", ".intercalate names} form a loop: " ++
      "each resets what the next one's condition reads, the last the first's"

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

end Action

/-! ## The checks -/

namespace Problems

variable {S : Scope}

/-- The problems of a site's clock: `undeclaredClock` if it is not one of
the clock ports `clocks`. -/
def sigClock (clocks : List String) (path : List String) (name clock : String) :
    List Problem :=
  if clocks.contains clock then [] else [.undeclaredClock path name clock]

/-- The problems of the ports of an interface `I` of the module at `path`:
every name used twice among its clock and reset ports, once, in the order
of its first use, then every reset port on a clock that is not one of its
clock ports. -/
def ports (path : List String) (I : Interface) : List Problem :=
  let names := I.clocks ++ I.resets.map (·.name)
  (names.eraseDups.filter fun n => 2 ≤ names.count n).map (.portDeclaredTwice path) ++
    I.resets.flatMap fun r =>
      if I.clocks.contains r.clock then [] else [.resetOnUndeclaredClock path r.name r.clock]

/-- The problems of an interface `I` of the module at `path`: its ports
(`ports`), then the clocks of its method signatures, value methods first,
which are among its clock ports. -/
def iface (path : List String) (I : Interface) : List Problem :=
  ports path I ++
    I.values.flatMap (fun sig => sigClock I.clocks path sig.name sig.clock) ++
    I.actions.flatMap (fun sig => sigClock I.clocks path sig.name sig.clock)

/-- The problems of a site `name` of the module at `path` whose ports are
`P` that names the reset `rs` on `clock`: `undeclaredReset` if `rs` is not
a reset port of `P`, and `resetOnOtherClock` if it is one on another
clock. -/
def siteReset (P : Interface) (path : List String) (name rs clock : String) : List Problem :=
  match P.resetPort? rs with
  | none => [.undeclaredReset path name rs]
  | some port => if port.clock = clock then [] else [.resetOnOtherClock path name rs]

/-- The problems of the register `r`, whose instance name is `name` in
the module at `path` whose ports are `P`, its ports connected to `P`'s by
`σ` (the leaf convention makes it `Binding.id`): its clock is a clock
port, and its reset a reset port on its clock. -/
def reg (P : Interface) (path : List String) (name : String) (σ : Binding) (r : Reg) :
    List Problem :=
  sigClock P.clocks path name (σ.clock r.clock) ++
    match r.reset with
    | none => []
    | some rs => siteReset P path name (σ.reset rs) (σ.clock r.clock)

/-- The problems of the memory `m`, whose instance name is `name` in the
module at `path` whose ports are `P`, connected by `σ`: its clock is a
clock port. A memory has no reset. -/
def mem (P : Interface) (path : List String) (name : String) (σ : Binding) (m : Mem) :
    List Problem :=
  sigClock P.clocks path name (σ.clock m.clock)

/-- The problems of the level of the reset `rs` on `clock`, whose instance
name is `name` in the module at `path` whose reset namespace is `P`,
connected by `σ`: its clock is a clock port, and its reset a reset of `P`
on that clock. The concrete syntax gives a level of a reset port only
(a module reads its own derived reset by its condition), but a
flattening's level of a sub-module's port bound to a derived reset is of
the derived reset hoisted, which the semantics keeps current as the tree
keeps the port's. -/
def rstLevel (P : Interface) (path : List String) (name : String) (σ : Binding)
    (rs clock : String) : List Problem :=
  sigClock P.clocks path name (σ.clock clock) ++ siteReset P path name (σ.reset rs) (σ.clock clock)

/-- The problems of the extern `name` with interface `I` in the module at
`path` whose ports are `P`, as the module sees them through `σ` (the leaf
convention makes it `Binding.id`): its clock ports are connected to clock
ports of `P`, and its reset ports to reset ports of `P` on the clock its
clock is connected to and of the same kind. Its own interface's problems
are the extern's (`Module.problems`). Its reset ports' polarity is not
checked: an extern's `rst` and `arst` are glue the backends build from
the asserted form of each reset it is connected to, whatever the wire's
polarity, and the library's reset ports are `high`. -/
def externPorts (P : Interface) (path : List String) (name : String) (σ : Binding)
    (I : Interface) : List Problem :=
  I.clocks.flatMap (fun c => sigClock P.clocks path name (σ.clock c)) ++
    I.resets.flatMap fun r =>
      match P.resetPort? (σ.reset r.name) with
      | none => [.undeclaredReset path name (σ.reset r.name)]
      | some port =>
        if port.clock = σ.clock r.clock ∧ port.kind = r.kind then []
        else [.resetPortMismatch path name (σ.reset r.name)]

/-- The problems of how the sub-module `name` with interface `I` in the
module at `path` whose ports are `P` is connected by its binding `σ`: each
of its clock ports to a clock port of `P`, and each of its reset ports to
a reset port of `P` that is on the clock its own clock is connected to, of
its kind and of its polarity, since a sub-module's port is the wire of
the reset it is connected to. -/
def bound (P : Interface) (path : List String) (name : String) (σ : Binding) (I : Interface) :
    List Problem :=
  I.clocks.flatMap (fun c =>
      if P.clocks.contains (σ.clock c) then [] else [.unboundPort path name c (σ.clock c)]) ++
    I.resets.flatMap fun r =>
      match P.resetPort? (σ.reset r.name) with
      | none => [.unboundPort path name r.name (σ.reset r.name)]
      | some port =>
        if port.clock = σ.clock r.clock ∧ port.kind = r.kind ∧ port.polarity = r.polarity then []
        else [.boundResetMismatch path name r.name (σ.reset r.name)]

/-- The action calls of `a`, the body of the rule or method `caller` on
`clock` in the module at `path`, whose instances are connected by
`binds`, that are on another clock as the module sees it (the callee's
method clock through its binding), each distinct (instance, method)
once. -/
def actionClocks {Γ : Ctx} {τ : Ty} (path : List String) (binds : Fin S.length → Binding)
    (caller clock : String) (a : Action S Γ τ) : List Problem :=
  a.actionCalls.eraseDups.flatMap fun (i, m) =>
    match S[i].2.actions[m]? with
    | some sig =>
      if (binds i).clock sig.clock = clock then []
      else [.actionOnOtherClock path caller S[i].1 sig.name clock ((binds i).clock sig.clock)]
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

/-- The problems of a rule of the module at `path`, whose clock ports are
`clocks` and whose instances are connected by `binds`: its clock is one of
them, its action calls are on its clock, and the β check. -/
def rule (clocks : List String) (path : List String) (binds : Fin S.length → Binding)
    (r : Rule S) : List Problem :=
  sigClock clocks path r.name r.clock ++ actionClocks path binds r.name r.clock r.body ++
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
  actionClocks path body.binds sig.name sig.clock (body.actions m) ++
    beta path sig.name (body.actions m)

/-- The problems of a `value` or `action` item for the method `name` on
`clock` that occurs `k` times in the schedule of `c`. -/
def methodItems (path : List String) (name clock c : String) (k : Nat) : List Problem :=
  if k = 0 then []
  else if clock ≠ c then [.methodOnOtherSchedule path name c]
  else if 2 ≤ k then [.methodScheduledTwice path name c]
  else []

/-- The problems of the schedule of the clock port `c` of the node `body`
over `children`, at `path`: its rules, then its children (a child has
rules on `c` if one of its rules, its own or a descendant's, is on a clock
port its binding connects to `c`, `Module.rules`), then its value and
action methods, each in order. -/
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
      if (children j).rules.any (fun r => (body.binds j).clock r.2.2 == c) then
        [.instNotScheduled path S[j].1 c]
      else []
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

/-- The asynchronous derived reset that the reset `x` of the reset
namespace of `body`, the node at `path`, stands for, by its path joined
with dots as a flattening names it (`Design.derivedNames`): the node's
own derived reset `x` if it is asynchronous, none if it is synchronous,
and otherwise what `up` says of the reset port `x`, which resolves the
node's ports through the bindings above it. -/
def Body.asyncDerived {S : Scope} (body : Body S) (path : List String)
    (up : String → Option String) (x : String) : Option String :=
  match body.derived.find? (·.name == x) with
  | some d => if d.kind == .async then some (".".intercalate (path ++ [x])) else none
  | none => up x

namespace Module

/-- The problems of a child's own declarations as its parent sees them
through its binding `σ`, reported as the problems of the module at `path`,
whose ports are `P` and whose reset namespace is `P'` (its reset ports and
its derived resets, `Body.resetSpace`), that names it `name`: a register's
ports (its reset may be a derived reset), a memory's, a reset level's (of
a reset of `P'`, `Problems.rstLevel`), an extern's connections to `P'`
(`Problems.externPorts`), and a sub-module's (`Problems.bound`). -/
def leafProblems (P P' : Interface) (path : List String) (name : String) (σ : Binding) :
    {I : Interface} → Module I → List Problem
  | _, reg r => Problems.reg P' path name σ r
  | _, mem m => Problems.mem P path name σ m
  | _, extern _ I _ => Problems.externPorts P' path name σ I
  | _, rst rs clock => Problems.rstLevel P' path name σ rs clock
  | _, @node _ body _ => Problems.bound P' path name σ body.iface

/-- The problems of a top module that is a leaf as a child of the
design's ports `P`, under the design's name (`leafProblems`); none for a
node, whose ports are its own. -/
def topProblems (P : Interface) (name : String) : {I : Interface} → Module I → List Problem
  | _, node _ _ => []
  | _, M => M.leafProblems P P [] name .id

/-- The problems of the module tree at `path` in the design `D`, in
pre-order: a node's own, then its children's in scope order. A node's own
are those of its interface, its derived resets among its reset ports
(`Body.resetSpace`: its ports and its derived resets, named once, each
reset on one of its clock ports, and its methods' clocks), its
children as it sees them (`leafProblems`), its rules, its value methods,
its action methods and the schedules of its clock ports, in port order,
in that order. An extern's are those of its interface; a register's, a
memory's and a reset level's are its parent's (`leafProblems`). -/
def problems (D : Design) : {I : Interface} → List String → Module I → List Problem
  | _, _, reg _ => []
  | _, _, mem _ => []
  | _, _, rst _ _ => []
  | _, path, extern _ I _ => Problems.iface path I
  | _, path, @node S body children =>
    Problems.iface path body.resetSpace ++
      (List.finRange S.length).flatMap
        (fun j => (children j).leafProblems body.iface body.resetSpace path S[j].1 (body.binds j)) ++
      body.rules.flatMap (Problems.rule body.iface.clocks path body.binds) ++
      (List.finRange body.iface.values.length).flatMap (Problems.valueMethod path body) ++
      (List.finRange body.iface.actions.length).flatMap (Problems.actionMethod path body) ++
      body.iface.clocks.eraseDups.flatMap (Problems.schedule path body children) ++
      (List.finRange S.length).flatMap fun j => (children j).problems D (path ++ [S[j].1])

/-- The levels that reading value method `m` of the module tree reads, by
their paths from the tree joined with dots (`""` for the tree itself, a
level), among those of resets that `backed` holds of, over the names of
the tree's reset ports: through the value methods the method calls,
recursively, a node marking its own derived resets as backed. -/
def backedReads : {I : Interface} → Module I → (String → Bool) → Nat → List String
  | _, reg _, _, _ => []
  | _, mem _, _, _ => []
  | _, extern _ _ _, _, _ => []
  | _, rst r _, backed, _ => if backed r then [""] else []
  | _, @node S body children, backed, m =>
    if h : m < body.iface.values.length then
      let backed' : String → Bool := fun x => if body.isDerived x then true else backed x
      (body.values ⟨m, h⟩).valueCalls.flatMap fun (j, k) =>
        ((children j).backedReads (fun x => backed' ((body.binds j).reset x)) k).map fun p =>
          if p.isEmpty then S[j].1 else S[j].1 ++ "." ++ p
    else []

/-- Whether reading value method `m` of the module tree may fail: its body,
or a body of a value method of a sub-module it calls, recursively, has an
`abort`. A register's, a memory's or a level's read does not fail; an
extern's value methods are taken not to, as the library's do. -/
def valueMayFail : {I : Interface} → Module I → Nat → Bool
  | _, @node S body children, m =>
    if h : m < body.iface.values.length then
      (body.values ⟨m, h⟩).hasAbort ||
        (body.values ⟨m, h⟩).valueCalls.any fun (j, k) => (children j).valueMayFail k
    else false
  | _, _, _ => false

/-- The asynchronous derived resets, by their paths joined with dots, that
reset a register or an extern that value method `m` of the module tree at
`path` reads, itself or through the value methods of its sub-modules: a
register's reset, an extern's reset ports, resolved by `up` over the
names of the tree's reset ports, and by each node below through its own
derived resets and its children's bindings (`Body.asyncDerived`). -/
def valueResets : {I : Interface} → List String → Module I → (String → Option String) → Nat →
    List String
  | _, _, reg r, up, _ => (r.reset.bind up).toList
  | _, _, extern _ I _, up, _ => I.resets.filterMap fun p => up p.name
  | _, path, @node S body children, up, m =>
    if h : m < body.iface.values.length then
      (body.values ⟨m, h⟩).valueCalls.flatMap fun (j, k) =>
        (children j).valueResets (path ++ [S[j].1])
          (fun x => body.asyncDerived path up ((body.binds j).reset x)) k
    else []
  | _, _, _, _, _ => []

/-- Every asynchronous derived reset of the module tree at `path`, in
pre-order, by its path joined with dots, with the asynchronous derived
resets that reset what its condition reads (`valueResets`), each once,
`up` resolving the tree's reset ports (`Body.asyncDerived`): the edges of
the design's cascades, a reset of the list after each one that resets what
it reads. -/
def cascades : {I : Interface} → List String → Module I → (String → Option String) →
    List (String × List String)
  | _, path, @node S body children, up =>
    (body.derived.filter (·.kind == .async)).map (fun d =>
        (".".intercalate (path ++ [d.name]),
          (d.cond.valueCalls.flatMap fun (j, k) =>
            (children j).valueResets (path ++ [S[j].1])
              (fun x => body.asyncDerived path up ((body.binds j).reset x)) k).eraseDups)) ++
      (List.finRange S.length).flatMap fun j =>
        (children j).cascades (path ++ [S[j].1])
          fun x => body.asyncDerived path up ((body.binds j).reset x)
  | _, _, _, _ => []

end Module

/-- The shortest way from `start` back to it in the graph `next`, through
names that `allowed` holds of, as the names along it from `start`
(without its return), searching breadth first for at most `fuel` steps:
`frontier` holds the ways found so far, each last name first, and `seen`
every name they reach. -/
def loopFrom (next : String → List String) (allowed : String → Bool) (start : String) :
    Nat → List (List String) → List String → Option (List String)
  | 0, _, _ => none
  | fuel + 1, frontier, seen =>
    let steps := frontier.map fun way => (way, next (way.headD ""))
    match steps.find? (·.2.contains start) with
    | some (way, _) => some way.reverse
    | none =>
      let ways := steps.flatMap fun (way, xs) =>
        (xs.filter fun x => allowed x && !seen.contains x).map (· :: way)
      -- one way to each name, the first found
      let ways := ways.foldl
        (fun acc w => if acc.any (·.head? == w.head?) then acc else acc ++ [w]) []
      if ways.isEmpty then none
      else loopFrom next allowed start fuel ways (seen ++ ways.map (·.headD ""))

namespace Module

/-- The problems of the conditions of the derived resets of the module
tree at `path`, in pre-order, where `backed` says which resets of its
reset namespace are bound, through any number of bindings, to a derived
reset (none of the top's ports): each condition makes no action call
(`derivedResetWrites`), passes the static β check, and reads no level of a
reset that `backed` holds of, or that the node's own derived resets back
(`derivedResetReadsDerived`). That a derived reset is named once and on a
clock port is its node's (`Module.problems`, `Body.resetSpace`), and that
the asynchronous ones form no loop the design's (`Design.derivedLoops`). -/
def derivedProblems : {I : Interface} → List String → Module I → (String → Bool) → List Problem
  | _, _, reg _, _ => []
  | _, _, mem _, _ => []
  | _, _, extern _ _ _, _ => []
  | _, _, rst _ _, _ => []
  | _, path, @node S body children, backed =>
    let backed' : String → Bool := fun x => if body.isDerived x then true else backed x
    body.derived.flatMap (fun d =>
        (d.cond.actionCalls.map (·.1)).eraseDups.map (fun i => .derivedResetWrites path d.name S[i].1) ++
        Problems.beta path d.name d.cond ++
        (d.cond.valueCalls.flatMap fun (j, k) =>
          ((children j).backedReads (fun x => backed' ((body.binds j).reset x)) k).map fun p =>
            Problem.derivedResetReadsDerived path d.name
              (if p.isEmpty then S[j].1 else S[j].1 ++ "." ++ p))) ++
      (List.finRange S.length).flatMap fun j =>
        (children j).derivedProblems (path ++ [S[j].1]) fun x => backed' ((body.binds j).reset x)

end Module

namespace Design

/-- The problem of a design whose derived resets, named by their paths
joined with dots (`Design.derivedNames`), are not apart from each other,
from its reset ports and from the resets its modules name without
declaring them (`Module.resetNamesUp`), which its flattening, naming them
so, would merge (`Problem.derivedResetNameClash`): none for a design
written in the concrete syntax, whose names are identifiers. -/
def derivedClashes (D : Design) : List Problem :=
  let ports := D.resets.map (·.name)
  let up := D.top.resetNamesUp
  (D.derivedNames.filter fun n => ports.contains n || up.contains n ||
    D.derivedNames.count n ≥ 2).eraseDups.map .derivedResetNameClash

/-- The design's derived resets are apart from each other, from its reset
ports and from the resets its modules name without declaring them
(`derivedClashes`): what the flattening needs to name them by their
paths. A design without derived resets has them apart. -/
def DerivedApart (D : Design) : Prop := D.derivedClashes = []

instance (D : Design) : Decidable D.DerivedApart := inferInstanceAs (Decidable (_ = _))

/-- The loops among the design's asynchronous derived resets, by their
paths joined with dots, in the graph with an edge from `a` to `d` when `a`
resets a register or an extern that `d`'s condition reads, itself or
through the value methods of sub-modules (`Module.cascades`, a reset
bound to a port resolved through the bindings to the derived reset it
comes from, at any level): from each asynchronous derived reset in
pre-order, the shortest loop back to it through those after it, if there
is one, so that a loop is found from its first reset and named from
there, with the resets along it in order. The graph is the design's, not
a module's, so a loop through a sub-module's own derived reset or an
ancestor's bound to its port is one, and the design and its flattening,
which names its derived resets so, have the same loops. -/
def derivedLoops (D : Design) : List (List String) :=
  let edges := D.top.cascades [] fun _ => none
  let names := edges.map (·.1)
  let next (a : String) : List String := (edges.filter (·.2.contains a)).map (·.1)
  names.zipIdx.filterMap fun (start, i) =>
    loopFrom next (fun x => names.idxOf x > i) start names.length [[start]] [start]

/-- Every way in which the design is not well formed: those of the module
tree in pre-order (`Module.problems`), then those of its derived resets in
pre-order (`Module.derivedProblems`), their names
(`Design.derivedClashes`) and the loops among them
(`Design.derivedLoops`, at the top, by their paths joined with dots). A
design whose top module is a register, a memory, an extern or a level has
its problems as a child of the design's ports, under the design's name,
first. -/
def problems (D : Design) : List Problem :=
  D.top.topProblems D.iface D.name ++ D.top.problems D [] ++
    (D.top.derivedProblems [] (fun _ => false) ++ D.derivedClashes ++
      D.derivedLoops.map (.derivedResetLoop []))

/-- Whether the design is well formed, as a `Bool`. -/
def wf (D : Design) : Bool := D.problems.isEmpty

/-- The design is well formed: it has no problems. What the theorems about
schedules, clocks and flattening assume. -/
def WF (D : Design) : Prop := D.problems = []

instance (D : Design) : Decidable D.WF := inferInstanceAs (Decidable (D.problems = []))

end Design

end Tuna
