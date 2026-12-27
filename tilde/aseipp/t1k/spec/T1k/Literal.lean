-- SPDX-FileCopyrightText: © 2026 Austin Seipp
-- SPDX-License-Identifier: MIT AND Apache-2.0

import T1k.Lexer
import T1k.Value

/-!
# Literal constants

Words are names unless they are constants:

* `true` and `false`;
* *number constants*: a word starting with a digit, or with `+` or `-`
  followed by a digit. The body is decimal, `0x`/`0X` hexadecimal or
  `0b`/`0B` binary, with an optional sign, and an optional suffix naming a
  modular type (`u8` ... `i64`). Without a suffix the constant is a
  `std::int`. The value must fit the type: the target's `std::int`
  range, or the modular type's range read by its signedness (so `255u8`
  and `-1i8` are valid, `-1u8` and `128i8` are not).

A word that starts like a number but does not parse is an error, never a
name, so that a glance at the first character tells constants and names
apart. Character constants and literal strings are separate tokens.

Ported from `Interpreter.ParseConst` of the T1 bootstrap (© 2019 Thomas
Pornin, MIT; see `LICENSE-T1.md`). Suffixes are lower case only.
-/

namespace T1k.Literal

/-- Whether a word is a number constant (or a malformed one). -/
def isNumber (w : String) : Bool :=
  match w.toList with
  | c :: rest =>
    c.isDigit || ((c == '+' || c == '-') && (rest.head?.map Char.isDigit |>.getD false))
  | [] => false

/-- Whether a word is a constant of any kind. -/
def isConstant (w : String) : Bool :=
  w == "true" || w == "false" || isNumber w

/-- The value of a digit in a radix, if it is one. -/
def digit? (radix : Nat) (c : Char) : Option Nat :=
  let d :=
    if c.isDigit then some (c.toNat - '0'.toNat)
    else if 'a' ≤ c && c ≤ 'f' then some (c.toNat - 'a'.toNat + 10)
    else if 'A' ≤ c && c ≤ 'F' then some (c.toNat - 'A'.toNat + 10)
    else none
  d.filter (· < radix)

/-- A non-empty run of digits in a radix. -/
def digits? (radix : Nat) : List Char → Option Nat
  | [] => none
  | cs => cs.foldlM (fun acc c => (digit? radix c).map (acc * radix + ·)) 0

/-- The unsigned magnitude of a number body without sign or suffix. -/
def magnitude? : List Char → Option Nat
  | '0' :: 'x' :: ds | '0' :: 'X' :: ds => digits? 16 ds
  | '0' :: 'b' :: ds | '0' :: 'B' :: ds => digits? 2 ds
  | ds => digits? 10 ds

/-- Splits a modular-type suffix off a word. -/
def splitSuffix (w : String) : String × Option IntKind :=
  match IntKind.all.find? (fun k => w.endsWith k.name) with
  | some k => (w.dropEnd k.name.length |>.toString, some k)
  | none => (w, none)

/-- Parses a number constant. -/
def parseNumber (t : Target) (w : String) : Except String Value := do
  let (sign, body) := match w.toList with
    | '-' :: rest => (-1, rest)
    | '+' :: rest => (1, rest)
    | cs => (1, cs)
  let (body, kind) := splitSuffix (String.ofList body)
  let some m := magnitude? body.toList
    | throw s!"invalid number constant: {w}"
  let n : Int := sign * m
  match kind with
  | none =>
    unless t.intFits n do
      throw s!"value {n} is out of range for std::int ({t.intBits} bits)"
    return .int n
  | some k =>
    unless k.min ≤ n && n ≤ k.max do
      throw s!"value {n} is out of range for std::{k.name}"
    return Value.ofInt k n

/-- The constant a word stands for: `none` for a name, an error for a
malformed number. -/
def ofWord? (t : Target) (w : String) : Option (Except String Value) :=
  if w == "true" then some (.ok (.bool true))
  else if w == "false" then some (.ok (.bool false))
  else if isNumber w then some (parseNumber t w)
  else none

/-- The constant a token stands for, if it is one. A literal string is a
constant too, but it denotes a new array object, which the caller creates. -/
def ofToken? (t : Target) : Token → Option (Except String Value)
  | .word w => ofWord? t w
  | .char c => some (.ok (Value.ofInt .u8 c.toNat))
  | .str _ | .punct _ => none

end T1k.Literal
