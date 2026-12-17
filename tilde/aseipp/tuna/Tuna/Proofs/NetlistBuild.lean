-- SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
-- SPDX-License-Identifier: Apache-2.0

module

public import Std.Data.HashMap.Lemmas
public import Tuna.Proofs.Certify
public import Tuna.Proofs.NetlistRules

/-!
# The emitter's netlist computes what the circuits do

The SystemVerilog emitter converts the typed circuits of a compiled design
into one hash-consed netlist (`Tuna.Backend.Netlist`, `build`), and this
module proves that the netlist computes what the circuits do
(`Node.value`, `Netlist.values`, `Tuna.Proofs.Netlist`), with nodes added
by `mkNode`, which adds a node of the node's width and value
(`mkNode_adder`, from `simplify_adder` of `Tuna.Proofs.NetlistRules`):
a gate reads its operands' widths, so the conversion needs the width as
well as the value (`Adder` rather than `MkSound`).

- **Gates and leaves.** A gate made from a typed operator folds as the
  operator computes at the widths of its type (`fold_unop_toNat`,
  `fold_binop_toNat`), and a leaf node reads its leaf as `Circuit.eval`
  does (`Node.value_reg`, `Node.value_memRead`, `Node.value_extValue`,
  `Node.value_extReady`).
- **One circuit.** The invariant of a conversion state (`Conv.Inv`): the
  netlist is well formed, and every circuit recorded as converted in a
  context is computed by its node (`Conv.NodeOf`: there, at the width of
  the circuit's type, of the circuit's value on every state, environment
  and resets) in the values of that context's `prev*` wires (`CtxVals`).
  `addCircuitWith` keeps it and gives a node that computes the circuit
  (`addCircuitWith_correct`, `Conv.Gives`), given a converter of `prev*`
  wires that does (`Conv.PrevSound`); `withSeen` by the invariant when the
  circuit was converted before (`Circuit.eq_of_beq`), and by recording it
  when not (`withSeen_correct`).
- **Stages.** In the context of stage `k` of a clock, the `prev*` wires
  read the values of the log after stage `k - 1` (`ClockConv.vals`, the
  empty log before the first, which is what `ClockCircuits.run` threads:
  `ClockConv.vals_eq`), and a `prev*` wire of stage `k + 1` is the node of
  stage `k`'s log wire, whose value `HwLog.vals` reads (`addIn_correct`,
  `addNext_correct`).
- **The design.** The clocks' contexts follow each other (`clockConvs`,
  `ChainFrom`), so one assignment of values to contexts (`ctxValsC`)
  serves every clock (`ChainFrom.reads`). Each phase of `buildM` keeps the
  invariant and gives roots that compute what they stand for: a leaf's
  next state on its clock (`RootSpec`, `buildLeaf_correct`), a value
  method's `ret` and `ok` and an action method's `ok` from the last stage of
  the first clock that calls it (`foundValue`, `foundAction`), each rule's
  `fire` (`ClockRootsSpec`); `buildM_correct` composes them, with the
  loops' invariants (`mapM_spec`, `filterMapM_spec`).
- **What the netlist computes.** `Built.stepLeaf`, `Built.stepCore`,
  `Built.outputsCore` and `Built.firedCore` (and `Built.step` and its
  kin, which set the levels of the tick's resets and settle around them,
  as the circuits' tick does; the printed module's own settles, from the
  netlist's derived wires, are `Built.settle` and its kin) mirror
  `Leaf.step`, `Compiled.stepCore`,
  `outputs` and `fired` with the netlist's values (`Built.val`), a register
  peeled of its reset taking `init` where the reset is asserted. For a
  declared clock `c`, they are the circuits' for every netlist that
  extends `buildM`'s (`Built.Extending`, `build_extending`;
  `Built.step_of_extending`, `Built.outputs_of_extending`,
  `Built.fired_of_extending`), with two conditions the emitter relies
  on and well-formed designs meet: the externs' action calls of `c`'s tick
  are on `c` (`Compiled.ExternsIdle`; the netlist drives an action port from
  its method's clock only), and no other declared clock calls the methods of
  `c`'s schedule (`Compiled.MethodsApart`; the netlist has one port per
  method). With the compiler's correctness, the netlist is the cycle
  semantics (`Design.netlist_step`, `Design.netlist_outputs`,
  `Design.netlist_fired`).
-/

@[expose] public section

namespace Tuna.Verilog

/-! ## The invariant of the conversion -/

/-- The values of the log wires that the `prev*` wires of each context
read, on every state, environment and resets. -/
abbrev CtxVals {S : Scope} (I : Interface) (leaves : (j : Fin S.length) → Leaf S[j].2) : Type 1 :=
  (O : Oracle) → ((j : Fin S.length) → (leaves j).State O) → TickEnv I → (String → Bool) →
    Nat → LogVals S

/-- Node `i` of the netlist `b` computes the circuit `c` of the context
`ctx`: it is there, at the width of `c`'s type, and its value is `c`'s on
every state, environment and resets, its `prev*` wires reading the
context's values. -/
def Conv.NodeOf {S : Scope} {I : Interface} (leaves : (j : Fin S.length) → Leaf S[j].2)
    (ctxVals : CtxVals I leaves) (b : Builder) (ctx : Nat) {τ : Ty} (c : Circuit S I τ)
    (i : Nat) : Prop :=
  i < b.nodes.size ∧ b.width i = τ.width ∧
    ∀ (O : Oracle) (R : (j : Fin S.length) → (leaves j).State O) (env : TickEnv I)
      (resets : String → Bool),
      (Netlist.values O leaves R env resets b.nodes)[i]?.getD 0 =
        (c.eval O leaves R env resets (ctxVals O R env resets ctx)).toNat

/-- The invariant of a conversion state: the netlist is well formed and
typed, and every circuit recorded as converted in a context has its
node's value there. -/
def Conv.Inv {S : Scope} {I : Interface} (leaves : (j : Fin S.length) → Leaf S[j].2)
    (ctxVals : CtxVals I leaves) (cv : Conv S I) : Prop :=
  cv.1.Wf ∧
    ∀ (key : Nat × UInt64) (l : List ((τ : Ty) × Circuit S I τ × Nat)), cv.2[key]? = some l →
      ∀ e ∈ l, Conv.NodeOf leaves ctxVals cv.1 key.1 e.2.1 e.2.2

/-- A conversion from `cv` to `cv'` gave node `i` for the circuit `c` of
the context `ctx`: the invariant holds after it, the netlist only grew,
and the node computes `c`. -/
def Conv.Gives {S : Scope} {I : Interface} (leaves : (j : Fin S.length) → Leaf S[j].2)
    (ctxVals : CtxVals I leaves) (ctx : Nat) {τ : Ty} (c : Circuit S I τ) (cv : Conv S I)
    (i : Nat) (cv' : Conv S I) : Prop :=
  Conv.Inv leaves ctxVals cv' ∧ cv.1.Extends cv'.1 ∧ Conv.NodeOf leaves ctxVals cv'.1 ctx c i

/-- Whether a circuit is a wire of the previous log. -/
def _root_.Tuna.Circuit.isPrev {S : Scope} {I : Interface} : {τ : Ty} → Circuit S I τ → Bool
  | _, .prevRd _ _ | _, .prevWr _ _ | _, .prevData _ _ => true
  | _, _ => false

/-- What `addCircuitWith` asks of the converter of `prev*` wires in the
context `ctx`: from any state with the invariant, it gives a node of the
wire's value in the context. -/
def Conv.PrevSound {S : Scope} {I : Interface} (leaves : (j : Fin S.length) → Leaf S[j].2)
    (ctxVals : CtxVals I leaves) (ctx : Nat)
    (prev : {τ : Ty} → Circuit S I τ → StateM (Conv S I) Nat) : Prop :=
  ∀ {τ : Ty} (w : Circuit S I τ), w.isPrev = true → ∀ (cv : Conv S I) (i : Nat) (cv' : Conv S I),
    Conv.Inv leaves ctxVals cv → (prev w).run cv = (i, cv') → Conv.Gives leaves ctxVals ctx w cv i cv'


/-- The values of the logs of the stages of a clock, as `ClockCircuits.run`
threads them: before the first stage the empty log, and after stage `k`
its log evaluated in the values before it (`HwLog.vals`). The circuits of
stage `k` read `vals k`; the leaves' next states read `vals logs.size`. -/
def ClockConv.vals {S : Scope} {I : Interface} (leaves : (j : Fin S.length) → Leaf S[j].2)
    (cv : ClockConv S I) (O : Oracle) (R : (j : Fin S.length) → (leaves j).State O)
    (env : TickEnv I) (resets : String → Bool) : Nat → LogVals S
  | 0 => LogVals.empty
  | k + 1 =>
    match cv.logs[k]? with
    | some log => log.vals fun c => c.eval O leaves R env resets (cv.vals leaves O R env resets k)
    | none => LogVals.empty

/-- The contexts of a clock read the values of its stages' logs: context
`base + k` those of `vals k`. -/
def ClockConv.Reads {S : Scope} {I : Interface} (leaves : (j : Fin S.length) → Leaf S[j].2)
    (cv : ClockConv S I) (ctxVals : CtxVals I leaves) : Prop :=
  ∀ (O : Oracle) (R : (j : Fin S.length) → (leaves j).State O) (env : TickEnv I)
    (resets : String → Bool) (k : Nat), k ≤ cv.logs.size →
      ctxVals O R env resets (cv.base + k) = cv.vals leaves O R env resets k

/-! ## What the netlist of a design computes -/

/-- What leaf `l` takes at the end of a tick of clock `c` in the netlist,
given its root and the netlist's value of each node (`val`), with the
resets `resets` asserted where a register reads them and `ext` where an
extern does: a register on `c` its next node, or `init` where the reset
its next value starts with is asserted (`resets`); a memory on `c` its
write ports, port 0 then port 1, each where its enable is `1`; an extern
its action calls on `c` whose enables are `1`, in method order, then the
tick of `c`, then its reset ports asserted by `ext`
(`Module.commitExtern`); any other leaf, or a leaf on another clock, as it
was. As `Leaf.step` does with the circuits, which read `resets` (their
`inputReset`) and present `ext` to the externs; the netlist's tick gives
both the resets the commit presents (`Built.stepCore`), and the printed
module reads a register's derived reset from its wire
(`Built.readReset`, `Plan.stepCore`). -/
def Built.stepLeaf (val : Nat → Nat) (O : Oracle) (c : String) (σ : Binding)
    (resets ext : String → Bool) :
    {J : Interface} → (l : Leaf J) → LeafRoot → l.State O → l.State O
  | _, .reg r, .reg rr, st =>
    if σ.clock r.clock = c then
      match rr.reset with
      | some rs => if resets rs then r.init else BitVec.ofNat _ (val rr.next)
      | none => BitVec.ofNat _ (val rr.next)
    else st
  | _, .mem m, .mem mr, st =>
    if σ.clock m.clock = c then
      let port : Nat × Nat × Nat → Option (BitVec m.addr × BitVec m.data) := fun p =>
        if val p.1 % 2 = 1 then some (BitVec.ofNat _ (val p.2.1), BitVec.ofNat _ (val p.2.2))
        else none
      MemLog.apply ⟨false, false, mr.ports[0]?.bind port, mr.ports[1]?.bind port⟩ st
    else st
  | _, .extern e J args, .extern er, st =>
    Module.commitExtern (O.denot e J args) (fun x => σ.clock x == c) (fun x => ext (σ.reset x))
      ⟨fun _ => false, fun k =>
        match er.actions[k.val]? with
        | some p =>
          if σ.clock J.actions[k].clock = c ∧ val p.1 % 2 = 1 then some (BitVec.ofNat _ (val p.2))
          else none
        | none => none⟩
      st
  | _, _, _, st => st

/-- The netlist's value of each node, on the state `R` of the compiled
design `C`'s leaves, the environment `env` and the resets `resets`. -/
def Built.val (B : Built) {D : Design} (C : Compiled D) (O : Oracle)
    (R : (j : Fin C.flat.S.length) → (C.flat.leaves j).State O) (env : TickEnv D.iface)
    (resets : String → Bool) (i : Nat) : Nat :=
  (Netlist.values O C.flat.leaves R env resets B.nodes)[i]?.getD 0

/-- The state that the netlist `B` of the compiled design `C` computes
for a tick of clock `c` from the state `R` it reads: every leaf as its
root says (`Built.stepLeaf`), in the netlist's values on `R` with the
resets `resets`, which they and the registers read, and the externs'
reset ports asserted by `ext`. -/
def Built.stepCore (B : Built) {D : Design} (C : Compiled D) (O : Oracle) (c : String)
    (env : TickEnv D.iface) (resets ext : String → Bool) (R : D.State O) : D.State O :=
  let R' := cast (C.flat.state_eq_leaves O) (cast (C.state_eq O) R)
  cast (C.state_eq O).symm (cast (C.flat.state_eq_leaves O).symm fun j =>
    Built.stepLeaf (B.val C O R' env resets) O c (C.flat.body.binds j) resets ext (C.flat.leaves j)
      (B.leaves.getD j.val .childless) (R' j))

/-- The roots of clock `c`'s schedule in the netlist, if the design
declares `c`. -/
def Built.clockRoots (B : Built) (c : String) : Option ClockRoots := B.clocks.find? (·.clock == c)

/-- What the environment sees of a tick of clock `c` in the netlist `B`
of `C` from the state `R` it reads: a value method that `c`'s schedule
reads returns the value of its `ret` node if its `ok` node is `1`, and an
action method that the environment calls and `c`'s schedule calls
succeeds if its `ok` node is `1`. -/
def Built.outputsCore (B : Built) {D : Design} (C : Compiled D) (O : Oracle) (c : String)
    (env : TickEnv D.iface) (resets : String → Bool) (R : D.State O) : TickObs D.iface :=
  let val := B.val C O (cast (C.flat.state_eq_leaves O) (cast (C.state_eq O) R)) env resets
  { values := fun m =>
      if ((B.clockRoots c).map fun r => r.values.contains m.val).getD false then
        (B.values[m.val]?).join.map fun p =>
          if val p.2 % 2 = 1 then some (BitVec.ofNat _ (val p.1)) else none
      else none
    actions := fun m =>
      if (env.actions m).isSome ∧ ((B.clockRoots c).map fun r => r.actions.contains m.val).getD false
      then (B.actions[m.val]?).join.map fun ok => decide (val ok % 2 = 1)
      else none }

/-- The rules of clock `c`'s schedule with whether each fires in a tick
in the netlist `B` of `C` from the state `R` it reads: whether its `fire`
node is `1`. -/
def Built.firedCore (B : Built) {D : Design} (C : Compiled D) (O : Oracle) (c : String)
    (env : TickEnv D.iface) (resets : String → Bool) (R : D.State O) : List (String × Bool) :=
  let val := B.val C O (cast (C.flat.state_eq_leaves O) (cast (C.state_eq O) R)) env resets
  ((B.clockRoots c).map fun r => r.fires.map fun p => (p.1, decide (val p.2 % 2 = 1))).getD []

/-- The state after a tick of clock `c` from `R` in the netlist `B` of
`C`: the levels of the tick's resets set (`Design.sampledLevels`) and the
design settled (`Compiled.start`, `Design.settleAll`), the netlist
evaluated with the resets the tick samples (`Built.stepCore`,
`Compiled.resetsAt`), then the levels the tick raises
(`Design.raisedLevels`) and the design settled, as `Compiled.step` does,
with the semantics' settles and the commit's input for every reset, a
derived one too. The netlist reads a level as a leaf's state; the printed
module reads it as the port of its reset, which the environment holds at
the level, reads a derived reset as its wire and settles from the wires
(`Plan.step`, `Built.settleAll`), which is this tick for the netlist the
emitter prints (`Plan.step_eq`). -/
def Built.step (B : Built) {D : Design} (C : Compiled D) (O : Oracle) (c : String)
    (env : TickEnv D.iface) (resets : String → Bool) (R : D.State O) : D.State O :=
  let R₁ := C.start O c resets R
  D.settleAll O (D.setLevels O (D.raisedLevels c resets)
    (B.stepCore C O c env (C.resetsAt O c resets R₁) (C.resetsAt O c resets R₁) R₁))

/-- What the environment sees of a tick of clock `c` from `R` in the
netlist `B` of `C`: `Built.outputsCore` on the state with the tick's
levels. -/
def Built.outputs (B : Built) {D : Design} (C : Compiled D) (O : Oracle) (c : String)
    (env : TickEnv D.iface) (resets : String → Bool) (R : D.State O) : TickObs D.iface :=
  let R₁ := C.start O c resets R
  B.outputsCore C O c env (C.resetsAt O c resets R₁) R₁

/-- The rules of clock `c`'s schedule with whether each fires in a tick
from `R` in the netlist `B` of `C`: `Built.firedCore` on the state with
the tick's levels. -/
def Built.fired (B : Built) {D : Design} (C : Compiled D) (O : Oracle) (c : String)
    (env : TickEnv D.iface) (resets : String → Bool) (R : D.State O) : List (String × Bool) :=
  let R₁ := C.start O c resets R
  B.firedCore C O c env (C.resetsAt O c resets R₁) R₁

/-- How the printed module reads the reset `rs` where the circuits read
it as an input (`Circuit.inputReset`, a register's reset), given the
values `wire` of the netlist's nodes: a derived reset of the flat module,
a name of `B.derived`, is asserted when its wire, the node of its signal,
is at the reset's asserted level, as the printed text reads the wire of
that name (`Expr.print` of `inputReset`, `env.reset`, and `if (por)` for a
register on it); any other reset, a port, as `ports` says, which the
environment holds at its level. -/
def Built.readReset (B : Built) {D : Design} (C : Compiled D) (wire : Nat → Nat)
    (ports : String → Bool) (rs : String) : Bool :=
  match B.derived.lookup rs with
  | some i =>
    decide (wire i % 2 = 1) ==
      ((C.flat.body.derived.find? (·.name == rs)).map (·.polarity.assertedLevel)).getD true
  | none => ports rs

/-- The derived resets of the flat module that the netlist's wires assert
on the state `R` of the leaves, the asynchronous ones and all of them, by
name, in the flat module's order, each the reset whose signal is the
derived root at its position (`Built.derived`): what a settle of the flat
module applies (`Module.settleAsserted`), read from the wires. A signal
reads neither the environment nor the resets, so none are given. -/
def Built.settleAsserted (B : Built) {D : Design} (C : Compiled D) (O : Oracle)
    (R : (j : Fin C.flat.S.length) → (C.flat.leaves j).State O) : List String × List String :=
  let ds := ((C.flat.body.derived.zip B.derived).filter fun p =>
      decide (B.val C O R (.silent _) (fun _ => false) p.2.2 % 2 = 1) ==
        p.1.polarity.assertedLevel).map (·.1)
  ((ds.filter fun d => d.kind == .async).map (·.name), ds.map (·.name))

/-- A pass of the netlist's settle from the state `s`: the netlist's
derived wires evaluated on `s` (`Built.settleAsserted`), the asynchronous
derived resets they assert applied to the registers and externs they
reset, and the levels bound to every derived reset set to whether its
wire asserts it, as `Design.settle` does with the conditions
(`Module.settleWith`): the printed module's wires, which drive the
registers' and externs' asynchronous resets at all times, whatever the
clock. -/
def Built.settle (B : Built) {D : Design} (C : Compiled D) (O : Oracle) (s : D.State O) :
    D.State O :=
  let s' := cast (C.state_eq O) s
  cast (C.state_eq O).symm (C.flat.toModule.settleWith O (fun _ => false) (fun _ => none)
    (B.settleAsserted C O (cast (C.flat.state_eq_leaves O) s')) s' s')

/-- The netlist's settle: `Built.settle` again and again, as many passes
as the design settles in (`Design.settlePasses`). -/
def Built.settleAll (B : Built) {D : Design} (C : Compiled D) (O : Oracle) (s : D.State O) :
    D.State O :=
  Nat.iterate (B.settle C O) D.settlePasses s

/-- The state the printed module's circuits of a tick of clock `c` from
`R` read, with the resets `resets` asserted: the levels of the resets of
`c` set (`Design.sampledLevels`), then the netlist settled
(`Built.settleAll`), as `Compiled.start` does with the semantics' settle. -/
def Built.start (B : Built) {D : Design} (C : Compiled D) (O : Oracle) (c : String)
    (resets : String → Bool) (R : D.State O) : D.State O :=
  B.settleAll C O (D.setLevels O (D.sampledLevels c resets) R)

/-- An asynchronous reset `rs` between ticks, in the printed module: its
level raised, the registers and externs it resets reset, then the netlist
settled, the derived wires it asserts resetting what they reset in turn,
as `Design.asyncReset` does with the semantics' settle; a synchronous one
does nothing. -/
def Built.asyncReset (B : Built) {D : Design} (C : Compiled D) (O : Oracle) (rs : String)
    (s : D.State O) : D.State O :=
  if D.isAsync rs then B.settleAll C O (D.reset O (· == rs) (D.level O rs true s)) else s

/-- The clocks of a compiled design with their conversions, from the
first context `base` on (`clockConvs`, by recursion). -/
def clockList {D : Design} (C : Compiled D) :
    List String → Nat →
      List (String × ClockCircuits C.flat.S D.iface C.flat.leaves × ClockConv C.flat.S D.iface)
  | [], _ => []
  | c :: cs, base =>
    (c, C.clock c, ⟨((C.clock c).stages.map (·.log)).toArray, base⟩) ::
      clockList C cs (base + (C.clock c).stages.length + 1)

/-- The values of every context of a list of clocks' conversions: those
of the clock whose contexts it is (`ClockConv.vals`), the empty log
elsewhere. -/
def ctxValsOf {S : Scope} {I : Interface} (leaves : (j : Fin S.length) → Leaf S[j].2)
    (cvs : List (ClockConv S I)) : CtxVals I leaves := fun O R env resets n =>
  match cvs.find? (fun cv => cv.base ≤ n && n ≤ cv.base + cv.logs.size) with
  | some cv => cv.vals leaves O R env resets (n - cv.base)
  | none => LogVals.empty

/-- Clocks' conversions whose contexts follow each other from `base`. -/
def ChainFrom {S : Scope} {I : Interface} : List (ClockConv S I) → Nat → Prop
  | [], _ => True
  | cv :: cvs, base => cv.base = base ∧ ChainFrom cvs (base + cv.logs.size + 1)

/-- What a leaf's root says of the next-state circuits `nx` of its leaf
(on each clock, `none` for a clock the design does not declare), given
what it means that node `i` computes the circuit `x` of clock `c`
(`N c τ x i`): a register's next node computes its next state on its
clock, or the next state is `Mux(rs, init, e)` with `rs` the root's reset
and the next node computing `e`; a memory's ports are its two write
ports' enable, address and data on its clock; an extern's action calls
are, per method, its port's enable and argument on the method's
clock; a reset level and a childless node take nothing. -/
def RootSpec {S : Scope} {I : Interface} (N : String → (τ : Ty) → Circuit S I τ → Nat → Prop)
    (σ : Binding) :
    {J : Interface} → (l : Leaf J) → (String → Option (l.Next S I)) → LeafRoot → Prop
  | _, .reg r, nx, .reg rr =>
    match nx (σ.clock r.clock) with
    | none => True
    | some x =>
      (∃ rs e, rr.reset = some rs ∧ x = .mux (.inputReset rs) (.const r.init) e ∧
        N (σ.clock r.clock) r.ty e rr.next) ∨
      (rr.reset = none ∧ N (σ.clock r.clock) r.ty x rr.next)
  | _, .mem m, nx, .mem mr =>
    match nx (σ.clock m.clock) with
    | none => True
    | some (p0, p1) =>
      ∃ e₀ a₀ d₀ e₁ a₁ d₁, mr.ports = [(e₀, a₀, d₀), (e₁, a₁, d₁)] ∧
        N (σ.clock m.clock) _ p0.en e₀ ∧ N (σ.clock m.clock) _ p0.addr a₀ ∧
        N (σ.clock m.clock) _ p0.data d₀ ∧ N (σ.clock m.clock) _ p1.en e₁ ∧
        N (σ.clock m.clock) _ p1.addr a₁ ∧ N (σ.clock m.clock) _ p1.data d₁
  | _, .extern _ J _, nx, .extern er =>
    ∀ (k : Fin J.actions.length) (next : ExternNext S I J),
      nx (σ.clock J.actions[k].clock) = some next →
      ∃ en arg, er.actions[k.val]? = some (en, arg) ∧
        N (σ.clock J.actions[k].clock) _ (next.ports k).en en ∧
        N (σ.clock J.actions[k].clock) _ (next.ports k).arg arg
  | _, .rst _ _, _, .childless => True
  | _, .childless _ _, _, .childless => True
  | _, _, _, _ => False

/-- The values of the contexts of a compiled design's clocks: each clock's
stages' logs (`ClockConv.vals`), in the contexts `buildM` converts them
in (`clockConvs`). -/
def ctxValsC (D : Design) (C : Compiled D) : CtxVals D.iface C.flat.leaves :=
  ctxValsOf C.flat.leaves ((clockConvs D C).map (·.2.2))

/-- The context of the leaves' next states of clock `c` in `buildM`. -/
def ctxOfC (D : Design) (C : Compiled D) (c : String) : Nat :=
  match (clockConvs D C).lookup c with
  | some (_, cv) => cv.base + cv.logs.size
  | none => 0

/-- Two lists related element by element. -/
def Forall2 {α β : Type} (R : α → β → Prop) : List α → List β → Prop
  | [], [] => True
  | a :: as, b :: bs => R a b ∧ Forall2 R as bs
  | _, _ => False

/-- A value method's output of a stage, if the stage is the value
method `m`'s. -/
def _root_.Tuna.StageOut.valueOf {S : Scope} {I : Interface} (m : Fin I.values.length) :
    StageOut S I → Option (ValueOut S I I.values[m].ret)
  | .value m' o => if h : m' = m then some (h ▸ o) else none
  | _ => none

/-- An action method's `ok` of a stage, if the stage is the action method
`m`'s. -/
def _root_.Tuna.StageOut.actionOf {S : Scope} {I : Interface} (m : Fin I.actions.length) :
    StageOut S I → Option (Circuit S I .bool)
  | .action m' ok => if m' = m then some ok else none
  | _ => none

/-- The stage whose `ret` and `ok` `buildM` converts for value method `m`:
the last of the first clock whose schedule reads `m`. -/
def foundValue (D : Design) (C : Compiled D) (m : Fin D.iface.values.length) :
    Option (ClockConv C.flat.S D.iface × Nat × ValueOut C.flat.S D.iface D.iface.values[m].ret) :=
  (clockConvs D C).findSome? fun (_, cc, cv) =>
    (lastOut cc.stages fun
      | .value m' o => if h : m' = m then some (h ▸ o) else none
      | _ => none).map (cv, ·)

/-- The stage whose `ok` `buildM` converts for action method `m`. -/
def foundAction (D : Design) (C : Compiled D) (m : Fin D.iface.actions.length) :
    Option (ClockConv C.flat.S D.iface × Nat × Circuit C.flat.S D.iface .bool) :=
  (clockConvs D C).findSome? fun (_, cc, cv) =>
    (lastOut cc.stages fun
      | .action m' ok => if m' = m then some ok else none
      | _ => none).map (cv, ·)

/-- A value method's position, if the stage is a value method's. -/
def _root_.Tuna.StageOut.valueIdx {S : Scope} {I : Interface} : StageOut S I → Option Nat
  | .value m _ => some m.val
  | _ => none

/-- An action method's position, if the stage is an action method's. -/
def _root_.Tuna.StageOut.actionIdx {S : Scope} {I : Interface} : StageOut S I → Option Nat
  | .action m _ => some m.val
  | _ => none

/-- A rule's stage with its position: the position, the rule's name and
its `fire`. -/
def ruleAt {S : Scope} {I : Interface} (p : Nat × Stage S I) : Option (Nat × String × Circuit S I .bool) :=
  match p.2.out with
  | .rule name fire => some (p.1, name, fire)
  | _ => none

/-- An extern's action calls on clocks other than `c` are not enabled in
the next-state circuits `next` of a tick of `c`, evaluated by `ev`: the
netlist takes each action call on its method's clock only (the
SystemVerilog instance's port is driven by that clock's circuits), where
the circuits of a tick present every action port. A well-formed design
calls an action method only from its clock's schedule, so that the
other clocks' enables are constant `0`. -/
def Leaf.IdleOff {S : Scope} {I : Interface} (c : String) (σ : Binding)
    (ev : {τ : Ty} → Circuit S I τ → τ.denote) :
    {J : Interface} → (l : Leaf J) → l.Next S I → Prop
  | _, .extern _ J _, next => ∀ k : Fin J.actions.length, σ.clock J.actions[k].clock ≠ c →
      ev (next.ports k).en ≠ 1#1
  | _, _, _ => True

/-- The extern action calls of a tick of `c` of a compiled design are on
`c` (`Leaf.IdleOff`), on every state, environment and resets. -/
def _root_.Tuna.Compiled.ExternsIdle {D : Design} (C : Compiled D) (c : String) : Prop :=
  ∀ (O : Oracle) (R : (j : Fin C.flat.S.length) → (C.flat.leaves j).State O) (env : TickEnv D.iface)
    (resets : String → Bool) (j : Fin C.flat.S.length),
    Leaf.IdleOff c (C.flat.body.binds j)
      (fun x => x.eval O C.flat.leaves R env resets ((C.clock c).run O R env resets).vals)
      (C.flat.leaves j) ((C.clock c).next j)

/-- No method that clock `c`'s schedule calls is called by the schedule of
another declared clock: the netlist has one `ret` and `ok` node per value
method and one `ok` node per action method (a port each), converted from
the first clock whose schedule calls it. -/
def _root_.Tuna.Compiled.MethodsApart {D : Design} (C : Compiled D) (c : String) : Prop :=
  ∀ c' ∈ D.clocks, c' ≠ c → ∀ s ∈ (C.clock c').stages, ∀ s' ∈ (C.clock c).stages,
    (s.out.valueIdx.isSome → s.out.valueIdx ≠ s'.out.valueIdx) ∧
      (s.out.actionIdx.isSome → s.out.actionIdx ≠ s'.out.actionIdx)

/-! ## The values of a netlist -/

section Values

variable {S : Scope} {I : Interface} (O : Oracle) (leaves : (j : Fin S.length) → Leaf S[j].2)
  (R : (j : Fin S.length) → (leaves j).State O) (env : TickEnv I) (resets : String → Bool)

/-- `values_extends` at a position, as the conversion reads it. -/
theorem Netlist.values_extends' {b b' : Builder} (hb : b.Wf) (he : b.Extends b') {i : Nat}
    (hi : i < b.nodes.size) :
    (Netlist.values O leaves R env resets b'.nodes)[i]?.getD 0 =
      (Netlist.values O leaves R env resets b.nodes)[i]?.getD 0 := by
  rw [Netlist.values_extends hb he i hi]

end Values

/-! ## Netlists that grow -/

/-! ## Gates of typed circuits -/

/-- A gate made from a unary operator folds as the operator computes, at
the widths of its type. -/
theorem fold_unop_toNat {σ τ : Ty} (op : Unop σ τ) (x : σ.denote) :
    fold (Op.ofUnop op) τ.width [(σ.width, x.toNat)] = some (op.eval x).toNat := by
  cases op <;> simp [fold, Op.ofUnop]

/-- A gate made from a binary operator folds as the operator computes, at
the widths of its type. -/
theorem fold_binop_toNat {σ₁ σ₂ τ : Ty} (op : Binop σ₁ σ₂ τ) (x : σ₁.denote) (y : σ₂.denote) :
    fold (Op.ofBinop op) τ.width [(σ₁.width, x.toNat), (σ₂.width, y.toNat)] =
      some (op.eval x y).toNat := by
  cases op <;> simp [fold, Op.ofBinop]

/-- The low bit of a 1-bit value is whether it is `1#1`. -/
theorem toNat_mod_two_eq_one_iff (x : BitVec 1) : x.toNat % 2 = 1 ↔ x = 1#1 := by
  constructor
  · intro h
    apply BitVec.eq_of_toNat_eq
    have := x.isLt
    simp only [BitVec.toNat_ofNat]
    omega
  · rintro rfl
    rfl

/-! ## The conversion's monad -/

theorem run_bind' {σ α β : Type} (x : StateM σ α) (f : α → StateM σ β) (s : σ) :
    (x >>= f).run s = (f (x.run s).1).run (x.run s).2 := rfl

theorem run_get' {σ : Type} (s : σ) : (get : StateM σ σ).run s = (s, s) := rfl

section Run

variable {S : Scope} {I : Interface}

theorem node_run (n : Node) (cv : Conv S I) :
    (node n).run cv = (((mkNode n).run cv.1).1, (((mkNode n).run cv.1).2, cv.2)) := rfl

theorem withSeen_run_some {τ : Ty} (ctx : Nat) (c : Circuit S I τ)
    (build : StateM (Conv S I) Nat) (cv : Conv S I) {i : Nat}
    (hf : findSeen cv.2 (ctx, Circuit.shape 5 c) c = some i) :
    (withSeen ctx c build).run cv = (i, cv) := by
  simp only [withSeen, run_bind', run_get', hf]
  rfl

theorem withSeen_run_none {τ : Ty} (ctx : Nat) (c : Circuit S I τ)
    (build : StateM (Conv S I) Nat) (cv : Conv S I)
    (hf : findSeen cv.2 (ctx, Circuit.shape 5 c) c = none) :
    (withSeen ctx c build).run cv =
      ((build.run cv).1, ((build.run cv).2.1,
        (build.run cv).2.2.insert (ctx, Circuit.shape 5 c)
          (⟨τ, c, (build.run cv).1⟩ :: (build.run cv).2.2.getD (ctx, Circuit.shape 5 c) []))) := by
  simp only [withSeen, run_bind', run_get', hf]
  rfl

end Run

/-! ## Leaves as the netlist reads them -/

section Leaves

variable (O : Oracle)

/-- A register's value method reads its value, as `.reg` does. -/
theorem Leaf.value_of_reg {J : Interface} (l : Leaf J) {r : Reg} (h : l.kind = .reg r)
    (st : l.State O) (m : Fin J.values.length) (x : J.values[m].arg.denote) :
    (l.value O st m x).toNat = Leaf.regVal O l st := by
  cases l <;> simp only [Leaf.kind, reduceCtorEq] at h
  obtain ⟨_ | _ | k, hm⟩ := m
  · rfl
  · rfl
  · simp only [Reg.iface, List.length_cons, List.length_nil] at hm; omega

/-- A reset level's value method reads its level, as `.reg` does. -/
theorem Leaf.value_of_rst {J : Interface} (l : Leaf J) {rs clock : String}
    (h : l.kind = .rst rs clock) (st : l.State O) (m : Fin J.values.length)
    (x : J.values[m].arg.denote) :
    (l.value O st m x).toNat = Leaf.regVal O l st := by
  cases l <;> simp only [Leaf.kind, reduceCtorEq] at h
  obtain ⟨_ | k, hm⟩ := m
  · rfl
  · exact absurd hm (by simp [Interface.resetLevel])

/-- A memory's value method reads its entry, as `.memRead` does. -/
theorem Leaf.value_of_mem {J : Interface} (l : Leaf J) {mm : Mem} (h : l.kind = .mem mm)
    (st : l.State O) (m : Fin J.values.length) (x : J.values[m].arg.denote) :
    (l.value O st m x).toNat = Leaf.memVal O l st x.toNat := by
  cases l <;> simp only [Leaf.kind, reduceCtorEq] at h
  obtain ⟨_ | _ | k, hm⟩ := m
  · simp only [Leaf.value, Leaf.memVal, BitVec.ofNat_toNat]
    exact congrArg (fun v => (st v).toNat) (BitVec.setWidth_eq _).symm
  · simp only [Leaf.value, Leaf.memVal, BitVec.ofNat_toNat]
    exact congrArg (fun v => (st v).toNat) (BitVec.setWidth_eq _).symm
  · simp only [Mem.iface, List.length_cons, List.length_nil] at hm; omega

/-- An extern's value method, as `.extValue` reads it. -/
theorem Leaf.value_of_extern {J : Interface} (l : Leaf J) {e : String} {J' : Interface}
    {args : ExternArgs} (h : l.kind = .extern e J' args)
    (st : l.State O) (m : Fin J.values.length) (x : J.values[m].arg.denote) :
    (l.value O st m x).toNat = Leaf.extVal O l st m x.toNat := by
  cases l <;> simp only [Leaf.kind, reduceCtorEq] at h
  simp [Leaf.extVal, m.isLt]

/-- A childless node's value methods read `0`. -/
theorem Leaf.value_of_childless {J : Interface} (l : Leaf J) (h : l.kind = .childless)
    (st : l.State O) (m : Fin J.values.length) (x : J.values[m].arg.denote) :
    l.value O st m x = 0 := by
  cases l <;> simp only [Leaf.kind, reduceCtorEq] at h
  rfl

/-- An extern's readiness, as `.extReady` reads it. -/
theorem Leaf.ready_of_extern {J : Interface} (l : Leaf J) {e : String} {J' : Interface}
    {args : ExternArgs} (h : l.kind = .extern e J' args)
    (st : l.State O) (m : Fin J.actions.length) (x : J.actions[m].arg.denote) :
    (BitVec.ofBool (l.ready O st m x)).toNat = Leaf.extReadyVal O l st m x.toNat := by
  cases l <;> simp only [Leaf.kind, reduceCtorEq] at h
  simp only [Leaf.extReadyVal, m.isLt, ↓reduceDIte, BitVec.ofNat_toNat, BitVec.setWidth_eq]
  cases Leaf.ready O _ st m x <;> rfl

/-- Every leaf but an extern accepts every call. -/
theorem Leaf.ready_of_not_extern {J : Interface} (l : Leaf J)
    (h : ∀ e J' args, l.kind ≠ .extern e J' args)
    (st : l.State O) (m : Fin J.actions.length) (x : J.actions[m].arg.denote) :
    l.ready O st m x = true := by
  cases l
  · rfl
  · rfl
  · exact absurd rfl (h _ _ _)
  · exact absurd m.isLt (by simp [Interface.resetLevel])
  · rfl

end Leaves

theorem Builder.width_eq (b : Builder) (i : Nat) :
    b.width i = (b.nodes[i]?.map Node.width).getD 0 := by
  unfold Builder.width Builder.get
  cases b.nodes[i]? <;> rfl

section Inv

variable {S : Scope} {I : Interface} (leaves : (j : Fin S.length) → Leaf S[j].2)
  (ctxVals : CtxVals I leaves)

theorem Conv.NodeOf.mono {b b' : Builder} {ctx : Nat} {τ : Ty} {c : Circuit S I τ} {i : Nat}
    (h : Conv.NodeOf leaves ctxVals b ctx c i) (hb : b.Wf) (he : b.Extends b') :
    Conv.NodeOf leaves ctxVals b' ctx c i := by
  obtain ⟨hi, hw, hv⟩ := h
  refine ⟨by have := he.1; omega, ?_, fun O R env resets => ?_⟩
  · rw [he.width hi, hw]
  · rw [Netlist.values_extends' O leaves R env resets hb he hi, hv]

/-- What a node that computes a circuit gives its readers. -/
theorem Conv.NodeOf.prior {b : Builder} {ctx : Nat} {τ : Ty} {c : Circuit S I τ} {i : Nat}
    (h : Conv.NodeOf leaves ctxVals b ctx c i) (O : Oracle)
    (R : (j : Fin S.length) → (leaves j).State O) (env : TickEnv I) (resets : String → Bool) :
    Netlist.prior O leaves R env resets b.nodes i =
      (τ.width, (c.eval O leaves R env resets (ctxVals O R env resets ctx)).toNat) := by
  unfold Netlist.prior
  rw [← Builder.width_eq, h.2.1, h.2.2]

theorem Conv.Gives.of_extends {ctx : Nat} {τ : Ty} {c : Circuit S I τ} {cv₀ cv cv' : Conv S I}
    {i : Nat} (h : Conv.Gives leaves ctxVals ctx c cv i cv') (he : cv₀.1.Extends cv.1) :
    Conv.Gives leaves ctxVals ctx c cv₀ i cv' :=
  ⟨h.1, he.trans h.2.1, h.2.2⟩

/-- `node` keeps the invariant and adds a node of the node's value and
width. -/
theorem node_correct (hmk : Adder mkNode) {cv : Conv S I} {n : Node}
    {i : Nat} {cv' : Conv S I} (hinv : Conv.Inv leaves ctxVals cv)
    (hargs : ∀ a ∈ n.args, a < cv.1.nodes.size)
    (h : (node n).run cv = (i, cv')) :
    Conv.Inv leaves ctxVals cv' ∧ cv.1.Extends cv'.1 ∧ i < cv'.1.nodes.size ∧
      cv'.1.width i = n.width ∧
      ∀ (O : Oracle) (R : (j : Fin S.length) → (leaves j).State O) (env : TickEnv I)
        (resets : String → Bool),
        (Netlist.values O leaves R env resets cv'.1.nodes)[i]?.getD 0 =
          n.valueIn O leaves R env resets cv.1.nodes := by
  rw [node_run] at h
  generalize hm : (mkNode n).run cv.1 = p at h
  obtain ⟨i', b'⟩ := p
  cases h
  obtain ⟨hwf, hext, hlt, hw, hval⟩ := hmk _ _ _ _ hinv.1 hargs hm
  refine ⟨⟨hwf, fun key l hl e he => ?_⟩, hext, hlt, hw, fun O R env resets => hval O leaves R env resets⟩
  exact (hinv.2 key l hl e he).mono leaves ctxVals hinv.1 hext

/-- `node` gives a node that computes a circuit when the node's value is
the circuit's. -/
theorem node_gives (hmk : Adder mkNode) {ctx : Nat} {τ : Ty}
    {c : Circuit S I τ} {cv : Conv S I} {n : Node} {i : Nat} {cv' : Conv S I}
    (hinv : Conv.Inv leaves ctxVals cv) (h : (node n).run cv = (i, cv'))
    (hargs : ∀ a ∈ n.args, a < cv.1.nodes.size) (hw : n.width = τ.width)
    (hv : ∀ (O : Oracle) (R : (j : Fin S.length) → (leaves j).State O) (env : TickEnv I)
        (resets : String → Bool),
        n.valueIn O leaves R env resets cv.1.nodes =
          (c.eval O leaves R env resets (ctxVals O R env resets ctx)).toNat) :
    Conv.Gives leaves ctxVals ctx c cv i cv' := by
  obtain ⟨hinv', he, hlt, hw', hval⟩ := node_correct leaves ctxVals hmk hinv hargs h
  exact ⟨hinv', he, hlt, hw'.trans hw, fun O R env resets => (hval O R env resets).trans (hv O R env resets)⟩

theorem mem_getD_nil {α : Type} {x : α} {o : Option (List α)} (h : x ∈ o.getD []) :
    ∃ l, o = some l ∧ x ∈ l := by
  cases o with
  | none => simp at h
  | some l => exact ⟨l, rfl, h⟩

/-- `withSeen` gives what `build` gives, or the node recorded for the
circuit. -/
theorem withSeen_correct {ctx : Nat} {τ : Ty} {c : Circuit S I τ}
    {build : StateM (Conv S I) Nat} {cv : Conv S I} {i : Nat} {cv' : Conv S I}
    (hinv : Conv.Inv leaves ctxVals cv)
    (hbuild : ∀ i cv', build.run cv = (i, cv') → Conv.Gives leaves ctxVals ctx c cv i cv')
    (h : (withSeen ctx c build).run cv = (i, cv')) : Conv.Gives leaves ctxVals ctx c cv i cv' := by
  cases hf : findSeen cv.2 (ctx, Circuit.shape 5 c) c with
  | some i' =>
    rw [withSeen_run_some ctx c build cv hf] at h
    cases h
    refine ⟨hinv, Builder.Extends.refl _, ?_⟩
    unfold findSeen at hf
    obtain ⟨⟨τ', c', i''⟩, hmem, hfe⟩ := List.exists_of_findSome?_eq_some hf
    have hb := (Circuit.fastBeq c' c).2
    by_cases hbeq : (Circuit.fastBeq c' c).1 = true
    · simp only [hbeq, ↓reduceIte, Option.some.injEq] at hfe
      subst hfe
      obtain ⟨rfl, hc⟩ := Circuit.eq_of_beq c' c (hb ▸ hbeq)
      cases hc
      rw [Std.HashMap.getD_eq_getD_getElem?] at hmem
      obtain ⟨l, hl, hmem⟩ := mem_getD_nil hmem
      exact hinv.2 _ l hl _ hmem
    · simp only [hbeq, Bool.false_eq_true, ↓reduceIte, reduceCtorEq] at hfe
  | none =>
    rw [withSeen_run_none ctx c build cv hf] at h
    obtain ⟨hinv2, he2, hn2⟩ := hbuild _ _ rfl
    cases h
    refine ⟨⟨hinv2.1, fun key l hl e he => ?_⟩, he2, hn2⟩
    rw [Std.HashMap.getElem?_insert] at hl
    split at hl
    · rename_i hk
      have hk : (ctx, Circuit.shape 5 c) = key := by simpa using hk
      subst hk
      cases hl
      rcases List.mem_cons.mp he with rfl | he
      · exact hn2
      · rw [Std.HashMap.getD_eq_getD_getElem?] at he
        obtain ⟨l', hl', he⟩ := mem_getD_nil he
        exact hinv2.2 _ l' hl' _ he
    · exact hinv2.2 key l hl e he

end Inv

/-! ## Nodes of typed circuits -/

section Nodes

variable {S : Scope} {I : Interface} (O : Oracle) (leaves : (j : Fin S.length) → Leaf S[j].2)
  (R : (j : Fin S.length) → (leaves j).State O) (env : TickEnv I) (resets : String → Bool)
  (p : Nat → Nat × Nat)

theorem Node.value_unop {σ τ : Ty} (op : Unop σ τ) (w a : Nat) :
    (Node.gate (Op.ofUnop op) w [a]).value O leaves R env resets p =
      (fold (Op.ofUnop op) w [p a]).getD 0 := by
  cases op <;> rfl

theorem Node.value_binop {σ₁ σ₂ τ : Ty} (op : Binop σ₁ σ₂ τ) (w a₁ a₂ : Nat) :
    (Node.gate (Op.ofBinop op) w [a₁, a₂]).value O leaves R env resets p =
      (fold (Op.ofBinop op) w [p a₁, p a₂]).getD 0 := by
  cases op <;> rfl

theorem Node.value_reg (j : Fin S.length) (m : Fin S[j].2.values.length)
    (x : S[j].2.values[m].arg.denote) {r : Reg} (hk : (leaves j).kind = .reg r) :
    (Node.reg j S[j].2.values[m].ret.width).value O leaves R env resets p =
      ((leaves j).value O (R j) m x).toNat := by
  obtain ⟨j, hj⟩ := j
  simp only [Node.value, hj, ↓reduceDIte]
  rw [← Leaf.value_of_reg O (leaves ⟨j, hj⟩) hk (R ⟨j, hj⟩) m x]
  try exact Nat.mod_eq_of_lt (BitVec.isLt _)

theorem Node.value_rst (j : Fin S.length) (m : Fin S[j].2.values.length)
    (x : S[j].2.values[m].arg.denote) {rs clock : String} (hk : (leaves j).kind = .rst rs clock) :
    (Node.reg j S[j].2.values[m].ret.width).value O leaves R env resets p =
      ((leaves j).value O (R j) m x).toNat := by
  obtain ⟨j, hj⟩ := j
  simp only [Node.value, hj, ↓reduceDIte]
  rw [← Leaf.value_of_rst O (leaves ⟨j, hj⟩) hk (R ⟨j, hj⟩) m x]
  try exact Nat.mod_eq_of_lt (BitVec.isLt _)

theorem Node.value_memRead (j : Fin S.length) (m : Fin S[j].2.values.length)
    (x : S[j].2.values[m].arg.denote) {mm : Mem} (hk : (leaves j).kind = .mem mm) {a : Nat}
    (ha : (p a).2 = x.toNat) :
    (Node.memRead j S[j].2.values[m].ret.width a).value O leaves R env resets p =
      ((leaves j).value O (R j) m x).toNat := by
  obtain ⟨j, hj⟩ := j
  simp only [Node.value, hj, ↓reduceDIte, ha]
  rw [← Leaf.value_of_mem O (leaves ⟨j, hj⟩) hk (R ⟨j, hj⟩) m x]
  try exact Nat.mod_eq_of_lt (BitVec.isLt _)

theorem Node.value_extValue (j : Fin S.length) (m : Fin S[j].2.values.length)
    (x : S[j].2.values[m].arg.denote) {e : String} {J' : Interface} {args : ExternArgs}
    (hk : (leaves j).kind = .extern e J' args) {a : Nat} (ha : (p a).2 = x.toNat) :
    (Node.extValue j m S[j].2.values[m].ret.width a).value O leaves R env resets p =
      ((leaves j).value O (R j) m x).toNat := by
  obtain ⟨j, hj⟩ := j
  simp only [Node.value, hj, ↓reduceDIte, ha]
  rw [← Leaf.value_of_extern O (leaves ⟨j, hj⟩) hk (R ⟨j, hj⟩) m x]
  try exact Nat.mod_eq_of_lt (BitVec.isLt _)

theorem Node.value_extReady (j : Fin S.length) (m : Fin S[j].2.actions.length)
    (x : S[j].2.actions[m].arg.denote) {e : String} {J' : Interface} {args : ExternArgs}
    (hk : (leaves j).kind = .extern e J' args) {a : Nat} (ha : (p a).2 = x.toNat) :
    (Node.extReady j m a).value O leaves R env resets p =
      (BitVec.ofBool ((leaves j).ready O (R j) m x)).toNat := by
  obtain ⟨j, hj⟩ := j
  simp only [Node.value, hj, ↓reduceDIte, ha]
  rw [← Leaf.ready_of_extern O (leaves ⟨j, hj⟩) hk (R ⟨j, hj⟩) m x]

end Nodes

/-! ## Converting one circuit -/

section Convert

variable {S : Scope} {I : Interface} (leaves : (j : Fin S.length) → Leaf S[j].2)
  (ctxVals : CtxVals I leaves)

/-- The conversion of a circuit in the context `ctx` is correct: from a
state with the invariant, given a converter of `prev*` wires that is
(`Conv.PrevSound`), `addCircuitWith` gives a node that computes the
circuit, keeps the invariant and only grows the netlist. -/
theorem addCircuitWith_correct (hmk : Adder mkNode) (ctx : Nat)
    (prev : {τ : Ty} → Circuit S I τ → StateM (Conv S I) Nat)
    (hprev : Conv.PrevSound leaves ctxVals ctx prev) :
    ∀ {τ : Ty} (c : Circuit S I τ) (cv : Conv S I) (i : Nat) (cv' : Conv S I),
      Conv.Inv leaves ctxVals cv → (addCircuitWith leaves ctx prev c).run cv = (i, cv') →
        Conv.Gives leaves ctxVals ctx c cv i cv' := by
  intro τ c
  induction c with
  | const v =>
    intro cv i cv' hinv h
    rw [addCircuitWith] at h
    refine withSeen_correct leaves ctxVals hinv (fun i cv' hb => ?_) h
    refine node_gives leaves ctxVals hmk hinv hb (by simp [Node.args]) rfl
      (fun O R env resets => ?_)
    simp only [Node.valueIn, Node.value, Circuit.eval]
    exact Nat.mod_eq_of_lt v.isLt
  | unop op a iha =>
    intro cv i cv' hinv h
    rw [addCircuitWith] at h
    refine withSeen_correct leaves ctxVals hinv (fun i cv' hb => ?_) h
    rw [run_bind'] at hb
    rcases h1 : (addCircuitWith leaves ctx prev a).run cv with ⟨ia, cv1⟩
    rw [h1] at hb
    obtain ⟨hinv1, he1, hna⟩ := iha cv ia cv1 hinv h1
    refine (node_gives leaves ctxVals hmk hinv1 hb (by simpa [Node.args] using hna.1)
      rfl (fun O R env resets => ?_)).of_extends
      leaves ctxVals he1
    simp only [Node.valueIn, Node.value_unop, hna.prior, Circuit.eval, fold_unop_toNat, Option.getD_some]
  | binop op a b iha ihb =>
    intro cv i cv' hinv h
    rw [addCircuitWith] at h
    refine withSeen_correct leaves ctxVals hinv (fun i cv' hb => ?_) h
    rw [run_bind'] at hb
    rcases h1 : (addCircuitWith leaves ctx prev a).run cv with ⟨ia, cv1⟩
    rw [h1] at hb
    rw [run_bind'] at hb
    rcases h2 : (addCircuitWith leaves ctx prev b).run cv1 with ⟨ib, cv2⟩
    rw [h2] at hb
    obtain ⟨hinv1, he1, hna⟩ := iha cv ia cv1 hinv h1
    obtain ⟨hinv2, he2, hnb⟩ := ihb cv1 ib cv2 hinv1 h2
    have hna := hna.mono leaves ctxVals hinv1.1 he2
    refine (node_gives leaves ctxVals hmk hinv2 hb
      (by have := hna.1; have := hnb.1; simp only [Node.args, List.mem_cons, List.not_mem_nil, or_false]; omega)
      rfl (fun O R env resets => ?_)).of_extends
      leaves ctxVals (he1.trans he2)
    simp only [Node.valueIn, Node.value_binop, hna.prior, hnb.prior, Circuit.eval, fold_binop_toNat,
      Option.getD_some]
  | mux x t e ihx iht ihe =>
    intro cv i cv' hinv h
    rw [addCircuitWith] at h
    refine withSeen_correct leaves ctxVals hinv (fun i cv' hb => ?_) h
    rw [run_bind'] at hb
    rcases h1 : (addCircuitWith leaves ctx prev x).run cv with ⟨ix, cv1⟩
    rw [h1] at hb
    rw [run_bind'] at hb
    rcases h2 : (addCircuitWith leaves ctx prev t).run cv1 with ⟨it, cv2⟩
    rw [h2] at hb
    rw [run_bind'] at hb
    rcases h3 : (addCircuitWith leaves ctx prev e).run cv2 with ⟨ie, cv3⟩
    rw [h3] at hb
    obtain ⟨hinv1, he1, hnx⟩ := ihx cv ix cv1 hinv h1
    obtain ⟨hinv2, he2, hnt⟩ := iht cv1 it cv2 hinv1 h2
    obtain ⟨hinv3, he3, hne⟩ := ihe cv2 ie cv3 hinv2 h3
    have hnx := (hnx.mono leaves ctxVals hinv1.1 he2).mono leaves ctxVals hinv2.1 he3
    have hnt := hnt.mono leaves ctxVals hinv2.1 he3
    refine (node_gives leaves ctxVals hmk hinv3 hb
      (by
        have := hnx.1; have := hnt.1; have := hne.1
        simp only [Node.args, List.mem_cons, List.not_mem_nil, or_false]; omega)
      rfl (fun O R env resets => ?_)).of_extends
      leaves ctxVals ((he1.trans he2).trans he3)
    simp only [Node.valueIn, Node.value, hnx.prior, hnt.prior, hne.prior, Circuit.eval,
      toNat_mod_two_eq_one_iff]
    split <;> exact Nat.mod_eq_of_lt (BitVec.isLt _)
  | leafValue j m arg iha =>
    intro cv i cv' hinv h
    rw [addCircuitWith] at h
    refine withSeen_correct leaves ctxVals hinv (fun i cv' hb => ?_) h
    split at hb
    · rename_i r hk
      exact node_gives leaves ctxVals hmk hinv hb (by simp [Node.args]) rfl
        (fun O R env resets => Node.value_reg O leaves R env resets _ j m _ hk)
    · rename_i mm hk
      rw [run_bind'] at hb
      rcases h1 : (addCircuitWith leaves ctx prev arg).run cv with ⟨ia, cv1⟩
      rw [h1] at hb
      obtain ⟨hinv1, he1, hna⟩ := iha cv ia cv1 hinv h1
      exact (node_gives leaves ctxVals hmk hinv1 hb (by simpa [Node.args] using hna.1)
        rfl (fun O R env resets => by
          unfold Node.valueIn
          refine Node.value_memRead O leaves R env resets _ j m _ hk ?_
          rw [hna.prior])).of_extends leaves ctxVals he1
    · rename_i e J' args hk
      rw [run_bind'] at hb
      rcases h1 : (addCircuitWith leaves ctx prev arg).run cv with ⟨ia, cv1⟩
      rw [h1] at hb
      obtain ⟨hinv1, he1, hna⟩ := iha cv ia cv1 hinv h1
      exact (node_gives leaves ctxVals hmk hinv1 hb (by simpa [Node.args] using hna.1)
        rfl (fun O R env resets => by
          unfold Node.valueIn
          refine Node.value_extValue O leaves R env resets _ j m _ hk ?_
          rw [hna.prior])).of_extends leaves ctxVals he1
    · rename_i rs clock hk
      exact node_gives leaves ctxVals hmk hinv hb (by simp [Node.args]) rfl
        (fun O R env resets => Node.value_rst O leaves R env resets _ j m _ hk)
    · rename_i hk
      refine node_gives leaves ctxVals hmk hinv hb (by simp [Node.args]) rfl
        (fun O R env resets => ?_)
      simp only [Node.valueIn, Node.value, Nat.zero_mod, Circuit.eval,
        Leaf.value_of_childless _ _ hk]
      rfl
  | leafReady j m arg iha =>
    intro cv i cv' hinv h
    rw [addCircuitWith] at h
    refine withSeen_correct leaves ctxVals hinv (fun i cv' hb => ?_) h
    split at hb
    · rename_i e J' args hk
      rw [run_bind'] at hb
      rcases h1 : (addCircuitWith leaves ctx prev arg).run cv with ⟨ia, cv1⟩
      rw [h1] at hb
      obtain ⟨hinv1, he1, hna⟩ := iha cv ia cv1 hinv h1
      exact (node_gives leaves ctxVals hmk hinv1 hb (by simpa [Node.args] using hna.1)
        rfl (fun O R env resets => by
          unfold Node.valueIn
          refine Node.value_extReady O leaves R env resets _ j m _ hk ?_
          rw [hna.prior])).of_extends leaves ctxVals he1
    · rename_i hk
      refine node_gives leaves ctxVals hmk hinv hb (by simp [Node.args]) rfl
        (fun O R env resets => ?_)
      simp only [Node.valueIn, Node.value, Circuit.eval, Leaf.ready_of_not_extern _ _ hk]
      rfl
  | inputArg m =>
    intro cv i cv' hinv h
    rw [addCircuitWith] at h
    refine withSeen_correct leaves ctxVals hinv (fun i cv' hb => ?_) h
    refine node_gives leaves ctxVals hmk hinv hb (by simp [Node.args]) rfl
      (fun O R env resets => ?_)
    simp only [Node.valueIn, Node.value, m.isLt, ↓reduceDIte, Circuit.eval]
    try exact Nat.mod_eq_of_lt (BitVec.isLt _)
  | inputEn m =>
    intro cv i cv' hinv h
    rw [addCircuitWith] at h
    refine withSeen_correct leaves ctxVals hinv (fun i cv' hb => ?_) h
    refine node_gives leaves ctxVals hmk hinv hb (by simp [Node.args]) rfl
      (fun O R env resets => ?_)
    simp only [Node.valueIn, Node.value, m.isLt, ↓reduceDIte, Circuit.eval]
    cases (env.actions m).isSome <;> rfl
  | inputActArg m =>
    intro cv i cv' hinv h
    rw [addCircuitWith] at h
    refine withSeen_correct leaves ctxVals hinv (fun i cv' hb => ?_) h
    refine node_gives leaves ctxVals hmk hinv hb (by simp [Node.args]) rfl
      (fun O R env resets => ?_)
    simp only [Node.valueIn, Node.value, m.isLt, ↓reduceDIte, Circuit.eval]
    try exact Nat.mod_eq_of_lt (BitVec.isLt _)
  | inputReset rs =>
    intro cv i cv' hinv h
    rw [addCircuitWith] at h
    refine withSeen_correct leaves ctxVals hinv (fun i cv' hb => ?_) h
    refine node_gives leaves ctxVals hmk hinv hb (by simp [Node.args]) rfl
      (fun O R env resets => ?_)
    simp only [Node.valueIn, Node.value, Circuit.eval]
    cases resets rs <;> rfl
  | prevRd j m =>
    intro cv i cv' hinv h
    rw [addCircuitWith] at h
    exact withSeen_correct leaves ctxVals hinv (fun i cv' hb => hprev _ rfl cv i cv' hinv hb) h
  | prevWr j m =>
    intro cv i cv' hinv h
    rw [addCircuitWith] at h
    exact withSeen_correct leaves ctxVals hinv (fun i cv' hb => hprev _ rfl cv i cv' hinv hb) h
  | prevData j m =>
    intro cv i cv' hinv h
    rw [addCircuitWith] at h
    exact withSeen_correct leaves ctxVals hinv (fun i cv' hb => hprev _ rfl cv i cv' hinv hb) h

end Convert

/-! ## Converting the circuits of a clock -/

section Stages

variable {S : Scope} {I : Interface} (leaves : (j : Fin S.length) → Leaf S[j].2)
  (ctxVals : CtxVals I leaves)

/-- The `prev*` wires of the first stage, which reads no log, are `0`, as
the empty log's. -/
theorem prevSound_zero (hmk : Adder mkNode) {ctx : Nat}
    (hctx : ∀ O R env resets, ctxVals O R env resets ctx = LogVals.empty) :
    Conv.PrevSound leaves ctxVals ctx (fun {τ} _ => node (.const τ.width 0)) := by
  intro τ w hw cv i cv' hinv h
  refine node_gives leaves ctxVals hmk hinv h (by simp [Node.args]) rfl
    (fun O R env resets => ?_)
  cases w <;> simp only [Circuit.isPrev, Bool.false_eq_true] at hw <;>
    simp [Node.valueIn, Node.value, Circuit.eval, hctx, LogVals.empty]

/-- A `prev*` wire of stage `k + 1` reads, by `HwLog.vals`, what stage
`k`'s log wire computes in the values before it. -/
theorem eval_prev_vals {log : HwLog S I} {O : Oracle} {R : (j : Fin S.length) → (leaves j).State O}
    {env : TickEnv I} {resets : String → Bool} {v : LogVals S} :
    (∀ (j : Fin S.length) (m : Fin S[j].2.values.length),
      ((Circuit.prevRd j m : Circuit S I .bool).eval O leaves R env resets
        (log.vals fun c => c.eval O leaves R env resets v)) =
        ((log j).rd m).eval O leaves R env resets v) ∧
    (∀ (j : Fin S.length) (m : Fin S[j].2.actions.length),
      ((Circuit.prevWr j m : Circuit S I .bool).eval O leaves R env resets
        (log.vals fun c => c.eval O leaves R env resets v)) =
        ((log j).wr m).eval O leaves R env resets v) ∧
    (∀ (j : Fin S.length) (m : Fin S[j].2.actions.length),
      ((Circuit.prevData j m : Circuit S I _).eval O leaves R env resets
        (log.vals fun c => c.eval O leaves R env resets v)) =
        ((log j).data m).eval O leaves R env resets v) := by
  refine ⟨fun j m => ?_, fun j m => ?_, fun j m => ?_⟩
  · simp only [Circuit.eval, HwLog.vals, LeafLog.vals, Table.get_map]
    exact ofBool_decide_eq_one _
  · simp only [Circuit.eval, HwLog.vals, LeafLog.vals, Table.get_map]
    exact ofBool_decide_eq_one _
  · simp only [Circuit.eval, HwLog.vals, LeafLog.vals, Table.get_map]

/-- The conversion of a circuit of stage `k` of a clock is correct: its
node computes the circuit in the values of the log before the stage
(`ClockConv.vals`), a `prev*` wire being the node of the previous stage's
log wire. -/
theorem addIn_correct (hmk : Adder mkNode) (cv : ClockConv S I)
    (hreads : cv.Reads leaves ctxVals) :
    ∀ (k : Nat), k ≤ cv.logs.size → ∀ {τ : Ty} (c : Circuit S I τ) (st : Conv S I) (i : Nat)
      (st' : Conv S I), Conv.Inv leaves ctxVals st → (addIn leaves cv k c).run st = (i, st') →
        Conv.Gives leaves ctxVals (cv.base + k) c st i st'
  | 0, _, _, c, st, i, st', hinv, h => by
    rw [addIn] at h
    exact addCircuitWith_correct leaves ctxVals hmk _ _
      (prevSound_zero leaves ctxVals hmk fun O R env resets => hreads O R env resets 0
        (Nat.zero_le _)) c st i st' hinv h
  | k + 1, hk, _, c, st, i, st', hinv, h => by
    rw [addIn] at h
    obtain ⟨log, hlog⟩ : ∃ log, cv.logs[k]? = some log :=
      ⟨cv.logs[k], Array.getElem?_eq_getElem (by omega)⟩
    rw [hlog] at h
    refine addCircuitWith_correct leaves ctxVals hmk _ _ ?_ c st i st' hinv h
    intro τ w hw st i st' hinv h
    have hv : ∀ O R env resets, ctxVals O R env resets (cv.base + (k + 1)) =
        log.vals fun c => c.eval O leaves R env resets (ctxVals O R env resets (cv.base + k)) := by
      intro O R env resets
      rw [hreads O R env resets (k + 1) hk, hreads O R env resets k (by omega)]
      simp only [ClockConv.vals, hlog]
    cases w with
    | prevRd j m =>
      obtain ⟨hinv', he, hlt, hw', hval⟩ := addIn_correct hmk cv hreads k (by omega) ((log j).rd m) st i st' hinv h
      refine ⟨hinv', he, hlt, hw', fun O R env resets => ?_⟩
      rw [hval, hv, (eval_prev_vals leaves).1]
    | prevWr j m =>
      obtain ⟨hinv', he, hlt, hw', hval⟩ := addIn_correct hmk cv hreads k (by omega) ((log j).wr m) st i st' hinv h
      refine ⟨hinv', he, hlt, hw', fun O R env resets => ?_⟩
      rw [hval, hv, (eval_prev_vals leaves).2.1]
    | prevData j m =>
      obtain ⟨hinv', he, hlt, hw', hval⟩ := addIn_correct hmk cv hreads k (by omega) ((log j).data m) st i st' hinv h
      refine ⟨hinv', he, hlt, hw', fun O R env resets => ?_⟩
      rw [hval, hv, (eval_prev_vals leaves).2.2]
    | _ => simp [Circuit.isPrev] at hw

/-- The conversion of a circuit of the leaves' next states of a clock is
correct: its node computes it in the values of the log after the last
stage. -/
theorem addNext_correct (hmk : Adder mkNode) (cv : ClockConv S I)
    (hreads : cv.Reads leaves ctxVals) {τ : Ty} (c : Circuit S I τ) {st : Conv S I} {i : Nat}
    {st' : Conv S I} (hinv : Conv.Inv leaves ctxVals st) (h : (addNext leaves cv c).run st = (i, st')) :
    Conv.Gives leaves ctxVals (cv.base + cv.logs.size) c st i st' :=
  addIn_correct leaves ctxVals hmk cv hreads _ (Nat.le_refl _) c st i st' hinv h

end Stages

/-! ## The clocks of a design -/

section Clocks

theorem clockConvs_eq (D : Design) (C : Compiled D) : clockConvs D C = clockList C D.clocks 0 := by
  have h : ∀ (cs : List String) acc base,
      (cs.foldl
        (fun (acc : Array (String × ClockCircuits C.flat.S D.iface C.flat.leaves ×
            ClockConv C.flat.S D.iface) × Nat) c =>
          let cc := C.clock c
          let cv : ClockConv C.flat.S D.iface := ⟨(cc.stages.map (·.log)).toArray, acc.2⟩
          (acc.1.push (c, (cc, cv)), acc.2 + cc.stages.length + 1)) (acc, base)).1.toList =
        acc.toList ++ clockList C cs base := by
    intro cs
    induction cs with
    | nil => intro acc base; simp [clockList]
    | cons c cs ih =>
      intro acc base
      rw [List.foldl_cons, ih]
      simp [clockList]
  simpa [clockConvs] using h D.clocks #[] 0

theorem chainFrom_clockList {D : Design} (C : Compiled D) :
    ∀ (cs : List String) (base : Nat), ChainFrom ((clockList C cs base).map (·.2.2)) base
  | [], _ => trivial
  | c :: cs, base => ⟨rfl, by simpa [clockList] using chainFrom_clockList C cs _⟩

theorem ChainFrom.le {S : Scope} {I : Interface} :
    ∀ {cvs : List (ClockConv S I)} {base : Nat}, ChainFrom cvs base → ∀ cv ∈ cvs, base ≤ cv.base
  | [], _, _, _, h => by simp at h
  | cv :: cvs, base, ⟨hb, hc⟩, cv', h => by
    rcases List.mem_cons.mp h with rfl | h
    · omega
    · have := ChainFrom.le hc cv' h
      omega

/-- Every clock of a chain reads `ctxValsOf` in its contexts. -/
theorem ChainFrom.reads {S : Scope} {I : Interface} (leaves : (j : Fin S.length) → Leaf S[j].2) :
    ∀ {cvs : List (ClockConv S I)} {base : Nat}, ChainFrom cvs base → ∀ cv ∈ cvs,
      cv.Reads leaves (ctxValsOf leaves cvs)
  | [], _, _, _, h => by simp at h
  | cv :: cvs, base, ⟨hb, hc⟩, cv', h => by
    intro O R env resets k hk
    rcases List.mem_cons.mp h with rfl | h
    · simp [ctxValsOf, hk]
    · have hle := ChainFrom.le hc cv' h
      have := ChainFrom.reads leaves hc cv' h O R env resets k hk
      rw [← this]
      simp only [ctxValsOf]
      rw [List.find?_cons_of_neg (by simp only [Bool.and_eq_true, decide_eq_true_eq]; omega)]

end Clocks

/-- Induction on a list from its end. -/
theorem rev_ind {β : Type} {motive : List β → Prop} (nil : motive [])
    (snoc : ∀ l a, motive l → motive (l ++ [a])) (l : List β) : motive l := by
  rw [← List.reverse_reverse l]
  induction l.reverse with
  | nil => exact nil
  | cons a l ih => rw [List.reverse_cons]; exact snoc _ a ih

/-! ## The values of the stages -/

section StageVals

variable {S : Scope} {I : Interface} (O : Oracle) (leaves : (j : Fin S.length) → Leaf S[j].2)
  (R : (j : Fin S.length) → (leaves j).State O) (env : TickEnv I) (resets : String → Bool)

theorem Stage.run_vals (sv : StageVals S I) (s : Stage S I) :
    (Stage.run O leaves R env resets sv s).vals =
      s.log.vals fun c => c.eval O leaves R env resets sv.vals := by
  unfold Stage.run
  split
  · rfl
  · rfl
  · split <;> rfl

/-- The values `ClockConv.vals` gives are those of evaluating the stages
in order (`ClockCircuits.run`), up to each. -/
theorem ClockConv.vals_eq (stages : List (Stage S I)) (cv : ClockConv S I)
    (hcv : cv.logs = (stages.map (·.log)).toArray) :
    ∀ k, k ≤ stages.length → cv.vals leaves O R env resets k =
      ((stages.take k).foldl (Stage.run O leaves R env resets) StageVals.empty).vals
  | 0, _ => rfl
  | k + 1, hk => by
    have hlog : cv.logs[k]? = some stages[k].log := by
      simp [hcv, List.getElem?_eq_getElem (show k < stages.length by omega)]
    simp only [ClockConv.vals, hlog]
    rw [List.take_add_one, List.getElem?_eq_getElem (by omega), Option.toList_some,
      List.foldl_append, List.foldl_cons, List.foldl_nil, Stage.run_vals,
      ← ClockConv.vals_eq stages cv hcv k (by omega)]

theorem Stage.run_fired (sv : StageVals S I) (s : Stage S I) :
    (Stage.run O leaves R env resets sv s).fired =
      match s.out with
      | .rule name fire => (name, decide (fire.eval O leaves R env resets sv.vals = 1#1)) :: sv.fired
      | _ => sv.fired := by
  cases h : s.out <;> simp only [Stage.run, h]
  split <;> rfl

theorem mem_ruleAt {n : Nat} {l : List (Stage S I)} {a : Nat × String × Circuit S I .bool}
    (h : a ∈ ((List.range n).zip l).filterMap ruleAt) : a.1 < n := by
  obtain ⟨⟨k, st⟩, hm, hr⟩ := List.mem_filterMap.mp h
  have hk := List.mem_range.mp (List.of_mem_zip hm).1
  unfold ruleAt at hr
  split at hr
  · cases hr
    exact hk
  · cases hr

/-- The rules that fire, in schedule order, as `ClockCircuits.run` records
them: each rule's `fire` in the values of the log before its stage. -/
theorem run_fired (stages : List (Stage S I)) :
    (stages.foldl (Stage.run O leaves R env resets) StageVals.empty).fired.reverse =
      (((List.range stages.length).zip stages).filterMap ruleAt).map fun a =>
        (a.2.1, decide (a.2.2.eval O leaves R env resets
          ((stages.take a.1).foldl (Stage.run O leaves R env resets) StageVals.empty).vals = 1#1)) := by
  induction stages using rev_ind with
  | nil => rfl
  | snoc l s ih =>
    rw [List.foldl_append, List.foldl_cons, List.foldl_nil, Stage.run_fired, List.length_append,
      List.length_cons, List.length_nil, List.range_succ, List.zip_append (by simp),
      List.filterMap_append, List.map_append, List.zip_cons_cons, List.zip_nil_left,
      List.filterMap_cons, List.filterMap_nil]
    have hcongr : ((((List.range l.length).zip l).filterMap ruleAt).map fun a =>
        (a.2.1, decide (a.2.2.eval O leaves R env resets
          (((l ++ [s]).take a.1).foldl (Stage.run O leaves R env resets) StageVals.empty).vals = 1#1))) =
        (((List.range l.length).zip l).filterMap ruleAt).map fun a =>
        (a.2.1, decide (a.2.2.eval O leaves R env resets
          ((l.take a.1).foldl (Stage.run O leaves R env resets) StageVals.empty).vals = 1#1)) := by
      apply List.map_congr_left
      intro a ha
      rw [List.take_append_of_le_length (Nat.le_of_lt (mem_ruleAt ha))]
    rw [hcongr, ← ih]
    cases hs : s.out <;> simp [ruleAt, hs]

end StageVals

/-! ## The monad's loops -/

theorem run_pure' {σ α : Type} (a : α) (s : σ) : (pure a : StateM σ α).run s = (a, s) := rfl

theorem run_bind_eq {σ α β : Type} {x : StateM σ α} {f : α → StateM σ β} {s : σ} {r : β}
    {s' : σ} (h : (x >>= f).run s = (r, s')) : ∃ a s₁, x.run s = (a, s₁) ∧ (f a).run s₁ = (r, s') :=
  ⟨_, _, rfl, h⟩

theorem run_pure_eq {σ α : Type} {a r : α} {s s' : σ} (h : (pure a : StateM σ α).run s = (r, s')) :
    r = a ∧ s' = s := by
  cases h
  exact ⟨rfl, rfl⟩

/-- A loop of `mapM` keeps an invariant `P`, relates the states before and
after by a preorder `E`, and gives each element's result a property `Q`
that later states keep. -/
theorem mapM_spec {α β σ : Type} (P : σ → Prop) (E : σ → σ → Prop) (Q : α → β → σ → Prop)
    (hE : ∀ s, E s s) (hEt : ∀ s₁ s₂ s₃, E s₁ s₂ → E s₂ s₃ → E s₁ s₃)
    (hQ : ∀ x y s s', P s → P s' → E s s' → Q x y s → Q x y s') (f : α → StateM σ β) :
    ∀ (l : List α), (∀ x ∈ l, ∀ s, P s →
        P ((f x).run s).2 ∧ E s ((f x).run s).2 ∧ Q x ((f x).run s).1 ((f x).run s).2) →
      ∀ s, P s → P ((l.mapM f).run s).2 ∧ E s ((l.mapM f).run s).2 ∧
        ((l.mapM f).run s).1.length = l.length ∧
        ∀ i (hi : i < l.length), ∃ y, ((l.mapM f).run s).1[i]? = some y ∧
          Q l[i] y ((l.mapM f).run s).2
  | [], _, s, hs => ⟨hs, hE s, rfl, fun _ hi => by simp at hi⟩
  | x :: l, hf, s, hs => by
    rw [List.mapM_cons, run_bind', run_bind', run_pure']
    obtain ⟨hP1, hE1, hQ1⟩ := hf x (List.mem_cons_self ..) s hs
    obtain ⟨hP2, hE2, hlen, hQ2⟩ := mapM_spec P E Q hE hEt hQ f l
      (fun y hy => hf y (List.mem_cons_of_mem _ hy)) _ hP1
    refine ⟨hP2, hEt _ _ _ hE1 hE2, by simp [hlen], fun i hi => ?_⟩
    cases i with
    | zero => exact ⟨_, rfl, hQ _ _ _ _ hP1 hP2 hE2 hQ1⟩
    | succ i => exact hQ2 i (by simpa using hi)

/-- `mapM_spec` read off a run. -/
theorem mapM_spec' {α β σ : Type} {P : σ → Prop} {E : σ → σ → Prop} {Q : α → β → σ → Prop}
    (hE : ∀ s, E s s) (hEt : ∀ s₁ s₂ s₃, E s₁ s₂ → E s₂ s₃ → E s₁ s₃)
    (hQ : ∀ x y s s', P s → P s' → E s s' → Q x y s → Q x y s') {f : α → StateM σ β}
    {l : List α} {s : σ} {rs : List β} {s' : σ} (h : (l.mapM f).run s = (rs, s')) (hs : P s)
    (hf : ∀ x ∈ l, ∀ s, P s → ∀ r s', (f x).run s = (r, s') → P s' ∧ E s s' ∧ Q x r s') :
    P s' ∧ E s s' ∧ rs.length = l.length ∧
      ∀ i (hi : i < l.length), ∃ y, rs[i]? = some y ∧ Q l[i] y s' := by
  have := mapM_spec P E Q hE hEt hQ f l (fun x hx s hs => hf x hx s hs _ _ rfl) s hs
  rw [h] at this
  exact this

/-- A loop of `filterMapM` keeps an invariant `P`, relates the states
before and after by a preorder `E`, and relates the elements that `g` keeps
to the results by a property `Q` that later states keep. -/
theorem filterMapM_spec {α β γ σ : Type} (P : σ → Prop) (E : σ → σ → Prop)
    (Q : γ → β → σ → Prop) (hE : ∀ s, E s s) (hEt : ∀ s₁ s₂ s₃, E s₁ s₂ → E s₂ s₃ → E s₁ s₃)
    (hQ : ∀ x y s s', P s → P s' → E s s' → Q x y s → Q x y s') (g : α → Option γ)
    {f : α → StateM σ (Option β)} :
    ∀ (l : List α) (s : σ) (rs : List β) (s' : σ), (l.filterMapM f).run s = (rs, s') → P s →
      (∀ x ∈ l, ∀ s, P s → ∀ r s', (f x).run s = (r, s') → P s' ∧ E s s' ∧
        (match g x, r with
          | none, none => True
          | some a, some b => Q a b s'
          | _, _ => False)) →
      P s' ∧ E s s' ∧ Forall2 (fun a b => Q a b s') (l.filterMap g) rs
  | [], s, rs, s', h, hs, _ => by
    rw [List.filterMapM_nil] at h
    obtain ⟨rfl, rfl⟩ := run_pure_eq h
    exact ⟨hs, hE _, trivial⟩
  | x :: l, s, rs, s', h, hs, hf => by
    rw [List.filterMapM_cons] at h
    obtain ⟨r, s1, h1, h⟩ := run_bind_eq h
    obtain ⟨hP1, hE1, hg⟩ := hf x (List.mem_cons_self ..) s hs r s1 h1
    cases hx : g x with
    | none =>
      rw [hx] at hg
      cases r with
      | some _ => cases hg
      | none =>
        obtain ⟨hP, hE2, hF⟩ := filterMapM_spec P E Q hE hEt hQ g l s1 rs s' h hP1
          (fun y hy => hf y (List.mem_cons_of_mem _ hy))
        refine ⟨hP, hEt _ _ _ hE1 hE2, ?_⟩
        rw [List.filterMap_cons, hx]
        exact hF
    | some a =>
      rw [hx] at hg
      cases r with
      | none => cases hg
      | some b =>
        obtain ⟨bs, s2, h2, h⟩ := run_bind_eq h
        obtain ⟨rfl, rfl⟩ := run_pure_eq h
        obtain ⟨hP, hE2, hF⟩ := filterMapM_spec P E Q hE hEt hQ g l s1 bs _ h2 hP1
          (fun y hy => hf y (List.mem_cons_of_mem _ hy))
        refine ⟨hP, hEt _ _ _ hE1 hE2, ?_⟩
        rw [List.filterMap_cons, hx]
        exact ⟨hQ _ _ _ _ hP1 hP hE2 hg, hF⟩

/-! ## Converting the leaves' roots -/

section Roots

variable {S : Scope} {I : Interface} (leaves : (j : Fin S.length) → Leaf S[j].2)
  (ctxVals : CtxVals I leaves)

/-- A converter of circuits that gives nodes computing them in the
context `ctx`. -/
def AddSound (ctx : Nat) (add : {τ : Ty} → Circuit S I τ → StateM (Conv S I) Nat) : Prop :=
  ∀ {τ : Ty} (x : Circuit S I τ) (st : Conv S I) (i : Nat) (st' : Conv S I),
    Conv.Inv leaves ctxVals st → (add x).run st = (i, st') → Conv.Gives leaves ctxVals ctx x st i st'

theorem RootSpec.imp {N N' : String → (τ : Ty) → Circuit S I τ → Nat → Prop} {σ : Binding}
    (hN : ∀ c τ x i, N c τ x i → N' c τ x i) :
    ∀ {J : Interface} (l : Leaf J) (nx : String → Option (l.Next S I)) (root : LeafRoot),
      RootSpec N σ l nx root → RootSpec N' σ l nx root
  | _, .reg r, nx, .reg rr, h => by
    simp only [RootSpec] at h ⊢
    split at h
    · trivial
    · rcases h with ⟨rs, e, h1, h2, h3⟩ | ⟨h1, h2⟩
      · exact Or.inl ⟨rs, e, h1, h2, hN _ _ _ _ h3⟩
      · exact Or.inr ⟨h1, hN _ _ _ _ h2⟩
  | _, .mem m, nx, .mem mr, h => by
    simp only [RootSpec] at h ⊢
    split at h
    · trivial
    · obtain ⟨e₀, a₀, d₀, e₁, a₁, d₁, h0, h1, h2, h3, h4, h5, h6⟩ := h
      exact ⟨e₀, a₀, d₀, e₁, a₁, d₁, h0, hN _ _ _ _ h1, hN _ _ _ _ h2, hN _ _ _ _ h3,
        hN _ _ _ _ h4, hN _ _ _ _ h5, hN _ _ _ _ h6⟩
  | _, .extern _ J _, nx, .extern er, h => by
    simp only [RootSpec] at h ⊢
    intro k next hk
    obtain ⟨en, arg, h1, h2, h3⟩ := h k next hk
    exact ⟨en, arg, h1, hN _ _ _ _ h2, hN _ _ _ _ h3⟩
  | _, .childless _ _, _, .childless, h => h
  | _, .rst _ _, _, .childless, h => h
  | _, .rst .., _, .reg _, h | _, .rst .., _, .mem _, h | _, .rst .., _, .extern _, h
  | _, .reg _, _, .mem _, h | _, .reg _, _, .extern _, h | _, .reg _, _, .childless, h
  | _, .mem _, _, .reg _, h | _, .mem _, _, .extern _, h | _, .mem _, _, .childless, h
  | _, .extern .., _, .reg _, h | _, .extern .., _, .mem _, h | _, .extern .., _, .childless, h
  | _, .childless .., _, .reg _, h | _, .childless .., _, .mem _, h
  | _, .childless .., _, .extern _, h => by simp [RootSpec] at h

theorem eq_of_asReset' : ∀ {τ : Ty} {c : Circuit S I τ} {rs : String}, c.asReset? = some rs →
    τ = .bool ∧ HEq c (Circuit.inputReset (S := S) (I := I) rs) := by
  intro τ c rs h
  cases c <;> simp only [Circuit.asReset?, reduceCtorEq, Option.some.injEq] at h
  subst h
  exact ⟨rfl, HEq.rfl⟩

/-- Three circuits converted in a row. -/
theorem add3_correct {ctx : Nat} {add : {τ : Ty} → Circuit S I τ → StateM (Conv S I) Nat}
    (hadd : AddSound leaves ctxVals ctx add) {τ₁ τ₂ τ₃ : Ty} {x : Circuit S I τ₁}
    {y : Circuit S I τ₂} {z : Circuit S I τ₃} {st : Conv S I} {r : Nat × Nat × Nat}
    {st' : Conv S I} (hinv : Conv.Inv leaves ctxVals st)
    (h : (add x >>= fun a => add y >>= fun b => add z >>= fun c => pure (a, b, c)).run st =
      (r, st')) :
    Conv.Inv leaves ctxVals st' ∧ st.1.Extends st'.1 ∧ Conv.NodeOf leaves ctxVals st'.1 ctx x r.1 ∧
      Conv.NodeOf leaves ctxVals st'.1 ctx y r.2.1 ∧ Conv.NodeOf leaves ctxVals st'.1 ctx z r.2.2 := by
  obtain ⟨a, st1, h1, h⟩ := run_bind_eq h
  obtain ⟨b, st2, h2, h⟩ := run_bind_eq h
  obtain ⟨c, st3, h3, h⟩ := run_bind_eq h
  obtain ⟨rfl, rfl⟩ := run_pure_eq h
  obtain ⟨hi1, he1, hn1⟩ := hadd x st a st1 hinv h1
  obtain ⟨hi2, he2, hn2⟩ := hadd y st1 b st2 hi1 h2
  obtain ⟨hi3, he3, hn3⟩ := hadd z st2 c _ hi2 h3
  exact ⟨hi3, (he1.trans he2).trans he3,
    (hn1.mono leaves ctxVals hi1.1 he2).mono leaves ctxVals hi2.1 he3,
    hn2.mono leaves ctxVals hi2.1 he3, hn3⟩

/-- `buildLeaf` gives a root that says what the leaf's next-state circuits
are, given converters that give nodes computing them on each clock. -/
theorem buildLeaf_correct (hmk : Adder mkNode) (ctxOf : String → Nat)
    (j : Nat) (σ : Binding) {J : Interface} (l : Leaf J)
    (nextOf : String → Option (l.Next S I × ({τ : Ty} → Circuit S I τ → StateM (Conv S I) Nat)))
    (hnext : ∀ c (nx : l.Next S I) (add : {τ : Ty} → Circuit S I τ → StateM (Conv S I) Nat),
      nextOf c = some (nx, @add) → AddSound leaves ctxVals (ctxOf c) add)
    (st : Conv S I) (root : LeafRoot) (st' : Conv S I) (hinv : Conv.Inv leaves ctxVals st)
    (h : (buildLeaf j σ l nextOf).run st = (root, st')) :
    Conv.Inv leaves ctxVals st' ∧ st.1.Extends st'.1 ∧
      RootSpec (fun c _ x i => Conv.NodeOf leaves ctxVals st'.1 (ctxOf c) x i) σ l
        (fun c => (nextOf c).map (·.1)) root := by
  cases l with
  | reg r =>
    simp only [buildLeaf] at h
    split at h
    · rename_i heq
      rw [run_bind', run_pure'] at h
      rcases h1 : (node (S := S) (I := I) (.reg j r.ty.width)).run st with ⟨n, st1⟩
      rw [h1] at h
      cases h
      obtain ⟨hinv1, he1, -⟩ := node_correct leaves ctxVals hmk (n := .reg j r.ty.width) hinv (by simp [Node.args]) h1
      refine ⟨hinv1, he1, ?_⟩
      simp [RootSpec, heq]
    · rename_i next add heq
      have hadd : AddSound leaves ctxVals (ctxOf (σ.clock r.clock)) add :=
        hnext (σ.clock r.clock) next add heq
      have fin : ∀ (reset : Option String) (x : Circuit S I r.ty),
          (reset = none ∧ x = next ∨ ∃ rs, reset = some rs ∧
            next = .mux (.inputReset rs) (.const r.init) x) →
          StateT.run (add x >>= fun n => get >>= fun (d : Conv S I) =>
            pure (LeafRoot.reg { reset := reset, next := n, changes :=
              (match d.1.get n with
                | .reg k _ => k != j
                | _ => true) })) st = (root, st') →
          Conv.Inv leaves ctxVals st' ∧ st.1.Extends st'.1 ∧
            RootSpec (fun c _ x i => Conv.NodeOf leaves ctxVals st'.1 (ctxOf c) x i) σ (Leaf.reg r)
              (fun c => (nextOf c).map (·.1)) root := by
        intro reset x hrx h
        rw [run_bind'] at h
        rcases h1 : (add x).run st with ⟨n, st1⟩
        rw [h1, run_bind', run_get', run_pure'] at h
        cases h
        obtain ⟨hinv1, he1, hn⟩ := hadd x st n st1 hinv h1
        refine ⟨hinv1, he1, ?_⟩
        simp only [RootSpec, heq, Option.map_some]
        rcases hrx with ⟨rfl, rfl⟩ | ⟨rs, rfl, hx⟩
        · exact Or.inr ⟨rfl, hn⟩
        · exact Or.inl ⟨rs, x, rfl, hx, hn⟩
      rcases hrs : r.reset with _ | rs
      · simp only [hrs] at h
        exact fin none next (Or.inl ⟨rfl, rfl⟩) h
      · rcases hm : Circuit.asMux? (next : Circuit S I r.ty) with _ | ⟨c, t, e⟩
        · simp only [hrs, hm] at h
          exact fin none next (Or.inl ⟨rfl, rfl⟩) h
        · by_cases hc : c.asReset? = some (σ.reset rs) ∧ t.isConst? = some r.init
          · simp only [hrs, hm, hc, and_self, ↓reduceIte] at h
            refine fin (some (σ.reset rs)) e (Or.inr ⟨σ.reset rs, rfl, ?_⟩) h
            have := Circuit.eq_of_asMux? hm
            obtain ⟨hc1, hc2⟩ := hc
            rw [eq_of_heq (eq_of_asReset' hc1).2, Circuit.eq_of_isConst? hc2] at this
            exact this
          · simp only [hrs, hm, hc, ↓reduceIte] at h
            exact fin none next (Or.inl ⟨rfl, rfl⟩) h
  | mem m =>
    simp only [buildLeaf] at h
    cases hm : nextOf (σ.clock m.clock) with
    | none =>
      simp only [hm] at h
      cases h
      refine ⟨hinv, Builder.Extends.refl _, ?_⟩
      simp [RootSpec, hm]
    | some p =>
      obtain ⟨⟨p0, p1⟩, add⟩ := p
      have hadd : AddSound leaves ctxVals (ctxOf (σ.clock m.clock)) add :=
        hnext (σ.clock m.clock) (p0, p1) add hm
      simp only [hm] at h
      obtain ⟨t0, st1, h1, h⟩ := run_bind_eq h
      obtain ⟨t1, st2, h2, h⟩ := run_bind_eq h
      obtain ⟨ps, st3, h3, h⟩ := run_bind_eq h
      obtain ⟨rfl, rfl⟩ := run_pure_eq h3
      obtain ⟨rfl, rfl⟩ := run_pure_eq h
      obtain ⟨hi1, he1, hn1, hn2, hn3⟩ := add3_correct leaves ctxVals hadd hinv h1
      obtain ⟨hi2, he2, hn4, hn5, hn6⟩ := add3_correct leaves ctxVals hadd hi1 h2
      refine ⟨hi2, he1.trans he2, ?_⟩
      simp only [RootSpec, hm, Option.map_some]
      exact ⟨_, _, _, _, _, _, rfl, hn1.mono leaves ctxVals hi1.1 he2,
        hn2.mono leaves ctxVals hi1.1 he2, hn3.mono leaves ctxVals hi1.1 he2, hn4, hn5, hn6⟩
  | extern e J args =>
    simp only [buildLeaf] at h
    obtain ⟨acts, st1, h1, h⟩ := run_bind_eq h
    obtain ⟨rfl, rfl⟩ := run_pure_eq h
    obtain ⟨hi, he, -, hq⟩ := mapM_spec' (P := Conv.Inv leaves ctxVals)
      (E := fun s s' => s.1.Extends s'.1)
      (Q := fun (k : Fin J.actions.length) (r : Nat × Nat) (s : Conv S I) => ∀ (next : ExternNext S I J) (add : {τ : Ty} → Circuit S I τ → StateM (Conv S I) Nat),
        nextOf (σ.clock J.actions[k].clock) = some (next, @add) →
          Conv.NodeOf leaves ctxVals s.1 (ctxOf (σ.clock J.actions[k].clock)) (next.ports k).en r.1 ∧
          Conv.NodeOf leaves ctxVals s.1 (ctxOf (σ.clock J.actions[k].clock)) (next.ports k).arg r.2)
      (fun s => Builder.Extends.refl _) (fun _ _ _ h₁ h₂ => h₁.trans h₂)
      (fun k r s s' hs _ he hq next add hn =>
        ⟨(hq next add hn).1.mono leaves ctxVals hs.1 he, (hq next add hn).2.mono leaves ctxVals hs.1 he⟩)
      h1 hinv (by
        intro k _ s hs r s' h
        split at h
        · rename_i next add hn
          have hadd : AddSound leaves ctxVals (ctxOf (σ.clock J.actions[k].clock)) add :=
            hnext _ next add hn
          obtain ⟨a, s1, h1, h⟩ := run_bind_eq h
          obtain ⟨b, s2, h2, h⟩ := run_bind_eq h
          obtain ⟨rfl, rfl⟩ := run_pure_eq h
          obtain ⟨hi1, he1, hn1⟩ := hadd _ s a s1 hs h1
          obtain ⟨hi2, he2, hn2⟩ := hadd _ s1 b _ hi1 h2
          refine ⟨hi2, he1.trans he2, fun next' add' hn' => ?_⟩
          rw [hn] at hn'
          cases hn'
          exact ⟨hn1.mono leaves ctxVals hi1.1 he2, hn2⟩
        · rename_i hn
          obtain ⟨a, s1, h1, h⟩ := run_bind_eq h
          obtain ⟨b, s2, h2, h⟩ := run_bind_eq h
          obtain ⟨rfl, rfl⟩ := run_pure_eq h
          obtain ⟨hi1, he1, -⟩ := node_correct leaves ctxVals hmk (n := .const 1 0) hs
            (by simp [Node.args]) h1
          obtain ⟨hi2, he2, -⟩ := node_correct leaves ctxVals hmk (n := .const 0 0) hi1
            (by simp [Node.args]) h2
          refine ⟨hi2, he1.trans he2, fun next' add' hn' => ?_⟩
          rw [hn] at hn'
          cases hn')
    refine ⟨hi, he, ?_⟩
    simp only [RootSpec]
    intro k next hk
    have hk' : Option.map (fun x => x.fst) (nextOf (σ.clock J.actions[k].clock)) = some next := hk
    cases hn : nextOf (σ.clock J.actions[k].clock) with
    | none => rw [hn] at hk'; cases hk'
    | some p =>
      obtain ⟨next', add⟩ := p
      rw [hn] at hk'
      simp only [Option.map_some] at hk'
      obtain rfl := Option.some.inj hk'
      have hlt : k.val < (List.finRange J.actions.length).length := by simp
      obtain ⟨y, hy, hq⟩ := hq k.val hlt
      have e : (List.finRange J.actions.length)[k.val]'hlt = k := by simp
      rw [e] at hq
      exact ⟨y.1, y.2, hy, hq _ add hn⟩
  | rst rs clock =>
    simp only [buildLeaf] at h
    cases h
    exact ⟨hinv, Builder.Extends.refl _, trivial⟩
  | childless body hb =>
    simp only [buildLeaf] at h
    cases h
    exact ⟨hinv, Builder.Extends.refl _, trivial⟩

end Roots

/-! ## The last stage of a kind -/

section LastOut

variable {S : Scope} {I : Interface} {α : Type}

private theorem lastOut_fold (f : StageOut S I → Option α) :
    ∀ (l : List (Stage S I)) (acc : Option (Nat × α)) (n : Nat),
      (l.foldl (fun (acc : Option (Nat × α) × Nat) s =>
        ((f s.out).map (acc.2, ·) |>.orElse fun _ => acc.1, acc.2 + 1)) (acc, n)).2 = n + l.length
  | [], _, _ => rfl
  | s :: l, acc, n => by
    rw [List.foldl_cons, lastOut_fold f l]
    simp only [List.length_cons]
    omega

theorem lastOut_nil (f : StageOut S I → Option α) : lastOut ([] : List (Stage S I)) f = none := rfl

theorem lastOut_append (f : StageOut S I → Option α) (l : List (Stage S I)) (s : Stage S I) :
    lastOut (l ++ [s]) f = ((f s.out).map (l.length, ·)).orElse fun _ => lastOut l f := by
  unfold lastOut
  rw [List.foldl_append, List.foldl_cons, List.foldl_nil]
  have := lastOut_fold f l none 0
  simp only [Nat.zero_add] at this
  rw [this]

theorem lt_of_lastOut {f : StageOut S I → Option α} {l : List (Stage S I)} {k : Nat} {a : α}
    (h : lastOut l f = some (k, a)) : k < l.length := by
  induction l using rev_ind with
  | nil => simp [lastOut_nil] at h
  | snoc l s ih =>
    rw [lastOut_append] at h
    cases hf : f s.out with
    | none =>
      simp only [hf, Option.map_none, Option.orElse_none] at h
      have := ih h
      simp only [List.length_append, List.length_cons, List.length_nil]
      omega
    | some b =>
      simp only [hf, Option.map_some, Option.orElse_some, Option.some.injEq, Prod.mk.injEq] at h
      obtain ⟨rfl, -⟩ := h
      simp

theorem lastOut_mem {f : StageOut S I → Option α} {l : List (Stage S I)} {k : Nat} {a : α}
    (h : lastOut l f = some (k, a)) : ∃ s ∈ l, f s.out = some a := by
  induction l using rev_ind with
  | nil => simp [lastOut_nil] at h
  | snoc l s ih =>
    rw [lastOut_append] at h
    cases hf : f s.out with
    | none =>
      simp only [hf, Option.map_none, Option.orElse_none] at h
      obtain ⟨s', hs', h'⟩ := ih h
      exact ⟨s', List.mem_append_left _ hs', h'⟩
    | some b =>
      simp only [hf, Option.map_some, Option.orElse_some, Option.some.injEq, Prod.mk.injEq] at h
      obtain ⟨-, rfl⟩ := h
      exact ⟨s, List.mem_append_right _ (List.mem_singleton_self _), hf⟩

theorem lastOut_of_mem {f : StageOut S I → Option α} {l : List (Stage S I)} {s : Stage S I}
    (hs : s ∈ l) (hf : (f s.out).isSome) : ∃ k a, lastOut l f = some (k, a) := by
  induction l using rev_ind with
  | nil => simp at hs
  | snoc l s' ih =>
    rw [lastOut_append]
    cases hf' : f s'.out with
    | none =>
      simp only [Option.map_none, Option.orElse_none]
      rcases List.mem_append.mp hs with hs | hs
      · exact ih hs
      · simp only [List.mem_singleton] at hs
        subst hs
        simp [hf'] at hf
    | some b => exact ⟨l.length, b, by simp⟩

end LastOut

/-! ## What a leaf takes -/

section StepLeaf

variable {S : Scope} {I : Interface} (O : Oracle) (leaves : (j : Fin S.length) → Leaf S[j].2)
  (R : (j : Fin S.length) → (leaves j).State O) (env : TickEnv I) (resets : String → Bool)
  (vals : LogVals S)

theorem toNat_mod_two_iff {τ : Ty} (h : τ = .bool) (x : τ.denote) :
    x.toNat % 2 = 1 ↔ x = (h ▸ 1#1 : τ.denote) := by
  subst h
  exact toNat_mod_two_eq_one_iff x

theorem foldl_congr_fun {α β : Type} {f g : α → β → α} (h : ∀ a b, f a b = g a b) (init : α)
    (l : List β) : l.foldl f init = l.foldl g init := by
  rw [show f = g from funext fun a => funext (h a)]

theorem ite_ofBool {α : Type} (b : Bool) (x y : α) :
    (if BitVec.ofBool b = 1#1 then x else y) = if b then x else y := by
  cases b <;> rfl

theorem bit_eq_one_iff (x : Ty.bool.denote) : x.toNat % 2 = 1 ↔ x = 1#1 := toNat_mod_two_eq_one_iff x

/-- A write port whose nodes compute its circuits writes as `WritePort.eval`. -/
theorem port_eval {m : Mem} (p : WritePort S I m) {val : Nat → Nat} {e a d : Nat}
    (he : val e = (p.en.eval O leaves R env resets vals).toNat)
    (ha : val a = (p.addr.eval O leaves R env resets vals).toNat)
    (hd : val d = (p.data.eval O leaves R env resets vals).toNat) :
    (if val e % 2 = 1 then some (BitVec.ofNat m.addr (val a), BitVec.ofNat m.data (val d))
      else none) = p.eval fun x => x.eval O leaves R env resets vals := by
  unfold WritePort.eval
  rw [he, ha, hd]
  simp only [BitVec.ofNat_toNat, BitVec.setWidth_eq]
  by_cases hb : p.en.eval O leaves R env resets vals = 1#1
  · simp only [hb]
    rfl
  · have : ¬ (p.en.eval O leaves R env resets vals).toNat % 2 = 1 :=
      fun h => hb ((bit_eq_one_iff _).1 h)
    simp only [this, hb, ↓reduceIte]

/-- The netlist's step of a leaf is the circuits' (`Leaf.step`), given a
root that says what the leaf's next-state circuits of the tick's clock
compute (`RootSpec`, with `val` the netlist's values) and an extern's
calls on other clocks idle: the registers read the resets `resets` the
circuits are evaluated with, and the externs' reset ports `ext`. -/
theorem stepLeaf_correct (c : String) (σ : Binding) (ext : String → Bool) (val : Nat → Nat)
    {J : Interface}
    (l : Leaf J) (st : l.State O) (L : LeafLog S I J)
    (rd : (m : Fin J.values.length) → Circuit S I J.values[m].arg → Circuit S I J.values[m].ret)
    (hrd : ∀ m a, (rd m a).eval O leaves R env resets vals =
      l.value O st m (a.eval O leaves R env resets vals))
    (nx : String → Option (l.Next S I)) (hnx : nx c = some (l.next c σ L rd))
    (root : LeafRoot)
    (hspec : RootSpec (fun c' _ x i => c' = c → val i = (x.eval O leaves R env resets vals).toNat)
      σ l nx root)
    (hidle : Leaf.IdleOff c σ (fun x => x.eval O leaves R env resets vals) l (l.next c σ L rd)) :
    Built.stepLeaf val O c σ resets ext l root st =
      l.step O c σ ext (fun x => x.eval O leaves R env resets vals) (l.next c σ L rd) st := by
  cases l with
  | reg r =>
    cases root with
    | reg rr =>
      by_cases hc : σ.clock r.clock = c
      · subst hc
        simp only [RootSpec, hnx] at hspec
        simp only [Built.stepLeaf, ↓reduceIte, Leaf.step]
        rcases hspec with ⟨rs, e, hrs, hx, hv⟩ | ⟨hrs, hv⟩
        · rw [hrs, hx]
          by_cases hb : resets rs <;>
            simp [Circuit.eval, hb, hv trivial] <;> rfl
        · rw [hrs]
          simp only [hv trivial, BitVec.ofNat_toNat, BitVec.setWidth_eq]
          rfl
      · simp only [Built.stepLeaf, hc, ↓reduceIte, Leaf.step, Leaf.next]
        exact (hrd (r.rd .p0) (.const 0)).symm
    | _ => simp [RootSpec] at hspec
  | mem m =>
    cases root with
    | mem mr =>
      by_cases hc : σ.clock m.clock = c
      · subst hc
        generalize Leaf.next (σ.clock m.clock) σ (Leaf.mem m) L rd = N at hnx hidle ⊢
        obtain ⟨p0, p1⟩ := N
        simp only [RootSpec, hnx] at hspec
        obtain ⟨e₀, a₀, d₀, e₁, a₁, d₁, hp, h1, h2, h3, h4, h5, h6⟩ := hspec
        simp only [Built.stepLeaf, ↓reduceIte, Leaf.step, hp, List.getElem?_cons_zero,
          List.getElem?_cons_succ, Option.bind_some]
        rw [port_eval O leaves R env resets vals p0 (h1 trivial) (h2 trivial) (h3 trivial),
          port_eval O leaves R env resets vals p1 (h4 trivial) (h5 trivial) (h6 trivial)]
      · simp only [Built.stepLeaf, hc, ↓reduceIte, Leaf.step, Leaf.next]
        rfl
    | _ => simp [RootSpec] at hspec
  | extern e J args =>
    cases root with
    | extern er =>
      generalize Leaf.next c σ (Leaf.extern e J args) L rd = N at hnx hidle ⊢
      simp only [RootSpec] at hspec
      have hwr : (fun k : Fin J.actions.length =>
            match er.actions[k.val]? with
            | some p =>
              if σ.clock J.actions[k].clock = c ∧ val p.1 % 2 = 1 then
                some (BitVec.ofNat J.actions[k].arg.width (val p.2))
              else none
            | none => none) =
          fun k => if (N.ports k).en.eval O leaves R env resets vals = 1#1 then
            some ((N.ports k).arg.eval O leaves R env resets vals) else none := by
        funext k
        by_cases hk : σ.clock J.actions[k].clock = c
        · obtain ⟨en, arg, ha, hen, harg⟩ := hspec k N (hk ▸ hnx)
          rw [ha]
          simp only [hk, true_and, hen hk, harg hk, BitVec.ofNat_toNat, BitVec.setWidth_eq]
          by_cases hb : (N.ports k).en.eval O leaves R env resets vals = 1#1
          · simp only [hb]
            rfl
          · have : ¬ ((N.ports k).en.eval O leaves R env resets vals).toNat % 2 = 1 :=
              fun h => hb ((bit_eq_one_iff _).1 h)
            simp only [this, hb, ↓reduceIte]
        · have hb := hidle k hk
          simp only [hb, ↓reduceIte]
          split
          · split
            · rename_i h
              exact absurd h.1 hk
            · rfl
          · rfl
      simp only [Built.stepLeaf, Leaf.step]
      rw [hwr]
    | _ => simp [RootSpec] at hspec
  | rst rs clock =>
    cases root <;> rfl
  | childless body hb =>
    cases root <;> rfl

end StepLeaf

/-! ## The outputs of the stages -/

section Outputs

variable {S : Scope} {I : Interface} (O : Oracle) (leaves : (j : Fin S.length) → Leaf S[j].2)
  (R : (j : Fin S.length) → (leaves j).State O) (env : TickEnv I) (resets : String → Bool)

/-- What `ClockCircuits.run` records of a value method: the result and
success of its last stage, in the values of the log before it. `f` picks
the method's stages. -/
theorem run_values (m : Fin I.values.length) (f : StageOut S I → Option (ValueOut S I I.values[m].ret))
    (hv : ∀ m' o, f (.value m' o) = if h : m' = m then some (h ▸ o) else none)
    (hr : ∀ n x, f (.rule n x) = none) (ha : ∀ m' x, f (.action m' x) = none)
    (stages : List (Stage S I)) :
    (stages.foldl (Stage.run O leaves R env resets) StageVals.empty).values m =
      (lastOut stages f).map fun p =>
        let v := ((stages.take p.1).foldl (Stage.run O leaves R env resets) StageVals.empty).vals
        if p.2.ok.eval O leaves R env resets v = 1#1 then some (p.2.ret.eval O leaves R env resets v)
        else none := by
  induction stages using rev_ind with
  | nil => rfl
  | snoc l s ih =>
    rw [lastOut_append, List.foldl_append, List.foldl_cons, List.foldl_nil]
    have hcongr : ∀ x, lastOut l f = some x →
        ((l ++ [s]).take x.1).foldl (Stage.run O leaves R env resets) StageVals.empty =
          (l.take x.1).foldl (Stage.run O leaves R env resets) StageVals.empty := by
      intro x hx
      rw [List.take_append_of_le_length (Nat.le_of_lt (lt_of_lastOut hx))]
    cases hs : s.out with
    | rule n x =>
      simp only [hr, Option.map_none, Option.orElse_none]
      simp only [Stage.run, hs]
      rw [ih]
      cases hl : lastOut l f with
      | none => rfl
      | some x => simp only [Option.map_some, hcongr x hl]
    | value m' o =>
      by_cases hm : m' = m
      · subst hm
        simp only [hv, ↓reduceDIte, Option.map_some, Option.orElse_some]
        simp only [Stage.run, hs, updateAt_same, List.take_append_of_le_length (Nat.le_refl _),
          List.take_length]
      · simp only [hv, hm, ↓reduceDIte, Option.map_none, Option.orElse_none]
        simp only [Stage.run, hs]
        rw [updateAt_ne _ _ (Ne.symm hm), ih]
        cases hl : lastOut l f with
        | none => rfl
        | some x => simp only [Option.map_some, hcongr x hl]
    | action m' x =>
      simp only [ha, Option.map_none, Option.orElse_none]
      have : (Stage.run O leaves R env resets
          (l.foldl (Stage.run O leaves R env resets) StageVals.empty) s).values =
          (l.foldl (Stage.run O leaves R env resets) StageVals.empty).values := by
        simp only [Stage.run, hs]
        split <;> rfl
      rw [this, ih]
      cases hl : lastOut l f with
      | none => rfl
      | some x => simp only [Option.map_some, hcongr x hl]

/-- What `ClockCircuits.run` records of an action method: if the
environment calls it, whether its last stage's `ok` holds, in the values
of the log before it. -/
theorem run_actions (m : Fin I.actions.length) (f : StageOut S I → Option (Circuit S I .bool))
    (ha : ∀ m' x, f (.action m' x) = if m' = m then some x else none)
    (hr : ∀ n x, f (.rule n x) = none) (hv : ∀ m' o, f (.value m' o) = none)
    (stages : List (Stage S I)) :
    (stages.foldl (Stage.run O leaves R env resets) StageVals.empty).actions m =
      if (env.actions m).isSome then
        (lastOut stages f).map fun p => decide (p.2.eval O leaves R env resets
          ((stages.take p.1).foldl (Stage.run O leaves R env resets) StageVals.empty).vals = 1#1)
      else none := by
  induction stages using rev_ind with
  | nil => split <;> rfl
  | snoc l s ih =>
    rw [lastOut_append, List.foldl_append, List.foldl_cons, List.foldl_nil]
    have hcongr : ∀ x, lastOut l f = some x →
        ((l ++ [s]).take x.1).foldl (Stage.run O leaves R env resets) StageVals.empty =
          (l.take x.1).foldl (Stage.run O leaves R env resets) StageVals.empty := by
      intro x hx
      rw [List.take_append_of_le_length (Nat.le_of_lt (lt_of_lastOut hx))]
    have hrest : (if (env.actions m).isSome then
          (lastOut l f).map fun p => decide (p.2.eval O leaves R env resets
            (((l ++ [s]).take p.1).foldl (Stage.run O leaves R env resets) StageVals.empty).vals = 1#1)
        else none) =
        (l.foldl (Stage.run O leaves R env resets) StageVals.empty).actions m := by
      rw [ih]
      split
      · cases hl : lastOut l f with
        | none => rfl
        | some x => simp only [Option.map_some, hcongr x hl]
      · rfl
    cases hs : s.out with
    | rule n x =>
      simp only [hr, Option.map_none, Option.orElse_none]
      rw [hrest]
      simp only [Stage.run, hs]
    | value m' o =>
      simp only [hv, Option.map_none, Option.orElse_none]
      rw [hrest]
      simp only [Stage.run, hs]
    | action m' x =>
      by_cases hm : m' = m
      · subst hm
        simp only [ha, ↓reduceIte, Option.map_some, Option.orElse_some]
        simp only [Stage.run, hs]
        cases he : env.actions m' with
        | none =>
          simp only
          rw [ih, he]
          rfl
        | some v =>
          simp [updateAt_same, List.take_append_of_le_length (Nat.le_refl _), List.take_length]
      · simp only [ha, hm, ↓reduceIte, Option.map_none, Option.orElse_none]
        rw [hrest]
        simp only [Stage.run, hs]
        split
        · exact updateAt_ne _ _ (Ne.symm hm)
        · rfl

end Outputs

/-! ## The netlist of a design -/

/-- `mkNode` adds a node of the node's width and value (`simplify_adder`). -/
theorem mkNode_adder : Adder mkNode := simplify_adder 4

section Design

theorem mem_clockList {D : Design} (C : Compiled D) :
    ∀ (cs : List String) (base : Nat) {c : String} {cc : ClockCircuits C.flat.S D.iface C.flat.leaves}
      {cv : ClockConv C.flat.S D.iface}, (c, cc, cv) ∈ clockList C cs base →
        cc = C.clock c ∧ cv.logs = (cc.stages.map (·.log)).toArray
  | [], _, _, _, _, h => by simp [clockList] at h
  | c' :: cs, base, c, cc, cv, h => by
    simp only [clockList, List.mem_cons] at h
    rcases h with h | h
    · simp only [Prod.mk.injEq] at h
      obtain ⟨rfl, rfl, rfl⟩ := h
      exact ⟨rfl, rfl⟩
    · exact mem_clockList C cs _ h

theorem mem_clockConvs {D : Design} {C : Compiled D} {c : String}
    {cc : ClockCircuits C.flat.S D.iface C.flat.leaves} {cv : ClockConv C.flat.S D.iface}
    (h : (c, cc, cv) ∈ clockConvs D C) : cc = C.clock c ∧ cv.logs = (cc.stages.map (·.log)).toArray := by
  rw [clockConvs_eq] at h
  exact mem_clockList C _ _ h

theorem reads_clockConvs {D : Design} {C : Compiled D} {e : String × ClockCircuits C.flat.S D.iface C.flat.leaves × ClockConv C.flat.S D.iface}
    (h : e ∈ clockConvs D C) : e.2.2.Reads C.flat.leaves (ctxValsC D C) := by
  have hc := chainFrom_clockList C D.clocks 0
  rw [← clockConvs_eq] at hc
  exact ChainFrom.reads C.flat.leaves hc _ (List.mem_map_of_mem h)

theorem mem_of_lookup {α β : Type} [BEq α] [LawfulBEq α] :
    ∀ {l : List (α × β)} {a : α} {b : β}, l.lookup a = some b → (a, b) ∈ l
  | [], _, _, h => by simp [List.lookup] at h
  | (a', b') :: l, a, b, h => by
    simp only [List.lookup] at h
    split at h
    · rename_i hab
      cases h
      have : a = a' := by simpa using hab
      subst this
      exact List.mem_cons_self ..
    · exact List.mem_cons_of_mem _ (mem_of_lookup h)

theorem Conv.Inv.empty {S : Scope} {I : Interface} (leaves : (j : Fin S.length) → Leaf S[j].2)
    (ctxVals : CtxVals I leaves) : Conv.Inv leaves ctxVals (({} : Builder), ({} : Std.HashMap (Nat × UInt64) (List ((τ : Ty) × Circuit S I τ × Nat)))) := by
  refine ⟨⟨fun n i h => ?_, fun i n h => ?_⟩, fun key l h => ?_⟩
  · simp at h
  · simp at h
  · simp at h

/-- The leaves' phase of `buildM`: every root says what its leaf's
next-state circuits are on the clocks of the design. -/
theorem buildLeaves_correct (hmk : Adder mkNode) (D : Design)
    (C : Compiled D) {st : Conv C.flat.S D.iface} {roots : List LeafRoot}
    {st' : Conv C.flat.S D.iface} (hinv : Conv.Inv C.flat.leaves (ctxValsC D C) st)
    (h : ((List.finRange C.flat.S.length).mapM fun (j : Fin C.flat.S.length) =>
      buildLeaf j.val (C.flat.body.binds j) (C.flat.leaves j) fun c =>
        ((clockConvs D C).lookup c).map fun (p : ClockCircuits C.flat.S D.iface C.flat.leaves × ClockConv C.flat.S D.iface) =>
          (p.1.next j, addNext C.flat.leaves p.2)).run st = (roots, st')) :
    Conv.Inv C.flat.leaves (ctxValsC D C) st' ∧ st.1.Extends st'.1 ∧
      ∀ j : Fin C.flat.S.length, ∃ root, roots[j.val]? = some root ∧
        RootSpec (fun c _ x i => Conv.NodeOf C.flat.leaves (ctxValsC D C) st'.1 (ctxOfC D C c) x i)
          (C.flat.body.binds j) (C.flat.leaves j) (fun c => ((clockConvs D C).lookup c).map fun p => p.1.next j) root := by
  obtain ⟨hi, he, -, hq⟩ := mapM_spec' (P := Conv.Inv C.flat.leaves (ctxValsC D C))
    (E := fun s s' => s.1.Extends s'.1)
    (Q := fun (j : Fin C.flat.S.length) (root : LeafRoot) (s : Conv C.flat.S D.iface) =>
      RootSpec (fun c _ x i => Conv.NodeOf C.flat.leaves (ctxValsC D C) s.1 (ctxOfC D C c) x i)
        (C.flat.body.binds j) (C.flat.leaves j) (fun c => ((clockConvs D C).lookup c).map fun p => p.1.next j) root)
    (fun s => Builder.Extends.refl _) (fun _ _ _ h₁ h₂ => h₁.trans h₂)
    (fun j r s s' hs _ he hq => RootSpec.imp
      (fun _ _ _ _ hn => hn.mono C.flat.leaves (ctxValsC D C) hs.1 he) _ _ _ hq)
    h hinv (by
      intro j _ s hs r s' h
      have := buildLeaf_correct C.flat.leaves (ctxValsC D C) hmk (ctxOfC D C) j.val
        (C.flat.body.binds j) (C.flat.leaves j) _ ?_ s r s' hs h
      · obtain ⟨hi, he, hr⟩ := this
        refine ⟨hi, he, ?_⟩
        have e : ∀ c, (Option.map (fun x => x.1) (((clockConvs D C).lookup c).map
            fun (p : ClockCircuits C.flat.S D.iface C.flat.leaves × ClockConv C.flat.S D.iface) =>
              ((p.1.next j, addNext C.flat.leaves p.2) : (C.flat.leaves j).Next C.flat.S D.iface ×
                ({τ : Ty} → Circuit C.flat.S D.iface τ → StateM (Conv C.flat.S D.iface) Nat)))) =
            ((clockConvs D C).lookup c).map fun p => p.1.next j := by
          intro c
          cases (clockConvs D C).lookup c <;> rfl
        rw [funext e] at hr
        exact hr
      · intro c nx add hn
        cases hl : (clockConvs D C).lookup c with
        | none => simp [hl] at hn
        | some p =>
          obtain ⟨cc, cv⟩ := p
          simp only [hl, Option.map_some, Option.some.injEq, Prod.mk.injEq] at hn
          obtain ⟨-, rfl⟩ := hn
          have hmem := mem_of_lookup hl
          have hctx : ctxOfC D C c = cv.base + cv.logs.size := by simp [ctxOfC, hl]
          intro τ x st i st' hinv h
          rw [hctx]
          exact addNext_correct C.flat.leaves (ctxValsC D C) hmk cv (reads_clockConvs hmem) x hinv h)
  refine ⟨hi, he, fun j => ?_⟩
  have hlt : j.val < (List.finRange C.flat.S.length).length := by simp
  obtain ⟨y, hy, hq⟩ := hq j.val hlt
  have e : (List.finRange C.flat.S.length)[j.val]'hlt = j := by simp
  rw [e] at hq
  exact ⟨y, hy, hq⟩

theorem found_mem {D : Design} {C : Compiled D} {α : Type}
    {f : StageOut C.flat.S D.iface → Option α} {cv : ClockConv C.flat.S D.iface} {k : Nat} {a : α}
    (h : (clockConvs D C).findSome? (fun (_, cc, cv) => (lastOut cc.stages f).map (cv, ·)) =
      some (cv, k, a)) :
    ∃ e ∈ clockConvs D C, e.2.2 = cv ∧ lastOut e.2.1.stages f = some (k, a) ∧
      k ≤ cv.logs.size := by
  obtain ⟨e, he, hf⟩ := List.exists_of_findSome?_eq_some h
  cases hl : lastOut e.2.1.stages f with
  | none => simp [hl] at hf
  | some p =>
    simp only [hl, Option.map_some, Option.some.injEq, Prod.mk.injEq] at hf
    obtain ⟨rfl, hp⟩ := hf
    subst hp
    refine ⟨e, he, rfl, hl, ?_⟩
    obtain ⟨e1, e2, e3⟩ := e
    have := lt_of_lastOut hl
    rw [(mem_clockConvs he).2]
    simp only [List.size_toArray, List.length_map] at this ⊢
    omega

/-- The value methods' phase of `buildM`. -/
theorem buildValues_correct (hmk : Adder mkNode) (D : Design)
    (C : Compiled D) {st : Conv C.flat.S D.iface} {vs : List (Option (Nat × Nat))}
    {st' : Conv C.flat.S D.iface} (hinv : Conv.Inv C.flat.leaves (ctxValsC D C) st)
    (h : ((List.finRange D.iface.values.length).mapM fun m =>
      match foundValue D C m with
      | some (cv, k, o) => do
        let r ← addIn C.flat.leaves cv k o.ret
        let ok ← addIn C.flat.leaves cv k o.ok
        pure (some (r, ok))
      | none => pure none).run st = (vs, st')) :
    Conv.Inv C.flat.leaves (ctxValsC D C) st' ∧ st.1.Extends st'.1 ∧
      ∀ m : Fin D.iface.values.length, ∃ r, vs[m.val]? = some r ∧
        ∀ cv k o, foundValue D C m = some (cv, k, o) → ∃ ir iok, r = some (ir, iok) ∧
          Conv.NodeOf C.flat.leaves (ctxValsC D C) st'.1 (cv.base + k) o.ret ir ∧
          Conv.NodeOf C.flat.leaves (ctxValsC D C) st'.1 (cv.base + k) o.ok iok := by
  obtain ⟨hi, he, -, hq⟩ := mapM_spec' (P := Conv.Inv C.flat.leaves (ctxValsC D C))
    (E := fun s s' => s.1.Extends s'.1)
    (Q := fun (m : Fin D.iface.values.length) (r : Option (Nat × Nat)) (s : Conv C.flat.S D.iface) =>
      ∀ cv k o, foundValue D C m = some (cv, k, o) → ∃ ir iok, r = some (ir, iok) ∧
        Conv.NodeOf C.flat.leaves (ctxValsC D C) s.1 (cv.base + k) o.ret ir ∧
        Conv.NodeOf C.flat.leaves (ctxValsC D C) s.1 (cv.base + k) o.ok iok)
    (fun s => Builder.Extends.refl _) (fun _ _ _ h₁ h₂ => h₁.trans h₂)
    (fun m r s s' hs _ he hq cv k o hf => by
      obtain ⟨ir, iok, h1, h2, h3⟩ := hq cv k o hf
      exact ⟨ir, iok, h1, h2.mono C.flat.leaves (ctxValsC D C) hs.1 he,
        h3.mono C.flat.leaves (ctxValsC D C) hs.1 he⟩)
    h hinv (by
      intro m _ s hs r s' h
      split at h
      · rename_i cv k o hf
        obtain ⟨e, hmem, rfl, -, hk⟩ := found_mem hf
        have hr := reads_clockConvs hmem
        obtain ⟨a, s1, h1, h⟩ := run_bind_eq h
        obtain ⟨b, s2, h2, h⟩ := run_bind_eq h
        obtain ⟨rfl, rfl⟩ := run_pure_eq h
        obtain ⟨hi1, he1, hn1⟩ := addIn_correct C.flat.leaves (ctxValsC D C) hmk e.2.2 hr k hk
          o.ret s a s1 hs h1
        obtain ⟨hi2, he2, hn2⟩ := addIn_correct C.flat.leaves (ctxValsC D C) hmk e.2.2 hr k hk
          o.ok s1 b _ hi1 h2
        refine ⟨hi2, he1.trans he2, fun cv' k' o' hf' => ?_⟩
        rw [hf] at hf'
        cases hf'
        exact ⟨a, b, rfl, hn1.mono C.flat.leaves (ctxValsC D C) hi1.1 he2, hn2⟩
      · rename_i hf
        obtain ⟨rfl, rfl⟩ := run_pure_eq h
        refine ⟨hs, Builder.Extends.refl _, fun cv k o hf' => ?_⟩
        rw [hf] at hf'
        cases hf')
  refine ⟨hi, he, fun m => ?_⟩
  have hlt : m.val < (List.finRange D.iface.values.length).length := by simp
  obtain ⟨y, hy, hq⟩ := hq m.val hlt
  have e : (List.finRange D.iface.values.length)[m.val]'hlt = m := by simp
  rw [e] at hq
  exact ⟨y, hy, hq⟩

/-- The action methods' phase of `buildM`. -/
theorem buildActions_correct (hmk : Adder mkNode) (D : Design)
    (C : Compiled D) {st : Conv C.flat.S D.iface} {as : List (Option Nat)}
    {st' : Conv C.flat.S D.iface} (hinv : Conv.Inv C.flat.leaves (ctxValsC D C) st)
    (h : ((List.finRange D.iface.actions.length).mapM fun m =>
      match foundAction D C m with
      | some (cv, k, ok) => do
        let r ← addIn C.flat.leaves cv k ok
        pure (some r)
      | none => pure none).run st = (as, st')) :
    Conv.Inv C.flat.leaves (ctxValsC D C) st' ∧ st.1.Extends st'.1 ∧
      ∀ m : Fin D.iface.actions.length, ∃ r, as[m.val]? = some r ∧
        ∀ cv k ok, foundAction D C m = some (cv, k, ok) → ∃ iok, r = some iok ∧
          Conv.NodeOf C.flat.leaves (ctxValsC D C) st'.1 (cv.base + k) ok iok := by
  obtain ⟨hi, he, -, hq⟩ := mapM_spec' (P := Conv.Inv C.flat.leaves (ctxValsC D C))
    (E := fun s s' => s.1.Extends s'.1)
    (Q := fun (m : Fin D.iface.actions.length) (r : Option Nat) (s : Conv C.flat.S D.iface) =>
      ∀ cv k ok, foundAction D C m = some (cv, k, ok) → ∃ iok, r = some iok ∧
        Conv.NodeOf C.flat.leaves (ctxValsC D C) s.1 (cv.base + k) ok iok)
    (fun s => Builder.Extends.refl _) (fun _ _ _ h₁ h₂ => h₁.trans h₂)
    (fun m r s s' hs _ he hq cv k o hf => by
      obtain ⟨iok, h1, h2⟩ := hq cv k o hf
      exact ⟨iok, h1, h2.mono C.flat.leaves (ctxValsC D C) hs.1 he⟩)
    h hinv (by
      intro m _ s hs r s' h
      split at h
      · rename_i cv k o hf
        obtain ⟨e, hmem, rfl, -, hk⟩ := found_mem hf
        have hr := reads_clockConvs hmem
        obtain ⟨a, s1, h1, h⟩ := run_bind_eq h
        obtain ⟨rfl, rfl⟩ := run_pure_eq h
        obtain ⟨hi1, he1, hn1⟩ := addIn_correct C.flat.leaves (ctxValsC D C) hmk e.2.2 hr k hk
          o s a _ hs h1
        refine ⟨hi1, he1, fun cv' k' o' hf' => ?_⟩
        rw [hf] at hf'
        cases hf'
        exact ⟨a, rfl, hn1⟩
      · rename_i hf
        obtain ⟨rfl, rfl⟩ := run_pure_eq h
        refine ⟨hs, Builder.Extends.refl _, fun cv k o hf' => ?_⟩
        rw [hf] at hf'
        cases hf')
  refine ⟨hi, he, fun m => ?_⟩
  have hlt : m.val < (List.finRange D.iface.actions.length).length := by simp
  obtain ⟨y, hy, hq⟩ := hq m.val hlt
  have e : (List.finRange D.iface.actions.length)[m.val]'hlt = m := by simp
  rw [e] at hq
  exact ⟨y, hy, hq⟩

/-- What `buildM` records of a clock: its name, the positions of the
methods its schedule calls, and per rule's stage the node of its
`fire`. -/
def ClockRootsSpec {D : Design} (C : Compiled D) (b : Builder)
    (e : String × ClockCircuits C.flat.S D.iface C.flat.leaves × ClockConv C.flat.S D.iface)
    (roots : ClockRoots) : Prop :=
  roots.clock = e.1 ∧
    (roots.values = e.2.1.stages.filterMap fun (s : Stage C.flat.S D.iface) => match s.out with
      | .value m _ => some m.val
      | _ => none) ∧
    (roots.actions = e.2.1.stages.filterMap fun (s : Stage C.flat.S D.iface) => match s.out with
      | .action m _ => some m.val
      | _ => none) ∧
    Forall2 (fun (a : Nat × String × Circuit C.flat.S D.iface .bool) (p : String × Nat) =>
        p.1 = a.2.1 ∧ Conv.NodeOf C.flat.leaves (ctxValsC D C) b (e.2.2.base + a.1) a.2.2 p.2)
      (((List.range e.2.1.stages.length).zip e.2.1.stages).filterMap ruleAt) roots.fires

theorem Forall2.imp {α β : Type} {R R' : α → β → Prop} (h : ∀ a b, R a b → R' a b) :
    ∀ {l₁ : List α} {l₂ : List β}, Forall2 R l₁ l₂ → Forall2 R' l₁ l₂
  | [], [], _ => trivial
  | _ :: _, _ :: _, ⟨h₁, h₂⟩ => ⟨h _ _ h₁, Forall2.imp h h₂⟩

theorem ClockRootsSpec.mono {D : Design} {C : Compiled D} {b b' : Builder} {e} {roots : ClockRoots}
    (h : ClockRootsSpec C b e roots) (hb : b.Wf) (he : b.Extends b') : ClockRootsSpec C b' e roots :=
  ⟨h.1, h.2.1, h.2.2.1, Forall2.imp (fun _ _ h => ⟨h.1, h.2.mono C.flat.leaves (ctxValsC D C) hb he⟩) h.2.2.2⟩

/-- The clocks' phase of `buildM`. -/
theorem buildClocks_correct (hmk : Adder mkNode) (D : Design)
    (C : Compiled D) {st : Conv C.flat.S D.iface} {cs : List ClockRoots}
    {st' : Conv C.flat.S D.iface} (hinv : Conv.Inv C.flat.leaves (ctxValsC D C) st)
    (h : ((clockConvs D C).mapM fun ((c, cc, cv) :
        String × ClockCircuits C.flat.S D.iface C.flat.leaves × ClockConv C.flat.S D.iface) => do
      let fires ← ((List.range cc.stages.length).zip cc.stages).filterMapM
        fun ((k, s) : Nat × Stage C.flat.S D.iface) => match s.out with
        | .rule name fire => do return some (name, ← addIn C.flat.leaves cv k fire)
        | _ => return none
      let vals := cc.stages.filterMap fun (s : Stage C.flat.S D.iface) => match s.out with
        | .value m _ => some m.val
        | _ => none
      let acts := cc.stages.filterMap fun (s : Stage C.flat.S D.iface) => match s.out with
        | .action m _ => some m.val
        | _ => none
      return ({ clock := c, fires, values := vals, actions := acts } : ClockRoots)).run st =
        (cs, st')) :
    Conv.Inv C.flat.leaves (ctxValsC D C) st' ∧ st.1.Extends st'.1 ∧
      cs.length = (clockConvs D C).length ∧
      ∀ i (hi : i < (clockConvs D C).length), ∃ roots, cs[i]? = some roots ∧
        ClockRootsSpec C st'.1 (clockConvs D C)[i] roots := by
  refine mapM_spec' (P := Conv.Inv C.flat.leaves (ctxValsC D C))
    (E := fun s s' => s.1.Extends s'.1)
    (Q := fun e roots s => ClockRootsSpec C s.1 e roots)
    (fun s => Builder.Extends.refl _) (fun _ _ _ h₁ h₂ => h₁.trans h₂)
    (fun _ _ s s' hs _ he hq => hq.mono hs.1 he) h hinv ?_
  intro e hmem s hs r s' h
  obtain ⟨c, cc, cv⟩ := e
  have hr := reads_clockConvs hmem
  have hlogs := (mem_clockConvs hmem).2
  obtain ⟨fires, s1, h1, h⟩ := run_bind_eq h
  obtain ⟨rfl, rfl⟩ := run_pure_eq h
  obtain ⟨hP, hE, hF⟩ := filterMapM_spec (P := Conv.Inv C.flat.leaves (ctxValsC D C))
    (E := fun s s' => s.1.Extends s'.1)
    (Q := fun (a : Nat × String × Circuit C.flat.S D.iface .bool) (p : String × Nat) s =>
      p.1 = a.2.1 ∧ Conv.NodeOf C.flat.leaves (ctxValsC D C) s.1 (cv.base + a.1) a.2.2 p.2)
    (fun s => Builder.Extends.refl _) (fun _ _ _ h₁ h₂ => h₁.trans h₂)
    (fun _ _ s s' hs _ he hq => ⟨hq.1, hq.2.mono C.flat.leaves (ctxValsC D C) hs.1 he⟩) ruleAt
    _ s fires _ h1 hs (by
      intro p hp s hs r s' h
      obtain ⟨k, stg⟩ := p
      have hk : k < cc.stages.length := (List.of_mem_zip hp).1 |> List.mem_range.mp
      dsimp only at h
      split at h
      · rename_i name fire hout
        have hg : ruleAt (k, stg) = some (k, name, fire) := by
          simp [ruleAt, hout]
        rw [hg]
        obtain ⟨i, s2, h2, h⟩ := run_bind_eq h
        obtain ⟨rfl, rfl⟩ := run_pure_eq h
        obtain ⟨hi2, he2, hn2⟩ := addIn_correct C.flat.leaves (ctxValsC D C) hmk cv hr k
          (by rw [hlogs]; simp only [List.size_toArray, List.length_map]; omega) fire s i _ hs h2
        exact ⟨hi2, he2, rfl, hn2⟩
      · rename_i hout
        obtain ⟨rfl, rfl⟩ := run_pure_eq h
        refine ⟨hs, Builder.Extends.refl _, ?_⟩
        have hg : ruleAt (k, stg) = none := by
          unfold ruleAt
          split
          · rename_i name fire h'
            exact absurd h' (hout name fire)
          · rfl
        rw [hg]
        trivial)
  exact ⟨hP, hE, rfl, rfl, rfl, hF⟩

/-- `buildM` from the empty netlist: the invariant holds at its end, and
every root computes what it stands for, in the values of its clock's
stages. -/
theorem buildM_correct (hmk : Adder mkNode) (D : Design) (C : Compiled D)
    {lv : List LeafRoot} {vs : List (Option (Nat × Nat))} {as : List (Option Nat)}
    {cs : List ClockRoots} {st' : Conv C.flat.S D.iface}
    (hr : (buildM D C).run ({}, {}) = ((lv, vs, as, cs), st')) :
    Conv.Inv C.flat.leaves (ctxValsC D C) st' ∧
    (∀ j : Fin C.flat.S.length, ∃ root, lv[j.val]? = some root ∧
      RootSpec (fun c _ x i => Conv.NodeOf C.flat.leaves (ctxValsC D C) st'.1 (ctxOfC D C c) x i)
        (C.flat.body.binds j) (C.flat.leaves j) (fun c => ((clockConvs D C).lookup c).map fun p => p.1.next j) root) ∧
    (∀ m : Fin D.iface.values.length, ∃ v, vs[m.val]? = some v ∧
      ∀ cv k o, foundValue D C m = some (cv, k, o) → ∃ ir iok, v = some (ir, iok) ∧
        Conv.NodeOf C.flat.leaves (ctxValsC D C) st'.1 (cv.base + k) o.ret ir ∧
        Conv.NodeOf C.flat.leaves (ctxValsC D C) st'.1 (cv.base + k) o.ok iok) ∧
    (∀ m : Fin D.iface.actions.length, ∃ a, as[m.val]? = some a ∧
      ∀ cv k ok, foundAction D C m = some (cv, k, ok) → ∃ iok, a = some iok ∧
        Conv.NodeOf C.flat.leaves (ctxValsC D C) st'.1 (cv.base + k) ok iok) ∧
    cs.length = (clockConvs D C).length ∧
    ∀ i (hi : i < (clockConvs D C).length), ∃ roots, cs[i]? = some roots ∧
      ClockRootsSpec C st'.1 (clockConvs D C)[i] roots := by
  unfold buildM at hr
  have hinv0 := Conv.Inv.empty C.flat.leaves (ctxValsC D C) (I := D.iface)
  obtain ⟨lv', st1, h1, hr⟩ := run_bind_eq hr
  obtain ⟨vs', st2, h2, hr⟩ := run_bind_eq hr
  obtain ⟨as', st3, h3, hr⟩ := run_bind_eq hr
  obtain ⟨cs', st4, h4, hr⟩ := run_bind_eq hr
  have hr := run_pure_eq hr
  simp only [Prod.mk.injEq] at hr
  obtain ⟨⟨h_1, h_2, h_3, h_4⟩, h_5⟩ := hr
  subst h_1 h_2 h_3 h_4 h_5
  obtain ⟨hi1, he1, hl⟩ := buildLeaves_correct hmk D C hinv0 h1
  obtain ⟨hi2, he2, hv⟩ := buildValues_correct hmk D C hi1 h2
  obtain ⟨hi3, he3, ha⟩ := buildActions_correct hmk D C hi2 h3
  obtain ⟨hi4, he4, hcl, hc⟩ := buildClocks_correct hmk D C hi3 h4
  have m1 : ∀ {ctx τ} {x : Circuit C.flat.S D.iface τ} {i},
      Conv.NodeOf C.flat.leaves (ctxValsC D C) st1.1 ctx x i →
        Conv.NodeOf C.flat.leaves (ctxValsC D C) st'.1 ctx x i := fun h =>
    ((h.mono _ _ hi1.1 he2).mono _ _ hi2.1 he3).mono _ _ hi3.1 he4
  have m2 : ∀ {ctx τ} {x : Circuit C.flat.S D.iface τ} {i},
      Conv.NodeOf C.flat.leaves (ctxValsC D C) st2.1 ctx x i →
        Conv.NodeOf C.flat.leaves (ctxValsC D C) st'.1 ctx x i := fun h =>
    (h.mono _ _ hi2.1 he3).mono _ _ hi3.1 he4
  have m3 : ∀ {ctx τ} {x : Circuit C.flat.S D.iface τ} {i},
      Conv.NodeOf C.flat.leaves (ctxValsC D C) st3.1 ctx x i →
        Conv.NodeOf C.flat.leaves (ctxValsC D C) st'.1 ctx x i := fun h =>
    h.mono _ _ hi3.1 he4
  refine ⟨hi4, fun j => ?_, fun m => ?_, fun m => ?_, hcl, hc⟩
  · obtain ⟨root, h, hs⟩ := hl j
    exact ⟨root, h, RootSpec.imp (fun _ _ _ _ h => m1 h) _ _ _ hs⟩
  · obtain ⟨v, h, hs⟩ := hv m
    refine ⟨v, h, fun cv k o hf => ?_⟩
    obtain ⟨ir, iok, h1, h2, h3⟩ := hs cv k o hf
    exact ⟨ir, iok, h1, m2 h2, m2 h3⟩
  · obtain ⟨a, h, hs⟩ := ha m
    refine ⟨a, h, fun cv k ok hf => ?_⟩
    obtain ⟨iok, h1, h2⟩ := hs cv k ok hf
    exact ⟨iok, h1, m3 h2⟩

theorem lookup_clockList {D : Design} (C : Compiled D) {c : String} :
    ∀ (cs : List String) (base : Nat), c ∈ cs → ∃ p, (clockList C cs base).lookup c = some p
  | [], _, h => by simp at h
  | c' :: cs, base, h => by
    simp only [clockList, List.lookup]
    by_cases hc : c = c'
    · subst hc
      simp
    · have hc' : (c == c') = false := by simpa using hc
      simp only [hc']
      exact lookup_clockList C cs _ (by simpa [hc] using h)

/-- The netlist reads, in the context of clock `c`'s leaves' next states,
the values of the log after `c`'s last stage. -/
theorem ctx_of_clock {D : Design} (C : Compiled D) {c : String} (hc : c ∈ D.clocks) :
    ∃ cv, (clockConvs D C).lookup c = some (C.clock c, cv) ∧
      ∀ (O : Oracle) (R : (j : Fin C.flat.S.length) → (C.flat.leaves j).State O)
        (env : TickEnv D.iface) (resets : String → Bool),
        ctxValsC D C O R env resets (ctxOfC D C c) = ((C.clock c).run O R env resets).vals := by
  obtain ⟨⟨cc, cv⟩, hl⟩ := lookup_clockList C D.clocks 0 hc
  rw [← clockConvs_eq] at hl
  obtain ⟨rfl, hlogs⟩ := mem_clockConvs (mem_of_lookup hl)
  refine ⟨cv, hl, fun O R env resets => ?_⟩
  have hctx : ctxOfC D C c = cv.base + cv.logs.size := by simp [ctxOfC, hl]
  have hsize : cv.logs.size = (C.clock c).stages.length := by simp [hlogs]
  have hr := reads_clockConvs (mem_of_lookup hl)
  simp only at hr
  rw [hctx, hr O R env resets _ (Nat.le_refl _),
    ClockConv.vals_eq O C.flat.leaves R env resets _ cv hlogs _ (by omega), hsize, List.take_length]
  rfl

theorem FlatModule.compile_next {I : Interface} (F : FlatModule I) (f : Flags)
    (c : String) (j : Fin F.S.length) :
    ∃ L, (F.compile f c).next j =
      (F.leaves j).next c (F.body.binds j) L (fun m a => .leafValue j m a) := by
  cases F
  exact ⟨_, rfl⟩

theorem build_eq (D : Design) (C : Compiled D) :
    build D C =
      { nodes := ((buildM D C).run ({}, {})).2.1.nodes, leaves := ((buildM D C).run ({}, {})).1.1,
        values := ((buildM D C).run ({}, {})).1.2.1, actions := ((buildM D C).run ({}, {})).1.2.2.1,
        clocks := ((buildM D C).run ({}, {})).1.2.2.2 } := rfl

/-- A netlist with the roots `buildM` gives whose nodes extend the netlist
`buildM` leaves: `build`'s (`build_extending`), and `buildAll`'s, which
appends the derived resets' signals (`buildAll_extending`). The theorems
of this section hold of every one, since the nodes after `buildM`'s change
none of theirs (`Netlist.values_extends`). -/
def Built.Extending (B : Built) (D : Design) (C : Compiled D) : Prop :=
  ∃ st' : Conv C.flat.S D.iface,
    (buildM D C).run ({}, {}) = ((B.leaves, B.values, B.actions, B.clocks), st') ∧
      st'.1.Extends { nodes := B.nodes }

/-- `build` is one. -/
theorem build_extending (D : Design) (C : Compiled D) : (build D C).Extending D C :=
  ⟨((buildM D C).run ({}, {})).2, rfl, Nat.le_refl _, fun _ _ => rfl⟩

/-- The value of a node of `buildM`'s netlist in one that extends it. -/
theorem Built.Extending.val {B : Built} {D : Design} {C : Compiled D}
    {st' : Conv C.flat.S D.iface}
    (hr : (buildM D C).run ({}, {}) = ((B.leaves, B.values, B.actions, B.clocks), st'))
    (hext : st'.1.Extends { nodes := B.nodes }) (O : Oracle)
    (R : (j : Fin C.flat.S.length) → (C.flat.leaves j).State O) (env : TickEnv D.iface)
    (resets : String → Bool) {i : Nat} (hi : i < st'.1.nodes.size) :
    B.val C O R env resets i =
      (Netlist.values O C.flat.leaves R env resets st'.1.nodes)[i]?.getD 0 :=
  Netlist.values_extends' O C.flat.leaves R env resets (buildM_correct mkNode_adder D C hr).1.1
    hext hi

/-- The netlist's step of a leaf is the circuits': in a tick of a
declared clock `c` of a netlist that extends `buildM`'s (`Built.Extending`)
of a design compiled under any flags, each leaf takes what the circuits of
`c` give it (`Leaf.step`), evaluated with the resets `resets`, which the
registers read too, and with the externs' reset ports asserted by `ext`,
provided that the externs' action calls of `c`'s tick are on `c`
(`Compiled.ExternsIdle`). -/
theorem Built.stepLeaf_of_extending {B : Built} {D : Design} {f : Flags}
    {C : Compiled D} (hB : B.Extending D C) (hC : D.compileWith f = some C) {c : String}
    (hc : c ∈ D.clocks) (hidle : C.ExternsIdle c) (O : Oracle) (env : TickEnv D.iface)
    (resets ext : String → Bool) (R' : (j : Fin C.flat.S.length) → (C.flat.leaves j).State O)
    (j : Fin C.flat.S.length) :
    Built.stepLeaf (B.val C O R' env resets) O c (C.flat.body.binds j) resets ext (C.flat.leaves j)
        (B.leaves.getD j.val .childless) (R' j) =
      (C.flat.leaves j).step O c (C.flat.body.binds j) ext
        (fun x => x.eval O C.flat.leaves R' env resets ((C.clock c).run O R' env resets).vals)
        ((C.clock c).next j) (R' j) := by
  obtain ⟨st', hr, hext⟩ := hB
  obtain ⟨-, hl, -, -, -, -⟩ := buildM_correct mkNode_adder D C hr
  obtain ⟨cv, hlook, hvals⟩ := ctx_of_clock C hc
  obtain ⟨L, hL⟩ := FlatModule.compile_next C.flat f c j
  rw [← Compiled.clock_of_compileWith hC] at hL
  obtain ⟨root, hroot, hspec⟩ := hl j
  have hget : B.leaves.getD j.val .childless = root := by
    simp only [List.getD_eq_getElem?_getD, hroot, Option.getD_some]
  rw [hget, hL]
  refine stepLeaf_correct O C.flat.leaves R' env resets _ c (C.flat.body.binds j) ext _
    (C.flat.leaves j) (R' j) L
    _ (fun m a => rfl) (fun c' => ((clockConvs D C).lookup c').map fun p => p.1.next j)
    (by simp only [hlook, Option.map_some, hL]) root
    (RootSpec.imp (fun c' τ x i h hc' => ?_) _ _ _ hspec) (hL ▸ hidle O R' env resets j)
  subst hc'
  have := h.2.2 O R' env resets
  rw [hvals] at this
  rw [← this]
  exact Built.Extending.val hr hext O R' env resets h.1

/-- The netlist's next state is the circuits': a tick of a declared clock
`c` of a netlist that extends `buildM`'s (`Built.Extending`, `build D C`
and `buildAll D C`) of a design compiled under any flags steps the
design's state as `Compiled.step` does, the registers and the externs
reading the same resets, provided that the externs' action calls of `c`'s
tick are on `c` (`Compiled.ExternsIdle`). -/
theorem Built.stepCore_of_extending {B : Built} {D : Design} {f : Flags}
    {C : Compiled D} (hB : B.Extending D C) (hC : D.compileWith f = some C) {c : String}
    (hc : c ∈ D.clocks) (hidle : C.ExternsIdle c) (O : Oracle) (env : TickEnv D.iface)
    (resets : String → Bool) (R : D.State O) :
    B.stepCore C O c env resets resets R = C.stepCore O c env resets R := by
  simp only [Built.stepCore, Compiled.stepCore, FlatModule.step]
  congr 2
  funext j
  unfold FlatModule.stepFrom
  exact Built.stepLeaf_of_extending hB hC hc hidle O env resets resets _ j

theorem forall2_of_index {α β : Type} {R : α → β → Prop} :
    ∀ {l₁ : List α} {l₂ : List β}, l₂.length = l₁.length →
      (∀ i (hi : i < l₁.length), ∃ y, l₂[i]? = some y ∧ R l₁[i] y) → Forall2 R l₁ l₂
  | [], [], _, _ => trivial
  | [], _ :: _, h, _ => by simp at h
  | _ :: _, [], h, _ => by simp at h
  | a :: l₁, b :: l₂, h, hr => by
    obtain ⟨y, hy, hR⟩ := hr 0 (by simp)
    simp only [List.getElem?_cons_zero, Option.some.injEq] at hy
    subst hy
    refine ⟨hR, forall2_of_index (by simpa using h) fun i hi => ?_⟩
    obtain ⟨y, hy, hR'⟩ := hr (i + 1) (by simp only [List.length_cons]; omega)
    exact ⟨y, by simpa using hy, hR'⟩

theorem Forall2.map_eq {α β γ : Type} {R : α → β → Prop} {f : β → γ} {g : α → γ} :
    ∀ {l₁ : List α} {l₂ : List β}, Forall2 R l₁ l₂ → (∀ a ∈ l₁, ∀ b, R a b → f b = g a) →
      l₂.map f = l₁.map g
  | [], [], _, _ => rfl
  | _ :: _, _ :: _, ⟨h₁, h₂⟩, h => by
    simp only [List.map_cons, List.cons.injEq]
    exact ⟨h _ (List.mem_cons_self ..) _ h₁,
      Forall2.map_eq h₂ fun a ha b hb => h a (List.mem_cons_of_mem _ ha) b hb⟩

theorem find_of_lookup {D : Design} {C : Compiled D} {b : Builder} {c : String} :
    ∀ {l : List (String × ClockCircuits C.flat.S D.iface C.flat.leaves × ClockConv C.flat.S D.iface)}
      {cs : List ClockRoots} {p}, Forall2 (ClockRootsSpec C b) l cs → l.lookup c = some p →
        ∃ roots, cs.find? (·.clock == c) = some roots ∧ ClockRootsSpec C b (c, p) roots
  | [], [], _, _, h => by simp [List.lookup] at h
  | (c', p') :: l, r :: cs, p, ⟨h₁, h₂⟩, h => by
    simp only [List.lookup] at h
    have hr : r.clock = c' := h₁.1
    by_cases hc : c = c'
    · subst hc
      simp only [beq_self_eq_true, Option.some.injEq] at h
      subst h
      exact ⟨r, by simp [hr], h₁⟩
    · have hc' : (c == c') = false := by simpa using hc
      simp only [hc'] at h
      obtain ⟨roots, h3, h4⟩ := find_of_lookup h₂ h
      refine ⟨roots, ?_, h4⟩
      rw [List.find?_cons_of_neg (by simp [hr, Ne.symm hc]), h3]

theorem FlatModule.fired_eq (O : Oracle) {I : Interface} (F : FlatModule I)
    (cc : ClockCircuits F.S I F.leaves) (env : TickEnv I) (resets : String → Bool) (R : F.State O) :
    F.fired O cc env resets R = (cc.run O (cast (F.state_eq_leaves O) R) env resets).fired.reverse := by
  cases F
  rfl

/-- The netlist's fire wires are the circuits': in a tick of a declared
clock `c` of a netlist that extends `buildM`'s (`Built.Extending`), the
rules of `c`'s schedule, in order, with whether each one's `fire` node is
`1`, are `Compiled.fired`'s. -/
theorem Built.firedCore_of_extending {B : Built} {D : Design} {C : Compiled D}
    (hB : B.Extending D C) {c : String} (hc : c ∈ D.clocks) (O : Oracle) (env : TickEnv D.iface)
    (resets : String → Bool) (R : D.State O) :
    B.firedCore C O c env resets R = C.firedCore O c env resets R := by
  obtain ⟨st', hr, hext⟩ := hB
  obtain ⟨-, -, -, -, hcl, hcs⟩ := buildM_correct mkNode_adder D C hr
  obtain ⟨cv, hlook, -⟩ := ctx_of_clock C hc
  obtain ⟨roots, hfind, hspec⟩ := find_of_lookup (forall2_of_index hcl hcs) hlook
  have hmem := mem_of_lookup hlook
  have hreads := reads_clockConvs hmem
  have hlogs := (mem_clockConvs hmem).2
  simp only at hreads hlogs
  simp only [Built.firedCore, Built.clockRoots, Compiled.firedCore, FlatModule.fired_eq]
  rw [hfind, Option.map_some, Option.getD_some, ClockCircuits.run, run_fired]
  generalize cast (C.flat.state_eq_leaves O) (cast (C.state_eq O) R) = R'
  refine Forall2.map_eq hspec.2.2.2 fun a ha p hp => ?_
  obtain ⟨h1, h2⟩ := hp
  have hk := mem_ruleAt ha
  have hv := h2.2.2 O R' env resets
  rw [hreads O R' env resets a.1 (by rw [hlogs]; simp only [List.size_toArray, List.length_map]; omega),
    ClockConv.vals_eq O C.flat.leaves R' env resets _ cv hlogs _ (by omega)] at hv
  simp only [Prod.mk.injEq]
  refine ⟨h1, ?_⟩
  rw [Built.Extending.val hr hext O R' env resets h2.1, hv]
  exact decide_eq_decide.mpr (bit_eq_one_iff _)

theorem mem_clockList_name {D : Design} (C : Compiled D) :
    ∀ (cs : List String) (base : Nat) {e}, e ∈ clockList C cs base → e.1 ∈ cs
  | [], _, _, h => by simp [clockList] at h
  | c' :: cs, base, e, h => by
    simp only [clockList, List.mem_cons] at h
    rcases h with rfl | h
    · exact List.mem_cons_self ..
    · exact List.mem_cons_of_mem _ (mem_clockList_name C cs _ h)

theorem findSome_of_lookup {D : Design} {C : Compiled D} {α : Type}
    {f : StageOut C.flat.S D.iface → Option α} {c : String}
    {cc : ClockCircuits C.flat.S D.iface C.flat.leaves} {cv : ClockConv C.flat.S D.iface} {x : Nat × α}
    (hx : lastOut cc.stages f = some x) :
    ∀ {l : List (String × ClockCircuits C.flat.S D.iface C.flat.leaves × ClockConv C.flat.S D.iface)},
      l.lookup c = some (cc, cv) → (∀ e ∈ l, e.1 ≠ c → lastOut e.2.1.stages f = none) →
        l.findSome? (fun (_, cc, cv) => (lastOut cc.stages f).map (cv, ·)) = some (cv, x)
  | [], h, _ => by simp [List.lookup] at h
  | (c', cc', cv') :: l, h, hn => by
    simp only [List.lookup] at h
    by_cases hc : c = c'
    · subst hc
      simp only [beq_self_eq_true, Option.some.injEq, Prod.mk.injEq] at h
      obtain ⟨rfl, rfl⟩ := h
      simp [hx]
    · have hc' : (c == c') = false := by simpa using hc
      simp only [hc'] at h
      have hnone := hn _ (List.mem_cons_self ..) (Ne.symm hc)
      simp only at hnone
      simp only [List.findSome?_cons, hnone, Option.map_none]
      exact findSome_of_lookup hx h fun e he => hn e (List.mem_cons_of_mem _ he)

theorem FlatModule.outputs_eq (O : Oracle) {I : Interface} (F : FlatModule I)
    (cc : ClockCircuits F.S I F.leaves) (env : TickEnv I) (resets : String → Bool) (R : F.State O) :
    F.outputs O cc env resets R =
      { values := (cc.run O (cast (F.state_eq_leaves O) R) env resets).values,
        actions := (cc.run O (cast (F.state_eq_leaves O) R) env resets).actions } := by
  cases F
  rfl

theorem valueIdx_of_sel {S : Scope} {I : Interface} {m : Fin I.values.length}
    {f : StageOut S I → Option (ValueOut S I I.values[m].ret)}
    (hv : ∀ m' o, f (.value m' o) = if h : m' = m then some (h ▸ o) else none)
    (hr : ∀ n x, f (.rule n x) = none) (ha : ∀ m' x, f (.action m' x) = none)
    {out : StageOut S I} (h : (f out).isSome) : out.valueIdx = some m.val := by
  cases out with
  | value m' o' =>
    rw [hv] at h
    split at h
    · rename_i hm
      subst hm
      rfl
    · cases h
  | rule n x => rw [hr] at h; cases h
  | action m' x => rw [ha] at h; cases h

theorem actionIdx_of_sel {S : Scope} {I : Interface} {m : Fin I.actions.length}
    {f : StageOut S I → Option (Circuit S I .bool)}
    (ha : ∀ m' x, f (.action m' x) = if m' = m then some x else none)
    (hr : ∀ n x, f (.rule n x) = none) (hv : ∀ m' o, f (.value m' o) = none)
    {out : StageOut S I} (h : (f out).isSome) : out.actionIdx = some m.val := by
  cases out with
  | action m' o' =>
    rw [ha] at h
    split at h
    · rename_i hm
      subst hm
      rfl
    · cases h
  | rule n x => rw [hr] at h; cases h
  | value m' x => rw [hv] at h; cases h

theorem filterMap_valueIdx {S : Scope} {I : Interface} (l : List (Stage S I)) :
    (l.filterMap fun (s : Stage S I) => match s.out with
      | .value m _ => some m.val
      | _ => none) = l.filterMap fun s => s.out.valueIdx := by
  congr 1

theorem filterMap_actionIdx {S : Scope} {I : Interface} (l : List (Stage S I)) :
    (l.filterMap fun (s : Stage S I) => match s.out with
      | .action m _ => some m.val
      | _ => none) = l.filterMap fun s => s.out.actionIdx := by
  congr 1

theorem sel_of_valueIdx {S : Scope} {I : Interface} {m : Fin I.values.length}
    {f : StageOut S I → Option (ValueOut S I I.values[m].ret)}
    (hv : ∀ m' o, f (.value m' o) = if h : m' = m then some (h ▸ o) else none)
    {out : StageOut S I} (h : out.valueIdx = some m.val) : (f out).isSome := by
  cases out with
  | value m' o =>
    simp only [StageOut.valueIdx, Option.some.injEq] at h
    have : m' = m := Fin.ext h
    subst this
    simp [hv]
  | _ => cases h

theorem sel_of_actionIdx {S : Scope} {I : Interface} {m : Fin I.actions.length}
    {f : StageOut S I → Option (Circuit S I .bool)}
    (ha : ∀ m' x, f (.action m' x) = if m' = m then some x else none)
    {out : StageOut S I} (h : out.actionIdx = some m.val) : (f out).isSome := by
  cases out with
  | action m' o =>
    simp only [StageOut.actionIdx, Option.some.injEq] at h
    have : m' = m := Fin.ext h
    subst this
    simp [ha]
  | _ => cases h

/-- What the environment sees of a tick of a declared clock `c` of a
netlist that extends `buildM`'s (`Built.Extending`) is what it sees of the
circuits', provided that no other declared clock calls the methods of
`c`'s schedule (`Compiled.MethodsApart`). -/
theorem Built.outputsCore_of_extending {B : Built} {D : Design} {C : Compiled D}
    (hB : B.Extending D C) {c : String} (hc : c ∈ D.clocks) (hapart : C.MethodsApart c)
    (O : Oracle) (env : TickEnv D.iface) (resets : String → Bool) (R : D.State O) :
    B.outputsCore C O c env resets R = C.outputsCore O c env resets R := by
  obtain ⟨st', hr, hext⟩ := hB
  obtain ⟨-, -, hv, ha, hcl, hcs⟩ := buildM_correct mkNode_adder D C hr
  obtain ⟨cv, hlook, -⟩ := ctx_of_clock C hc
  obtain ⟨roots, hfind, hspec⟩ := find_of_lookup (forall2_of_index hcl hcs) hlook
  have hmem := mem_of_lookup hlook
  have hreads := reads_clockConvs hmem
  have hlogs := (mem_clockConvs hmem).2
  simp only at hreads hlogs
  have hother : ∀ e ∈ clockConvs D C, e.2.1 = C.clock e.1 ∧ e.1 ∈ D.clocks := by
    intro e he
    obtain ⟨c', cc', cv'⟩ := e
    refine ⟨(mem_clockConvs he).1, ?_⟩
    rw [clockConvs_eq] at he
    exact mem_clockList_name C _ _ he
  simp only [Built.outputsCore, Built.clockRoots, Compiled.outputsCore, FlatModule.outputs_eq,
    hfind, Option.map_some, Option.getD_some, hspec.2.1, hspec.2.2.1]
  generalize cast (C.flat.state_eq_leaves O) (cast (C.state_eq O) R) = R'
  have hval : ∀ k, k ≤ (C.clock c).stages.length → ∀ {τ : Ty} (x : Circuit C.flat.S D.iface τ) i,
      Conv.NodeOf C.flat.leaves (ctxValsC D C) st'.1 (cv.base + k) x i →
        B.val C O R' env resets i =
          (x.eval O C.flat.leaves R' env resets
            (((C.clock c).stages.take k).foldl (Stage.run O C.flat.leaves R' env resets)
              StageVals.empty).vals).toNat := by
    intro k hk τ x i hn
    have h := hn.2.2 O R' env resets
    rw [hreads O R' env resets k (by rw [hlogs]; simp only [List.size_toArray, List.length_map]; omega),
      ClockConv.vals_eq O C.flat.leaves R' env resets _ cv hlogs _ hk] at h
    rw [Built.Extending.val hr hext O R' env resets hn.1]
    exact h
  have hidx : ∀ {β : Type} (g g' : Stage C.flat.S D.iface → Option β), (∀ s, g s = g' s) →
      ∀ (l : List (Stage C.flat.S D.iface)), l.filterMap g = l.filterMap g' := by
    intro β g g' hg l
    congr 1
    funext s
    exact hg s
  have hlen : cv.logs.size = (C.clock c).stages.length := by
    rw [hlogs]; simp only [List.size_toArray, List.length_map]
  simp only [ClockCircuits.run]
  congr 1
  · funext m
    rw [hidx _ (fun s => s.out.valueIdx)]
    rotate_left
    · intro s; cases s.out <;> rfl
    rw [run_values O C.flat.leaves R' env resets m (fun
          | .value m' o => if h : m' = m then some (h ▸ o) else none
          | _ => none) (fun _ _ => rfl) (fun _ _ => rfl) (fun _ _ => rfl)]
    obtain ⟨v, hvm, hvs⟩ := hv m
    rw [hvm]
    have hfd : foundValue D C m = (clockConvs D C).findSome? (fun (_, cc, cv) =>
        (lastOut cc.stages fun
          | .value m' o => if h : m' = m then some (h ▸ o) else none
          | _ => none).map (cv, ·)) := rfl
    rw [hfd] at hvs
    generalize hf : (fun
          | .value m' o => if h : m' = m then some (h ▸ o) else none
          | _ => none : StageOut C.flat.S D.iface → Option (ValueOut C.flat.S D.iface D.iface.values[m].ret)) = f at hvs ⊢
    have hfv : ∀ m' o, f (.value m' o) = if h : m' = m then some (h ▸ o) else none := by
      intro m' o; subst hf; rfl
    have hfr : ∀ n x, f (.rule n x) = none := by intro n x; subst hf; rfl
    have hfa : ∀ m' x, f (.action m' x) = none := by intro m' x; subst hf; rfl
    cases hlo : lastOut (C.clock c).stages f with
    | none =>
      have hcont : ((C.clock c).stages.filterMap fun s => s.out.valueIdx).contains m.val = false := by
        rw [Bool.eq_false_iff]
        intro hcont
        obtain ⟨s, hs, hsv⟩ : ∃ s ∈ (C.clock c).stages, s.out.valueIdx = some m.val := by
          simpa [List.mem_filterMap] using hcont
        obtain ⟨k, a, h⟩ := lastOut_of_mem hs (sel_of_valueIdx hfv hsv)
        rw [hlo] at h
        cases h
      simp only [hcont, Bool.false_eq_true, ↓reduceIte, Option.map_none]
    | some p =>
      obtain ⟨k, o⟩ := p
      have hk := lt_of_lastOut hlo
      obtain ⟨s, hs, hso⟩ := lastOut_mem hlo
      have hsv := valueIdx_of_sel hfv hfr hfa (by rw [hso]; rfl)
      have hcont : ((C.clock c).stages.filterMap fun s => s.out.valueIdx).contains m.val = true := by
        simpa [List.mem_filterMap] using ⟨s, hs, hsv⟩
      have hfound := findSome_of_lookup hlo hlook (fun e he hne => by
        cases hl : lastOut e.2.1.stages f with
        | none => rfl
        | some q =>
          exfalso
          obtain ⟨s', hs', hso'⟩ := lastOut_mem hl
          have hsv' := valueIdx_of_sel hfv hfr hfa (by rw [hso']; rfl)
          obtain ⟨hcc, hin⟩ := hother e he
          rw [hcc] at hs'
          exact (hapart e.1 hin hne s' hs' s hs).1 (by rw [hsv']; rfl) (by rw [hsv', hsv]))
      obtain ⟨ir, iok, rfl, hnr, hnok⟩ := hvs cv k o hfound
      simp only [hcont, ↓reduceIte, Option.join, Option.bind_some, id, Option.map_some,
        Option.some.injEq]
      rw [hval k (Nat.le_of_lt hk) o.ret ir hnr, hval k (Nat.le_of_lt hk) o.ok iok hnok]
      simp only [BitVec.ofNat_toNat, BitVec.setWidth_eq]
      by_cases hb : o.ok.eval O C.flat.leaves R' env resets
          (((C.clock c).stages.take k).foldl (Stage.run O C.flat.leaves R' env resets)
            StageVals.empty).vals = 1#1
      · simp only [hb]
        rfl
      · have : ¬ (o.ok.eval O C.flat.leaves R' env resets
            (((C.clock c).stages.take k).foldl (Stage.run O C.flat.leaves R' env resets)
              StageVals.empty).vals).toNat % 2 = 1 := fun h => hb ((bit_eq_one_iff _).1 h)
        simp only [hb, this, ↓reduceIte]
  · funext m
    rw [hidx _ (fun s => s.out.actionIdx)]
    rotate_left
    · intro s; cases s.out <;> rfl
    rw [run_actions O C.flat.leaves R' env resets m (fun
          | .action m' ok => if m' = m then some ok else none
          | _ => none) (fun _ _ => rfl) (fun _ _ => rfl) (fun _ _ => rfl)]
    obtain ⟨a, ham, has⟩ := ha m
    rw [ham]
    have hfd : foundAction D C m = (clockConvs D C).findSome? (fun (_, cc, cv) =>
        (lastOut cc.stages fun
          | .action m' ok => if m' = m then some ok else none
          | _ => none).map (cv, ·)) := rfl
    rw [hfd] at has
    generalize hf : (fun
          | .action m' ok => if m' = m then some ok else none
          | _ => none : StageOut C.flat.S D.iface → Option (Circuit C.flat.S D.iface .bool)) = f at has ⊢
    have hfa : ∀ m' x, f (.action m' x) = if m' = m then some x else none := by
      intro m' x; subst hf; rfl
    have hfr : ∀ n x, f (.rule n x) = none := by intro n x; subst hf; rfl
    have hfv : ∀ m' o, f (.value m' o) = none := by intro m' o; subst hf; rfl
    by_cases hen : (env.actions m).isSome = true
    · cases hlo : lastOut (C.clock c).stages f with
      | none =>
        have hcont : ((C.clock c).stages.filterMap fun s => s.out.actionIdx).contains m.val = false := by
          rw [Bool.eq_false_iff]
          intro hcont
          obtain ⟨s, hs, hsv⟩ : ∃ s ∈ (C.clock c).stages, s.out.actionIdx = some m.val := by
            simpa [List.mem_filterMap] using hcont
          obtain ⟨k, a, h⟩ := lastOut_of_mem hs (sel_of_actionIdx hfa hsv)
          rw [hlo] at h
          cases h
        simp only [hen, hcont, and_false, Bool.false_eq_true, ↓reduceIte, Option.map_none]
      | some p =>
        obtain ⟨k, o⟩ := p
        have hk := lt_of_lastOut hlo
        obtain ⟨s, hs, hso⟩ := lastOut_mem hlo
        have hsv := actionIdx_of_sel hfa hfr hfv (by rw [hso]; rfl)
        have hcont : ((C.clock c).stages.filterMap fun s => s.out.actionIdx).contains m.val = true := by
          simpa [List.mem_filterMap] using ⟨s, hs, hsv⟩
        have hfound := findSome_of_lookup hlo hlook (fun e he hne => by
          cases hl : lastOut e.2.1.stages f with
          | none => rfl
          | some q =>
            exfalso
            obtain ⟨s', hs', hso'⟩ := lastOut_mem hl
            have hsv' := actionIdx_of_sel hfa hfr hfv (by rw [hso']; rfl)
            obtain ⟨hcc, hin⟩ := hother e he
            rw [hcc] at hs'
            exact (hapart e.1 hin hne s' hs' s hs).2 (by rw [hsv']; rfl) (by rw [hsv', hsv]))
        obtain ⟨iok, rfl, hnok⟩ := has cv k o hfound
        simp only [hen, hcont, and_self, ↓reduceIte, Option.join, Option.bind_some, id,
          Option.map_some, Option.some.injEq]
        rw [hval k (Nat.le_of_lt hk) o iok hnok]
        exact decide_eq_decide.mpr (bit_eq_one_iff _)
    · simp only [hen, false_and, Bool.false_eq_true, ↓reduceIte]

/-- The next state of a netlist that extends `buildM`'s is the circuits':
`Built.stepCore_of_extending` between the levels the tick sets and the
settles, which both make alike (`Built.step`, `Compiled.step`). -/
theorem Built.step_of_extending {B : Built} {D : Design} {f : Flags} {C : Compiled D}
    (hB : B.Extending D C) (hC : D.compileWith f = some C) {c : String} (hc : c ∈ D.clocks)
    (hidle : C.ExternsIdle c) (O : Oracle) (env : TickEnv D.iface) (resets : String → Bool)
    (R : D.State O) : B.step C O c env resets R = C.step O c env resets R :=
  congrArg (fun s => D.settleAll O (D.setLevels O (D.raisedLevels c resets) s))
    (Built.stepCore_of_extending hB hC hc hidle O env _ _)

/-- The fire wires of a netlist that extends `buildM`'s are the circuits'
(`Built.firedCore_of_extending`, on the state with the tick's levels). -/
theorem Built.fired_of_extending {B : Built} {D : Design} {C : Compiled D}
    (hB : B.Extending D C) {c : String} (hc : c ∈ D.clocks) (O : Oracle) (env : TickEnv D.iface)
    (resets : String → Bool) (R : D.State O) : B.fired C O c env resets R = C.fired O c env resets R :=
  Built.firedCore_of_extending hB hc O env _ _

/-- What the environment sees of the tick of a netlist that extends
`buildM`'s is the circuits' (`Built.outputsCore_of_extending`, on the
state with the tick's levels). -/
theorem Built.outputs_of_extending {B : Built} {D : Design} {C : Compiled D}
    (hB : B.Extending D C) {c : String} (hc : c ∈ D.clocks) (hapart : C.MethodsApart c)
    (O : Oracle) (env : TickEnv D.iface) (resets : String → Bool) (R : D.State O) :
    B.outputs C O c env resets R = C.outputs O c env resets R :=
  Built.outputsCore_of_extending hB hc hapart O env _ _

end Design

/-! ## The netlist and the cycle semantics -/

/-- A netlist that extends `buildM`'s (`Built.Extending`: `build D C`'s,
and `buildAll D C`'s, which the SystemVerilog emitter prints) steps as the
cycle semantics does (`Built.step_of_extending`, `Design.compile_step`):
for a design that compiles, total externs, a declared clock `c`, and the
externs' action calls of `c`'s tick on `c`, the state after a tick of `c`
of the netlist is the tick's. -/
theorem _root_.Tuna.Design.netlist_step {D : Design} {C : Compiled D} {B : Built}
    (hB : B.Extending D C) (hC : D.compile = some C) {O : Oracle} (hO : O.TotalOn D) {c : String}
    (hc : c ∈ D.clocks) (hidle : C.ExternsIdle c) (env : TickEnv D.iface) (resets : String → Bool)
    (R : D.State O) :
    B.step C O c env resets R = (D.tick .fjfj O c env R resets).1 :=
  (Built.step_of_extending hB hC hc hidle O env resets R).trans
    (Design.compile_step hC hO c env resets R)

/-- What the environment sees of the tick of a netlist that extends
`buildM`'s is what it sees of the cycle semantics'
(`Built.outputs_of_extending`, `Design.compile_outputs`), when no other
declared clock calls the methods of `c`'s schedule. -/
theorem _root_.Tuna.Design.netlist_outputs {D : Design} {C : Compiled D} {B : Built}
    (hB : B.Extending D C) (hC : D.compile = some C) {O : Oracle} (hO : O.TotalOn D) {c : String}
    (hc : c ∈ D.clocks) (hapart : C.MethodsApart c) (env : TickEnv D.iface)
    (resets : String → Bool) (R : D.State O) :
    B.outputs C O c env resets R = (D.tick .fjfj O c env R resets).2.out.observe :=
  (Built.outputs_of_extending hB hc hapart O env resets R).trans
    (Design.compile_outputs hC hO c env resets R)

/-- The rules whose fire nodes are `1` in a netlist that extends
`buildM`'s are the rules that fire in the tick, and the others those that
fail, in schedule order (`Built.fired_of_extending`,
`Design.compile_fired`). -/
theorem _root_.Tuna.Design.netlist_fired {D : Design} {C : Compiled D} {B : Built}
    (hB : B.Extending D C) (hC : D.compile = some C) {O : Oracle} (hO : O.TotalOn D) {c : String}
    (hc : c ∈ D.clocks) (env : TickEnv D.iface) (resets : String → Bool) (R : D.State O) :
    ((B.fired C O c env resets R).filter (·.2)).map (·.1) =
        (D.tick .fjfj O c env R resets).2.fired.fired ∧
      ((B.fired C O c env resets R).filter (!·.2)).map (·.1) =
        (D.tick .fjfj O c env R resets).2.fired.failed.map (·.1) := by
  rw [Built.fired_of_extending hB hc O env resets R]
  exact Design.compile_fired hC hO c env resets R

end Tuna.Verilog
