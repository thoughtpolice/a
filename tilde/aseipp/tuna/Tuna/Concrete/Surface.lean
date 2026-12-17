-- SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
-- SPDX-License-Identifier: Apache-2.0

module

public import Tuna.IR.Types

/-!
# The surface syntax

What `Tuna.Parse` makes of a design written in the concrete syntax, before
`Tuna.Elab` checks it and builds the typed IR: the same constructs as the
IR, but untyped and named. (It is the surface of the IR's own syntax, not
the richer surface language of a front end, which stays out of the
core.) Instances, methods, rules and variables are
strings here, to be resolved to positions; types are widths; a literal may
lack a width, to be taken from where it is used; and every node that an
error can be about carries the position of its first token (an infix
operation, of its operator). The section "Concrete syntax" of
`notes/design.md` has the grammar.
-/

@[expose] public section

namespace Tuna.Surface

/-- A position in a source text: a line and a column, both counted from 1,
the column in characters. -/
structure Pos where
  line : Nat
  col : Nat
  deriving Inhabited, DecidableEq, Repr

/-- What is wrong with a source text, and where: a parse error or an
elaboration error. -/
structure Error where
  pos : Pos
  msg : String
  deriving Inhabited, DecidableEq, Repr

/-- `line:col: message`, as compilers print it after a file name. -/
def Error.toString (e : Error) : String := s!"{e.pos.line}:{e.pos.col}: {e.msg}"

/-- A literal: a value and, if the text gives one, a width. `0x2a#8` has the
width 8 and `0b101` the three of its digits; `42` and `0x2a` have none, and
take it from where they are used. `tt` and `skip` are unit's value, `0` of
width 0. -/
structure Lit where
  pos : Pos
  value : Nat
  width : Option Nat
  deriving Inhabited, Repr

/-- The unary operators, with their parameters (`Tuna.Unop`). -/
inductive Unop where
  | not
  | zext (w : Nat)
  | sext (w : Nat)
  | slice (lo len : Nat)
  | «repeat» (k : Nat)
  deriving Inhabited, Repr

/-- The binary operators (`Tuna.Binop`). `sel` is written `a[b]`. -/
inductive Binop where
  | and | or | xor | add | sub | mul | shl | lshr | ashr | concat
  | eq | ult | ule | slt | sle | sel
  deriving Inhabited, DecidableEq, Repr

/-- The symbol a binary operator is written with: comparisons say whether
they are unsigned (`<u`) or signed (`<s`); `>>` shifts in zeroes and `>>>`
copies of the sign bit; `++` concatenates. `sel` is written `a[b]`, and
its symbol, `[]`, is only for messages. -/
def Binop.symbol : Binop → String
  | .and => "&" | .or => "|" | .xor => "^" | .add => "+" | .sub => "-" | .mul => "*"
  | .shl => "<<" | .lshr => ">>" | .ashr => ">>>" | .concat => "++" | .eq => "=="
  | .ult => "<u" | .ule => "<=u" | .slt => "<s" | .sle => "<=s" | .sel => "[]"

/-- The operators written infix, between their operands with their
`symbol`: all but `sel`. -/
def Binop.infix : List Binop :=
  [.and, .or, .xor, .add, .sub, .mul, .shl, .lshr, .ashr, .concat, .eq, .ult, .ule, .slt, .sle]

/-- Whether the operator's operands have one type, so that one operand's
type gives the other's: the arithmetic and bitwise operators and the
comparisons. -/
def Binop.sameWidth : Binop → Bool
  | .and | .or | .xor | .add | .sub | .mul | .eq | .ult | .ule | .slt | .sle => true
  | _ => false

/-- An action: a statement or an expression, as written. A call names an
instance (a dotted path in a flattened design, `q.tok`) and a method, and
has no argument, one, or two that are concatenated, `rf.wr0(a, d)`. An
`if` without `else` has `skip` for its else branch. -/
inductive Expr where
  | lit (l : Lit)
  | var (pos : Pos) (name : String)
  | abort (pos : Pos)
  | let_ (pos : Pos) (x : String) (e body : Expr)
  | seq (pos : Pos) (a b : Expr)
  | ite (pos : Pos) (c t e : Expr)
  | unop (pos : Pos) (op : Unop) (a : Expr)
  | binop (pos : Pos) (op : Binop) (a b : Expr)
  | call (pos : Pos) (inst meth : String)
  | call1 (pos : Pos) (inst meth : String) (arg : Expr)
  | call2 (pos : Pos) (inst meth : String) (hi lo : Expr)
  /-- `(e : bits w)`: `e` at the type `bits w`. -/
  | ascribe (pos : Pos) (e : Expr) (width : Nat)
  deriving Inhabited, Repr

/-- Where the action starts (an infix operation: where its operator is). -/
def Expr.pos : Expr → Pos
  | .lit l => l.pos
  | .var p _ | .abort p | .let_ p .. | .seq p .. | .ite p .. | .unop p .. | .binop p .. => p
  | .call p .. | .call1 p .. | .call2 p .. | .ascribe p .. => p

/-- `value name : arg -> ret @clock`, the types as widths. -/
structure ValueSig where
  pos : Pos
  name : String
  arg : Nat
  ret : Nat
  clock : String
  deriving Inhabited, Repr

/-- `action name : arg @clock`. -/
structure ActionSig where
  pos : Pos
  name : String
  arg : Nat
  clock : String
  deriving Inhabited, Repr

/-- An interface: its value methods and its action methods, each in the
order written. -/
structure Iface where
  pos : Pos
  values : List ValueSig
  actions : List ActionSig
  deriving Inhabited, Repr

/-- `rule name @clock = body`. -/
structure Rule where
  pos : Pos
  name : String
  clock : String
  body : Expr
  deriving Inhabited, Repr

/-- `method name(param) = body`; the interface says whether it is a value
or an action method. -/
structure Method where
  pos : Pos
  name : String
  param : String
  body : Expr
  deriving Inhabited, Repr

/-- An item of a schedule: a rule by its name, `inst q`, `value m` or
`action m`. -/
inductive SchedItem where
  | rule (pos : Pos) (name : String)
  | inst (pos : Pos) (name : String)
  | value (pos : Pos) (name : String)
  | action (pos : Pos) (name : String)
  deriving Inhabited, Repr

/-- `schedule clock = [items]`. -/
structure Schedule where
  pos : Pos
  clock : String
  items : List SchedItem
  deriving Inhabited, Repr

/-- A memory's initial contents: one value for every entry; the entries
from address 0 on, the ones not listed holding 0; or a value for every
entry but those listed by address, each with where its address is. -/
inductive MemInit where
  | all (l : Lit)
  | entries (pos : Pos) (ls : List Lit)
  | sparse (default : Lit) (entries : List (Pos × Nat × Lit))
  deriving Inhabited, Repr

/-- An instance declaration, a module of the tree: a register, a memory, an
extern (its instance name and the name its oracle knows it by), or a module
with its instances, rules, methods and schedules, each kind in the order
written. -/
inductive Module where
  | reg (pos : Pos) (name : String) (width : Nat) (clock : String) (init : Lit)
      (reset : Option String)
  | mem (pos : Pos) (name : String) (addr data : Nat) (clock : String) (init : MemInit)
  | extern (pos : Pos) (name ext : String) (iface : Iface)
  | node (pos : Pos) (name : String) (iface : Iface) (children : List Module) (rules : List Rule)
      (methods : List Method) (schedules : List Schedule)
  deriving Inhabited, Repr

/-- Where the declaration starts. -/
def Module.pos : Module → Pos
  | .reg p .. | .mem p .. | .extern p .. | .node p .. => p

/-- The instance name the declaration gives. -/
def Module.name : Module → String
  | .reg _ n .. | .mem _ n .. | .extern _ n .. | .node _ n .. => n

/-- `clock name`. -/
structure Clock where
  pos : Pos
  name : String
  deriving Inhabited, Repr

/-- `reset name : sync @clock` or `async`. -/
structure Reset where
  pos : Pos
  name : String
  kind : ResetKind
  clock : String
  deriving Repr

/-- A design: its name, clocks and resets, and its top module. -/
structure Design where
  pos : Pos
  name : String
  clocks : List Clock
  resets : List Reset
  top : Module
  deriving Inhabited, Repr

end Tuna.Surface
