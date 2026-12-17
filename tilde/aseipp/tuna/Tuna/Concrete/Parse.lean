-- SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
-- SPDX-License-Identifier: Apache-2.0

module

public import Tuna.Concrete.Surface

/-!
# A parser for the concrete syntax

From the text of a design to its surface syntax (`Tuna.Surface`): a lexer,
then a recursive-descent parser over the tokens. The concrete syntax is
what `Tuna.Concrete.Pretty` prints, and the section "Concrete syntax" of
`notes/design.md` has its grammar.

The syntax is layout-sensitive in three places only, all where the printer
uses indentation to show where something ends:

- **Blocks.** The statements of a rule's or method's body, of a branch of
  an `if` written on lines of its own, and of a `let`'s body are a block:
  a statement after a `;` belongs to the block if it starts a line at the
  block's column (the column of its first statement), and otherwise to an
  enclosing one. So `if c then x;` followed by a line `y` at the `if`'s
  column runs `y` after the `if`, and the same with `y` indented under `x`
  runs it in the branch. A branch on the same line as its `then` or `else`
  is a single expression (or, after `else`, an `if`: a chain). Between
  parentheses, brackets and a call's parentheses a statement after `;`
  continues the innermost block, since nothing outside can claim it.
- **`else`.** An `else` at the start of a line belongs to the innermost
  open `if` whose line starts at or before the `else`'s column; one in the
  middle of a line, to the innermost `if`. The printer puts an `else` that
  starts a line at its `if`'s indentation, which is at or right of where
  the `if`'s line starts and left of where the line of any `if` in the
  `then` block starts, so this is the `if` it was printed with.
- **Declarations.** A module's declarations are the lines at the column of
  its first one, deeper than the line of `module`; a line further left
  ends the module.

A `match`'s arms are each `| pattern => branch`, and a `|` followed by a
pattern and `=>` starts one rather than being the operator, which needs no
layout; `end` ends the last.

Everywhere else whitespace and line breaks are insignificant, so the
printer's wrapping of long expressions, interfaces and schedules reads
back as it was meant. Comments run from `//` to the end of the line; tabs
are an error, since the indentation must be unambiguous.

Infix operators are read by precedence climbing, by the table the printer
prints by (`Surface.precedence`), every one of them left-associative; the
sugar among them (`!=`, `>u`, `>=u`, `>s`, `>=s`) is read as the core
operations it stands for (`infixOp`).

Named constants (`const`) are substituted as they are read: the parser
keeps those in scope and the variables that hide them (`Env`), so a name
in an expression is a variable if one of that name is in scope, and
otherwise the constant's literal.

Bundle types (`type`) are resolved as they are read too: a type names one
by its name, and the parser computes where each field sits. A constructor,
`b { f = e, … }`, is read as what it stands for, the concatenation of its
fields in the order the type declares them, each ascribed its type, the
whole ascribed the bundle (`constructor`); a field access, `e.f`, needs
the type of `e`, and is the elaborator's (`Expr.field`).

A named module, `module fifo(t) @(c, r : sync @c) : …` at the design's
level (`Template`), is read once where it is defined, to check it, and
again for each of its instances, `inst q = fifo(bits 8) @(clk, rst)`, from
where its text starts, its type parameters standing for the types given,
the scope its definition's and its ports connected as the instance says
(`declaration`): an instance is the inline module it stands for, `inst q =
module q @(c, r : sync @c) : … @(clk, rst)`, and the surface syntax has no
named modules.

Every function is total. The lexer consumes a character per step and runs
on fuel of the text's length; the parser's functions recurse on fuel that
bounds the depth of the recursion, sixteen times the number of tokens, which
no text exhausts (each level of nesting consumes a token).
-/

@[expose] public section

namespace Tuna.Parse

open Surface

/-! ## Tokens -/

/-- What a token is. A number without a width is `num`, with the count of
its digits if it is written in binary (`0b101`); `0x2a#8` is `bv`. Keywords
are identifiers: which words are keywords depends on where they appear. -/
inductive Tok where
  | ident (s : String)
  | num (value : Nat) (binDigits : Option Nat)
  | bv (value width : Nat)
  | sym (s : String)
  /-- A string between double quotes, which cannot contain one or a line
  break: a file's path, `"rom.hex"`. -/
  | str (s : String)
  | eof
  deriving Inhabited, DecidableEq, Repr

/-- A token, its text, where it starts, and the column at which its line's
first token starts, which the layout rules compare columns with. -/
structure Token where
  tok : Tok
  text : String
  pos : Pos
  indent : Nat
  deriving Inhabited, Repr

namespace Token

/-- Whether the token is the first on its line. -/
def bol (t : Token) : Bool := t.pos.col == t.indent

/-- The token as a message quotes it. -/
def describe (t : Token) : String :=
  match t.tok with
  | .eof => "the end of the file"
  | _ => s!"`{t.text}`"

/-- Whether the token is the symbol `s`. -/
def isSym (t : Token) (s : String) : Bool := t.tok == .sym s

/-- Whether the token is the word `s`. -/
def isKw (t : Token) (s : String) : Bool := t.tok == .ident s

/-- Whether the token ends the file. -/
def isEof (t : Token) : Bool := t.tok == .eof

end Token

/-! ## The lexer -/

/-- The symbols, longest first, so that `>>>` is not read as `>>` and `>`. -/
def symbols : List String :=
  [">>>", "<=u", "<=s", ">=u", ">=s", "<<", ">>", "++", "==", "!=", "->", "<u", "<s", ">u", ">s",
   "&&", "||", "=>", "(", ")", "[", "]", "{", "}", ",", ";", ":", "=", ".", "@", "+", "-", "*", "&", "|",
   "^"]

/-- A character that can start an identifier. -/
def isIdentStart (c : Char) : Bool := c.isAlpha || c == '_'

/-- A character that can continue an identifier. -/
def isIdentChar (c : Char) : Bool := c.isAlphanum || c == '_'

/-- The value of a hexadecimal digit. -/
def digitValue (c : Char) : Nat :=
  if c.isDigit then c.toNat - '0'.toNat
  else if 'a' ≤ c ∧ c ≤ 'f' then c.toNat - 'a'.toNat + 10
  else c.toNat - 'A'.toNat + 10

/-- The first position at or after `i` whose character fails `p`. -/
def scan (cs : Array Char) (p : Char → Bool) (i : Nat) : Nat :=
  if h : i < cs.size then if p cs[i] then scan cs p (i + 1) else i else i
termination_by cs.size - i

/-- Whether the characters `s` come at position `i`. -/
def startsAt (cs : Array Char) (i : Nat) : List Char → Bool
  | [] => true
  | c :: s => cs[i]? == some c && startsAt cs (i + 1) s

/-- The number the digits between `i` and `j` spell in `base`. -/
def digitsValue (cs : Array Char) (base i j : Nat) : Nat :=
  (cs.extract i j).foldl (fun n c => n * base + digitValue c) 0

/-- The characters between `i` and `j` as a string. -/
def chars (cs : Array Char) (i j : Nat) : String := String.ofList (cs.extract i j).toList

/-- Where the lexer is: the next character, its line and column, the column
of the current line's first token if it has one yet, and the tokens so
far. -/
structure LexState where
  i : Nat := 0
  line : Nat := 1
  col : Nat := 1
  indent : Option Nat := none
  toks : Array Token := #[]

/-- The state after a token of `len` characters at the current position. -/
def LexState.push (st : LexState) (tok : Tok) (len : Nat) (text : String) : LexState :=
  let indent := st.indent.getD st.col
  { st with
    i := st.i + len, col := st.col + len, indent := some indent,
    toks := st.toks.push ⟨tok, text, ⟨st.line, st.col⟩, indent⟩ }

/-- The error `msg` at the current position. -/
def LexState.error {α : Type} (st : LexState) (msg : String) : Except Error α :=
  .error ⟨⟨st.line, st.col⟩, msg⟩

/-- A number as the text writes it (`numberAt`): its value, how many
digits it has if it is written in binary, its width if `#` gives one, where
its digits end (before the `#`) and where it ends. -/
structure Number where
  value : Nat
  binDigits : Option Nat
  width : Option Nat
  digitsEnd : Nat
  stop : Nat

/-- The number at position `i` of `cs`, the grammar of literals that the
lexer and a stimulus share: decimal, `0x` hexadecimal or `0b` binary
digits, then optionally `#` and a decimal width; or why there is none
there. Whether the value fits in the width, and what may follow the
number, are the caller's to say. -/
def numberAt (cs : Array Char) (i : Nat) : Except String Number := do
  let (base, start) :=
    if cs[i]? == some '0' && (cs[i + 1]? == some 'x' || cs[i + 1]? == some 'X') then (16, i + 2)
    else if cs[i]? == some '0' && (cs[i + 1]? == some 'b' || cs[i + 1]? == some 'B') then (2, i + 2)
    else (10, i)
  let digit : Char → Bool := match base with
    | 16 => Char.isHexDigit
    | 2 => fun c => c == '0' || c == '1'
    | _ => Char.isDigit
  let stop := scan cs digit start
  if stop == start then throw "expected digits after the number's base"
  let value := digitsValue cs base start stop
  let binDigits := if base == 2 then some (stop - start) else none
  if cs[stop]? == some '#' then
    let wEnd := scan cs Char.isDigit (stop + 1)
    if wEnd == stop + 1 then throw "expected a width after `#`"
    return ⟨value, binDigits, some (digitsValue cs 10 (stop + 1) wEnd), stop, wEnd⟩
  return ⟨value, binDigits, none, stop, stop⟩

/-- The number token at `st.i` (`numberAt`), whose value fits in its
width if it has one, and which no identifier character follows. -/
def lexNumber (cs : Array Char) (st : LexState) : Except Error LexState := do
  let i := st.i
  let n ← match numberAt cs i with
    | .ok n => pure n
    | .error msg => st.error msg
  let tok ← match n.width with
    | some w =>
      if n.value < 2 ^ w then pure (Tok.bv n.value w)
      else st.error s!"{chars cs i n.digitsEnd} does not fit in {w} bits"
    | none => pure (Tok.num n.value n.binDigits)
  let j := n.stop
  if (cs[j]?.map isIdentChar).getD false then
    st.error s!"unexpected `{(cs[j]?.getD ' ')}` after the number {chars cs i j}"
  return st.push tok (j - i) (chars cs i j)

/-- The tokens from `st` on, one character or more per step of `fuel`. -/
def lexLoop (cs : Array Char) : Nat → LexState → Except Error (Array Token)
  | 0, st => st.error "the lexer ran out of fuel"
  | fuel + 1, st =>
    match cs[st.i]? with
    | none =>
      .ok (st.toks.push ⟨.eof, "", ⟨st.line, st.col⟩, st.indent.getD st.col⟩)
    | some c =>
      if c == '\n' then
        lexLoop cs fuel { st with i := st.i + 1, line := st.line + 1, col := 1, indent := none }
      else if c == ' ' || c == '\r' then
        lexLoop cs fuel { st with i := st.i + 1, col := st.col + 1 }
      else if c == '\t' then
        st.error "a tab character; indentation is significant, so indent with spaces"
      else if c == '/' && cs[st.i + 1]? == some '/' then
        let j := scan cs (· != '\n') st.i
        lexLoop cs fuel { st with i := j, col := st.col + (j - st.i) }
      else if isIdentStart c then
        let j := scan cs isIdentChar st.i
        let s := chars cs st.i j
        lexLoop cs fuel (st.push (.ident s) (j - st.i) s)
      else if c.isDigit then
        match lexNumber cs st with
        | .ok st' => lexLoop cs fuel st'
        | .error e => .error e
      else if c == '"' then
        let j := scan cs (fun c => c != '"' && c != '\n') (st.i + 1)
        if cs[j]? == some '"' then
          let s := chars cs (st.i + 1) j
          lexLoop cs fuel (st.push (.str s) (j + 1 - st.i) (chars cs st.i (j + 1)))
        else st.error "a string that does not end on its line with `\"`"
      else
        match symbols.find? (fun s => startsAt cs st.i s.toList) with
        | some s => lexLoop cs fuel (st.push (.sym s) s.length s)
        | none => st.error s!"unexpected character `{c}`"

/-- The tokens of a text, ending with `eof`. -/
def lex (src : String) : Except Error (Array Token) :=
  let cs := src.toList.toArray
  lexLoop cs (cs.size + 1) {}

/-! ## The parser's monad -/

/-- A named module, `module name(t, …) ports : iface decls` at the
design's level, kept to be read again for each instance (`declaration`):
its parameters, the position of the token after them (its ports), its
`module` token, by
which its declarations are laid out, and what is in scope where it is
defined: the design's constants and the named modules before it. -/
structure Template where
  name : String
  params : List String
  start : Nat
  mt : Token
  consts : List (String × Lit)
  before : Nat

/-- What a parser reads: the tokens, the named constants in scope, the
innermost first (`const`, a module's shadowing the design's), the
variables in scope, which hide the constants of their names, the bundle
types, the type parameters of the named module being read and what they
stand for, and the named modules in scope. -/
structure Env where
  toks : Array Token
  consts : List (String × Lit) := []
  vars : List String := []
  /-- The bundle types the design declares. -/
  bundles : List Bundle := []
  params : List (String × SType) := []
  templates : List Template := []

/-- A parser: it reads the tokens and the names in scope (`Env`), and keeps
the position of the next token. -/
abbrev P := ReaderT Env (StateT Nat (Except Error))

/-- `p` with the variable `x` in scope. -/
def withVar {α : Type} (x : String) (p : P α) : P α :=
  withReader (fun e => { e with vars := x :: e.vars }) p

/-- `p` with the constants `cs` in scope, hiding those of their names. -/
def withConsts {α : Type} (cs : List (String × Lit)) (p : P α) : P α :=
  withReader (fun e => { e with consts := cs ++ e.consts }) p

/-- The constant called `x`, if one is in scope and no variable hides it. -/
def constant? (x : String) : P (Option Lit) := do
  let e ← read
  if e.vars.contains x then return none
  return e.consts.lookup x

/-- The bundle type called `x`, if there is one and no type parameter
hides it. -/
def bundle? (x : String) : P (Option Bundle) := do
  let e ← read
  if (e.params.lookup x).isSome then return none
  return e.bundles.find? (·.name == x)

/-- The token `k` places ahead, or the end of the file. -/
def peekAt (k : Nat) : P Token := do
  let ts := (← read).toks
  return ts[(← get) + k]?.getD (ts.back?.getD default)

/-- The next token. -/
def peek : P Token := peekAt 0

/-- Moves past the next token. -/
def bump : P Unit := modify (· + 1)

/-- Fails at the token `t`. -/
def fail {α : Type} (t : Token) (msg : String) : P α := throw ⟨t.pos, msg⟩

/-- Fails at the next token, which is not `what`. -/
def expected {α : Type} (what : String) : P α := do
  let t ← peek
  fail t s!"expected {what}, found {t.describe}"

/-- Takes the symbol `s`. -/
def sym (s : String) (what : String := s!"`{s}`") : P Token := do
  let t ← peek
  if t.isSym s then bump; return t else expected what

/-- Takes the word `s`. -/
def kw (s : String) (what : String := s!"`{s}`") : P Token := do
  let t ← peek
  if t.isKw s then bump; return t else expected what

/-- Fails because the recursion went deeper than the fuel, which no text
makes it do. -/
def tooDeep {α : Type} : P α := do
  let t ← peek
  fail t "nested too deeply"

/-- The fuel for a text of `n` tokens. -/
def fuelFor (n : Nat) : Nat := 16 * n + 16

/-- The words that cannot name anything, because they start or end
statements and expressions. Other keywords (`reg`, `rule`, `clock`, ...)
appear only where a declaration starts, and are names elsewhere. -/
def reserved : List String :=
  ["let", "in", "if", "then", "else", "abort", "skip", "tt", "not", "zext", "sext", "slice",
   "repeat", "match", "with", "end"]

/-- An identifier, which is `what`. -/
def ident (what : String) : P (Pos × String) := do
  let t ← peek
  match t.tok with
  | .ident s =>
    if reserved.contains s then fail t s!"expected {what}, found the keyword `{s}`"
    else bump; return (t.pos, s)
  | _ => expected what

/-- A name, which is `what`: identifiers joined by dots, as a flattened
design names what it took from a sub-module (`q.valid`). -/
def name (what : String) : P (Pos × String) := do
  let (p, first) ← ident what
  let mut parts := #[first]
  for _ in [0:(← read).toks.size] do
    if (← peek).isSym "." then
      bump
      parts := parts.push (← ident what).2
    else break
  return (p, ".".intercalate parts.toList)

/-- A number without a width, which is `what`: written, or a named
constant that is one. -/
def nat (what : String) : P Nat := do
  let t ← peek
  match t.tok with
  | .num v _ => bump; return v
  | .ident x =>
    match ← constant? x with
    | some ⟨_, v, none, _⟩ => bump; return v
    | some ⟨_, v, some w, _⟩ =>
      fail t s!"expected {what}, found the constant {x}, a value of {w} bits, {v}#{w}"
    | none =>
      if ((← read).params.lookup x).isSome then
        fail t (s!"expected {what}, found the type parameter {x}; a parameter stands for a " ++
          s!"whole type, `{x}`, and a width is a number")
      if (← bundle? x).isSome then
        fail t s!"expected {what}, found the type {x}; a width is a number"
      expected what
  | _ => expected what

/-- A type: `unit`, `bool`, `bits n`, or a bundle by its name. -/
def type : P SType := do
  let t ← peek
  if t.isKw "unit" then bump; return .unit
  else if t.isKw "bool" then bump; return .bool
  else if t.isKw "bits" then bump; return .bits (← nat "the width after `bits`")
  else
    match t.tok with
    | .ident x =>
      if let some ty := (← read).params.lookup x then bump; return ty
      match ← bundle? x with
      | some b => bump; return .bundle b.name b.width
      | none => fail t s!"unknown type {x}; a type is `unit`, `bool`, `bits n` or a bundle's name"
    | _ => expected "a type (`unit`, `bool`, `bits n` or a bundle's name)"

/-- A literal, which is `what`: a number, with or without a width, `tt`,
or a named constant. -/
def lit (what : String) : P Lit := do
  let t ← peek
  match t.tok with
  | .num v d => bump; return ⟨t.pos, v, none, d⟩
  | .bv v w => bump; return ⟨t.pos, v, some w, none⟩
  | .ident "tt" => bump; return ⟨t.pos, 0, some 0, none⟩
  | .ident x =>
    match ← constant? x with
    | some l => bump; return { l with pos := t.pos }
    | none => expected what
  | _ => expected what

/-- The fields of a constructor of the bundle `b` at `bt`, `{ f = v, … }`,
each value read by `value`, in the order written: every field of `b`, each
once. A field without `= v` has the value `pun` gives, if it gives one: `{
pc, epoch = e }` is `{ pc = pc, epoch = e }` in an expression. -/
def ctorFields {α : Type} (b : Bundle) (bt : Token) (value : P α)
    (pun : Option (Token → P α) := none) : P (List (Field × Token × α)) := do
  let _ ← sym "{" s!"`\{` and the fields of {b.name}"
  let mut given : Array (Field × Token × α) := #[]
  for _ in [0:(← read).toks.size] do
    let ft ← peek
    let (_, f) ← ident s!"the name of a field of {b.name}"
    let some fd := b.fields.find? (·.name == f)
      | fail ft s!"{b.name} has no field {f}; its fields are {listing (b.fields.map (·.name))}"
    if given.any (·.1.name == f) then fail ft s!"the field {f} of {b.name} is given twice"
    let nt ← peek
    match pun with
    | some pv =>
      if nt.isSym "," || nt.isSym "}" then given := given.push (fd, ft, ← pv ft)
      else
        let _ ← sym "=" s!"`=` and the value of the field {f}, `,` or `}`"
        given := given.push (fd, ft, ← value)
    | none =>
      let _ ← sym "=" s!"`=` and the value of the field {f}"
      given := given.push (fd, ft, ← value)
    if (← peek).isSym "," then bump else break
  let _ ← sym "}" "`,` or `}` after the field"
  for fd in b.fields do
    if !given.any (·.1.name == fd.name) then
      fail bt s!"the constructor of {b.name} does not give its field {fd.name}; it gives every field"
  return b.fields.filterMap fun fd => given.find? (·.1.name == fd.name)

/-- A constructor of literals, `b { f = lit, … }`, the bundle `b` at `bt`,
whose fields' values are literals or constructors of literals: the literal
of the bundle's width whose bits are theirs. -/
def ctorLit : Nat → Bundle → Token → P Lit
  | 0, _, _ => tooDeep
  | n + 1, b, bt => do
    bump
    let fs ← ctorFields b bt do
      let t ← peek
      match t.tok, (← peekAt 1).isSym "{" with
      | .ident x, true =>
        match ← bundle? x with
        | some b' => pure (← ctorLit n b' t)
        | none => fail t s!"unknown type {x}"
      | _, _ => lit "the field's value, a literal"
    let mut v := 0
    for (fd, _, l) in fs do
      let w := fd.ty.width
      if let some w' := l.width then
        if w' ≠ w then
          fail' l.pos s!"type mismatch in the field {fd.name}: expected {fd.ty.name}, found bits {w'}"
      if 2 ^ w ≤ l.value then fail' l.pos s!"{l.value} does not fit in {w} bits"
      v := v + l.value * 2 ^ fd.lo
    return ⟨bt.pos, v, some b.width, none⟩
where
  fail' {α : Type} (pos : Pos) (msg : String) : P α := throw ⟨pos, msg⟩

/-- `@clock`. -/
def clock : P String := do
  let _ ← sym "@" "`@` and a clock"
  return (← name "the name of a clock").2

/-- A module's ports, `@(clk, rst : sync @clk, rst_n : async low @clk)`, or
`@()`: clock ports by name, reset ports with their kind, their polarity
(`high` unless `low` is written) and their clock. -/
def ports : P (List Surface.Port) := do
  let _ ← sym "@" "`@(` and the module's ports"
  let _ ← sym "(" "`(` and the module's ports"
  if (← peek).isSym ")" then
    bump
    return []
  let mut ps : Array Surface.Port := #[]
  for _ in [0:(← read).toks.size] do
    let (pp, x) ← ident "the name of a port"
    if (← peek).isSym ":" then
      bump
      let k ← peek
      let kind ←
        if k.isKw "sync" then do bump; pure ResetKind.sync
        else if k.isKw "async" then do bump; pure ResetKind.async
        else expected "`sync` or `async`, the reset's kind"
      let p ← peek
      let polarity ←
        if p.isKw "low" then do bump; pure Polarity.low
        else if p.isKw "high" then do bump; pure Polarity.high
        else pure Polarity.high
      ps := ps.push (Surface.Port.reset pp x kind polarity (← clock))
    else ps := ps.push (Surface.Port.clock pp x)
    if (← peek).isSym "," then bump else break
  let _ ← sym ")" "`,` or `)` after the port"
  return ps.toList

/-- How an instance is connected, `@(clk, rst)`, or `@()`: the enclosing
module's ports, by name, positionally. -/
def binding : P Surface.Binding := do
  let _ ← sym "@" "`@(` and the ports the instance is connected to"
  let _ ← sym "(" "`(` and the ports the instance is connected to"
  if (← peek).isSym ")" then
    bump
    return []
  let mut ns : Array (Pos × String) := #[]
  for _ in [0:(← read).toks.size] do
    ns := ns.push (← name "the name of a port of this module")
    if (← peek).isSym "," then bump else break
  let _ ← sym ")" "`,` or `)` after the port"
  return ns.toList

/-! ## Actions -/

/-- The binary operator a symbol writes (`Binop.infix`, `Binop.symbol`). -/
def binopOf? (s : String) : Option Binop := Binop.infix.find? (·.symbol == s)

/-- The infix symbol the token is and its precedence (`Surface.infixPrec?`),
if it is one. -/
def Token.infix? (t : Token) : Option (String × Nat) :=
  match t.tok with
  | .sym s => (infixPrec? s).map (s, ·)
  | _ => none

/-- Whether the next tokens start an arm of a `match`: `|`, a pattern (a
literal, `_` or a name) and `=>`, which cannot follow an operand of `|`. -/
def armAhead : P Bool := do
  let pat := match (← peekAt 1).tok with
    | .num .. | .bv .. | .ident _ => true
    | _ => false
  return (← peek).isSym "|" && pat && (← peekAt 2).isSym "=>"

/-- `a s b`, the operator at `pos`: a binary operation, or the core form of
the sugar, `not(a == b)` for `a != b` and `b <u a` for `a >u b` (and so for
`>=u`, `>s` and `>=s`), whose operands are evaluated right first. -/
def infixOp (pos : Pos) (s : String) (a b : Expr) : Expr :=
  match s with
  | "!=" => .unop pos .not (.binop pos .eq a b)
  | ">u" => .binop pos .ult b a
  | ">=u" => .binop pos .ule b a
  | ">s" => .binop pos .slt b a
  | ">=s" => .binop pos .sle b a
  | _ => .binop pos ((binopOf? s).getD .and) a b

/-- `skip`, at `pos`: what an `if` without `else` has for its else branch. -/
def skipAt (pos : Pos) : Expr := .lit ⟨pos, 0, some 0, none⟩

/-- Whether the statement after `semi`, which starts with `next`, belongs
to the block at column `k` (`none` between delimiters, where it always
does): it is on the same line as the `;`, or starts a line at column
`k`. -/
def continues (k : Option Nat) (semi next : Token) : Bool :=
  match k with
  | none => true
  | some c => next.pos.line == semi.pos.line || (next.bol && next.pos.col == c)

mutual

/-- A block: statements separated by `;`, as long as they continue it
(`continues`). Its column is that of its first statement if that starts a
line, and `k`, the enclosing block's, otherwise. A sequence parses nested
to the right. -/
def block : Nat → Option Nat → P Expr
  | 0, _ => tooDeep
  | n + 1, k => do
    let t ← peek
    let k := if t.bol then some t.pos.col else k
    let a ← item n k
    let semi ← peek
    if semi.isSym ";" && continues k semi (← peekAt 1) then
      bump
      return .seq semi.pos a (← block n k)
    return a

/-- A statement of the block at column `k`: a `let`, whose body is the
rest of the block, an `if`, or an expression. -/
def item : Nat → Option Nat → P Expr
  | 0, _ => tooDeep
  | n + 1, k => do
    let t ← peek
    if t.isKw "let" then
      bump
      let (_, x) ← ident "the name of the variable `let` binds"
      let _ ← sym "=" "`=` after the variable"
      let e ← expr n
      let _ ← kw "in" "`in` after the value `let` binds"
      return .let_ t.pos x e (← withVar x (block n k))
    else if t.isKw "if" then ifStmt n k t
    else expr n

/-- `if c then t`, then `else e` if an `else` comes that belongs to this
`if` (see the module docs). `ift` is the `if`. -/
def ifStmt : Nat → Option Nat → Token → P Expr
  | 0, _, _ => tooDeep
  | n + 1, k, ift => do
    bump
    let c ← expr n
    let _ ← kw "then" "`then` after the condition"
    let t ← branch n k false
    let el ← peek
    if el.isKw "else" && (!el.bol || ift.indent ≤ el.pos.col) then
      bump
      return .ite ift.pos c t (← branch n k true)
    return .ite ift.pos c t (skipAt ift.pos)

/-- The branch after a `then` or an `else`: a block if it starts a line,
and otherwise an expression or, when `chain` (after `else`), an `if`. -/
def branch : Nat → Option Nat → Bool → P Expr
  | 0, _, _ => tooDeep
  | n + 1, k, chain => do
    let t ← peek
    if t.bol then block n k
    else if chain && t.isKw "if" then ifStmt n k t
    else expr n

/-- An expression: operands with infix operators between them, by
precedence (`binary`). -/
def expr : Nat → P Expr
  | 0 => tooDeep
  | n + 1 => binary n 1

/-- An expression whose infix operators have the precedence `minPrec` or
more: an operand, then the operators after it (`binRest`). -/
def binary : Nat → Nat → P Expr
  | 0, _ => tooDeep
  | n + 1, minPrec => do
    let a ← operand n
    binRest n minPrec a

/-- The operators after `a` of the precedence `minPrec` or more, each with
its right operand, whose own operators bind tighter: precedence climbing,
left-associative. A `|` followed by a pattern and `=>` is not an operator
but the next arm of a `match` (`armAhead`). -/
def binRest : Nat → Nat → Expr → P Expr
  | 0, _, _ => tooDeep
  | n + 1, minPrec, a => do
    let o ← peek
    match o.infix? with
    | some (s, p) =>
      if p < minPrec || (s == "|" && (← armAhead)) then return a
      bump
      let b ← binary n (p + 1)
      binRest n minPrec (infixOp o.pos s a b)
    | none => return a

/-- An atom and the indexes after it, `a[i][j]`. -/
def operand : Nat → P Expr
  | 0 => tooDeep
  | n + 1 => do
    let a ← atom n
    selects n a

/-- The indexes and the field accesses after `a`, `a[i].f`. (After a name
the dots are the name's, `x.f`, and the elaborator tells a field from a
method, `Expr.field`.) -/
def selects : Nat → Expr → P Expr
  | 0, _ => tooDeep
  | n + 1, a => do
    let t ← peek
    if t.isSym "[" then
      bump
      let i ← block n none
      let _ ← sym "]" "`]` after the index"
      selects n (.binop t.pos .sel a i)
    else if t.isSym "." then
      bump
      let (p, f) ← ident "the name of a field"
      selects n (.field p a f)
    else return a

/-- A literal, a variable, `abort`, `skip`, a call, a unary operator
applied, or an action in parentheses, which may end with `: type`. -/
def atom : Nat → P Expr
  | 0 => tooDeep
  | n + 1 => do
    let t ← peek
    match t.tok with
    | .num v d => bump; return .lit ⟨t.pos, v, none, d⟩
    | .bv v w => bump; return .lit ⟨t.pos, v, some w, none⟩
    | .sym "(" =>
      bump
      let e ← block n none
      if (← peek).isSym ":" then
        bump
        let ty ← type
        let _ ← sym ")" "`)` after the type"
        return .ascribe t.pos e ty
      let _ ← sym ")" "`)` or `: type`"
      return e
    | .ident s =>
      if (← peekAt 1).isSym "{" then
        match ← bundle? s with
        | some b => constructor n b t
        | none =>
          if ((← read).params.lookup s).isSome then
            fail t s!"{s} is a type parameter; a constructor names a bundle type"
          fail t s!"unknown type {s}; a constructor names a bundle type"
      else if (← peekAt 1).isSym "." then call n t
      else match s with
        | "abort" => bump; return .abort t.pos
        | "skip" | "tt" => bump; return skipAt t.pos
        | "not" => bump; return .unop t.pos .not (← unopArg n)
        | "zext" | "sext" | "repeat" =>
          bump
          let _ ← sym "[" s!"`[` and the parameter of `{s}`"
          let k ← nat s!"the parameter of `{s}`"
          let _ ← sym "]" "`]` after the parameter"
          let op : Unop := match s with
            | "zext" => .zext k
            | "sext" => .sext k
            | _ => .repeat k
          return .unop t.pos op (← unopArg n)
        | "slice" =>
          bump
          let _ ← sym "[" "`[` and the parameters of `slice`, `[lo,len]`"
          let lo ← nat "the low bit of the slice"
          let _ ← sym "," "`,` and the length of the slice"
          let len ← nat "the length of the slice"
          let _ ← sym "]" "`]` after the parameters"
          return .unop t.pos (.slice lo len) (← unopArg n)
        | "match" => matchExpr n t
        | "let" | "if" => fail t s!"`{s}` inside an expression is written in parentheses"
        | _ =>
          if reserved.contains s then expected "an expression"
          else
            bump
            match ← constant? s with
            | some l => return .lit { l with pos := t.pos }
            | none => return .var t.pos s
    | _ => expected "an expression"

/-- `match e with`, its arms and `end`, at `mt` (`matchArms`): the chain of
`if`s it stands for, `if e == p₁ then a₁ else if e == p₂ then a₂ … else d`,
with `e` bound once, `let m = e in`, unless it is a variable (`m` or, if
the arms use that name, `m_1`, …). Without a default the chain ends without
`else`, as `if c then x` does, which only arms of type `unit` can
(`Expr.unmatched`). -/
def matchExpr : Nat → Token → P Expr
  | 0, _ => tooDeep
  | n + 1, mt => do
    bump
    let scrut ← expr n
    let _ ← kw "with" "`with` after the value `match` matches"
    let (arms, dflt) ← matchArms n #[]
    let _ ← kw "end" "`end` after the arms of `match`"
    if arms.isEmpty && dflt.isNone then fail mt "a `match` without arms"
    let used := (dflt.map Expr.vars).getD [] ++ arms.toList.flatMap (·.2.vars)
    let x := ((List.range (used.length + 1)).map (fun k => if k = 0 then "m" else s!"m_{k}")).find?
      (!used.contains ·) |>.getD "m"
    let (sv, bound) : Expr × Bool := match scrut with
      | .var p y => (.var p y, false)
      | _ => (.var mt.pos x, true)
    let chain := arms.foldr (init := dflt.getD (.unmatched mt.pos)) fun (l, b) e =>
      .ite l.pos (.binop l.pos .eq sv (.lit l)) b e
    return if bound then .let_ mt.pos x scrut chain else chain

/-- The arms of a `match` after `acc`, each `| pattern => branch` (a block
if it starts a line, and otherwise an expression or an `if`), the pattern
a literal, given once, or `_`, the default, which only the last may be;
with the default if there is one. -/
def matchArms : Nat → Array (Lit × Expr) → P (Array (Lit × Expr) × Option Expr)
  | 0, _ => tooDeep
  | n + 1, acc => do
    if (← peek).isKw "end" then return (acc, none)
    let _ ← sym "|" "`|` and an arm, or `end`"
    let pt ← peek
    if pt.isKw "_" then
      bump
      let _ ← sym "=>" "`=>` after the pattern"
      let d ← branch n none true
      let next ← peek
      if next.isSym "|" then fail next "an arm after `| _ =>`, which is never taken"
      return (acc, some d)
    let l ← lit "a pattern: a literal, or `_`"
    if acc.any (·.1.value == l.value) then fail pt s!"the pattern {pt.text} is given twice"
    let _ ← sym "=>" "`=>` after the pattern"
    let b ← branch n none true
    matchArms n (acc.push (l, b))

/-- A call at `t`: `inst.meth`, `inst.meth()`, `inst.meth(a)` or
`inst.meth(a, d)`, the instance a dotted name. -/
def call : Nat → Token → P Expr
  | 0, _ => tooDeep
  | n + 1, t => do
    let (_, path) ← name "the name of an instance"
    let parts := path.splitOn "."
    let inst := ".".intercalate parts.dropLast
    let meth := parts.getLast?.getD ""
    if (← peek).isSym "(" then
      bump
      if (← peek).isSym ")" then
        bump
        return .call t.pos inst meth
      let a ← block n none
      if (← peek).isSym "," then
        bump
        let b ← block n none
        let _ ← sym ")" "`)` after the arguments"
        return .call2 t.pos inst meth a b
      let _ ← sym ")" "`,` or `)` after the argument"
      return .call1 t.pos inst meth a
    return .call t.pos inst meth

/-- A constructor of the bundle `b` at `bt`, `b { f = v, … }`
(`ctorFields`): `(v₁ : t₁) ++ … ++ (vₙ : tₙ)`, the fields in the order `b`
declares them, the first the most significant, ascribed `b`. -/
def constructor : Nat → Bundle → Token → P Expr
  | 0, _, _ => tooDeep
  | n + 1, b, bt => do
    bump
    -- A field written alone is the name of its value, as in an expression.
    let fs ← ctorFields b bt (block n none) (some fun ft => do
      match ← constant? ft.text with
      | some l => pure (.lit { l with pos := ft.pos })
      | none => pure (.var ft.pos ft.text))
    let parts := fs.map fun (fd, ft, v) => Expr.ascribe ft.pos v fd.ty
    let cat := match parts with
      | [] => skipAt bt.pos
      | p :: ps => ps.foldl (fun acc e => .binop bt.pos .concat acc e) p
    return .ascribe bt.pos cat (.bundle b.name b.width)

/-- The parenthesized operand of a unary operator. -/
def unopArg : Nat → P Expr
  | 0 => tooDeep
  | n + 1 => do
    let _ ← sym "(" "`(` and the operand"
    let a ← block n none
    let _ ← sym ")" "`)` after the operand"
    return a

end

/-! ## Declarations -/

/-- A rule's or a method's body: a block, with nothing after it on its
last line. A `;` left over is a statement at the wrong column. -/
def body (fuel : Nat) : P Expr := do
  let e ← block fuel none
  let t ← peek
  if t.isSym ";" then
    let t' ← peekAt 1
    if t'.isEof then fail t' "expected a statement after `;`, found the end of the file"
    fail t' "a statement after `;` starts a line at the column of the statements before it"
  if !t.bol && !t.isEof then fail t s!"expected `;` or the end of the line, found {t.describe}"
  return e

/-- A rule's or a method's guard, `when c` before its `=`, with where its
`when` is, if it has one. -/
def guard (fuel : Nat) : P (Option (Pos × Expr)) := do
  let t ← peek
  if t.isKw "when" then
    bump
    return some (t.pos, ← expr fuel)
  return none

/-- The body under its guard: `if c then body else abort` for `when c`, as
`tuna print` writes it. -/
def guarded : Option (Pos × Expr) → Expr → Expr
  | some (p, c), b => .ite p c b (.abort p)
  | none, b => b

/-- `value name : arg -> ret @clock` or `action name : arg @clock`. -/
def signature : P (Surface.ValueSig ⊕ Surface.ActionSig) := do
  let t ← peek
  if t.isKw "value" then
    bump
    let (_, n) ← name "the name of the method"
    let _ ← sym ":" "`:` and the method's argument type"
    let a ← type
    let _ ← sym "->" "`->` and the method's result type"
    let r ← type
    return .inl ⟨t.pos, n, a, r, ← clock⟩
  else if t.isKw "action" then
    bump
    let (_, n) ← name "the name of the method"
    let _ ← sym ":" "`:` and the method's argument type"
    let a ← type
    return .inr ⟨t.pos, n, a, ← clock⟩
  else expected "`value` or `action`"

/-- `{ sig; sig; ... }`, or `{}`. -/
def iface : P Iface := do
  let lb ← sym "{" "an interface, `{ ... }`"
  if (← peek).isSym "}" then
    bump
    return ⟨lb.pos, [], []⟩
  let mut values : Array Surface.ValueSig := #[]
  let mut actions : Array Surface.ActionSig := #[]
  for _ in [0:(← read).toks.size] do
    match ← signature with
    | .inl v => values := values.push v
    | .inr a => actions := actions.push a
    if (← peek).isSym ";" then bump else break
  let _ ← sym "}" "`;` or `}` after the method"
  return ⟨lb.pos, values.toList, actions.toList⟩

/-- A schedule's item: a rule's name, `inst q`, `value m` or `action m`.
A rule may be called `inst`, `value` or `action`: the word is a prefix only
when a name follows it. -/
def schedItem : P SchedItem := do
  let t ← peek
  let named := match (← peekAt 1).tok with
    | .ident _ => true
    | _ => false
  if named && t.isKw "inst" then
    bump
    return .inst t.pos (← name "the name of an instance").2
  else if named && t.isKw "value" then
    bump
    return .value t.pos (← name "the name of a value method").2
  else if named && t.isKw "action" then
    bump
    return .action t.pos (← name "the name of an action method").2
  else
    let (p, n) ← name "a rule's name, `inst`, `value` or `action`"
    return .rule p n

/-- `[item; item; ...]`, or `[]`. -/
def schedItems : P (List SchedItem) := do
  let _ ← sym "[" "`[` and the schedule"
  if (← peek).isSym "]" then
    bump
    return []
  let mut items : Array SchedItem := #[]
  for _ in [0:(← read).toks.size] do
    items := items.push (← schedItem)
    if (← peek).isSym ";" then bump else break
  let _ ← sym "]" "`;` or `]` after the schedule's item"
  return items.toList

/-- A memory's initial contents after `=`: a literal, `[v, v, ...]`,
`[default v; a: v, a: v, ...]`, the addresses numbers without a width, or
`file "path"`. -/
def memInit : P MemInit := do
  let t ← peek
  if t.isKw "file" then
    bump
    let p ← peek
    match p.tok with
    | .str s => bump; return .file p.pos s
    | _ => fail p s!"expected the image file's path in double quotes after `file`, found {p.describe}"
  else if t.isSym "[" then
    bump
    if (← peek).isSym "]" then
      bump
      return .entries t.pos []
    if (← peek).isKw "default" then
      bump
      let d ← lit "the value of the entries not listed after `default`"
      let _ ← sym ";" "`;` after the value of the entries not listed"
      let mut es : Array (Pos × Nat × Lit) := #[]
      for _ in [0:(← read).toks.size] do
        let at_ ← peek
        let a ← nat "an entry's address, a number without a width"
        let _ ← sym ":" "`:` after the entry's address"
        es := es.push (at_.pos, a, ← lit "the entry's initial value")
        if (← peek).isSym "," then bump else break
      let _ ← sym "]" "`,` or `]` after the entry"
      return .sparse d es.toList
    let mut ls : Array Lit := #[]
    for _ in [0:(← read).toks.size] do
      ls := ls.push (← lit "an entry's initial value")
      if (← peek).isSym "," then bump else break
    let _ ← sym "]" "`,` or `]` after the entry"
    return .entries t.pos ls.toList
  else return .all (← lit "the memory's initial contents, a value or `[v, ...]`")

/-- A declaration of a module. -/
inductive Decl where
  | const_ (pos : Pos) (name : String) (value : Lit)
  | child (m : Module)
  | rule (r : Rule)
  | method (m : Method)
  | schedule (s : Schedule)
  | derived (d : Surface.DerivedReset)

/-- A module's declarations so far, each kind in order. -/
structure Decls where
  consts : List String := []
  children : Array Module := #[]
  rules : Array Rule := #[]
  methods : Array Method := #[]
  schedules : Array Schedule := #[]
  derived : Array Surface.DerivedReset := #[]

/-- Whether the module has a declaration other than a constant yet. -/
def Decls.started (ds : Decls) : Bool :=
  !(ds.children.isEmpty && ds.rules.isEmpty && ds.methods.isEmpty && ds.schedules.isEmpty &&
    ds.derived.isEmpty)

/-- `ds` and then `d`. -/
def Decls.push (ds : Decls) : Decl → Decls
  | .const_ _ x _ => { ds with consts := x :: ds.consts }
  | .child m => { ds with children := ds.children.push m }
  | .rule r => { ds with rules := ds.rules.push r }
  | .method m => { ds with methods := ds.methods.push m }
  | .schedule s => { ds with schedules := ds.schedules.push s }
  | .derived d => { ds with derived := ds.derived.push d }

mutual

/-- One declaration: `const`, `reg`, `mem`, `extern`, `inst`, `reset` (a
reset's level, `reset q.rst = rst`, or a derived reset, `reset srst : sync
low @clk = body`), `rule`, `method` or `schedule`. -/
def declaration : Nat → P Decl
  | 0 => tooDeep
  | n + 1 => do
    let t ← peek
    match t.tok with
    | .ident "const" =>
      bump
      let (_, x) ← ident "the name of the constant"
      let _ ← sym "=" "`=` and the constant's value"
      return .const_ t.pos x (← lit "the constant's value, a literal")
    | .ident "reg" =>
      bump
      let (_, r) ← name "the name of the register"
      let _ ← sym ":" "`:` and the register's type"
      let ty ← type
      let c ← clock
      let _ ← sym "=" "`=` and the register's initial value"
      let it ← peek
      let v ← match it.tok, (← peekAt 1).isSym "{" with
        | .ident x, true =>
          match ← bundle? x with
          | some b => ctorLit n b it
          | none =>
            if ((← read).params.lookup x).isSome then
              fail it s!"{x} is a type parameter; a constructor names a bundle type"
            fail it s!"unknown type {x}; a constructor names a bundle type"
        | _, _ => lit "the register's initial value"
      -- `reset` on the line of the register is its reset; one that starts
      -- the next line is a declaration of a reset's level.
      let rt ← peek
      let rs ← if rt.isKw "reset" && !rt.bol then do
          bump
          pure (some (← name "the name of a reset").2)
        else pure none
      return .child (.reg t.pos r ty c v rs)
    | .ident "mem" =>
      bump
      let (_, m) ← name "the name of the memory"
      let _ ← sym ":" "`:` and the memory's type, `[bits a] bits d`"
      let _ ← sym "[" "`[` and the memory's address type"
      let a := (← type).width
      let _ ← sym "]" "`]` after the address type"
      let d := (← type).width
      let c ← clock
      let init ← if (← peek).isSym "=" then do bump; memInit else pure (.entries t.pos [])
      return .child (.mem t.pos m a d c init)
    | .ident "extern" =>
      bump
      let (_, e) ← name "the name of the extern"
      let ext ← if (← peek).isSym "=" then do
          bump
          pure (← name "the name the oracle knows the extern by").2
        else pure e
      let _ ← sym ":" "`:` and the extern's interface"
      let i ← iface
      let b ← binding
      -- Its arguments: `= contents`, the image, then `with name = value`.
      let mut args : Array (Pos × String × Surface.ExternArg) := #[]
      if (← peek).isSym "=" then
        bump
        let p ← peek
        args := args.push (p.pos, "image", .image p.pos (← memInit))
      for _ in [0:(← read).toks.size] do
        if !(← peek).isKw "with" then break
        bump
        let (kp, k) ← ident "the name of the extern's argument"
        let _ ← sym "=" "`=` and the argument's value"
        let p ← peek
        match p.tok with
        | .num n _ => bump; args := args.push (kp, k, .nat p.pos n)
        | _ => args := args.push (kp, k, .image p.pos (← memInit))
      return .child (.extern t.pos e ext i b args.toList)
    | .ident "inst" =>
      bump
      let (_, i) ← name "the name of the instance"
      let _ ← sym "=" "`=` and the instance's module"
      let mt ← peek
      if mt.isKw "module" then
        bump
        let m ← moduleBody n mt
        if m.name != i then
          fail mt s!"the module of instance {i} is named {m.name}; the two names are the same"
        return .child m
      let (_, nm) ← ident "`module` and the instance's module, or a named module"
      let tpls := (← read).templates
      let some tpl := tpls.find? (·.name == nm)
        | match tpls with
          | [] => fail mt s!"unknown module {nm}; the design defines no named modules"
          | _ => fail mt s!"unknown module {nm}; the named modules are {listing (tpls.map (·.name))}"
      let _ ← sym "(" s!"`(` and the type parameters of {nm}"
      let mut args : Array SType := #[]
      if (← peek).isSym ")" then bump
      else
        for _ in [0:(← read).toks.size] do
          args := args.push (← type)
          if (← peek).isSym "," then bump else break
        let _ ← sym ")" "`,` or `)` after the type"
      if args.size != tpl.params.length then
        let takes := match tpl.params with
          | [] => "no type parameters"
          | [p] => s!"1 type parameter, {p}"
          | ps => s!"{ps.length} type parameters, {listing ps}"
        let given := if args.size == 1 then "1 is given" else s!"{args.size} are given"
        fail mt s!"{nm} takes {takes}, and {given}"
      let b ← binding
      -- The named module read again where it is defined, its parameters
      -- standing for the types given, in the scope of its definition, and
      -- connected as the instance says.
      let here ← get
      set tpl.start
      let ps := tpl.params.zip args.toList
      let m ← withReader (fun e => { e with
          consts := tpl.consts, vars := [], params := ps, templates := e.templates.take tpl.before })
        (moduleRest n tpl.mt i (pure b))
      set here
      return .child m
    | .ident "reset" =>
      bump
      let (_, x) ← name "the name of the reset's level, or of a derived reset"
      if (← peek).isSym ":" then
        -- A derived reset: its kind, its polarity and its clock, then its
        -- condition, a method body without an argument.
        bump
        let k ← peek
        let kind ←
          if k.isKw "sync" then do bump; pure ResetKind.sync
          else if k.isKw "async" then do bump; pure ResetKind.async
          else expected "`sync` or `async`, the derived reset's kind"
        let p ← peek
        let polarity ←
          if p.isKw "low" then do bump; pure Polarity.low
          else if p.isKw "high" then do bump; pure Polarity.high
          else pure Polarity.high
        let c ← clock
        let _ ← sym "=" "`=` and the derived reset's condition"
        return .derived ⟨t.pos, x, kind, polarity, c, ← body n⟩
      let _ ← sym "=" "`=` and the reset whose level it is, or `:` and a derived reset's kind"
      return .child (.rst t.pos x (← name "the name of a reset").2)
    | .ident "rule" =>
      bump
      let (_, r) ← name "the name of the rule"
      let c ← clock
      let g ← guard n
      let _ ← sym "=" (if g.isSome then "`=` and the rule's body"
        else "`when` or `=` and the rule's body")
      return .rule ⟨t.pos, r, c, guarded g (← body n)⟩
    | .ident "method" =>
      bump
      let (_, m) ← name "the name of the method"
      let _ ← sym "(" "`(` and the name of the method's argument"
      let (_, p) ← ident "the name of the method's argument"
      let _ ← sym ")" "`)` after the argument"
      withVar p do
        let g ← guard n
        let _ ← sym "=" (if g.isSome then "`=` and the method's body"
          else "`when` or `=` and the method's body")
        return .method ⟨t.pos, m, p, guarded g (← body n)⟩
    | .ident "schedule" =>
      bump
      let (_, c) ← name "the name of the schedule's clock"
      let _ ← sym "=" "`=` and the schedule"
      return .schedule ⟨t.pos, c, ← schedItems⟩
    | _ =>
      expected
        ("a declaration: `const`, `reg`, `mem`, `extern`, `inst`, `reset`, `rule`, `method` " ++
          "or `schedule`")

/-- What follows `module` (the token `mt`) of an instance's inline
module: the module's name, and then the rest (`moduleRest`), with the
binding after its interface. -/
def moduleBody : Nat → Token → P Module
  | 0, _ => tooDeep
  | n + 1, mt => do
    let (_, nm) ← name "the name of the module"
    moduleRest n mt nm binding

/-- What follows the name of a module (whose `module` is the token `mt`):
its ports, its interface, how it is connected (`bind`: read after the
interface for an inline module, the instance's for a named one, none for
the top module), and its declarations, the lines at the column of the
first deeper than `mt`'s line; the module is called `nm`. -/
def moduleRest : Nat → Token → String → P Surface.Binding → P Module
  | 0, _, _, _ => tooDeep
  | n + 1, mt, nm, bind => do
    let ps ← ports
    let _ ← sym ":" "`:` and the module's interface"
    let I ← iface
    let b ← bind
    let t ← peek
    let ds ←
      if !t.isEof && t.bol && mt.indent < t.pos.col then declarations n mt.indent t.pos.col {}
      else if !t.isEof && !t.bol then fail t s!"expected the end of the line, found {t.describe}"
      else pure {}
    return .node mt.pos nm ps I b ds.children.toList ds.rules.toList ds.methods.toList
      ds.schedules.toList ds.derived.toList

/-- The declarations at column `k` of a module whose line starts at
`anchor`, after `ds`. A constant comes before the module's other
declarations, and is in scope in those after it. -/
def declarations : Nat → Nat → Nat → Decls → P Decls
  | 0, _, _, _ => tooDeep
  | n + 1, anchor, k, ds => do
    let d ← declaration n
    let rest (ds : Decls) : P Decls := do
      let t ← peek
      if t.isEof then return ds
      if !t.bol then fail t s!"expected the end of the line, found {t.describe}"
      if t.pos.col == k then declarations n anchor k ds
      else if anchor < t.pos.col then
        fail t s!"a declaration of this module starts at column {k}, the column of its first"
      else return ds
    match d with
    | .const_ p x l =>
      if ds.started then
        throw ⟨p, s!"constant {x} comes after other declarations; a module's constants come first"⟩
      if ds.consts.contains x then throw ⟨p, s!"constant {x} is declared twice"⟩
      withConsts [(x, l)] (rest (ds.push d))
    | _ => rest (ds.push d)

end

/-- A bundle type's declaration after `type` (at `tt`), `name = { f : t;
… }`, with the constants and the bundles declared before it in scope: its
fields, each of type `bits n`, `bool` or a bundle, and at least one bit
among them. -/
def bundleDecl (tt : Token) : P Bundle := do
  let (_, x) ← ident "the name of the type"
  if ["unit", "bool", "bits"].contains x then fail tt s!"`{x}` is a type already"
  if (← bundle? x).isSome then fail tt s!"type {x} is declared twice"
  let _ ← sym "=" "`=` and the bundle's fields, `{ f : t; … }`"
  let _ ← sym "{" "`{` and the bundle's fields"
  let mut fs : Array (String × SType) := #[]
  for _ in [0:(← read).toks.size] do
    let ft ← peek
    let (_, f) ← ident "the name of a field"
    if fs.any (·.1 == f) then fail ft s!"the field {f} of {x} is declared twice"
    let _ ← sym ":" "`:` and the field's type"
    let tyt ← peek
    let ty ← type
    if ty == .unit then fail tyt s!"the field {f} is of type unit; a field is bits n, bool or a bundle"
    fs := fs.push (f, ty)
    if (← peek).isSym ";" then bump else break
  let _ ← sym "}" "`;` or `}` after the field"
  let width := fs.foldl (· + ·.2.width) 0
  if width == 0 then fail tt s!"the bundle {x} has no bits; its fields have none together"
  -- The first field the most significant: each field's low bit is the
  -- width of the fields after it.
  let (_, fields) := fs.foldr (init := (0, ([] : List Field))) fun (f, ty) (lo, acc) =>
    (lo + ty.width, ⟨f, ty, lo⟩ :: acc)
  return ⟨tt.pos, x, fields, width⟩

/-- A whole design: `design name`, its constants and bundle types, its
named modules, and the top module, the one without parentheses after its
name, whose ports are the design's clocks and resets. -/
def designP (fuel : Nat) : P Design := do
  let dt ← kw "design" "`design` and the design's name"
  let (_, nm) ← name "the name of the design"
  let mut consts : Array (String × Lit) := #[]
  let mut bundles : Array Bundle := #[]
  for _ in [0:fuel] do
    let t ← peek
    if t.isKw "type" then
      bump
      let bs := bundles.toList
      bundles := bundles.push
        (← withReader (fun e => { e with bundles := bs }) (withConsts consts.toList (bundleDecl t)))
    else if t.isKw "const" then
      bump
      let (_, x) ← ident "the name of the constant"
      if consts.any (·.1 == x) then fail t s!"constant {x} is declared twice"
      let _ ← sym "=" "`=` and the constant's value"
      -- A constant may name one declared before it.
      consts := consts.push (x, ← withConsts consts.toList (lit "the constant's value, a literal"))
    else break
  let bs := bundles.toList
  let cs := consts.toList
  -- The named modules, `module name(t, …)`, then the top module.
  let mut templates : Array Template := #[]
  let mut top : Option Module := none
  for _ in [0:fuel] do
    let mt ← kw "module" (if templates.isEmpty then "`const`, `type` or `module`"
      else "`module`, a named module or the top one")
    let (_, nm) ← name "the name of the module"
    let tpls := templates.toList
    if !(← peek).isSym "(" then
      top := some (← withReader (fun e => { e with bundles := bs, templates := tpls })
        (withConsts cs (moduleRest fuel mt nm (pure []))))
      break
    bump
    if tpls.any (·.name == nm) then fail mt s!"module {nm} is defined twice"
    let mut params : Array String := #[]
    if (← peek).isSym ")" then bump
    else
      for _ in [0:fuel] do
        let pt ← peek
        let (_, p) ← ident "the name of a type parameter"
        if ["unit", "bool", "bits"].contains p then fail pt s!"`{p}` is a type already"
        if params.contains p then fail pt s!"the type parameter {p} is declared twice"
        params := params.push p
        if (← peek).isSym "," then bump else break
      let _ ← sym ")" "`,` or `)` after the type parameter"
    let start ← get
    -- Read once to check it and to find its end, its parameters standing
    -- for a type of one bit; each instance reads it again (`declaration`).
    let _ ← withReader (fun e => { e with
        bundles := bs, consts := cs, params := params.toList.map (·, .bits 1), templates := tpls })
      (moduleRest fuel mt nm (pure []))
    templates := templates.push ⟨nm, params.toList, start, mt, cs, tpls.length⟩
  let some topM := top | tooDeep
  let t ← peek
  if !t.isEof then fail t s!"expected the end of the file, found {t.describe}"
  return ⟨dt.pos, nm, bs, topM⟩

/-- Parses a design from its concrete syntax. -/
def design (src : String) : Except Error Design := do
  let toks ← lex src
  ((designP (fuelFor toks.size)).run { toks }).run' 0

end Tuna.Parse
