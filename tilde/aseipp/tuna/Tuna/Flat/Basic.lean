-- SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
-- SPDX-License-Identifier: Apache-2.0

module

public import Tuna.Semantics.Force

/-!
# Flat modules

A *flat* module is a node whose children are all leaves: registers,
memories, externs, reset levels, and nodes without children or rules, such as the
tokens that `Module.flatten` leaves in place of former sub-instances. It
is what the circuit compiler (`Tuna.Circuit.Compile`, Kôika §6) takes: one body
of rules and methods over a scope of primitive instances, so that every
method call in the body is a call of a leaf, and the cycle's log is one
leaf log per instance. A design whose top module is flat compiles as it
is, and every design compiles after `Design.flatten`.

`FlatModule I` is indexed by its interface, as `Module` is, so
`FlatModule.toModule` needs no cast and `Module.toFlat?` recovers the
flat module of a module that is one (`Module.toFlat?_toModule`). The
semantics are those of `toModule`: `FlatModule.State`, `Log` and `tick`
are thin wrappers over the `Module` versions.

A leaf's methods as seen at the beginning of a cycle (`Leaf.value`,
`Leaf.ready`) are what a circuit reads of the state: a register's value, a
memory's entry, an extern's oracle, a reset's level. A childless node has no state, and
the compiler compiles the bodies of its methods in place of a call.
-/

@[expose] public section

namespace Tuna

/-! ## Leaves -/

/-- A leaf of a module tree, a module without sub-instances: a register, a
memory, an extern called `name` with interface `I`, the level of a reset,
or a node without children and without rules (`childless`). Indexed by
the interface, as
`Module` is, so that a scope's interfaces type the leaves of a flat
module.

A childless node is what `Module.flatten` leaves of a former
sub-instance besides its leaves: its token (`Module.token`), whose action
methods do nothing and whose calls keep Fjfj's one action call per
instance. Its methods can compute from their argument and abort, and
nothing else: it has no state, its log records nothing, and a call of one
of its methods is its body, compiled in place. It has no rules, so that
its schedule, whatever it is, does nothing below the top. -/
inductive Leaf : Interface → Type
  | reg (r : Reg) : Leaf r.iface
  | mem (m : Mem) : Leaf m.iface
  | extern (name : String) (I : Interface) (args : ExternArgs) : Leaf I
  | rst (name clock : String) : Leaf (Interface.resetLevel clock)
  | childless (body : Body []) (h : body.rules = []) : Leaf body.iface

namespace Leaf

/-- What a leaf is, without the interface that indexes it: what the
backends look at to print a leaf. -/
inductive Kind where
  | reg (r : Reg)
  | mem (m : Mem)
  | extern (name : String) (I : Interface) (args : ExternArgs)
  | rst (name clock : String)
  | childless

instance : Inhabited Kind := ⟨.childless⟩

/-- What the leaf is (`Kind`). -/
def kind : {I : Interface} → Leaf I → Kind
  | _, reg r => .reg r
  | _, mem m => .mem m
  | _, extern name I args => .extern name I args
  | _, rst name clock => .rst name clock
  | _, childless _ _ => .childless

/-- What a leaf is as the module its ports are connected to by `σ` sees
it (`Body.binds`): a register, a memory and an extern with their ports
renamed through `σ` (`Reg.through`, `Mem.through`, `Interface.through`),
and a reset level of the reset and on the clock `σ` connects its own to.
The backends name a flat module's leaves by it, the ports of the module
they are leaves of. -/
def Kind.through (σ : Binding) : Kind → Kind
  | .reg r => .reg (r.through σ)
  | .mem m => .mem (m.through σ)
  | .extern name I args => .extern name (I.through σ) args
  | .rst name clock => .rst (σ.reset name) (σ.clock clock)
  | .childless => .childless

/-- The leaf as a module. -/
def toModule : {I : Interface} → Leaf I → Module I
  | _, reg r => .reg r
  | _, mem m => .mem m
  | _, extern name I args => .extern name I args
  | _, rst name clock => .rst name clock
  | _, childless body _ => .node body fun j => j.elim0

/-- The state of the leaf under the oracle `O`: its module's, so a value,
the contents of a memory, or the oracle's state of an extern. -/
abbrev State (O : Oracle) {I : Interface} (l : Leaf I) : Type := l.toModule.State O

/-- The leaf's log in the cycle semantics: its module's. -/
abbrev Log {I : Interface} (l : Leaf I) : Type := l.toModule.Log

/-- Value method `m` of the leaf on its beginning-of-cycle state `R` and
the argument `a`, what a circuit reads of a leaf (`Circuit.leafValue`): a
register's value through either port, a memory's entry at `a` through
either port, and an extern's value method as the oracle says, or `0` if
the oracle's method fails (the compiler's correctness assumes that it does
not), and a reset's level. A childless node's is `0`: the compiler never
reads it, since it compiles a call of such a node's method as the method's
body. -/
def value (O : Oracle) : {I : Interface} → (l : Leaf I) → l.State O →
    (m : Fin I.values.length) → I.values[m].arg.denote → I.values[m].ret.denote
  | _, reg _, R, ⟨0, _⟩, _ => R
  | _, reg _, R, ⟨1, _⟩, _ => R
  | _, reg _, _, ⟨_ + 2, h⟩, _ => absurd h (by simp [Reg.iface])
  | _, mem _, R, ⟨0, _⟩, a => R a
  | _, mem _, R, ⟨1, _⟩, a => R a
  | _, mem _, _, ⟨_ + 2, h⟩, _ => absurd h (by simp [Mem.iface])
  | _, extern e I args, R, m, a =>
    match (O.denot e I args).value m R a with
    | .ok v => v
    | .error _ => 0
  | _, rst _ _, R, ⟨0, _⟩, _ => BitVec.ofBool R
  | _, rst _ _, _, ⟨_ + 1, h⟩, _ => absurd h (by simp [Interface.resetLevel])
  | _, childless _ _, _, _, _ => 0

/-- Whether action method `m` of the leaf accepts the argument `a` in the
beginning-of-cycle state `R` (`Circuit.leafReady`): always for a register
or a memory, and for an extern when the oracle's action succeeds, which is
what the cycle semantics asks of an extern's action call. A childless
node's is never read, as for `value`. -/
def ready (O : Oracle) : {I : Interface} → (l : Leaf I) → l.State O →
    (m : Fin I.actions.length) → I.actions[m].arg.denote → Bool
  | _, reg _, _, _, _ => true
  | _, mem _, _, _, _ => true
  | _, extern e I args, R, m, a =>
    match (O.denot e I args).action m R a with
    | .ok _ => true
    | .error _ => false
  | _, rst _ _, _, m, _ => absurd m.isLt (by simp [Interface.resetLevel])
  | _, childless _ _, _, _, _ => true

end Leaf

namespace Module

/-- The leaf a module is, if it is one: a register, a memory, an extern, a
reset level, or a node without children and without rules. -/
def toLeaf? : {I : Interface} → Module I → Option (Leaf I)
  | _, reg r => some (.reg r)
  | _, mem m => some (.mem m)
  | _, extern name I args => some (.extern name I args)
  | _, rst name clock => some (.rst name clock)
  | _, @node [] body _ => if h : body.rules = [] then some (.childless body h) else none
  | _, node _ _ => none

-- Kept here: `Module.toFlat?_toModule` needs it.
/-- `toLeaf?` finds the leaf that is the module. -/
theorem toLeaf?_toModule : {I : Interface} → {M : Module I} → {l : Leaf I} →
    M.toLeaf? = some l → l.toModule = M
  | _, reg _, _, h => by cases h; rfl
  | _, mem _, _, h => by cases h; rfl
  | _, extern _ _ _, _, h => by cases h; rfl
  | _, rst _ _, _, h => by cases h; rfl
  | _, @node [] body children, _, h => by
    simp only [toLeaf?] at h
    split at h
    · cases h
      exact congrArg (node body) (funext fun j => j.elim0)
    · cases h
  | _, @node (_ :: _) _ _, _, h => by cases h

/-- Children that are all leaves: registers, memories, externs, reset
levels and childless nodes without rules, what the top of a flattened design has
(`Module.flatChildren_leafChildren`). What a call of such a child does
within a cycle is known exactly: a read marks itself and leaves the
writes as they were, and what it returns depends on the state and on the
earlier rules' writes only. The static conflict analysis of the
optimizations assumes it (`Tuna.Proofs.Reads`, `Tuna.Proofs.Guard`). -/
def LeafChildren {S : Scope} (cs : (j : Fin S.length) → Module S[j].2) : Prop :=
  ∀ j, (cs j).toLeaf?.isSome = true

end Module

/-- `f`, if `f j` is `some` for every `j`: a dependent function out of a
family of options. -/
def allSome? {n : Nat} {β : Fin n → Type} (f : (j : Fin n) → Option (β j)) :
    Option ((j : Fin n) → β j) :=
  if h : ∀ j, (f j).isSome then some fun j => (f j).get (h j) else none

-- Kept here: `Module.toFlat?_toModule` needs it.
theorem allSome?_eq_some {n : Nat} {β : Fin n → Type} {f : (j : Fin n) → Option (β j)}
    {g : (j : Fin n) → β j} (h : allSome? f = some g) (j : Fin n) : f j = some (g j) := by
  unfold allSome? at h
  split at h
  · cases h; simp
  · cases h

/-! ## Flat modules -/

/-- A module body over a scope of leaves: what the compiler to circuits
takes. Indexed by the body's interface, as `Module.node` is, so that it is
a `Module I` (`toModule`) without a cast. -/
inductive FlatModule : Interface → Type
  | mk {S : Scope} (body : Body S) (leaves : (j : Fin S.length) → Leaf S[j].2) :
      FlatModule body.iface

namespace FlatModule

variable {I : Interface}

/-- The scope of the body: the leaves' names and interfaces. -/
def S : FlatModule I → Scope
  | @mk S _ _ => S

/-- The body, over the scope of leaves. -/
def body : (F : FlatModule I) → Body F.S
  | mk body _ => body

/-- The leaf at each position of the scope. -/
def leaves : (F : FlatModule I) → (j : Fin F.S.length) → Leaf F.S[j].2
  | mk _ leaves => leaves

/-- The flat module as a module tree: a node over its leaves. -/
def toModule : FlatModule I → Module I
  | mk body leaves => .node body fun j => (leaves j).toModule

/-- The state of the flat module: one state per leaf. -/
abbrev State (O : Oracle) (F : FlatModule I) : Type := F.toModule.State O

/-- The log of a cycle of the flat module: one leaf log per leaf. -/
abbrev Log (F : FlatModule I) : Type := F.toModule.Log

/-- One tick of clock `c` of the flat module from the state `R`, with the
environment `env` and the resets `resets` sampled: its schedule from the
empty log, then the commit, as `Design.tick` does for a design's top
module with the resets it samples (`Design.sampledPred`). Returns the
state after the tick, the cycle's log, the environment's results and the
rules that fired and failed. -/
def tick (mode : Mode) (O : Oracle) (F : FlatModule I) (c : String)
    (env : TickEnv I) (R : F.State O) (resets : String → Bool := fun _ => false) :
    F.State O × F.Log × TickOut I × Fired :=
  match F.toModule.runSchedule mode O c (some env) [] R (Module.Log.empty F.toModule) with
  | (L, out, fired) => (F.toModule.commit O (· == c) resets R L, L, out, fired)

end FlatModule

/-- The flat module a module is, if it is a node whose children are all
leaves. -/
def Module.toFlat? : {I : Interface} → Module I → Option (FlatModule I)
  | _, node body children => (allSome? fun j => (children j).toLeaf?).map (FlatModule.mk body)
  | _, reg _ => none
  | _, mem _ => none
  | _, extern _ _ _ => none
  | _, rst _ _ => none

/-- The flat module of a design's top, if it is flat. -/
def Design.toFlat? (D : Design) : Option (FlatModule D.iface) := D.top.toFlat?

/-- Why the backends refuse a design whose top module is not flat
(`Design.toFlat?`). -/
def Design.notFlatMessage : String :=
  "its top module has a sub-module, and only flat modules compile (`--flatten` flattens it)"

end Tuna

/-! ## Lemmas the definitions need

The code of later modules uses these, so they stay in this one.
-/

namespace Tuna

-- Needed by `Design.compile` (Tuna.Circuit.Compile).
/-- `toFlat?` finds the flat module that is the module. -/
theorem Module.toFlat?_toModule : {I : Interface} → {M : Module I} → {F : FlatModule I} →
    M.toFlat? = some F → F.toModule = M
  | _, node body children, F, h => by
    simp only [toFlat?, Option.map_eq_some_iff] at h
    obtain ⟨leaves, hl, rfl⟩ := h
    simp only [FlatModule.toModule]
    congr
    funext j
    exact toLeaf?_toModule (allSome?_eq_some hl j)
  | _, reg _, _, h => by cases h
  | _, mem _, _, h => by cases h
  | _, extern _ _ _, _, h => by cases h
  | _, rst _ _, _, h => by cases h

end Tuna
