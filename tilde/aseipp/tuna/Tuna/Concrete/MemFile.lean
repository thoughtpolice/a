-- SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
-- SPDX-License-Identifier: Apache-2.0

module

public import Init

/-!
# Memory image files

Readers of the files that give a memory or an extern its initial contents,
by the file's extension (`Format.ofPath?`):

- `.hex`, Verilog's `$readmemh`: words of hexadecimal digits separated by
  whitespace, `//` comments to the end of the line and `/* … */` comments,
  `_` inside a word ignored, and `@hhhh`, a hexadecimal address, which moves
  where the next word goes; each word goes at the address after the one
  before, from 0.
- `.bin`, Verilog's `$readmemb`: the same, with binary digits (the address
  of `@` is still hexadecimal, as in Verilog).
- `.mif`, Altera's memory initialization file: a header of `WIDTH = w;`,
  `DEPTH = d;`, `ADDRESS_RADIX = r;` and `DATA_RADIX = r;` in any order,
  each optional, the radixes `HEX`, `DEC`, `BIN`, `OCT` or `UNS` in any case
  (`HEX` if not given), then `CONTENT BEGIN`, entries `a : v;` and
  `[lo..hi] : v;`, and `END;`; `--` comments to the end of the line and
  `% … %` comments.

Each reader takes the widths of an address and of a word, `addr` and
`data`, so that the image fits the memory it is for: a word that does not
fit in `data` bits, an address of `2 ^ addr` or more, a MIF whose `WIDTH`
is not `data` or whose `DEPTH` is more than `2 ^ addr`, a word that is not
one, an unknown keyword, and a comment that does not end are errors, each
with the line it is on (`Error`). The result is the image (`Image`): the
entries written, by address, in address order, a later entry of an
address replacing an earlier one, and without the entries that hold 0,
since every address not listed holds 0.

The readers are pure; the driver reads the files (`Driver.filesToRead`).
`toHex` writes an image in the `.hex` grammar, which `read` reads back
(`Test/MemFile.lean`): the files that the SystemVerilog's `$readmemh`
reads (`tuna images`).
-/

@[expose] public section

namespace Tuna.MemFile

/-- An image: the entries of a memory that do not hold 0, `(address,
value)`, in address order, each address once. -/
abbrev Image := List (Nat × Nat)

/-- An error in an image file: the line it is on, counted from 1, and what
is wrong. -/
structure Error where
  line : Nat
  msg : String
  deriving Inhabited, DecidableEq, Repr

/-- `line: message`, as a message prints it after the file's name. -/
def Error.toString (e : Error) : String := s!"{e.line}: {e.msg}"

/-- The formats of image files. -/
inductive Format where
  | hex
  | bin
  | mif
  deriving Inhabited, DecidableEq, Repr

/-- The format of the file `path`, by its extension: `.hex`, `.bin` or
`.mif`. -/
def Format.ofPath? (path : String) : Option Format :=
  if path.endsWith ".hex" then some .hex
  else if path.endsWith ".bin" then some .bin
  else if path.endsWith ".mif" then some .mif
  else none

/-- The image of `entries`, in the order written, a later entry of an
address replacing an earlier one: sorted by address, each address once,
without the entries that hold 0. -/
def normalize (entries : List (Nat × Nat)) : Image :=
  -- A stable sort keeps the entries of one address in the order written,
  -- and the last of them is the one that stays.
  let sorted := entries.mergeSort fun a b => a.1 ≤ b.1
  let rec dedup : List (Nat × Nat) → List (Nat × Nat)
    | [] => []
    | [e] => [e]
    | e :: f :: rest => if e.1 == f.1 then dedup (f :: rest) else e :: dedup (f :: rest)
  (dedup sorted).filter (·.2 != 0)

/-! ## Words -/

/-- The value of the digit `c` in `radix`, if it is one. -/
def digit? (radix : Nat) (c : Char) : Option Nat :=
  let v :=
    if c.isDigit then some (c.toNat - '0'.toNat)
    else if 'a' ≤ c ∧ c ≤ 'z' then some (c.toNat - 'a'.toNat + 10)
    else if 'A' ≤ c ∧ c ≤ 'Z' then some (c.toNat - 'A'.toNat + 10)
    else none
  v.filter (· < radix)

/-- The number the digits of `s` spell in `radix`, `_` ignored, if it is
one: at least one digit and nothing else. -/
def number? (radix : Nat) (s : String) : Option Nat :=
  let ds := s.toList.filter (· != '_')
  if ds.isEmpty then none
  else ds.foldlM (fun n c => (digit? radix c).map (n * radix + ·)) 0

/-- A radix as a MIF names it, in any case. -/
def radixOf? (s : String) : Option Nat :=
  match s.toUpper with
  | "HEX" => some 16
  | "BIN" => some 2
  | "OCT" => some 8
  | "DEC" | "UNS" => some 10
  | _ => none

/-- The name of a radix in a message. -/
def radixName : Nat → String
  | 2 => "binary"
  | 8 => "octal"
  | 10 => "decimal"
  | _ => "hexadecimal"

/-! ## Tokens -/

/-- The words of a text, each with its line: what is left between
whitespace and comments, where a comment runs from `line` to the end of
the line or from `open` to `close`, and every character of `puncts` is a
word of its own, as is `..` if `dots`. A comment that does not end is an
error, at the line it starts on. -/
def tokens (src : String) (line : String) (open_ close_ : String) (puncts : List Char)
    (dots : Bool) : Except Error (Array (Nat × String)) := Id.run do
  let cs := src.toList.toArray
  let starts (i : Nat) (s : String) : Bool :=
    (s.toList.zipIdx).all fun (c, k) => cs[i + k]? == some c
  let mut toks : Array (Nat × String) := #[]
  let mut cur := ""
  let mut curLine := 1
  let mut ln := 1
  let mut i := 0
  -- Each step consumes at least one character.
  for _ in [0:cs.size + 1] do
    if h : i < cs.size then
      let c := cs[i]
      let isComment := starts i line || starts i open_
      let isPunct := puncts.contains c || (dots && starts i "..")
      if isComment || isPunct || c == ' ' || c == '\t' || c == '\r' || c == '\n' then
        if !cur.isEmpty then
          toks := toks.push (curLine, cur)
          cur := ""
      if starts i line then
        while i < cs.size && cs[i]! != '\n' do i := i + 1
      else if starts i open_ then
        let opened := ln
        i := i + open_.length
        while i < cs.size && !starts i close_ do
          if cs[i]! == '\n' then ln := ln + 1
          i := i + 1
        if cs.size ≤ i then
          return .error ⟨opened, s!"a comment {open_} that does not end with {close_}"⟩
        i := i + close_.length
      else if dots && starts i ".." then
        toks := toks.push (ln, "..")
        i := i + 2
      else if puncts.contains c then
        toks := toks.push (ln, String.singleton c)
        i := i + 1
      else if c == '\n' then
        ln := ln + 1
        i := i + 1
      else if c == ' ' || c == '\t' || c == '\r' then
        i := i + 1
      else
        if cur.isEmpty then curLine := ln
        cur := cur.push c
        i := i + 1
    else break
  if !cur.isEmpty then toks := toks.push (curLine, cur)
  return .ok toks

/-! ## The readers -/

/-- That the word `tok`, whose value is `v`, fits in `data` bits. -/
def checkWord (data ln : Nat) (tok : String) (v : Nat) : Except Error Unit :=
  if v < 2 ^ data then .ok ()
  else .error ⟨ln, s!"the word {tok} does not fit in {data} bits"⟩

/-- That `a` is an address of a memory of `2 ^ addr` entries. -/
def checkAddr (addr ln a : Nat) : Except Error Unit :=
  if a < 2 ^ addr then .ok ()
  else .error ⟨ln, s!"the address {a} is past the end of the memory's {2 ^ addr} entries"⟩

/-- A Verilog image, `$readmemh`'s (`radix` 16) or `$readmemb`'s (2), for
a memory of `2 ^ addr` entries of `data` bits. -/
def readVerilog (radix addr data : Nat) (src : String) : Except Error Image := do
  let toks ← tokens src "//" "/*" "*/" [] false
  let mut entries : Array (Nat × Nat) := #[]
  let mut at_ := 0
  for (ln, tok) in toks do
    if tok.startsWith "@" then
      match number? 16 (tok.drop 1).toString with
      | some a => at_ := a
      | none => throw ⟨ln, s!"{tok} is not an address, @ and hexadecimal digits"⟩
    else
      match number? radix tok with
      | some v =>
        checkWord data ln tok v
        checkAddr addr ln at_
        entries := entries.push (at_, v)
        at_ := at_ + 1
      | none => throw ⟨ln, s!"{tok} is not a word of {radixName radix} digits"⟩
  return normalize entries.toList

/-- An Altera MIF image for a memory of `2 ^ addr` entries of `data` bits:
its `WIDTH` must be `data` and its `DEPTH` at most `2 ^ addr`. -/
def readMif (addr data : Nat) (src : String) : Except Error Image := do
  let toks ← tokens src "--" "%" "%" [';', ':', '=', '[', ']'] true
  let lastLine := (toks.back?.map (·.1)).getD 1
  let at? (k : Nat) : Option (Nat × String) := toks[k]?
  let word (k : Nat) : String := ((at? k).map (·.2)).getD ""
  let lineAt (k : Nat) : Nat := ((at? k).map (·.1)).getD lastLine
  -- The header, up to `CONTENT`: `KEY = value ;` each.
  let mut k := 0
  let mut addrRadix := 16
  let mut dataRadix := 16
  let mut seen : List String := []
  for _ in [0:toks.size + 1] do
    let key := (word k).toUpper
    if key == "CONTENT" then break
    if k ≥ toks.size then throw ⟨lastLine, "no CONTENT BEGIN"⟩
    let ln := lineAt k
    if !["WIDTH", "DEPTH", "ADDRESS_RADIX", "DATA_RADIX"].contains key then
      throw ⟨ln, s!"{word k} is not WIDTH, DEPTH, ADDRESS_RADIX, DATA_RADIX or CONTENT"⟩
    if seen.contains key then throw ⟨ln, s!"{key} is given twice"⟩
    seen := key :: seen
    if word (k + 1) != "=" then throw ⟨ln, s!"expected = after {key}"⟩
    if word (k + 3) != ";" then throw ⟨lineAt (k + 2), s!"expected ; after {key} = {word (k + 2)}"⟩
    let v := word (k + 2)
    match key with
    | "WIDTH" =>
      match number? 10 v with
      | some w =>
        if w != data then throw ⟨ln, s!"WIDTH is {w}, and the memory's words have {data} bits"⟩
      | none => throw ⟨ln, s!"WIDTH is {v}, not a number"⟩
    | "DEPTH" =>
      match number? 10 v with
      | some d =>
        if 2 ^ addr < d then
          throw ⟨ln, s!"DEPTH is {d}, and the memory has {2 ^ addr} entries"⟩
      | none => throw ⟨ln, s!"DEPTH is {v}, not a number"⟩
    | _ =>
      match radixOf? v with
      | some r => if key == "ADDRESS_RADIX" then addrRadix := r else dataRadix := r
      | none => throw ⟨ln, s!"{key} is {v}, not HEX, DEC, BIN, OCT or UNS"⟩
    k := k + 4
  if (word (k + 1)).toUpper != "BEGIN" then throw ⟨lineAt (k + 1), "expected BEGIN after CONTENT"⟩
  k := k + 2
  -- The entries, up to `END ;`.
  let number (what : String) (radix : Nat) (j : Nat) : Except Error Nat :=
    match number? radix (word j) with
    | some v => .ok v
    | none => .error ⟨lineAt j, s!"{word j} is not {what} of {radixName radix} digits"⟩
  let mut entries : Array (Nat × Nat) := #[]
  let mut ended := false
  for _ in [0:toks.size + 1] do
    if k ≥ toks.size then break
    let ln := lineAt k
    if (word k).toUpper == "END" then
      if word (k + 1) != ";" then throw ⟨ln, "expected ; after END"⟩
      if k + 2 < toks.size then throw ⟨lineAt (k + 2), s!"{word (k + 2)} after END;"⟩
      ended := true
      break
    -- `lo`, or `[lo..hi]`, then `: v ;`.
    let (lo, hi, j) ← if word k == "[" then do
        let lo ← number "an address" addrRadix (k + 1)
        if word (k + 2) != ".." then throw ⟨lineAt (k + 2), "expected .. in a range [lo..hi]"⟩
        let hi ← number "an address" addrRadix (k + 3)
        if word (k + 4) != "]" then throw ⟨lineAt (k + 4), "expected ] after a range"⟩
        pure (lo, hi, k + 5)
      else do
        let a ← number "an address" addrRadix k
        pure (a, a, k + 1)
    if word j != ":" then throw ⟨lineAt j, s!"expected : after the address, not {word j}"⟩
    let v ← number "a word" dataRadix (j + 1)
    if word (j + 2) != ";" then throw ⟨lineAt (j + 1), s!"expected ; after the word {word (j + 1)}"⟩
    checkWord data (lineAt (j + 1)) (word (j + 1)) v
    if hi < lo then throw ⟨ln, s!"the range [{lo}..{hi}] ends before it starts"⟩
    checkAddr addr ln hi
    for a in [lo:hi + 1] do entries := entries.push (a, v)
    k := j + 3
  if !ended then throw ⟨lastLine, "no END; after the entries"⟩
  return normalize entries.toList

/-- The image in the file `path`, whose text is `src`, for a memory of
`2 ^ addr` entries of `data` bits, read in the format of its extension
(`Format.ofPath?`); or the first error, with its line (line 1 for a file
of no known format). -/
def read (path src : String) (addr data : Nat) : Except Error Image :=
  match Format.ofPath? path with
  | some .hex => readVerilog 16 addr data src
  | some .bin => readVerilog 2 addr data src
  | some .mif => readMif addr data src
  | none => .error ⟨1, s!"{path} is not a .hex, .bin or .mif file"⟩

/-! ## The writer -/

/-- The value `v` as `digits` hexadecimal digits, or more if it needs
them. -/
def hexDigits (digits v : Nat) : String :=
  let s := String.ofList (Nat.toDigits 16 v)
  String.ofList (List.replicate (digits - s.length) '0') ++ s

/-- The image `img` of a memory of `data`-bit words as a `$readmemh` file:
a comment, then `@` and an address in hexadecimal before every run of
consecutive addresses, and the run's words, one per line, each of as many
hexadecimal digits as `data` needs. With `words`, every word of a memory of
that many, from address 0 on, those the image does not give 0, so that a
`$readmemh` of it writes every word, as `tuna_bram`'s does (Yosys does not
see the words its `initial` block clears before a `$readmemh` of a sparse
file). `read` reads it back as `img` normalized, its entries past `words`
left out. -/
def toHex (data : Nat) (img : Image) (comment : String := "") (words : Option Nat := none) :
    String :=
  let digits := max 1 ((data + 3) / 4)
  let header := if comment.isEmpty then [] else [s!"// {comment}"]
  let body : List String := match words with
    | some n => Id.run do
      let mut lines : Array String := #["@0"]
      let mut rest := normalize img
      for a in [0:n] do
        match rest with
        | (b, v) :: more =>
          if b = a then
            lines := lines.push (hexDigits digits v)
            rest := more
          else lines := lines.push (hexDigits digits 0)
        | [] => lines := lines.push (hexDigits digits 0)
      return lines.toList
    | none =>
      let (lines, _) := (normalize img).foldl
        (fun (acc : Array String × Option Nat) (a, v) =>
          let lines := if acc.2 == some a then acc.1 else acc.1.push s!"@{hexDigits 1 a}"
          (lines.push (hexDigits digits v), some (a + 1)))
        (#[], none)
      lines.toList
  String.join ((header ++ body).map (· ++ "\n"))

end Tuna.MemFile
