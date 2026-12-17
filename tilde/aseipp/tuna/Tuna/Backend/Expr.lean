-- SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
-- SPDX-License-Identifier: Apache-2.0

module

public import Tuna.Backend.Netlist

/-!
# The expressions the emitter prints

Between the netlist (`Tuna.Backend.Netlist`, proved to compute what the
circuits do) and the SystemVerilog text stands an expression tree: a node
of the netlist unfolds to the tree of the gates it reads, down to the
nodes that have a name of their own in the module (a wire, an output, the
result of an extern call: `Expr.ref`) and to the atoms the printer writes
as themselves (a constant, a register, an input, a reset). Each wire of
the module is the unfolding of its node's own gate (`Expr.define`), and
each root (a register's next value, a memory's or an extern's port, an
output, a rule's `fire`) the unfolding of its node (`Expr.ofNode`). The
printer (`Tuna.Backend.Verilog`) only formats these trees; what they mean
(`Expr.eval`) and that every unfolding means its node
(`Tuna.Proofs.NetlistExpr`) are proved, so that the trust left in the
text is the formatting of an expression and the scaffolding of registers,
memories and instances.

Which nodes have a name is the printer's choice (`named`, which
`Verilog.plan` makes with the trees): a node used more than once, read by
a part-select, an arithmetic shift, or a root, and the result of an
extern call. The unfolding takes any choice, and means its node under any
of them. Whether a tree prints as an operand without parentheses is
`Expr.atomic`, as `Node.atomic` is of a node.
-/

@[expose] public section

namespace Tuna.Verilog

/-- An expression of the module: the unfolding of a node of the netlist
(`Expr.ofNode`). A constant of a width; a gate on the unfoldings of its
operands; a memory read at an address; a register, an input, an input's
enable or a reset, as the printer names them; or a node that has a name
of its own, read by it (`ref`), with the node's width. -/
inductive Expr where
  | const (w v : Nat)
  | gate (op : Op) (w : Nat) (args : List Expr)
  | memRead (j w : Nat) (addr : Expr)
  | reg (j w : Nat)
  | inputArg (m w : Nat)
  | inputEn (m : Nat)
  | inputActArg (m w : Nat)
  | inputReset (rs : String)
  | ref (i w : Nat)
  deriving Repr, Inhabited

namespace Expr

/-- The width of an expression's value: the node's. -/
def width : Expr → Nat
  | const w _ | gate _ w _ | memRead _ w _ | reg _ w | inputArg _ w | inputActArg _ w | ref _ w => w
  | inputEn _ | inputReset _ => 1

/-- Whether an expression prints as text that needs no parentheses as an
operand (`Expr.print`, `Tuna.Backend.Verilog`), as `Node.atomic` says of a
node: a part-select, a concatenation, a complement, a memory read, and an
atom or a name. -/
def atomic : Expr → Bool
  | gate .not _ _ | gate .zext _ _ | gate .sext _ _ | gate (.slice _) _ _ | gate (.repeat _) _ _
  | gate .concat _ _ | gate .sel _ _ => true
  | gate _ _ _ => false
  | _ => true

/-- The unfolding of node `i` of the netlist `b`, read by name if `named`
says it has one (`ref`), else its gate on the unfoldings of its operands,
a memory read on the unfolding of its address, or the atom it is; an
extern's value call or readiness is read by name whatever `named` says,
since its result is a wire of the instance. `fuel` bounds the depth,
which the netlist's order already bounds: a node's operands come before
it, so `i + 1` suffices. -/
def ofNode (b : Builder) (named : Nat → Bool) : Nat → Nat → Expr
  | 0, i => ref i (b.width i)
  | fuel + 1, i =>
    if named i then ref i (b.width i)
    else
      match b.get i with
      | .const w v => const w v
      | .gate op w args => gate op w (args.map (ofNode b named fuel))
      | .memRead j w a => memRead j w (ofNode b named fuel a)
      | .reg j w => reg j w
      | .inputArg m w => inputArg m w
      | .inputEn m => inputEn m
      | .inputActArg m w => inputActArg m w
      | .inputReset rs => inputReset rs
      | .extValue _ _ w _ => ref i w
      | .extReady _ _ _ => ref i 1

/-- The expression that defines node `i` as a wire: its own gate or memory
read on the unfoldings of its operands, whatever `named` says of `i`
itself; an atom as itself. -/
def define (b : Builder) (named : Nat → Bool) (fuel : Nat) (i : Nat) : Expr :=
  match b.get i with
  | .gate op w args => gate op w (args.map (ofNode b named fuel))
  | .memRead j w a => memRead j w (ofNode b named fuel a)
  | _ => ofNode b named (fuel + 1) i

end Expr

end Tuna.Verilog
