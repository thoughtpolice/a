-- SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
-- SPDX-License-Identifier: Apache-2.0

module

public import Tuna.Backend.Verilog
public import Tuna.Proofs.NetlistWF

/-!
# The expressions the emitter prints mean their nodes

What an expression of the module means (`Expr.eval`), as `Node.value`
reads a node with the references read from the netlist's own values; that
the unfolding of a node (`Expr.ofNode`) and the definition of a wire
(`Expr.define`) have the node's width (`Expr.width_ofNode`,
`Expr.width_define`), whatever the fuel; and that in a well-formed netlist
they evaluate to the node's value (`Expr.eval_ofNode`,
`Expr.eval_define`), given more fuel than the node's position, for any
choice of the nodes that have names, since a reference means its node's
value. So the wires the printer writes, each defined from earlier ones,
have the netlist's values as their solution, and the roots the printer
connects to registers, memories, instances and outputs mean what
`Netlist.build` proved they compute.

The proof is by induction on the fuel: a node's operands come before it
(`Builder.Wf`), so they are unfolded with one less, and a gate reads its
operands' widths and values (`Expr.eval_gate_of`) as `Node.value` reads
them from `Netlist.prior`.

Then the plan of the module (`plan`, `Tuna.Backend.Verilog`): every
unfolding in it has fuel for the whole netlist, so that every root
evaluates to its node's value (`Plan.eval_unfold`), every wire's
definition to its node's (`Plan.wires_sound`) and every extern call's
argument to the call node's operand (`Plan.calls_sound`), in every
well-formed netlist: `build`'s (`build_wf`) and the printed `buildAll`'s
(`buildAll_wf`, `Tuna.Proofs.NetlistDerived`). What the printed module
computes from the state it reads, read from the plan's expressions
(`Plan.stepCore`, `Plan.outputsCore`, `Plan.firedCore`, as
`Built.stepCore` and its kin read the nodes, under any reading of the
resets), is then the netlist's (`Plan.stepCore_eq`, `Plan.outputsCore_eq`,
`Plan.firedCore_eq`). Its tick (`Plan.step`, `Plan.outputs`, `Plan.fired`)
sets the tick's levels and settles around that, from the netlist's wires
(`Built.start`, `Built.settleAll`), reading a derived reset as its wire
(`Plan.readAt`, `Built.readReset`) and a port as the tick samples it;
that it is the cycle semantics is `Tuna.Proofs.NetlistDerived`'s
(`Design.printed_step_wf` and its kin).

Those values are the only reading of the printed module's names that
solves its equations (`Plan.Solution`: every wire is its definition's
value, and every extern call, which an instance drives from outside, reads
as the netlist says; `Plan.solution_val`, `Plan.solution_unique`). The
equations are acyclic and in order: an expression's value depends only on
the names it reads (`Expr.refs`, `Expr.eval_congr`), a wire's definition
reads only nodes before it (`Expr.refs_define_lt`), and with the plan's
fuel every unfolding reads only nodes with names and extern calls
(`Expr.refs_ofNode_named`), so by strong induction on the node a solution
reads each wire as the netlist does. So what the module computes from
the state it reads under any solution (`Plan.stepWithCore` and its kin)
is what it computes from the netlist's values (`Plan.stepWithCore_eq` and
its kin); the module's tick under any solution of its equations as its
text reads the resets (`Plan.SolutionAt`, `Plan.stepWith` and its kin) is
`Tuna.Proofs.NetlistDerived`'s (`Design.printed_step_any` and its kin).
The text itself (`Expr.print`, the names, the scaffolding of registers,
memories and instances) is not proved.
-/

@[expose] public section

namespace Tuna.Verilog

/-- The value of an expression, given the values `wire` of the nodes read
by name: a constant and a multiplexer truncated to the width, a gate by
`fold`, a memory read, a register, an input and a reset as `Node.value`
reads them, and a reference as the node's value. -/
def Expr.eval {S : Scope} {I : Interface} (O : Oracle) (leaves : (j : Fin S.length) → Leaf S[j].2)
    (R : (j : Fin S.length) → (leaves j).State O) (env : TickEnv I) (resets : String → Bool)
    (wire : Nat → Nat) : Expr → Nat
  | .const w v => v % 2 ^ w
  | .gate op w args =>
    let vals := args.attach.map fun ⟨a, _⟩ => (a.width, eval O leaves R env resets wire a)
    match op, vals with
    | .mux, [c, t, e] => (if c.2 % 2 = 1 then t.2 else e.2) % 2 ^ w
    | _, _ => (fold op w vals).getD 0
  | .memRead j w a =>
    if h : j < S.length then
      Leaf.memVal O (leaves ⟨j, h⟩) (R ⟨j, h⟩) (eval O leaves R env resets wire a) % 2 ^ w
    else 0
  | .reg j w => if h : j < S.length then Leaf.regVal O (leaves ⟨j, h⟩) (R ⟨j, h⟩) % 2 ^ w else 0
  | .inputArg m w => if h : m < I.values.length then (env.values ⟨m, h⟩).toNat % 2 ^ w else 0
  | .inputEn m =>
    if h : m < I.actions.length then (if (env.actions ⟨m, h⟩).isSome then 1 else 0) else 0
  | .inputActArg m w =>
    if h : m < I.actions.length then ((env.actions ⟨m, h⟩).getD 0).toNat % 2 ^ w else 0
  | .inputReset rs => if resets rs then 1 else 0
  | .ref i _ => wire i
termination_by e => sizeOf e
decreasing_by all_goals simp_wf <;> (try have := List.sizeOf_lt_of_mem ‹_›) <;> omega

namespace Expr

/-! ## Widths -/

/-- The unfolding of a node has the node's width, whatever the fuel and
the names. -/
theorem width_ofNode (b : Builder) (named : Nat → Bool) (fuel i : Nat) :
    (ofNode b named fuel i).width = b.width i := by
  cases fuel with
  | zero => rfl
  | succ fuel =>
    unfold ofNode Builder.width
    split
    · rfl
    · split <;> simp_all [Expr.width, Node.width]

/-- The definition of a wire has its node's width. -/
theorem width_define (b : Builder) (named : Nat → Bool) (fuel i : Nat) :
    (define b named fuel i).width = b.width i := by
  unfold define
  split
  · simp_all [Expr.width, Builder.width, Node.width]
  · simp_all [Expr.width, Builder.width, Node.width]
  · exact width_ofNode b named (fuel + 1) i

/-! ## Values -/

section Values

variable {S : Scope} {I : Interface} {O : Oracle} {leaves : (j : Fin S.length) → Leaf S[j].2}
  {R : (j : Fin S.length) → (leaves j).State O} {env : TickEnv I} {resets : String → Bool}
  {wire : Nat → Nat}

/-- A gate evaluates its operands' widths and values, in order. -/
theorem eval_gate (op : Op) (w : Nat) (args : List Expr) :
    eval O leaves R env resets wire (.gate op w args) =
      let vals := args.map fun a => (a.width, eval O leaves R env resets wire a)
      match op, vals with
      | .mux, [c, t, e] => (if c.2 % 2 = 1 then t.2 else e.2) % 2 ^ w
      | _, _ => (fold op w vals).getD 0 := by
  rw [eval.eq_def]
  simp only [List.attach_map_val (f := fun a => (a.width, eval O leaves R env resets wire a))]

/-- A gate on expressions whose widths and values are `p` of the node's
operands evaluates to the node's value read from `p`. -/
theorem eval_gate_of {op : Op} {w : Nat} {args : List Nat} {f : Nat → Expr} {p : Nat → Nat × Nat}
    (ha : ∀ a ∈ args, ((f a).width, eval O leaves R env resets wire (f a)) = p a) :
    eval O leaves R env resets wire (.gate op w (args.map f)) =
      Node.value O leaves R env resets p (.gate op w args) := by
  rw [eval_gate]
  simp only [List.map_map, Function.comp_def]
  rw [List.map_congr_left ha]
  cases op <;> try rfl
  rcases args with _ | ⟨c, _ | ⟨t, _ | ⟨e, _ | ⟨x, l⟩⟩⟩⟩ <;> rfl

/-- A memory read at an expression whose value is `p`'s of the node's
address evaluates to the node's value read from `p`. -/
theorem eval_memRead_of {j w a : Nat} {e : Expr} {p : Nat → Nat × Nat}
    (ha : eval O leaves R env resets wire e = (p a).2) :
    eval O leaves R env resets wire (.memRead j w e) =
      Node.value O leaves R env resets p (.memRead j w a) := by
  simp only [eval, Node.value, ha]

/-- The unfolding of a node of a well-formed netlist, with the nodes read
by name given their values, evaluates to the node's value, whatever the
names, given more fuel than its position. -/
theorem eval_ofNode {b : Builder} {named : Nat → Bool} (hwf : b.Wf) {fuel i : Nat}
    (hi : i < b.nodes.size) (hfuel : i < fuel) :
    eval O leaves R env resets (fun k => (Netlist.values O leaves R env resets b.nodes)[k]?.getD 0)
        (ofNode b named fuel i) =
      (Netlist.values O leaves R env resets b.nodes)[i]?.getD 0 := by
  induction fuel generalizing i with
  | zero => omega
  | succ fuel ih =>
    obtain ⟨n, hn⟩ : ∃ n, b.nodes[i]? = some n := ⟨b.nodes[i], Array.getElem?_eq_getElem hi⟩
    have hget : b.get i = n := by simp only [Builder.get, hn, Option.getD_some]
    have hval := Netlist.values_getElem? (O := O) (leaves := leaves) (R := R) (env := env)
      (resets := resets) hn (fun k _ m hm => hwf.2 k m hm)
    have ha : ∀ a ∈ n.args,
        ((ofNode b named fuel a).width,
          eval O leaves R env resets (fun k => (Netlist.values O leaves R env resets b.nodes)[k]?.getD 0)
            (ofNode b named fuel a)) = Netlist.prior O leaves R env resets b.nodes a := by
      intro a ha
      have := hwf.2 i n hn a ha
      rw [width_ofNode, ih (by omega) (by omega), Netlist.prior, Netlist.width_eq]
    unfold ofNode
    by_cases hnm : named i
    · simp only [hnm, ↓reduceIte, eval]
    · simp only [hnm, Bool.false_eq_true, ↓reduceIte, hget]
      rw [hval, Option.getD_some, Node.valueIn]
      cases n with
      | gate op w args => exact eval_gate_of ha
      | memRead j w a => exact eval_memRead_of (congrArg Prod.snd (ha a (by simp [Node.args])))
      | extValue => simp only [eval]; simp_all [Node.valueIn]
      | extReady => simp only [eval]; simp_all [Node.valueIn]
      | _ => simp only [eval, Node.value]

/-- The unfolding of a position past the end of the netlist evaluates to
`0`, its value, whatever the fuel: it reads as the constant `0` of no
bits, or by name. -/
theorem eval_ofNode_past {b : Builder} {named : Nat → Bool} {fuel i : Nat}
    (hi : b.nodes.size ≤ i) :
    eval O leaves R env resets (fun k => (Netlist.values O leaves R env resets b.nodes)[k]?.getD 0)
        (ofNode b named fuel i) =
      (Netlist.values O leaves R env resets b.nodes)[i]?.getD 0 := by
  have hv : (Netlist.values O leaves R env resets b.nodes)[i]? = none := by
    rw [Array.getElem?_eq_none_iff, Netlist.values_size]
    exact hi
  have hget : b.get i = .const 0 0 := by
    simp only [Builder.get, Array.getElem?_eq_none hi, Option.getD_none]
  cases fuel with
  | zero => simp only [ofNode, eval]
  | succ fuel =>
    unfold ofNode
    by_cases hnm : named i
    · simp only [hnm, ↓reduceIte, eval]
    · simp only [hnm, Bool.false_eq_true, ↓reduceIte, hget, eval, hv, Option.getD_none,
        Nat.pow_zero, Nat.mod_one]

/-- With fuel for the whole netlist, as the printer gives it, every
unfolding of a well-formed netlist evaluates to its node's value. -/
theorem eval_ofNode_all {b : Builder} {named : Nat → Bool} (hwf : b.Wf) {fuel : Nat}
    (hfuel : b.nodes.size ≤ fuel) (i : Nat) :
    eval O leaves R env resets (fun k => (Netlist.values O leaves R env resets b.nodes)[k]?.getD 0)
        (ofNode b named fuel i) =
      (Netlist.values O leaves R env resets b.nodes)[i]?.getD 0 := by
  by_cases hi : i < b.nodes.size
  · exact eval_ofNode hwf hi (by omega)
  · exact eval_ofNode_past (by omega)

/-- The definition of a wire of a well-formed netlist, with the nodes
read by name given their values, evaluates to the node's value, given
more fuel than its position. -/
theorem eval_define {b : Builder} {named : Nat → Bool} (hwf : b.Wf) {fuel i : Nat}
    (hi : i < b.nodes.size) (hfuel : i < fuel) :
    eval O leaves R env resets (fun k => (Netlist.values O leaves R env resets b.nodes)[k]?.getD 0)
        (define b named fuel i) =
      (Netlist.values O leaves R env resets b.nodes)[i]?.getD 0 := by
  obtain ⟨n, hn⟩ : ∃ n, b.nodes[i]? = some n := ⟨b.nodes[i], Array.getElem?_eq_getElem hi⟩
  have hget : b.get i = n := by simp only [Builder.get, hn, Option.getD_some]
  have hval := Netlist.values_getElem? (O := O) (leaves := leaves) (R := R) (env := env)
    (resets := resets) hn (fun k _ m hm => hwf.2 k m hm)
  have ha : ∀ a ∈ n.args,
      ((ofNode b named fuel a).width,
        eval O leaves R env resets (fun k => (Netlist.values O leaves R env resets b.nodes)[k]?.getD 0)
          (ofNode b named fuel a)) = Netlist.prior O leaves R env resets b.nodes a := by
    intro a ha
    have := hwf.2 i n hn a ha
    rw [width_ofNode, eval_ofNode hwf (by omega) (by omega), Netlist.prior, Netlist.width_eq]
  unfold define
  rw [hget]
  cases n with
  | gate op w args => rw [hval, Option.getD_some, Node.valueIn]; exact eval_gate_of ha
  | memRead j w a =>
    rw [hval, Option.getD_some, Node.valueIn]
    exact eval_memRead_of (congrArg Prod.snd (ha a (by simp [Node.args])))
  | _ => exact eval_ofNode hwf hi (by omega)

end Values

end Expr

/-- The netlist `Netlist.build` gives is well formed, as a builder with
no index: every node comes after its operands (`buildM_correct`'s
invariant, `Conv.Inv`). -/
theorem build_wf (D : Design) (C : Compiled D) : ({ nodes := (build D C).nodes } : Builder).Wf := by
  refine ⟨fun n i h => ?_, fun i n h => ?_⟩
  · simp at h
  · exact (buildM_correct mkNode_adder D C rfl).1.1.2 i n h


/-! ## The plan -/

namespace LeafExpr

/-- A leaf's root (`LeafRoot`) with each node as the expression `f`
gives: what `plan` makes of it. -/
def ofRoot (f : Nat → Expr) : LeafRoot → LeafExpr
  | .reg r => .reg (f r.next)
  | .mem m => .mem (m.ports.map fun (en, a, d) => (f en, f a, f d))
  | .extern e => .extern (e.actions.map fun (en, arg) => (f en, f arg))
  | .childless => .childless

end LeafExpr

namespace Plan

/-- What leaf `l` takes at the end of a tick of clock `c` in the printed
module, given its root (for a register's reset) and the expressions of
its root's nodes, each evaluated by `ev`, a register reading its reset in
`resets` and an extern its reset ports in `ext`: as `Built.stepLeaf` does
with the nodes' values. -/
def stepLeaf (ev : Expr → Nat) (O : Oracle) (c : String) (σ : Binding)
    (resets ext : String → Bool) :
    {J : Interface} → (l : Leaf J) → LeafRoot → LeafExpr → l.State O → l.State O
  | _, .reg r, .reg rr, .reg next, st =>
    if σ.clock r.clock = c then
      match rr.reset with
      | some rs => if resets rs then r.init else BitVec.ofNat _ (ev next)
      | none => BitVec.ofNat _ (ev next)
    else st
  | _, .mem m, _, .mem ports, st =>
    if σ.clock m.clock = c then
      let port : Expr × Expr × Expr → Option (BitVec m.addr × BitVec m.data) := fun p =>
        if ev p.1 % 2 = 1 then some (BitVec.ofNat _ (ev p.2.1), BitVec.ofNat _ (ev p.2.2))
        else none
      MemLog.apply ⟨false, false, ports[0]?.bind port, ports[1]?.bind port⟩ st
    else st
  | _, .extern e J args, _, .extern acts, st =>
    Module.commitExtern (O.denot e J args) (fun x => σ.clock x == c) (fun x => ext (σ.reset x))
      ⟨fun _ => false, fun k =>
        match acts[k.val]? with
        | some p =>
          if σ.clock J.actions[k].clock = c ∧ ev p.1 % 2 = 1 then some (BitVec.ofNat _ (ev p.2))
          else none
        | none => none⟩
      st
  | _, _, _, _, st => st

/-- The value of an expression of the printed module for the netlist `B`
of `C`, on the state `R` of its leaves, the environment `env` and the
resets `resets`, with every name read as its node's value: the wires'
values, which solve the module's wire equations (`Plan.wires_sound`), and
the instances' results, whose arguments are the call nodes' operands
(`Plan.calls_sound`). -/
def eval (B : Built) {D : Design} (C : Compiled D) (O : Oracle)
    (R : (j : Fin C.flat.S.length) → (C.flat.leaves j).State O) (env : TickEnv D.iface)
    (resets : String → Bool) (e : Expr) : Nat :=
  e.eval O C.flat.leaves R env resets (B.val C O R env resets)

/-- The state that the printed module of the plan `P` of the netlist `B`
computes for a tick of clock `c` from the state `R` it reads: every leaf
as its root's expressions say (`Plan.stepLeaf`), the expressions and the
registers reading the resets `resets`, the externs' reset ports `ext`. -/
def stepCore (P : Plan) (B : Built) {D : Design} (C : Compiled D) (O : Oracle) (c : String)
    (env : TickEnv D.iface) (resets ext : String → Bool) (R : D.State O) : D.State O :=
  let R' := cast (C.flat.state_eq_leaves O) (cast (C.state_eq O) R)
  cast (C.state_eq O).symm (cast (C.flat.state_eq_leaves O).symm fun j =>
    Plan.stepLeaf (Plan.eval B C O R' env resets) O c (C.flat.body.binds j) resets ext
      (C.flat.leaves j) (B.leaves.getD j.val .childless) (P.leaves.getD j.val .childless) (R' j))

/-- What the environment sees of a tick of clock `c` in the printed
module of the plan `P` of `B` from the state `R` it reads: a value method
that `c`'s schedule reads returns its `ret` expression if its `ok`
expression is `1`, and an action method that the environment calls and
`c`'s schedule calls succeeds if its `ok` expression is `1`. -/
def outputsCore (P : Plan) (B : Built) {D : Design} (C : Compiled D) (O : Oracle) (c : String)
    (env : TickEnv D.iface) (resets : String → Bool) (R : D.State O) : TickObs D.iface :=
  let ev := Plan.eval B C O (cast (C.flat.state_eq_leaves O) (cast (C.state_eq O) R)) env resets
  { values := fun m =>
      if ((B.clockRoots c).map fun r => r.values.contains m.val).getD false then
        (P.values[m.val]?).join.map fun p =>
          if ev p.2 % 2 = 1 then some (BitVec.ofNat _ (ev p.1)) else none
      else none
    actions := fun m =>
      if (env.actions m).isSome ∧ ((B.clockRoots c).map fun r => r.actions.contains m.val).getD false
      then (P.actions[m.val]?).join.map fun ok => decide (ev ok % 2 = 1)
      else none }

/-- The rules of clock `c`'s schedule with whether each fires in a tick
in the printed module of the plan `P` of `B` from the state `R` it reads:
whether its `fire` expression is `1`. -/
def firedCore (P : Plan) (B : Built) {D : Design} (C : Compiled D) (O : Oracle) (c : String)
    (env : TickEnv D.iface) (resets : String → Bool) (R : D.State O) : List (String × Bool) :=
  let ev := Plan.eval B C O (cast (C.flat.state_eq_leaves O) (cast (C.state_eq O) R)) env resets
  (((B.clocks.zip P.fires).find? (·.1.clock == c)).map fun p =>
    p.2.map fun (rule, e) => (rule, decide (ev e % 2 = 1))).getD []

/-- The resets the printed module of a tick of clock `c` reads where the
circuits read them as inputs, on the state `R` the tick's circuits read,
with the resets `resets` asserted: a derived reset as its wire says
(`Built.readReset`, the netlist's value of its signal's node), and any
other as the tick's commit presents it (`Compiled.resetsAt`), a port as
the tick samples it. -/
def readAt (B : Built) {D : Design} (C : Compiled D) (O : Oracle) (c : String)
    (env : TickEnv D.iface) (resets : String → Bool) (R : D.State O) : String → Bool :=
  B.readReset C (B.val C O (cast (C.flat.state_eq_leaves O) (cast (C.state_eq O) R)) env
    (C.resetsAt O c resets R)) (C.resetsAt O c resets R)

/-- The state after a tick of clock `c` from `R` in the printed module of
the plan `P` of `B`: the levels of the tick's resets set and the netlist
settled (`Built.start`: the derived wires apply the asynchronous derived
resets they assert, of every clock, and set the levels bound to them),
the module's expressions evaluated (`Plan.stepCore`), reading a register's
reset and an `inputReset` as the printed text does, a derived reset as
its wire (`Plan.readAt`) and a port as the tick samples it, and the
externs' reset ports as the tick's commit presents them
(`Compiled.resetsAt`: the instances' `rst` and `arst`, scaffolding), then
the levels the tick raises and the netlist settled again (`Built.settleAll`).
The module reads a reset's level as the reset's port, which the
environment holds at the level, and keeps no state for it. -/
def step (P : Plan) (B : Built) {D : Design} (C : Compiled D) (O : Oracle) (c : String)
    (env : TickEnv D.iface) (resets : String → Bool) (R : D.State O) : D.State O :=
  let R₁ := B.start C O c resets R
  B.settleAll C O (D.setLevels O (D.raisedLevels c resets)
    (P.stepCore B C O c env (readAt B C O c env resets R₁) (C.resetsAt O c resets R₁) R₁))

/-- What the environment sees of a tick of clock `c` from `R` in the
printed module of `P`: `Plan.outputsCore` on the state the netlist's
start leaves, reading the resets as `Plan.step` does. -/
def outputs (P : Plan) (B : Built) {D : Design} (C : Compiled D) (O : Oracle) (c : String)
    (env : TickEnv D.iface) (resets : String → Bool) (R : D.State O) : TickObs D.iface :=
  let R₁ := B.start C O c resets R
  P.outputsCore B C O c env (readAt B C O c env resets R₁) R₁

/-- The rules of clock `c`'s schedule with whether each fires in a tick
from `R` in the printed module of `P`: `Plan.firedCore` on the state the
netlist's start leaves, reading the resets as `Plan.step` does. -/
def fired (P : Plan) (B : Built) {D : Design} (C : Compiled D) (O : Oracle) (c : String)
    (env : TickEnv D.iface) (resets : String → Bool) (R : D.State O) : List (String × Bool) :=
  let R₁ := B.start C O c resets R
  P.firedCore B C O c env (readAt B C O c env resets R₁) R₁

end Plan

section Plan

variable (B : Built)

/-- The builder of the netlist `B`, as `plan` reads it. -/
abbrev Built.builder : Builder := { nodes := B.nodes }

/-- The unfolding `plan` gives each root node: with the plan's names and
fuel for the whole netlist. -/
abbrev Built.unfold : Nat → Expr :=
  Expr.ofNode B.builder (plan B).named (B.nodes.size + 1)

/-- What each leaf takes, in `plan B`: its root's nodes unfolded. -/
theorem plan_leaves : (plan B).leaves = B.leaves.map (LeafExpr.ofRoot B.unfold) := by
  show List.map _ B.leaves = _
  refine List.map_congr_left fun r _ => ?_
  cases r <;> rfl

/-- Each value method's `ret` and `ok`, in `plan B`: their nodes unfolded. -/
theorem plan_values :
    (plan B).values = B.values.map (·.map fun (ret, ok) => (B.unfold ret, B.unfold ok)) := rfl

/-- Each action method's `ok`, in `plan B`: its node unfolded. -/
theorem plan_actions : (plan B).actions = B.actions.map (·.map B.unfold) := rfl

/-- Each clock's rules' `fire`s, in `plan B`: their nodes unfolded, in
`B.clocks`' order. -/
theorem plan_fires :
    (plan B).fires = B.clocks.map (·.fires.map fun (rule, i) => (rule, B.unfold i)) := rfl

/-- Every wire of `plan B` is a node of the netlist, defined by
`Expr.define` with the plan's names and fuel. -/
theorem plan_wires :
    ∀ p ∈ (plan B).wires, p.1 < B.nodes.size ∧
      p.2 = Expr.define B.builder (plan B).named (B.nodes.size + 1) p.1 := by
  intro p hp
  obtain ⟨i, hi, rfl⟩ := List.mem_map.mp hp
  exact ⟨List.mem_range.mp (List.mem_filter.mp hi).1, rfl⟩

/-- Every extern call of `plan B` has as argument the unfolding of the
call node's operand. -/
theorem plan_calls :
    ∀ p ∈ (plan B).calls, ∃ a ∈ (B.builder.get p.1).args, p.2 = B.unfold a := by
  intro p hp
  obtain ⟨⟨i, a⟩, hia, rfl⟩ := List.mem_map.mp hp
  obtain ⟨k, -, hk⟩ := List.mem_filterMap.mp hia
  refine ⟨a, ?_, rfl⟩
  clear hp hia
  split at hk
  · split at hk <;> (try simp only [reduceCtorEq] at hk) <;>
    · simp only [Option.some.injEq, Prod.mk.injEq] at hk
      obtain ⟨rfl, rfl⟩ := hk
      rename_i h
      rw [h]
      simp only [Node.args, List.mem_singleton]
  · simp only [reduceCtorEq] at hk

end Plan

section Sound

variable {B : Built}

/-- Every root `plan` gives evaluates to its node's value: the
unfoldings have the whole netlist's fuel (`Expr.eval_ofNode_all`). -/
theorem Plan.unfold_sound {S : Scope} {I : Interface} {O : Oracle}
    {leaves : (j : Fin S.length) → Leaf S[j].2} {R : (j : Fin S.length) → (leaves j).State O}
    {env : TickEnv I} {resets : String → Bool} (hwf : B.builder.Wf) (i : Nat) :
    (B.unfold i).eval O leaves R env resets
        (fun k => (Netlist.values O leaves R env resets B.nodes)[k]?.getD 0) =
      (Netlist.values O leaves R env resets B.nodes)[i]?.getD 0 :=
  Expr.eval_ofNode_all hwf (Nat.le_succ _) i

/-- Every root `plan` gives evaluates in the printed module
(`Plan.eval`) to its node's value in the netlist (`Built.val`). -/
theorem Plan.eval_unfold (hwf : B.builder.Wf) {D : Design} (C : Compiled D) (O : Oracle)
    (R : (j : Fin C.flat.S.length) → (C.flat.leaves j).State O) (env : TickEnv D.iface)
    (resets : String → Bool) (i : Nat) :
    Plan.eval B C O R env resets (B.unfold i) = B.val C O R env resets i :=
  Plan.unfold_sound hwf i

/-- Every wire of `plan B` is defined by an expression that evaluates to
its node's value: the netlist's values solve the module's wire
equations. -/
theorem Plan.wires_sound {S : Scope} {I : Interface} {O : Oracle}
    {leaves : (j : Fin S.length) → Leaf S[j].2} {R : (j : Fin S.length) → (leaves j).State O}
    {env : TickEnv I} {resets : String → Bool} (hwf : B.builder.Wf) :
    ∀ p ∈ (plan B).wires, p.2.eval O leaves R env resets
        (fun k => (Netlist.values O leaves R env resets B.nodes)[k]?.getD 0) =
      (Netlist.values O leaves R env resets B.nodes)[p.1]?.getD 0 := by
  intro p hp
  obtain ⟨hi, he⟩ := plan_wires B p hp
  rw [he]
  exact Expr.eval_define hwf hi (by omega)

/-- The argument of every extern call of `plan B` evaluates to the value
of the call node's operand. -/
theorem Plan.calls_sound {S : Scope} {I : Interface} {O : Oracle}
    {leaves : (j : Fin S.length) → Leaf S[j].2} {R : (j : Fin S.length) → (leaves j).State O}
    {env : TickEnv I} {resets : String → Bool} (hwf : B.builder.Wf) :
    ∀ p ∈ (plan B).calls, ∃ a ∈ (B.builder.get p.1).args, p.2.eval O leaves R env resets
        (fun k => (Netlist.values O leaves R env resets B.nodes)[k]?.getD 0) =
      (Netlist.values O leaves R env resets B.nodes)[a]?.getD 0 := by
  intro p hp
  obtain ⟨a, ha, he⟩ := plan_calls B p hp
  exact ⟨a, ha, he ▸ Plan.unfold_sound hwf a⟩

/-- A leaf steps in the printed module as in the netlist when each of
its root's expressions evaluates to its node's value. -/
theorem Plan.stepLeaf_ofRoot {ev : Expr → Nat} {f : Nat → Expr} {val : Nat → Nat}
    (h : ∀ k, ev (f k) = val k) (O : Oracle) (c : String) (σ : Binding)
    (resets ext : String → Bool) {J : Interface} (l : Leaf J) (root : LeafRoot) (st : l.State O) :
    Plan.stepLeaf ev O c σ resets ext l root (LeafExpr.ofRoot f root) st =
      Built.stepLeaf val O c σ resets ext l root st := by
  cases l <;> cases root <;>
    simp only [Plan.stepLeaf, Built.stepLeaf, LeafExpr.ofRoot, h, List.getElem?_map,
      Option.bind_map, Function.comp_def]
  all_goals try rfl
  congr 2
  funext k
  cases ‹ExternRoot›.actions[k.val]? <;> simp only [Option.map_some, Option.map_none, h]

/-- The printed module's tick from the state it reads is the netlist's
(`Built.stepCore`). -/
theorem Plan.stepCore_eq (hwf : B.builder.Wf) {D : Design} (C : Compiled D) (O : Oracle)
    (c : String) (env : TickEnv D.iface) (resets ext : String → Bool) (R : D.State O) :
    (plan B).stepCore B C O c env resets ext R = B.stepCore C O c env resets ext R := by
  simp only [Plan.stepCore, Built.stepCore, plan_leaves]
  congr 2
  funext j
  rw [List.getD_eq_getElem?_getD, List.getD_eq_getElem?_getD, List.getElem?_map]
  have h := Plan.eval_unfold hwf C O (cast (C.flat.state_eq_leaves O) (cast (C.state_eq O) R))
    env resets
  cases B.leaves[j.val]? with
  | none => exact Plan.stepLeaf_ofRoot h _ _ _ _ _ _ .childless _
  | some root => exact Plan.stepLeaf_ofRoot h _ _ _ _ _ _ root _

/-- What the environment sees of the printed module's tick from the state
it reads is the netlist's (`Built.outputsCore`). -/
theorem Plan.outputsCore_eq (hwf : B.builder.Wf) {D : Design} (C : Compiled D) (O : Oracle)
    (c : String) (env : TickEnv D.iface) (resets : String → Bool) (R : D.State O) :
    (plan B).outputsCore B C O c env resets R = B.outputsCore C O c env resets R := by
  simp only [Plan.outputsCore, Built.outputsCore, plan_values, plan_actions, List.getElem?_map]
  congr 1
  · funext m
    split
    · cases B.values[m.val]? with
      | none => rfl
      | some v =>
        cases v <;> simp only [Option.map_some, Option.map_none, Option.join_some,
          Plan.eval_unfold hwf]
    · rfl
  · funext m
    split
    · cases B.actions[m.val]? with
      | none => rfl
      | some v =>
        cases v <;> simp only [Option.map_some, Option.map_none, Option.join_some,
          Plan.eval_unfold hwf]
    · rfl

/-- The clock `c` among clocks paired with what `g` gives each. -/
theorem Plan.find?_zip {α : Type} (g : ClockRoots → α) (c : String) :
    ∀ l : List ClockRoots, (l.zip (l.map g)).find? (·.1.clock == c) =
      (l.find? (·.clock == c)).map fun r => (r, g r)
  | [] => rfl
  | r :: l => by
    simp only [List.map_cons, List.zip_cons_cons, List.find?_cons]
    cases r.clock == c
    · exact Plan.find?_zip g c l
    · rfl

/-- The rules the printed module fires from the state it reads are the
netlist's (`Built.firedCore`). -/
theorem Plan.firedCore_eq (hwf : B.builder.Wf) {D : Design} (C : Compiled D) (O : Oracle)
    (c : String) (env : TickEnv D.iface) (resets : String → Bool) (R : D.State O) :
    (plan B).firedCore B C O c env resets R = B.firedCore C O c env resets R := by
  simp only [Plan.firedCore, Built.firedCore, Built.clockRoots, plan_fires, Plan.find?_zip,
    Option.map_map, Function.comp_def, List.map_map, Plan.eval_unfold hwf]

end Sound

/-! ## The wire equations have one solution -/

/-- Whether a node is an extern call, a value method's result or a
method's readiness: a name the instance drives, read by name in every
expression (`Expr.ofNode`). -/
def Node.isCall : Node → Bool
  | .extValue .. | .extReady .. => true
  | .const .. | .gate .. | .reg .. | .memRead .. | .inputArg .. | .inputEn .. | .inputActArg ..
  | .inputReset .. => false

/-- Whether a node is a gate or a memory read, what a wire of `plan` is
(its `isLeaf` is the negation). -/
def Node.isOp : Node → Bool
  | .gate .. | .memRead .. => true
  | .const .. | .reg .. | .extValue .. | .extReady .. | .inputArg .. | .inputEn ..
  | .inputActArg .. | .inputReset .. => false

/-- An operand of a node of a well-formed netlist comes before it, and
the node is in the netlist (past its end a position reads as a constant,
which has none). -/
theorem Builder.arg_lt {b : Builder} (hwf : b.Wf) {i a : Nat} (ha : a ∈ (b.get i).args) :
    a < i ∧ i < b.nodes.size := by
  unfold Builder.get at ha
  cases hn : b.nodes[i]? with
  | none => simp only [hn, Option.getD_none, Node.args, List.not_mem_nil] at ha
  | some n =>
    rw [hn, Option.getD_some] at ha
    refine ⟨hwf.2 i n hn a ha, Nat.lt_of_not_le fun h => ?_⟩
    rw [Array.getElem?_eq_none h] at hn
    cases hn

namespace Expr

/-- The names an expression reads: its `ref`s, a gate's operands' in
order and a memory read's address's. -/
def refs : Expr → List Nat
  | .gate _ _ args => args.attach.flatMap fun ⟨a, _⟩ => refs a
  | .memRead _ _ a => refs a
  | .ref i _ => [i]
  | .const .. | .reg .. | .inputArg .. | .inputEn .. | .inputActArg .. | .inputReset .. => []
termination_by e => sizeOf e
decreasing_by all_goals simp_wf <;> (try have := List.sizeOf_lt_of_mem ‹_›) <;> omega

/-- A gate reads the names its operands read. -/
theorem mem_refs_gate {k : Nat} {op : Op} {w : Nat} {args : List Expr} :
    k ∈ (gate op w args).refs ↔ ∃ a ∈ args, k ∈ a.refs := by
  simp only [refs, List.mem_flatMap, List.mem_attach, true_and, Subtype.exists, exists_prop]

section Refs

variable {S : Scope} {I : Interface} {O : Oracle} {leaves : (j : Fin S.length) → Leaf S[j].2}
  {R : (j : Fin S.length) → (leaves j).State O} {env : TickEnv I} {resets : String → Bool}

/-- An expression's value depends only on the names it reads. -/
theorem eval_congr {wire wire' : Nat → Nat} :
    (e : Expr) → (∀ k ∈ e.refs, wire k = wire' k) →
      eval O leaves R env resets wire e = eval O leaves R env resets wire' e
  | .gate op w args, h => by
    have hm : (args.map fun a => (a.width, eval O leaves R env resets wire a)) =
        args.map fun a => (a.width, eval O leaves R env resets wire' a) :=
      List.map_congr_left fun a ha => by
        rw [eval_congr a fun k hk => h k (mem_refs_gate.mpr ⟨a, ha, hk⟩)]
    rw [eval_gate, eval_gate, hm]
  | .memRead j w a, h => by
    simp only [refs] at h
    simp only [eval, eval_congr a h]
  | .ref i _, h => by
    simp only [refs, List.mem_singleton, forall_eq] at h
    simp only [eval, h]
  | .const .., _ | .reg .., _ | .inputArg .., _ | .inputEn .., _ | .inputActArg .., _
  | .inputReset .., _ => by simp only [eval]
termination_by e => sizeOf e
decreasing_by all_goals simp_wf <;> (try have := List.sizeOf_lt_of_mem ‹_›) <;> omega

end Refs

/-- What the unfolding of node `i` reads: names of nodes up to `i` (`i`
itself, or names its operands read, which come before it), and, given
more fuel than `i` or than the netlist's size, only nodes with names or
extern calls (out of fuel, the unfolding would read `i` by name whatever
`named` says). -/
theorem refs_ofNode {b : Builder} {named : Nat → Bool} (hwf : b.Wf) {k : Nat} :
    ∀ {fuel i : Nat}, k ∈ (ofNode b named fuel i).refs →
      k ≤ i ∧ (i < fuel ∨ b.nodes.size < fuel → named k = true ∨ (b.get k).isCall = true)
  | 0, i, hk => by
    simp only [ofNode, refs, List.mem_singleton] at hk
    exact ⟨Nat.le_of_eq hk, fun h => by omega⟩
  | fuel + 1, i, hk => by
    have harg : ∀ a ∈ (b.get i).args, a < i ∧ i < b.nodes.size := fun _ ha => Builder.arg_lt hwf ha
    unfold ofNode at hk
    by_cases hnm : named i
    · simp only [hnm, ↓reduceIte, refs, List.mem_singleton] at hk
      subst hk
      exact ⟨Nat.le_refl _, fun _ => .inl hnm⟩
    · simp only [hnm, Bool.false_eq_true, ↓reduceIte] at hk
      cases hn : b.get i
      case gate op w args =>
        rw [hn] at hk harg
        obtain ⟨e, he, hke⟩ := mem_refs_gate.mp hk
        obtain ⟨a, ha, rfl⟩ := List.mem_map.mp he
        have := harg a ha
        have ih := refs_ofNode hwf hke
        exact ⟨by omega, fun _ => ih.2 (.inl (by omega))⟩
      case memRead j w a =>
        rw [hn] at hk harg
        simp only [refs] at hk
        have := harg a (List.mem_singleton_self a)
        have ih := refs_ofNode hwf hk
        exact ⟨by omega, fun _ => ih.2 (.inl (by omega))⟩
      case extValue =>
        rw [hn] at hk
        simp only [refs, List.mem_singleton] at hk
        subst hk
        exact ⟨Nat.le_refl _, fun _ => .inr (by rw [hn]; rfl)⟩
      case extReady =>
        rw [hn] at hk
        simp only [refs, List.mem_singleton] at hk
        subst hk
        exact ⟨Nat.le_refl _, fun _ => .inr (by rw [hn]; rfl)⟩
      all_goals
        rw [hn] at hk
        simp only [refs, List.not_mem_nil] at hk

/-- The unfolding of node `i` of a well-formed netlist reads names of
nodes up to `i`. -/
theorem refs_ofNode_le {b : Builder} {named : Nat → Bool} (hwf : b.Wf) {fuel i : Nat} :
    ∀ k ∈ (ofNode b named fuel i).refs, k ≤ i :=
  fun _ hk => (refs_ofNode hwf hk).1

/-- With more fuel than its position or than the netlist's size, the
unfolding of a node reads only nodes with names and extern calls. -/
theorem refs_ofNode_named {b : Builder} {named : Nat → Bool} (hwf : b.Wf) {fuel i : Nat}
    (hfuel : i < fuel ∨ b.nodes.size < fuel) :
    ∀ k ∈ (ofNode b named fuel i).refs, named k = true ∨ (b.get k).isCall = true :=
  fun _ hk => (refs_ofNode hwf hk).2 hfuel

/-- The definition of a wire, a gate or a memory read of a well-formed
netlist, reads only nodes before it, and, given at least its position as
fuel, only nodes with names and extern calls. -/
theorem refs_define {b : Builder} {named : Nat → Bool} (hwf : b.Wf) {fuel i k : Nat}
    (hop : (b.get i).isOp = true) (hk : k ∈ (define b named fuel i).refs) :
    k < i ∧ (i ≤ fuel → named k = true ∨ (b.get k).isCall = true) := by
  have harg : ∀ a ∈ (b.get i).args, a < i ∧ i < b.nodes.size := fun _ ha => Builder.arg_lt hwf ha
  unfold define at hk
  cases hn : b.get i
  case gate op w args =>
    rw [hn] at hk harg
    obtain ⟨e, he, hke⟩ := mem_refs_gate.mp hk
    obtain ⟨a, ha, rfl⟩ := List.mem_map.mp he
    have := harg a ha
    have ih := refs_ofNode hwf hke
    exact ⟨by omega, fun _ => ih.2 (.inl (by omega))⟩
  case memRead j w a =>
    rw [hn] at hk harg
    simp only [refs] at hk
    have := harg a (List.mem_singleton_self a)
    have ih := refs_ofNode hwf hk
    exact ⟨by omega, fun _ => ih.2 (.inl (by omega))⟩
  all_goals
    rw [hn] at hop
    simp only [Node.isOp, Bool.false_eq_true] at hop

/-- The definition of a wire of a well-formed netlist reads only nodes
before it: the module's wire equations are acyclic. -/
theorem refs_define_lt {b : Builder} {named : Nat → Bool} (hwf : b.Wf) {fuel i : Nat}
    (hop : (b.get i).isOp = true) : ∀ k ∈ (define b named fuel i).refs, k < i :=
  fun _ hk => (refs_define hwf hop hk).1

end Expr

section Unique

variable (B : Built)

/-- Every extern call of `plan B` is a call node. -/
theorem plan_calls_isCall : ∀ p ∈ (plan B).calls, (B.builder.get p.1).isCall = true := by
  intro p hp
  obtain ⟨⟨i, a⟩, hia, rfl⟩ := List.mem_map.mp hp
  obtain ⟨k, -, hk⟩ := List.mem_filterMap.mp hia
  clear hp hia
  split at hk
  · split at hk <;> (try simp only [reduceCtorEq] at hk) <;>
    · simp only [Option.some.injEq, Prod.mk.injEq] at hk
      obtain ⟨rfl, rfl⟩ := hk
      rename_i h
      rw [h]
      rfl
  · simp only [reduceCtorEq] at hk

/-- Every wire of `plan B` is a gate or a memory read. -/
theorem plan_wires_op : ∀ p ∈ (plan B).wires, (B.builder.get p.1).isOp = true := by
  intro p hp
  obtain ⟨i, hi, rfl⟩ := List.mem_map.mp hp
  have h := (List.mem_filter.mp hi).2
  clear hp hi
  simp only [Bool.and_eq_true, Bool.not_eq_true'] at h
  obtain ⟨⟨-, h⟩, -⟩ := h
  split at h
  · rename_i heq
    rw [heq]
    rfl
  · rename_i heq
    rw [heq]
    rfl
  · simp only [Bool.true_eq_false] at h

/-- A node with a name in `plan B` is a wire, with its definition, or an
extern call (`plan`'s `named`: the wires and the calls whose results are
read). -/
theorem plan_named {i : Nat} (h : (plan B).named i = true) :
    (i, Expr.define B.builder (plan B).named (B.nodes.size + 1) i) ∈ (plan B).wires ∨
      (B.builder.get i).isCall = true := by
  rcases Bool.or_eq_true_iff.mp h with h' | h'
  · rw [Std.HashSet.contains_ofList, List.contains_iff_mem] at h'
    exact .inl (List.mem_map.mpr ⟨i, h', rfl⟩)
  · rw [Std.HashSet.contains_ofList, List.contains_iff_mem] at h'
    obtain ⟨⟨i', a⟩, hia, rfl⟩ := List.mem_map.mp h'
    exact .inr (plan_calls_isCall B _ (List.mem_map.mpr ⟨(i', a), hia, rfl⟩))

end Unique

namespace Plan

variable {B : Built}

/-- A reading `wire` of the names of the printed module of the plan `P`
of `B` is a solution of its equations when every wire is its
definition's value (`wire n_i = e_i;`) and every extern call, a name an
instance drives, given to the module from outside, reads as the netlist
says (where the oracle enters). The netlist's own values are one
(`Plan.solution_val`), and the only one (`Plan.solution_unique`). -/
def Solution (P : Plan) (B : Built) {D : Design} (C : Compiled D) (O : Oracle)
    (R : (j : Fin C.flat.S.length) → (C.flat.leaves j).State O) (env : TickEnv D.iface)
    (resets : String → Bool) (wire : Nat → Nat) : Prop :=
  (∀ p ∈ P.wires, wire p.1 = p.2.eval O C.flat.leaves R env resets wire) ∧
    ∀ k, (B.builder.get k).isCall = true → wire k = B.val C O R env resets k

/-- The netlist's values solve the printed module's equations
(`Plan.wires_sound`). -/
theorem solution_val (hwf : B.builder.Wf) {D : Design} (C : Compiled D) (O : Oracle)
    (R : (j : Fin C.flat.S.length) → (C.flat.leaves j).State O) (env : TickEnv D.iface)
    (resets : String → Bool) : (plan B).Solution B C O R env resets (B.val C O R env resets) :=
  ⟨fun p hp => (Plan.wires_sound hwf p hp).symm, fun _ _ => rfl⟩

/-- **The printed module's equations have one solution**: in any
solution, every node with a name (a wire or an extern call) reads as its
node's value. By strong induction on the node: a wire's definition reads
only earlier names (`Expr.refs_define`), which the solution reads as the
netlist does, so it evaluates as it does on the netlist's values
(`Expr.eval_congr`), to the node's value (`Expr.eval_define`). -/
theorem solution_unique (hwf : B.builder.Wf) {D : Design} {C : Compiled D} {O : Oracle}
    {R : (j : Fin C.flat.S.length) → (C.flat.leaves j).State O} {env : TickEnv D.iface}
    {resets : String → Bool} {wire : Nat → Nat} (hsol : (plan B).Solution B C O R env resets wire) :
    ∀ i, (plan B).named i = true ∨ (B.builder.get i).isCall = true →
      wire i = B.val C O R env resets i := by
  intro i
  induction i using Nat.strongRecOn with
  | _ i ih =>
    intro hi
    rcases hi with hi | hi
    · rcases plan_named B hi with hw | hc
      · have hop : (B.builder.get i).isOp = true := plan_wires_op B _ hw
        have hlt : i < B.nodes.size := (plan_wires B _ hw).1
        have h1 : wire i = _ := hsol.1 _ hw
        have hk : ∀ k ∈ (Expr.define B.builder (plan B).named (B.nodes.size + 1) i).refs,
            wire k = B.val C O R env resets k := fun k hk =>
          have h := Expr.refs_define hwf hop hk
          ih k h.1 (h.2 (by omega))
        rw [h1, Expr.eval_congr _ hk]
        exact Plan.wires_sound hwf _ hw
      · exact hsol.2 i hc
    · exact hsol.2 i hi

/-- In any solution of the printed module's equations, every root
`plan` gives evaluates to its node's value (`Plan.eval_unfold`): it
reads only nodes with names and extern calls (`Expr.refs_ofNode_named`). -/
theorem eval_unfold_solution (hwf : B.builder.Wf) {D : Design} {C : Compiled D} {O : Oracle}
    {R : (j : Fin C.flat.S.length) → (C.flat.leaves j).State O} {env : TickEnv D.iface}
    {resets : String → Bool} {wire : Nat → Nat} (hsol : (plan B).Solution B C O R env resets wire)
    (i : Nat) : (B.unfold i).eval O C.flat.leaves R env resets wire = B.val C O R env resets i := by
  rw [Expr.eval_congr _ fun k hk =>
    solution_unique hwf hsol k (Expr.refs_ofNode_named hwf (.inr (Nat.lt_succ_self _)) k hk)]
  exact Plan.eval_unfold hwf C O R env resets i

/-- In any solution of the printed module's equations, every wire's
definition evaluates to its node's value. -/
theorem eval_wire_solution (hwf : B.builder.Wf) {D : Design} {C : Compiled D} {O : Oracle}
    {R : (j : Fin C.flat.S.length) → (C.flat.leaves j).State O} {env : TickEnv D.iface}
    {resets : String → Bool} {wire : Nat → Nat} (hsol : (plan B).Solution B C O R env resets wire) :
    ∀ p ∈ (plan B).wires, p.2.eval O C.flat.leaves R env resets wire = B.val C O R env resets p.1 :=
  fun p hp => (hsol.1 p hp).symm.trans
    (solution_unique hwf hsol p.1 (.inl (by
      obtain ⟨i, hi, rfl⟩ := List.mem_map.mp hp
      exact Bool.or_eq_true_iff.mpr (.inl (by
        rw [Std.HashSet.contains_ofList, List.contains_iff_mem]
        exact hi)))))

end Plan

/-! ## The printed module's tick under any solution -/

namespace Plan

/-- What the printed module of the plan `P` of `B` computes in a tick of
clock `c` from the state `R` it reads (`Plan.stepCore`), with its names
read by `wire`, on the state of the leaves: `Plan.stepCore` is the
reading of the netlist's values (`Plan.stepCore_eq_stepWithCore`). -/
def stepWithCore (P : Plan) (B : Built) {D : Design} (C : Compiled D) (O : Oracle) (c : String)
    (env : TickEnv D.iface) (resets ext : String → Bool) (R : D.State O) (wire : Nat → Nat) :
    D.State O :=
  let R' := cast (C.flat.state_eq_leaves O) (cast (C.state_eq O) R)
  cast (C.state_eq O).symm (cast (C.flat.state_eq_leaves O).symm fun j =>
    Plan.stepLeaf (fun e => e.eval O C.flat.leaves R' env resets wire) O c (C.flat.body.binds j)
      resets ext (C.flat.leaves j) (B.leaves.getD j.val .childless) (P.leaves.getD j.val .childless)
      (R' j))

/-- What the environment sees of the printed module's tick from the state
it reads (`Plan.outputsCore`), with its names read by `wire`. -/
def outputsWithCore (P : Plan) (B : Built) {D : Design} (C : Compiled D) (O : Oracle) (c : String)
    (env : TickEnv D.iface) (resets : String → Bool) (R : D.State O) (wire : Nat → Nat) :
    TickObs D.iface :=
  let ev := fun (e : Expr) =>
    e.eval O C.flat.leaves (cast (C.flat.state_eq_leaves O) (cast (C.state_eq O) R)) env resets wire
  { values := fun m =>
      if ((B.clockRoots c).map fun r => r.values.contains m.val).getD false then
        (P.values[m.val]?).join.map fun p =>
          if ev p.2 % 2 = 1 then some (BitVec.ofNat _ (ev p.1)) else none
      else none
    actions := fun m =>
      if (env.actions m).isSome ∧ ((B.clockRoots c).map fun r => r.actions.contains m.val).getD false
      then (P.actions[m.val]?).join.map fun ok => decide (ev ok % 2 = 1)
      else none }

/-- The rules of clock `c`'s schedule with whether each fires in the
printed module's tick from the state it reads (`Plan.firedCore`), with
its names read by `wire`. -/
def firedWithCore (P : Plan) (B : Built) {D : Design} (C : Compiled D) (O : Oracle) (c : String)
    (env : TickEnv D.iface) (resets : String → Bool) (R : D.State O) (wire : Nat → Nat) :
    List (String × Bool) :=
  let ev := fun (e : Expr) =>
    e.eval O C.flat.leaves (cast (C.flat.state_eq_leaves O) (cast (C.state_eq O) R)) env resets wire
  (((B.clocks.zip P.fires).find? (·.1.clock == c)).map fun p =>
    p.2.map fun (rule, e) => (rule, decide (ev e % 2 = 1))).getD []

/-- A reading `wire` of the names of the printed module of the plan `P`
of `B` on the state `R` of its leaves solves its equations as the text
reads them, a derived reset by its wire and any other reset as `ports`
says (`Built.readReset` of `wire`): it is a solution (`Plan.Solution`)
for that reading of the resets, and each derived reset's wire, which
`wire` reads at its signal's node, is the value of the expression the
printer gives it (`wire por = …;`, the plan's derived root). -/
def SolutionAt (P : Plan) (B : Built) {D : Design} (C : Compiled D) (O : Oracle)
    (R : (j : Fin C.flat.S.length) → (C.flat.leaves j).State O) (env : TickEnv D.iface)
    (ports : String → Bool) (wire : Nat → Nat) : Prop :=
  P.Solution B C O R env (B.readReset C wire ports) wire ∧
    ∀ p ∈ B.derived.zip P.derived,
      wire p.1.2 = p.2.2.eval O C.flat.leaves R env (B.readReset C wire ports) wire

/-- What the printed module of `P` computes in a tick of clock `c` from
`R` (`Plan.step`), with its names read by `wire` on the state the
netlist's start leaves: the expressions and the registers reading a
derived reset as its wire in `wire` (`Built.readReset`) and a port as the
tick samples it, the externs' reset ports as the commit presents them. -/
def stepWith (P : Plan) (B : Built) {D : Design} (C : Compiled D) (O : Oracle) (c : String)
    (env : TickEnv D.iface) (resets : String → Bool) (R : D.State O) (wire : Nat → Nat) :
    D.State O :=
  let R₁ := B.start C O c resets R
  B.settleAll C O (D.setLevels O (D.raisedLevels c resets)
    (P.stepWithCore B C O c env (B.readReset C wire (C.resetsAt O c resets R₁))
      (C.resetsAt O c resets R₁) R₁ wire))

/-- What the environment sees of the printed module's tick
(`Plan.outputs`), with its names read by `wire`. -/
def outputsWith (P : Plan) (B : Built) {D : Design} (C : Compiled D) (O : Oracle) (c : String)
    (env : TickEnv D.iface) (resets : String → Bool) (R : D.State O) (wire : Nat → Nat) :
    TickObs D.iface :=
  let R₁ := B.start C O c resets R
  P.outputsWithCore B C O c env (B.readReset C wire (C.resetsAt O c resets R₁)) R₁ wire

/-- The rules of clock `c`'s schedule with whether each fires in the
printed module's tick (`Plan.fired`), with its names read by `wire`. -/
def firedWith (P : Plan) (B : Built) {D : Design} (C : Compiled D) (O : Oracle) (c : String)
    (env : TickEnv D.iface) (resets : String → Bool) (R : D.State O) (wire : Nat → Nat) :
    List (String × Bool) :=
  let R₁ := B.start C O c resets R
  P.firedWithCore B C O c env (B.readReset C wire (C.resetsAt O c resets R₁)) R₁ wire

variable {B : Built}

/-- `Plan.stepCore` reads every name as its node's value. -/
theorem stepCore_eq_stepWithCore (P : Plan) (B : Built) {D : Design} (C : Compiled D)
    (O : Oracle) (c : String) (env : TickEnv D.iface) (resets ext : String → Bool)
    (R : D.State O) :
    P.stepCore B C O c env resets ext R = P.stepWithCore B C O c env resets ext R
      (B.val C O (cast (C.flat.state_eq_leaves O) (cast (C.state_eq O) R)) env resets) := rfl

/-- Under any solution of its equations, the printed module's tick from
the state it reads is the one with every name read as its node's value
(`Plan.stepCore`), hence the netlist's (`Plan.stepCore_eq`). -/
theorem stepWithCore_eq (hwf : B.builder.Wf) {D : Design} (C : Compiled D) (O : Oracle) (c : String)
    (env : TickEnv D.iface) (resets ext : String → Bool) (R : D.State O) {wire : Nat → Nat}
    (hsol : (plan B).Solution B C O (cast (C.flat.state_eq_leaves O) (cast (C.state_eq O) R)) env
      resets wire) :
    (plan B).stepWithCore B C O c env resets ext R wire =
      (plan B).stepCore B C O c env resets ext R := by
  rw [Plan.stepCore_eq hwf]
  simp only [Plan.stepWithCore, Built.stepCore, plan_leaves]
  congr 2
  funext j
  rw [List.getD_eq_getElem?_getD, List.getD_eq_getElem?_getD, List.getElem?_map]
  have h := Plan.eval_unfold_solution hwf hsol
  cases B.leaves[j.val]? with
  | none => exact Plan.stepLeaf_ofRoot h _ _ _ _ _ _ .childless _
  | some root => exact Plan.stepLeaf_ofRoot h _ _ _ _ _ _ root _

/-- Under any solution of its equations, what the environment sees of
the printed module's tick from the state it reads is
`Plan.outputsCore`. -/
theorem outputsWithCore_eq (hwf : B.builder.Wf) {D : Design} (C : Compiled D) (O : Oracle)
    (c : String) (env : TickEnv D.iface) (resets : String → Bool) (R : D.State O)
    {wire : Nat → Nat}
    (hsol : (plan B).Solution B C O (cast (C.flat.state_eq_leaves O) (cast (C.state_eq O) R)) env
      resets wire) :
    (plan B).outputsWithCore B C O c env resets R wire =
      (plan B).outputsCore B C O c env resets R := by
  rw [Plan.outputsCore_eq hwf]
  simp only [Plan.outputsWithCore, Built.outputsCore, plan_values, plan_actions, List.getElem?_map]
  congr 1
  · funext m
    split
    · cases B.values[m.val]? with
      | none => rfl
      | some v =>
        cases v <;> simp only [Option.map_some, Option.map_none, Option.join_some,
          Plan.eval_unfold_solution hwf hsol]
    · rfl
  · funext m
    split
    · cases B.actions[m.val]? with
      | none => rfl
      | some v =>
        cases v <;> simp only [Option.map_some, Option.map_none, Option.join_some,
          Plan.eval_unfold_solution hwf hsol]
    · rfl

/-- Under any solution of its equations, the rules the printed module
fires from the state it reads are `Plan.firedCore`'s. -/
theorem firedWithCore_eq (hwf : B.builder.Wf) {D : Design} (C : Compiled D) (O : Oracle) (c : String)
    (env : TickEnv D.iface) (resets : String → Bool) (R : D.State O) {wire : Nat → Nat}
    (hsol : (plan B).Solution B C O (cast (C.flat.state_eq_leaves O) (cast (C.state_eq O) R)) env
      resets wire) :
    (plan B).firedWithCore B C O c env resets R wire = (plan B).firedCore B C O c env resets R := by
  rw [Plan.firedCore_eq hwf]
  simp only [Plan.firedWithCore, Built.firedCore, Built.clockRoots, plan_fires, Plan.find?_zip,
    Option.map_map, Function.comp_def, List.map_map, Plan.eval_unfold_solution hwf hsol]

end Plan

end Tuna.Verilog
