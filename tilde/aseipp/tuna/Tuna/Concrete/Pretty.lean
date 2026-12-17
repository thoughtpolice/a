-- SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
-- SPDX-License-Identifier: Apache-2.0

module

public import Tuna.Semantics.Force
public import Tuna.Concrete.Surface
public import Tuna.Concrete.MemFile

/-!
# A concrete syntax

A printer for Tuna programs, close to the syntax of the Kôika paper
(Bourgeat et al., *The Essence of Bluespec*, PLDI 2020): registers with
`rd0`/`wr0` and `rd1`/`wr1`, `let x = e in body`, `a; b`, `if c then t
else e`, `abort`, infix operators, method calls written `q.enq(v)`, and
`rule` and `schedule` declarations. A memory is read as `rf.rd0(a)` and
written as `rf.wr0(a, d)`: an action call whose argument is a
concatenation prints its two operands as two arguments, the first the
high bits. Instances, methods and variables are printed by name: the
scope names the instances and their methods, and a variable is the name
its binder gave it (`Var.name`). A binder that would hide a variable of
the same name is printed with a suffix, `x_1`, so the names always
resolve to the right binders.

The layout follows the paper's. A rule's or method's body is a block of
statements, one per line, and a `let` breaks after `in`. A branch of an
`if` that is a statement itself (a sequence, a `let` or another `if`) is a
block indented under its `then` or `else`, except that an `else` whose
branch is an `if` chains as `else if`; an `if` whose branches are
expressions stays on one line when it fits, and otherwise starts `else` on
the next line. Indentation therefore shows where a branch ends, as in the
paper. Expressions are written on one line and break only when they are
longer than the page; an infix operation that is an operand of another is
in parentheses only where the precedence the parser reads by
(`Surface.precedence`) needs them, and a statement where an expression is
expected always is.

A module is `module name @(ports) : iface`, its clock and reset ports
then its methods, and lists its instances in the order of its scope,
which is what positions refer to, then its rules, its methods and a
schedule per clock port; a sub-module is printed in full where it is
instantiated, its header followed by how its ports are connected to its
parent's, `@(clk, rst)`, as an extern's is. Every level of a reset is
declared, `reset lvl = rst`. A memory's
initial contents are one value when every entry holds it, and otherwise
its entries, or its most common value and the entries that differ,
whichever is shorter (`Mem.prettyInit`).

The output is also the input of `Tuna.Parse`, and printing what it parses
gives the text back (the section "Concrete syntax" of `notes/design.md`).
That is why statements are always laid out one per line, with breaks
that no enclosing group can flatten (`hardLine`): only expressions wrap,
and the layout of statements is what says where a block ends. It is also
why an action whose type the parser cannot infer from it alone, an
`abort` whose type no position determines, is written with its type,
`(abort : bits 8)` (`Action.synth`).

Everything is built with `Std.Format`, so the output is deterministic and
wraps at the width it is rendered at: `Design.toString` renders at 80
columns.

Also here: `Failure.format`, `Fired.format` and `TickOut.format`, the
readable forms of what a run reports.
-/

@[expose] public section

namespace Tuna

open Std (Format)

/-- `xs` in runs of `n` (`n > 0`), the last one shorter if `n` does not
divide its length, in linear time: how the backends lay a memory's long
contents out, a number of items a line. -/
def chunks {α : Type} (n : Nat) (xs : List α) : List (List α) :=
  let (done, cur, _) := xs.foldl (init := ((#[] : Array (List α)), ([] : List α), 0))
    fun (done, cur, k) x =>
      if k + 1 = n then (done.push (x :: cur).reverse, [], 0) else (done, x :: cur, k + 1)
  (if cur.isEmpty then done else done.push cur.reverse).toList

/-- The lines `ls` as one text, each ended by a newline: how the backends
and the program put their output together. -/
def joinLines (ls : List String) : String := String.join (ls.map (· ++ "\n"))

/-! ## Types and values -/

/-- A type as it is written (`Ty.name`): `bits 8`, and `unit` for
`bits 0`. -/
def Ty.pretty (τ : Ty) : Format := τ.name

/-- A value as a literal: Lean's `BitVec` notation, `0x2a#8` (as many
hexadecimal digits as the width needs, then the width), and `tt` for
unit's one value, which has no digits. -/
def Ty.prettyValue (τ : Ty) (v : τ.denote) : Format :=
  if τ.width = 0 then "tt" else repr v

/-! ## Operators -/

/-- The parameters of a unary operator, written between brackets after its
name: `zext[8]`, `slice[4,4]`. -/
def Unop.params {σ τ : Ty} : Unop σ τ → List Nat
  | .not => []
  | .zext w => [w]
  | .sext w => [w]
  | .slice lo len => [lo, len]
  | .repeat k => [k]

/-- A unary operator applied to an operand already printed: `not(a)`,
`zext[8](a)`, `slice[4,4](a)`. -/
def Unop.pretty {σ τ : Ty} (op : Unop σ τ) (a : Format) : Format :=
  let params :=
    match op.params with
    | [] => ""
    | ps => "[" ++ ",".intercalate (ps.map toString) ++ "]"
  Format.text (op.name ++ params ++ "(") ++ Format.nest 2 a ++ ")"

/-- The operator as the concrete syntax writes it, without its widths
(`Surface.Binop`). -/
def Binop.toSurface {σ₁ σ₂ τ : Ty} : Binop σ₁ σ₂ τ → Surface.Binop
  | .and => .and | .or => .or | .xor => .xor | .add => .add | .sub => .sub | .mul => .mul
  | .shl => .shl | .lshr => .lshr | .ashr => .ashr | .concat => .concat | .eq => .eq
  | .ult => .ult | .ule => .ule | .slt => .slt | .sle => .sle | .sel => .sel

/-- A binary operator's infix symbol (`Surface.Binop.symbol`). `sel` is
written `a[b]` instead (`Binop.isSel`), and its symbol here is only a
fallback. -/
def Binop.symbol {σ₁ σ₂ τ : Ty} (op : Binop σ₁ σ₂ τ) : String := op.toSurface.symbol

/-- Whether the operator is `sel`, which is printed as indexing, `a[b]`. -/
def Binop.isSel {σ₁ σ₂ τ : Ty} : Binop σ₁ σ₂ τ → Bool
  | .sel => true
  | _ => false

/-- Whether the operator's operands have one type, so that the parser
can take one operand's type from the other's (`Surface.Binop.sameWidth`). -/
def Binop.sameWidth {σ₁ σ₂ τ : Ty} (op : Binop σ₁ σ₂ τ) : Bool := op.toSurface.sameWidth

/-- Whether the operator is `concat`, which an action call's argument
prints as two arguments, `rf.wr0(a, d)`. -/
def Binop.isConcat {σ₁ σ₂ τ : Ty} : Binop σ₁ σ₂ τ → Bool
  | .concat => true
  | _ => false

/-! ## Variables -/

namespace Var

/-- The variable's de Bruijn index: 0 for the innermost binder. -/
def index : {Γ : Ctx} → {τ : Ty} → Var Γ τ → Nat
  | _, _, .here => 0
  | _, _, .there v => v.index + 1

/-- The name the variable's binder gave it, found by walking the variable
to its binder in the context. -/
def name : {Γ : Ctx} → {τ : Ty} → Var Γ τ → String
  | _, _, @Var.here _ x _ => x
  | _, _, .there v => v.name

end Var

/-- `x` if it is not `taken`, and otherwise `x_k` for the least `k ≥ 1`
that is not: the name a new binder is printed with, so that it hides
nothing, and how the SystemVerilog names what it declares. `count` bounds
how many names are taken, so that one of `x_1` to `x_(count + 1)` is
free. -/
def freshName (x : String) (taken : String → Bool) (count : Nat) : String :=
  if taken x then go 1 count else x
where
  /-- The first of `x_k`, …, `x_(k + fuel - 1)` that is not taken, else
  `x_(k + fuel)`. -/
  go (k : Nat) : Nat → String
    | 0 => s!"{x}_{k}"
    | fuel + 1 => if taken s!"{x}_{k}" then go (k + 1) fuel else s!"{x}_{k}"

/-! ## Actions -/

/-- A line break that no group flattens: a newline at the current
indentation. Statements are separated by these, so a statement never
shares a line with the next one, even inside an expression. -/
def hardLine : Format := Format.text "\n"

/-- `(f : τ)`: an action printed as `f`, with its type. -/
def ascribed (f : Format) (τ : Ty) : Format := Format.paren (f ++ " : " ++ τ.pretty)

namespace Action

variable {S : Scope}

/-- Where an action is printed, which decides whether it needs parentheses
and whether it is laid out as statements. -/
inductive Pos where
  /-- A statement: a rule's or method's body, a branch of an `if`, an item
  of a sequence, the body of a `let`. -/
  | stmt
  /-- Between delimiters that end it: a value call's argument, a unary
  operator's operand, the index of `sel`. -/
  | arg
  /-- An action call's argument: as `arg`, except that a concatenation is
  printed as its two operands, separated by a comma. This is how a
  memory's write reads, `rf.wr0(a, d)` for `rf.wr0(a ++ d)`. -/
  | args
  /-- A condition, or the value a `let` binds: statements are put in
  parentheses, operations are not. -/
  | inner
  /-- An operand of an infix operator that binds with the precedence `prec`
  or tighter (`Surface.precedence`): statements, and infix operations of a
  lower precedence, are put in parentheses. -/
  | operand (prec : Nat)
  deriving DecidableEq

/-- Whether the position is an operand of an infix operator. -/
def Pos.isOperand : Pos → Bool
  | .operand _ => true
  | _ => false

/-- Whether an infix operation of precedence `prec` is put in parentheses at
`p`: as an operand that needs a tighter one. -/
def Pos.parens (p : Pos) (prec : Nat) : Bool :=
  match p with
  | .operand q => prec < q
  | _ => false

/-- Whether the action is a `let_`, a `seq` or an `ite`, the forms laid out
as statements. -/
def isStmt {Γ : Ctx} {τ : Ty} : Action S Γ τ → Bool
  | .let_ .. | .seq .. | .ite .. => true
  | _ => false

/-- Whether the action is a `let_`, whose body extends to the end of the
statements it is printed among. -/
def isLet {Γ : Ctx} {τ : Ty} : Action S Γ τ → Bool
  | .let_ .. => true
  | _ => false

/-- Whether the action is an `ite`, which an `else` can chain to. -/
def isIte {Γ : Ctx} {τ : Ty} : Action S Γ τ → Bool
  | .ite .. => true
  | _ => false

/-- Whether the action is `skip`: a constant of type `unit`. An `if` whose
`else` is `skip` is printed without it, and a call whose argument is
`skip` without the argument. -/
def isSkip : {Γ : Ctx} → {τ : Ty} → Action S Γ τ → Bool
  | _, τ, .const _ => τ.width == 0
  | _, _, _ => false

/-- `f` in parentheses if `b`. -/
def parenIf (b : Bool) (f : Format) : Format :=
  if b then Format.paren f else f

/-- Whether the parser can tell the action's type from the action alone:
everything but `abort` and statements that end in one (an `if` both of
whose branches do). Where the elaborator needs an operand's type without
a position to give it, the operand of a unary operator, the value a
`let` binds, one of the two operands of an operator whose operands have
one type, and both of the others, an action that does not synthesize is
printed with its type (`ascribed`). This is `Elab.synth` for what the
printer prints. -/
def synth : {Γ : Ctx} → {τ : Ty} → Action S Γ τ → Bool
  | _, _, .abort => false
  | _, _, .let_ _ _ body => body.synth
  | _, _, .seq _ b => b.synth
  | _, _, .ite _ t e => t.synth || e.synth
  | _, _, _ => true

/-- Prints an action at the position `p`, with `names` the names the
variables of `Γ` are printed with, innermost first (see `freshName`).
Statements:

- `let x = e in` and the body on the next line;
- `a;` and `b` on the next line, so a sequence is one statement per line;
  a `let` before the `;` is in parentheses, since its body runs to the end
  of the statements it is among;
- `if c then t else e`, on one line if `t` and `e` are not statements and
  it fits; otherwise `if c then t` and `else e` on lines of their own,
  with a branch that is a statement indented below them, and `else if`
  for a chain. The `else` is left out when `e` is `skip`.

Expressions: `skip` for unit's value and other constants as literals,
variables and instances by name, `abort`, unary operators as functions,
binary operators infix (`a[b]` for `sel`), value calls as `q.first` when
the argument is `skip` and `q.read(a)` otherwise, and action calls as
`q.deq()`, `q.enq(v)`, and `rf.wr0(a, d)` when the argument is `a ++ d`.
An operand or a bound value whose type the parser cannot infer is
printed with it (`synth`).

The breaks between statements are `hardLine`s, so statements are one per
line wherever they are. -/
def fmt : {Γ : Ctx} → {τ : Ty} → Pos → Action S Γ τ → List String → Format
  | _, τ, _, .const v, _ => if τ.width = 0 then "skip" else repr v
  | _, _, _, .var x, names => (names[x.index]?.getD x.name : String)
  | _, _, _, .abort, _ => "abort"
  | _, _, p, @Action.let_ _ _ σ _ x e body, names =>
    let x' := freshName x names.contains names.length
    let value := if e.synth then fmt .inner e names else ascribed (fmt .arg e names) σ
    parenIf (p = .inner || p.isOperand)
      (Format.text ("let " ++ x' ++ " = ") ++ Format.nest 2 value ++ " in" ++
        hardLine ++ fmt .stmt body (x' :: names))
  | _, _, p, .seq a b, names =>
    -- A `let` before `;` is in parentheses: its body is not indented, so
    -- without them the statements after the `;` would read as part of it.
    parenIf (p = .inner || p.isOperand)
      (fmt (if a.isLet then .inner else .stmt) a names ++ ";" ++ hardLine ++
        fmt .stmt b names)
  | _, _, p, .ite c t e, names =>
    -- `if c then` and the `then` branch. The break before an expression
    -- branch is in the same group as the condition: Lean's formatter
    -- measures a group that follows another as if it were flat, so a group
    -- of its own would make a condition that fits break whenever the branch
    -- does not.
    let thenPart :=
      let head := Format.text "if " ++ Format.nest 2 (fmt .inner c names) ++ " then"
      if t.isStmt then head ++ Format.nest 2 (hardLine ++ fmt .stmt t names)
      else Format.group (head ++ Format.nest 2 (Format.line ++ fmt .stmt t names))
    let whole :=
      if e.isSkip then thenPart
      else
        let elsePart :=
          if e.isIte then Format.text "else " ++ fmt .stmt e names
          else if e.isStmt then
            Format.text "else" ++ Format.nest 2 (hardLine ++ fmt .stmt e names)
          else Format.group (Format.text "else" ++ Format.nest 2 (Format.line ++ fmt .stmt e names))
        if t.isStmt || e.isStmt then thenPart ++ hardLine ++ elsePart
        else Format.group (thenPart ++ Format.line ++ elsePart)
    parenIf (p = .inner || p.isOperand) whole
  | _, _, _, @Action.unop _ _ σ _ op a, names =>
    op.pretty (if a.synth then fmt .arg a names else ascribed (fmt .arg a names) σ)
  | _, _, p, @Action.binop _ _ σ₁ σ₂ _ op a b, names =>
    -- Which operands need their type written: one of the two if the
    -- operands have one type (or are a call's two arguments), and each
    -- that lacks one otherwise.
    let one := op.sameWidth || (p = .args && op.isConcat)
    let ascA := !a.synth && (!one || !b.synth)
    let ascB := !one && !b.synth
    let opA (q : Pos) := if ascA then ascribed (fmt .arg a names) σ₁ else fmt q a names
    let opB (q : Pos) := if ascB then ascribed (fmt .arg b names) σ₂ else fmt q b names
    -- The fewest parentheses: an operand that is an infix operation has
    -- them if it binds looser than the operator, or as tightly on its right,
    -- since every operator is left-associative.
    let prec := op.toSurface.prec
    if op.isSel then opA (.operand Surface.atomPrec) ++ "[" ++ Format.nest 2 (opB .arg) ++ "]"
    else if p = .args && op.isConcat then
      Format.group (opA .arg ++ "," ++ Format.line ++ opB .arg)
    else
      parenIf (p.parens prec)
        (Format.group (Format.nest 2
          (opA (.operand prec) ++ Format.text (" " ++ op.symbol) ++ Format.line ++
            opB (.operand (prec + 1)))))
  | _, _, _, .callValue i m arg, names =>
    let callee := Format.text (S[i].1 ++ "." ++ S[i].2.values[m].name)
    if arg.isSkip then callee else callee ++ "(" ++ Format.nest 2 (fmt .arg arg names) ++ ")"
  | _, _, _, .callAction i m arg, names =>
    let callee := Format.text (S[i].1 ++ "." ++ S[i].2.actions[m].name)
    if arg.isSkip then callee ++ "()"
    else callee ++ "(" ++ Format.nest 2 (fmt .args arg names) ++ ")"

/-- Prints an action as a statement, its variables named as the context
names them. -/
def pretty {Γ : Ctx} {τ : Ty} (a : Action S Γ τ) : Format := fmt .stmt a (Γ.map (·.1))

end Action

/-! ## Modules and designs -/

/-- `rule name @clock =` and the body below it. -/
def Rule.pretty {S : Scope} (r : Rule S) : Format :=
  Format.text ("rule " ++ r.name ++ " @" ++ r.clock ++ " =") ++
    Format.nest 2 (Format.line ++ r.body.pretty)

/-- `reset name : kind [low] @clock =` and the condition below it, as a
method's body: a derived reset, its polarity written when it is `low`. -/
def DerivedReset.pretty {S : Scope} (d : DerivedReset S) : Format :=
  let kind := match d.kind with | .sync => "sync" | .async => "async"
  let polarity := match d.polarity with | .high => "" | .low => " low"
  Format.text ("reset " ++ d.name ++ " : " ++ kind ++ polarity ++ " @" ++ d.clock ++ " =") ++
    Format.nest 2 (Format.line ++ d.cond.pretty)

/-- `value name : arg -> ret @clock`. -/
def ValueSig.pretty (v : ValueSig) : Format :=
  Format.text ("value " ++ v.name ++ " : ") ++ v.arg.pretty ++ " -> " ++ v.ret.pretty ++
    Format.text (" @" ++ v.clock)

/-- `action name : arg @clock`. -/
def ActionSig.pretty (a : ActionSig) : Format :=
  Format.text ("action " ++ a.name ++ " : ") ++ a.arg.pretty ++ Format.text (" @" ++ a.clock)

/-- A module's ports, `@(clk, rst : sync @clk, rst_n : async low @clk)`,
its clock ports then its reset ports, or `@()`: a reset port's polarity
written when it is `low`, `high` being the default. -/
def Interface.prettyPorts (I : Interface) : Format :=
  let kind : ResetKind → String
    | .sync => "sync"
    | .async => "async"
  let polarity : Polarity → String
    | .high => ""
    | .low => " low"
  "@(" ++ Format.joinSep (I.clocks.map Format.text ++
    I.resets.map fun r =>
      Format.text (r.name ++ " : " ++ kind r.kind ++ polarity r.polarity ++ " @" ++ r.clock)) ", " ++
    ")"

/-- How an instance is connected, `@(clk, rst)`: the names of its parent's
ports, positionally, or `@()`. -/
def prettyBinding (names : List String) : Format :=
  "@(" ++ Format.joinSep (names.map Format.text) ", " ++ ")"

/-- `{ value get : unit -> bits 8 @clk; action put : bits 8 @clk }`, or
`{}`. An interface longer than the line has one method per line, indented
twice as deep as a module's contents so that the two do not mix. -/
def Interface.pretty (I : Interface) : Format :=
  match I.values.map ValueSig.pretty ++ I.actions.map ActionSig.pretty with
  | [] => "{}"
  | sigs =>
    Format.group
      ("{" ++ Format.nest 4 (Format.line ++ Format.joinSep sigs (";" ++ Format.line)) ++ " }")

/-- A memory's initial contents, as they are written after `=`: the value
of every entry, `0x00#8`, when they are all equal; otherwise the shorter
on one line of two forms, the first on a tie. The list form is the
entries in address order without the zeros at the end, since an entry not
listed holds 0: `[0x00#8, 0x03#8, 0x06#8, 0x09#8]`. The sparse form is the
most common value and every entry that holds another, by its address in
decimal, in address order (`Mem.image`): `[default 0x00#8; 3: 0x10#8,
300: 0x22#8]`. Both enumerate the contents, so every memory the backends
support (`Mem.unsupported?`, up to `2 ^ 20` entries) prints exactly. A
larger one prints as its entry 0, which elaborating refuses with the
backends' message, so that no text the printer gives reads back as
another design; `tuna print` refuses such a design at once. -/
def Mem.prettyInit (m : Mem) : Format :=
  let τ := Ty.bits m.data
  let value (v : Nat) : Format := τ.prettyValue (BitVec.ofNat m.data v)
  if Mem.maxAddr < m.addr then value (m.init 0).toNat
  else
    let img := m.image
    if img.exceptions.isEmpty then value img.default
    else
      let shown := (img.entries.popWhile (· == 0)).toList
      -- Every value of the width prints with as many characters.
      let w := (value 0).pretty.length
      let listLength := 2 + shown.length * w + 2 * (shown.length - 1)
      let sparseLength := "[default ".length + w + 1 +
        img.exceptions.foldl (fun n (a, _) => n + 1 + (toString a).length + 2 + w) 0 +
        (img.exceptions.size - 1) + 1
      if listLength ≤ sparseLength then
        Format.bracketFill "[" (Format.joinSep (shown.map value) ("," ++ Format.line)) "]"
      else
        Format.bracketFill "["
          ("default " ++ value img.default ++ ";" ++ Format.line ++
            Format.joinSep
              (img.exceptions.toList.map fun (a, v) => Format.text s!"{a}: " ++ value v)
              ("," ++ Format.line))
          "]"

/-- `mem name : [bits 2] bits 8 @clock`: the address type in brackets,
the entry type and the clock, without the contents. -/
def Mem.prettyHead (name : String) (m : Mem) : Format :=
  Format.text ("mem " ++ name ++ " : [") ++ (Ty.bits m.addr).pretty ++ "] " ++
    (Ty.bits m.data).pretty ++ Format.text (" @" ++ m.clock)

/-- `mem name : [bits 2] bits 8 @clock = init`: the address type in
brackets, the entry type, and the initial contents (`Mem.prettyInit`). -/
def Mem.pretty (name : String) (m : Mem) : Format :=
  m.prettyHead name ++ " = " ++ m.prettyInit

/-- `reg name : ty @clock = init`, then `reset rs` if the register has a
reset. -/
def Reg.pretty (name : String) (r : Reg) : Format :=
  Format.text ("reg " ++ name ++ " : ") ++ r.ty.pretty ++ Format.text (" @" ++ r.clock ++ " = ") ++
    r.ty.prettyValue r.init ++
    (match r.reset with
     | some rs => Format.text (" reset " ++ rs)
     | none => Format.nil)

/-- How a schedule names an item: a rule by its name, then `inst q`,
`value get` and `action put`. -/
def SchedItem.pretty {S : Scope} (body : Body S) :
    SchedItem S body.iface body.rules.length → Format
  | .rule i => body.rules[i].name
  | .inst j => "inst " ++ S[j].1
  | .value m => "value " ++ body.iface.values[m].name
  | .action m => "action " ++ body.iface.actions[m].name

/-- `schedule c = [a; b; inst q]`, or nothing if the body has nothing to do
on the clock `c`. A long schedule fills its lines. -/
def Body.prettySchedule {S : Scope} (body : Body S) (c : String) : Option Format :=
  match body.schedule c with
  | [] => none
  | items =>
    some (Format.text ("schedule " ++ c ++ " = ") ++
      Format.fill (Format.nest 4
        ("[" ++ Format.joinSep (items.map (SchedItem.pretty body)) (";" ++ Format.line) ++ "]")))

/-- `method name(arg) =` and the body below it. Value and action methods
look the same; the interface says which is which. -/
def Body.prettyMethod (name : String) (body : Format) : Format :=
  Format.text ("method " ++ name ++ "(arg) =") ++ Format.nest 2 (Format.line ++ body)

/-- An image, an extern's argument (`ExternArg.image`), as a memory's
contents are written (`Mem.prettyInit`) in the sparse form, every address
not listed holding 0, the values in hexadecimal without a width, which the
extern's word width gives: `[default 0; 0: 0xa20, 1: 0x10004030]`, or
`[]` if every entry holds 0. The entries print in address order, each
address once, without the zeros (`MemFile.normalize`). -/
def ExternArg.prettyImage (entries : List (Nat × Nat)) : Format :=
  match MemFile.normalize entries with
  | [] => "[]"
  | es =>
    Format.bracketFill "["
      ("default 0;" ++ Format.line ++
        Format.joinSep (es.map fun (a, v) => Format.text s!"{a}: 0x{MemFile.hexDigits 1 v}")
          ("," ++ Format.line))
      "]"

/-- An extern argument's value: a number, or an image (`prettyImage`). -/
def ExternArg.pretty : ExternArg → Format
  | .nat n => toString n
  | .image es => prettyImage es

/-- What follows an extern's interface in its declaration, its arguments,
one item each: `= contents` for a first argument `image` that is one, as a
memory's contents are written, and `with name = value` for each other, in
order. -/
def externArgItems (args : ExternArgs) : List Format :=
  let (head, rest) : List Format × ExternArgs := match args with
    | ("image", .image es) :: rest => (["= " ++ ExternArg.prettyImage es], rest)
    | _ => ([], args)
  head ++ rest.map fun (k, v) => Format.text s!"with {k} = " ++ v.pretty

namespace Module

/-- Whether the module is a node, which is printed as a sub-module. -/
def isNode {I : Interface} : Module I → Bool
  | node _ _ => true
  | _ => false

/-- `extern name : iface @(ports)`, or `extern name = ext : iface @(ports)`
when the extern the oracle knows as `ext` is instantiated under another
name, its clock ports then its reset ports, which are its parent's
(`binding := false` leaves them out, for a comment that names the
instance), followed by its arguments (`externArgItems`), if it has any. -/
def externLine (inst ext : String) (I : Interface) (args : ExternArgs := [])
    (binding : Bool := true) : Format :=
  let head := Format.text ("extern " ++ inst ++ (if ext = inst then "" else " = " ++ ext) ++
    " : ") ++ I.pretty ++
    (if binding then " " ++ prettyBinding (I.clocks ++ I.resets.map (·.name)) else Format.nil)
  match externArgItems args with
  | [] => head
  | items =>
    -- On the line of the interface if they fit, and otherwise on lines of
    -- their own below it, which the parser reads as the same declaration.
    Format.group (head ++
      Format.nest 4 (Format.line ++ Format.fill (Format.joinSep items Format.line)))

/-- Prints a module tree as the instance `name`, its ports connected to
its parent's by `σ` (`none` for the top module, which has no parent). A
register, a memory, an extern or a reset level is one line, in its
parent's names: a leaf of the IR names its own ports, which its binding
connects to its parent's (`Binding.id` but in a flattening, whose leaves
are bound through the bindings along their former path), and the concrete
syntax has a leaf name its parent's, so it is printed through `σ`
(`Reg.through`, `Mem.through`, `Interface.through`). A node is `module
name @(ports) : iface` followed, below the top, by how its ports are
connected, `@(…)`, the parent's port each of its own is connected to in
port order, and, indented, by its instances in scope order, registers,
memories, externs and reset levels on a line each, and sub-modules as
`inst q =` and the module below it, then its derived resets in
declaration order, its rules, its methods, and its schedule for each of
its clock ports on which it has one. -/
def pretty (name : String) : {I : Interface} → Module I → (σ : Option Binding := none) → Format
  | _, reg r, σ => (r.through (σ.getD .id)).pretty name
  | _, mem m, σ => (m.through (σ.getD .id)).pretty name
  | _, extern e I args, σ => externLine name e (I.through (σ.getD .id)) args
  | _, rst rs _, σ => Format.text ("reset " ++ name ++ " = " ++ (σ.getD .id).reset rs)
  | _, @node S body children, σ =>
    let kids := (List.finRange S.length).map fun j =>
      let f := pretty S[j].1 (children j) (some (body.binds j))
      if (children j).isNode then
        Format.text ("inst " ++ S[j].1 ++ " =") ++ Format.nest 2 (Format.line ++ f)
      else f
    let items : List Format :=
      kids ++ body.derived.map DerivedReset.pretty ++ body.rules.map Rule.pretty ++
        (List.finRange body.iface.values.length).map (fun m =>
          Body.prettyMethod body.iface.values[m].name (body.values m).pretty) ++
        (List.finRange body.iface.actions.length).map (fun m =>
          Body.prettyMethod body.iface.actions[m].name (body.actions m).pretty) ++
        body.iface.clocks.eraseDups.filterMap body.prettySchedule
    Format.text ("module " ++ name ++ " ") ++ body.iface.prettyPorts ++ " : " ++
      body.iface.pretty ++
      (match σ with
       | some σ =>
         " " ++ prettyBinding (body.iface.clocks.map σ.clock ++
           body.iface.resets.map fun r => σ.reset r.name)
       | none => Format.nil) ++
      Format.nest 2 (Format.join (items.map (Format.line ++ ·)))

end Module

/-- `sync` or `async`. -/
def ResetKind.pretty : ResetKind → String
  | .sync => "sync"
  | .async => "async"

namespace Design

/-- Prints a design: `design name`, then the top module as `top`, whose
ports are the design's clocks and resets. -/
def pretty (D : Design) : Format :=
  Format.joinSep [Format.text ("design " ++ D.name), D.top.pretty "top"] Format.line

/-- `Design.pretty` rendered at `width` columns. -/
def toString (D : Design) (width : Nat := 80) : String := D.pretty.pretty width

end Design

/-! ## Outcomes -/

/-- A mode's name, as the `tuna` program takes it. -/
def Mode.name : Mode → String
  | .fjfj => "fjfj"
  | .strict => "strict"

/-- The mode with the given name, if there is one. -/
def Mode.ofString? : String → Option Mode
  | "fjfj" => some .fjfj
  | "strict" => some .strict
  | _ => none

/-- What went wrong, as a phrase: `abort`, `in q.first: abort`,
`r.rd0 after a write earlier in the cycle`. A failure in a method names
the call and then the method's own failure. -/
def Failure.format : Failure → Format
  | .abort => "abort"
  | .repeatedActionCall inst => s!"a second action call on {inst}"
  | .repeatedValueCall inst meth => s!"a second call of {inst}.{meth}"
  | .valueMethodWrites inst meth => s!"value method {meth} calls an action method of {inst}"
  | .inMethod inst meth why => Format.text s!"in {inst}.{meth}: " ++ why.format
  | .noSuchRule name => s!"no rule named {name}"
  | .read0AfterWrite reg => s!"{reg}.rd0 after a write earlier in the cycle"
  | .read1AfterWrite1 reg => s!"{reg}.rd1 after a wr1 earlier in the cycle"
  | .write0Conflict reg => s!"{reg}.wr0 after a write or an rd1 in the cycle"
  | .write1Conflict reg => s!"{reg}.wr1 after another wr1 in the cycle"
  | .externActionTwice inst meth => s!"{inst}.{meth} called twice in the cycle"
  | .externValueAfterAction inst meth =>
    s!"{inst}.{meth} after an action call earlier in the cycle"
  | .externActionOrder inst meth later => s!"{inst}.{meth} after {inst}.{later} in the cycle"

instance : Std.ToFormat Failure := ⟨Failure.format⟩

/-- The rules of a tick on one line, `fired: a, b`, and if any failed, a
second line `failed: c (why)`. -/
def Fired.format (r : Fired) : Format :=
  let fired :=
    Format.text ("fired: " ++ if r.fired.isEmpty then "nothing" else ", ".intercalate r.fired)
  match r.failed with
  | [] => fired
  | fs =>
    fired ++ Format.line ++ "failed: " ++
      Format.joinSep (fs.map fun (n, f) => Format.text (n ++ " (") ++ f.format ++ ")") ", "

/-- What the environment got from a tick, one entry per method called:
`get = 0x05#8` or `get failed: why` for an output, `put ok` or `put
failed: why` for an input. -/
def TickOut.format {I : Interface} (out : TickOut I) : List Format :=
  (List.finRange I.values.length).filterMap (fun m =>
    (out.values m).map fun
      | .ok v => Format.text (I.values[m].name ++ " = ") ++ I.values[m].ret.prettyValue v
      | .error f => Format.text (I.values[m].name ++ " failed: ") ++ f.format) ++
  (List.finRange I.actions.length).filterMap (fun m =>
    (out.actions m).map fun
      | .ok () => Format.text (I.actions[m].name ++ " ok")
      | .error f => Format.text (I.actions[m].name ++ " failed: ") ++ f.format)

end Tuna
