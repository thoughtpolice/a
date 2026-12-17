-- SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
-- SPDX-License-Identifier: Apache-2.0

module

public import Tuna.IR.Syntax

/-!
# Denotations and states

What the semantics of later files share: the modes they run in, why a rule
or a method call fails, the meaning of an instance as a state machine
(`Denot`, Fjfj's ⟦·⟧), the meanings of a register, of a memory and of a
reset's level, the oracle that gives externs their meaning, and the state
types of a module tree and a design.

The kernel (`Tuna.Semantics.Kernel`) builds a `Denot` for every module
from these; the cycle semantics (`Tuna.Semantics.Cycle`) reuses
`Module.State`, `Module.init`, `Module.reset` and `Design.State`, so both
semantics talk about the same states, and reset them alike: a reset
reaches the registers that name it and the externs that list it among
their reset ports (`Module.reset`), and they set the levels of resets
alike (`Design.level`, `Module.level`). Resets, ticks and levels walk the
tree by a predicate over the names of the ports of the module they reach,
which a node composes with each child's binding (`Body.binds`), so that it
reaches each child in its own names and each leaf in its parent's. See
"Semantics 1: the kernel" in `notes/design.md`.
-/

@[expose] public section

namespace Tuna

/-! ## Modes and failures -/

/-- Which variant of the semantics to run. The default is `fjfj`. Both
semantics run both modes, and the modes differ only in the β check.

- `fjfj`: Fjfj's semantics with one change: repeated calls of one value
  method of one instance in one invocation are recorded but allowed, since
  such a call has no effect and enforcing it dynamically would make
  `flatten` unsound. Well-formedness rejects them statically instead,
  except for a method without an argument, such as a register's read,
  which may be called twice (`Problems.valueCallCounts`).
- `strict`: Fjfj's paper semantics, in which a repeated value call aborts
  as a repeated action call does, so a well-formed design that reads a
  register twice in one rule behaves differently in the two modes. The
  backends, the flattening theorems and the optimizations are `fjfj`'s. -/
inductive Mode where
  | fjfj
  | strict
  deriving DecidableEq, Repr, Inhabited

/-- Why a rule or a method call failed. Every failure discards all the
effects of the rule or method it happened in; the names are there only to
say what happened, in the scope where it happened. -/
inductive Failure where
  /-- The program said `abort`. -/
  | abort
  /-- A second action call on the instance `inst` in one invocation of a
  rule or method (Fjfj's restriction: the α check). -/
  | repeatedActionCall (inst : String)
  /-- A second call of value method `meth` of instance `inst` in one
  invocation (the β check), in `Mode.strict` only. -/
  | repeatedValueCall (inst meth : String)
  /-- The body of value method `meth` made an action call on its
  sub-instance `inst`; a value method may not change state. -/
  | valueMethodWrites (inst meth : String)
  /-- Method `meth` of instance `inst` failed with `why`. Failures nest as
  calls do, so the outermost one names the caller's instance. -/
  | inMethod (inst meth : String) (why : Failure)
  /-- An event of a run named a rule the design does not have. -/
  | noSuchRule (name : String)
  /-- A port-0 read of the register or memory `reg` after a rule earlier
  in the cycle wrote it, through either port (Kôika's Read0). A memory
  counts as written whatever the addresses: it is the unit of conflicts,
  as a register is. -/
  | read0AfterWrite (reg : String)
  /-- A port-1 read of the register or memory `reg` after a rule earlier
  in the cycle wrote it through port 1 (Kôika's Read1). -/
  | read1AfterWrite1 (reg : String)
  /-- A port-0 write of the register or memory `reg` after a write through
  either port or a port-1 read, earlier in the cycle or in the same rule
  (Kôika's Write0). -/
  | write0Conflict (reg : String)
  /-- A port-1 write of the register or memory `reg` after another port-1
  write, earlier in the cycle or in the same rule (Kôika's Write1). -/
  | write1Conflict (reg : String)
  /-- A second call of action method `meth` of the extern `inst` in one
  cycle, earlier in the cycle or in the same rule. -/
  | externActionTwice (inst meth : String)
  /-- A call of value method `meth` of the extern `inst` after a rule
  earlier in the cycle called one of its action methods. An extern's value
  methods come before its action methods in a cycle, as a register's
  port-0 read comes before its writes (Kôika's Read0). -/
  | externValueAfterAction (inst meth : String)
  /-- A call of action method `meth` of the extern `inst` after a call of
  its action method `later`, which the interface declares after `meth`,
  earlier in the cycle or in the same rule. A cycle applies an extern's
  action calls in the order of its interface, so they must be made in that
  order, as a register's port-0 write must come before its port-1 write
  (Kôika's Write0). -/
  | externActionOrder (inst meth later : String)
  deriving DecidableEq, Repr

/-! ## Results that agree up to failures

What the theorems about `flatten`, the compiler and the optimizations
compare: a failure's reason may differ between a module and what it is
turned into (for `flatten`, a second action call on a former child is a
second call on its token, and a failure inside an inlined method is not
wrapped in `Failure.inMethod`). -/

/-- Two results agree up to failures: both failed, for whatever reasons, or
both succeeded with results related by `r`. -/
def Agree {ε A B : Type} (r : A → B → Prop) : Except ε A → Except ε B → Prop
  | .ok a, .ok b => r a b
  | .error _, .error _ => True
  | _, _ => False

/-! ## Denotations -/

/-- The meaning of an instance offering the interface `I`, as a state
machine (Fjfj's ⟦M⟧): a state type, an initial state, rules that change
the state, and the interface's methods as functions on the state. A rule
or method either succeeds or fails with a `Failure`, in which case nothing
it did takes effect. Registers, externs and module bodies all have one, so
code using an instance depends only on its meaning, never on its syntax. -/
structure Denot (I : Interface) where
  /-- What the instance remembers between rules. -/
  State : Type
  /-- The state at the start of simulation. -/
  init : State
  /-- The instance's own rules, and those of everything inside it, by name.
  Each is one atomic transition. -/
  rules : List (String × (State → Except Failure State))
  /-- Value method `m` on a state and an argument: a result, or a failure.
  It changes nothing. -/
  value : (m : Fin I.values.length) → State → I.values[m].arg.denote →
    Except Failure I.values[m].ret.denote
  /-- Action method `m` on a state and an argument: the state after it, or
  a failure. -/
  action : (m : Fin I.actions.length) → State → I.actions[m].arg.denote → Except Failure State
  /-- The effect of asserting the resets whose names satisfy the given
  predicate, the names of the instance's reset ports (or, at a leaf, of
  its parent's, which the leaf names): registers with one of those resets
  go back to their initial values. An extern's is the oracle's business. A
  design presents a reset to an extern only if it is one of the extern's
  reset ports (`Module.reset`): at every tick of the reset's clock in which
  it is asserted (`Module.commitExtern`), and at once for an asynchronous
  reset (`Design.asyncReset`). -/
  reset : (String → Bool) → State → State
  /-- The effect of the end of a cycle of the clocks whose names satisfy
  the given predicate on the state an extern keeps itself. The kernel has
  no cycles and never uses it; for a register or a module body it is the
  identity at registers and, at bodies, each child's through its binding
  (`Body.binds`), since the cycle semantics commits registers itself. -/
  tick : (String → Bool) → State → State
  /-- Prints a state. -/
  format : State → Std.Format
  /-- The effect of setting the levels of the resets whose names satisfy
  the given predicate to the given value: the levels of those resets,
  leaves of their own (`Module.rst`), take it, and nothing else sees it, so
  it is the identity unless said otherwise, and at bodies each child's
  through its binding (`Body.binds`). A tick
  sets the levels of its clock's resets before its schedule, and an
  asynchronous reset raises its own (`Design.tick`, `Design.asyncReset`). -/
  level : (String → Bool) → Bool → State → State := fun _ _ s => s

/-- A `Denot` whose state type is fixed in advance: every field of a
`Denot` but `State`, which is the parameter `σ`. A recursion that has to
produce the denotation of a module at a state type it already knows (the
kernel's `Module.denotOn`) produces one of these, so the state type of the
result is the known one by definition. -/
structure Denot.On (I : Interface) (σ : Type) where
  init : σ
  rules : List (String × (σ → Except Failure σ))
  value : (m : Fin I.values.length) → σ → I.values[m].arg.denote →
    Except Failure I.values[m].ret.denote
  action : (m : Fin I.actions.length) → σ → I.actions[m].arg.denote → Except Failure σ
  reset : (String → Bool) → σ → σ
  tick : (String → Bool) → σ → σ
  format : σ → Std.Format
  level : (String → Bool) → Bool → σ → σ := fun _ _ s => s

namespace Denot

variable {I : Interface}

/-- A denotation, its state type moved to the parameter. -/
def toOn (d : Denot I) : Denot.On I d.State where
  init := d.init
  rules := d.rules
  value := d.value
  action := d.action
  reset := d.reset
  tick := d.tick
  format := d.format
  level := d.level

/-- A denotation at a fixed state type, as a `Denot` with that state type. -/
def On.toDenot {σ : Type} (d : Denot.On I σ) : Denot I where
  State := σ
  init := d.init
  rules := d.rules
  value := d.value
  action := d.action
  reset := d.reset
  tick := d.tick
  format := d.format
  level := d.level

/-- The denotation of an instance none of whose methods ever succeeds: no
state worth the name (`Unit`), no rules, and every method call fails with
`.abort`. It is what an extern means when nothing says otherwise. -/
def stuck (I : Interface) : Denot I where
  State := Unit
  init := ()
  rules := []
  value _ _ _ := .error .abort
  action _ _ _ := .error .abort
  reset _ s := s
  tick _ s := s
  format _ := "()"

/-- The denotation of a stateless combinational function `f`, such as the
externs of the pipeline example: one value method that always succeeds
with `f` of its argument, and nothing else. -/
def ofFunction {sig : ValueSig} (f : sig.arg.denote → sig.ret.denote) :
    Denot ⟨[sig.clock], [], [sig], []⟩ where
  State := Unit
  init := ()
  rules := []
  value
    | ⟨0, _⟩, _, a => .ok (f a)
    | ⟨_ + 1, h⟩, _, _ => absurd h (by simp)
  action m := m.elim0
  reset _ s := s
  tick _ s := s
  format _ := "()"

/-- The instance with meaning `d` changes its state between resets only
through its action calls, and a call of an earlier action method never
makes it refuse a call of a later one. It is what one rule at a time with
externs (`Design.oraat_externs`) needs of an extern beyond the cycle
semantics' conflict rules (`Module.externInvoker`), which order a cycle's
calls of an extern as its interface does: value calls first, then the
action calls in method order. Its resets may do anything: a tick applies
the asserted resets to every extern that lists one of them after its
calls (`Module.commitExtern`), as the kernel's reset step after the rules
does. -/
structure CallDriven (d : Denot I) : Prop where
  /-- The end of a cycle changes nothing, at every clock: a kernel run has
  no cycles, so it has no step that such a change could stand for. -/
  tick : ∀ (cs : String → Bool) (s : d.State), d.tick cs s = s
  /-- Ordered readiness: a call of action method `m` that the instance
  accepts on a state, it still accepts after a successful call of an
  action method `m'` declared before `m` on that state. A tick checks
  every call against the state the cycle started in and applies the
  cycle's calls at its end in method order, skipping one that fails
  there; the kernel makes each call on the state the earlier rules left,
  and a call that fails aborts its rule. -/
  ready : ∀ (m' m : Fin I.actions.length), m' < m → ∀ (s s' : d.State)
    (a' : I.actions[m'].arg.denote) (a : I.actions[m].arg.denote),
    d.action m' s a' = .ok s' → (∃ t, d.action m s a = .ok t) → ∃ t, d.action m s' a = .ok t

end Denot

/-! ## Registers -/

/-- A register's meaning: its state is its value. `rd0` and `rd1` return
it and `wr0` and `wr1` replace it, so in the kernel, where a rule's reads
see the state the rule started in and its writes are applied when it
ends, the two ports differ only in the cycle semantics. A reset puts
`init` back if the register's reset is among those asserted. A register
has no rules, and
its value at the end of a cycle is the cycle semantics' business, so
`tick` changes nothing. -/
def Reg.denot (r : Reg) : Denot r.iface where
  State := r.ty.denote
  init := r.init
  rules := []
  value
    | ⟨0, _⟩, s, _ => .ok s
    | ⟨1, _⟩, s, _ => .ok s
    | ⟨_ + 2, h⟩, _, _ => absurd h (by simp [Reg.iface])
  action
    | ⟨0, _⟩, _, v => .ok v
    | ⟨1, _⟩, _, v => .ok v
    | ⟨_ + 2, h⟩, _, _ => absurd h (by simp [Reg.iface])
  reset rs s :=
    match r.reset with
    | some x => if rs x then r.init else s
    | none => s
  tick _ s := s
  format s := repr s

/-! ## Reset levels -/

/-- The meaning of the level of the reset `name` on `clock` (`Module.rst`):
its state is the level, `false` at first; `asserted` returns it; it has no
action methods and no rules. Setting the levels of resets among which is
`name` replaces it, of others changes nothing; a reset does not
change it, since what asserts a reset sets its level first
(`Design.tick`, `Design.asyncReset`), and the end of a cycle does not
either. -/
def ResetLevel.denot (name clock : String) : Denot (Interface.resetLevel clock) where
  State := Bool
  init := false
  rules := []
  value
    | ⟨0, _⟩, s, _ => .ok (BitVec.ofBool s)
    | ⟨_ + 1, h⟩, _, _ => absurd h (by simp [Interface.resetLevel])
  action m := absurd m.isLt (by simp [Interface.resetLevel])
  reset _ s := s
  tick _ s := s
  format s := repr s
  level rs b s := if rs name then b else s

/-! ## Memories -/

/-- The contents of the memory `m`: an entry for every address. -/
abbrev Mem.Contents (m : Mem) : Type := BitVec m.addr → BitVec m.data

/-- The contents `s` with the entry at `a` replaced by `d`. -/
def Mem.update {m : Mem} (s : m.Contents) (a : BitVec m.addr) (d : BitVec m.data) :
    m.Contents :=
  fun a' => if a' = a then d else s a'

/-- The contents `s` after the write whose argument is `v`, the address
above the data (`Mem.splitWrite`). -/
def Mem.write {m : Mem} (s : m.Contents) (v : BitVec (m.addr + m.data)) : m.Contents :=
  Mem.update s (m.splitWrite v).1 (m.splitWrite v).2

/-- A memory's meaning: its state is its contents. `rd0` and `rd1` return
the entry at their address; `wr0` and `wr1` replace the entry at the
address of their argument (`Mem.write`). As for a register, the ports
differ only in the cycle semantics. A memory has no reset and no rules,
and its contents at the end of a cycle are the cycle semantics' business,
so `reset` and `tick` change nothing. -/
def Mem.denot (m : Mem) : Denot m.iface where
  State := m.Contents
  init := m.init
  rules := []
  value
    | ⟨0, _⟩, s, a => .ok (s a)
    | ⟨1, _⟩, s, a => .ok (s a)
    | ⟨_ + 2, h⟩, _, _ => absurd h (by simp [Mem.iface])
  action
    | ⟨0, _⟩, s, v => .ok (Mem.write s v)
    | ⟨1, _⟩, s, v => .ok (Mem.write s v)
    | ⟨_ + 2, h⟩, _, _ => absurd h (by simp [Mem.iface])
  reset _ s := s
  tick _ s := s
  format s := Mem.formatEntries s

/-! ## Oracles -/

/-- The meaning of every extern, by its name, its interface and the
arguments of the instance (`Module.extern`), so that the meaning of an
instance of a RAM can depend on its initial contents. An extern is an
instance whose behaviour the design does not define: a combinational
function, a vendor RAM, a synchronizer, or a specification. The semantics
take an oracle as a parameter. -/
structure Oracle where
  denot : (name : String) → (I : Interface) → (args : ExternArgs) → Denot I

namespace Oracle

/-- The oracle under which every extern is `Denot.stuck`: a call to any
extern fails with `.abort`. Enough for designs without externs. -/
def empty : Oracle := ⟨fun _ I _ => Denot.stuck I⟩

/-- The oracle given by a table from extern names to denotations. A
denotation applies to an extern of that name if its interface is the
extern's, whatever the instance's arguments, which the table's externs do
not read (`tuna check` reports arguments given to one, `Externs.unbound`);
an extern the table does not cover is `Denot.stuck`. The first matching
entry wins. -/
def ofList (table : List (String × (Σ I : Interface, Denot I))) : Oracle :=
  ⟨fun name I _ => find name I table⟩
where
  /-- The first entry for `name` at interface `I`, cast to `Denot I`. -/
  find (name : String) (I : Interface) : List (String × (Σ I : Interface, Denot I)) → Denot I
    | [] => Denot.stuck I
    | (n, ⟨J, d⟩) :: rest => if h : n = name ∧ J = I then h.2 ▸ d else find name I rest

/-- Every extern of the design `D` (`Design.externs`) changes its state
between resets only through its action calls under the oracle
(`Denot.CallDriven`): what one rule at a time with externs needs of the
oracle (`Design.oraat_externs`). -/
def CallDrivenOn (O : Oracle) (D : Design) : Prop :=
  ∀ (p : List String) (name : String) (I : Interface) (args : ExternArgs),
    (p, name, I, args) ∈ D.externs → (O.denot name I args).CallDriven

end Oracle

/-! ## States of module trees -/

/-- The state `s` of an extern with meaning `d` and interface `I` after the
resets whose names satisfy `rs` are asserted: the oracle's `reset` of each
of its reset ports that is one of them, alone, in port order. A reset
reaches an extern only through its reset ports (`Interface.resets`), which
an extern lists explicitly, and the extern sees each as the C++ simulator
presents it, one at a time; every other reset leaves it as it is. -/
def Denot.resetPorts {I : Interface} (d : Denot I) (rs : String → Bool) (s : d.State) :
    d.State :=
  I.resets.foldl (fun s r => if rs r.name then d.reset (· == r.name) s else s) s


/-- Prints named fields as a record, `{ a := x, b := y }`, or `{}` when
there are none. States of module bodies print this way. A record longer
than the line fills each line with as many fields as fit, so a design with
many registers takes a few lines rather than one per register. -/
def formatRecord (fields : List (String × Std.Format)) : Std.Format :=
  match fields with
  | [] => "{}"
  | _ =>
    Std.Format.bracketFill "{ "
      (Std.Format.joinSep (fields.map fun (n, f) => Std.Format.text (n ++ " := ") ++ f)
        ("," ++ Std.Format.line))
      " }"

/-- The dependent function `f` with its value at `j` replaced by `v`. It is
how a step of one sub-instance becomes a step of the product state, and how
the kernel records an action call. -/
def updateAt {n : Nat} {β : Fin n → Sort _} (f : (k : Fin n) → β k) (j : Fin n) (v : β j) :
    (k : Fin n) → β k :=
  fun k => if h : k = j then h ▸ v else f k

/-- The resets asserted at a node whose body is `body`, over its reset
namespace: `p` at its reset ports, and `ds` at its derived resets
(`Body.derived`), which only the node itself asserts. A predicate given to
a node from above never asserts one of its derived resets, whatever the
binding that took it there would make of the name: a derived reset is not
a port, and nothing outside the module names it. -/
def Body.resetPred {S : Scope} (body : Body S) (p ds : String → Bool) : String → Bool :=
  fun x => if body.isDerived x then ds x else p x

/-- The levels set at a node whose body is `body`, over its reset
namespace: `lv` at its reset ports, and `dv` at its derived resets, as
`resetPred` takes the resets asserted. -/
def Body.levelPred {S : Scope} (body : Body S) (lv : String → Option Bool) (dv : String → Bool) :
    String → Option Bool :=
  fun x => if body.isDerived x then some (dv x) else lv x

namespace Module

/-- The state of a module tree under the oracle `O`: a register's value, a
memory's contents, an extern's state as the oracle has it, and at a node
one state per child. It does not depend on the mode, and the kernel's
denotation of `M` has exactly this state type. -/
def State (O : Oracle) : {I : Interface} → Module I → Type
  | _, reg r => r.ty.denote
  | _, mem m => m.Contents
  | _, extern name I args => (O.denot name I args).State
  | _, rst _ _ => Bool
  | _, @node S _ children => (j : Fin S.length) → (children j).State O

/-- The state a module tree starts simulation in: every register and every
memory at its `init`, every extern at the oracle's initial state, every
reset's level `false`. -/
def init (O : Oracle) : {I : Interface} → (M : Module I) → M.State O
  | _, reg r => r.init
  | _, mem m => m.init
  | _, extern name I args => (O.denot name I args).init
  | _, rst _ _ => false
  | _, node _ children => fun j => (children j).init O

/-- The effect of asserting the resets whose names satisfy `rs` on a
module tree, the names being those of the tree's ports, and the derived
resets whose names satisfy `ds`, named by their paths from the tree's root
joined with dots (`q.srst`, as a flattening names them): at a node, its
derived reset `d` is asserted if `ds` says so of `d` and its ports as `rs`
says (`Body.resetPred`), and each child is given that through its binding,
`resetPred rs ds ∘ (binds j).reset`, so that a child's reset port is
asserted when the reset of its parent it is connected to is, and `ds`
under the child's name; every register whose reset is one of them goes
back to `init`; every extern does what the oracle's `reset` of each of its
reset ports that is one of them says (`Denot.resetPorts`), and is untouched
by every other reset, since a reset reaches only the externs it is
connected to (`Interface.resets`); nothing else changes: memories have no
reset, and a reset's level is set by what asserts it, not by the reset
(`level`). A derived reset is asserted only by name here: what its
condition says is the cycle semantics' (`Module.commit`, `Module.settle`),
and a kernel event says which are asserted (`Design.Event.reset`). -/
def reset (O : Oracle) :
    {I : Interface} → (M : Module I) → (rs ds : String → Bool) → M.State O → M.State O
  | _, reg r, rs, _, s => r.denot.reset rs s
  | _, mem m, rs, _, s => m.denot.reset rs s
  | _, extern name I args, rs, _, s => (O.denot name I args).resetPorts rs s
  | _, rst _ _, _, _, s => s
  | _, @node S body children, rs, ds, s =>
    fun j => (children j).reset O (fun x => body.resetPred rs ds ((body.binds j).reset x))
      (fun y => ds (S[j].1 ++ "." ++ y)) (s j)

/-- Sets the levels of the resets whose names satisfy `rs` to `b` in a
module tree, the names being those of the tree's ports, given to each
child of a node through its binding as `reset` does: every reset level of
one of them (`rst`) takes `b`, and nothing else changes; an extern does not
see levels. A level is of a reset port: a node's derived resets are not
among those `rs` names (`Body.resetPred`), and the level of a child's port
bound to one is set by what the derived reset's condition says
(`Module.settle`). -/
def level (O : Oracle) :
    {I : Interface} → (M : Module I) → (String → Bool) → Bool → M.State O → M.State O
  | _, reg _, _, _, s => s
  | _, mem _, _, _, s => s
  | _, extern _ _ _, _, _, s => s
  | _, rst name clock, rs, b, s => (ResetLevel.denot name clock).level rs b s
  | _, node body children, rs, b, s =>
    fun j => (children j).level O (fun x => body.resetPred rs (fun _ => false)
      ((body.binds j).reset x)) b (s j)

/-- Prints a state of a module tree as nested records named by instance,
`{ r := 0x1#8, q := { valid := 0x0#1, data := 0x0#8 } }`, a memory as its
first entries, `[0x00#8, 0x03#8]`. -/
def format (O : Oracle) : {I : Interface} → (M : Module I) → M.State O → Std.Format
  | _, reg r, s => r.denot.format s
  | _, mem m, s => m.denot.format s
  | _, extern name I args, s => (O.denot name I args).format s
  | _, rst name clock, s => (ResetLevel.denot name clock).format s
  | _, @node S _ children, s =>
    formatRecord ((List.finRange S.length).map fun j => (S[j].1, (children j).format O (s j)))

end Module

/-! ## States of designs -/

namespace Design

/-- The state of a design: its top module's. -/
def State (O : Oracle) (D : Design) : Type := D.top.State O

/-- The state a design starts simulation in. -/
def init (O : Oracle) (D : Design) : D.State O := D.top.init O

/-- Whether the reset port `rs` of the design is asynchronous: whether
`rs` also takes effect between ticks (`Design.asyncReset`). -/
def isAsync (D : Design) (rs : String) : Bool :=
  D.resets.any fun d => d.name == rs && d.kind == .async

/-- The resets a tick of the clock `c` asserting `resets` samples, by
name: the design's reset ports on `c` for which `resets` holds, in port
order. Only a port can be asserted, and a tick samples the resets of its
own clock: a reset of another clock is sampled at the ticks of that
clock. -/
def sampledResets (D : Design) (c : String) (resets : String → Bool) : List String :=
  (D.resets.filter fun d => d.clock == c && resets d.name).map (·.name)

/-- Whether `x` is one of the resets a tick of `c` asserting `resets`
samples (`sampledResets`): the predicate the tick's commit presents to the
tree (`Design.tickCore`). -/
def sampledPred (D : Design) (c : String) (resets : String → Bool) (x : String) : Bool :=
  (D.sampledResets c resets).contains x

/-- Asserts the reset ports whose names satisfy `rs` and the derived
resets whose names, their paths joined with dots, satisfy `ds`, none by
default (`Module.reset`): the registers with one of them, and the externs
connected to one of them. A reset cannot fail. -/
def reset (O : Oracle) (D : Design) (rs : String → Bool) (s : D.State O)
    (ds : String → Bool := fun _ => false) : D.State O :=
  D.top.reset O rs ds s

/-- Sets the level of the reset `rs` to `b` (`Module.level`): every reset
level of that name in the design takes it. -/
def level (O : Oracle) (D : Design) (rs : String) (b : Bool) (s : D.State O) : D.State O :=
  D.top.level O (· == rs) b s

/-- Sets the levels `ls`, (reset, level), in order (`level`). -/
def setLevels (O : Oracle) (D : Design) (ls : List (String × Bool)) (s : D.State O) :
    D.State O :=
  ls.foldl (fun s l => D.level O l.1 l.2 s) s

/-- The levels a tick of the clock `c` asserting the resets `resets` sets
before its schedule, as (reset, level), in port order: a synchronous
reset port on `c` is asserted in the tick exactly when the tick asserts
it, and an asynchronous one on `c` that the tick does
not assert is released. An asynchronous reset the tick asserts keeps its
level: it takes effect at the tick's edge, after the schedule
(`raisedLevels`), and until then the state the schedule reads is the one it
would already have reset; if it was asserted before, by an asynchronous
reset or the tick before, it still is. The resets of other clocks keep
theirs. -/
def sampledLevels (D : Design) (c : String) (resets : String → Bool) : List (String × Bool) :=
  D.resets.filterMap fun (d : ResetPort) =>
    if d.clock = c then
      match d.kind with
      | .sync => some (d.name, resets d.name)
      | .async => if resets d.name then none else some (d.name, false)
    else none

/-- The levels a tick of the clock `c` asserting the resets `resets` raises
at its commit: those of the asynchronous reset ports on `c` that it
asserts, in port order, which are asserted from the tick's edge on,
as after an asynchronous reset between ticks (`Design.asyncReset`), until
the next tick of `c` sets them (`sampledLevels`). -/
def raisedLevels (D : Design) (c : String) (resets : String → Bool) : List (String × Bool) :=
  (D.resets.filter fun d => d.clock == c && d.kind == .async && resets d.name).map
    (·.name, true)

/-- Prints a state of the design as nested records named by instance. -/
def formatState (O : Oracle) (D : Design) (s : D.State O) : Std.Format := D.top.format O s

end Design

end Tuna
