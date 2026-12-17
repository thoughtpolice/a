-- SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
-- SPDX-License-Identifier: Apache-2.0

module

public import Tuna.IR.Prims

/-!
# Actions, modules and designs

The syntax of Tuna, as in the sections "Actions" and "Modules" of
`notes/design.md`. Both are intrinsically typed: an `Action S Γ τ` can only
mention the instances of the scope `S` and the variables of the context
`Γ`, and only at their types, so a term that elaborates is well typed and
the interpreters of later steps need no failure case for ill-typed code.
A `Module` is a tree indexed by its interface, so a child always offers
the interface its parent's code was written against.

Instances and methods are referred to by position. The constructors take
`Fin` positions whose bounds are part of the type; the helpers `Action.rd`,
`Action.wr`, `Action.memRd`, `Action.memWr`, `Action.call`, `Action.act`
and `SchedItem.ruleAt` and its siblings take plain numbers and prove the
bounds with `decide`, which works whenever the scope is a concrete list.
-/

@[expose] public section

namespace Tuna

/-! ## Variables -/

/-- The variables in scope at a point of an action, innermost first, with
the name each was bound with. Code refers to a variable by its position
(`Var`); the names are there so that a printer can show the program as it
was written. -/
abbrev Ctx := List (String × Ty)

/-- A variable of type `τ` in the context `Γ`: a de Bruijn index whose type
says what it holds. -/
inductive Var : Ctx → Ty → Type
  /-- The innermost variable. -/
  | here {Γ : Ctx} {x : String} {τ : Ty} : Var ((x, τ) :: Γ) τ
  /-- A variable bound outside the innermost one. -/
  | there {Γ : Ctx} {b : String × Ty} {τ : Ty} (v : Var Γ τ) : Var (b :: Γ) τ

/-- A value for each variable of a context: what `let_` has bound so far
while an action runs. -/
inductive Env : Ctx → Type
  | nil : Env []
  | cons {Γ : Ctx} {b : String × Ty} (v : b.2.denote) (ρ : Env Γ) : Env (b :: Γ)

/-- The value a variable holds. Total: a variable of `Γ` always has a value
in an environment for `Γ`. -/
def Env.lookup : {Γ : Ctx} → {τ : Ty} → Env Γ → Var Γ τ → τ.denote
  | _, _, .cons v _, .here => v
  | _, _, .cons _ ρ, .there x => ρ.lookup x

/-- The position of a variable in its context, its de Bruijn index: with
the context, it determines the variable (`Var.idx_inj`). -/
def Var.idx : {Γ : Ctx} → {τ : Ty} → Var Γ τ → Nat
  | _, _, .here => 0
  | _, _, .there x => x.idx + 1

/-! ## Methods of a scope by number -/

namespace Scope

/-- The argument type of value method `m` of instance `i`, and `unit` when
there is no such method. It needs no proof that the positions are in
range, which is what lets `Action.call` take its argument before the
proofs (`Scope.valueArg_eq`). -/
def valueArg (S : Scope) (i m : Nat) : Ty :=
  match S[i]? with
  | some (_, I) =>
    match I.values[m]? with
    | some sig => sig.arg
    | none => .unit
  | none => .unit

/-- The argument type of action method `m` of instance `i`, and `unit`
when there is no such method; see `valueArg`. -/
def actionArg (S : Scope) (i m : Nat) : Ty :=
  match S[i]? with
  | some (_, I) =>
    match I.actions[m]? with
    | some sig => sig.arg
    | none => .unit
  | none => .unit

/-- The result type of value method `m` of instance `i`, and `unit` when
there is no such method; see `valueArg`. A memory's read returns its entry
type, which is what `Action.memWr` needs to know of a memory's
interface. -/
def valueRet (S : Scope) (i m : Nat) : Ty :=
  match S[i]? with
  | some (_, I) =>
    match I.values[m]? with
    | some sig => sig.ret
    | none => .unit
  | none => .unit

-- Kept here: `Action.call` needs it.
/-- Where the method exists, `valueArg` is its argument type. -/
theorem valueArg_eq {S : Scope} {i m : Nat} (h : i < S.length)
    (hm : m < (S[i]'h).2.values.length) :
    S.valueArg i m = ((S[i]'h).2.values[m]'hm).arg := by
  simp [valueArg, h, hm]

-- Kept here: `Action.act` needs it.
/-- Where the method exists, `actionArg` is its argument type. -/
theorem actionArg_eq {S : Scope} {i m : Nat} (h : i < S.length)
    (hm : m < (S[i]'h).2.actions.length) :
    S.actionArg i m = ((S[i]'h).2.actions[m]'hm).arg := by
  simp [actionArg, h, hm]

end Scope

/-! ## Actions -/

/-- The code of rules and methods: an expression of type `τ` over the
instances of `S` and the variables of `Γ`, which may also call methods and
abort. Evaluation is left to right, arguments before the call.

`S[i]` below indexes the scope with a `Fin`, so the method lists and the
types of `callValue` and `callAction` are those of the instance at `i`. -/
inductive Action (S : Scope) : Ctx → Ty → Type
  /-- A constant. -/
  | const {Γ : Ctx} {τ : Ty} (v : τ.denote) : Action S Γ τ
  /-- The value of a variable bound by an enclosing `let_`, or a method's
  argument. -/
  | var {Γ : Ctx} {τ : Ty} (x : Var Γ τ) : Action S Γ τ
  /-- Stops the rule or method: nothing it did takes effect. It has every
  type, since no value comes out of it. -/
  | abort {Γ : Ctx} {τ : Ty} : Action S Γ τ
  /-- Evaluates `e`, binds the result to `x`, then evaluates `body`. -/
  | let_ {Γ : Ctx} {σ τ : Ty} (x : String) (e : Action S Γ σ)
      (body : Action S ((x, σ) :: Γ) τ) : Action S Γ τ
  /-- Evaluates `a` for its effects, then `b`. -/
  | seq {Γ : Ctx} {τ : Ty} (a : Action S Γ .unit) (b : Action S Γ τ) : Action S Γ τ
  /-- Evaluates `c`, then `t` if it is `1#1` and `e` if it is `0#1`. Only
  the branch taken has effects. -/
  | ite {Γ : Ctx} {τ : Ty} (c : Action S Γ .bool) (t e : Action S Γ τ) : Action S Γ τ
  /-- A unary operator; its operand type fixes the result type. -/
  | unop {Γ : Ctx} {σ τ : Ty} (op : Unop σ τ) (a : Action S Γ σ) : Action S Γ τ
  /-- A binary operator, first operand evaluated first. -/
  | binop {Γ : Ctx} {σ₁ σ₂ τ : Ty} (op : Binop σ₁ σ₂ τ) (a : Action S Γ σ₁)
      (b : Action S Γ σ₂) : Action S Γ τ
  /-- Calls value method `m` of instance `i` on `arg`. A register's `rd0`
  and `rd1` are value calls. -/
  | callValue {Γ : Ctx} (i : Fin S.length) (m : Fin S[i].2.values.length)
      (arg : Action S Γ S[i].2.values[m].arg) : Action S Γ S[i].2.values[m].ret
  /-- Calls action method `m` of instance `i` on `arg`. A register's `wr0`
  and `wr1` are action calls. -/
  | callAction {Γ : Ctx} (i : Fin S.length) (m : Fin S[i].2.actions.length)
      (arg : Action S Γ S[i].2.actions[m].arg) : Action S Γ .unit

namespace Action

variable {S : Scope} {Γ : Ctx}

/-- The action that does nothing. It returns unit's one value, so it is
also the argument of a method that takes none. -/
def skip : Action S Γ .unit := const 0#0

/-- Kôika's `if c then a`: `a` if `c` holds, nothing otherwise. The rule
goes on either way; the concrete syntax's `when c` on a rule is the other
thing, a guard, `ite c body abort`. -/
def ifThen (c : Action S Γ .bool) (a : Action S Γ .unit) : Action S Γ .unit :=
  ite c a skip

/-- Kôika's `r.rd_p`: calls value method `p.toFin` of instance `i`, which
reads the register at `i` through port `p`. The argument is the zero of the
method's argument type, which for a register is unit's one value `0#0`.
The bounds are proved by `decide` when the scope is concrete. -/
def rd (p : Port) (i : Nat) (h : i < S.length := by decide)
    (hm : p.toFin.val < (S[i]'h).2.values.length := by decide) :
    Action S Γ ((S[i]'h).2.values[p.toFin.val]'hm).ret :=
  callValue ⟨i, h⟩ ⟨p.toFin.val, hm⟩ (const 0)

/-- Calls value method `m` of instance `i` on `arg`, the bounds proved by
`decide`. Lean fills an automatic argument only when no explicit argument
follows it, so the proofs come last and the type of `arg` cannot mention
them: it is `Scope.valueArg`, a lookup that needs none, and `arg` is cast
to the type `callValue` wants. On a concrete scope the cast reduces away,
and `call` unfolds to `callValue` by `rfl`. -/
def call (i m : Nat) (arg : Action S Γ (S.valueArg i m)) (h : i < S.length := by decide)
    (hm : m < (S[i]'h).2.values.length := by decide) :
    Action S Γ ((S[i]'h).2.values[m]'hm).ret :=
  callValue ⟨i, h⟩ ⟨m, hm⟩ (cast (congrArg (Action S Γ) (Scope.valueArg_eq h hm)) arg)

/-- Calls action method `m` of instance `i` on `arg`; see `call` for why
the argument's type is `Scope.actionArg`. -/
def act (i m : Nat) (arg : Action S Γ (S.actionArg i m)) (h : i < S.length := by decide)
    (hm : m < (S[i]'h).2.actions.length := by decide) : Action S Γ .unit :=
  callAction ⟨i, h⟩ ⟨m, hm⟩ (cast (congrArg (Action S Γ) (Scope.actionArg_eq h hm)) arg)

/-- Kôika's `r.wr_p(v)`: calls action method `p.toFin` of instance `i`,
which writes `v` to the register at `i` through port `p`. -/
def wr (p : Port) (i : Nat) (v : Action S Γ (S.actionArg i p.toFin.val))
    (h : i < S.length := by decide)
    (hm : p.toFin.val < (S[i]'h).2.actions.length := by decide) : Action S Γ .unit :=
  act i p.toFin.val v h hm

/-- `m.rd_p(addr)`: calls value method `p.toFin` of instance `i`, which
reads the memory at `i` through port `p` at the address `addr`. -/
def memRd (p : Port) (i : Nat) (addr : Action S Γ (S.valueArg i p.toFin.val))
    (h : i < S.length := by decide)
    (hm : p.toFin.val < (S[i]'h).2.values.length := by decide) :
    Action S Γ ((S[i]'h).2.values[p.toFin.val]'hm).ret :=
  call i p.toFin.val addr h hm

/-- `m.wr_p(addr, data)`: calls action method `p.toFin` of instance `i`,
which writes `data` at the address `addr` of the memory at `i` through
port `p`. The argument is `addr ++ data` (`Mem.iface`). The types of
`addr` and `data` are those of port `p`'s read, an address and an entry,
so constants need no width; `ht`, proved by `decide` on a concrete scope,
says that the write takes the two together, as a memory's does. -/
def memWr (p : Port) (i : Nat) (addr : Action S Γ (S.valueArg i p.toFin.val))
    (data : Action S Γ (S.valueRet i p.toFin.val)) (h : i < S.length := by decide)
    (hm : p.toFin.val < (S[i]'h).2.actions.length := by decide)
    (ht : S.actionArg i p.toFin.val =
      .bits ((S.valueArg i p.toFin.val).width + (S.valueRet i p.toFin.val).width) := by
      decide) :
    Action S Γ .unit :=
  act i p.toFin.val (cast (congrArg (Action S Γ) ht.symm) (binop .concat addr data)) h hm

/-! ### Static summaries

These look at the syntax only: a call or an abort counts whether or not
any run reaches it. The context is bound anew in each, since it grows
under `let_`. -/

/-- Every value call in the action, as (instance, method position), in
evaluation order. -/
def valueCalls {Γ : Ctx} {τ : Ty} : Action S Γ τ → List (Fin S.length × Nat)
  | const _ | var _ | abort => []
  | let_ _ e body => e.valueCalls ++ body.valueCalls
  | seq a b => a.valueCalls ++ b.valueCalls
  | ite c t e => c.valueCalls ++ t.valueCalls ++ e.valueCalls
  | unop _ a => a.valueCalls
  | binop _ a b => a.valueCalls ++ b.valueCalls
  | callValue i m arg => arg.valueCalls ++ [(i, m.val)]
  | callAction _ _ arg => arg.valueCalls

/-- Every action call in the action, as (instance, method position), in
evaluation order. -/
def actionCalls {Γ : Ctx} {τ : Ty} : Action S Γ τ → List (Fin S.length × Nat)
  | const _ | var _ | abort => []
  | let_ _ e body => e.actionCalls ++ body.actionCalls
  | seq a b => a.actionCalls ++ b.actionCalls
  | ite c t e => c.actionCalls ++ t.actionCalls ++ e.actionCalls
  | unop _ a => a.actionCalls
  | binop _ a b => a.actionCalls ++ b.actionCalls
  | callValue _ _ arg => arg.actionCalls
  | callAction i m arg => arg.actionCalls ++ [(i, m.val)]

/-- Whether the action calls an action method anywhere. A value method's
body must not. -/
def hasActionCall {Γ : Ctx} {τ : Ty} : Action S Γ τ → Bool
  | const _ | var _ | abort => false
  | let_ _ e body => e.hasActionCall || body.hasActionCall
  | seq a b => a.hasActionCall || b.hasActionCall
  | ite c t e => c.hasActionCall || t.hasActionCall || e.hasActionCall
  | unop _ a => a.hasActionCall
  | binop _ a b => a.hasActionCall || b.hasActionCall
  | callValue _ _ arg => arg.hasActionCall
  | callAction _ _ _ => true

/-- Whether the action contains an explicit `abort`. A rule without one
can still abort, on a port conflict or in a method it calls. -/
def hasAbort {Γ : Ctx} {τ : Ty} : Action S Γ τ → Bool
  | const _ | var _ => false
  | abort => true
  | let_ _ e body => e.hasAbort || body.hasAbort
  | seq a b => a.hasAbort || b.hasAbort
  | ite c t e => c.hasAbort || t.hasAbort || e.hasAbort
  | unop _ a => a.hasAbort
  | binop _ a b => a.hasAbort || b.hasAbort
  | callValue _ _ arg => arg.hasAbort
  | callAction _ _ arg => arg.hasAbort

/-- The number of constructors in the action, a measure for recursion and
for tests. -/
def size {Γ : Ctx} {τ : Ty} : Action S Γ τ → Nat
  | const _ | var _ | abort => 1
  | let_ _ e body => e.size + body.size + 1
  | seq a b => a.size + b.size + 1
  | ite c t e => c.size + t.size + e.size + 1
  | unop _ a => a.size + 1
  | binop _ a b => a.size + b.size + 1
  | callValue _ _ arg => arg.size + 1
  | callAction _ _ arg => arg.size + 1

/-! ### Equality

Whether two actions are the same term, decided by comparing the terms
over any contexts and types (`beqHet`) and sound: terms that compare
equal are equal (`Action.beqHet_spec`, `Tuna.Proofs.IR`). `deriving
DecidableEq` cannot handle `callValue` and `callAction`, whose argument's
type depends on the instance and the method, so the comparison is written
out: constants by their width and value, variables by their position,
operators by `Unop.beq` and `Binop.beq`, calls by the positions of the
instance and the method. -/

/-- Whether two actions, over any contexts and at any types, are the same
term. -/
def beqHet : {Γ : Ctx} → {τ : Ty} → {Γ' : Ctx} → {τ' : Ty} → Action S Γ τ → Action S Γ' τ' → Bool
  | _, τ, _, τ', const v, const v' => τ == τ' && v.toNat == v'.toNat
  | Γ, τ, Γ', τ', var x, var x' => Γ == Γ' && τ == τ' && x.idx == x'.idx
  | Γ, τ, Γ', τ', abort, abort => Γ == Γ' && τ == τ'
  | _, _, _, _, let_ x e body, let_ x' e' body' => x == x' && beqHet e e' && beqHet body body'
  | _, _, _, _, seq a b, seq a' b' => beqHet a a' && beqHet b b'
  | _, _, _, _, ite c t e, ite c' t' e' => beqHet c c' && beqHet t t' && beqHet e e'
  | _, _, _, _, unop op a, unop op' a' => op.beq op' && beqHet a a'
  | _, _, _, _, binop op a b, binop op' a' b' => op.beq op' && beqHet a a' && beqHet b b'
  | _, _, _, _, callValue i m arg, callValue i' m' arg' =>
    i.val == i'.val && m.val == m'.val && beqHet arg arg'
  | _, _, _, _, callAction i m arg, callAction i' m' arg' =>
    i.val == i'.val && m.val == m'.val && beqHet arg arg'
  | _, _, _, _, _, _ => false

/-- Whether two actions are the same term. -/
def beq {Γ : Ctx} {τ : Ty} (a b : Action S Γ τ) : Bool := beqHet a b

instance {Γ : Ctx} {τ : Ty} : BEq (Action S Γ τ) := ⟨beq⟩

end Action

/-! ## Modules -/

/-- A rule: an action that runs atomically on its clock, as often as the
schedule lets it. It sees no variables; whatever it needs it reads from the
instances in scope. -/
structure Rule (S : Scope) where
  name : String
  /-- The clock whose ticks the rule runs at. The action methods it calls
  must be on the same clock (well-formedness, not typing). -/
  clock : String
  body : Action S [] .unit

/-- An entry of a module's schedule for one clock, over the scope `S`, the
module's interface `I` and its `n` rules. The order of the entries is the
order in which the rules' effects become visible within a cycle. -/
inductive SchedItem (S : Scope) (I : Interface) (n : Nat) where
  /-- Rule `i` of the module. -/
  | rule (i : Fin n)
  /-- The whole schedule of sub-instance `j` for the same clock, at this
  point of the parent's. -/
  | inst (j : Fin S.length)
  /-- The environment reads value method `m` here. Only the top module's
  schedule has these: the design's outputs are read at this point. -/
  | value (m : Fin I.values.length)
  /-- The environment may call action method `m` here. Only the top
  module's schedule has these: the design's inputs take effect at this
  point. -/
  | action (m : Fin I.actions.length)

namespace SchedItem

variable {S : Scope} {I : Interface} {n : Nat}

/-- `rule` with a plain number, its bound proved by `decide`. -/
def ruleAt (i : Nat) (h : i < n := by decide) : SchedItem S I n := rule ⟨i, h⟩

/-- `inst` with a plain number, its bound proved by `decide`. -/
def instAt (j : Nat) (h : j < S.length := by decide) : SchedItem S I n := inst ⟨j, h⟩

/-- `value` with a plain number, its bound proved by `decide`. -/
def valueAt (m : Nat) (h : m < I.values.length := by decide) : SchedItem S I n :=
  value ⟨m, h⟩

/-- `action` with a plain number, its bound proved by `decide`. -/
def actionAt (m : Nat) (h : m < I.actions.length := by decide) : SchedItem S I n :=
  action ⟨m, h⟩

end SchedItem

/-- A module body over the scope `S` of its sub-instances: the interface it
offers, its rules, a body for each method of the interface, and a schedule
for each clock. A method body sees one variable, `arg`. -/
structure Body (S : Scope) where
  iface : Interface
  rules : List (Rule S)
  values : (m : Fin iface.values.length) →
    Action S [("arg", iface.values[m].arg)] iface.values[m].ret
  actions : (m : Fin iface.actions.length) → Action S [("arg", iface.actions[m].arg)] .unit
  /-- The schedule of each clock, by name. A clock the module has nothing
  to do on gets the empty list. -/
  schedule : String → List (SchedItem S iface rules.length)

/-- The bodies of a list of value methods, one per signature, in order: a
way to write `Body.values` for a concrete interface as a list. -/
inductive ValueBodies (S : Scope) : List ValueSig → Type
  | nil : ValueBodies S []
  | cons {v : ValueSig} {vs : List ValueSig} (body : Action S [("arg", v.arg)] v.ret)
      (rest : ValueBodies S vs) : ValueBodies S (v :: vs)

/-- The body of value method `m`, as `Body.values` wants it. -/
def ValueBodies.get {S : Scope} :
    {vs : List ValueSig} → ValueBodies S vs → (m : Fin vs.length) →
      Action S [("arg", vs[m].arg)] vs[m].ret
  | _, .nil, m => m.elim0
  | _, .cons b _, ⟨0, _⟩ => b
  | _, .cons _ bs, ⟨k + 1, h⟩ => bs.get ⟨k, Nat.lt_of_succ_lt_succ h⟩

/-- The bodies of a list of action methods, one per signature, in order: a
way to write `Body.actions` for a concrete interface as a list. -/
inductive ActionBodies (S : Scope) : List ActionSig → Type
  | nil : ActionBodies S []
  | cons {a : ActionSig} {as : List ActionSig} (body : Action S [("arg", a.arg)] .unit)
      (rest : ActionBodies S as) : ActionBodies S (a :: as)

/-- The body of action method `m`, as `Body.actions` wants it. -/
def ActionBodies.get {S : Scope} :
    {as : List ActionSig} → ActionBodies S as → (m : Fin as.length) →
      Action S [("arg", as[m].arg)] .unit
  | _, .nil, m => m.elim0
  | _, .cons b _, ⟨0, _⟩ => b
  | _, .cons _ bs, ⟨k + 1, h⟩ => bs.get ⟨k, Nat.lt_of_succ_lt_succ h⟩

namespace Body

variable {S : Scope} {I : Interface} {n : Nat}

/-- The schedule of a module on one clock: `items` on `clk`, nothing on any
other clock. -/
def singleClock (clk : String) (items : List (SchedItem S I n)) :
    String → List (SchedItem S I n) :=
  fun c => if c = clk then items else []

/-- The schedule of a module on several clocks, given as a table from
clock names to schedules; a clock not in the table gets nothing. -/
def perClock (table : List (String × List (SchedItem S I n))) :
    String → List (SchedItem S I n) :=
  fun c => (table.lookup c).getD []

/-- A body with the empty interface, which only runs its rules: the
method bodies are functions on `Fin 0`. -/
def noMethods (rules : List (Rule S))
    (schedule : String → List (SchedItem S .empty rules.length)) : Body S where
  iface := .empty
  rules := rules
  values := fun m => m.elim0
  actions := fun m => m.elim0
  schedule := schedule

/-- A body without its interface: what an optimization of a body changes
(`Tuna.Opt`). `ofParts I p` is the body with interface `I` and parts `p`,
and `parts b` the parts of `b`, so that `ofParts b.iface b.parts = b` by
definition, and a body built from parts has the interface it was built
with by definition, which is what lets a node take an optimized body in
place of its own without a cast. -/
structure Parts (S : Scope) (I : Interface) where
  rules : List (Rule S)
  values : (m : Fin I.values.length) → Action S [("arg", I.values[m].arg)] I.values[m].ret
  actions : (m : Fin I.actions.length) → Action S [("arg", I.actions[m].arg)] .unit
  schedule : String → List (SchedItem S I rules.length)

/-- The body with interface `I` and parts `p`. -/
def ofParts (I : Interface) (p : Parts S I) : Body S :=
  ⟨I, p.rules, p.values, p.actions, p.schedule⟩

/-- The parts of a body: everything but its interface. -/
def parts (b : Body S) : Parts S b.iface := ⟨b.rules, b.values, b.actions, b.schedule⟩

/-- Every value call and every action call that the body's rules and
method bodies make, as (instance, method position): those of the rules,
then of the value methods, then of the action methods, each in evaluation
order (`Action.valueCalls`, `Action.actionCalls`). -/
def calls (body : Body S) : List (Fin S.length × Nat) × List (Fin S.length × Nat) :=
  let values := List.finRange body.iface.values.length
  let actions := List.finRange body.iface.actions.length
  (body.rules.flatMap (·.body.valueCalls) ++ values.flatMap (body.values · |>.valueCalls) ++
      actions.flatMap (body.actions · |>.valueCalls),
    body.rules.flatMap (·.body.actionCalls) ++ values.flatMap (body.values · |>.actionCalls) ++
      actions.flatMap (body.actions · |>.actionCalls))

end Body

/-- A module offering the interface `I`: a tree whose leaves are registers,
memories and externs, and whose inner nodes are bodies over their
children. A child's interface is the one its parent's scope names, by
construction. -/
inductive Module : Interface → Type
  /-- A register, with Kôika's four methods. -/
  | reg (r : Reg) : Module r.iface
  /-- A memory, with Kôika's four methods taking an address. -/
  | mem (m : Mem) : Module m.iface
  /-- An instance whose meaning the environment supplies: an external
  combinational function, a vendor RAM, a synchronizer, an axiomatic
  specification. `name` says which, and `args` which instance of it: none
  for most, the initial contents of a RAM or a ROM for one that has them
  (`ExternArgs`). -/
  | extern (name : String) (I : Interface) (args : ExternArgs) : Module I
  /-- A body over the scope `S`, and the instance at each position of `S`. -/
  | node {S : Scope} (body : Body S) (children : (j : Fin S.length) → Module S[j].2) :
      Module body.iface

/-- The children of a node as a list of named modules, indexed by the scope
the list spells out: a way to write `Module.node`'s function for a
concrete scope, checked against the body's scope by unification. -/
inductive Children : Scope → Type
  | nil : Children []
  | cons (name : String) {I : Interface} (m : Module I) {S : Scope} (rest : Children S) :
      Children ((name, I) :: S)

/-- The child at position `j`, as `Module.node` wants it. -/
def Children.get : {S : Scope} → Children S → (j : Fin S.length) → Module S[j].2
  | _, .nil, j => j.elim0
  | _, .cons _ m _, ⟨0, _⟩ => m
  | _, .cons _ _ cs, ⟨k + 1, h⟩ => cs.get ⟨k, Nat.lt_of_succ_lt_succ h⟩

namespace Module

/-- `node` with its children listed. -/
def node' {S : Scope} (body : Body S) (cs : Children S) : Module body.iface :=
  node body cs.get

/-! ### Summaries of the tree

Paths are lists of instance names from the module down, so the module
itself is at `[]` and a register `r` of child `q` is at `["q", "r"]`.
Children are visited in scope order. -/

/-- Every register in the tree, with its path. -/
def regs : {I : Interface} → Module I → List (List String × Reg)
  | _, reg r => [([], r)]
  | _, mem _ => []
  | _, extern _ _ _ => []
  | _, @node S _ children =>
    (List.finRange S.length).flatMap fun j =>
      (children j).regs.map fun (p, r) => (S[j].1 :: p, r)

/-- Every memory in the tree, with its path. -/
def mems : {I : Interface} → Module I → List (List String × Mem)
  | _, reg _ => []
  | _, mem m => [([], m)]
  | _, extern _ _ _ => []
  | _, @node S _ children =>
    (List.finRange S.length).flatMap fun j =>
      (children j).mems.map fun (p, m) => (S[j].1 :: p, m)

/-- Every extern in the tree, with its path, its name, its interface and
its arguments. -/
def externs : {I : Interface} → Module I → List (List String × String × Interface × ExternArgs)
  | _, reg _ => []
  | _, mem _ => []
  | _, extern name I args => [([], name, I, args)]
  | _, @node S _ children =>
    (List.finRange S.length).flatMap fun j =>
      (children j).externs.map fun (p, e) => (S[j].1 :: p, e)

/-- Every rule in the tree, as the path of the node it belongs to, its name
and its clock. A node's own rules come before its children's. -/
def rules : {I : Interface} → Module I → List (List String × String × String)
  | _, reg _ => []
  | _, mem _ => []
  | _, extern _ _ _ => []
  | _, @node S body children =>
    body.rules.map (fun r => ([], r.name, r.clock)) ++
      (List.finRange S.length).flatMap fun j =>
        (children j).rules.map fun (p, r) => (S[j].1 :: p, r)

/-- The number of instances in the tree, counting the module itself. -/
def size : {I : Interface} → Module I → Nat
  | _, reg _ => 1
  | _, mem _ => 1
  | _, extern _ _ _ => 1
  | _, @node S _ children => ((List.finRange S.length).map fun j => (children j).size).sum + 1

end Module

/-- A whole design: its clocks and resets, and the top module, whose
interface is the design's inputs (action methods) and outputs (value
methods). -/
structure Design where
  name : String
  clocks : List String
  resets : List ResetDecl
  iface : Interface
  top : Module iface

namespace Design

/-- Every register of the design, with its path from the top. -/
def regs (d : Design) : List (List String × Reg) := d.top.regs

/-- Every memory of the design, with its path from the top. -/
def mems (d : Design) : List (List String × Mem) := d.top.mems

/-- Every extern of the design, with its path, name, interface and
arguments. -/
def externs (d : Design) : List (List String × String × Interface × ExternArgs) := d.top.externs

/-- Every rule of the design, with the path of its node, its name and its
clock. -/
def rules (d : Design) : List (List String × String × String) := d.top.rules

/-- The number of instances in the design, the top module included. -/
def size (d : Design) : Nat := d.top.size

/-- Why each memory of the design that is too large for the backends is
not supported (`Mem.unsupported?`), named by its path joined by dots (as a
flattening names it, and as the C++ and the SystemVerilog name it), or by
the design's name if it is the top module. -/
def unsupported (d : Design) : List String :=
  d.mems.filterMap fun (p, m) =>
    Mem.unsupported? (if p.isEmpty then d.name else ".".intercalate p) m.addr

end Design

end Tuna
