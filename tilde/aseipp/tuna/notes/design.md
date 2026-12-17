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
(the argument of each action method called this cycle), one log per
child at a node. Unlike the state it does not depend on the oracle.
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

On an extern: a value call is the oracle's value method on the
beginning-of-cycle state; an action call aborts (`externActionTwice`) if
that method was already called in the cycle (`L ⊎ ℓ`), must be enabled
on the beginning-of-cycle state, as in the kernel, and is recorded in
`ℓ`. On a node child: run the child's method body against the child's
`(R j, L j, ℓ j)` with fresh α and β; a value method's body may not make
an action call (`valueMethodWrites`). A register's or a memory's
failures name it; an extern's or a node's are wrapped in `inMethod inst
meth`, so diagnostics match the kernel's. `abort`, `let_`, `seq`, `ite`,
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

**Commit** (`Module.commit`). After the schedule, for every register on
clock `c`: if its reset is asserted in this tick, `init`; otherwise
`wr1`, else `wr0`, else the old value. Registers on other clocks are
unchanged. A memory on `c` applies `wr0`, then `wr1` (`MemLog.apply`):
both take effect at different addresses, and `wr1` wins at the same one;
a memory samples no reset, and one on another clock is unchanged
(`commitMem_empty`: an empty log changes nothing). An extern applies its
recorded action calls in method order,
each to the state the previous one left (skipping a call that fails
there), then the oracle's `tick c`, at every tick of every clock: the
oracle decides what a clock means to it. Externs do not sample resets at
ticks.

`Design.tick mode O D c env s (resets := none asserted)` is the schedule
from an empty log, then the commit; it returns the new state and a
`TickResult` (the cycle's log, `TickOut`, `Fired`). `Design.formatLog`
prints a log one line per register, memory or extern touched (`q.valid:
rd0, wr0 := 0x0#1`, `rf: rd1, wr0[0x0#2] := 0x2a#8`), the simulator's
view of a cycle.

**Resets.** A `ResetDecl` is synchronous or asynchronous. Both are
sampled at a tick of the reset's clock. An asynchronous reset is also an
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

## Theorems we intend to prove (not in this step)

1. **ORAAT**: for a flat module, `tick` with a schedule `s` reaches a
   state that some sequence of single kernel rule steps, drawn from `s`,
   also reaches (Kôika Theorem 1). Then for module trees.
2. **Flatten**: `flatten : Module I → Module I` inlines methods, lifts
   child rules and schedules, prefixes register names, and gives every
   former sub-instance a 0-bit *token* register that each of its action
   methods writes, so the α restriction survives as a double write.
   `cycle (flatten M) = cycle M` and `denot (flatten M) = denot M`.
   This is sound only because β is static.
3. **Compiler**: the circuit the RTL backend emits for a flat module
   computes `tick` (Kôika §6).
4. **Refinement**: `Denot` refinement is a congruence for `node`
   (Fjfj Theorem 6.2), and a relational `Spec I` for axiomatic modules.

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
  program (`list`, `print`, `check`, `run`, `fire`) is `Driver.exec`, a
  pure function from arguments to output and exit code, tested with
  `#guard`s; the `cli-*` targets run the binary itself.

## Next steps

Done: memories (`Mem`, `Module.mem`), with per-address state and
forwarding, whole-memory conflicts and one write per port per cycle.

In rough order: flatten with its theorem; the ORAAT theorem for flat
modules; a relational `Spec` and the refinement congruence; the RTL
backend (Kôika §6, per flat module, memories as arrays) and its proof; a
Cuttlesim-style simulator backend; a parser for the concrete syntax, so
the driver can read designs from files (memories will need their initial
contents written down, or read from a file); a clocked wire primitive if
needed; the front end.
