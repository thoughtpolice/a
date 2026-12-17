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

Everywhere else whitespace and line breaks are insignificant, so the
printer's wrapping of long expressions, interfaces and schedules reads
back as it was meant. Comments run from `//` to the end of the line; tabs
are an error, since the indentation must be unambiguous.

Infix operators have no precedence: an operand that is itself an infix
operation is written in parentheses, as the printer writes it.

Every function is total. The lexer consumes a character per step and runs
on fuel of the text's length; the parser's functions recurse on fuel that
bounds the depth of the recursion, eight times the number of tokens, which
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
  [">>>", "<=u", "<=s", "<<", ">>", "++", "==", "->", "<u", "<s", "(", ")", "[", "]", "{", "}",
   ",", ";", ":", "=", ".", "@", "+", "-", "*", "&", "|", "^"]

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
      else
        match symbols.find? (fun s => startsAt cs st.i s.toList) with
        | some s => lexLoop cs fuel (st.push (.sym s) s.length s)
        | none => st.error s!"unexpected character `{c}`"

/-- The tokens of a text, ending with `eof`. -/
def lex (src : String) : Except Error (Array Token) :=
  let cs := src.toList.toArray
  lexLoop cs (cs.size + 1) {}

/-! ## The parser's monad -/

/-- A parser: it reads the tokens and keeps the position of the next one. -/
abbrev P := ReaderT (Array Token) (StateT Nat (Except Error))

/-- The token `k` places ahead, or the end of the file. -/
def peekAt (k : Nat) : P Token := do
  let ts ← read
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
def fuelFor (n : Nat) : Nat := 8 * n + 16

/-- The words that cannot name anything, because they start or end
statements and expressions. Other keywords (`reg`, `rule`, `clock`, ...)
appear only where a declaration starts, and are names elsewhere. -/
def reserved : List String :=
  ["let", "in", "if", "then", "else", "abort", "skip", "tt", "not", "zext", "sext", "slice",
   "repeat"]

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
  for _ in [0:(← read).size] do
    if (← peek).isSym "." then
      bump
      parts := parts.push (← ident what).2
    else break
  return (p, ".".intercalate parts.toList)

/-- A number without a width, which is `what`. -/
def nat (what : String) : P Nat := do
  let t ← peek
  match t.tok with
  | .num v _ => bump; return v
  | _ => expected what

/-- A type, as its width: `unit`, `bool` or `bits n`. -/
def type : P Nat := do
  let t ← peek
  if t.isKw "unit" then bump; return 0
  else if t.isKw "bool" then bump; return 1
  else if t.isKw "bits" then bump; nat "the width after `bits`"
  else expected "a type (`unit`, `bool` or `bits n`)"

/-- A literal, which is `what`: a number, with or without a width, or
`tt`. -/
def lit (what : String) : P Lit := do
  let t ← peek
  match t.tok with
  | .num v d => bump; return ⟨t.pos, v, d⟩
  | .bv v w => bump; return ⟨t.pos, v, some w⟩
  | .ident "tt" => bump; return ⟨t.pos, 0, some 0⟩
  | _ => expected what

/-- `@clock`. -/
def clock : P String := do
  let _ ← sym "@" "`@` and a clock"
  return (← name "the name of a clock").2

/-! ## Actions -/

/-- The infix operator a symbol writes (`Binop.infix`, `Binop.symbol`). -/
def binopOf? (s : String) : Option Binop := Binop.infix.find? (·.symbol == s)

/-- The binary operator the token is, if it is one. -/
def Token.binop? (t : Token) : Option Binop :=
  match t.tok with
  | .sym s => binopOf? s
  | _ => none

/-- `skip`, at `pos`: what an `if` without `else` has for its else branch. -/
def skipAt (pos : Pos) : Expr := .lit ⟨pos, 0, some 0⟩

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
      return .let_ t.pos x e (← block n k)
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

/-- An expression: an operand, or two with an infix operator between
them. -/
def expr : Nat → P Expr
  | 0 => tooDeep
  | n + 1 => do
    let a ← operand n
    let o ← peek
    match o.binop? with
    | none => return a
    | some op =>
      bump
      let b ← operand n
      let o' ← peek
      if o'.binop?.isSome then
        fail o' s!"an operand of `{o'.text}` that is an infix operation is written in parentheses"
      return .binop o.pos op a b

/-- An atom and the indexes after it, `a[i][j]`. -/
def operand : Nat → P Expr
  | 0 => tooDeep
  | n + 1 => do
    let a ← atom n
    selects n a

/-- The indexes after `a`. -/
def selects : Nat → Expr → P Expr
  | 0, _ => tooDeep
  | n + 1, a => do
    let t ← peek
    if t.isSym "[" then
      bump
      let i ← block n none
      let _ ← sym "]" "`]` after the index"
      selects n (.binop t.pos .sel a i)
    else return a

/-- A literal, a variable, `abort`, `skip`, a call, a unary operator
applied, or an action in parentheses, which may end with `: type`. -/
def atom : Nat → P Expr
  | 0 => tooDeep
  | n + 1 => do
    let t ← peek
    match t.tok with
    | .num v d => bump; return .lit ⟨t.pos, v, d⟩
    | .bv v w => bump; return .lit ⟨t.pos, v, some w⟩
    | .sym "(" =>
      bump
      let e ← block n none
      if (← peek).isSym ":" then
        bump
        let w ← type
        let _ ← sym ")" "`)` after the type"
        return .ascribe t.pos e w
      let _ ← sym ")" "`)` or `: type`"
      return e
    | .ident s =>
      if (← peekAt 1).isSym "." then call n t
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
        | "let" | "if" => fail t s!"`{s}` inside an expression is written in parentheses"
        | _ =>
          if reserved.contains s then expected "an expression"
          else bump; return .var t.pos s
    | _ => expected "an expression"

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
  for _ in [0:(← read).size] do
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
  for _ in [0:(← read).size] do
    items := items.push (← schedItem)
    if (← peek).isSym ";" then bump else break
  let _ ← sym "]" "`;` or `]` after the schedule's item"
  return items.toList

/-- A memory's initial contents after `=`: a literal, `[v, v, ...]`, or
`[default v; a: v, a: v, ...]`, the addresses numbers without a width. -/
def memInit : P MemInit := do
  let t ← peek
  if t.isSym "[" then
    bump
    if (← peek).isSym "]" then
      bump
      return .entries t.pos []
    if (← peek).isKw "default" then
      bump
      let d ← lit "the value of the entries not listed after `default`"
      let _ ← sym ";" "`;` after the value of the entries not listed"
      let mut es : Array (Pos × Nat × Lit) := #[]
      for _ in [0:(← read).size] do
        let at_ ← peek
        let a ← nat "an entry's address, a number without a width"
        let _ ← sym ":" "`:` after the entry's address"
        es := es.push (at_.pos, a, ← lit "the entry's initial value")
        if (← peek).isSym "," then bump else break
      let _ ← sym "]" "`,` or `]` after the entry"
      return .sparse d es.toList
    let mut ls : Array Lit := #[]
    for _ in [0:(← read).size] do
      ls := ls.push (← lit "an entry's initial value")
      if (← peek).isSym "," then bump else break
    let _ ← sym "]" "`,` or `]` after the entry"
    return .entries t.pos ls.toList
  else return .all (← lit "the memory's initial contents, a value or `[v, ...]`")

/-- A declaration of a module. -/
inductive Decl where
  | child (m : Module)
  | rule (r : Rule)
  | method (m : Method)
  | schedule (s : Schedule)

/-- A module's declarations so far, each kind in order. -/
structure Decls where
  children : Array Module := #[]
  rules : Array Rule := #[]
  methods : Array Method := #[]
  schedules : Array Schedule := #[]

/-- `ds` and then `d`. -/
def Decls.push (ds : Decls) : Decl → Decls
  | .child m => { ds with children := ds.children.push m }
  | .rule r => { ds with rules := ds.rules.push r }
  | .method m => { ds with methods := ds.methods.push m }
  | .schedule s => { ds with schedules := ds.schedules.push s }

mutual

/-- One declaration: `reg`, `mem`, `extern`, `inst`, `rule`, `method` or
`schedule`. -/
def declaration : Nat → P Decl
  | 0 => tooDeep
  | n + 1 => do
    let t ← peek
    match t.tok with
    | .ident "reg" =>
      bump
      let (_, r) ← name "the name of the register"
      let _ ← sym ":" "`:` and the register's type"
      let w ← type
      let c ← clock
      let _ ← sym "=" "`=` and the register's initial value"
      let v ← lit "the register's initial value"
      let rs ← if (← peek).isKw "reset" then do
          bump
          pure (some (← name "the name of a reset").2)
        else pure none
      return .child (.reg t.pos r w c v rs)
    | .ident "mem" =>
      bump
      let (_, m) ← name "the name of the memory"
      let _ ← sym ":" "`:` and the memory's type, `[bits a] bits d`"
      let _ ← sym "[" "`[` and the memory's address type"
      let a ← type
      let _ ← sym "]" "`]` after the address type"
      let d ← type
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
      return .child (.extern t.pos e ext (← iface))
    | .ident "inst" =>
      bump
      let (_, i) ← name "the name of the instance"
      let _ ← sym "=" "`=` and the instance's module"
      let mt ← kw "module" "`module` and the instance's module"
      let m ← moduleBody n mt
      if m.name != i then
        fail mt s!"the module of instance {i} is named {m.name}; the two names are the same"
      return .child m
    | .ident "rule" =>
      bump
      let (_, r) ← name "the name of the rule"
      let c ← clock
      let _ ← sym "=" "`=` and the rule's body"
      return .rule ⟨t.pos, r, c, ← body n⟩
    | .ident "method" =>
      bump
      let (_, m) ← name "the name of the method"
      let _ ← sym "(" "`(` and the name of the method's argument"
      let (_, p) ← ident "the name of the method's argument"
      let _ ← sym ")" "`)` after the argument"
      let _ ← sym "=" "`=` and the method's body"
      return .method ⟨t.pos, m, p, ← body n⟩
    | .ident "schedule" =>
      bump
      let (_, c) ← name "the name of the schedule's clock"
      let _ ← sym "=" "`=` and the schedule"
      return .schedule ⟨t.pos, c, ← schedItems⟩
    | _ =>
      expected
        "a declaration: `reg`, `mem`, `extern`, `inst`, `rule`, `method` or `schedule`"

/-- What follows `module` (the token `mt`): the module's name, its
interface, and its declarations, the lines at the column of the first
deeper than `mt`'s line. -/
def moduleBody : Nat → Token → P Module
  | 0, _ => tooDeep
  | n + 1, mt => do
    let (_, nm) ← name "the name of the module"
    let _ ← sym ":" "`:` and the module's interface"
    let I ← iface
    let t ← peek
    let ds ←
      if !t.isEof && t.bol && mt.indent < t.pos.col then declarations n mt.indent t.pos.col {}
      else if !t.isEof && !t.bol then fail t s!"expected the end of the line, found {t.describe}"
      else pure {}
    return .node mt.pos nm I ds.children.toList ds.rules.toList ds.methods.toList
      ds.schedules.toList

/-- The declarations at column `k` of a module whose line starts at
`anchor`, after `ds`. -/
def declarations : Nat → Nat → Nat → Decls → P Decls
  | 0, _, _, _ => tooDeep
  | n + 1, anchor, k, ds => do
    let ds := ds.push (← declaration n)
    let t ← peek
    if t.isEof then return ds
    if !t.bol then fail t s!"expected the end of the line, found {t.describe}"
    if t.pos.col == k then declarations n anchor k ds
    else if anchor < t.pos.col then
      fail t s!"a declaration of this module starts at column {k}, the column of its first"
    else return ds

end

/-- A whole design: `design name`, its clocks and resets, and the top
module. -/
def designP (fuel : Nat) : P Design := do
  let dt ← kw "design" "`design` and the design's name"
  let (_, nm) ← name "the name of the design"
  let mut clocks : Array Clock := #[]
  let mut resets : Array Reset := #[]
  for _ in [0:fuel] do
    let t ← peek
    if t.isKw "clock" then
      bump
      clocks := clocks.push ⟨t.pos, (← name "the name of the clock").2⟩
    else if t.isKw "reset" then
      bump
      let (_, r) ← name "the name of the reset"
      let _ ← sym ":" "`:` and the reset's kind, `sync` or `async`"
      let k ← peek
      let kind ←
        if k.isKw "sync" then do bump; pure ResetKind.sync
        else if k.isKw "async" then do bump; pure ResetKind.async
        else expected "`sync` or `async`"
      resets := resets.push ⟨t.pos, r, kind, ← clock⟩
    else break
  let mt ← kw "module" "`clock`, `reset` or the top `module`"
  let top ← moduleBody fuel mt
  let t ← peek
  if !t.isEof then fail t s!"expected the end of the file, found {t.describe}"
  return ⟨dt.pos, nm, clocks.toList, resets.toList, top⟩

/-- Parses a design from its concrete syntax. -/
def design (src : String) : Except Error Design := do
  let toks ← lex src
  ((designP (fuelFor toks.size)).run toks).run' 0

end Tuna.Parse
