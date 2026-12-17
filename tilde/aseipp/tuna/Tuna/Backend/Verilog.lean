-- SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
-- SPDX-License-Identifier: Apache-2.0

module

public import Std.Data.HashMap
public import Std.Data.HashSet
public import Tuna.Circuit.Compile
public import Tuna.Externs

/-!
# A SystemVerilog emitter

The compiled circuits of a flat design (`Design.compileWith`, by default
under the static certificate, as `Design.compile`) printed as one
SystemVerilog module, a thin layer like Kôika's own (§6.5) that is not
verified:

1. The typed circuits of every clock are hash-consed into one untyped
   netlist (`Node`, `Builder`): a node is a gate, a constant, a leaf read
   or an input, with its width and its operands' positions, and a
   structurally equal node is never added twice, so the copies that the
   tree representation of circuits makes are shared again. A clock's
   circuits are converted stage by stage (`addIn`), as the roots (the
   leaves' next states, the outputs) reach them: a `prev*` wire of a stage
   is the node of the wire of the previous stage's log, so the netlist
   has one node per named log wire, as the compiler's stages do. Within a
   stage, a circuit is looked up among those converted before
   (`withSeen`, by a hash of its top levels, comparing pointers first at
   every level) so that a subcircuit the compiler shares in memory is
   converted once, and the conversion takes time linear in the size of
   the circuits as they are in memory, not as trees. A few peephole rules
   apply as nodes are added: constant folding (with the IR's own
   operators), multiplexers with equal branches, Boolean multiplexers as
   gates, Kôika's §6.4 rules for a multiplexer in a branch of another
   (which the compiler cannot apply across stages, reading the previous
   log by name), and likewise `Mux(c, d, 0) | Mux(c', d, 0) → Mux(c ∨ c',
   d, 0)` for two writes of the same data in the scheduler's one-hot
   merge, slices of a concatenation (a memory's write port), shifts
   by zero and by constants of the width or more, absorption; a value of
   width 0 is the constant `0` of width 0, and is never printed.
2. Every node reachable from the outputs is printed: leaves and constants
   inline, other nodes inline if used once and as named wires otherwise.
   Each rule's `fire` is a wire of its own, `<rule>_fired`, whatever it
   is (a constant `1'b1` for a rule that always fires), which nothing in
   the module needs to read: a reader and a testbench (`Tuna.Testbench`)
   see which rules a cycle fires.

The module has a port per clock and per reset, `<m>_arg`, `<m>_ret` and
`<m>_ok` per value method, `<m>_en`, `<m>_arg` and `<m>_ok` per action
method (`<m>_ok`: whether a call succeeds, if made), leaving out ports of
width 0. Registers are `logic` with their initial value and update in an
`always_ff` per clock and reset (an asynchronous reset is in the
sensitivity list); a memory is an unpacked array initialized in its
declaration (every entry) or in an `initial` block (one value, or the most
common value and the entries that differ, `Mem.Image.layout`), with its two
write ports in an `always` of its clock (port 1 last, so it wins; not an
`always_ff`, since the `initial` block writes it too) and its reads
combinational; an extern is an instance of a module named after it, with
ports `<m>_arg`/`<m>_ret` per value call (numbered `_0`, `_1`… when one
method is called with several arguments), `<m>_rdy_arg`/`<m>_rdy` per
query of whether an action call would be accepted, `<m>_en`/`<m>_arg`
per action method, and per clock of its methods `clk`, connected to the
design's port of the clock, `rst`, the OR of the design's synchronous
resets on that clock, and `arst`, the OR of its asynchronous ones (`1'b0`
if none), numbered `clk_0`, `rst_0`, `arst_0`, `clk_1`, … by the clock's
position among the instance's clocks when it has several: the resets that
reach it (a tick of the reset's clock presents it, `Module.commitExtern`,
and an asynchronous one also reaches it at once, `Design.asyncReset`; the
resets of other clocks never do), on ports named by what they carry and
not after the design's names, so that two instances of one extern on two
clocks are instances of one module (`resetDomains`). The emitter knows a port by
what it carries (`ExtPort`), which names it: an instance two of whose
ports would have one name, such as the arguments of a value method
`x_rdy` and of the readiness of an action method `x`, does not compile.
A childless node, such as the token of a flattened design's former
sub-module, has no state and no ports, and is not printed.

**The library's externs.** An instance of a library extern (its name the
library's and its interface the library's on its clock, `Externs.findIn`,
as `tuna cpp` binds providers) is an instance of the library's module of
that name (`Extern.verilog`, `sv/tuna_externs.sv`), whose ports are fixed
(`libraryPorts`): `clk`, connected to the design's port of the instance's
clock, `rst` and `arst`, connected to the OR of the design's synchronous
and of its asynchronous resets on that clock (`1'b0` if there is none),
the resets that reach the instance in the semantics (`Module.reset`,
`Module.externResets`), and per method the ports above without
numbers, every one connected: an input the design does not drive gets
`1'b0` (an enable) or `'0` (an argument), an output it does not read is
left unconnected. Since a module has one argument port per method, a
design that calls a value method of such an instance, or asks the
readiness of one of its action methods, with more than one argument does
not compile (`emit` says why). With `withModules` (`tuna verilog
--externs`), the modules the design instantiates follow its own, so that
the text elaborates by itself.
-/

@[expose] public section

namespace Tuna.Verilog

open Std (HashMap HashSet)

/-! ## Netlists -/

/-- A gate, without its widths: the IR's operator, with the parameters its
widths do not give (a slice's start, a repetition's count), or a
multiplexer. -/
inductive Op where
  | not | zext | sext | slice (lo : Nat) | «repeat» (k : Nat)
  | and | or | xor | add | sub | mul | shl | lshr | ashr | concat
  | eq | ult | ule | slt | sle | sel
  | mux
  deriving BEq, Hashable, Repr, Inhabited

/-- The gate of a unary operator. -/
def Op.ofUnop {σ τ : Ty} : Unop σ τ → Op
  | .not => .not
  | .zext _ => .zext
  | .sext _ => .sext
  | .slice lo _ => .slice lo
  | .repeat k => .repeat k

/-- The gate of a binary operator. -/
def Op.ofBinop {σ₁ σ₂ τ : Ty} : Binop σ₁ σ₂ τ → Op
  | .and => .and | .or => .or | .xor => .xor | .add => .add | .sub => .sub | .mul => .mul
  | .shl => .shl | .lshr => .lshr | .ashr => .ashr | .concat => .concat | .eq => .eq
  | .ult => .ult | .ule => .ule | .slt => .slt | .sle => .sle | .sel => .sel

/-- A node of the netlist: a constant `v` of width `w`, a gate on earlier
nodes, or something a circuit reads. Leaves (`reg`, `mem`, `ext…`) are
named by their position in the scope, methods by position in their
interface. -/
inductive Node where
  | const (w v : Nat)
  | gate (op : Op) (w : Nat) (args : List Nat)
  | reg (j w : Nat)
  | memRead (j w addr : Nat)
  | extValue (j m w arg : Nat)
  | extReady (j m arg : Nat)
  | inputArg (m w : Nat)
  | inputEn (m : Nat)
  | inputActArg (m w : Nat)
  | inputReset (rs : String)
  deriving BEq, Hashable, Repr, Inhabited

/-- The width of a node's value. -/
def Node.width : Node → Nat
  | const w _ | gate _ w _ | reg _ w | memRead _ w _ | extValue _ _ w _ | inputArg _ w
  | inputActArg _ w => w
  | extReady _ _ _ | inputEn _ | inputReset _ => 1

/-- The operands of a node. -/
def Node.args : Node → List Nat
  | gate _ _ args => args
  | memRead _ _ a | extValue _ _ _ a | extReady _ _ a => [a]
  | _ => []

/-- Whether a node prints as an expression that needs no parentheses as
an operand: a part-select, a concatenation, a complement, a memory
read. -/
def Node.atomic : Node → Bool
  | gate .not _ _ | gate .zext _ _ | gate .sext _ _ | gate (.slice _) _ _ | gate (.repeat _) _ _
  | gate .concat _ _ | gate .sel _ _ | memRead .. => true
  | _ => false

/-- A netlist under construction: its nodes, each after its operands, and
the position of each, so that a node is added once. -/
structure Builder where
  nodes : Array Node := #[]
  index : HashMap Node Nat := {}

namespace Builder

/-- The node at position `i`. -/
def get (b : Builder) (i : Nat) : Node := b.nodes[i]?.getD (.const 0 0)

/-- The width of the node at position `i`. -/
def width (b : Builder) (i : Nat) : Nat := (b.get i).width

/-- The value of the node at position `i`, if it is a constant. -/
def const? (b : Builder) (i : Nat) : Option Nat :=
  match b.get i with
  | .const _ v => some v
  | _ => none

end Builder

/-- The value of a gate on constants, by the IR's own operators
(`Unop.eval`, `Binop.eval`), as `Circuit.eval` and the C++ emitter compute
it: `w` is the result's width, `args` the operands' widths and values.
None for a multiplexer, and for widths that are not those of the
operator's type, which a gate of a typed circuit always has. -/
def fold (op : Op) (w : Nat) (args : List (Nat × Nat)) : Option Nat :=
  let out {τ : Ty} (v : τ.denote) : Option Nat := if τ.width = w then some v.toNat else none
  let un {τ : Ty} (n a : Nat) (f : Unop (.bits n) τ) : Option Nat := out (f.eval (.ofNat n a))
  let bin {τ : Ty} (n a m b : Nat) (f : Binop (.bits n) (.bits m) τ) : Option Nat :=
    out (f.eval (.ofNat n a) (.ofNat m b))
  -- An operator whose operands have one width.
  let same {τ : Ty} (n a m b : Nat) (f : Binop (.bits n) (.bits n) τ) : Option Nat :=
    if m = n then out (f.eval (.ofNat n a) (.ofNat n b)) else none
  match op, args with
  | .not, [(n, a)] => un n a .not
  | .zext, [(n, a)] => un n a (.zext w)
  | .sext, [(n, a)] => un n a (.sext w)
  | .slice lo, [(n, a)] => un n a (.slice lo w)
  | .repeat k, [(n, a)] => un n a (.repeat k)
  | .and, [(n, a), (m, b)] => same n a m b .and
  | .or, [(n, a), (m, b)] => same n a m b .or
  | .xor, [(n, a), (m, b)] => same n a m b .xor
  | .add, [(n, a), (m, b)] => same n a m b .add
  | .sub, [(n, a), (m, b)] => same n a m b .sub
  | .mul, [(n, a), (m, b)] => same n a m b .mul
  | .shl, [(n, a), (m, b)] => bin n a m b .shl
  | .lshr, [(n, a), (m, b)] => bin n a m b .lshr
  | .ashr, [(n, a), (m, b)] => bin n a m b .ashr
  | .concat, [(n, a), (m, b)] => bin n a m b .concat
  | .eq, [(n, a), (m, b)] => same n a m b .eq
  | .ult, [(n, a), (m, b)] => same n a m b .ult
  | .ule, [(n, a), (m, b)] => same n a m b .ule
  | .slt, [(n, a), (m, b)] => same n a m b .slt
  | .sle, [(n, a), (m, b)] => same n a m b .sle
  | .sel, [(n, a), (m, b)] => bin n a m b .sel
  | _, _ => none

/-- Adds a node as it is, unless it is there already; its position. -/
def insert (n : Node) : StateM Builder Nat := do
  let b ← get
  match b.index[n]? with
  | some i => return i
  | none =>
    -- Nothing reads `b` after the update, so that the netlist is updated
    -- in place rather than copied.
    let i := b.nodes.size
    set { b with nodes := b.nodes.push n, index := b.index.insert n i }
    return i

/-- All ones at width `w`. -/
def ones (w : Nat) : Nat := 2 ^ w - 1

/-- Adds a node, simplified (see the module's documentation); its
position. `fuel` bounds the simplification of the nodes a rule builds. -/
def simplify : Nat → Node → StateM Builder Nat
  | 0, n => insert n
  | fuel + 1, n => do
    let b ← get
    if n.width = 0 then return ← insert (.const 0 0)
    match n with
    | .const w v => insert (.const w (v % 2 ^ w))
    | .gate .mux w [c, t, e] =>
      if t == e then return t
      match b.const? c with
      | some v => return if v % 2 = 1 then t else e
      | none => pure ()
      -- A Boolean choice with a constant branch is a gate.
      if w = 1 then
        match b.const? t, b.const? e with
        | some 1, some 0 => return c
        | some 0, some 1 => return ← simplify fuel (.gate .not 1 [c])
        | some 1, _ => return ← simplify fuel (.gate .or 1 [c, e])
        | _, some 0 => return ← simplify fuel (.gate .and 1 [c, t])
        | some 0, _ => do
          let nc ← simplify fuel (.gate .not 1 [c])
          return ← simplify fuel (.gate .and 1 [nc, e])
        | _, some 1 => do
          let nc ← simplify fuel (.gate .not 1 [c])
          return ← simplify fuel (.gate .or 1 [nc, t])
        | _, _ => pure ()
        -- A branch that is the condition: `Mux(c, c, e) → c ∨ e`,
        -- `Mux(c, t, c) → c ∧ t`.
        if t == c then return ← simplify fuel (.gate .or 1 [c, e])
        if e == c then return ← simplify fuel (.gate .and 1 [c, t])
        -- `Mux(c, e ∨ x, e) → e ∨ (c ∧ x)`.
        if let .gate .or _ [p, q] := b.get t then
          if p == e || q == e then
            let cx ← simplify fuel (.gate .and 1 [c, if p == e then q else p])
            return ← simplify fuel (.gate .or 1 [e, cx])
      -- Kôika's §6.4 rules for a choice in a branch, as `Circuit.muxStep`
      -- applies them to circuits: the compiler cannot apply them across
      -- the items of a schedule, whose logs it reads by name.
      if let .gate .mux _ [c', x₁, x₂] := b.get t then
        -- `Mux(c, Mux(c, x₁, x₂), e) → Mux(c, x₁, e)`
        if c' == c then return ← simplify fuel (.gate .mux w [c, x₁, e])
        -- `Mux(c, Mux(c', x₁, e), e) → Mux(c ∧ c', x₁, e)`
        if x₂ == e then
          let cc ← simplify fuel (.gate .and 1 [c, c'])
          return ← simplify fuel (.gate .mux w [cc, x₁, e])
        -- `Mux(c, Mux(c', e, x₂), e) → Mux(c ∧ ¬c', x₂, e)`
        if x₁ == e then
          let nc ← simplify fuel (.gate .not 1 [c'])
          let cc ← simplify fuel (.gate .and 1 [c, nc])
          return ← simplify fuel (.gate .mux w [cc, x₂, e])
      if let .gate .mux _ [c', y₁, y₂] := b.get e then
        -- `Mux(c, t, Mux(c, y₁, y₂)) → Mux(c, t, y₂)`
        if c' == c then return ← simplify fuel (.gate .mux w [c, t, y₂])
        -- `Mux(c, t, Mux(c', t, y₂)) → Mux(c ∨ c', t, y₂)`
        if y₁ == t then
          let cc ← simplify fuel (.gate .or 1 [c, c'])
          return ← simplify fuel (.gate .mux w [cc, t, y₂])
        -- `Mux(c, t, Mux(c', y₁, t)) → Mux(c ∨ ¬c', t, y₁)`
        if y₂ == t then
          let nc ← simplify fuel (.gate .not 1 [c'])
          let cc ← simplify fuel (.gate .or 1 [c, nc])
          return ← simplify fuel (.gate .mux w [cc, t, y₁])
      insert n
    | .gate op w args =>
      let consts := args.filterMap fun a => (b.const? a).map fun v => (b.width a, v)
      if consts.length = args.length then
        match fold op w consts with
        | some v => return ← insert (.const w v)
        | none => pure ()
      match op, args with
      | .not, [a] =>
        if let .gate .not _ [x] := b.get a then return x
      | .and, [x, y] =>
        if x == y then return x
        for (k, other) in [(x, y), (y, x)] do
          if b.const? k == some 0 then return ← insert (.const w 0)
          if b.const? k == some (ones w) then return other
          if b.get k == .gate .not w [other] then return ← insert (.const w 0)
          -- `(a & b) & b` is `a & b`.
          if let .gate .and _ [p, q] := b.get k then
            if p == other || q == other then return k
          -- Absorption: `(a | b) & b` is `b`.
          if let .gate .or _ [p, q] := b.get k then
            if p == other || q == other then return other
      | .or, [x, y] =>
        if x == y then return x
        for (k, other) in [(x, y), (y, x)] do
          if b.const? k == some 0 then return other
          if b.const? k == some (ones w) then return ← insert (.const w (ones w))
          if b.get k == .gate .not w [other] then return ← insert (.const w (ones w))
          if let .gate .or _ [p, q] := b.get k then
            if p == other || q == other then return k
          -- Absorption: `(a & b) | b` is `b`.
          if let .gate .and _ [p, q] := b.get k then
            if p == other || q == other then return other
        -- Two writes of the same data in the scheduler's one-hot merge
        -- (`HwLog.mergeGated`), which the compiler cannot see as such
        -- across the items of a schedule: `Mux(c, d, 0) | Mux(c', d, 0) →
        -- Mux(c ∨ c', d, 0)`.
        if let .gate .mux _ [c, t, e] := b.get x then
          if let .gate .mux _ [c', t', e'] := b.get y then
            if t == t' && b.const? e == some 0 && b.const? e' == some 0 then
              let cc ← simplify fuel (.gate .or 1 [c, c'])
              return ← simplify fuel (.gate .mux w [cc, t, e])
      | .xor, [x, y] =>
        for (k, other) in [(x, y), (y, x)] do
          if b.const? k == some 0 then return other
      | .zext, [a] => if b.width a = w then return a
      | .slice lo, [a] =>
        if lo = 0 ∧ b.width a = w then return a
        if lo ≥ b.width a then return ← insert (.const w 0)
      | .shl, [a, k] | .lshr, [a, k] | .ashr, [a, k] =>
        if b.const? k = some 0 then return a
        -- A constant amount of the width or more, which SystemVerilog
        -- computes as the IR does but slang warns of: 0, or copies of the
        -- sign bit.
        if let some v := b.const? k then
          if w ≤ v then
            match op with
            | .ashr =>
              let s ← simplify fuel (.gate (.slice (w - 1)) 1 [a])
              return ← simplify fuel (.gate .sext w [s])
            | _ => return ← insert (.const w 0)
      | .concat, [x, y] =>
        if b.width x = 0 then return y
        if b.width y = 0 then return x
      | _, _ => pure ()
      -- The halves of a concatenation: a memory write's address and data.
      match op, args with
      | .slice _, [a] | .zext, [a] =>
        match b.get a with
        | .gate .concat _ [x, y] =>
          let lo := match op with
            | .slice lo => lo
            | _ => 0
          if lo = b.width y ∧ w = b.width x then return x
          if lo = 0 ∧ w = b.width y then return y
        | _ => pure ()
      | _, _ => pure ()
      -- A unary gate on a choice of two constants is a choice of two
      -- constants.
      match args with
      | [a] =>
        match b.get a with
        | .gate .mux _ [c, t, e] =>
          match b.const? t, b.const? e with
          | some vt, some ve =>
            match fold op w [(b.width t, vt)], fold op w [(b.width e, ve)] with
            | some ft, some fe =>
              let t' ← insert (.const w ft)
              let e' ← insert (.const w fe)
              return ← simplify fuel (.gate .mux w [c, t', e'])
            | _, _ => pure ()
          | _, _ => pure ()
        | _ => pure ()
      | _ => pure ()
      insert n
    | n => insert n

/-- Adds a node, simplified; its position. -/
def mkNode (n : Node) : StateM Builder Nat := simplify 4 n

section Convert

variable {S : Scope} {I : Interface}

/-- The state of the conversion of circuits to a netlist: the netlist, and
the circuits converted so far with their nodes, by the context they were
converted in (a stage of a clock: what their `prev*` wires read) and a
hash of their top five levels (`Circuit.shape`). A circuit is a tree whose
subcircuits the compiler shares in memory, and looking a circuit up here
before converting it compares pointers first, at every level
(`Circuit.decEq`), so a shared subcircuit is converted once however many
paths lead to it, and found again at once. Telling two circuits of one
hash apart takes a walk down to where they differ, within one stage. -/
abbrev Conv (S : Scope) (I : Interface) : Type :=
  Builder × HashMap (Nat × UInt64) (List ((τ : Ty) × Circuit S I τ × Nat))

/-- `mkNode` in the conversion. -/
def node (n : Node) : StateM (Conv S I) Nat :=
  modifyGet fun (b, seen) => match (mkNode n).run b with
    | (i, b) => (i, (b, seen))

/-- The node of a circuit converted before, if any. -/
def findSeen {τ : Ty} (seen : HashMap (Nat × UInt64) (List ((τ : Ty) × Circuit S I τ × Nat)))
    (key : Nat × UInt64) (c : Circuit S I τ) : Option Nat :=
  (seen.getD key []).findSome? fun ⟨τ', c', i⟩ =>
    if h : τ' = τ then (if h ▸ c' = c then some i else none) else none

/-- `build`'s node for `c` in the context `ctx`, unless `c` was converted
in it before. -/
def withSeen {τ : Ty} (ctx : Nat) (c : Circuit S I τ) (build : StateM (Conv S I) Nat) :
    StateM (Conv S I) Nat := do
  let key := (ctx, Circuit.shape 5 c)
  match findSeen (← get).2 key c with
  | some i => return i
  | none =>
    let i ← build
    modify fun (b, seen) => (b, seen.insert key (⟨τ, c, i⟩ :: seen.getD key []))
    return i

variable (leaves : (j : Fin S.length) → Leaf S[j].2)

/-- Adds a circuit to the netlist, in the context `ctx`, reading each of
its `prev*` wires as `prev` converts it; the position of its node. A
register's read ignores its argument (unit), a register's or memory's
`leafReady` is `1`. The compiler reads nothing of a childless node, whose
`Leaf.value` is `0`. -/
def addCircuitWith (ctx : Nat) (prev : {τ : Ty} → Circuit S I τ → StateM (Conv S I) Nat) :
    {τ : Ty} → Circuit S I τ → StateM (Conv S I) Nat
  | τ, c =>
    withSeen ctx c <|
      match τ, c with
      | τ, .const v => node (.const τ.width v.toNat)
      | τ, .unop op a => do
        let a ← addCircuitWith ctx prev a
        node (.gate (Op.ofUnop op) τ.width [a])
      | τ, .binop op a b => do
        let a ← addCircuitWith ctx prev a
        let b ← addCircuitWith ctx prev b
        node (.gate (Op.ofBinop op) τ.width [a, b])
      | τ, .mux x t e => do
        let x ← addCircuitWith ctx prev x
        let t ← addCircuitWith ctx prev t
        let e ← addCircuitWith ctx prev e
        node (.gate .mux τ.width [x, t, e])
      | _, .leafValue j m arg => do
        let w := S[j].2.values[m].ret.width
        match (leaves j).kind with
        | .reg _ => node (.reg j w)
        | .mem _ => node (.memRead j w (← addCircuitWith ctx prev arg))
        | .extern _ _ _ => node (.extValue j m w (← addCircuitWith ctx prev arg))
        | .childless => node (.const w 0)
      | _, .leafReady j m arg => do
        match (leaves j).kind with
        | .extern _ _ _ => node (.extReady j m (← addCircuitWith ctx prev arg))
        | _ => node (.const 1 1)
      | _, .inputArg m => node (.inputArg m I.values[m].arg.width)
      | _, .inputEn m => node (.inputEn m)
      | _, .inputActArg m => node (.inputActArg m I.actions[m].arg.width)
      | _, .inputReset rs => node (.inputReset rs)
      | _, c@(.prevRd _ _) | _, c@(.prevWr _ _) | _, c@(.prevData _ _) => prev c

/-- The circuits of one clock as the emitter converts them: the logs of
its stages, in order, and the first of its contexts. The circuits of stage
`k` are converted in the context `base + k`, the leaves' next states in
`base + logs.size`, so that the contexts of two clocks are apart. -/
structure ClockConv (S : Scope) (I : Interface) where
  logs : Array (HwLog S I)
  base : Nat

/-- Adds a circuit of stage `k` of a clock (of its leaves' next states if
`k` is the number of stages) to the netlist; the position of its node. A
`prev*` wire of stage `k + 1` reads the log of stage `k`: it is the node of
the wire's circuit there, converted in stage `k`'s context as the
circuits that read it are met; one of stage `0` (which reads none) is
`0`. -/
def addIn (cv : ClockConv S I) : Nat → {τ : Ty} → Circuit S I τ → StateM (Conv S I) Nat
  | 0, _, c => addCircuitWith leaves cv.base (fun {τ} _ => node (.const τ.width 0)) c
  | k + 1, _, c =>
    match cv.logs[k]? with
    | none => addCircuitWith leaves (cv.base + k + 1) (fun {τ} _ => node (.const τ.width 0)) c
    | some log =>
      addCircuitWith leaves (cv.base + k + 1)
        (fun {τ} w =>
          match τ, w with
          | _, .prevRd j m => addIn cv k ((log j).rd m)
          | _, .prevWr j m => addIn cv k ((log j).wr m)
          | _, .prevData j m => addIn cv k ((log j).data m)
          | τ, _ => node (.const τ.width 0))
        c

/-- Adds a circuit of the leaves' next states of a clock. -/
def addNext (cv : ClockConv S I) {τ : Ty} (c : Circuit S I τ) : StateM (Conv S I) Nat :=
  addIn leaves cv cv.logs.size c

end Convert

/-! ## Names -/

/-- The reserved words of SystemVerilog, all 248 of IEEE 1800-2017, Annex B
(those of Verilog-2005 and SystemVerilog's own), which cannot be
identifiers; IEEE 1800-2023 reserves no others. -/
def keywords : List String :=
  ["accept_on", "alias", "always", "always_comb", "always_ff", "always_latch", "and", "assert",
   "assign", "assume", "automatic", "before", "begin", "bind", "bins", "binsof", "bit", "break",
   "buf", "bufif0", "bufif1", "byte", "case", "casex", "casez", "cell", "chandle", "checker",
   "class", "clocking", "cmos", "config", "const", "constraint", "context", "continue", "cover",
   "covergroup", "coverpoint", "cross", "deassign", "default", "defparam", "design", "disable",
   "dist", "do", "edge", "else", "end", "endcase", "endchecker", "endclass", "endclocking",
   "endconfig", "endfunction", "endgenerate", "endgroup", "endinterface", "endmodule",
   "endpackage", "endprimitive", "endprogram", "endproperty", "endsequence", "endspecify",
   "endtable", "endtask", "enum", "event", "eventually", "expect", "export", "extends", "extern",
   "final", "first_match", "for", "force", "foreach", "forever", "fork", "forkjoin", "function",
   "generate", "genvar", "global", "highz0", "highz1", "if", "iff", "ifnone", "ignore_bins",
   "illegal_bins", "implements", "implies", "import", "incdir", "include", "initial", "inout",
   "input", "inside", "instance", "int", "integer", "interconnect", "interface", "intersect",
   "join", "join_any", "join_none", "large", "let", "liblist", "library", "local", "localparam",
   "logic", "longint", "macromodule", "matches", "medium", "modport", "module", "nand", "negedge",
   "nettype", "new", "nexttime", "nmos", "nor", "noshowcancelled", "not", "notif0", "notif1",
   "null", "or", "output", "package", "packed", "parameter", "pmos", "posedge", "primitive",
   "priority", "program", "property", "protected", "pull0", "pull1", "pulldown", "pullup",
   "pulsestyle_ondetect", "pulsestyle_onevent", "pure", "rand", "randc", "randcase",
   "randsequence", "rcmos", "real", "realtime", "ref", "reg", "reject_on", "release", "repeat",
   "restrict", "return", "rnmos", "rpmos", "rtran", "rtranif0", "rtranif1", "s_always",
   "s_eventually", "s_nexttime", "s_until", "s_until_with", "scalared", "sequence", "shortint",
   "shortreal", "showcancelled", "signed", "small", "soft", "solve", "specify", "specparam",
   "static", "string", "strong", "strong0", "strong1", "struct", "super", "supply0", "supply1",
   "sync_accept_on", "sync_reject_on", "table", "tagged", "task", "this", "throughout", "time",
   "timeprecision", "timeunit", "tran", "tranif0", "tranif1", "tri", "tri0", "tri1", "triand",
   "trior", "trireg", "type", "typedef", "union", "unique", "unique0", "unsigned", "until",
   "until_with", "untyped", "use", "uwire", "var", "vectored", "virtual", "void", "wait",
   "wait_order", "wand", "weak", "weak0", "weak1", "while", "wildcard", "wire", "with", "within",
   "wor", "xnor", "xor"]

/-- `keywords`, to look a name up in. -/
def keywordSet : HashSet String := HashSet.ofList keywords

/-- A name as a SystemVerilog identifier: other characters than letters,
digits and `_` become `_`, a leading digit gets a `_` before it, and a
reserved word a `_` after it. -/
def sanitize (s : String) : String :=
  let s := String.ofList (s.toList.map fun c => if c.isAlphanum || c == '_' then c else '_')
  let s := if s.isEmpty || (s.toList.head?.map Char.isDigit).getD false then "_" ++ s else s
  if keywordSet.contains s then s ++ "_" else s

/-- The names taken so far in the module. -/
abbrev Names := HashSet String

/-- `base` as an identifier (`sanitize`), with `_1`, `_2`, … after it if
it is taken (`freshName`); the name, now taken. -/
def fresh (base : String) : StateM Names String := do
  let taken ← get
  let name := freshName (sanitize base) taken.contains taken.size
  set (taken.insert name)
  return name

/-! ## Printing -/

/-- A constant: `8'h2a`, `1'b1`. -/
def literal (w v : Nat) : String :=
  if w = 1 then s!"1'b{v % 2}" else s!"{w}'h{(BitVec.ofNat w v).toHex}"

/-- `[w-1:0] ` for a width above 1. -/
def range (w : Nat) : String := if w ≤ 1 then "" else s!"[{w - 1}:0] "

/-- What the printer needs to know about the leaves and ports: the name
of each leaf (a register, a memory or an extern instance), of the port
for each input and reset, and of each extern's value and readiness
results. -/
structure Env where
  leafName : Nat → String
  inputArg : Nat → String
  inputEn : Nat → String
  inputActArg : Nat → String
  reset : String → String
  extResult : Nat → String

/-- Prints a netlist: which nodes are wires, their names, and how each
node reads. -/
structure Printer where
  /-- The netlist. -/
  b : Builder
  env : Env
  /-- The name of each node printed as a wire, or as an output. -/
  names : HashMap Nat String

namespace Printer

/-- The expression of a node, its operands read by `r`. -/
def exprWith (p : Printer) (r : Nat → String) (n : Node) : String :=
  let w := n.width
  -- Bits `hi` down to `lo` of `x`, of `n` bits: `x` itself if those are
  -- all its bits, so that a 1-bit wire, a scalar, is never indexed.
  let part (x : String) (n hi lo : Nat) : String :=
    if hi + 1 = n ∧ lo = 0 then x else if hi = lo then s!"{x}[{lo}]" else s!"{x}[{hi}:{lo}]"
  match n with
  | .gate op _ args =>
    match op, args with
    | .not, [a] => s!"~{r a}"
    | .zext, [a] =>
      let n := p.b.width a
      if w ≤ n then part (r a) n (w - 1) 0 else s!"\{{literal (w - n) 0}, {r a}}"
    | .sext, [a] =>
      let n := p.b.width a
      if w ≤ n then part (r a) n (w - 1) 0
      else if n = 1 then s!"\{{w}\{{r a}}}"
      else s!"\{\{{w - n}\{{r a}[{n - 1}]}}, {r a}}"
    | .slice lo, [a] =>
      let n := p.b.width a
      if lo + w ≤ n then part (r a) n (lo + w - 1) lo
      else s!"\{{literal (lo + w - n) 0}, {part (r a) n (n - 1) lo}}"
    | .repeat k, [a] => s!"\{{k}\{{r a}}}"
    | .and, [a, b] => s!"{r a} & {r b}"
    | .or, [a, b] => s!"{r a} | {r b}"
    | .xor, [a, b] => s!"{r a} ^ {r b}"
    | .add, [a, b] => s!"{r a} + {r b}"
    | .sub, [a, b] => s!"{r a} - {r b}"
    | .mul, [a, b] => s!"{r a} * {r b}"
    | .shl, [a, b] => s!"{r a} << {r b}"
    | .lshr, [a, b] => s!"{r a} >> {r b}"
    | .ashr, [a, b] => s!"$signed({r a}) >>> {r b}"
    | .concat, [a, b] => s!"\{{r a}, {r b}}"
    | .eq, [a, b] => s!"{r a} == {r b}"
    | .ult, [a, b] => s!"{r a} < {r b}"
    | .ule, [a, b] => s!"{r a} <= {r b}"
    | .slt, [a, b] => s!"$signed({r a}) < $signed({r b})"
    | .sle, [a, b] => s!"$signed({r a}) <= $signed({r b})"
    | .sel, [a, b] =>
      match p.b.const? b with
      | some k => if k < p.b.width a then part (r a) (p.b.width a) k k else "1'b0"
      | none => s!"1'({r a} >> {r b})"
    | .mux, [c, t, e] => s!"{r c} ? {r t} : {r e}"
    | _, _ => "/* malformed gate */"
  | .memRead j _ a =>
    if p.b.width a = 0 then s!"{p.env.leafName j}[0]" else s!"{p.env.leafName j}[{r a}]"
  | _ => "/* not an expression */"

/-- How node `i` reads where it is used: its name if it has one, a
constant or a leaf as itself, and any other node as its expression, in
parentheses. `fuel` bounds the depth of inlining, which the netlist's
order already bounds. -/
def ref (p : Printer) : Nat → Nat → String
  | 0, i => s!"/* node {i} */"
  | fuel + 1, i =>
    match p.names[i]? with
    | some n => n
    | none =>
      match p.b.get i with
      | .const w v => if w = 0 then "1'b0 /* 0 bits */" else literal w v
      | .reg j _ => p.env.leafName j
      | .inputArg m _ => p.env.inputArg m
      | .inputEn m => p.env.inputEn m
      | .inputActArg m _ => p.env.inputActArg m
      | .inputReset rs => p.env.reset rs
      | .extValue .. | .extReady .. => p.env.extResult i
      | n@(.memRead ..) | n@(.gate ..) =>
        if n.atomic then p.exprWith (p.ref fuel) n else "(" ++ p.exprWith (p.ref fuel) n ++ ")"

/-- The expression of a node, with `fuel` for its operands. -/
def expr (p : Printer) (fuel : Nat) (n : Node) : String := p.exprWith (p.ref fuel) n

end Printer

/-- Whether a gate reads its operand with a part-select, which needs a
name, not an expression. -/
def partSelects (b : Builder) : Node → Bool
  | .gate .zext w [a] => w < b.width a
  | .gate .sext _ _ | .gate (.slice _) _ _ => true
  | .gate .sel _ [_, k] => (b.const? k).isSome
  | _ => false

/-! ## The module -/

/-- What a register does at a tick of its clock: its name, width, initial
value, clock, reset, the node of its next value (without the reset) and
whether it changes at all. -/
structure RegPlan where
  name : String
  width : Nat
  init : Nat
  clock : String
  reset : Option String
  next : Nat
  changes : Bool

/-- A memory: its name, widths, initial contents (`Mem.image`; none for a
memory of 0-bit entries, which has no state), clock and write ports as
(enable, address, data) nodes. -/
structure MemPlan where
  name : String
  addr : Nat
  data : Nat
  init : Option Mem.Image
  clock : String
  ports : List (Nat × Nat × Nat)

/-- A port of an extern instance, by what it carries, which names it
(`ExtPort.name`): per clock of the instance's methods, the clock, `clk`,
and the resets that reach the instance on it, the OR of the synchronous
ones, `rst`, and of the asynchronous ones, `arst`, numbered by the clock's
position among the instance's clocks (`clk_0`, `rst_0`, `arst_0`, `clk_1`,
…) when it has several (a library extern's has one); per value method `m`
called, `m_arg` and `m_ret`; per action method `m` whose readiness is
asked, `m_rdy_arg` and `m_rdy`; per action method `m`, `m_en` and `m_arg`.
The ports of a method's call are numbered by `k` (`m_arg_0`, `m_ret_0`, …)
when the method is called with several arguments, and not otherwise
(`none`). The emitter tells ports apart by these tags, never by their
names, so that the result of a value method `x_rdy` is on `x_rdy_ret`
and not taken for the readiness of an action method `x`; the library's
module and its instances name their ports by this one function, and two
ports of one name (the arguments of those two) are an error. No port is
named after the design's clocks or resets, so that two instances of one
extern on different clocks (`resetDomains`' `accum`) are instances of one
module. -/
inductive ExtPort where
  | clk (k : Option Nat)
  | rst (k : Option Nat)
  | arst (k : Option Nat)
  | valueArg (m : String) (k : Option Nat)
  | valueRet (m : String) (k : Option Nat)
  | readyArg (m : String) (k : Option Nat)
  | ready (m : String) (k : Option Nat)
  | en (m : String)
  | actionArg (m : String)
  deriving BEq, Hashable, Repr, Inhabited

/-- The name of a port: `clk`, `rst`, `arst`, `m_arg`, `m_ret`,
`m_rdy_arg`, `m_rdy`, numbered `_k` if `k` is given; `m_en` and `m_arg`.
Names are sanitized as the emitter's are. -/
def ExtPort.name : ExtPort → String
  | .clk k => numbered "clk" k
  | .rst k => numbered "rst" k
  | .arst k => numbered "arst" k
  | .valueArg m k => numbered (m ++ "_arg") k
  | .valueRet m k => numbered (m ++ "_ret") k
  | .readyArg m k => numbered (m ++ "_rdy_arg") k
  | .ready m k => numbered (m ++ "_rdy") k
  | .en m => sanitize (m ++ "_en")
  | .actionArg m => sanitize (m ++ "_arg")
where
  /-- `s`, then `_k` if `k` is given, sanitized. -/
  numbered (s : String) : Option Nat → String
    | none => sanitize s
    | some k => sanitize s!"{s}_{k}"

/-- What a port carries, as an error message says it. -/
def ExtPort.what : ExtPort → String
  | .clk k => "the clock" ++ ofClock k
  | .rst k => "the synchronous reset" ++ ofClock k
  | .arst k => "the asynchronous reset" ++ ofClock k
  | .valueArg m _ => s!"the argument of value method {m}"
  | .valueRet m _ => s!"the result of value method {m}"
  | .readyArg m _ => s!"the argument of the readiness of action method {m}"
  | .ready m _ => s!"the readiness of action method {m}"
  | .en m => s!"the enable of action method {m}"
  | .actionArg m => s!"the argument of action method {m}"
where
  /-- Which clock of the instance, if it has several. -/
  ofClock : Option Nat → String
    | none => ""
    | some k => s!" of its clock {k}"

/-- A port of the module of a library extern: what it carries (which
names it), whether it is an input, its width, and what an instance
connects to it when the design does not use it (`1'b0` to an enable,
`'0` to an argument, nothing to an output). -/
structure ModulePort where
  port : ExtPort
  input : Bool
  width : Nat
  idle : String
  deriving BEq, Repr, Inhabited

/-- The port's name (`ExtPort.name`). -/
def ModulePort.name (p : ModulePort) : String := p.port.name

/-- The ports of the module of a library extern at interface `I`, which the
emitter connects for an instance and `sv/tuna_externs.sv` declares, in
this order: `clk`, `rst` (synchronous) and `arst` (asynchronous), the
instance's clock and resets; per value method `m`, `m_arg` (unless `m`
takes unit) and `m_ret` (unless it returns unit); per action method `m`,
`m_rdy_arg` (unless it takes unit), `m_rdy`, `m_en` and `m_arg` (unless it
takes unit), none of them numbered. -/
def libraryPorts (I : Interface) : List ModulePort :=
  let input (p : ExtPort) (w : Nat) (idle : String) : List ModulePort :=
    if w = 0 then [] else [⟨p, true, w, idle⟩]
  let output (p : ExtPort) (w : Nat) : List ModulePort :=
    if w = 0 then [] else [⟨p, false, w, ""⟩]
  [⟨.clk none, true, 1, "1'b0"⟩, ⟨.rst none, true, 1, "1'b0"⟩, ⟨.arst none, true, 1, "1'b0"⟩] ++
    I.values.flatMap (fun s => input (.valueArg s.name none) s.arg.width "'0" ++
      output (.valueRet s.name none) s.ret.width) ++
    I.actions.flatMap fun s =>
      input (.readyArg s.name none) s.arg.width "'0" ++ output (.ready s.name none) 1 ++
        input (.en s.name) 1 "1'b0" ++ input (.actionArg s.name) s.arg.width "'0"

/-- The library's module of an instance of a library extern: the
extern's name, the port of the clock the instance is on (`Externs.findIn`),
the module's ports (`libraryPorts`), the parameters the instance sets
(`Extern.verilogParams`), and the image of its memory, if it keeps one that
an image initializes and has an image (`Extern.imageWidths`): the width of
its addresses and words and the entries, which `tuna images` writes to a
`$readmemh` file
(`imageFile`) that the module's `INIT_FILE` names. -/
structure LibraryModule where
  name : String
  clock : String
  ports : List ModulePort
  params : List (String × Nat) := []
  image : Option (Nat × Nat × List (Nat × Nat)) := none
  /-- Whether every action method accepts every call (`Extern.alwaysReady`):
  then the readiness the design asks of it is `1'b1`, whatever the
  argument, and not a port. -/
  alwaysReady : Bool := false

/-- The `$readmemh` file of the image of the library instance `inst` of
the module `design`, which `tuna images` writes and the instance's
`INIT_FILE` names: `design_inst.hex`, both names as the SystemVerilog
writes them, so that every instance's file is its own. -/
def imageFile (design inst : String) : String := s!"{design}_{inst}.hex"

/-- An extern instance: its name, the extern's name and its module's,
the clocks of its methods, the design's resets on those clocks (in
declaration order, each with whether it is asynchronous and its clock),
all as the design's port names, the nodes of its action ports (the
method's name, enable, argument and argument width), and if it is an
instance of a library extern, the library's module. -/
structure ExternPlan where
  inst : String
  ext : String
  module : String
  clocks : List String
  resets : List (String × Bool × String)
  actions : List (String × Nat × Nat × Nat)
  library : Option LibraryModule := none

/-- The plans of a design's leaves. A childless node has nothing to
print. -/
inductive LeafPlan where
  | reg (p : RegPlan)
  | mem (p : MemPlan)
  | extern (p : ExternPlan)
  | childless

section Plan

variable {S : Scope} {I : Interface} (leaves : (j : Fin S.length) → Leaf S[j].2)

/-- The plan of leaf `j`, `l`, called `name`, given its next-state circuits
on each clock of the design (`none` for another clock) with how to convert
them (`addNext` of the clock), the design's reset declarations `rdecls`,
the port names of clocks and resets, and the library of externs `lib`. -/
def planLeaf (j : Nat) (name : String) (clockName : String → String)
    (rdecls : List ResetDecl) (resetName : String → String) (lib : List Externs.Extern) :
    {J : Interface} → (l : Leaf J) →
      (String → Option (l.Next S I × ({τ : Ty} → Circuit S I τ → StateM (Conv S I) Nat))) →
      StateM (Conv S I) LeafPlan
  | _, .reg r, nextOf =>
    match nextOf r.clock with
    | none => do
      -- On a clock the design does not declare: it never changes.
      return .reg ⟨name, r.ty.width, r.init.toNat, clockName r.clock, none,
        ← node (.reg j r.ty.width), false⟩
    | some (next, add) => do
      -- The reset is the `always_ff`'s; the next value is what is left.
      let (reset, next) := match r.reset, next.asMux? with
        | some rs, some (c, t, e) =>
          if c.asReset? = some rs ∧ t.isConst? = some r.init then (some rs, e) else (none, next)
        | _, _ => (none, next)
      let n ← add next
      let b := (← get).1
      let changes := match b.get n with
        | .reg k _ => k != j
        | _ => true
      return .reg ⟨name, r.ty.width, r.init.toNat, clockName r.clock, reset, n, changes⟩
  | _, .mem m, nextOf => do
    let port (add : {τ : Ty} → Circuit S I τ → StateM (Conv S I) Nat) (p : WritePort S I m) :
        StateM (Conv S I) (Nat × Nat × Nat) := do
      return (← add p.en, ← add p.addr, ← add p.data)
    -- On a clock the design does not declare, it is never written.
    let ports ← match nextOf m.clock with
      | some ((p0, p1), add) => do pure [← port add p0, ← port add p1]
      | none => pure []
    let init := if m.data = 0 then none else some m.image
    return .mem ⟨name, m.addr, m.data, init, clockName m.clock, ports⟩
  | _, .extern e J args, nextOf => do
    let actions ← (List.finRange J.actions.length).mapM fun k => do
      match nextOf J.actions[k].clock with
      | some (next, add) =>
        return (J.actions[k].name, ← add (next.ports k).en, ← add (next.ports k).arg,
          J.actions[k].arg.width)
      | none => return (J.actions[k].name, ← node (.const 1 0), ← node (.const 0 0), 0)
    -- The resets that reach the extern: those declared on the clocks of
    -- its methods (`Module.reset`, `Module.externResets`).
    let resets := (J.reachingResets rdecls).map fun d =>
      (resetName d.name, d.kind == .async, clockName d.clock)
    let library : Option LibraryModule := (Externs.findIn lib e J).map fun (x, p, clk) =>
      { name := x.name, clock := clockName clk,
        ports := libraryPorts (x.iface (x.moduleParams p) clk), params := x.verilogParams p,
        alwaysReady := x.alwaysReady,
        image := (x.imageWidths p).bind fun (a, d) =>
          match args.lookup "image" with
          | some (.image es) => some (a, d, es)
          | _ => none }
    let module := match (Externs.findIn lib e J) with
      | some (x, _, _) => x.module
      | none => sanitize e
    return .extern ⟨name, e, module, J.clocks.map clockName, resets, actions, library⟩
  | _, .childless _ _, _ => return .childless

end Plan

/-- A call of a method of an extern instance whose result the design reads:
a value call, or a query of whether an action call would be accepted
(`ready`), of the instance's value or action method `m`, named `meth`,
with the nodes of its argument and its result, and the result's width. -/
structure ExtCall where
  ready : Bool
  m : Nat
  meth : String
  arg : Nat
  result : Nat
  width : Nat

namespace ExtCall

/-- The call's method: whether it is an action method, and its position. -/
def method (c : ExtCall) : Bool × Nat := (c.ready, c.m)

/-- The port of the call's argument, numbered `k` (`ExtPort`). -/
def argPort (c : ExtCall) (k : Option Nat) : ExtPort :=
  if c.ready then .readyArg c.meth k else .valueArg c.meth k

/-- The port of the call's result, numbered `k`. -/
def resultPort (c : ExtCall) (k : Option Nat) : ExtPort :=
  if c.ready then .ready c.meth k else .valueRet c.meth k

end ExtCall

/-- What a leaf is in the module, for a testbench that reads it: a
register (its name and width; one of 0 bits has no declaration), a memory
(its name and widths; one of 0-bit entries has none), an extern instance or
a childless node, of which a testbench reads nothing. -/
inductive LeafName where
  | reg (name : String) (width : Nat)
  | mem (name : String) (addr data : Nat)
  | extern
  | childless
  deriving Repr, Inhabited

/-- A clock's schedule as the module computes it: each rule's `fire`
wire, `<rule>_fired`, in schedule order, with the rule's name, and the
positions of the value and action methods that the schedule calls. -/
structure ClockNames where
  clock : String
  fired : List (String × String)
  values : List Nat
  actions : List Nat
  deriving Repr, Inhabited

/-- An emitted module: its text, and the names the emitter chose, which a
testbench (`Tuna.Testbench`) drives and reads: the module's, the ports
of each clock and reset of the design, by name, of each value method
(argument, result, `ok`) and action method (enable, argument, `ok`), in
the interface's order, ports of 0 bits none; each leaf, by its name in
the design (its path); and each clock's schedule (`ClockNames`), in the
order the design declares the clocks. -/
structure Emitted where
  text : String
  module : String
  /-- The `$readmemh` files the module's library instances read, by name
  (`imageFile`): each with the widths of its addresses and words and its
  image. -/
  images : List (String × Nat × Nat × MemFile.Image) := []
  clocks : List (String × String)
  resets : List (String × String)
  values : List (Option String × Option String × String)
  actions : List (String × Option String × String)
  leaves : List (String × LeafName)
  schedules : List ClockNames
  deriving Inhabited

/-- The SystemVerilog module of a compiled design (see the module's
documentation), its instances of the externs of `lib` bound to their
modules, followed by those modules if `withModules`, with the names it
chose (`Emitted`); or why it cannot be printed: a memory larger than the
backends support (`Mem.unsupported?`, the C++ simulator's message), a
method of an instance of a library extern called with several arguments,
or an extern instance that would have two ports of one name
(`ExtPort`). -/
def emit (D : Design) (C : Compiled D) (lib : List Externs.Extern := Externs.all)
    (withModules : Bool := false) : Except String Emitted := Id.run do
  let F := C.flat
  let I := D.iface
  let n := F.S.length
  -- A memory too large for the backends, in scope order, with the message
  -- of the C++ simulator (`Design.unsupported`); its contents are not
  -- enumerated.
  let tooLarge := D.unsupported
  if !tooLarge.isEmpty then return .error ("; ".intercalate tooLarge)
  let clocks := D.clocks
  -- Names: ports first, then the leaves, so that those read as declared.
  let names : StateM Names _ := do
    let clockPorts ← clocks.mapM fun c => return (c, ← fresh c)
    let resetPorts ← D.resets.mapM fun r => return (r.name, ← fresh r.name)
    let valuePorts ← (List.finRange I.values.length).mapM fun m => do
      let sig := I.values[m]
      let arg ← if sig.arg.width = 0 then pure none else some <$> fresh (sig.name ++ "_arg")
      let ret ← if sig.ret.width = 0 then pure none else some <$> fresh (sig.name ++ "_ret")
      return (arg, ret, ← fresh (sig.name ++ "_ok"))
    let actionPorts ← (List.finRange I.actions.length).mapM fun m => do
      let sig := I.actions[m]
      let en ← fresh (sig.name ++ "_en")
      let arg ← if sig.arg.width = 0 then pure none else some <$> fresh (sig.name ++ "_arg")
      return (en, arg, ← fresh (sig.name ++ "_ok"))
    -- A childless node is not printed, and takes no name.
    let leafNames ← (List.finRange n).mapM fun j =>
      match (F.leaves j).kind with
      | .childless => pure ""
      | _ => fresh F.S[j].1
    return (clockPorts, resetPorts, valuePorts, actionPorts, leafNames)
  let ((clockPorts, resetPorts, valuePorts, actionPorts, leafNames), taken) := names.run {}
  let clockName (c : String) : String := ((clockPorts.lookup c).getD (sanitize c))
  let resetName (rs : String) : String := ((resetPorts.lookup rs).getD (sanitize rs))
  let leafName (j : Nat) : String := leafNames[j]?.getD s!"leaf{j}"
  -- The netlist: every leaf's plan, then the outputs, from each clock's
  -- circuits compiled once (circuits of two compilations share nothing in
  -- memory), each clock's stages in contexts of their own.
  let circuits := (clocks.foldl (fun (acc : Array _ × Nat) c =>
      let cc := C.clock c
      let cv : ClockConv F.S I := ⟨(cc.stages.map (·.log)).toArray, acc.2⟩
      (acc.1.push (c, (cc, cv)), acc.2 + cc.stages.length + 1)) (#[], 0)).1.toList
  -- The last stage of a clock that gives an output, with its position.
  let lastOut {α : Type} (stages : List (Stage F.S I)) (f : StageOut F.S I → Option α) :
      Option (Nat × α) :=
    (stages.foldl (fun (acc : Option (Nat × α) × Nat) s =>
      ((f s.out).map (acc.2, ·) |>.orElse fun _ => acc.1, acc.2 + 1)) (none, 0)).1
  let build : StateM (Conv F.S I) _ := do
    let plans ← (List.finRange n).mapM fun (j : Fin n) =>
      planLeaf j.val (leafName j.val) clockName D.resets resetName lib (F.leaves j) fun c =>
        (circuits.lookup c).map fun (cc, cv) => (cc.next j, addNext F.leaves cv)
    let values ← (List.finRange I.values.length).mapM fun m => do
      let found := circuits.findSome? fun (_, cc, cv) =>
        (lastOut cc.stages fun
          | .value m' o => if h : m' = m then some (h ▸ o) else none
          | _ => none).map (cv, ·)
      match found with
      | some (cv, k, o) =>
        return some (← addIn F.leaves cv k o.ret, ← addIn F.leaves cv k o.ok)
      | none => return none
    let actions ← (List.finRange I.actions.length).mapM fun m => do
      let found := circuits.findSome? fun (_, cc, cv) =>
        (lastOut cc.stages fun
          | .action m' ok => if m' = m then some ok else none
          | _ => none).map (cv, ·)
      match found with
      | some (cv, k, ok) => return some (← addIn F.leaves cv k ok)
      | none => return none
    -- Per clock, each rule's `fire` in schedule order, and the methods its
    -- schedule calls.
    let schedules ← circuits.mapM fun (c, cc, cv) => do
      let fires ← ((List.range cc.stages.length).zip cc.stages).filterMapM fun (k, s) =>
        match s.out with
        | .rule name fire => do return some (name, ← addIn F.leaves cv k fire)
        | _ => return none
      let vals := cc.stages.filterMap fun s => match s.out with
        | .value m _ => some m.val
        | _ => none
      let acts := cc.stages.filterMap fun s => match s.out with
        | .action m _ => some m.val
        | _ => none
      return (c, fires, vals, acts)
    return (plans, values, actions, schedules)
  let ((plans, values, actions, schedules), (b, _)) := build.run ({}, {})
  -- Roots, with the name each gives its node if it is a wire: the
  -- outputs, then the registers', memories' and externs' inputs.
  let mut roots : Array (Nat × String) := #[]
  for m in List.finRange I.values.length do
    match values[m.val]?.join, valuePorts[m.val]? with
    | some (ret, ok), some (_, retPort, okPort) =>
      if let some p := retPort then roots := roots.push (ret, p)
      roots := roots.push (ok, okPort)
    | _, _ => pure ()
  for m in List.finRange I.actions.length do
    match actions[m.val]?.join, actionPorts[m.val]? with
    | some ok, some (_, _, okPort) => roots := roots.push (ok, okPort)
    | _, _ => pure ()
  let outputs : HashSet String := roots.foldl (fun os (_, port) => os.insert port) {}
  -- The registers', memories' and externs' inputs, each with the name of
  -- its wire before it is made fresh: a register's next value, the enable,
  -- address and data of a memory's port that writes, an extern's enable
  -- and argument per action method.
  let inputs : List (Nat × String) := plans.flatMap fun
    | .reg p => if p.changes then [(p.next, p.name ++ "_next")] else []
    | .mem p =>
      -- A port that never writes needs no wires, nor does a memory of
      -- 0-bit entries, which has no state.
      (List.range p.ports.length).zip p.ports |>.flatMap fun (k, (en, a, d)) =>
        if b.const? en == some 0 || p.data = 0 then []
        else [(en, p.name ++ s!"_we{k}"), (a, p.name ++ s!"_wa{k}"), (d, p.name ++ s!"_wd{k}")]
    | .extern p => p.actions.flatMap fun (meth, en, arg, _) =>
      [(en, p.inst ++ "_" ++ meth ++ "_en"), (arg, p.inst ++ "_" ++ meth ++ "_arg")]
    | .childless => []
  -- Each rule's `fire`, named `<rule>_fired` before it is made fresh: not
  -- read by anything outside the module, but what a testbench shows of a
  -- tick, and what a reader looks for first.
  let fireRoots : List (Nat × String) := schedules.flatMap fun (_, fires, _, _) =>
    fires.map fun (name, i) => (i, name ++ "_fired")
  let rootNodes := roots.toList.map (·.1) ++ inputs.map (·.1) ++ fireRoots.map (·.1)
  -- Uses of each node from the roots: which nodes are printed, and how.
  let mut uses : Array Nat := Array.replicate b.nodes.size 0
  let mut named : Array Bool := Array.replicate b.nodes.size false
  for i in rootNodes do
    uses := uses.modify i (· + 1)
  -- Nodes are after their operands, so one pass from the end counts every
  -- use of a used node.
  for k in List.range b.nodes.size do
    let i := b.nodes.size - 1 - k
    if uses[i]! > 0 then
      let node := b.get i
      for a in node.args do
        uses := uses.modify a (· + 1)
        if partSelects b node then named := named.set! a true
      if let .gate .ashr _ _ := node then named := named.set! i true
  -- The calls of each extern instance whose results are read. The readiness
  -- of an instance of a library extern that accepts every call is 1 (its
  -- module's `m_rdy` is `1'b1` whatever `m_rdy_arg`), so it is no call: the
  -- design may ask it of any number of arguments.
  let alwaysReady (j : Nat) : Bool := match plans[j]? with
    | some (.extern e) => e.library.any (·.alwaysReady)
    | _ => false
  let mut extCalls : Array (Array ExtCall) := Array.replicate n #[]
  let mut readyNodes : Array Nat := #[]
  for i in List.range b.nodes.size do
    if uses[i]! > 0 then
      match b.get i with
      | .extValue j m w a =>
        let meth := (F.S[j]?.bind fun s => s.2.values[m]?.map (·.name)).getD s!"value{m}"
        extCalls := extCalls.modify j (·.push ⟨false, m, meth, a, i, w⟩)
      | .extReady j m a =>
        if alwaysReady j then readyNodes := readyNodes.push i
        else
          let meth := (F.S[j]?.bind fun s => s.2.actions[m]?.map (·.name)).getD s!"action{m}"
          extCalls := extCalls.modify j (·.push ⟨true, m, meth, a, i, 1⟩)
      | _ => pure ()
  -- Each call with its number among those of its method, if it has
  -- several: its ports are numbered.
  let numbered : Array (List (ExtCall × Option Nat)) := extCalls.map fun calls =>
    let counts : HashMap (Bool × Nat) Nat :=
      calls.foldl (fun counts c => counts.alter c.method fun k => some (k.getD 0 + 1)) {}
    (calls.foldl (fun (acc : Array (ExtCall × Option Nat) × HashMap (Bool × Nat) Nat) c =>
      let k := acc.2.getD c.method 0
      (acc.1.push (c, if counts.getD c.method 0 = 1 then none else some k),
        acc.2.insert c.method (k + 1))) (#[], {})).1.toList
  -- The ports of an instance, each with what it is connected to: a node
  -- (an argument, a result's wire, an enable) or text. Per clock of the
  -- instance, `clk` is the design's port of the clock, `rst` the OR of the
  -- synchronous resets of that clock that reach the instance and `arst` of
  -- the asynchronous ones (`1'b0` if none), numbered if the instance has
  -- several clocks. An instance of a library extern connects every port of
  -- the library's module, in its order, those the design does not use
  -- idle: an action never called has a constant enable of 0 and an idle
  -- argument.
  let connections (j : Nat) (e : ExternPlan) : List (ExtPort × (Nat ⊕ String)) :=
    let calls := (numbered[j]?.getD []).flatMap fun (c, k) =>
      (if b.width c.arg = 0 then [] else [(c.argPort k, .inl c.arg)]) ++
        [(c.resultPort k, .inl c.result)]
    let anyOf (rs : List String) : String := match rs with
      | [] => "1'b0"
      | rs => " | ".intercalate rs
    let clockPorts (clocks : List String) : List (ExtPort × (Nat ⊕ String)) :=
      (List.range clocks.length).zip clocks |>.flatMap fun (i, c) =>
        let k := if clocks.length = 1 then none else some i
        let resets (async : Bool) : String :=
          anyOf (e.resets.filterMap fun (r : String × Bool × String) =>
            if r.2.1 == async && r.2.2 == c then some r.1 else none)
        [(.clk k, .inr c), (.rst k, .inr (resets false)), (.arst k, .inr (resets true))]
    match e.library with
    | none =>
      clockPorts e.clocks ++ calls ++
        e.actions.flatMap fun (meth, en, arg, w) =>
          [(.en meth, .inl en)] ++ (if w = 0 then [] else [(.actionArg meth, .inl arg)])
    | some m =>
      let given : List (ExtPort × (Nat ⊕ String)) :=
        clockPorts [m.clock] ++ calls ++
          e.actions.flatMap fun (meth, en, arg, w) =>
            [(.en meth, .inl en)] ++
              (if w = 0 || b.const? en == some 0 then [] else [(.actionArg meth, .inl arg)])
      m.ports.map fun p => (p.port, (given.lookup p.port).getD (.inr p.idle))
  -- An instance of a library extern is one of the library's module, which
  -- has one argument port per method: a method called, or a readiness
  -- asked, with several arguments cannot be connected to it. And no
  -- instance can have two ports of one name, as the ports of a value
  -- method `x_rdy` and of the readiness of an action method `x` would be
  -- if both take an argument.
  let mut errors : Array String := #[]
  for (j, plan) in (List.range n).zip plans do
    if let .extern e := plan then
      let inst (ext : String) : String :=
        Externs.instanceName ((F.S[j]?.map (·.1)).getD e.inst |>.splitOn ".") ext
      if let some x := e.library then
        -- The first call of each method called with several arguments.
        for (c, k) in numbered[j]! do
          if k == some 0 then
            let several := (numbered[j]!.filter (·.1.method == c.method)).length
            let what := if c.ready
              then s!"asks whether {c.meth} would accept {several} different arguments"
              else s!"calls {c.meth} with {several} different arguments"
            errors := errors.push
              (s!"{inst x.name} {what}, and the library's module {e.module} has one port " ++
                s!"{(c.argPort none).name} for them")
      -- The first port whose name an earlier one has.
      let ports := (connections j e).map (·.1)
      let mut names : HashSet String := {}
      let mut clash : Option String := none
      for p in ports do
        if names.contains p.name then
          clash := some p.name
          break
        names := names.insert p.name
      if let some name := clash then
        let whats := (ports.filter (·.name == name)).map ExtPort.what
        errors := errors.push
          s!"{inst e.ext} would have two ports named {name}: {" and ".intercalate whats}"
  if !errors.isEmpty then return .error ("; ".intercalate errors.toList)
  -- The nodes printed as wires, in netlist order: those used more than
  -- once or read by a part-select, and roots, unless they are leaves or
  -- constants, which read as themselves.
  let isLeaf (i : Nat) : Bool := match b.get i with
    | .gate .. | .memRead .. => false
    | _ => true
  let rooted : HashSet Nat := HashSet.ofList (rootNodes.filter (!isLeaf ·))
  let wires := (List.range b.nodes.size).filter fun i =>
    uses[i]! > 0 && !isLeaf i && (named[i]! || uses[i]! > 1 || rooted.contains i)
  -- The names of wires, after those of the ports and leaves: the inputs',
  -- a wire per extern call's result, then `n<k>` for the wires of no root.
  let naming : StateM Names _ := do
    let inputNames ← inputs.mapM fun (i, base) => return (i, ← fresh base)
    let fireNames ← fireRoots.mapM fun (i, base) => return (i, ← fresh base)
    let results ← (List.range n).flatMap (fun j => (numbered[j]!.map (j, ·))) |>.mapM
      fun (j, c, k) => return (c, ← fresh (leafName j ++ "_" ++ (c.resultPort k).name))
    let others ← (wires.filter (!rooted.contains ·)).mapIdxM fun k i =>
      return (i, ← fresh s!"n{k}")
    -- The variable of the loops that fill memories, which hides nothing.
    let loop ← fresh "a"
    return (inputNames, fireNames, results, others, loop)
  let (inputNames, fireNames, results, others, loop) := naming.run' taken
  let extResults : HashMap Nat String :=
    HashMap.ofList (results.map (fun (c, w) => (c.result, w)) ++
      readyNodes.toList.map (·, "1'b1"))
  let extDecls := results.map fun (c, w) => s!"  wire {range c.width}{w};"
  -- A wire of a root has the root's name (the first root's, if several
  -- give it one).
  let nodeNames : HashMap Nat String :=
    ((roots.toList ++ inputNames ++ fireNames).foldl (fun (names : HashMap Nat String) (i, name) =>
      if isLeaf i || names.contains i then names else names.insert i name) {}).insertMany others
  let env : Env :=
    { leafName := leafName
      inputArg := fun m => ((valuePorts[m]?.bind (·.1)).getD s!"value{m}_arg")
      inputEn := fun m => ((actionPorts[m]?.map (·.1)).getD s!"action{m}_en")
      inputActArg := fun m => ((actionPorts[m]?.bind (·.2.1)).getD s!"action{m}_arg")
      reset := resetName
      extResult := fun i => (extResults[i]?).getD s!"ext{i}" }
  let p : Printer := ⟨b, env, nodeNames⟩
  let fuel := 2 * b.nodes.size + 2
  let ref (i : Nat) : String := p.ref fuel i
  -- Ports.
  let ports :=
    (clockPorts.map fun (_, c) => s!"input logic {c}") ++
    (resetPorts.map fun (_, r) => s!"input logic {r}") ++
    ((List.finRange I.values.length).zip valuePorts |>.flatMap fun (m, (arg, ret, ok)) =>
      (arg.map (fun a => [s!"input logic {range I.values[m].arg.width}{a}"])).getD [] ++
      (ret.map (fun r => [s!"output logic {range I.values[m].ret.width}{r}"])).getD [] ++
      [s!"output logic {ok}"]) ++
    ((List.finRange I.actions.length).zip actionPorts |>.flatMap fun (m, (en, arg, ok)) =>
      [s!"input logic {en}"] ++
      (arg.map (fun a => [s!"input logic {range I.actions[m].arg.width}{a}"])).getD [] ++
      [s!"output logic {ok}"])
  -- The module's name, unless an extern instantiated in it has that name.
  let externModules := plans.filterMap fun
    | .extern e => some e.module
    | _ => none
  let moduleName := if externModules.contains (sanitize D.name) then sanitize D.name ++ "_top"
    else sanitize D.name
  let header :=
    [s!"// The design {D.name}, compiled by Tuna. One tick of a clock is one rising edge.",
     s!"module {moduleName} ("] ++
    (match ports with
     | [] => []
     | _ => [",\n".intercalate (ports.map ("  " ++ ·))]) ++
    [");"]
  -- State, with its initial values. A register's is its declaration's
  -- initializer. A memory's are every entry, in an assignment pattern of
  -- its declaration, eight items a line; or, when fewer, an `initial`
  -- block that fills it with one value, the most common, and then writes
  -- the entries that differ, by address, four a line. The memory's write
  -- ports are then in an `always`, not an `always_ff`, whose variables no
  -- other process may write (IEEE 1800 §9.2.2.4); not `'{default: v, 3:
  -- x}`, which Yosys does not read.
  let state := plans.flatMap fun
    | .reg r =>
      if r.width = 0 then [s!"  // {r.name}: 0 bits, no state"]
      else [s!"  logic {range r.width}{r.name} = {literal r.width r.init};"]
    | .mem m =>
      let decl := s!"  logic {range m.data}{m.name} [0:{2 ^ m.addr - 1}]"
      let pattern (items : List String) : List String :=
        if items.length ≤ 8 then [decl ++ " = '{" ++ ", ".intercalate items ++ "};"]
        else
          let rows := (chunks 8 items).map fun row => "    " ++ ", ".intercalate row
          [decl ++ " = '{"] ++ [",\n".intercalate rows] ++ ["  };"]
      let fill (d : Nat) : String :=
        s!"for (int {loop} = 0; {loop} < {2 ^ m.addr}; {loop}++) {m.name}[{loop}] = " ++
          s!"{literal m.data d};"
      match m.init.map (·.layout) with
      | none => [s!"  // {m.name}: 0 bits, no state"]
      | some (.fill d) => [decl ++ ";", s!"  initial {fill d}"]
      | some (.dense entries) => pattern (entries.toList.map (literal m.data))
      | some (.sparse d exceptions) =>
        let writes := exceptions.toList.map fun (a, v) => s!"{m.name}[{a}] = {literal m.data v};"
        [decl ++ ";", "  initial begin", "    " ++ fill d] ++
          (chunks 4 writes).map (fun row => "    " ++ " ".intercalate row) ++ ["  end"]
    | _ => []
  -- Wires, in netlist order, each after its operands.
  let wireDecls := wires.map fun i =>
    let node := b.get i
    let name := (nodeNames[i]?).getD s!"n{i}"
    if outputs.contains name then s!"  assign {name} = {p.expr fuel node};"
    else s!"  wire {range node.width}{name} = {p.expr fuel node};"
  -- Outputs that are not wires: leaves and constants.
  let outAssigns := roots.toList.filterMap fun (i, port) =>
    if nodeNames[i]? == some port then none else some s!"  assign {port} = {ref i};"
  -- Fire wires whose node is not a wire of that name: a constant, a leaf,
  -- or a node another root names.
  let fireAssigns := fireNames.filterMap fun (i, name) =>
    if nodeNames[i]? == some name then none else some s!"  wire {name} = {ref i};"
  -- Unused outputs: methods not in any schedule.
  let unscheduled :=
    ((List.finRange I.values.length).zip valuePorts |>.flatMap fun (m, (_, ret, ok)) =>
      if (values[m.val]?.join).isSome then []
      else (ret.map (fun r => [s!"  assign {r} = '0;  // not in any schedule"])).getD [] ++
        [s!"  assign {ok} = 1'b0;  // not in any schedule"]) ++
    ((List.finRange I.actions.length).zip actionPorts |>.flatMap fun (m, (_, _, ok)) =>
      if (actions[m.val]?.join).isSome then []
      else [s!"  assign {ok} = 1'b0;  // not in any schedule"])
  -- Extern instances.
  let instances := (List.range n).zip plans |>.flatMap fun (j, plan) =>
    match plan with
    | .extern e =>
      let conns := (connections j e).map fun (port, x) =>
        let to := match x with
          | .inl i => ref i
          | .inr t => t
        s!"    .{port.name}({to})"
      -- A library module's parameters, and the file of its image.
      let params := ((e.library.map (·.params)).getD []).map (fun (k, v) => s!".{k}({v})") ++
        match e.library.bind (·.image) with
        | some _ => [s!".INIT_FILE(\"{imageFile moduleName e.inst}\")"]
        | none => []
      let head := match params with
        | [] => s!"  {e.module} {e.inst} ("
        | ps => s!"  {e.module} #({", ".intercalate ps}) {e.inst} ("
      [head] ++ [",\n".intercalate conns] ++ ["  );"]
    | _ => []
  -- The images of the library instances that have one, by the file their
  -- module reads.
  let images := plans.filterMap fun
    | .extern e => (e.library.bind (·.image)).map fun (a, d, es) =>
      (imageFile moduleName e.inst, a, d, MemFile.normalize es)
    | _ => none
  -- Registers: one `always_ff` per clock and reset.
  let regPlans := plans.filterMap fun
    | .reg r => if r.width = 0 || (!r.changes && r.reset.isNone) then none else some r
    | _ => none
  let groups := (regPlans.map fun r => (r.clock, r.reset)).eraseDups
  let regBlocks := groups.flatMap fun (clk, reset) =>
    let regs := regPlans.filter fun r => r.clock == clk && r.reset == reset
    let updates := regs.filterMap fun r =>
      if r.changes then some s!"{r.name} <= {ref r.next};" else none
    match reset with
    | none =>
      match updates with
      | [u] => [s!"  always_ff @(posedge {clk}) {u}"]
      | us => [s!"  always_ff @(posedge {clk}) begin"] ++ us.map ("    " ++ ·) ++ ["  end"]
    | some rs =>
      let rport := env.reset rs
      let sens := if D.isAsync rs then s!"posedge {clk} or posedge {rport}" else s!"posedge {clk}"
      let resets := regs.map fun r => s!"{r.name} <= {literal r.width r.init};"
      let head := s!"  always_ff @({sens})"
      match resets, updates with
      | [r], [] => [head, s!"    if ({rport}) {r}"]
      | [r], [u] => [head, s!"    if ({rport}) {r}", s!"    else {u}"]
      | rs, [] => [head, s!"    if ({rport}) begin"] ++ rs.map ("      " ++ ·) ++ ["    end"]
      | rs, us =>
        [head, s!"    if ({rport}) begin"] ++ rs.map ("      " ++ ·) ++ ["    end else begin"] ++
          us.map ("      " ++ ·) ++ ["    end"]
  -- Memories: their write ports, port 1 last, in an `always`, since an
  -- `initial` block may give the memory its initial contents.
  let memBlocks := plans.flatMap fun
    | .mem m =>
      if m.data = 0 then []
      else
        let index (a : Nat) : String := if b.width a = 0 then "0" else ref a
        let writes := m.ports.filterMap fun (en, a, d) =>
          match b.const? en with
          | some 0 => none
          | some _ => some s!"{m.name}[{index a}] <= {ref d};"
          | none => some s!"if ({ref en}) {m.name}[{index a}] <= {ref d};"
        match writes with
        | [] => []
        | [w] => [s!"  always @(posedge {m.clock}) {w}"]
        | ws => [s!"  always @(posedge {m.clock}) begin"] ++ ws.map ("    " ++ ·) ++ ["  end"]
    | _ => []
  let part (title : String) (body : List String) : List String :=
    if body.isEmpty then [] else ["", s!"  // {title}"] ++ body
  -- The library's modules the design instantiates, in the library's order.
  let modules := if !withModules then []
    else lib.filter fun x => plans.any fun
      | .extern e => (e.library.map (·.name)) == some x.name
      | _ => false
  let appended := match modules with
    | [] => ""
    | ms => "\n// The library's modules that the design instantiates (sv/tuna_externs.sv).\n" ++
        String.join (ms.map ("\n" ++ ·.verilog))
  -- An extern's results are declared before the logic that reads them,
  -- its instance after the logic that drives it.
  let text := joinLines (header ++ part "State" state ++ part "Extern results" extDecls ++
    part "Logic" (wireDecls ++ outAssigns ++ fireAssigns ++ unscheduled) ++
    part "Externs" instances ++ part "Updates" (regBlocks ++ memBlocks) ++ ["endmodule"]) ++
    appended
  -- The fire wires' names, clock by clock, as `fireRoots` lists them.
  let (clockNames, _) := schedules.foldl
    (fun (acc : Array ClockNames × List (Nat × String)) (c, fires, vals, acts) =>
      let (mine, rest) := (acc.2.take fires.length, acc.2.drop fires.length)
      (acc.1.push ⟨c, fires.zip mine |>.map fun ((rule, _), (_, w)) => (rule, w), vals, acts⟩,
        rest))
    (#[], fireNames)
  return .ok
    { text, module := moduleName, images, clocks := clockPorts, resets := resetPorts
      values := valuePorts, actions := actionPorts
      leaves := (List.finRange n).map fun j => (F.S[j].1, match plans[j.val]? with
        | some (LeafPlan.reg r) => LeafName.reg r.name r.width
        | some (LeafPlan.mem m) => LeafName.mem m.name m.addr m.data
        | some (LeafPlan.extern _) => LeafName.extern
        | _ => LeafName.childless)
      schedules := clockNames.toList }

end Tuna.Verilog

/-- The design as a SystemVerilog module (`Tuna.Verilog.emit`), its
instances of the externs of `lib` (by default the library, `Externs.all`)
instances of their modules, followed by those modules if `withModules`;
or why it does not compile: its top module is not flat, it has a memory
larger than the backends support, it calls a method of an instance of a
library extern with several arguments, or an extern instance of it would
have two ports of one name. The circuits are compiled under the
certificate `cert`: by default the static conflict analysis
(`Certificate.static`, as `Design.compile`), which leaves out the
checks between conflict-free rules; `Certificate.dynamic` keeps every
check (`tuna verilog --dynamic`). -/
def Tuna.Design.toVerilog (D : Tuna.Design) (lib : List Tuna.Externs.Extern := Tuna.Externs.all)
    (withModules : Bool := false) (cert : Tuna.Certificate := .static) :
    Except String String :=
  match D.compileWith cert with
  | none => .error Tuna.Design.notFlatMessage
  | some C => (Tuna.Verilog.emit D C lib withModules).map (·.text)

/-- `Design.toVerilog` with the names the emitter chose (`Verilog.Emitted`),
for a testbench, under the same certificate. -/
def Tuna.Design.emitVerilog (D : Tuna.Design) (lib : List Tuna.Externs.Extern := Tuna.Externs.all)
    (withModules : Bool := false) (cert : Tuna.Certificate := .static) :
    Except String Tuna.Verilog.Emitted :=
  match D.compileWith cert with
  | none => .error Tuna.Design.notFlatMessage
  | some C => Tuna.Verilog.emit D C lib withModules
