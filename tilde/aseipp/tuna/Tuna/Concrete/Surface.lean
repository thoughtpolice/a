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
strings here, to be resolved to positions; types are as written, widths
or bundles (`SType`), which erase to widths; a literal may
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

/-- `a, b and c`, for messages. -/
def listing : List String → String
  | [] => "none"
  | [x] => x
  | xs => ", ".intercalate xs.dropLast ++ " and " ++ xs.getLast!

/-- A type as written: `bits n`, `bool`, `unit`, or a bundle by its name
(`type decoded = { pc : bits 16; … }`), with the width it erases to, the
sum of its fields'. The IR knows only the width (`SType.width`); the
elaborator keeps the bundle to resolve field accesses (`Expr.field`). -/
inductive SType where
  | bits (n : Nat)
  | bool
  | unit
  | bundle (name : String) (width : Nat)
  deriving Inhabited, DecidableEq, Repr

/-- The width the type erases to. -/
def SType.width : SType → Nat
  | .bits n => n
  | .bool => 1
  | .unit => 0
  | .bundle _ w => w

/-- The type as written, for messages. -/
def SType.name : SType → String
  | .bits n => s!"bits {n}"
  | .bool => "bool"
  | .unit => "unit"
  | .bundle b _ => b

/-- A field of a bundle: its name, its type, and its low bit in the
bundle's erasure, the first field the most significant. -/
structure Field where
  name : String
  ty : SType
  lo : Nat
  deriving Inhabited, Repr

/-- A bundle type, `type name = { f : t; … }`: its fields in the order
written, and its width, the sum of theirs. -/
structure Bundle where
  pos : Pos
  name : String
  fields : List Field
  width : Nat
  deriving Inhabited, Repr

/-- A literal: a value and, if the text gives one, a width. `0x2a#8` has the
width 8; `42`, `0x2a` and `0b101` have none, and take it from where they
are used. A binary one where nothing gives a width has as many bits as
digits, `digits`, as in the Kôika paper. `tt` and `skip` are unit's value,
`0` of width 0. -/
structure Lit where
  pos : Pos
  value : Nat
  width : Option Nat
  digits : Option Nat := none
  deriving Inhabited, Repr

/-- The unary operators, with their parameters (`Tuna.Unop`). -/
inductive Unop where
  | not
  | zext (w : Nat)
  | sext (w : Nat)
  | slice (lo len : Nat)
  | «repeat» (k : Nat)
  deriving Inhabited, Repr

/-- The binary operators (`Tuna.Binop`), and `&&` and `||`, which are `&`
and `|` on bool operands (an error on others) at a lower precedence; the
printer never writes them. `sel` is written `a[b]`. -/
inductive Binop where
  | and | or | xor | add | sub | mul | shl | lshr | ashr | concat
  | eq | ult | ule | slt | sle | sel | land | lor
  deriving Inhabited, DecidableEq, Repr

/-- The symbol a binary operator is written with: comparisons say whether
they are unsigned (`<u`) or signed (`<s`); `>>` shifts in zeroes and `>>>`
copies of the sign bit; `++` concatenates. `sel` is written `a[b]`, and
its symbol, `[]`, is only for messages. -/
def Binop.symbol : Binop → String
  | .and => "&" | .or => "|" | .xor => "^" | .add => "+" | .sub => "-" | .mul => "*"
  | .shl => "<<" | .lshr => ">>" | .ashr => ">>>" | .concat => "++" | .eq => "=="
  | .ult => "<u" | .ule => "<=u" | .slt => "<s" | .sle => "<=s" | .sel => "[]"
  | .land => "&&" | .lor => "||"

/-- The operators written infix, between their operands with their
`symbol`: all but `sel`. -/
def Binop.infix : List Binop :=
  [.and, .or, .xor, .add, .sub, .mul, .shl, .lshr, .ashr, .concat, .eq, .ult, .ule, .slt, .sle,
   .land, .lor]

/-- The infix operators by precedence, the tightest first, every one of them
left-associative: the one table the parser reads by and the printer prints
by. Besides the operators of `Binop.infix` there are `!=`, `not (a == b)`,
and `>u`, `>=u`, `>s` and `>=s`, which are `<u`, `<=u`, `<s` and `<=s`
with their operands swapped (the parser's `Parse.infixOp`). Unary
operators, calls, `a[b]`, literals, variables and parenthesized actions
bind tighter than all of them. -/
def precedence : List (List String) :=
  [["*"], ["+", "-"], ["<<", ">>", ">>>"], ["++"],
   ["==", "!=", "<u", "<=u", ">u", ">=u", "<s", "<=s", ">s", ">=s"],
   ["&"], ["^"], ["|"], ["&&"], ["||"]]

/-- The precedence of an infix symbol, if it is one: the higher, the
tighter, from 1 for `||` to 10 for `*`. -/
def infixPrec? (s : String) : Option Nat :=
  (precedence.findIdx? (·.contains s)).map (precedence.length - ·)

/-- The precedence of what is not an infix operation: tighter than any
(`infixPrec?`). -/
def atomPrec : Nat := precedence.length + 1

/-- The precedence of a binary operator (`precedence`); `sel`, written
`a[b]`, binds as tightly as an atom. -/
def Binop.prec (op : Binop) : Nat := (infixPrec? op.symbol).getD atomPrec

/-- Whether the operator's operands have one type, so that one operand's
type gives the other's: the arithmetic and bitwise operators and the
comparisons. -/
def Binop.sameWidth : Binop → Bool
  | .and | .or | .xor | .add | .sub | .mul | .eq | .ult | .ule | .slt | .sle | .land | .lor => true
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
  /-- `(e : t)`: `e` at the type `t`, whose width it has; a bundle's
  constructor is one too (`Parse.atom`). -/
  | ascribe (pos : Pos) (e : Expr) (ty : SType)
  /-- `e.f`, a field of a value of a bundle type, at the field's name: the
  slice of `e` that holds it (`Elab.elabExpr`). `x.f` and `q.m.f` are read
  as calls (`call`), and the elaborator tells them apart. -/
  | field (pos : Pos) (e : Expr) (name : String)
  /-- What a `match` without a default (`| _ =>`) does when no arm matches,
  at the `match`: `skip`, so its arms must be of type `unit`, which the
  elaborator says if they are not. -/
  | unmatched (pos : Pos)
  deriving Inhabited, Repr

/-- Where the action starts (an infix operation: where its operator is). -/
def Expr.pos : Expr → Pos
  | .lit l => l.pos
  | .var p _ | .abort p | .let_ p .. | .seq p .. | .ite p .. | .unop p .. | .binop p .. => p
  | .call p .. | .call1 p .. | .call2 p .. | .ascribe p .. | .unmatched p | .field p .. => p

/-- Every name the action uses or binds as a variable, with repeats: what a
variable that the parser introduces (`Parse.matchExpr`) must not be
called. -/
def Expr.vars : Expr → List String
  | .var _ x => [x]
  | .let_ _ x e b => x :: e.vars ++ b.vars
  | .seq _ a b | .binop _ _ a b | .call2 _ _ _ a b => a.vars ++ b.vars
  | .ite _ c t e => c.vars ++ t.vars ++ e.vars
  | .unop _ _ a | .call1 _ _ _ a | .ascribe _ a _ | .field _ a _ => a.vars
  | .call _ inst _ => [(inst.splitOn ".").headD ""]
  | .lit _ | .abort _ | .unmatched _ => []

/-- `value name : arg -> ret @clock`. -/
structure ValueSig where
  pos : Pos
  name : String
  arg : SType
  ret : SType
  clock : String
  deriving Inhabited, Repr

/-- `action name : arg @clock`. -/
structure ActionSig where
  pos : Pos
  name : String
  arg : SType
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

/-- `reset name : kind [low] @clock = body`, a derived reset of the
module: a reset of its reset namespace computed from the condition
`body`, a method body without an argument (see "Modules" in
`notes/design.md`). -/
structure DerivedReset where
  pos : Pos
  name : String
  kind : ResetKind
  polarity : Polarity
  clock : String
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
from address 0 on, the ones not listed holding 0; a value for every entry
but those listed by address, each with where its address is; or the image
in a file, `file "rom.hex"`, by its path relative to the design file's
directory (`Tuna.MemFile`). -/
inductive MemInit where
  | all (l : Lit)
  | entries (pos : Pos) (ls : List Lit)
  | sparse (default : Lit) (entries : List (Pos × Nat × Lit))
  | file (pos : Pos) (path : String)
  deriving Inhabited, Repr

/-- An argument of an extern instance, as written: a number, or an image,
written as a memory's contents are (`MemInit`), whose widths the extern
gives. -/
inductive ExternArg where
  | nat (pos : Pos) (n : Nat)
  | image (pos : Pos) (init : MemInit)
  deriving Inhabited, Repr

/-- A port of a module, as its header writes it (`@(clk, rst : sync
@clk, rst_n : async low @clk)`): a clock port, or a reset port of a kind
and a polarity (`high` unless written) on a clock port of the same list. -/
inductive Port where
  | clock (pos : Pos) (name : String)
  | reset (pos : Pos) (name : String) (kind : ResetKind) (polarity : Polarity) (clock : String)
  deriving Inhabited, Repr

/-- Where the port is written. -/
def Port.pos : Port → Pos
  | .clock p _ | .reset p .. => p

/-- The port's name. -/
def Port.name : Port → String
  | .clock _ n | .reset _ n .. => n

/-- How an instance is connected to the ports of the module it is in, as
written after its interface (`@(clk, rst)`): a name of the enclosing
module's ports for each of the instance's, positionally, clocks then
resets, each with where it is written. -/
abbrev Binding := List (Pos × String)

/-- An instance declaration, a module of the tree: a register, a memory, an
extern (its instance name, the name its oracle knows it by, its interface,
the ports of the enclosing module it is connected to, clocks then resets,
and its arguments, by name, in the order written: `= contents` is the
argument `image`, then `with name = value` each other), the level of a
reset port of the enclosing module (`reset name = rst`, the only way a
module reads a reset, as `name.asserted`), or a module with its ports, its
interface, how its ports are connected to the enclosing module's (none for
the top module, whose ports are the design's), and its instances, rules,
methods, schedules and derived resets, each kind in the order written. -/
inductive Module where
  | reg (pos : Pos) (name : String) (ty : SType) (clock : String) (init : Lit)
      (reset : Option String)
  | mem (pos : Pos) (name : String) (addr data : Nat) (clock : String) (init : MemInit)
  | extern (pos : Pos) (name ext : String) (iface : Iface) (binding : Binding)
      (args : List (Pos × String × ExternArg))
  | rst (pos : Pos) (name reset : String)
  | node (pos : Pos) (name : String) (ports : List Port) (iface : Iface) (binding : Binding)
      (children : List Module) (rules : List Rule) (methods : List Method)
      (schedules : List Schedule) (derived : List DerivedReset)
  deriving Inhabited, Repr

/-- Where the declaration starts. -/
def Module.pos : Module → Pos
  | .reg p .. | .mem p .. | .extern p .. | .rst p .. | .node p .. => p

/-- The instance name the declaration gives. -/
def Module.name : Module → String
  | .reg _ n .. | .mem _ n .. | .extern _ n .. | .rst _ n .. | .node _ n .. => n

/-- The image files the declaration and those inside it name (`file
"rom.hex"`), by the path as written, in the order written. -/
def Module.imagePaths : Module → List String
  | .mem _ _ _ _ _ (.file _ path) => [path]
  | .extern _ _ _ _ _ args => args.filterMap fun
    | (_, _, .image _ (.file _ path)) => some path
    | _ => none
  | .node _ _ _ _ _ children _ _ _ _ => children.flatMap fun c => c.imagePaths
  | _ => []

/-- A design: its name, its bundle types, and its top module, whose ports
are the design's clocks and resets, in which the named modules it defines
are instantiated (`Parse.designP`). -/
structure Design where
  pos : Pos
  name : String
  bundles : List Bundle := []
  top : Module
  deriving Inhabited, Repr

/-- The image files the design names, by the path as written, each once,
in the order written: what the driver reads before it elaborates the
design (`Driver.filesToRead`). -/
def Design.imagePaths (d : Design) : List String := d.top.imagePaths.eraseDups

end Tuna.Surface
