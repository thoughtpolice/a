-- SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
-- SPDX-License-Identifier: Apache-2.0

module

public import Std.Data.HashMap
public import Std.Data.HashSet
public import Tuna.Circuit.Compile

/-!
# The netlist of the SystemVerilog emitter

The untyped netlist the emitter builds from the compiled circuits of a
design (`Tuna.Backend.Verilog`, whose documentation describes the whole
emitter): a node is a gate, a constant, a leaf read or an input, with its
width and its operands' positions (`Node`); a netlist under construction
keeps each node once (`Builder`, `insert`), simplified as it is added by
the peephole rules of `simplify`; and the typed circuits of a clock are
converted stage by stage, a `prev*` wire of a stage being the node of the
wire of the previous stage's log (`addCircuitWith`, `addIn`, `addNext`),
with a circuit converted once per stage however many paths lead to it
(`withSeen`). `build` is the whole netlist of a compiled design and its
roots, without a name (`Built`): what each leaf takes at the end of a
tick (`LeafRoot`), the outputs from the last stage that gives each, and
each rule's `fire`: all the emitter prints of the design's logic, which
it names as it prints it. The emitter prints it specialized
(`Built.specialize`): the readiness of an instance of a library extern
whose actions accept every call the constant 1, and the nodes that read
one added again, so that the rules see the constant. What a node means is
`Node.value` (`Tuna.Proofs.Netlist`), against which the conversion and
`build` are proved (`Tuna.Proofs.NetlistBuild`), the rules
(`Tuna.Proofs.NetlistRules`) and the specialization
(`Tuna.Proofs.NetlistReady`).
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

end Tuna.Verilog

end

public section

namespace Tuna.Verilog

open Std (HashMap HashSet)

/-! ## Peephole rules

Each set of rules is a function of the netlist `b` as it was when the
node came, of `simp`, which adds the nodes a rule builds (`simplify` with
less fuel), and of `k`, what to do when no rule of the set applies. Each
rule checks the widths it relies on, which a node made from a typed
circuit always has: `Tuna.Proofs.NetlistRules` proves the rules. -/

/-- A Boolean choice with a constant branch is a gate; so is one with a
branch that is the condition, and `Mux(c, e ∨ x, e)`. -/
@[expose] def muxBool (simp : Node → StateM Builder Nat) (b : Builder) (c t e : Nat)
    (k : StateM Builder Nat) : StateM Builder Nat := do
  match b.const? t, b.const? e with
  | some 1, some 0 => return c
  | some 0, some 1 => return ← simp (.gate .not 1 [c])
  | some 1, _ => return ← simp (.gate .or 1 [c, e])
  | _, some 0 => return ← simp (.gate .and 1 [c, t])
  | some 0, _ => do
    let nc ← simp (.gate .not 1 [c])
    return ← simp (.gate .and 1 [nc, e])
  | _, some 1 => do
    let nc ← simp (.gate .not 1 [c])
    return ← simp (.gate .or 1 [nc, t])
  | _, _ => pure ()
  -- A branch that is the condition: `Mux(c, c, e) → c ∨ e`,
  -- `Mux(c, t, c) → c ∧ t`.
  if t == c then return ← simp (.gate .or 1 [c, e])
  if e == c then return ← simp (.gate .and 1 [c, t])
  -- `Mux(c, e ∨ x, e) → e ∨ (c ∧ x)`.
  if let .gate .or _ [p, q] := b.get t then
    if (p == e || q == e) && b.width p == 1 && b.width q == 1 then
      let cx ← simp (.gate .and 1 [c, if p == e then q else p])
      return ← simp (.gate .or 1 [e, cx])
  k

/-- Kôika's §6.4 rules for a choice in the true branch of a choice, as
`Circuit.muxStep` applies them to circuits: the compiler cannot apply
them across the items of a schedule, whose logs it reads by name. -/
@[expose] def muxInThen (simp : Node → StateM Builder Nat) (b : Builder) (w c t e : Nat)
    (k : StateM Builder Nat) : StateM Builder Nat := do
  if let .gate .mux _ [c', x₁, x₂] := b.get t then
    -- `Mux(c, Mux(c, x₁, x₂), e) → Mux(c, x₁, e)`
    if c' == c then return ← simp (.gate .mux w [c, x₁, e])
    -- `Mux(c, Mux(c', x₁, e), e) → Mux(c ∧ c', x₁, e)`
    if x₂ == e && b.width c' == 1 then
      let cc ← simp (.gate .and 1 [c, c'])
      return ← simp (.gate .mux w [cc, x₁, e])
    -- `Mux(c, Mux(c', e, x₂), e) → Mux(c ∧ ¬c', x₂, e)`
    if x₁ == e && b.width c' == 1 then
      let nc ← simp (.gate .not 1 [c'])
      let cc ← simp (.gate .and 1 [c, nc])
      return ← simp (.gate .mux w [cc, x₂, e])
  k

/-- Kôika's §6.4 rules for a choice in the false branch of a choice. -/
@[expose] def muxInElse (simp : Node → StateM Builder Nat) (b : Builder) (w c t e : Nat)
    (k : StateM Builder Nat) : StateM Builder Nat := do
  if let .gate .mux _ [c', y₁, y₂] := b.get e then
    -- `Mux(c, t, Mux(c, y₁, y₂)) → Mux(c, t, y₂)`
    if c' == c then return ← simp (.gate .mux w [c, t, y₂])
    -- `Mux(c, t, Mux(c', t, y₂)) → Mux(c ∨ c', t, y₂)`
    if y₁ == t && b.width c' == 1 then
      let cc ← simp (.gate .or 1 [c, c'])
      return ← simp (.gate .mux w [cc, t, y₂])
    -- `Mux(c, t, Mux(c', y₁, t)) → Mux(c ∨ ¬c', t, y₁)`
    if y₂ == t && b.width c' == 1 then
      let nc ← simp (.gate .not 1 [c'])
      let cc ← simp (.gate .or 1 [c, nc])
      return ← simp (.gate .mux w [cc, t, y₁])
  k

/-! ### What a choice's condition says in its branches

In the true branch of `Mux(c, t, e)` the condition `c` is 1, so is each
conjunct of `c`, and a select that one of them decides decides its own
choice; in the false branch `c` is 0, and so is each disjunct. Likewise
the operands of a conjunction or a disjunction of one bit, each where the
other does not already decide the gate (`x & y` is `y` where `x` is 1).
These are BSC's mux simplification under an enclosing choice and its
AND/OR simplification, syntactic rather than by SAT, in a bounded number
of levels: a branch is rewritten where what it reads is decided, and the
nodes on the paths to the rewrites are built again, the rest shared. -/

/-- What the condition `c` of one bit says when its value is `v`, `d`
levels down: `c` itself, the conjuncts of a true conjunction, the
disjuncts of a false disjunction and the operand of a complement, each
with its value (a list of facts, a node of one bit and its value). -/
@[expose] def Builder.facts (b : Builder) : Nat → Nat → Bool → List (Nat × Bool)
  | 0, c, v => [(c, v)]
  | d + 1, c, v =>
    (c, v) :: match b.get c with
      | .gate .and 1 [x, y] =>
        if v ∧ b.width x = 1 ∧ b.width y = 1 then b.facts d x true ++ b.facts d y true else []
      | .gate .or 1 [x, y] =>
        if !v ∧ b.width x = 1 ∧ b.width y = 1 then b.facts d x false ++ b.facts d y false else []
      | .gate .not 1 [x] => if b.width x = 1 then b.facts d x !v else []
      | _ => []

/-- A comparison `s == k` (or `k == s`) of one bit, of a node with a
constant of its width: the node and the constant, modulo its width. -/
@[expose] def Builder.eqAtom? (b : Builder) (a : Nat) : Option (Nat × Nat) :=
  match b.get a with
  | .gate .eq 1 [x, y] =>
    if b.width x = b.width y then
      match b.const? y with
      | some k => some (x, k % 2 ^ b.width y)
      | none =>
        match b.const? x with
        | some k => some (y, k % 2 ^ b.width x)
        | none => none
    else none
  | _ => none

/-- A conjunction of two decisions: false if either is, true if both are. -/
@[expose] def andDecision : Option Bool → Option Bool → Option Bool
  | some false, _ => some false
  | _, some false => some false
  | some true, some true => some true
  | _, _ => none

/-- A disjunction of two decisions: true if either is, false if both are. -/
@[expose] def orDecision : Option Bool → Option Bool → Option Bool
  | some true, _ => some true
  | _, some true => some true
  | some false, some false => some false
  | _, _ => none

/-- Whether the fact `(a, v)` says that `s` is not `k`: `a` is `s == k'`,
true, with `k' ≠ k`. -/
@[expose] def Builder.excludes (b : Builder) (s k : Nat) (f : Nat × Bool) : Bool :=
  f.2 && match b.eqAtom? f.1 with
    | some (s', k') => s' == s && k' != k
    | none => false

/-- Whether the facts `F` decide the node `c` of one bit, `d` levels
down, and to what: a fact about `c`, the complement of a decided node, a
conjunction with a false conjunct or with both true, a disjunction
likewise, and `s == k` where `s == k'` holds with `k ≠ k'`. -/
@[expose] def Builder.decide (b : Builder) (F : List (Nat × Bool)) : Nat → Nat → Option Bool
  | 0, c => F.lookup c
  | d + 1, c =>
    match F.lookup c with
    | some v => some v
    | none =>
      match b.get c with
      | .gate .not 1 [x] => if b.width x = 1 then (b.decide F d x).map (!·) else none
      | .gate .and 1 [x, y] =>
        if b.width x = 1 ∧ b.width y = 1 then andDecision (b.decide F d x) (b.decide F d y)
        else none
      | .gate .or 1 [x, y] =>
        if b.width x = 1 ∧ b.width y = 1 then orDecision (b.decide F d x) (b.decide F d y)
        else none
      | .gate .eq 1 _ =>
        match b.eqAtom? c with
        | some (s, k) => if F.any (b.excludes s k) then some false else none
        | none => none
      | _ => none

/-- How many levels down a condition's facts are taken (`Builder.facts`)
and a select is decided (`Builder.decide`). -/
@[expose] def factDepth : Nat := 8

/-- `t`, a gate on `x` and `y`, built again on `x` and `y` rewritten by
`sub` (`mk` of the two), if either changed; else `t`. -/
@[expose] def rebuild2 (simp : Node → StateM Builder Nat) (sub : Nat → StateM Builder Nat)
    (mk : Nat → Nat → Node) (t x y : Nat) : StateM Builder Nat := do
  let x' ← sub x
  let y' ← sub y
  if x' == x && y' == y then pure t else simp (mk x' y')

/-- `t`, a gate on `x`, built again on `x` rewritten by `sub` (`mk` of
it), if it changed; else `t`. -/
@[expose] def rebuild1 (simp : Node → StateM Builder Nat) (sub : Nat → StateM Builder Nat)
    (mk : Nat → Node) (t x : Nat) : StateM Builder Nat := do
  let x' ← sub x
  if x' == x then pure t else simp (mk x')

/-- The node `t` where the facts `F` hold, `d` levels down: a node of one
bit that they decide is that constant; a choice whose select they decide
is its branch; a choice, a conjunction, a disjunction or a complement of
one bit is built again on its operands so rewritten, if any changed. The
node itself if nothing did. -/
@[expose] def underFacts (simp : Node → StateM Builder Nat) (b : Builder) (F : List (Nat × Bool)) :
    Nat → Nat → StateM Builder Nat
  | 0, t => pure t
  | d + 1, t =>
    match (if b.width t = 1 then b.decide F factDepth t else none) with
    | some v => insert (.const 1 (if v then 1 else 0))
    | none =>
      match b.get t with
      | .gate .mux w [c, x, y] =>
        if b.width c = 1 ∧ b.width x = w ∧ b.width y = w then
          match b.decide F factDepth c with
          | some true => underFacts simp b F d x
          | some false => underFacts simp b F d y
          | none => rebuild2 simp (underFacts simp b F d) (fun x' y' => .gate .mux w [c, x', y']) t x y
        else pure t
      | .gate .and 1 [x, y] =>
        if b.width x = 1 ∧ b.width y = 1 then
          rebuild2 simp (underFacts simp b F d) (fun x' y' => .gate .and 1 [x', y']) t x y
        else pure t
      | .gate .or 1 [x, y] =>
        if b.width x = 1 ∧ b.width y = 1 then
          rebuild2 simp (underFacts simp b F d) (fun x' y' => .gate .or 1 [x', y']) t x y
        else pure t
      | .gate .not 1 [x] =>
        if b.width x = 1 then
          rebuild1 simp (underFacts simp b F d) (fun x' => .gate .not 1 [x']) t x
        else pure t
      | _ => pure t

/-- How many levels of a branch are rewritten under its condition's
facts (`underFacts`). -/
@[expose] def ctxDepth : Nat := 3

/-- `Mux(c, t, e)` with `t` rewritten where `c` is 1 and `e` where it is
0 (`underFacts`), if either changes; else the netlist as it was, and `k`. -/
@[expose] def muxCtx (simp : Node → StateM Builder Nat) (b : Builder) (w c t e : Nat)
    (k : StateM Builder Nat) : StateM Builder Nat := do
  let s ← get
  let t' ← underFacts simp b (b.facts factDepth c true) ctxDepth t
  let e' ← underFacts simp b (b.facts factDepth c false) ctxDepth e
  if t' != t || e' != e then simp (.gate .mux w [c, t', e']) else do
    set s
    k

/-- The rules for a choice `n` of `t` and `e` by `c`, of width `w`: its
branches under what `c` says, then Kôika's. -/
@[expose] def muxRules (simp : Node → StateM Builder Nat) (b : Builder) (n : Node) (w c t e : Nat) :
    StateM Builder Nat := do
  -- A condition of one bit, branches of the result's width.
  unless b.width c = 1 ∧ b.width t = w ∧ b.width e = w do return ← insert n
  if t == e then return t
  match b.const? c with
  | some v => return if v % 2 = 1 then t else e
  | none => pure ()
  let k := muxCtx simp b w c t e (muxInThen simp b w c t e (muxInElse simp b w c t e (insert n)))
  if w = 1 then muxBool simp b c t e k else k

/-- The rules of `z & other`, as of `other & z`: by identities, absorption
(`(a | b) & b` is `b`) and idempotence (`(a & b) & b` is `a & b`). -/
@[expose] def andWith (b : Builder) (w z other : Nat) (k : StateM Builder Nat) :
    StateM Builder Nat := do
  if b.const? z == some 0 then return ← insert (.const w 0)
  if b.const? z == some (ones w) then return other
  if b.get z == .gate .not w [other] then return ← insert (.const w 0)
  -- `(a & b) & b` is `a & b`.
  if let .gate .and _ [p, q] := b.get z then
    if (p == other || q == other) && b.width p == w && b.width q == w then return z
  -- Absorption: `(a | b) & b` is `b`.
  if let .gate .or _ [p, q] := b.get z then
    if (p == other || q == other) && b.width p == w && b.width q == w then return other
  k

/-- `x & y` of width `w`. -/
@[expose] def andRules (b : Builder) (w x y : Nat) (k : StateM Builder Nat) : StateM Builder Nat := do
  -- Operands of the result's width, as for `or` and `xor`.
  unless b.width x = w ∧ b.width y = w do return ← k
  if x == y then return x
  andWith b w x y (andWith b w y x k)

/-- The rules of `z | other`, as of `other | z`, as `andWith`. -/
@[expose] def orWith (b : Builder) (w z other : Nat) (k : StateM Builder Nat) :
    StateM Builder Nat := do
  if b.const? z == some 0 then return other
  if b.const? z == some (ones w) then return ← insert (.const w (ones w))
  if b.get z == .gate .not w [other] then return ← insert (.const w (ones w))
  if let .gate .or _ [p, q] := b.get z then
    if (p == other || q == other) && b.width p == w && b.width q == w then return z
  -- Absorption: `(a & b) | b` is `b`.
  if let .gate .and _ [p, q] := b.get z then
    if (p == other || q == other) && b.width p == w && b.width q == w then return other
  k

/-- `x | y` of width `w`, and the scheduler's one-hot merge. -/
@[expose] def orRules (simp : Node → StateM Builder Nat) (b : Builder) (w x y : Nat)
    (k : StateM Builder Nat) : StateM Builder Nat := do
  unless b.width x = w ∧ b.width y = w do return ← k
  if x == y then return x
  orWith b w x y <| orWith b w y x do
    -- Two writes of the same data in the scheduler's one-hot merge
    -- (`HwLog.mergeGated`), which the compiler cannot see as such
    -- across the items of a schedule: `Mux(c, d, 0) | Mux(c', d, 0) →
    -- Mux(c ∨ c', d, 0)`.
    if let .gate .mux _ [c, t, e] := b.get x then
      if let .gate .mux _ [c', t', e'] := b.get y then
        if t == t' && b.const? e == some 0 && b.const? e' == some 0 &&
            b.width c == 1 && b.width c' == 1 then
          let cc ← simp (.gate .or 1 [c, c'])
          return ← simp (.gate .mux w [cc, t, e])
    k

/-- `x ^ y` of width `w`. -/
@[expose] def xorRules (b : Builder) (w x y : Nat) (k : StateM Builder Nat) : StateM Builder Nat := do
  unless b.width x = w ∧ b.width y = w do return ← k
  if b.const? x == some 0 then return y
  if b.const? y == some 0 then return x
  k

/-- A shift `op` of `a` by `s`, of width `w`: by 0, or by a constant
amount of the width or more, which SystemVerilog computes as the IR does
but slang warns of: 0, or copies of the sign bit. -/
@[expose] def shiftRules (simp : Node → StateM Builder Nat) (b : Builder) (op : Op) (w a s : Nat)
    (k : StateM Builder Nat) : StateM Builder Nat := do
  unless b.width a = w do return ← k
  if b.const? s = some 0 then return a
  if let some v := b.const? s then
    if w ≤ v % 2 ^ b.width s then
      match op with
      | .ashr =>
        let sb ← simp (.gate (.slice (w - 1)) 1 [a])
        return ← simp (.gate .sext w [sb])
      | _ => return ← insert (.const w 0)
  k

/-- The rules of a gate by its operator. -/
@[expose] def opRules (simp : Node → StateM Builder Nat) (b : Builder) (op : Op) (w : Nat)
    (args : List Nat) (k : StateM Builder Nat) : StateM Builder Nat := do
  match op, args with
  | .not, [a] =>
    if let .gate .not w' [x] := b.get a then
      if w' = w ∧ b.width x = w then return x
  | .and, [x, y] => return ← andRules b w x y k
  | .or, [x, y] => return ← orRules simp b w x y k
  | .xor, [x, y] => return ← xorRules b w x y k
  | .zext, [a] => if b.width a = w then return a
  | .slice lo, [a] =>
    if lo = 0 ∧ b.width a = w then return a
    if lo ≥ b.width a then return ← insert (.const w 0)
  | .shl, [a, s] | .lshr, [a, s] | .ashr, [a, s] => return ← shiftRules simp b op w a s k
  | .concat, [x, y] =>
    if b.width x = 0 ∧ b.width y = w then return y
    if b.width y = 0 ∧ b.width x = w then return x
  | _, _ => pure ()
  k

/-- The halves of a concatenation: a memory write's address and data. -/
@[expose] def halvesRules (b : Builder) (op : Op) (w : Nat) (args : List Nat)
    (k : StateM Builder Nat) : StateM Builder Nat := do
  match op, args with
  | .slice _, [a] | .zext, [a] =>
    match b.get a with
    | .gate .concat _ [x, y] =>
      unless b.width a = b.width x + b.width y do return ← k
      let lo := match op with
        | .slice lo => lo
        | _ => 0
      if lo = b.width y ∧ w = b.width x then return x
      if lo = 0 ∧ w = b.width y then return y
    | _ => pure ()
  | _, _ => pure ()
  k

/-- A unary gate on a choice of two constants is a choice of two
constants. -/
@[expose] def unaryMuxRules (simp : Node → StateM Builder Nat) (b : Builder) (op : Op) (w : Nat)
    (args : List Nat) (k : StateM Builder Nat) : StateM Builder Nat := do
  match args with
  | [a] =>
    match b.get a with
    | .gate .mux _ [c, t, e] =>
      match b.const? t, b.const? e with
      | some vt, some ve =>
        unless b.width t = b.width a ∧ b.width e = b.width a do return ← k
        match fold op w [(b.width t, vt)], fold op w [(b.width e, ve)] with
        | some ft, some fe =>
          let t' ← insert (.const w ft)
          let e' ← insert (.const w fe)
          return ← simp (.gate .mux w [c, t', e'])
        | _, _ => pure ()
      | _, _ => pure ()
    | _ => pure ()
  | _ => pure ()
  k

/-- A bit selected past its operand's width is 0 (which the printer
writes `1'b0`, as the IR computes it); a comparison of a bit with a
constant is the bit, or its complement. -/
@[expose] def bitRules (simp : Node → StateM Builder Nat) (b : Builder) (op : Op) (w : Nat)
    (args : List Nat) (k : StateM Builder Nat) : StateM Builder Nat :=
  match op, args with
  | .sel, [a, i] =>
    match b.const? i with
    | some v => if w = 1 ∧ b.width a ≤ v % 2 ^ b.width i then insert (.const 1 0) else k
    | none => k
  | .eq, [x, y] =>
    if w = 1 ∧ b.width x = 1 ∧ b.width y = 1 then
      match b.const? y with
      | some v => if v % 2 = 1 then pure x else simp (.gate .not 1 [x])
      | none =>
        match b.const? x with
        | some v => if v % 2 = 1 then pure y else simp (.gate .not 1 [y])
        | none => k
    else k
  | _, _ => k

/-- `x op y`, a conjunction (`v` true) or a disjunction (`v` false) of
one bit, with `y` rewritten where `x` is `v`, or else `x` where `y` is
`v` (`underFacts`): where the operand assumed is not `v`, the gate is that
operand's value whatever the other. One operand at a time, each rewritten
under the other as it was. Else the netlist as it was, and `k`. -/
@[expose] def andOrCtx (simp : Node → StateM Builder Nat) (b : Builder) (op : Op) (v : Bool)
    (x y : Nat) (k : StateM Builder Nat) : StateM Builder Nat := do
  let s ← get
  let y' ← underFacts simp b (b.facts factDepth x v) ctxDepth y
  if y' != y then simp (.gate op 1 [x, y']) else do
    let x' ← underFacts simp b (b.facts factDepth y v) ctxDepth x
    if x' != x then simp (.gate op 1 [x', y]) else do
      set s
      k

/-- The rules of a conjunction or a disjunction of one bit under what
each operand says of the other (`andOrCtx`). -/
@[expose] def ctxRules (simp : Node → StateM Builder Nat) (b : Builder) (op : Op) (w : Nat)
    (args : List Nat) (k : StateM Builder Nat) : StateM Builder Nat :=
  match op, args with
  | .and, [x, y] =>
    if w = 1 ∧ b.width x = 1 ∧ b.width y = 1 then andOrCtx simp b .and true x y k else k
  | .or, [x, y] =>
    if w = 1 ∧ b.width x = 1 ∧ b.width y = 1 then andOrCtx simp b .or false x y k else k
  | _, _ => k

/-- The rules for a gate `n`, `op` of width `w` on `args`, but a choice:
constant folding, then the rules of its operator, the halves of a
concatenation, a unary gate on a choice of constants, bits, and an operand
of a conjunction or a disjunction of one bit under the other. -/
@[expose] def gateRules (simp : Node → StateM Builder Nat) (b : Builder) (n : Node) (op : Op) (w : Nat)
    (args : List Nat) : StateM Builder Nat := do
  let consts := args.filterMap fun a => (b.const? a).map fun v => (b.width a, v)
  if consts.length = args.length then
    match fold op w consts with
    | some v => return ← insert (.const w v)
    | none => pure ()
  opRules simp b op w args (halvesRules b op w args (unaryMuxRules simp b op w args
    (bitRules simp b op w args (ctxRules simp b op w args (insert n)))))

/-- The rules of a gate but a choice that add no node of their own:
constant folding and the identities of `and`, `or` and `xor`. -/
@[expose] def basicGate (b : Builder) (n : Node) (op : Op) (w : Nat) (args : List Nat) :
    StateM Builder Nat :=
  let consts := args.filterMap fun a => (b.const? a).map fun v => (b.width a, v)
  match (if consts.length = args.length then fold op w consts else none) with
  | some v => insert (.const w v)
  | none =>
    match op, args with
    | .and, [x, y] => andRules b w x y (insert n)
    | .or, [x, y] =>
      if b.width x = w ∧ b.width y = w then orWith b w x y (orWith b w y x (insert n)) else insert n
    | .xor, [x, y] => xorRules b w x y (insert n)
    | _, _ => insert n

/-- A node added with no fuel left (`simplify 0`), by the rules that add
no node of their own: a node of no bits is `0`, a constant is truncated, a
choice of two equal branches or by a constant is that branch, and a gate
but a choice as `basicGate` says. So that a node a rule builds at the end
of the fuel, after rewrites under a choice's condition (`underFacts`), is
folded where its operands are constants: `x | 0` and `~(0 | 0)` are not
printed. -/
@[expose] def basic (n : Node) : StateM Builder Nat := do
  let b ← get
  if n.width = 0 then return ← insert (.const 0 0)
  match n with
  | .const w v => insert (.const w (v % 2 ^ w))
  | .gate .mux w [c, t, e] =>
    if b.width c = 1 ∧ b.width t = w ∧ b.width e = w then
      if t == e then pure t else
        match b.const? c with
        | some v => pure (if v % 2 = 1 then t else e)
        | none => insert n
    else insert n
  | .gate op w args => basicGate b n op w args
  | n => insert n

/-- Adds a node, simplified (see the module's documentation); its
position. `fuel` bounds the simplification of the nodes a rule builds;
with none left, a node is added by the rules that build none (`basic`). -/
@[expose] def simplify : Nat → Node → StateM Builder Nat
  | 0, n => basic n
  | fuel + 1, n => do
    let b ← get
    if n.width = 0 then return ← insert (.const 0 0)
    match n with
    | .const w v => insert (.const w (v % 2 ^ w))
    | .gate .mux w [c, t, e] => muxRules (simplify fuel) b n w c t e
    | .gate op w args => gateRules (simplify fuel) b n op w args
    | n => insert n

/-- Adds a node, simplified; its position. -/
@[expose] def mkNode (n : Node) : StateM Builder Nat := simplify 4 n

end Tuna.Verilog

end

@[expose] public section

namespace Tuna.Verilog

open Std (HashMap HashSet)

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
  (seen.getD key []).findSome? fun ⟨_, c', i⟩ =>
    if (Circuit.fastBeq c' c).1 then some i else none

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

/-- Adds a circuit to the netlist, in the context `ctx`, reading each of
its `prev*` wires as `prev` converts it; the position of its node. A
register's read ignores its argument (unit), a register's or memory's
`leafReady` is `1`. A reset level's read is a read of the leaf's state, as
a register's, which the printer names by the reset's port. The compiler
reads nothing of a childless node, whose `Leaf.value` is `0`. -/
def addCircuitWith (leaves : (j : Fin S.length) → Leaf S[j].2) (ctx : Nat) (prev : {τ : Ty} → Circuit S I τ → StateM (Conv S I) Nat) :
    {τ : Ty} → Circuit S I τ → StateM (Conv S I) Nat
  | τ, c =>
    withSeen ctx c <|
      match τ, c with
      | τ, .const v => node (.const τ.width v.toNat)
      | τ, .unop op a => do
        let a ← addCircuitWith leaves ctx prev a
        node (.gate (Op.ofUnop op) τ.width [a])
      | τ, .binop op a b => do
        let a ← addCircuitWith leaves ctx prev a
        let b ← addCircuitWith leaves ctx prev b
        node (.gate (Op.ofBinop op) τ.width [a, b])
      | τ, .mux x t e => do
        let x ← addCircuitWith leaves ctx prev x
        let t ← addCircuitWith leaves ctx prev t
        let e ← addCircuitWith leaves ctx prev e
        node (.gate .mux τ.width [x, t, e])
      | _, .leafValue j m arg => do
        let w := S[j].2.values[m].ret.width
        match (leaves j).kind with
        | .reg _ => node (.reg j w)
        | .mem _ => node (.memRead j w (← addCircuitWith leaves ctx prev arg))
        | .extern _ _ _ => node (.extValue j m w (← addCircuitWith leaves ctx prev arg))
        | .rst _ _ => node (.reg j w)
        | .childless => node (.const w 0)
      | _, .leafReady j m arg => do
        match (leaves j).kind with
        | .extern _ _ _ => node (.extReady j m (← addCircuitWith leaves ctx prev arg))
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
def addIn (leaves : (j : Fin S.length) → Leaf S[j].2) (cv : ClockConv S I) : Nat → {τ : Ty} → Circuit S I τ → StateM (Conv S I) Nat
  | 0, _, c => addCircuitWith leaves cv.base (fun {τ} _ => node (.const τ.width 0)) c
  | k + 1, _, c =>
    match cv.logs[k]? with
    | none => addCircuitWith leaves (cv.base + k + 1) (fun {τ} _ => node (.const τ.width 0)) c
    | some log =>
      addCircuitWith leaves (cv.base + k + 1)
        (fun {τ} w =>
          match τ, w with
          | _, .prevRd j m => addIn leaves cv k ((log j).rd m)
          | _, .prevWr j m => addIn leaves cv k ((log j).wr m)
          | _, .prevData j m => addIn leaves cv k ((log j).data m)
          | τ, _ => node (.const τ.width 0))
        c

/-- Adds a circuit of the leaves' next states of a clock. -/
def addNext (leaves : (j : Fin S.length) → Leaf S[j].2) (cv : ClockConv S I) {τ : Ty} (c : Circuit S I τ) : StateM (Conv S I) Nat :=
  addIn leaves cv cv.logs.size c

end Convert

/-! ## The netlist of a design -/

/-- What a register takes at a tick of its clock in the netlist: the reset
its next value starts with, if any (`Mux(rs, init, e)`, which the printer
makes its `always_ff`'s), the node of its next value without that reset
(`e`), and whether it changes at all (that node is not its own read). A
register on a clock the design does not declare has no reset, its own
read as next value, and does not change. -/
structure RegRoot where
  reset : Option String
  next : Nat
  changes : Bool
  deriving Repr, Inhabited

/-- A memory's write ports in the netlist, as (enable, address, data)
nodes, port 0 first; none for a memory on a clock the design does not
declare, which is never written. -/
structure MemRoot where
  ports : List (Nat × Nat × Nat)
  deriving Repr, Inhabited

/-- An extern's action calls in the netlist, as (enable, argument) nodes,
one per action method in the interface's order; a method on a clock the
design does not declare has the constants `0` (of 1 bit) and `0` (of 0
bits). -/
structure ExternRoot where
  actions : List (Nat × Nat)
  deriving Repr, Inhabited

/-- What a leaf takes at the end of a tick in the netlist. A reset level,
which the tick sets around its circuits, and a childless node take
nothing (`childless`). -/
inductive LeafRoot where
  | reg (r : RegRoot)
  | mem (m : MemRoot)
  | extern (e : ExternRoot)
  | childless
  deriving Repr, Inhabited

/-- A clock's schedule in the netlist: each rule's name and the node of
its `fire`, in schedule order, and the positions of the value and action
methods the schedule calls, in order. -/
structure ClockRoots where
  clock : String
  fires : List (String × Nat)
  values : List Nat
  actions : List Nat
  deriving Repr, Inhabited

/-- The netlist of a design and its roots, without a name in it: its
nodes, each after its operands; what each leaf takes, in scope order
(`LeafRoot`); per value method, in the interface's order, the `ret` and
`ok` nodes of the last stage of any clock that reads it, if one does; per
action method, the `ok` node of the last stage that calls it, if one
does; each clock's schedule, in the order the design declares the
clocks; and per derived reset of the flat module, in its order, its name
and the node of its signal (`derivedSignal`), none for `build`, all of
them for `buildAll`, whose nodes after `build`'s are the signals'.
Everything the printer prints of the design's logic is a node reachable
from these roots. -/
structure Built where
  nodes : Array Node
  leaves : List LeafRoot
  values : List (Option (Nat × Nat))
  actions : List (Option Nat)
  clocks : List ClockRoots
  derived : List (String × Nat) := []
  deriving Inhabited

/-- The circuits of each clock of a compiled design, in the order the
design declares them, with how they are converted (`ClockConv`): the logs
of its stages, and its first context, after those of the clocks before
it (each clock takes one context per stage and one for its leaves' next
states). Each clock's circuits are those of one compilation
(`Compiled.clock`), since circuits of two share nothing in memory. -/
def clockConvs (D : Design) (C : Compiled D) :
    List (String × ClockCircuits C.flat.S D.iface C.flat.leaves × ClockConv C.flat.S D.iface) :=
  (D.clocks.foldl
    (fun (acc : Array (String × ClockCircuits C.flat.S D.iface C.flat.leaves ×
        ClockConv C.flat.S D.iface) × Nat) c =>
      let cc := C.clock c
      let cv : ClockConv C.flat.S D.iface := ⟨(cc.stages.map (·.log)).toArray, acc.2⟩
      (acc.1.push (c, (cc, cv)), acc.2 + cc.stages.length + 1)) (#[], 0)).1.toList

/-- The last of `stages` for which `f` gives something, with its
position. -/
def lastOut {S : Scope} {I : Interface} {α : Type} (stages : List (Stage S I))
    (f : StageOut S I → Option α) : Option (Nat × α) :=
  (stages.foldl (fun (acc : Option (Nat × α) × Nat) s =>
    ((f s.out).map (acc.2, ·) |>.orElse fun _ => acc.1, acc.2 + 1)) (none, 0)).1

/-- Adds what leaf `j`, `l`, takes at the end of a tick to the netlist,
its ports connected to the design's by `σ` (`Body.binds`), given its
next-state circuits on each clock of the design (`none` for another
clock) with how to convert them (`addNext` of the clock). A register's
next value is peeled of a reset it starts with, `Mux(rs, init, e)` with
`rs` the design's reset its reset is connected to (`Circuit.asMux?`,
`asReset?`, `isConst?`), and only `e` converted; one on another clock is
its own read. A memory's ports are converted port 0 first, each enable,
address, data; an extern's enable and argument per action method, in
order, the constant nodes for a method on another clock. -/
def buildLeaf {S : Scope} {I : Interface} (j : Nat) (σ : Binding) :
    {J : Interface} → (l : Leaf J) →
      (String → Option (l.Next S I × ({τ : Ty} → Circuit S I τ → StateM (Conv S I) Nat))) →
      StateM (Conv S I) LeafRoot
  | _, .reg r, nextOf =>
    match nextOf (σ.clock r.clock) with
    | none => do return .reg ⟨none, ← node (.reg j r.ty.width), false⟩
    | some (next, add) => do
      let (reset, next) := match r.reset, next.asMux? with
        | some rs, some (c, t, e) =>
          if c.asReset? = some (σ.reset rs) ∧ t.isConst? = some r.init then
            (some (σ.reset rs), e)
          else (none, next)
        | _, _ => (none, next)
      let n ← add next
      let b := (← get).1
      let changes := match b.get n with
        | .reg k _ => k != j
        | _ => true
      return .reg ⟨reset, n, changes⟩
  | _, .mem m, nextOf => do
    let port (add : {τ : Ty} → Circuit S I τ → StateM (Conv S I) Nat) (p : WritePort S I m) :
        StateM (Conv S I) (Nat × Nat × Nat) := do
      return (← add p.en, ← add p.addr, ← add p.data)
    let ports ← match nextOf (σ.clock m.clock) with
      | some ((p0, p1), add) => do pure [← port add p0, ← port add p1]
      | none => pure []
    return .mem ⟨ports⟩
  | _, .extern _ J _, nextOf => do
    let actions ← (List.finRange J.actions.length).mapM fun k => do
      match nextOf (σ.clock J.actions[k].clock) with
      | some (next, add) => return (← add (next.ports k).en, ← add (next.ports k).arg)
      | none => return (← node (.const 1 0), ← node (.const 0 0))
    return .extern ⟨actions⟩
  | _, .rst _ _, _ => return .childless
  | _, .childless _ _, _ => return .childless

/-- The construction of the netlist of a compiled design (`build`), from
the empty one: every leaf's next state (`buildLeaf`, in scope order), then
per value method, in order, the `ret` and `ok` of the last stage of the
first clock that reads it (`lastOut`; each converted by `addIn` in that
stage's context), per action method its `ok` likewise, then per clock,
each rule's `fire` in its stage's context. -/
def buildM (D : Design) (C : Compiled D) :
    StateM (Conv C.flat.S D.iface)
      (List LeafRoot × List (Option (Nat × Nat)) × List (Option Nat) × List ClockRoots) := do
  let F := C.flat
  let I := D.iface
  let n := F.S.length
  let circuits := clockConvs D C
  let leaves ← (List.finRange n).mapM fun (j : Fin n) =>
    buildLeaf j.val (F.body.binds j) (F.leaves j) fun c =>
      (circuits.lookup c).map fun (cc, cv) => (cc.next j, addNext F.leaves cv)
  let values ← (List.finRange I.values.length).mapM fun m => do
    let found := circuits.findSome? fun (_, cc, cv) =>
      (lastOut cc.stages fun
        | .value m' o => if h : m' = m then some (h ▸ o) else none
        | _ => none).map (cv, ·)
    match found with
    | some (cv, k, o) => return some (← addIn F.leaves cv k o.ret, ← addIn F.leaves cv k o.ok)
    | none => return none
  let actions ← (List.finRange I.actions.length).mapM fun m => do
    let found := circuits.findSome? fun (_, cc, cv) =>
      (lastOut cc.stages fun
        | .action m' ok => if m' = m then some ok else none
        | _ => none).map (cv, ·)
    match found with
    | some (cv, k, ok) => return some (← addIn F.leaves cv k ok)
    | none => return none
  let clocks ← circuits.mapM fun (c, cc, cv) => do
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
    return ({ clock := c, fires, values := vals, actions := acts } : ClockRoots)
  return (leaves, values, actions, clocks)

/-- The netlist of a compiled design and its roots (`Built`, `buildM`):
what the SystemVerilog emitter prints, with the names it chooses, for a
design without derived resets, and the prefix of what it prints for one
with (`buildAll`). -/
def build (D : Design) (C : Compiled D) : Built :=
  let ((leaves, values, actions, clocks), (b, _)) := (buildM D C).run ({}, {})
  { nodes := b.nodes, leaves, values, actions, clocks }

/-- The signal of a derived reset of a flat module, a circuit over its
leaves: its condition compiled as a value method's body without an
argument, from the empty log (`compileAction`), asserted when the
condition succeeds, calls no action method and is the polarity's asserted
level (`DerivedReset.asserted`), and the signal what a port of that
polarity carries: the assertion itself for an active-high reset, its
complement for an active-low one. It reads the state the circuits read,
as a continuous wire of the printed module does at every edge and between
edges. -/
def derivedSignal {I : Interface} (F : FlatModule I) (d : DerivedReset F.S) :
    Circuit F.S I .bool :=
  match compileAction F.leaves HwLog.empty d.cond .nil HwLog.empty (.ofFn fun _ => .zero) .one with
  | (v, ℓ, α, ok) =>
    let ok := Circuit.andS (Circuit.andS ok (HwLog.wf F.leaves HwLog.empty ℓ))
      (Circuit.allS (List.finRange F.S.length) fun j => Circuit.notS (α j))
    match d.polarity with
    | .high => Circuit.andS ok v
    | .low => Circuit.notS (Circuit.andS ok (Circuit.notS v))

/-- The signals of the derived resets of a compiled design's flat module,
in its order, with their names (`derivedSignal`), each converted in the
context of the first stage of the first clock, whose `prev*` wires read
the empty log (`ClockConv.vals`), as the signals do: they read no log. -/
def buildDerivedM (D : Design) (C : Compiled D) :
    StateM (Conv C.flat.S D.iface) (List (String × Nat)) :=
  C.flat.body.derived.mapM fun d => do
    return (d.name, ← addCircuitWith C.flat.leaves 0 (fun {τ} _ => node (.const τ.width 0))
      (derivedSignal C.flat d))

/-- The netlist the SystemVerilog emitter prints: `build`, then the derived
resets' signals appended (`buildDerivedM`, from where `buildM` ends, so
that `build`'s nodes are a prefix of `buildAll`'s), with the signals as
roots (`Built.derived`); `build` itself for a design without derived
resets.
The printer declares the wires of the signals, and the wires they read,
before every other wire (`Verilog.emitBuilt`), so that a wire that reads a
derived reset by its name comes after the wire that defines it. The
appended nodes change none of `build`'s (`Verilog.buildAll_step` and its
kin), and each signal's node is its derived reset's assertion at the
reset's asserted level (`Verilog.buildAll_derived`). -/
def buildAll (D : Design) (C : Compiled D) : Built :=
  let ((leaves, values, actions, clocks), s) := (buildM D C).run ({}, {})
  let (ders, (b, _)) := (buildDerivedM D C).run s
  { nodes := b.nodes, leaves, values, actions, clocks, derived := ders }

/-! ## The netlist the emitter prints: readiness that is 1

An instance of a library extern whose actions accept every call
(`Extern.alwaysReady`, a block RAM) has readiness 1, whatever its state
and argument; but the netlist reads it from the oracle (`Node.extReady`),
for every oracle, and only the printer knew it as `1'b1`, after every rule
had run, so that a rule's `fire` that tests it, `~c | rdy` for a call under
`if c`, stayed `~c | 1'b1`. The netlist the emitter prints is `buildAll`'s
with each such readiness the constant 1 and every node that reads one
added again by `mkNode` (`Built.specialize`), so that the rules see the
constant, after `buildAll`'s nodes, which are left as they are: what it
computes is `buildAll`'s wherever those instances accept every call, which
is what the printed module's instances of the library's modules, whose
readiness is `1'b1`, do. -/

/-- A node with its operands renamed by `m`. -/
def Node.mapArgs (m : Nat → Nat) : Node → Node
  | .gate op w args => .gate op w (args.map m)
  | .memRead j w a => .memRead j w (m a)
  | .extValue j k w a => .extValue j k w (m a)
  | .extReady j k a => .extReady j k (m a)
  | n => n

/-- Whether a node is the readiness of action `k` of leaf `j` with
`ready j k`. -/
def Node.readyIn (ready : Nat → Nat → Bool) : Node → Bool
  | .extReady j k _ => ready j k
  | _ => false

/-- A netlist of the nodes `nodes`, each found again by `insert` at its
position. -/
def Builder.ofNodes (nodes : Array Node) : Builder :=
  { nodes,
    index := (nodes.foldl (fun (acc : HashMap Node Nat × Nat) n => (acc.1.insert n acc.2, acc.2 + 1))
      ({}, 0)).1 }

/-- The copy of node `i` of `nodes`, after the copies `m` of the nodes
before it: the constant 1 for the readiness of action `k` of leaf `j`
where `ready j k`, the node itself if none of its operands was copied, and
otherwise the node on its operands' copies, added by `mkNode`. -/
def specializeStep (ready : Nat → Nat → Bool) (nodes : Array Node) (m : Array Nat)
    (i : Nat) : StateM Builder (Array Nat) := do
  let n := nodes[i]?.getD (.const 0 0)
  let n' := if n.readyIn ready then .const 1 1 else n.mapArgs fun a => m[a]?.getD a
  if n' == n then pure (m.push i) else m.push <$> mkNode n'

/-- The copies of the nodes of `nodes`, in order (`specializeStep`). -/
def specializeNodes (ready : Nat → Nat → Bool) (nodes : Array Node) :
    StateM Builder (Array Nat) :=
  (List.range nodes.size).foldlM (specializeStep ready nodes) #[]

/-- The specialization of `B` (`Built.specialize`): from `B`'s nodes, the
constant `0` of no bits added, then the copies of the nodes
(`specializeNodes`); the constant's position and the copies'. -/
def Built.specializeRun (ready : Nat → Nat → Bool) (B : Built) : (Nat × Array Nat) × Builder :=
  (do
    let z ← insert (.const 0 0)
    let m ← specializeNodes ready B.nodes
    return (z, m)).run (Builder.ofNodes B.nodes)

/-- The position of node `i`'s copy in a specialization of `B` (`run`):
the constant `0` of no bits past `B`'s nodes, which read so in `B`. -/
def Built.copyIn (B : Built) (run : (Nat × Array Nat) × Builder) (i : Nat) : Nat :=
  if i < B.nodes.size then run.1.2[i]?.getD i else run.1.1

/-- The position of node `i` itself in a specialization of `B` (`run`),
which keeps `B`'s nodes: the constant `0` of no bits past them. -/
def Built.keepIn (B : Built) (run : (Nat × Array Nat) × Builder) (i : Nat) : Nat :=
  if i < B.nodes.size then i else run.1.1

/-- A leaf's roots, each node renamed by `f`. -/
def LeafRoot.map (f : Nat → Nat) : LeafRoot → LeafRoot
  | .reg r => .reg { r with next := f r.next }
  | .mem mr => .mem ⟨mr.ports.map fun (en, a, d) => (f en, f a, f d)⟩
  | .extern er => .extern ⟨er.actions.map fun (en, a) => (f en, f a)⟩
  | .childless => .childless

/-- The netlist `B` with the readiness of action `k` of leaf `j` the
constant 1 where `ready j k` (see above): `B`'s nodes, then the copies of
those that read such a readiness (`specializeNodes`); the roots of the
leaves, the methods and the rules on the copies of their nodes
(`Built.copyIn`), and the derived resets' roots on `B`'s own
(`Built.keepIn`), which they read as they were, whatever the oracle. -/
def Built.specialize (ready : Nat → Nat → Bool) (B : Built) : Built :=
  let run := B.specializeRun ready
  let f := B.copyIn run
  { nodes := run.2.nodes
    leaves := B.leaves.map (LeafRoot.map f)
    values := B.values.map (Option.map fun (r, ok) => (f r, f ok))
    actions := B.actions.map (Option.map f)
    clocks := B.clocks.map fun cr => { cr with fires := cr.fires.map fun (n, i) => (n, f i) }
    derived := B.derived.map fun (n, i) => (n, B.keepIn run i) }

end Tuna.Verilog
