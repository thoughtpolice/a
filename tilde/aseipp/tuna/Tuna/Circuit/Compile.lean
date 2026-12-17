-- SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
-- SPDX-License-Identifier: Apache-2.0

module

public import Tuna.Circuit.Basic
public import Tuna.Opt.Basic

/-!
# Compiling flat modules to circuits

Kôika's §6 for a flat module (`Tuna.Flat.Basic`), with the cycle semantics of
`Tuna.Semantics.Cycle` in `Mode.fjfj` as the specification: for each clock, one
stage per item of the schedule (the cycle's log after the item, a rule's
`fire` wire, a method's outputs) and then one circuit per register giving
its value at the end of the tick, two write ports per memory and the
action calls of each extern, all as functions of the beginning-of-cycle
state, the tick's inputs and the log after the previous stage. Evaluating
them stage by stage (`Compiled.step`) is `Design.tick` in `Mode.fjfj` when
the design's externs are total: Kôika's Theorem 2, `Design.compile_step`
in `Tuna.Proofs.Compile`, which the tests also check on every example.

The compiler follows the paper's figures, with the semantics' choices:

- **Rules** (`compileAction`, Figure 3). An action compiles, given the
  circuits of its variables, the log `L` of the earlier rules of the cycle
  and the current rule's hardware log `ℓ`, to the circuit of its value, a
  new `ℓ`, the set α of instances it made an action call on, and its `ok`
  wire. Every rule runs from an empty `ℓ` (not Figure 4's, whose `data0`
  starts as `L.data0`), because a port-1 read forwards only what *earlier
  rules* wrote through port 0, never the rule's own write: a register's
  `rd1` is `Mux(L.wr0, L.data0, R[r])`, and a memory's compares addresses.
  A rule may make one action call per instance (Fjfj's α), so `ok` also
  requires that `α j` is clear at every call. An extern's methods are
  ports in the order of its interface, value methods first: an action
  call of method `m` requires that the rule called no action method from
  `m` on, and that the extern accepts it in the beginning-of-cycle state
  (`leafReady`).
- **Checks against `L`** are deferred to `wf` (Figure 5), per register
  and memory, and per extern method: a value call needs no action call
  in `L`, and an action call of `m` none of `m` or a later method. The
  checks against `ℓ` happen at the call, as in the paper. A rule's checks
  are left out at the leaves a certificate (`Certificate`) says need
  none: with `Certificate.static`, where the static conflict analysis
  finds that every earlier item that calls the leaf is a rule
  conflict-free with it (`Body.skipCheck`), as Bluespec's scheduler needs
  no logic between conflict-free rules; `Certificate.dynamic` keeps every
  check.
- **The scheduler** (§6.3) folds the schedule's items over `L`, from the
  empty log: a rule fires when `ok ∧ wf L ℓ`, and then `L := L ++ ℓ`,
  else `L` is unchanged (`HwLog.mergeWith`). By default that is one
  AND-OR per wire (`HwLog.mergeGated`): at most one write of a port
  survives a cycle, so a port's data is the OR of its writers' data, each
  gated by its writer's `fire`; Kôika's compiler has one multiplexer per
  wire on `fire`, a priority chain over a port's writers. The
  environment's `value` and `action` items run the method's
  body like a rule, with the tick's argument, and the outputs are their
  results; a value method fails if its body made an action call. Each
  item is a stage (`Stage`): its circuits read the log before it by name
  (`Circuit.prevRd`, …; `HwLog.named`, which keeps constants as they are
  so that they still fold), so that the circuits of a schedule grow with
  its length rather than exponentially, and evaluating them evaluates
  every log once (`ClockCircuits.run`).
- **Commit** (§6.3, end): a register on the tick's clock takes `wr1`'s
  data, else `wr0`'s, else its value, or `init` if its reset is asserted;
  a memory gets one write port per port; an extern gets the merged action
  calls, then the tick and, if one of its reset ports is asserted, the
  asserted resets, as the commit (`Module.commitExtern`); every register
  and memory on another clock keeps its state.

The circuits are built with the smart constructors of `Tuna.Circuit`, so
the read/write-set tracking of rules with static footprints folds away
(Kôika §6.4).

What goes beyond Kôika's compiler is chosen by `Flags`: the certificate,
the one-hot merge, and the fold `a ∧ (¬a ∨ b) → a ∧ b` of an item's own
write flag out of its checks (`Circuit.andFoldS`). `Design.compile` takes
all three (`Flags.optimized`), and `Design.compilePlain` none
(`Flags.plain`), which is Kôika's compiler as it was; the smart
constructors' own folding is on under both.
-/

@[expose] public section

namespace Tuna

open Circuit (andS andWith orS notS impliesS muxS muxB allS orBits gateS)

/-! ## Hardware logs (Kôika §6.2) -/

/-- The hardware log of one leaf with interface `J`: for each value method
whether it was called (`rd`; a register's or memory's `rd0` and `rd1`),
and for each action method whether it was called (`wr`; `wr0` and `wr1`,
an extern's enable) and with what (`data`; `data0` and `data1`, a
memory's address above its data, an extern's argument). It is the
semantics' `RegLog`, `MemLog` or `ExternLog` as circuits: `wr` and `data`
together are the `Option`. -/
structure LeafLog (S : Scope) (I : Interface) (J : Interface) where
  rd : Table (fun _ => Circuit S I .bool) J.values
  wr : Table (fun _ => Circuit S I .bool) J.actions
  data : Table (fun (sig : ActionSig) => Circuit S I sig.arg) J.actions

namespace LeafLog

variable {S : Scope} {I J : Interface}

/-- Nothing read or written: every wire `0`. -/
def empty : LeafLog S I J where
  rd := .ofFn fun _ => .zero
  wr := .ofFn fun _ => .zero
  data := .ofFn fun _ => .const 0

/-- `ℓ` with value method `m` called. -/
def markRead (ℓ : LeafLog S I J) (m : Fin J.values.length) : LeafLog S I J :=
  { ℓ with rd := ℓ.rd.set m .one }

/-- `ℓ` with action method `m` called with `v`. -/
def markWrite (ℓ : LeafLog S I J) (m : Fin J.actions.length) (v : Circuit S I J.actions[m].arg) :
    LeafLog S I J :=
  { ℓ with
    wr := ℓ.wr.set m .one
    data := ℓ.data.set m v }

/-- `A` where `c` holds and `B` elsewhere, wire by wire. -/
def mux (c : Circuit S I .bool) (A B : LeafLog S I J) : LeafLog S I J where
  rd := .ofFn fun m => muxB c (A.rd m) (B.rd m)
  wr := .ofFn fun m => muxB c (A.wr m) (B.wr m)
  data := .ofFn fun m => muxS c (A.data m) (B.data m)

/-- Kôika's `L ++ ℓ`: a read or a write happened if it happened in
either, and the data of a write in `ℓ` hides that of one in `L`. -/
def merge (L ℓ : LeafLog S I J) : LeafLog S I J where
  rd := .ofFn fun m => orS (L.rd m) (ℓ.rd m)
  wr := .ofFn fun m => orS (L.wr m) (ℓ.wr m)
  data := .ofFn fun m => muxS (ℓ.wr m) (ℓ.data m) (L.data m)

/-- Kôika's `L ++ ℓ` where `fire` holds, and `L` elsewhere, as the
scheduler takes an item's log: a flag is `L`'s or `fire ∧ ℓ`'s, and a
data wire is `L.data ∨ Mux(fire ∧ ℓ.wr, ℓ.data, 0)`, an AND-OR rather
than a multiplexer over `L.data`. It is `L ++ ℓ` because the semantics
lets at most one write of a port survive a cycle (the log `ℓ` of an item
that fires may follow `L`, which then has no write where `ℓ` has one)
and because a data wire is `0` wherever its flag is `0` (true of the
empty log, and kept by the merge): so the OR of a port's data over the items is the
one write's, Bluespec's exclusivity-aware multiplexer, with nothing to
know statically. The data's gate is `gateS fire (gateS (ℓ.wr m) …)`,
which folds as `Mux(fire, Mux(ℓ.wr, ℓ.data, 0), 0)` does, so that a port
that one item writes compiles as it did with a multiplexer, and one that
`ℓ` does not write keeps `L.data`. -/
def mergeGated (fire : Circuit S I .bool) (L ℓ : LeafLog S I J) : LeafLog S I J where
  rd := .ofFn fun m => orS (L.rd m) (andS fire (ℓ.rd m))
  wr := .ofFn fun m => orS (L.wr m) (andS fire (ℓ.wr m))
  data := .ofFn fun m => orBits (L.data m) (gateS fire (gateS (ℓ.wr m) (ℓ.data m)))

end LeafLog

/-- The hardware log of a flat module's scope: one leaf log per instance,
as the semantics' `ChildLog` is one log per child. -/
abbrev HwLog (S : Scope) (I : Interface) : Type := Table (fun b => LeafLog S I b.2) S

/-- The instances of a scope that received an action call in a rule (Fjfj's
α), as circuits. -/
abbrev Called (S : Scope) (I : Interface) : Type := Table (fun _ => Circuit S I .bool) S

namespace HwLog

variable {S : Scope} {I : Interface}

/-- Nothing read or written. -/
def empty : HwLog S I := .ofFn fun _ => .empty

/-- `A` where `c` holds and `B` elsewhere, wire by wire. -/
def mux (c : Circuit S I .bool) (A B : HwLog S I) : HwLog S I := .ofFn fun j => (A j).mux c (B j)

/-- `L ++ ℓ`, leaf by leaf. -/
def merge (L ℓ : HwLog S I) : HwLog S I := .ofFn fun j => (L j).merge (ℓ j)

/-- `L ++ ℓ` where `fire` holds, and `L` elsewhere, leaf by leaf
(`LeafLog.mergeGated`). -/
def mergeGated (fire : Circuit S I .bool) (L ℓ : HwLog S I) : HwLog S I :=
  .ofFn fun j => (L j).mergeGated fire (ℓ j)

/-- `L ++ ℓ` where `fire` holds, and `L` elsewhere, as the scheduler takes
an item's log: the one-hot AND-OR (`mergeGated`) if `onehot`, else
Kôika's multiplexer per wire, `Mux(fire, L ++ ℓ, L)`, whose data is a
priority chain over the items that write a port. -/
def mergeWith (onehot : Bool) (fire : Circuit S I .bool) (L ℓ : HwLog S I) : HwLog S I :=
  if onehot then L.mergeGated fire ℓ else mux fire (L.merge ℓ) L

end HwLog

/-! ## Stages

The log after an item of a schedule is the log before it, multiplexed
with the item's own: as a tree, a wire after an item copies the wires
before it, and the circuits of a schedule grow exponentially with its
length. The next item reads it instead by the names of its wires
(`Circuit.prevRd`, `prevWr`, `prevData`), whose values the evaluation of
the item's circuits takes (`Circuit.eval`, `LogVals`): the log's wires
are computed once per item, in order (`ClockCircuits.run`), as a
netlist computes them. -/

namespace LeafLog

variable {S : Scope} {I : Interface}

/-- The wires of the log `ℓ` of leaf `j` as the next item reads them: by
name, but a constant as itself, so that the smart constructors still fold
what is known of the log (a register that no earlier rule wrote, a rule
that always fires). -/
def named (j : Fin S.length) (ℓ : LeafLog S I S[j].2) : LeafLog S I S[j].2 where
  rd := .ofFn fun m => if (ℓ.rd m).isConst?.isSome then ℓ.rd m else .prevRd j m
  wr := .ofFn fun m => if (ℓ.wr m).isConst?.isSome then ℓ.wr m else .prevWr j m
  data := .ofFn fun m => if (ℓ.data m).isConst?.isSome then ℓ.data m else .prevData j m

/-- The values of the wires of `ℓ`, each evaluated once by `ev`. -/
def vals {J : Interface} (ev : {τ : Ty} → Circuit S I τ → τ.denote) (ℓ : LeafLog S I J) :
    LeafVals J where
  rd := ℓ.rd.map fun c => decide (ev c = 1#1)
  wr := ℓ.wr.map fun c => decide (ev c = 1#1)
  data := ℓ.data.map fun c => ev c

end LeafLog

namespace HwLog

variable {S : Scope} {I : Interface}

/-- The wires of `L` as the next item reads them (`LeafLog.named`). -/
def named (L : HwLog S I) : HwLog S I := .ofFn fun j => (L j).named j

/-- The values of the wires of `L`, each evaluated once by `ev`. -/
def vals (ev : {τ : Ty} → Circuit S I τ → τ.denote) (L : HwLog S I) : LogVals S :=
  L.map fun ℓ => ℓ.vals ev

end HwLog

/-! ## Code over no instances -/

/-- The circuits of the variables of a context, as `Env` is their
values. -/
inductive CEnv (S : Scope) (I : Interface) : Ctx → Type
  | nil : CEnv S I []
  | cons {Γ : Ctx} {b : String × Ty} (c : Circuit S I b.2) (ρ : CEnv S I Γ) : CEnv S I (b :: Γ)

/-- The circuit of a variable. -/
def CEnv.lookup {S : Scope} {I : Interface} : {Γ : Ctx} → {τ : Ty} → CEnv S I Γ → Var Γ τ →
    Circuit S I τ
  | _, _, .cons c _, .here => c
  | _, _, .cons _ ρ, .there x => ρ.lookup x

/-- Compiles an action over the empty scope, a method body of a childless
node (`Leaf.childless`), given the circuits `ρ` of its variables and the
`ok` wire so far: the circuit of its value and the new `ok`. It is
`compileAction` without instances: no log, no α, and nothing but
`abort` can fail. -/
def compileClosed {S : Scope} {I : Interface} : {Γ : Ctx} → {τ : Ty} → Action [] Γ τ →
    CEnv S I Γ → Circuit S I .bool → Circuit S I τ × Circuit S I .bool
  | _, _, .const v, _, ok => (.const v, ok)
  | _, _, .var x, ρ, ok => (ρ.lookup x, ok)
  | _, _, .abort, _, _ => (.const 0, .zero)
  | _, _, .let_ _ e body, ρ, ok =>
    match compileClosed e ρ ok with
    | (v, ok) => compileClosed body (.cons v ρ) ok
  | _, _, .seq a b, ρ, ok =>
    match compileClosed a ρ ok with
    | (_, ok) => compileClosed b ρ ok
  | _, _, .ite c t e, ρ, ok =>
    match compileClosed c ρ ok with
    | (v, ok) =>
      match compileClosed t ρ ok, compileClosed e ρ ok with
      | (tv, tok), (ev, eok) => (Circuit.muxS v tv ev, Circuit.muxB v tok eok)
  | _, _, .unop op a, ρ, ok =>
    match compileClosed a ρ ok with
    | (v, ok) => (.unop op v, ok)
  | _, _, .binop op a b, ρ, ok =>
    match compileClosed a ρ ok with
    | (v₁, ok) =>
      match compileClosed b ρ ok with
      | (v₂, ok) => (.binop op v₁ v₂, ok)
  | _, _, .callValue j _ _, _, _ => j.elim0
  | _, _, .callAction j _ _, _, _ => j.elim0

/-! ## Leaves -/

/-- A memory's write port, as circuits: whether it writes, and the
address and data. -/
structure WritePort (S : Scope) (I : Interface) (m : Mem) where
  en : Circuit S I .bool
  addr : Circuit S I (.bits m.addr)
  data : Circuit S I (.bits m.data)

/-- An extern's port for one action method: whether it is called, and the
argument. -/
structure ExternPort (S : Scope) (I : Interface) (τ : Ty) where
  en : Circuit S I .bool
  arg : Circuit S I τ

/-- What an extern with interface `J` takes at the end of a tick, as
circuits: a port for each action method. Which of its reset ports are
asserted is the tick's, which presents them as the commit does
(`Leaf.step`, `Module.commitExtern`). -/
structure ExternNext (S : Scope) (I : Interface) (J : Interface) where
  ports : (k : Fin J.actions.length) → ExternPort S I J.actions[k].arg

namespace Leaf

variable {S : Scope} {I : Interface}

/-- What a leaf takes at the end of a tick, as circuits: a register's next
value, a memory's two write ports (port 0's first), an extern's action
calls by method (`ExternNext`), and nothing for a reset level, which the tick
sets around its circuits (`Compiled.step`), or for a childless node. -/
def Next (S : Scope) (I : Interface) : {J : Interface} → Leaf J → Type
  | _, reg r => Circuit S I r.ty
  | _, mem m => WritePort S I m × WritePort S I m
  | _, extern _ J _ => ExternNext S I J
  | _, rst _ _ => Unit
  | _, childless _ _ => Unit

/-- The address of a memory write's argument, its high bits
(`Mem.splitWrite`). -/
def memAddr (m : Mem) (v : Circuit S I (.bits (m.addr + m.data))) : Circuit S I (.bits m.addr) :=
  .unop (.slice m.data m.addr) v

/-- The data of a memory write's argument, its low bits
(`Mem.splitWrite`). -/
def memData (m : Mem) (v : Circuit S I (.bits (m.addr + m.data))) : Circuit S I (.bits m.data) :=
  .unop (.zext m.data) v

/-- A call of value method `m` of the leaf with the argument `a`, from the
current rule's log `ℓ`, with `L` the earlier rules': the call's result,
the new `ℓ` and the call's own condition. `raw` is `leafValue j m a`, the
method on the beginning-of-cycle state. Figure 3's `rd0` and `rd1`, with
`rd1` forwarding only `L`'s port-0 write, at the same address for a
memory; an extern's value call is marked as a register's `rd0` is, and a
reset level's is not, since nothing checks it. The checks against `L` are
`wf`'s. A register's, a memory's, an extern's or a reset level's call
always succeeds here (an extern's oracle is assumed total); a childless
node's is its method's body (`compileClosed`), which may abort. -/
def callValue : {J : Interface} → Leaf J → (L ℓ : LeafLog S I J) →
    (m : Fin J.values.length) → Circuit S I J.values[m].arg → Circuit S I J.values[m].ret →
      Circuit S I J.values[m].ret × LeafLog S I J × Circuit S I .bool
  | _, reg _, _, ℓ, ⟨0, h⟩, _, raw => (raw, ℓ.markRead ⟨0, h⟩, .one)
  | _, reg r, L, ℓ, ⟨1, h⟩, _, raw =>
    (muxS (L.wr (r.wr .p0)) (L.data (r.wr .p0)) raw, ℓ.markRead ⟨1, h⟩, .one)
  | _, reg _, _, _, ⟨_ + 2, h⟩, _, _ => absurd h (by simp [Reg.iface])
  | _, mem _, _, ℓ, ⟨0, h⟩, _, raw => (raw, ℓ.markRead ⟨0, h⟩, .one)
  | _, mem m, L, ℓ, ⟨1, h⟩, a, raw =>
    (muxS (andS (L.wr (m.wr .p0)) (.binop .eq (memAddr m (L.data (m.wr .p0))) a))
      (memData m (L.data (m.wr .p0))) raw,
     ℓ.markRead ⟨1, h⟩, .one)
  | _, mem _, _, _, ⟨_ + 2, h⟩, _, _ => absurd h (by simp [Mem.iface])
  | _, extern _ _ _, _, ℓ, m, _, raw => (raw, ℓ.markRead m, .one)
  | _, rst _ _, _, ℓ, _, _, raw => (raw, ℓ, .one)
  | _, childless body _, _, ℓ, m, a, _ =>
    match compileClosed (body.values m) (.cons a .nil) .one with
    | (r, ok) => (r, ℓ, ok)

/-- The checks of a write through port `p` of a register or a memory
against the current rule's log, Kôika's Write0 and Write1 against `ℓ`:
no write and no port-1 read before a port-0 write, no port-1 write before
a port-1 write. -/
def portsWrite {J : Interface} (ℓ : LeafLog S I J) (rd1 : Fin J.values.length)
    (wr0 wr1 : Fin J.actions.length) : Port → Circuit S I .bool
  | .p0 => andS (notS (ℓ.wr wr0)) (andS (notS (ℓ.wr wr1)) (notS (ℓ.rd rd1)))
  | .p1 => notS (ℓ.wr wr1)

/-- The action methods of `J` from `m` on, in method order: those whose
calls an extern's call of `m` may not follow in a cycle. -/
def actionsFrom (J : Interface) (m : Fin J.actions.length) : List (Fin J.actions.length) :=
  (List.finRange J.actions.length).filter fun k => decide (m ≤ k)

/-- A call of action method `m` of the leaf with the argument `v`, from
the current rule's log `ℓ`: the new `ℓ` and the call's own condition (the
α check is the caller's). `ready` is `leafReady j m v`, whether the leaf
accepts the call; it matters only for an extern. Figure 3's `wr0` and
`wr1`; for an extern, no call of `m` or of a later action method so far
(the first conjunct is implied by α, and kept so that each call compiles
as its invoker reads); a childless node's call is its method's body,
which records nothing. -/
def callAction : {J : Interface} → Leaf J → LeafLog S I J → (m : Fin J.actions.length) →
    Circuit S I J.actions[m].arg → Circuit S I .bool → LeafLog S I J × Circuit S I .bool
  | _, reg r, ℓ, ⟨0, h⟩, v, _ =>
    (ℓ.markWrite ⟨0, h⟩ v, portsWrite ℓ (r.rd .p1) (r.wr .p0) (r.wr .p1) .p0)
  | _, reg r, ℓ, ⟨1, h⟩, v, _ =>
    (ℓ.markWrite ⟨1, h⟩ v, portsWrite ℓ (r.rd .p1) (r.wr .p0) (r.wr .p1) .p1)
  | _, reg _, _, ⟨_ + 2, h⟩, _, _ => absurd h (by simp [Reg.iface])
  | _, mem m, ℓ, ⟨0, h⟩, v, _ =>
    (ℓ.markWrite ⟨0, h⟩ v, portsWrite ℓ (m.rd .p1) (m.wr .p0) (m.wr .p1) .p0)
  | _, mem m, ℓ, ⟨1, h⟩, v, _ =>
    (ℓ.markWrite ⟨1, h⟩ v, portsWrite ℓ (m.rd .p1) (m.wr .p0) (m.wr .p1) .p1)
  | _, mem _, _, ⟨_ + 2, h⟩, _, _ => absurd h (by simp [Mem.iface])
  | _, extern _ J _, ℓ, m, v, ready =>
    (ℓ.markWrite m v, andS (allS (actionsFrom J m) fun k => notS (ℓ.wr k)) ready)
  | _, rst _ _, _, m, _, _ => absurd m.isLt (by simp [Interface.resetLevel])
  | _, childless body _, ℓ, m, v, _ => (ℓ, (compileClosed (body.actions m) (.cons v .nil) .one).2)

/-- Kôika's Figure 5 for a register or a memory: whether the current
rule's log `ℓ` may follow the earlier rules' `L`. -/
def portsWf {J : Interface} (L ℓ : LeafLog S I J) (rd0 rd1 : Fin J.values.length)
    (wr0 wr1 : Fin J.actions.length) : Circuit S I .bool :=
  andS (impliesS (ℓ.rd rd0) (notS (orS (L.wr wr0) (L.wr wr1))))
    (andS (impliesS (ℓ.wr wr0) (notS (orS (orS (L.wr wr0) (L.wr wr1)) (L.rd rd1))))
      (impliesS (orS (ℓ.rd rd1) (ℓ.wr wr1)) (notS (L.wr wr1))))

/-- Whether the current rule's log `ℓ` of the leaf may follow the earlier
rules' `L`: Figure 5 for a register or a memory; for an extern, with its
methods as ports in the order of its interface, no action call in `L`
if `ℓ` calls a value method, and none of `m` or a later method if `ℓ`
calls action method `m`; always for a reset level or a childless node. -/
def wf : {J : Interface} → Leaf J → LeafLog S I J → LeafLog S I J → Circuit S I .bool
  | _, reg r, L, ℓ => portsWf L ℓ (r.rd .p0) (r.rd .p1) (r.wr .p0) (r.wr .p1)
  | _, mem m, L, ℓ => portsWf L ℓ (m.rd .p0) (m.rd .p1) (m.wr .p0) (m.wr .p1)
  | _, extern _ J _, L, ℓ =>
    let idle := allS (List.finRange J.actions.length) fun k => notS (L.wr k)
    andS (allS (List.finRange J.values.length) fun m => impliesS (ℓ.rd m) idle)
      (allS (List.finRange J.actions.length) fun m =>
        impliesS (ℓ.wr m) (allS (actionsFrom J m) fun k => notS (L.wr k)))
  | _, rst _ _, _, _ => .one
  | _, childless _ _, _, _ => .one

/-- The write port of a memory for a port's log wires. -/
def memPort (m : Mem) (en : Circuit S I .bool) (v : Circuit S I (.bits (m.addr + m.data))) :
    WritePort S I m :=
  ⟨en, memAddr m v, memData m v⟩

/-- What the leaf takes at the end of a tick of clock `c` that left the
log `L`, as circuits (§6.3, end), its ports connected to the flat
module's by `σ` (`Body.binds`); `rd` is the leaf's value methods on the
beginning-of-cycle state (`leafValue j`). A register whose clock is
connected to `c` takes `wr1`'s data, else `wr0`'s, else its value, or
`init` if the reset its reset is connected to is asserted (`inputReset`),
and one on another clock its value; a memory on `c` gets `L`'s writes as
its two ports, and one on another clock none; an extern gets its action
calls, whatever the clock; a reset level or a childless node nothing. As
`Module.commit`. -/
def next (c : String) (σ : Binding) :
    {J : Interface} → (l : Leaf J) → LeafLog S I J →
      ((m : Fin J.values.length) → Circuit S I J.values[m].arg → Circuit S I J.values[m].ret) →
        l.Next S I
  | _, reg r, L, rd =>
    let old : Circuit S I r.ty := rd (r.rd .p0) (.const 0)
    if σ.clock r.clock = c then
      let latest : Circuit S I r.ty :=
        muxS (L.wr (r.wr .p1)) (L.data (r.wr .p1)) (muxS (L.wr (r.wr .p0)) (L.data (r.wr .p0)) old)
      match r.reset with
      | some rs => muxS (.inputReset (σ.reset rs)) (.const r.init) latest
      | none => latest
    else old
  | _, mem m, L, _ =>
    if σ.clock m.clock = c then
      (memPort m (L.wr (m.wr .p0)) (L.data (m.wr .p0)),
        memPort m (L.wr (m.wr .p1)) (L.data (m.wr .p1)))
    else (⟨.zero, .const 0, .const 0⟩, ⟨.zero, .const 0, .const 0⟩)
  | _, extern _ _ _, L, _ => { ports := fun k => ⟨L.wr k, L.data k⟩ }
  | _, rst _ _, _, _ => ()
  | _, childless _ _, _, _ => ()

/-- A memory write port's write, given how to evaluate circuits. -/
def _root_.Tuna.WritePort.eval {m : Mem} (ev : {τ : Ty} → Circuit S I τ → τ.denote)
    (p : WritePort S I m) : Option (BitVec m.addr × BitVec m.data) :=
  if ev p.en = 1#1 then some (ev p.addr, ev p.data) else none

/-- The leaf's state after a tick of clock `c` from `R` with the resets
`resets` asserted, its ports connected to the flat module's by `σ`, given
its next-state circuits and how to evaluate circuits: a register's next
value; a memory's contents with port 0's write then port 1's applied
(`MemLog.apply`); an extern's state after its enabled action calls in
method order (`ExternLog.apply`), then the oracle's tick of its clock
ports connected to `c`, then the oracle's `reset` of each of its reset
ports connected to an asserted reset (`Module.commitExtern`); a reset
level's and a childless node's, which say nothing, as they were. -/
def step (O : Oracle) (c : String) (σ : Binding) (resets : String → Bool)
    (ev : {τ : Ty} → Circuit S I τ → τ.denote) :
    {J : Interface} → (l : Leaf J) → l.Next S I → l.State O → l.State O
  | _, reg _, next, _ => ev next
  | _, mem _, ports, R => MemLog.apply ⟨false, false, ports.1.eval ev, ports.2.eval ev⟩ R
  | _, extern e J args, next, R =>
    Module.commitExtern (O.denot e J args) (fun x => σ.clock x == c) (fun x => resets (σ.reset x))
      ⟨fun _ => false, fun k =>
        if ev (next.ports k).en = 1#1 then some (ev (next.ports k).arg) else none⟩ R
  | _, rst _ _, _, R => R
  | _, childless _ _, _, R => R

end Leaf

namespace HwLog

variable {S : Scope} {I : Interface}

/-- Whether the current rule's log `ℓ` may follow the earlier rules' `L`
(Kôika's Figure 5, without `ℓ.ok`), leaf by leaf. -/
def wf (leaves : (j : Fin S.length) → Leaf S[j].2) (L ℓ : HwLog S I) : Circuit S I .bool :=
  allS (List.finRange S.length) fun j => (leaves j).wf (L j) (ℓ j)

/-- `wf` at every leaf but those `skip` says need no check, whose
condition is `1`: what a rule's checks compile to under a certificate
(`Certificate`). -/
def wfWith (leaves : (j : Fin S.length) → Leaf S[j].2) (skip : Fin S.length → Bool)
    (L ℓ : HwLog S I) : Circuit S I .bool :=
  allS (List.finRange S.length) fun j => if skip j then .one else (leaves j).wf (L j) (ℓ j)

end HwLog

/-! ## Rules and methods (Kôika's Figure 3) -/

variable {S : Scope} {I : Interface}

/-- Compiles an action of a body over the leaves `leaves`, given the log
`L` of the earlier rules of the cycle, the circuits `ρ` of its
variables, and the current rule's hardware log `ℓ`, the instances `α`
that received an action call, and its `ok` wire so far. Returns the
circuit of its value and the new `ℓ`, `α` and `ok`. Kôika's Figure 3,
shaped like `Body.cycleEval`, which it compiles:

- `abort` clears `ok`;
- `ite c t e` compiles `c`, then both branches from what `c` left, and
  multiplexes every wire of the two results on `c`'s value;
- `callValue j m arg` compiles `arg` and calls the leaf
  (`Leaf.callValue`), which only a childless node's body can fail;
- `callAction j m arg` compiles `arg`, requires `α j` clear and the
  leaf's own condition (`Leaf.callAction`), and sets `α j`;
- `let_` binds the circuit of the value; `seq`, operators, constants and
  variables are direct. -/
def compileAction (leaves : (j : Fin S.length) → Leaf S[j].2) (L : HwLog S I) :
    {Γ : Ctx} → {τ : Ty} → Action S Γ τ → CEnv S I Γ → HwLog S I → Called S I →
      Circuit S I .bool → Circuit S I τ × HwLog S I × Called S I × Circuit S I .bool
  | _, _, .const v, _, ℓ, α, ok => (.const v, ℓ, α, ok)
  | _, _, .var x, ρ, ℓ, α, ok => (ρ.lookup x, ℓ, α, ok)
  | _, _, .abort, _, ℓ, α, _ => (.const 0, ℓ, α, .zero)
  | _, _, .let_ _ e body, ρ, ℓ, α, ok =>
    match compileAction leaves L e ρ ℓ α ok with
    | (v, ℓ, α, ok) => compileAction leaves L body (.cons v ρ) ℓ α ok
  | _, _, .seq a b, ρ, ℓ, α, ok =>
    match compileAction leaves L a ρ ℓ α ok with
    | (_, ℓ, α, ok) => compileAction leaves L b ρ ℓ α ok
  | _, _, .ite c t e, ρ, ℓ, α, ok =>
    match compileAction leaves L c ρ ℓ α ok with
    | (v, ℓ, α, ok) =>
      match compileAction leaves L t ρ ℓ α ok, compileAction leaves L e ρ ℓ α ok with
      | (tv, tℓ, tα, tok), (ev, eℓ, eα, eok) =>
        (muxS v tv ev, HwLog.mux v tℓ eℓ, .ofFn fun j => muxB v (tα j) (eα j), muxB v tok eok)
  | _, _, .unop op a, ρ, ℓ, α, ok =>
    match compileAction leaves L a ρ ℓ α ok with
    | (v, ℓ, α, ok) => (.unop op v, ℓ, α, ok)
  | _, _, .binop op a b, ρ, ℓ, α, ok =>
    match compileAction leaves L a ρ ℓ α ok with
    | (v₁, ℓ, α, ok) =>
      match compileAction leaves L b ρ ℓ α ok with
      | (v₂, ℓ, α, ok) => (.binop op v₁ v₂, ℓ, α, ok)
  | _, _, .callValue j m arg, ρ, ℓ, α, ok =>
    match compileAction leaves L arg ρ ℓ α ok with
    | (a, ℓ, α, ok) =>
      match (leaves j).callValue (L j) (ℓ j) m a (.leafValue j m a) with
      | (r, ℓj, okj) => (r, ℓ.set j ℓj, α, andS ok okj)
  | _, _, .callAction j m arg, ρ, ℓ, α, ok =>
    match compileAction leaves L arg ρ ℓ α ok with
    | (a, ℓ, α, ok) =>
      match (leaves j).callAction (ℓ j) m a (.leafReady j m a) with
      | (ℓj, okj) => (.const 0, ℓ.set j ℓj, α.set j .one, andS (andS ok (notS (α j))) okj)

/-! ## The scheduler (Kôika §6.3) -/

/-- The circuits of a value method read by the environment: its result,
and whether the call succeeds. -/
structure ValueOut (S : Scope) (I : Interface) (τ : Ty) where
  ret : Circuit S I τ
  ok : Circuit S I .bool

/-- What an item of a schedule gives besides its log: a rule's `fire`
wire, with the rule's name; a value method's result and success; whether
an action method's call succeeds, if the environment makes it. -/
inductive StageOut (S : Scope) (I : Interface) where
  | rule (name : String) (fire : Circuit S I .bool)
  | value (m : Fin I.values.length) (out : ValueOut S I I.values[m].ret)
  | action (m : Fin I.actions.length) (ok : Circuit S I .bool)

/-- An item of a schedule, compiled: the cycle's log after it, wire by
wire, and what it gives, as circuits over the log before it (`prev*`). -/
structure Stage (S : Scope) (I : Interface) where
  log : HwLog S I
  out : StageOut S I

/-- What the scheduler has built after some items of a schedule: the
cycle's log so far as the next item reads it (`HwLog.named`, over the last
stage's log), and the stages so far, the last first. -/
structure SchedState (S : Scope) (I : Interface) where
  log : HwLog S I
  stages : List (Stage S I)

namespace SchedState

/-- Before the first item: the empty log, no stages. -/
def empty : SchedState S I := ⟨HwLog.empty, []⟩

/-- After an item that leaves the log `log` and gives `out`: a stage
more, whose log the next item reads by name. -/
def push (st : SchedState S I) (log : HwLog S I) (out : StageOut S I) : SchedState S I :=
  ⟨log.named, ⟨log, out⟩ :: st.stages⟩

end SchedState

/-- A certificate for the compiler: for a body, the items before a rule
in one of its schedules and the rule, the leaves at which the rule's log
need not be checked against the earlier items' (`compileItem`). What it
says must hold of the cycle semantics (`Certificate.Sound`,
`Tuna.Proofs.Certify`): `dynamic` says nothing and keeps every check, and
`static` is the static conflict analysis (`Body.skipCheck`). -/
structure Certificate where
  /-- For the body, the items before the rule and the rule, whether the
  rule's log needs no check at the leaf. -/
  says : {S : Scope} → (body : Body S) → List (SchedItem S body.iface body.rules.length) →
    Rule S → Fin S.length → Bool

namespace Certificate

/-- Every check kept. -/
def dynamic : Certificate := ⟨fun _ _ _ _ => false⟩

/-- The static conflict analysis: a rule's log needs no check at a leaf
that only rules conflict-free with it called before it
(`Body.skipCheck`). -/
def static : Certificate := ⟨fun body => body.skipCheck⟩

/-- What the certificate says of an item after the items `pre`: for a
rule, the leaves whose checks it may leave out; nothing for the other
items, whose checks are all kept. -/
def skip (cert : Certificate) (body : Body S)
    (pre : List (SchedItem S body.iface body.rules.length)) :
    SchedItem S body.iface body.rules.length → Fin S.length → Bool
  | .rule i => cert.says body pre body.rules[i]
  | _ => fun _ => false

end Certificate

/-- What the compiler does beyond Kôika's: the checks a certificate leaves
out, the one-hot merge of a port's writes, and the fold of a rule's own
write flag out of its checks. `optimized` does all three, and `plain`
none: Kôika's compiler as it was. The circuits evaluate alike under any
flags whose certificate is sound (`Design.compileWith_step`). -/
structure Flags where
  /-- Which checks are left out (`Certificate`). -/
  cert : Certificate
  /-- Whether a port's writes merge as an AND-OR (`HwLog.mergeGated`)
  rather than as a priority multiplexer (`HwLog.mergeWith`). -/
  onehot : Bool
  /-- Whether an item's `ok ∧ wf` folds the item's own write flag out of
  its checks (`Circuit.andFoldS`). -/
  foldFire : Bool

namespace Flags

/-- Every optimization: the static conflict analysis, the one-hot merge
and the fold. -/
def optimized : Flags := ⟨.static, true, true⟩

/-- None: every check kept, writes merged by priority, nothing folded
beyond the smart constructors' own rules; Kôika's compiler as it was. -/
def plain : Flags := ⟨.dynamic, false, false⟩

end Flags

/-- Compiles one item of the schedule of `body` over `leaves`
(`Body.runItem`) to a stage. A rule's body is compiled from the empty log,
nothing called, `ok = 1`; it fires when `ok ∧ wf L ℓ`, the checks left out
at the leaves `skip` says need none (`HwLog.wfWith`, from the flags'
`Certificate`), and then `L := L ++ ℓ` where it fires
(`HwLog.mergeWith`: an OR of the data of the items that write a port if
`f.onehot`, else a chain of multiplexers). The conjunction `ok ∧ wf L ℓ`
folds the item's own write flag out of its checks if `f.foldFire`
(`Circuit.andWith`). A `value m` or `action m` item runs the method's body likewise,
with `inputArg m` or `inputActArg m` for the argument and every check; a
value method also fails if its body made an action call, and an action
method's log is taken only if the environment calls it (`inputEn m`). An
`inst` item runs a leaf's schedule, which is empty, and is no stage. -/
def compileItem (body : Body S) (leaves : (j : Fin S.length) → Leaf S[j].2) (f : Flags)
    (skip : Fin S.length → Bool) :
    SchedItem S body.iface body.rules.length → SchedState S body.iface → SchedState S body.iface
  | .rule i, st =>
    match compileAction leaves st.log body.rules[i].body .nil HwLog.empty (.ofFn fun _ => .zero)
        .one with
    | (_, ℓ, _, ok) =>
      let fire := andWith f.foldFire ok (HwLog.wfWith leaves skip st.log ℓ)
      st.push (HwLog.mergeWith f.onehot fire st.log ℓ) (.rule body.rules[i].name fire)
  | .inst _, st => st
  | .value m, st =>
    match compileAction leaves st.log (body.values m) (.cons (.inputArg m) .nil) HwLog.empty
        (.ofFn fun _ => .zero) .one with
    | (ret, ℓ, α, ok) =>
      let ok := andS (andWith f.foldFire ok (HwLog.wf leaves st.log ℓ))
        (allS (List.finRange S.length) fun j => notS (α j))
      st.push (HwLog.mergeWith f.onehot ok st.log ℓ) (.value m ⟨ret, ok⟩)
  | .action m, st =>
    match compileAction leaves st.log (body.actions m) (.cons (.inputActArg m) .nil) HwLog.empty
        (.ofFn fun _ => .zero) .one with
    | (_, ℓ, _, ok) =>
      let ok := andWith f.foldFire ok (HwLog.wf leaves st.log ℓ)
      st.push (HwLog.mergeWith f.onehot (andS (.inputEn m) ok) st.log ℓ) (.action m ok)

/-- Compiles the items `items` of a schedule of `body` over `leaves` in
order, after the items `pre` (`compileItem`), each with what the flags'
certificate says of it after the items before it (`Certificate.skip`). -/
def compileItems (body : Body S) (leaves : (j : Fin S.length) → Leaf S[j].2)
    (f : Flags) :
    List (SchedItem S body.iface body.rules.length) →
      List (SchedItem S body.iface body.rules.length) → SchedState S body.iface →
        SchedState S body.iface
  | _, [], st => st
  | pre, it :: items, st =>
    compileItems body leaves f (pre ++ [it]) items
      (compileItem body leaves f (f.cert.skip body pre it) it st)

/-- The circuits of one clock of a flat module: a stage per item of the
schedule (but `inst` items), in schedule order, each over the log after
the one before it (the first over none: it reads no `prev*` wire), and
what each leaf takes at the end of the tick, over the log after the last
stage. -/
structure ClockCircuits (S : Scope) (I : Interface)
    (leaves : (j : Fin S.length) → Leaf S[j].2) where
  stages : List (Stage S I)
  next : (j : Fin S.length) → (leaves j).Next S I

/-- Each rule's `fire` wire, named, in schedule order, each over the log
before its stage. -/
def ClockCircuits.fired {leaves : (j : Fin S.length) → Leaf S[j].2}
    (cc : ClockCircuits S I leaves) : List (String × Circuit S I .bool) :=
  cc.stages.filterMap fun s =>
    match s.out with
    | .rule name fire => some (name, fire)
    | _ => none

/-- The circuits of clock `c` of the body `body` over `leaves` under the
flags `f`: its schedule for `c`, item by item from the empty log
(`compileItems`), then the leaves' next states from the final log
(`Leaf.next`). -/
def compileClock (body : Body S) (leaves : (j : Fin S.length) → Leaf S[j].2)
    (f : Flags) (c : String) :
    ClockCircuits S body.iface leaves :=
  let st := compileItems body leaves f [] (body.schedule c) .empty
  { stages := st.stages.reverse
    next := fun j => (leaves j).next c (body.binds j) (st.log j) fun m a => .leafValue j m a }

/-! ## Evaluating the stages -/

/-- What evaluating the stages of a clock in order has given: the values
of the log after the last stage evaluated, what the environment sees of
the outputs and inputs met so far (as in `TickObs`), and each rule met
with whether it fired, the last first. -/
structure StageVals (S : Scope) (I : Interface) where
  vals : LogVals S
  values : (m : Fin I.values.length) → Option (Option I.values[m].ret.denote)
  actions : (m : Fin I.actions.length) → Option Bool
  fired : List (String × Bool)

/-- Before the first stage: the empty log, nothing met. -/
def StageVals.empty : StageVals S I := ⟨LogVals.empty, fun _ => none, fun _ => none, []⟩

/-- Evaluates the stage `s` in the values `sv.vals` of the log before it:
its log's wires, each once, give the values of the log after it, and its
output is recorded: a rule with whether its `fire` wire is `1`, a value
method's result if its `ok` holds, an action method's `ok` if the
environment calls it. -/
def Stage.run (O : Oracle) (leaves : (j : Fin S.length) → Leaf S[j].2)
    (R : (j : Fin S.length) → (leaves j).State O) (env : TickEnv I) (resets : String → Bool)
    (sv : StageVals S I) (s : Stage S I) : StageVals S I :=
  let ev : {τ : Ty} → Circuit S I τ → τ.denote := fun c => c.eval O leaves R env resets sv.vals
  let vals := s.log.vals ev
  match s.out with
  | .rule name fire => { sv with vals := vals, fired := (name, ev fire = 1#1) :: sv.fired }
  | .value m o =>
    { sv with
      vals := vals
      values := updateAt (β := fun m => Option (Option I.values[m].ret.denote)) sv.values m
        (some (if ev o.ok = 1#1 then some (ev o.ret) else none)) }
  | .action m ok =>
    match env.actions m with
    | some _ => { sv with vals := vals, actions := updateAt sv.actions m (some (ev ok = 1#1)) }
    | none => { sv with vals := vals }

/-- Evaluates the stages of a clock in order, from the state `R` and the
environment `env` with the resets `resets` asserted: each log once, in
the values of the log before it. -/
def ClockCircuits.run (O : Oracle) {leaves : (j : Fin S.length) → Leaf S[j].2}
    (R : (j : Fin S.length) → (leaves j).State O) (env : TickEnv I) (resets : String → Bool)
    (cc : ClockCircuits S I leaves) : StageVals S I :=
  cc.stages.foldl (Stage.run O leaves R env resets) .empty

/-! ## Flat modules and designs -/

/-- What the environment sees of a tick: for every value method, nothing
if it was not read, else its result if the call succeeded (`none` if it
failed); for every action method, nothing if it was not called, else
whether the call succeeded. A `TickOut` without the reasons of failures
(`TickOut.observe`), which circuits do not compute. -/
structure TickObs (I : Interface) where
  values : (m : Fin I.values.length) → Option (Option I.values[m].ret.denote)
  actions : (m : Fin I.actions.length) → Option Bool

/-- What the environment sees of the results of a tick. -/
def TickOut.observe {I : Interface} (out : TickOut I) : TickObs I where
  values m := (out.values m).map Except.toOption
  actions m := (out.actions m).map Except.isOk

namespace FlatModule

/-- The circuits of clock `c` of the flat module under the flags `f`. -/
def compile : {I : Interface} → (F : FlatModule I) → Flags → String →
    ClockCircuits F.S I F.leaves
  | _, mk body leaves, f, c => compileClock body leaves f c

-- Kept here: `FlatModule.step` needs it.
/-- The state of a flat module is one state per leaf. -/
theorem state_eq_leaves (O : Oracle) {I : Interface} (F : FlatModule I) :
    F.State O = ((j : Fin F.S.length) → (F.leaves j).State O) := by
  cases F; rfl

/-- The leaves' states after a tick of clock `c` from `R`: each leaf's
next-state circuits `next j` evaluated in the values `vals` of the log
after the last stage (`Leaf.step`). It is not inlined, so that `vals`, its
argument, is computed once for every leaf: the compiler would otherwise
move its computation into the function, and recompute it at every leaf
read, and at every read of a state several ticks later, exponentially
many times. -/
@[noinline] def stepFrom {S : Scope} {I : Interface} (O : Oracle) (c : String)
    (binds : Fin S.length → Binding)
    (leaves : (j : Fin S.length) → Leaf S[j].2) (next : (j : Fin S.length) → (leaves j).Next S I)
    (R : (j : Fin S.length) → (leaves j).State O) (env : TickEnv I) (resets : String → Bool)
    (vals : LogVals S) : (j : Fin S.length) → (leaves j).State O :=
  fun j =>
    (leaves j).step O c (binds j) resets (fun x => x.eval O leaves R env resets vals) (next j) (R j)

/-- The state after a tick of the clock whose circuits are `cc` (from
`F.compile f c`), from the state `R` with the environment `env` and the
resets `resets` asserted: the stages evaluated in order
(`ClockCircuits.run`), then every leaf's next-state circuits in the values
of the final log (`stepFrom`). It reads the leaves by projection and the
state along `state_eq_leaves` rather than by a match on `F`, whose
alternative, a function, the compiler would take an argument more, and
evaluate the stages at every leaf read. -/
def step (O : Oracle) (c : String) {I : Interface} (F : FlatModule I)
    (cc : ClockCircuits F.S I F.leaves) (env : TickEnv I) (resets : String → Bool)
    (R : F.State O) : F.State O :=
  let R' := cast (F.state_eq_leaves O) R
  cast (F.state_eq_leaves O).symm
    (stepFrom O c F.body.binds F.leaves cc.next R' env resets (cc.run O R' env resets).vals)

/-- What the environment sees of a tick (`TickObs`), by evaluating the
stages `cc` on the state `R`: a value method read in the schedule returns
its result if its `ok` holds, and an action method called by the
environment succeeds if its `ok` holds. -/
def outputs (O : Oracle) :
    {I : Interface} → (F : FlatModule I) → ClockCircuits F.S I F.leaves → TickEnv I →
      (String → Bool) → F.State O → TickObs I
  | _, mk _ _, cc, env, resets, R =>
    let sv := cc.run O R env resets
    { values := sv.values, actions := sv.actions }

/-- Each rule of the schedule, in order, with whether it fires in the tick
from `R`. -/
def fired (O : Oracle) :
    {I : Interface} → (F : FlatModule I) → ClockCircuits F.S I F.leaves → TickEnv I →
      (String → Bool) → F.State O → List (String × Bool)
  | _, mk _ _, cc, env, resets, R => (cc.run O R env resets).fired.reverse

end FlatModule

/-- A design compiled to circuits: its top module as a flat module, and
the circuits of each clock (`ClockCircuits`: the stages of its schedule,
with the outputs and the rules' `fire` wires, and the leaves' next states,
with the extern ports in the next states of the externs). Only a design
whose top module is flat compiles, which every design's flattening is
(`Design.flatten`). -/
structure Compiled (D : Design) where
  flat : FlatModule D.iface
  flat_eq : flat.toModule = D.top
  clock : (c : String) → ClockCircuits flat.S D.iface flat.leaves

namespace Compiled

variable {D : Design}

-- Kept here: `Compiled.step`, `Compiled.outputs`, `Compiled.fired` need it.
/-- The design's state is the flat module's. -/
theorem state_eq (C : Compiled D) (O : Oracle) : D.State O = C.flat.State O :=
  congrArg (Module.State O) C.flat_eq.symm

/-- The circuits of clock `c` evaluated from the state `R` they read, with
the environment `env` and the resets `resets` asserted, stage by stage
(`FlatModule.step`), and the leaves' next states: `Design.tickCore`. -/
def stepCore (C : Compiled D) (O : Oracle) (c : String) (env : TickEnv D.iface)
    (resets : String → Bool) (R : D.State O) : D.State O :=
  cast (C.state_eq O).symm (C.flat.step O c (C.clock c) env resets (cast (C.state_eq O) R))

/-- The state the circuits of a tick of clock `c` from `R` read, with the
resets `resets` asserted: the levels of the resets of `c` set from what the
tick asserts (`Design.sampledLevels`), then the design settled
(`Design.settleAll`), as `Design.tick` does. -/
def start (_C : Compiled D) (O : Oracle) (c : String) (resets : String → Bool) (R : D.State O) :
    D.State O :=
  D.settleAll O (D.setLevels O (D.sampledLevels c resets) R)

/-- The resets the circuits of a tick of clock `c` read, with the resets
`resets` asserted, from the state `R` they read: the reset ports of `c`
that the tick asserts (`Design.sampledPred`) and the derived resets of `c`
whose conditions hold on `R`, as the commit samples them
(`Module.commitPred`). A register's or an extern's reset is an input of the
circuits (`Circuit.inputReset`), which these give. -/
def resetsAt (_C : Compiled D) (O : Oracle) (c : String) (resets : String → Bool)
    (R : D.State O) : String → Bool :=
  D.top.commitPred O (· == c) (D.sampledPred c resets) R

/-- One tick of clock `c` of the compiled design from the state `R`, with
the environment `env` and the resets `resets` asserted: the levels of the
resets of `c` set from what the tick asserts (`Design.sampledLevels`) and
the design settled (`start`), the circuits evaluated (`stepCore`) with
the resets the tick samples (`resetsAt`), then the levels the tick raises
(`Design.raisedLevels`) and the design settled, as `Design.tick` does. A circuit
reads a reset's level as a leaf's state, which the levels give it; nothing
in the circuits sets one. For the circuits of `Design.compile` and total
externs, this is `(D.tick .fjfj O c env R resets).1`
(`Design.compile_step`). -/
def step (C : Compiled D) (O : Oracle) (c : String) (env : TickEnv D.iface)
    (resets : String → Bool) (R : D.State O) : D.State O :=
  let R₁ := C.start O c resets R
  D.settleAll O (D.setLevels O (D.raisedLevels c resets)
    (C.stepCore O c env (C.resetsAt O c resets R₁) R₁))

/-- What the environment sees of the circuits of clock `c` evaluated from
the state `R` they read. -/
def outputsCore (C : Compiled D) (O : Oracle) (c : String) (env : TickEnv D.iface)
    (resets : String → Bool) (R : D.State O) : TickObs D.iface :=
  C.flat.outputs O (C.clock c) env resets (cast (C.state_eq O) R)

/-- What the environment sees of a tick of clock `c` from `R`, by
evaluating the circuits on the state with the tick's levels, settled
(`outputsCore`): `(D.tick .fjfj O c env R resets).2.out.observe` under the
hypotheses of `Design.compile_step` (`Design.compile_outputs`). -/
def outputs (C : Compiled D) (O : Oracle) (c : String) (env : TickEnv D.iface)
    (resets : String → Bool) (R : D.State O) : TickObs D.iface :=
  let R₁ := C.start O c resets R
  C.outputsCore O c env (C.resetsAt O c resets R₁) R₁

/-- The rules of clock `c`'s schedule with whether each fires, the
circuits evaluated from the state `R` they read. -/
def firedCore (C : Compiled D) (O : Oracle) (c : String) (env : TickEnv D.iface)
    (resets : String → Bool) (R : D.State O) : List (String × Bool) :=
  C.flat.fired O (C.clock c) env resets (cast (C.state_eq O) R)

/-- The rules of clock `c`'s schedule with whether each fires in the tick
from `R`, by evaluating the circuits on the state with the tick's levels,
settled (`firedCore`). -/
def fired (C : Compiled D) (O : Oracle) (c : String) (env : TickEnv D.iface)
    (resets : String → Bool) (R : D.State O) : List (String × Bool) :=
  let R₁ := C.start O c resets R
  C.firedCore O c env (C.resetsAt O c resets R₁) R₁

end Compiled

/-- The design compiled to circuits under the flags `f`, if its top module
is flat: a node over registers, memories, externs, reset levels and
childless nodes (`Module.toFlat?`). -/
def Design.compileWith (f : Flags) (D : Design) : Option (Compiled D) :=
  match h : D.toFlat? with
  | some F =>
    some { flat := F, flat_eq := Module.toFlat?_toModule h, clock := F.compile f }
  | none => none

/-- The design compiled to circuits, if its top module is flat, with every
optimization (`Flags.optimized`): the static conflict analysis as the
certificate (`Certificate.static`, `Body.skipCheck`), so that a rule's
checks against an earlier rule's log are left out where the two are
conflict-free (`Rule.ConflictFree`) and its `fire` wire no longer depends
on that rule's, as Bluespec's scheduler puts no logic between
conflict-free rules; the one-hot merge of a port's writes; and the fold
of a rule's own write flag out of its checks. Correct by
`Design.compile_step` (`Tuna.Proofs.Certify`); the SystemVerilog backend
emits these circuits (`Design.toVerilog`). -/
def Design.compile (D : Design) : Option (Compiled D) := D.compileWith .optimized

/-- The design compiled to circuits with none of the optimizations
(`Flags.plain`), if its top module is flat: Kôika's compiler as it was,
every check kept and a port's writes merged by priority, which
`tuna verilog --no-opt` prints. -/
def Design.compilePlain (D : Design) : Option (Compiled D) := D.compileWith .plain

end Tuna
