-- SPDX-FileCopyrightText: © 2026 Austin Seipp
-- SPDX-License-Identifier: MIT AND Apache-2.0

/-!
# Lexer

T1 source is lexed byte by byte. The rules, from the specification:

* whitespace is any byte from 0x00 to 0x20; `#` starts a comment that runs
  to the end of the line;
* `( ) [ ] { } '` are tokens on their own;
* a *word* is a maximal run of bytes 0x21 to 0x7E other than
  `( ) [ ] { } ' " #` and the backquote; numbers, booleans and names are
  all words, told apart later (`T1k.Literal`);
* `` `c `` is a character constant: one printable ASCII byte other than
  backslash, or one of the escapes `\s \t \r \n \' \` \" \\`;
* `"..."` is a literal string, holding any bytes except an unescaped
  newline, with the character escapes plus `\xHH` (one raw byte),
  `\uHHHH` and `\UHHHHHH` (a code point, UTF-8 encoded), and a line
  continuation: a backslash ending the line, then optional indentation,
  then `"`.

A newline is LF or CR LF. Bytes 0x7F and above may appear only inside
literal strings.

The lexer works on a `List UInt8` so that every loop is structural
recursion over the remaining input.

Ported from `Lexer.cs` of the T1 bootstrap (© 2019 Thomas Pornin, MIT;
see `LICENSE-T1.md`), fixing its handling of `\x`, `\U` and non-ASCII
bytes (bootstrap defects 1 to 4 in `docs/t1-review.md`).
-/

namespace T1k

/-- A position in a source file; lines and columns count from 1, and
columns count bytes. -/
structure Pos where
  line : Nat := 1
  col : Nat := 1
  deriving Repr, DecidableEq, Inhabited

instance : ToString Pos := ⟨fun p => s!"{p.line}:{p.col}"⟩

/-- A token. -/
inductive Token
  /-- A name, number or boolean (ASCII only). -/
  | word (s : String)
  /-- A literal string, after escape processing. -/
  | str (bytes : ByteArray)
  /-- A character constant (0 to 126). -/
  | char (c : UInt8)
  /-- One of `( ) [ ] { } '`. -/
  | punct (c : Char)
  deriving DecidableEq, Inhabited

namespace Token

private def quote : UInt8 := 34
private def backquote : UInt8 := 96

/-- The form in which T1 code sees a token (`next-token`): a word or
punctuation as itself, a literal string as `"` followed by its contents,
a character constant as `` ` `` followed by the character. The prefixes
cannot start a word, so the encoding is unambiguous. -/
def toBytes : Token → ByteArray
  | .word s => s.toUTF8
  | .str b => ByteArray.mk #[quote] ++ b
  | .char c => ByteArray.mk #[backquote, c]
  | .punct c => ByteArray.mk #[c.toNat.toUInt8]

/-- Inverse of `toBytes`, for tokens that T1 code pushes back. Bytes that
no lexer could produce are read as a word, invalid UTF-8 included. -/
def ofBytes (b : ByteArray) : Token :=
  match b.toList with
  | 34 :: rest => .str (ByteArray.mk rest.toArray)
  | [96, c] => .char c
  | [c] =>
    let ch := Char.ofNat c.toNat
    if "()[]{}'".contains ch then .punct ch else .word (String.ofList [ch])
  | _ => .word (String.fromUTF8? b |>.getD (String.ofList (b.toList.map (Char.ofNat ·.toNat))))

/-- A readable rendering, for messages. -/
def describe : Token → String
  | .word s => s
  | .str b => "\"" ++ (String.fromUTF8? b |>.getD "<bytes>") ++ "\""
  | .char c => "`" ++ (Char.ofNat c.toNat).toString
  | .punct c => c.toString

end Token

/-- A lexing error. -/
structure LexError where
  pos : Pos
  msg : String
  deriving Repr

/-- A source being lexed. -/
structure Lexer where
  /-- File name, for messages. -/
  file : String
  rest : List UInt8
  pos : Pos
  deriving Inhabited

namespace Lexer

def ofBytes (file : String) (src : ByteArray) : Lexer :=
  { file, rest := src.toList, pos := {} }

def ofString (file : String) (src : String) : Lexer :=
  ofBytes file src.toUTF8

/-- The position after the byte `b`. -/
def adv (p : Pos) (b : UInt8) : Pos :=
  if b == 10 then { line := p.line + 1, col := 1 } else { p with col := p.col + 1 }

def isSpace (b : UInt8) : Bool := b ≤ 32

def isPunct (b : UInt8) : Bool :=
  b == 40 || b == 41 || b == 91 || b == 93 || b == 123 || b == 125 || b == 39

def isWordByte (b : UInt8) : Bool :=
  33 ≤ b && b ≤ 126 && !isPunct b && b != 34 && b != 96 && b != 35

/-- Skips whitespace and comments. `inComment` is true inside a comment,
which ends just before its newline. -/
def skipBlank : List UInt8 → Pos → Bool → List UInt8 × Pos
  | [], p, _ => ([], p)
  | b :: bs, p, true =>
    if b == 10 then skipBlank bs (adv p b) false else skipBlank bs (adv p b) true
  | b :: bs, p, false =>
    if b == 35 then skipBlank bs (adv p b) true
    else if isSpace b then skipBlank bs (adv p b) false
    else (b :: bs, p)

/-- Reads the rest of a word; `acc` holds the bytes read so far, reversed. -/
def takeWord : List UInt8 → Pos → List UInt8 → List UInt8 × List UInt8 × Pos
  | [], p, acc => (acc.reverse, [], p)
  | b :: bs, p, acc =>
    if isWordByte b then takeWord bs (adv p b) (b :: acc) else (acc.reverse, b :: bs, p)

/-- The value of a hexadecimal digit. -/
def hexDigit? (b : UInt8) : Option Nat :=
  if 48 ≤ b && b ≤ 57 then some (b.toNat - 48)
  else if 65 ≤ b && b ≤ 70 then some (b.toNat - 55)
  else if 97 ≤ b && b ≤ 102 then some (b.toNat - 87)
  else none

def hexValue? (ds : List UInt8) : Option Nat :=
  ds.foldlM (fun acc d => (hexDigit? d).map (acc * 16 + ·)) 0

/-- The meaning of the escapes shared by character constants and strings. -/
def simpleEscape? : UInt8 → Option UInt8
  | 115 => some 32   -- \s
  | 116 => some 9    -- \t
  | 114 => some 13   -- \r
  | 110 => some 10   -- \n
  | 39 => some 39    -- \'
  | 96 => some 96    -- \`
  | 34 => some 34    -- \"
  | 92 => some 92    -- \\
  | _ => none

/-- The UTF-8 encoding of a code point, or `none` for a surrogate or a value
beyond U+10FFFF. -/
def utf8? (cp : Nat) : Option (List UInt8) :=
  if cp < 0x80 then some [cp.toUInt8]
  else if cp < 0x800 then some [(0xC0 + cp / 64).toUInt8, (0x80 + cp % 64).toUInt8]
  else if 0xD800 ≤ cp && cp ≤ 0xDFFF then none
  else if cp < 0x10000 then
    some [(0xE0 + cp / 4096).toUInt8, (0x80 + cp / 64 % 64).toUInt8, (0x80 + cp % 64).toUInt8]
  else if cp ≤ 0x10FFFF then
    some [(0xF0 + cp / 262144).toUInt8, (0x80 + cp / 4096 % 64).toUInt8,
      (0x80 + cp / 64 % 64).toUInt8, (0x80 + cp % 64).toUInt8]
  else none

/-- Advances a position over several bytes. -/
def advAll (p : Pos) (bs : List UInt8) : Pos :=
  bs.foldl adv p

/-- Reads the rest of a literal string, after its opening `"`; `acc` holds
the contents so far, reversed. `cont` is true after a line-continuation
backslash and newline, while skipping the next line's indentation up to its
opening `"`. -/
def takeString : List UInt8 → Pos → List UInt8 → Bool →
    Except LexError (ByteArray × List UInt8 × Pos)
  | [], p, _, _ => .error ⟨p, "unfinished literal string"⟩
  | b :: bs, p, acc, true =>
    if b == 34 then takeString bs (adv p b) acc false
    else if b == 10 || !isSpace b then .error ⟨p, "invalid line continuation in literal string"⟩
    else takeString bs (adv p b) acc true
  | 34 :: bs, p, acc, false => .ok (ByteArray.mk acc.reverse.toArray, bs, adv p 34)
  | 10 :: _, p, _, false => .error ⟨p, "newline in literal string"⟩
  | 13 :: 10 :: _, p, _, false => .error ⟨p, "newline in literal string"⟩
  | 92 :: 10 :: bs, p, acc, false => takeString bs (advAll p [92, 10]) acc true
  | 92 :: 13 :: 10 :: bs, p, acc, false => takeString bs (advAll p [92, 13, 10]) acc true
  | 92 :: 120 :: h1 :: h2 :: bs, p, acc, false =>
    match hexValue? [h1, h2] with
    | some v => takeString bs (advAll p [92, 120, h1, h2]) (v.toUInt8 :: acc) false
    | none => .error ⟨p, "invalid \\x escape"⟩
  | 92 :: 117 :: h1 :: h2 :: h3 :: h4 :: bs, p, acc, false =>
    match hexValue? [h1, h2, h3, h4] >>= utf8? with
    | some enc => takeString bs (advAll p [92, 117, h1, h2, h3, h4]) (enc.reverse ++ acc) false
    | none => .error ⟨p, "invalid \\u escape"⟩
  | 92 :: 85 :: h1 :: h2 :: h3 :: h4 :: h5 :: h6 :: bs, p, acc, false =>
    match hexValue? [h1, h2, h3, h4, h5, h6] >>= utf8? with
    | some enc =>
      takeString bs (advAll p [92, 85, h1, h2, h3, h4, h5, h6]) (enc.reverse ++ acc) false
    | none => .error ⟨p, "invalid \\U escape"⟩
  | 92 :: e :: bs, p, acc, false =>
    match simpleEscape? e with
    | some v => takeString bs (advAll p [92, e]) (v :: acc) false
    | none => .error ⟨p, s!"invalid escape in literal string (byte {e})"⟩
  | [92], p, _, false => .error ⟨p, "unfinished literal string"⟩
  | b :: bs, p, acc, false => takeString bs (adv p b) (b :: acc) false

/-- Reads a character constant, after its backquote. -/
def takeChar : List UInt8 → Pos → Except LexError (UInt8 × List UInt8 × Pos)
  | 92 :: e :: bs, p =>
    match simpleEscape? e with
    | some v => .ok (v, bs, advAll p [92, e])
    | none => .error ⟨p, s!"invalid escape in character constant (byte {e})"⟩
  | b :: bs, p =>
    if 33 ≤ b && b ≤ 126 && b != 92 then .ok (b, bs, adv p b)
    else .error ⟨p, "invalid character constant"⟩
  | [], p => .error ⟨p, "invalid character constant"⟩

/-- The next token and its position, or `none` at the end of the source. -/
def next (l : Lexer) : Except LexError (Option (Token × Pos) × Lexer) :=
  let (rest, p) := skipBlank l.rest l.pos false
  match rest with
  | [] => .ok (none, { l with rest, pos := p })
  | b :: bs =>
    if isPunct b then
      .ok (some (.punct (Char.ofNat b.toNat), p), { l with rest := bs, pos := adv p b })
    else if b == 96 then do
      let (c, bs', p') ← takeChar bs (adv p b)
      .ok (some (.char c, p), { l with rest := bs', pos := p' })
    else if b == 34 then do
      let (s, bs', p') ← takeString bs (adv p b) [] false
      .ok (some (.str s, p), { l with rest := bs', pos := p' })
    else if isWordByte b then
      let (w, bs', p') := takeWord bs (adv p b) [b]
      .ok (some (.word (String.ofList (w.map (Char.ofNat ·.toNat))), p),
        { l with rest := bs', pos := p' })
    else
      .error ⟨p, s!"forbidden source byte 0x{String.ofList (Nat.toDigits 16 b.toNat)}"⟩

/-- All the tokens of a source, for tests and tools. -/
def tokens (l : Lexer) (fuel : Nat := l.rest.length + 1) : Except LexError (List Token) :=
  match fuel with
  | 0 => .ok []
  | fuel + 1 => do
    match ← l.next with
    | (none, _) => .ok []
    | (some (t, _), l') => return t :: (← tokens l' fuel)

end Lexer

end T1k
