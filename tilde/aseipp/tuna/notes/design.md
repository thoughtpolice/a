<!-- SPDX-FileCopyrightText: © 2024-2026 Austin Seipp -->
<!-- SPDX-License-Identifier: Apache-2.0 -->

# Tuna: a core language for rule-based hardware

Tuna is the core intermediate representation of a Kôika-style hardware
language. A front end compiles a richer surface language to it; backends
compile it to RTL and to simulators; the Lean development proves things
about it. This note is the specification the Lean code follows. The
sources are, in order of influence:

- Bourgeat, Pit-Claudel, Chlipala, Arvind. *The Essence of Bluespec*
  (PLDI 2020). Registers with ports, rules, explicit schedules, the log
  semantics (its Figure 2), the one-rule-at-a-time (ORAAT) theorem, and
  the compilation to circuits. Called **Kôika** below.
- Bourgeat, Liu, Chlipala, Arvind. *Making Concurrent Hardware
  Verification Sequential* (PLDI 2025). Modules as denotations, value and
  action methods, at most one action per instance per rule, refinement as
  the correctness notion. Called **Fjfj** below.
- Pit-Claudel et al. *Effective Simulation and Debugging for a High-Level
  Hardware Language using Software Compilers* (ASPLOS 2021, Cuttlesim).
  What a simulator wants from the IR: static footprints, explicit aborts,
  a fixed evaluation order.
- The Bluespec reference guide, for clocks, resets and wires.

## Goals and non-goals

The IR has to be:

1. **Small and obvious.** One syntax, a handful of constructors, no
   feature that a front end can desugar.
2. **Intrinsically typed.** An action's Lean type says what it returns and
   which instances and variables it may touch. Interpreters are total
   functions; the only failure is the semantic one, a rule aborting.
3. **Compositional.** A module's meaning is built from the meanings of its
   sub-instances, never from their syntax (Fjfj). This is what lets a
   sub-module be replaced by a specification and what makes the
   refinement congruence theorem statable.
4. **Cycle-accurate when asked.** The same tree also has Kôika's log
   semantics, with ports, schedules, clocks and resets, which is what RTL
   and simulators implement.
5. **Formalizable.** Everything is a plain inductive or structure over
   `BitVec`, so `decide`, `simp`, `omega` and `bv_decide` apply.

Not in the core, by design: structs, enums, arrays and other type
structure (a front end lays them out as bits; an array of state is a
memory, below); mutable local variables (`set`, front end SSA-converts);
internal functions (front end inlines); wires (see *Why no wires*);
generics and parametric modules (the front end instantiates them);
surface syntax, macros, elaborators.

## Syntax

### Types and values

```
Ty      ::= bits n                          Ty.denote (bits n) = BitVec n
unit    := bits 0        bool := bits 1
```

Primitive operators are indexed families so their result type is
determined by the operand types:

```
Unop  σ τ      : not | zext w | sext w | slice lo len | repeat k
Binop σ₁ σ₂ τ  : and | or | xor | add | sub | mul | shl | lshr | ashr
               | concat | eq | ult | ule | slt | sle | sel
```

### Interfaces, scopes, registers, memories

An **interface** is what a rule may call on an instance: *value* methods
observe state, *action* methods change it. Every method has a clock.

```
structure ValueSig  where name : String; arg : Ty; ret : Ty; clock : String
structure ActionSig where name : String; arg : Ty;          clock : String
structure Interface where values : List ValueSig; actions : List ActionSig
```

A **scope** is the list of instances a module body can see, with their
names and interfaces: `Scope := List (String × Interface)`. Instances are
referred to by position (`Fin S.length`), like variables.

A **register** is one of the two built-in modules. It has Kôika's four
methods; `rd0`/`rd1` are value methods, `wr0`/`wr1` action methods, all
on the register's clock.

```
structure Reg where
  ty    : Ty
  clock : String
  reset : Option String      -- name of a reset signal, if the register has one
  init  : ty.denote          -- simulation initial value, and the reset value
```

A **memory** is the other: `2 ^ addr` entries of `data` bits. It is
built in, rather than left to a front end as registers or to an extern,
because memories are performance-critical and must compile to a real
array (a block RAM), not to a register per entry, and because its
semantics has to say what such an array can do in a cycle (see the cycle
semantics: per-address state and forwarding, whole-memory conflicts, one
write per port per cycle).

```
structure Mem where
  addr  : Nat                        -- address width: 2 ^ addr entries
  data  : Nat                        -- entry width
  clock : String
  init  : BitVec addr → BitVec data  -- simulation initial contents
Mem.mk' addr data (v : BitVec data) (clock := "clk")   -- every entry v

Mem.iface m:
  values  rd0, rd1 : bits addr → bits data
  actions wr0, wr1 : bits (addr + data)      -- address ++ data, address high
Mem.splitWrite : BitVec (addr + data) → BitVec addr × BitVec data
  -- (extractLsb' data addr, setWidth data); splitWrite (a ++ d) = (a, d)
```

A write takes one argument because a method takes one; the address is
in the high bits. A memory has no reset: block RAMs have none, and a
design that needs its memory cleared writes a rule that clears it.

### Actions

Variables are de Bruijn indices into a typed context that also carries
names, so printing is exact: `Ctx := List (String × Ty)`,
`Var : Ctx → Ty → Type` with `here`/`there`.

```
inductive Action (S : Scope) : Ctx → Ty → Type
  | const      (v : BitVec w)                                   : Action S Γ (bits w)
  | var        (x : Var Γ τ)                                    : Action S Γ τ
  | abort                                                       : Action S Γ τ
  | let_       (x : String) (e : Action S Γ σ)
               (body : Action S ((x, σ) :: Γ) τ)                : Action S Γ τ
  | seq        (a : Action S Γ unit) (b : Action S Γ τ)         : Action S Γ τ
  | ite        (c : Action S Γ bool) (t e : Action S Γ τ)       : Action S Γ τ
  | unop       (op : Unop σ τ) (a : Action S Γ σ)               : Action S Γ τ
  | binop      (op : Binop σ₁ σ₂ τ) (a : Action S Γ σ₁)
               (b : Action S Γ σ₂)                              : Action S Γ τ
  | callValue  (i : Fin S.length) (m : Fin (S[i].values.length))
               (arg : Action S Γ (S[i].values[m].arg))          : Action S Γ (S[i].values[m].ret)
  | callAction (i : Fin S.length) (m : Fin (S[i].actions.length))
               (arg : Action S Γ (S[i].actions[m].arg))         : Action S Γ unit
```

`skip` is `const 0#0`. Kôika's `r.rd_p` and `r.wr_p(a)` are `callValue`
and `callAction` on a register instance. A memory's `m.rd_p(a)` is a
`callValue` with the address, and `m.wr_p(a, d)` a `callAction` with
`a ++ d`; the helpers `Action.memRd p i a` and `Action.memWr p i a d`
build them, taking the types of `a` and `d` from the memory's read
method, so constants need no widths. Evaluation order is left to right,
arguments before the call, as in Kôika; there is no other order.

### Modules

A module body is rules, method bodies and a schedule, over a scope:

```
structure Rule (S) where name : String; clock : String; body : Action S [] unit

inductive SchedItem (S : Scope) (I : Interface)
  | rule   (i : Nat)                  -- one of this module's rules
  | inst   (j : Fin S.length)         -- the whole schedule of sub-instance j, for this clock
  | value  (m : Fin I.values.length)  -- the environment reads value method m here (top module only)
  | action (m : Fin I.actions.length) -- the environment may call action method m here (top module only)

structure Body (S : Scope) where
  iface    : Interface
  rules    : List (Rule S)
  values   : (m : Fin iface.values.length) →
               Action S [("arg", iface.values[m].arg)] iface.values[m].ret
  actions  : (m : Fin iface.actions.length) →
               Action S [("arg", iface.actions[m].arg)] unit
  schedule : String → List (SchedItem S iface)      -- per clock
```

Modules form a tree indexed by interface, so a child's interface matches
the parent's scope by construction:

```
inductive Module : Interface → Type
  | reg    (r : Reg)                                             : Module r.iface
  | mem    (m : Mem)                                             : Module m.iface
  | extern (name : String) (I : Interface)                       : Module I
  | node   (body : Body S) (children : (j : Fin S.length) → Module (S[j].2))
                                                                 : Module body.iface
```

`extern` is an instance whose meaning comes from the environment: an
external combinational function (one value method, no state), a vendor
RAM with behaviour `mem` does not cover, a clock-domain crossing
primitive, or an axiomatic specification. `Module.regs`, `Module.mems`,
`Module.externs` and `Module.rules` list the tree's leaves and rules with
their paths.

A **design** is the global clock and reset declarations plus the top
module. The top module's interface is the design's I/O: value methods
are outputs, action methods inputs.

```
inductive ResetKind | sync | async
structure ResetDecl where name : String; clock : String; kind : ResetKind
structure Design where
  name   : String
  clocks : List String
  resets : List ResetDecl
  iface  : Interface
  top    : Module iface
```

## Semantics 1: the kernel (one rule at a time, Fjfj)

The kernel is the reference for *what a design computes*. It is
schedule-free and clock-free: a rule is a transition, and a run is any
interleaving of rules, method calls from the environment, and resets.

A module's **denotation** is its state type and partial functions on it.
A failure (`.error f`) is an abort; `f : Failure` says why, for
diagnostics only: `abort`, `repeatedActionCall inst` (α),
`repeatedValueCall inst meth` (β, strict mode), `valueMethodWrites inst
meth`, `inMethod inst meth why` (a callee failed; nests) and `noSuchRule
name` (an event named no rule).

```
structure Denot (I : Interface) where
  State  : Type
  init   : State
  rules  : List (String × (State → Except Failure State))
  value  : (m : Fin I.values.length)  → State → arg.denote → Except Failure ret.denote
  action : (m : Fin I.actions.length) → State → arg.denote → Except Failure State
  reset  : String → State → State
  tick   : String → State → State     -- an extern's end of cycle; unused by the kernel
  format : State → Std.Format
```

- `Reg.denot`: `State := ty.denote`; `rd0`, `rd1` return the state;
  `wr0`, `wr1` replace it; `reset rs` returns `init` if `rs` is the
  register's reset; no rules; `tick` is the identity (the cycle
  semantics commits registers itself).
- `Mem.denot`: `State := BitVec addr → BitVec data` (`Mem.Contents`),
  `init := m.init`; `rd0 a`, `rd1 a` return `s a`; `wr0 v`, `wr1 v` with
  `v = a ++ d` replace the entry at `a` (`Mem.update s a d = fun a' => if
  a' = a then d else s a'`); no rules; `reset` and `tick` are the
  identity; `format` prints the first `min (2 ^ addr) 8` entries,
  `[v0, v1, ...]`. In the kernel the ports are the same and α allows one
  write of a memory per rule, whatever the addresses.
- `extern`: supplied by an `Oracle`, a structure with
  `denot : String → (I : Interface) → Denot I`. `Oracle.empty` makes every
  extern call fail with `abort`; `Oracle.ofList` takes a table, and
  `Denot.ofFunction` is a stateless combinational function.
- `node body children`: Fjfj's ⟦(S, R, V, A)⟧.
  - `State := (j : Fin S.length) → (children j).State`.
  - A rule or method body evaluates with the module's initial state `s`,
    a variable environment, the set **α** of instances that already
    received an action call in this invocation, and the set **β** of
    `(instance, value method)` pairs already called.
  - `callValue j m arg`: evaluate `arg` to `v`; `(children j).value m (s j) v`
    must succeed with `r`, else fail with `inMethod`; record `(j, m)` in
    β; return `r`. Reads always see the invocation's initial state.
  - `callAction j m arg`: evaluate `arg` to `v`; if `j ∈ α`, fail (the
    Fjfj restriction); `(children j).action m (s j) v` must succeed with
    `s'`, else fail with `inMethod`; record `j ↦ s'` in α.
  - At the end of a rule or action method, the new state is `s` with
    every `j ∈ α` replaced by its recorded `s'`. All effects are deferred.
  - A value method body must leave α empty; otherwise the call fails
    (well-formedness rejects this statically too).
  - `rules` are the body's own rules plus every child's rules lifted to
    the product state, named `child.rule`.
  - `reset rs`, `tick c` and `format` are pointwise.

The state type of `Module.denot mode O M` is `Module.State O M`, the
state type the cycle semantics shares, by definition for every `M`: the
recursion produces a `Denot.On I (M.State O)`, a `Denot` whose state type
is a parameter.

A **design run** is a list of events, `fire rule | action m arg | reset
rs`. `Design.run` stops at the first failure; `Design.trace` reports
every event's outcome and continues, a failed event leaving the state
unchanged.

**Modes.** `Mode.fjfj` is the default. β is recorded but not enforced: a
repeated value call is semantically idempotent, and enforcing it
dynamically would make `flatten` unsound (see below). `Mode.strict`
makes a repeated `(j, m)` abort, exactly as Fjfj's paper semantics. Both
semantics take the mode, and it changes nothing else.

**Relational children** (`Tuna/Spec.lean`). A relational specification
`Spec I` is an axiomatic, possibly nondeterministic instance: a state
type, a set of initial states, and relations for its internal steps, its
value methods' results, its action methods' successor states and its
resets; a call with no related result fails. `Spec.ofDenot` is a
`Denot` as one. `Body.evalRel mode specs s a ρ α β o` is `Body.eval`
over specifications, a relation to outcomes `o`: the same equations and
failures, a value call returning any result `(specs j).value m (s j) v`
allows, an action call recording in α any successor `(specs j).action m
(s j) v` allows, and a child without one failing the call with
`inMethod … abort`. `Body.denotRel mode body specs : Spec body.iface` is
`Body.denot` with relations: it starts in any initial states of the
children; a step is a rule run and committed (`runRuleRel`) or one
child's step; `runValueRel` fails with `valueMethodWrites` as
`runValue` does; resets are pointwise. Two calls of one nondeterministic
value method in one invocation (well-formedness rejects them) choose
independently. Over `Spec.ofDenot` children the outcomes of `evalRel`
are exactly `eval`'s, up to why a child failed (`Body.evalRel_ofDenot`).

## Semantics 2: cycles (Kôika)

The cycle semantics says what happens in one clock tick: which rules
fire together, how values forward within the cycle, and what the
registers hold afterwards. It is the semantics RTL and simulators
implement, and the ORAAT theorem (Kôika, Theorem 1) says every cycle is
explained by some sequence of kernel steps.

**Logs.** The hardware log of Kôika §6, per register and exact for two
ports; the paper's list log is equivalent, and this form is also what the
circuit compiler produces, so the compiler proof needs no log alignment.

```
structure RegLog (τ : Ty) where
  rd0 rd1 : Bool
  wr0 wr1 : Option τ.denote
-- L.append ℓ: reads or-ed, a write in ℓ hides one in L
-- L.latest old = wr1 <|> wr0 <|> old

structure MemLog (m : Mem) where
  rd0 rd1 : Bool                                    -- at any address
  wr0 wr1 : Option (BitVec m.addr × BitVec m.data)  -- address and data
-- append as RegLog's
```

A memory's log is a register's with an address on each write: the memory
as a whole is the unit of conflicts, so it is exact for the same reason,
and it is what the circuit needs, one `(en, addr, data)` slot per write
port. A module's log follows its state, `Module.Log : Module I → Type`:
`RegLog` at a register, `MemLog` at a memory, `ExternLog I` at an extern
(`rd`, whether each value method was called, and `wr`, the argument of
each action method called this cycle), one log per child at a node. Unlike the state it does not depend on the oracle.
`empty` and `append` are pointwise, with `append_empty`, `empty_append`
and `append_assoc`. `R` is the beginning-of-cycle state, `L` the log of
the rules committed earlier in the cycle, `ℓ` the current rule's.

**Invokers.** The cycle semantics is compositional like the kernel's,
over the module tree as it is (nothing is flattened). What a call of a
method of `M` does within a cycle is `M`'s *invoker*:

```
structure Invoker (O) (M : Module I) where
  value  : (m) → arg → M.State O → (L ℓ : M.Log) → Except Failure (M.Log × ret)
  action : (m) → arg → M.State O → (L ℓ : M.Log) → Except Failure M.Log
Module.invoker mode O (name : String) : (M : Module I) → Invoker O M
```

`name` is the instance's name in its parent's scope, for diagnostics. A
register's invoker is Kôika's Figure 2, and a memory's Figure 2 with the
memory for the register; an extern's comes from the oracle; a node's
runs the method body with `Body.cycleEval` against its children's
invokers.

**Rule semantics** (`Body.cycleEval`), Kôika Figure 2 with the module
structure. It mirrors the kernel's `Body.eval` case by case, with logs in
place of pending states: `callValue j m arg` evaluates `arg`, checks β in
`Mode.strict`, calls `(inv j).value` against `(R j, L j, ℓ j)`, stores the
returned log at `j`; `callAction` likewise, with the α check. On a
register (`rd0`/`rd1`, `wr0`/`wr1`, in port order):

- `rd0`: abort (`read0AfterWrite r`) if `L.wr0 ∨ L.wr1`; mark `ℓ.rd0`;
  return `R`.
- `rd1`: abort (`read1AfterWrite1 r`) if `L.wr1`; mark `ℓ.rd1`; return
  `L.wr0` if present, else `R`. The paper's Read1 also forwards the
  rule's own port-0 write (`L ⊎ ℓ`); that intra-rule forwarding is
  deliberately not implemented, so that a rule's reads see the
  rule-initial state, as in the kernel.
- `wr0 v`, with `M := L ⊎ ℓ` (`ℓ` after evaluating the argument): abort
  (`write0Conflict r`) if `M.wr0 ∨ M.wr1 ∨ M.rd1`; set `ℓ.wr0 := v`.
- `wr1 v`: abort (`write1Conflict r`) if `M.wr1`; set `ℓ.wr1 := v`.
- A second action call on the same instance within the invocation aborts
  first (α, `repeatedActionCall`), so `wr0; wr1` on one register aborts.

On a memory, Kôika's rules with the memory as the conflict unit: state
and forwarding are per address, conflicts per memory, and a cycle writes
it once per port. With `R` the beginning-of-cycle contents:

- `rd0 a`: abort (`read0AfterWrite m`) if `L.wr0 ∨ L.wr1`, at any
  address; mark `ℓ.rd0`; return `R a`.
- `rd1 a`: abort (`read1AfterWrite1 m`) if `L.wr1`; mark `ℓ.rd1`; return
  `d` if `L.wr0 = some (a, d)`, else `R a` (`MemLog.forward`). Only an
  earlier rule's port-0 write is forwarded, as for a register, so the
  circuit needs at most one address comparator per port-1 read.
- `wr0 (a ++ d)`, with `M := L ⊎ ℓ`: abort (`write0Conflict m`) if
  `M.wr0 ∨ M.wr1 ∨ M.rd1`, at any address; set `ℓ.wr0 := (a, d)`.
- `wr1 (a ++ d)`: abort (`write1Conflict m`) if `M.wr1`; set
  `ℓ.wr1 := (a, d)`.

So two rules writing different addresses through one port conflict in a
cycle (the `memConflict` example), though they would not as registers;
this is the price of compiling to one write port.

On an extern, Kôika's rules with the extern's methods as its ports, in
the order of its interface: every value method before every action
method (as `rd0` before the writes), and the action methods in the order
they are declared (as `wr0` before `wr1`). With `R` the
beginning-of-cycle state:

- a value call `m`: abort (`externValueAfterAction e m`) if `L` has an
  action call, of any method (as Read0, `L` only: a rule's value calls
  see the state the rule started in, in the kernel too, so one after an
  action call of the same rule agrees already); mark `ℓ.rd m`; return the
  oracle's value method on `R`;
- an action call `m v`, with `M := L ⊎ ℓ`: abort if `M` has a call of `m`
  (`externActionTwice e m`) or of a method `k` declared after `m`
  (`externActionOrder e m k`); the oracle's action method must accept `v`
  on `R`, as in the kernel; set `ℓ.wr m := v`.

The commit applies a cycle's action calls in method order and the kernel
in the order they are made, so an out-of-order call aborts, as `wr0`
after `wr1` does on a register. `ℓ.rd` is recorded only for the
circuit's `wf`, as `rd0` is: no rule checks it.

On a node child: run the child's method body against the child's
`(R j, L j, ℓ j)` with fresh α and β; a value method's body may not make
an action call (`valueMethodWrites`). A register's or a memory's
failures name it, and so do an extern's port conflicts; the failures of
an extern's oracle or of a node are wrapped in `inMethod inst meth`, so
diagnostics match the kernel's. `abort`, `let_`, `seq`, `ite`,
operators: as in Kôika.

**Schedules.** `Module.runSchedule` runs a module's `schedule c` from a
log `L` (empty at the top) and returns the extended log, the
environment's results (`TickOut`) and the rules that fired and failed
(`Fired`, named with the instance path, `q.rule`). A `rule i` item runs
the rule with `ℓ := ∅`; on success `L := L ⊎ ℓ`, on abort `L` is
unchanged (Kôika's SeqLog/SeqFail). An `inst j` item runs child `j`'s
`schedule c` against `(R j, L j)` and puts the returned log at `j`.
`value m` and `action m` items are the environment's calls on the top
module: a `TickEnv` gives an argument for every value method and an
optional argument for every action method; each call runs like a rule
(a successful call's log is appended to `L`, so its reads constrain later
writes), and its result, or its failure unwrapped, is returned with the
tick.

**Commit** (`Module.commit O c rdecls resets`, with the design's reset
declarations `rdecls` and the resets asserted in the tick). After the
schedule, for every register on clock `c`: if its reset is asserted in
this tick, `init`; otherwise `wr1`, else `wr0`, else the old value.
Registers on other clocks are unchanged; a register samples its own
reset only. A memory on `c` applies `wr0`, then `wr1` (`MemLog.apply`):
both take effect at different addresses, and `wr1` wins at the same one;
a memory samples no reset, and one on another clock is unchanged
(`commitMem_empty`: an empty log changes nothing). An extern
(`Module.commitExtern`) applies its recorded action calls in method
order, the order the conflict rules made them in, each to the state the
previous one left (skipping a call that fails there), then the oracle's
`tick c`, at every tick of every clock: the oracle decides what a clock
means to it. Then it samples the resets: the oracle's `reset rs` for
every reset `rs` that `rdecls` declares on `c` and that is asserted in
the tick, in declaration order (`Module.sampledResets`), so that a reset
wins over the cycle's calls, as a register's reset wins over its writes.
A tick of `c` presents the asserted resets of `c` to every extern,
whatever the clocks of its methods: what a reset means to an extern is
the oracle's business, as `tick c` is, and an extern outside that clock
domain is expected to ignore it.

`Design.tick mode O D c env s (resets := none asserted)` is the schedule
from an empty log, then the commit with `D.resets`; it returns the new
state and a `TickResult` (the cycle's log, `TickOut`, `Fired`).
`Design.formatLog` prints a log one line per register, memory or extern
touched (`q.valid: rd0, wr0 := 0x0#1`, `rf: rd1, wr0[0x0#2] := 0x2a#8`,
`acc: peek, add(0x01#8)`), the simulator's view of a cycle.

**Resets.** A `ResetDecl` is synchronous or asynchronous. Both are
sampled at a tick of the reset's clock, by the registers with that reset
and by every extern (see the commit). An asynchronous reset is also an
event of its own, `Design.asyncReset rs`, which sets every register with
that reset to `init` (and applies the oracle's `reset rs` to externs,
as `Module.reset` does) without a tick; for a synchronous reset it does
nothing.

**Clocks.** A rule has a clock. Well-formedness requires an action
method call to be on the rule's clock. A value method call across clocks
is allowed and total (it reads the current committed state), because
that is how a synchronizer is written; a lint reports every such
crossing.

**Multiple clocks** interleave arbitrarily: a design run is a list of
events `tick c env resets | asyncReset rs`. `Design.runCycles` returns
the final state and, for every event, a `CycleStep`: the tick's result
(`none` for an asynchronous reset) and the state after the event.
`Design.cycles n` is `n` ticks of one clock with no inputs or resets.

## Well-formedness

Typing is intrinsic. `Design.WF` adds the following. `Design.problems`
lists every violation as a `Problem` naming the path of its module and
what is involved, in pre-order of the tree, so the same function is the
decision procedure (`WF` is `problems = []`, decidable; `wf` is the
`Bool`) and the diagnostic. Schedules are functions, so only the
schedules of declared clocks are inspected.

- every clock named by a register, a memory, a rule, or a method
  signature of a node's own interface or of an extern is declared; a
  register's reset is declared and on the register's clock;
- a rule's action calls are on the rule's clock; an action method body's
  action calls are on the method's clock;
- a value method body makes no action calls;
- in `schedule c`, for each declared clock `c`: every rule exactly once
  if `c` is its clock and never otherwise; `inst j` exactly once if `j`
  has a rule on `c` (its own or a descendant's) and at most once
  otherwise; a `value m` or `action m` item at most once, and only if `c`
  is the method's clock;
- the **static β check**: along any control-flow path a rule or method
  body calls a given `(instance, value method)` at most once, unless the
  method's argument type is `unit`. `Action.valueCallCounts` computes the
  most calls on one path: sequencing adds counts, `ite` adds the
  condition's to the larger of the branches'. A memory's read takes an
  address, so a rule reads one address per port: reading two entries
  through port 1 takes two rules, as in the `memFwd` example.

Lints (`Design.lints`, never required): value calls across clock domains;
rules that make no action call; registers that nothing in their parent
writes, or reads (a register's value is observable only through a read,
so a design's result register with no method reading it is reported);
the same for memories (`memoryNeverWritten`, `memoryNeverRead`: lints of
their own rather than a register lint with a kind, so each says what it
is about; a ROM is a memory never written); `value`/`action` items in the
schedule of a module other than the top, which the semantics ignores;
externs without methods.

## Flattening

`Module.flatten : Module I → Module I` (`Tuna/Flatten.lean`) does once,
syntactically, what both semantics do when a node calls a sub-module's
method: run the method's body in the sub-module's place. A register, a
memory or an extern is already flat. A node becomes one node with the same
interface whose children are leaves:

- **Instances.** The children's leaves, in scope order: a register, memory
  or extern child is itself; a node child is replaced by its own leaves,
  named with its name as a prefix (`q.valid`, `q.p.c`), then its **token**
  `q.tok`, a node without children whose interface has, for each of the
  child's action methods, an action method of the same name and clock
  taking `unit`, whose body is `skip`.
- **Code.** `Action.inline` translates every call of a child (`CallTr`,
  `Module.callTr`): a call of a leaf child is the same call of the leaf at
  its new place; a value call of a node child is `let arg = <arg> in
  <body>` with the child's value method body, itself inlined, and made
  read-only (`Action.readOnly`: action calls become `abort`, since a value
  method that makes one fails in both semantics); an action call of a node
  child is `let arg = <arg> in q.tok.m(); <body>`. `Action.weakenTail`
  moves a method body, whose only variable is `arg`, under the caller's
  variables.
- **Rules.** The node's own, then each node child's, recursively, in order,
  named with their path (`q.rule`, `q.p.rule`): `Design.ruleNames` is
  unchanged.
- **Schedules.** The node's, with `rule i` kept, every `inst j` replaced by
  the items standing for child `j`'s schedule (its rules at their new
  positions, its own `inst` items replaced in turn), and the environment's
  `value` and `action` items kept at the top and dropped below it, where
  the semantics ignores them. An `inst` item of a leaf is dropped: a leaf
  has no schedule.

The token keeps Fjfj's α, one action call per instance per invocation:
both semantics check it by instance, and a second action call on a former
child is a second call on its token. It is a node rather than a 0-bit
register because a register's writes conflict across the rules of a cycle
(Kôika's Write0 and Write1), and two rules of one cycle may each call an
action of the same instance (`fifoPipe`'s `consume` and `produce`).

`Module.IsFlat` (decidable) says that a node's children have no children;
`Module.flatten_isFlat` proves it of every flattening. `Module.flatState`
and `Module.flatLog` give the flattening's state and log for the tree's,
leaf by leaf (a token has neither), `unflatState` and `unflatLog` read
them back (`unflatState_flatState`, so `flatState` is injective), and
`Design.flatState` and `Design.flatLog` are the same for designs. `tuna
flatten <example>` prints a flattened example.

## Circuits and compilation

The RTL backend is Kôika's §6 for a *flat* module, with the cycle
semantics in `Mode.fjfj` as its specification: `Tuna.Flat`,
`Tuna.Circuit`, `Tuna.Compile`, and the printer `Tuna.Verilog`.

### Flat modules

```
inductive Leaf : Interface → Type
  | reg (r : Reg) : Leaf r.iface | mem (m : Mem) : Leaf m.iface
  | extern (name : String) (I : Interface) : Leaf I
  | childless (body : Body []) (h : body.rules = []) : Leaf body.iface
inductive FlatModule : Interface → Type
  | mk (body : Body S) (leaves : (j : Fin S.length) → Leaf S[j].2) : FlatModule body.iface
FlatModule.toModule : FlatModule I → Module I          -- node body (leaves ·).toModule
Module.toFlat? : Module I → Option (FlatModule I)       -- toFlat?_toModule
Design.toFlat? : (D : Design) → Option (FlatModule D.iface)
```

`FlatModule` is indexed like `Module.node`, so `toModule` needs no cast
and its state is one leaf state per position by definition. Its `State`,
`Log` and `tick` are those of `toModule`. Every example but `fifoPipe`
and `fjfjViolation` is flat, and **every design compiles after
flattening**: `Module.flatten`'s children are registers, memories,
externs and tokens, and a token is a childless node (`Leaf.childless`, a
node over the empty scope without rules, so its schedule does nothing
below the top). A childless node has no state and its log records
nothing; its methods can only compute from `arg` and abort. A value call
of one compiles to its method's body (`compileClosed`, `compileAction`
without instances), whose `ok` the caller's `ok` takes; an action call
to the α check and the body's `ok` (a token's body is `skip`, so it is the
α check alone). Its next state is nothing, and the emitter prints
nothing for it. `tuna <command> --flatten` flattens the example first,
so `tuna verilog --flatten fifoPipe` prints a design with a sub-module.

### Circuits

A circuit is Kôika's minimal RTL with Tuna's operators as gates, typed
like actions, over the leaves of a scope `S`, the inputs of the top
interface `I`, and the log wires that the previous item of a schedule
left:

```
inductive Circuit (S : Scope) (I : Interface) : Ty → Type
  | const v | unop op a | binop op a b | mux c t e
  | leafValue j m arg   -- value method m of leaf j on the beginning-of-cycle state
  | leafReady j m arg   -- whether action method m of leaf j accepts arg (1 for registers, memories)
  | inputArg m | inputEn m | inputActArg m   -- the TickEnv's value arguments and action calls
  | inputReset rs                            -- whether reset rs is asserted
  | prevRd j m | prevWr j m | prevData j m   -- leaf j's rd, wr and data wires in the previous log
structure LeafVals (J : Interface) where     -- the values of one leaf's log wires, as tables
  rd : Table (fun _ => Bool) J.values
  wr : Table (fun _ => Bool) J.actions
  data : Table (fun sig => sig.arg.denote) J.actions
abbrev LogVals (S : Scope) := Table (fun b => LeafVals b.2) S
Circuit.eval O leaves R env resets vals : Circuit S I τ → τ.denote
```

`eval` is structural; an extern whose oracle fails reads as `0` (the
compiler's correctness assumes total externs). The `prev*` wires read
`vals`, the values of the log after the previous item (`LogVals.empty`,
all `0`, before the first), as data: the compiler names the log after
each item rather than copying its circuits into the next item's (*The
compiler*), and the next item's circuits are evaluated in its values.
The compiler builds its glue with smart constructors (`notS`, `andS`,
`orS`, `impliesS`, `allS`, `muxS`, and `muxB` for Booleans): the constant
folding and multiplexer rules of Kôika §6.4 (`c ∧ 0 → 0`, `Mux(c, x, x)
→ x`, `Mux(c, Mux(c', x, y), y) → Mux(c ∧ c', x, y)`, …), plus `c ∧ c →
c`, `c ∨ c → c` and, for the scheduler, `Mux(c, a ∨ b, a) → a ∨ (c ∧
b)`. Each comes with
`eval (fooS …) = eval (foo …)`, so a proof rewrites them away first.
Equality of circuits is decidable (`beq`, proved sound), comparing
pointers first.

### The compiler (Figures 3–5)

The hardware log of a leaf with interface `J` (`LeafLog`) is, per value
method, whether it was called (`rd`: a register's `rd0`, `rd1`, an
extern's value methods) and per action method whether it was called and
with what (`wr`, `data`: `wr0`, `data0`, …; a memory's data is its
argument, address above data; an extern's is its enable and argument). It is `RegLog`, `MemLog` or
`ExternLog` as circuits, `wr` and `data` being the `Option`. `HwLog S I`
is one per leaf. Logs and α are `Table`s, data read as functions
(`L j`, `ℓ.rd m`), so that each wire is built once and shared.

`compileAction leaves L a ρ ℓ α ok` returns `(ret, ℓ, α, ok)`, shaped
like `Body.cycleEval`. Adaptations of Figure 3, all from the semantics:

- A rule starts from the empty log, not Figure 4's (whose `data0` starts
  as `L.data0`): a port-1 read forwards only what earlier rules wrote
  through port 0, never the rule's own write. A register's `rd1` is
  `Mux(L.wr0, L.data0, R[r])`, a memory's `Mux(L.wr0 ∧ L.addr0 = a,
  L.data0, R[a])`.
- `callAction j` requires `¬α j` and sets it (Fjfj's α); then the leaf's
  own condition: Write0's `¬(ℓ.wr0 ∨ ℓ.wr1 ∨ ℓ.rd1)`, Write1's `¬ℓ.wr1`,
  for an extern `¬ℓ.en k` for every `k ≥ m`, and `leafReady j m arg`
  (the first conjunct is implied by α, and kept so that each call
  compiles as its invoker reads), and for a childless node its body's
  `ok`. A value call has a condition too, `1` but for a childless node's
  body; an extern's marks `ℓ.rd m`, as a register's `rd0` does.
- The checks against `L` are deferred to `wf` (Figure 5) per register
  and memory; for an extern, `ℓ.rd m ⟹ ¬L.en k` for every value method
  `m` and action method `k`, and `ℓ.en m ⟹ ¬L.en k` for every action
  method `m` and `k ≥ m`. Since `L` is fixed during a rule and `ℓ`'s
  flags only rise on the paths that make the calls, checking at the end
  is checking at the call.
- `ite` compiles both branches from what the condition left and
  multiplexes every wire (value, log, α, `ok`) on the condition.

The scheduler folds the schedule over `L` from the empty log: a rule
fires when `ok ∧ wf L ℓ`, and `L := Mux(fire, L ++ ℓ, L)` wire by wire
(`HwLog.merge`: flags or-ed, `ℓ`'s data over `L`'s). A `value m` item
compiles the method body with `inputArg m`; its result is `ret`, its
`ok` is `ok ∧ wf ∧ ¬α` (a value method that made an action call fails,
`valueMethodWrites`), and on success its log merges like a rule's. An
`action m` item compiles the body with `inputActArg m`; its `ok` (`ok ∧
wf`) says whether a call would succeed, and the log merges when
`inputEn m ∧ ok`. `inst` items are a leaf's empty schedule.

Every other item is a *stage* (`Stage`): the log after it, wire by wire,
and what it gives (`StageOut`: a rule's `fire` wire with its name, a value
method's `ret` and `ok`, an action method's `ok`), compiled over the log
before it as the item reads it, `L.named`: each wire by its name
(`prevRd j m`, …), but a constant as itself, so that the smart
constructors still fold what is known statically (a register that no
earlier rule wrote, a rule that always fires). The first item reads the
empty log, all constants. A clock's circuits (`ClockCircuits`) are its
stages in schedule order, the list built last first and reversed once,
and the leaves' next states, which read the log after the last stage by
name too. Evaluating them (`ClockCircuits.run`) evaluates each stage's
log wires once, in the values of the log before it, to the values after
it (`HwLog.vals`), and records the stage's output there.

At the end, a register on the tick's clock takes `Mux(reset, init,
Mux(L.wr1, L.data1, Mux(L.wr0, L.data0, R[r])))`, one on another clock
`R[r]`; a memory on the clock gets two write ports `(en, addr, data)`; an
extern gets `(en, arg)` per action method and, for each reset the design
declares on the clock, its name and `inputReset` (`ExternNext`), so the
compiler takes the design's reset declarations (`FlatModule.compile
rdecls`, `D.resets` in `Design.compile`).

```
structure Compiled (D : Design) where
  flat : FlatModule D.iface
  flat_eq : flat.toModule = D.top
  clock : String → ClockCircuits ...  -- stages (log, output), next per leaf
Design.compile : (D : Design) → Option (Compiled D)
Compiled.step C O c env resets R : D.State O    -- evaluate the stages, then every leaf's next state
Compiled.outputs C O c env resets R : TickObs D.iface
```

`step` evaluates the stages in order on `R`, then the next-state
circuits in the values of the last stage's log: a register takes its
circuit's value, a memory applies port 0 then port 1 (`MemLog.apply`),
an extern applies its enabled calls in method order (`ExternLog.apply`),
then `tick c`, then the `reset` of each of its resets whose circuit is
`1`, in order, as `Module.commitExtern`. `outputs` is what the
environment sees, a `TickOut` without the reasons of failures
(`TickOut.observe`).
`Test/Compile.lean` checks `C.step … R` against `(D.tick .fjfj …).1`,
`outputs` against `observe`, and the rules that fire against `Fired`, at
every tick of runs of every flat example (the runs of `Test/Cycle.lean`,
with their inputs, two clocks and both kinds of reset), of designs with
an extern's action method, an extern sampling resets, an extern's ports
in and out of order, every memory port conflict, methods in the top
schedule, a value method that writes, and a chain of 20 conflicting
rules, and of every example flattened and a design two levels deep,
flattened.

### SystemVerilog

`Design.toVerilog` (and `tuna verilog <example>`) prints one module per
design: a port per clock and reset, `<m>_arg`, `<m>_ret`, `<m>_ok` per
value method, `<m>_en`, `<m>_arg`, `<m>_ok` per action method (ports of
width 0 left out); registers as `logic` with their initial value and an
`always_ff` per clock and reset (an asynchronous reset in the
sensitivity list); a memory as an unpacked array initialized in its
declaration, read combinationally, written by its two ports in an
`always_ff` (port 1 last, so it wins); an extern as an instance of a
module of its name, with `<m>_arg`/`<m>_ret` per value call (numbered
when one method is called with several arguments), `<m>_rdy_arg`/
`<m>_rdy` per readiness query, `<m>_en`/`<m>_arg` per action method,
and a port for each clock of its methods and each reset the design
declares on one of those clocks, named as the design's ports and
connected to them (an extern does not see the ticks or the resets of
other clocks, which it is expected to ignore); a childless node (a
token) as nothing at all.
The typed circuits of every clock become one hash-consed netlist,
converted stage by stage as the roots (next states, outputs) reach them:
a `prev*` wire is the node of the previous stage's wire, so each named
log wire is one node. Peepholes: constant folding by the IR's own
operators, Boolean identities, Boolean multiplexers as gates, Kôika's
§6.4 rules for a multiplexer in a branch of another (which the compiler
cannot apply across stages, reading the previous log by name; with them
every example prints as it did when the compiler's circuits were trees),
the halves of a memory write's concatenation. Nodes used once are
printed inline, others as wires. Names are sanitized (`input` becomes
`input_`). The emitter is not verified, as Kôika's is not.

### Cost

Circuits are trees, as Kôika's are in Coq, and the compiler shares their
subcircuits in memory. As trees, the logs of a schedule grew
exponentially with its length when each item's log copied the one before
it: with `k` rules that each read and write one register
(`Test/Chain.lean`), each wire of the log after a rule reads the same
wire before it three times, and the last rule's `fire` had 1.2 × 10⁷
gates at `k = 14`. The log after each item is named instead (a stage,
*The compiler*), so the circuits of a schedule grow with its length, and
the compiler, the evaluation and the emitter take time linear in it:

- Logs are tables, so each wire is built once, and so are their values;
  the stages are kept last first and reversed once.
- Evaluation (`Compiled.step`, `outputs`, `fired`) evaluates each stage's
  circuits once, in the values of the previous stage's log. `step`
  evaluates the stages before it builds the next state, a function of the
  leaf (`FlatModule.stepFrom`, not inlined, and `step` itself without a
  match on the flat module, whose alternative the compiler would take an
  argument more and evaluate the stages at every read of a leaf).
- Equality of circuits (`Circuit.decEq`, by `fastBeq`) compares pointers
  at every level, not just at the top, so it never walks into one object
  twice; it first compares the top two levels (`Circuit.shape`), so that
  the scheduler's `Mux(fire, L ∨ ℓ, L)` tells `L ∨ ℓ` from `L` at once.
- The emitter converts each stage's circuits in a context of their own,
  looking a circuit up among those of its stage by a hash of its top five
  levels and that equality, so it converts a shared subcircuit once and
  finds it again without walking it; a `prev*` wire is the node of the
  previous stage's wire. Its netlist is updated in place.

On the chain, `Compiled.step` took 6.2 s at `k = 16` and 56 s at 18,
three times as long per rule; it now takes 0.17 ms at 18, 0.8 ms at 100,
6.6 ms at 800 and 32 ms at 3200. `Design.toVerilog` takes 0.5 ms at 18,
1.9 ms at 100, 16 ms at 800 and 70 ms at 3200 (89 ms before), of which
compiling is 0.6 ms at 100 and 28 ms at 3200 (47 ms when the list of
`fire` wires was appended to rule by rule). Chains whose rules repeat
every 64, whose wires the emitter told apart only by walking them to
where the chain starts (0.8 s at `k = 1600`), take 31 ms at 1600.

What remains: within a stage, circuits are still trees, which `eval`
walks once per use of a subcircuit (an `ite`'s condition in every wire it
multiplexes, a value bound by `let` and used twice, `fire` in every wire
of the stage's log); a table is read in time linear in the position, so
evaluating a stage takes its size times the length of the scope at
worst; and `beq`, the specification of equality, walks circuits as trees,
which only proofs and tests of small circuits use. Equality also walks two
equal circuits built apart, as far as their copies go.

## Theorems

`Tuna/Theorems.lean` is the index: every theorem below restated with its
hypotheses and proved by reference (`Tuna.Theorems.oraat`, …,
`compile_fired`). Nothing is left to prove: a theorem still to prove
would be stated there as a proposition with what it waits for. `Test/Theorems.lean` checks that the theorems use no
axioms but `propext`, `Classical.choice` and `Quot.sound`.

1. **ORAAT** (Kôika Theorem 1 with its Lemma 1), proved for flat designs
   in `Tuna/Proofs/Oraat.lean` (`Design.oraat_externs`, and `Design.oraat`
   without externs) and for every design, whatever its nesting, in
   `Tuna/Proofs/OraatTree.lean` (`Design.oraat_tree_externs`, and
   `Design.oraat_tree` without externs). A flat design's top module is a
   node over leaves (`Module.flatExt`, `Module.isFlatLeaf`): registers,
   memories, externs, and nodes with neither children nor rules, such as a
   flattening's tokens, whose methods only compute (`Module.flat` and
   `Module.isPlainLeaf` without externs). It is `Module.IsFlat` without
   rules below the top (`Module.flatExt_of_isFlat`): the kernel fires a
   childless node's rule `r` as `q.r`, which the rule names of the flat
   theorem's hypothesis do not keep apart from a top rule named `q.r` (the
   `shadow` test). For such a design that is well formed, whose rules have
   distinct names, whose externs are call-driven under the oracle (below;
   nothing without externs), and a tick of a declared clock `c` in which
   every asserted reset is a reset of `c`, in either mode, from every state
   and with every environment:
   `D.Replays mode O (D.tickSteps mode O c env R resets) R (D.tick ...).1`.
   `tickSteps` is read off the tick, item by item of the top module's
   schedule (`Body.itemSteps`): `fire` for every rule that fired while the
   item ran (a rule item's, or a sub-module's wherever an `inst` item runs
   its schedule, named with its path), `action` for an input the
   environment drove successfully, a read with its result for an output
   read successfully; then `reset` for every asserted reset. `Replays` says
   the kernel runs the events in order to the state the tick commits,
   every read returning in the kernel what it returned in the tick, in the
   state the events before it reach. Corollaries: `oraat_run` (`D.run` of
   `tickEvents`), `oraat_value`, each also with externs
   (`oraat_externs_run`, `oraat_externs_value`) and for trees
   (`oraat_tree_run`, …), and `tickSteps_fired`/`_value`/`_action` (the
   steps are the rules, outputs and inputs the tick reports, for every flat
   design and every oracle; `tickSteps_fired_tree`, …, for every design).
   The hypotheses are what is true: well-formedness makes the rules and
   inputs of `c`'s schedule write only registers and memories on `c`, the
   ones `c`'s commit changes; the tick resets registers of `c` only, the
   kernel's `reset` every register with that reset; kernel events name
   rules. `Design.oraat_of` states the flat theorem under exactly the
   consequences of well-formedness it uses (`Module.FlatOK`: flat, with
   call-driven externs; `Module.ActsOnClock`: the rules and inputs of
   `c`'s schedule act on `c`; `Module.ResetsDeclared`: a register's reset
   is declared on its clock).

   Externs. The cycle semantics has the conflict rules that make the two
   semantics agree on them (an extern's ports, in Semantics 2): a value
   call succeeds only if no earlier rule of the cycle made an action call
   on the extern, so the state the tick reads, the beginning-of-cycle one,
   is the one the kernel reads, the one the earlier rules left
   (`ExternLog.apply_of_none`); and a cycle's action calls are made in
   method order, the order the commit applies them in, so a call applied
   last by the commit is the kernel's last (`ExternLog.foldl_applyStep_last`).
   The commit then applies the oracle's `reset` of the asserted resets of
   `c` to every extern, in declaration order, after its calls; since every
   asserted reset is of `c`, these are all the asserted resets
   (`Module.sampledResets_eq`), the kernel's reset steps, which come after
   the rules, so an extern's resets may do anything. What the oracle must
   add is `Oracle.CallDrivenOn` (`Denot.CallDriven` for each of the
   design's externs): `tick c` is the identity, since a kernel run has no
   cycles; and ordered readiness, a call of action method `m` that the
   extern accepts on a state it still accepts after a successful call of
   a method `m' < m` on that state, since a tick checks readiness on the
   beginning-of-cycle state and `ExternLog.apply` skips a call that fails
   at the commit, while the kernel makes the call on the state the earlier
   rules left and aborts the rule if it fails. Chained along the earlier
   calls of the cycle, all of earlier methods, it makes the kernel accept
   every call the tick accepts, so the commit skips none
   (`ExternLog.foldl_applyStep_ready`, `ExternLog.action_apply_markWrite`).

   For trees, in `Mode.fjfj`, the flat theorem is applied to the design's
   flattening and carried back along theorem 2. The flattening of every
   design is flat (`Module.flatten_flatExt`: its children are the tree's
   registers, memories and externs and its sub-modules' tokens), and its
   externs are the tree's, call-driven when the tree's are
   (`Module.flatten_flatOK`); it satisfies `oraat_of`'s hypotheses when the
   design is well formed, without its own well-formedness being proved (an
   inlined body acts on the clock its source acts on: a token's methods
   are on the clocks of the methods they stand for, an inlined value
   method makes no action call; the registers are the tree's; the rules
   are the tree's, named with their paths, so the hypothesis is
   `D.ruleNames.Nodup`, the names the kernel fires by). A tick of the
   flattening stands for the same steps as the tree's
   (`Module.flatten_tickSteps`: both runs are related item by item); the
   kernel of the flattening replays them, so does the tree's kernel
   (`Design.Replays.of_flatten`), to a state whose flattening is the
   flattened tick's, hence the tree's tick's (`flatState` is injective).
   The tree theorem with externs also asks that the design's externs have
   no rules of their own, as `Design.flatten_fire` does: the flattening
   lists them after the design's.
2. **Flatten** (proved, `Tuna/Proofs/Flatten.lean`), in `Mode.fjfj`:
   - `Design.flatten_tick`: a tick of `D.flatten` from `D.flatState s`
     ends in the flattened state and log of `D`'s tick from `s`, fires and
     fails the same rules, in order, and gives the environment the same
     results, failures told apart only up to their reasons
     (`TickOut.forget`);
   - `Design.flatten_denot`: in the kernel, `D.flatten` starts in the
     flattened initial state, has the same rules by name and in order, and
     firing a rule, calling a method and resetting commute with
     `Design.flatState`, success and failure agreeing (`Agree`); the
     oracle's externs are assumed to have no rules of their own, which
     would otherwise come last in the flattening (`Design.flatten_fire`
     assumes it only of the design's own externs, so of none for a design
     without externs).

   Failures' reasons may differ (a second action call on a former child
   is one on its token; a failure in an inlined method is not wrapped in
   `inMethod`). In `Mode.strict` the theorems are false: an inlined body
   shares its caller's β, so two methods of one child that read one
   register fail in the flattening (the test shows `fifoPipe`'s
   `consume`). This is why β is enforced statically
   (well-formedness) rather than dynamically. The proof follows the
   definitions: one call of a leaf at its new place and of a token, the
   simulation of a node's code by its inlining (induction on the tree,
   then on the code), schedules, then the commit; see the modules'
   documentation.
3. **Compiler** (Kôika Theorem 2), proved in `Tuna/Proofs/Compile.lean`.
   For a design `D` with `D.compile = some C` (every flattened design
   compiles) and an oracle total on `D`'s externs (`Oracle.TotalOn O D`:
   their value methods never fail; implied by `Oracle.Total`, and true of
   every oracle when `D.externs = []`), every clock, environment, resets
   and state:
   - `Design.compile_step`: `C.step O c env resets R = (D.tick .fjfj O c
     env R resets).1`;
   - `Design.compile_outputs`: `C.outputs O c env resets R = (D.tick …).2
     .out.observe`;
   - `Design.compile_fired`: the rules of `C.fired` whose `fire` wire is
     `1` are `(D.tick …).2.fired.fired`, and the others the names of
     `fired.failed`, in schedule order.

   Totality is needed because a circuit reads an extern's value method as
   a wire, which has a value whatever happens; whether an action call is
   accepted is a wire too (`leafReady`), so action methods may fail. The
   proof is Kôika's Appendix A over the aligned shapes: a hardware log
   evaluates to a semantic log (`Leaf.evalLog`, `HwLog.eval`, in the values
   of the previous stage's log; `empty`, `merge` and `mux` to `Log.empty`,
   `append` and the branch taken), and `HwLog.wf` to `HwLog.Wf`, Figure 5
   as a predicate on semantic logs.
   `compileAction_mono`: along a rule, `ok` only falls and flags only rise
   (`Rises`), so `Wf` only falls. `compileAction_correct`, by induction on
   the action with one leaf call at a time (`Leaf.callValue_correct`,
   `callAction_correct`, a childless node's body by `compileClosed_correct`):
   if the semantics succeeds from the evaluated log and α, the circuits
   evaluate to its value, log and α, with `ok` unchanged and `Wf` as it
   was; if it fails, `ok` is `0` or `Wf` fails at the end, so `fire = ok ∧
   wf` is exactly success. The scheduler item by item
   (`compileItem_correct`): an item is compiled over the log before it as
   it reads it, which in the values of the previous stage's log evaluates
   to the semantics' log (`HwLog.eval_named`), so the lemmas about rules
   hold of it as of any log, in those values. Then the commit leaf by leaf
   (`Leaf.step_correct`), in the values of the last stage's log, and the
   design's state cast along `Compiled.flat_eq`. The compiler's
   circuits are typed by the leaves' interfaces (a register's data has
   type `r.iface.actions[k].arg`, `r.ty` only after unfolding
   `Reg.iface`), which `simp` and `rw` do not see through; the per-leaf
   lemmas are stated at the semantics' types and proved with `show`.
4. **Refinement** (Fjfj §6), proved in `Tuna/Proofs/Refinement.lean`.
   `Denot.Refines impl spec` is `∃ φ, Denot.Simulation impl spec φ`: the
   initial states are related; related states return the same from every
   value method; every rule step of `impl` is matched by zero or more rule
   steps of `spec` (`Denot.Steps`, stuttering); every action method that
   succeeds in `impl` succeeds in `spec`, followed by rule steps of `spec`
   that re-establish `φ`; and a reset of both preserves `φ`. It is a
   preorder (`Refines.refl`, `Refines.trans`) and a congruence for
   bodies, `Body.denot_refines mode body subs₁ subs₂ : (∀ j, (subs₁
   j).Refines (subs₂ j)) → (body.denot mode subs₁).Refines (body.denot
   mode subs₂)` (Fjfj Theorem 6.2), in either mode, with the children's
   relations pointwise (`Body.denot_simulation`). The key lemma is
   `Body.eval_sim`: a rule or method body that succeeds over the
   implementations succeeds over the specifications with the same value
   and β, and with action results related up to the specifications' rule
   steps, which the body's specification takes after its own step as the
   children's lifted rules (`Body.commit_sim`). For module trees,
   `Module.denot_node_refines`, `denot_update_refines` and
   `denot_replace_refines` (replacing a child by a refining module);
   trace inclusion (Fjfj §6.3) is `Denot.Refines.behaviors`. The test
   proves Fjfj Theorem 6.1, `fifo1` refining a list queue written as a
   `Denot`, and instantiates the congruence on `fifoPipe`, with the
   specification as a denotation and as an extern.

   Relational specifications, proved in `Tuna/Proofs/Spec.lean`.
   `Spec.Refines sp₁ sp₂` is `∃ φ, Spec.Simulation sp₁ sp₂ φ`, the
   simulation of `Denot.Simulation` with relations: every initial state of
   `sp₁` related to one of `sp₂`, every result and every successor of
   `sp₁` one of `sp₂`'s up to `sp₂`'s steps, every reset matched. It is a
   preorder with trace inclusion (`Spec.Refines.behaviors`). `RefinesSpec
   impl spec` is `(Spec.ofDenot impl).Refines spec` (`refinesSpec_iff`
   unfolds it), and `Spec.ofDenot` is faithful: `RefinesSpec impl
   (Spec.ofDenot spec) ↔ impl.Refines spec`, `RefinesSpec d (Spec.ofDenot
   d)`, and `RefinesSpec.behaviors` is trace inclusion from some initial
   state of the specification. The congruence with relational children
   (Fjfj Theorem 6.2 with axiomatic children) is `Body.denotRel_refines :
   (∀ j, RefinesSpec (subs j) (specs j)) → RefinesSpec (body.denot mode
   subs) (body.denotRel mode specs)`, in either mode, the composite of
   `Body.denotRel_refines_denotRel` (specifications refining
   specifications, pointwise simulation, `Body.evalRel_sim` and
   `Body.commitRel_sim` as for denotations; initial states and resets
   chosen child by child) and the agreement over deterministic children:
   `Body.denot_refinesSpec_ofDenot` and its converse
   `Body.denotRel_ofDenot_refines`, both with equality as the simulation.
   `Module.denotRel_replace_refines` replaces a child of a tree by a
   specification it refines. The test gives specifications no `Denot`
   can write down (`anyByte_not_denot`, `anyQueue_not_denot`): an input
   stream that may give any byte, so that the pipeline under every oracle
   refines its body over that stream, and a queue of any capacity whose
   `canEnq` may refuse at will, which `fifo1` refines through the list
   queue, so that `fifoPipe` refines its body over that queue; it also
   runs `produce` twice in the relational `fifoPipe` from a queue of
   capacity 2.

## Why no wires

Bluespec's `Wire`/`RWire`/`PulseWire` carry a value within one clock
cycle and forget it. That is a *cycle* notion with no kernel meaning: in
a one-rule-at-a-time world there is no cycle boundary at which to forget.
Kôika's answer is a register written at port 0 and read at port 1, which
has the same forwarding and a sane kernel meaning (a plain register). A
"valid this cycle only" bit needs the value cleared every cycle, which
with two ports costs a rule; a front end can emit that, and a later
clocked `wire` primitive with an explicit cycle-local meaning is possible
if the pattern matters. We keep the core honest about ORAAT first.

## Conventions

- One file per concept under `Tuna/`; `Tuna.lean` imports all of them.
- Lean's module system, as the toolchain's demo: `module`, `public`,
  and `@[expose]` on every definition whose unfolding matters to types
  or proofs (most of them).
- `autoImplicit` off, warnings are errors.
- Names in the IR (instances, methods, rules, variables, clocks, resets)
  are strings, and only for printing and diagnostics; references are
  positional.
- Tests are `depot.lean.test` targets with `#guard`s and theorems, and
  the paper's examples are reproduced as they are written there.
- `Tuna.Pretty` is the concrete syntax, close to the Kôika paper's, and
  what goldens and the driver print (`Design.toString`, 80 columns). A
  binder that would shadow a name in scope prints as `x_1`. A memory is
  declared `mem rf : [bits 2] bits 8 @clk` (its initial contents, a
  function, are not printed); an action call whose argument is a
  concatenation prints it as two arguments, so a memory's write reads
  `rf.wr0(a, d)` and its read `rf.rd0(a)`.
- `Examples.all` lists every example design with its oracle. The `tuna`
  program (`list`, `print`, `flatten`, `check`, `run`, `fire`, `verilog`,
  and the options `--mode` and `--flatten`) is `Driver.exec`, a pure
  function from arguments to output and exit code, tested with `#guard`s;
  the `cli-*` targets run the binary itself.
- A `let` before a `;` prints in parentheses, `(let x = e in a); b`: its
  body is not indented, so without them `b` would read as part of it.
  Flattening makes such sequences (an inlined action call followed by
  more code).
- Proofs live in `Tuna/Proofs/`, beside the definitions they are about;
  `Tuna/Theorems.lean` restates every theorem, and states the ones still
  to prove.

## Next steps

Done: memories (`Mem`, `Module.mem`), with per-address state and
forwarding, whole-memory conflicts and one write per port per cycle;
flatten, with its theorems for both semantics; the ORAAT theorem for
flat designs and, through flatten, for module trees; refinement and its
congruence; the compiler of flat modules to circuits (Kôika §6), which
every flattened design is, with its correctness proof (theorem 3), and a
SystemVerilog emitter; the theorem index (`Tuna.Theorems`); the conflict
rules of an extern's ports (a value call after an action call of an
earlier rule aborts, and so does an action call after one of a later
method), compiled; ORAAT with externs, for flat designs and through
flatten for trees, for oracles with `Oracle.CallDrivenOn`; externs
sampling the resets of a tick's clock after their calls, compiled and
emitted, so that ORAAT with externs holds whatever their resets do;
relational specifications and the congruence with relational children
(`Body.denotRel`, `Body.denotRel_refines`).

In rough order: linear-time evaluation of circuits (named wires
per schedule item, see *Cost*); a Cuttlesim-style simulator
backend; a parser for the concrete syntax, so the driver can read designs
from files (memories will need their initial contents written down, or
read from a file); a clocked wire primitive if needed; the front end.
