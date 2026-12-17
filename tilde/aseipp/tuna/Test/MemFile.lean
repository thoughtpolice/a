-- SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
-- SPDX-License-Identifier: Apache-2.0

module

public import Tuna.Driver
-- Lets `#guard` read images and elaborate designs while this module
-- elaborates.
meta import Tuna.Driver

/-!
# Memory image files

The readers of `Tuna.MemFile` on the Kôika prototype's fixtures (`rom.hex`,
`rom.mif`, copied here as text and as the files of `fixtures/`), a `.bin`,
the CPU's boot image `cpu.mif`, and every error with its line; the writer
`toHex`, whose output the reader reads back; and a memory whose contents
come from a file, in a design that prints, parses back and prints the same.
While this module elaborates the checks run on the texts below; the test
program reads `fixtures/` (its path is the argument `BUILD` gives it) and
checks that the files read as the texts do.
-/

-- Exposed so that the code generator sees the definitions here as other
-- modules would, which it insists on for code whose types mention them.
@[expose] public section

open Tuna Tuna.Driver

namespace Tuna.MemFileTest

/-- The image of `src` read as the file `path` for `2 ^ addr` entries of
`data` bits, or the error as `line: message`. -/
def readAs (path src : String) (addr data : Nat) : Except String MemFile.Image :=
  (MemFile.read path src addr data).mapError (·.toString)

instance : BEq (Except String MemFile.Image) where
  beq
    | .ok a, .ok b => a == b
    | .error a, .error b => a == b
    | _, _ => false

/-- The error of elaborating a design, or `ok`. -/
def errorOf (r : Except Surface.Error Design) : String :=
  match r with
  | .ok _ => "ok"
  | .error e => e.toString

/-! ## The prototype's fixtures -/

/-- `fixtures/rom.hex` without its header: line and block comments, and a
`_` inside a word. -/
def romHex : String :=
  "// rom.hex\nDE AD BE EF\n/* a block comment\n   spanning lines */\n01 0_2 03 04\n"

/-- `fixtures/rom.mif` without its header: a block comment, the header in
another order, and a range. -/
def romMif : String :=
  "-- rom.mif\n% a block comment %\nDEPTH = 8;\nWIDTH = 8;\nADDRESS_RADIX = HEX;\n" ++
  "DATA_RADIX = HEX;\nCONTENT BEGIN\n  0 : 11;\n  1 : 22;\n  [2..4] : AA;   -- range fill\n" ++
  "  5 : 33;\nEND;\n"

/-- `fixtures/rom.bin` without its header: an address directive, and the
gap before it. -/
def romBin : String :=
  "00000001  // addr 0\n00000010  // addr 1\n@4\n11111111  // addr 4\n"

/-- What `rom.hex` holds. -/
def romHexImage : MemFile.Image :=
  [(0, 0xDE), (1, 0xAD), (2, 0xBE), (3, 0xEF), (4, 1), (5, 2), (6, 3), (7, 4)]

/-- What `rom.mif` holds. -/
def romMifImage : MemFile.Image := [(0, 0x11), (1, 0x22), (2, 0xAA), (3, 0xAA), (4, 0xAA), (5, 0x33)]

/-- What `rom.bin` holds: 2 and 3 are 0, and not listed. -/
def romBinImage : MemFile.Image := [(0, 1), (1, 2), (4, 0xFF)]

#guard readAs "rom.hex" romHex 3 8 == .ok romHexImage
#guard readAs "rom.mif" romMif 3 8 == .ok romMifImage
#guard readAs "rom.bin" romBin 3 8 == .ok romBinImage
-- The format is the extension's, so a `.bin` text read as hex differs.
#guard readAs "rom.hex" romBin 3 8 == .error "4: the word 11111111 does not fit in 8 bits"

/-- The first words of the CPU's boot image, `fixtures/cpu.mif`. -/
def cpuMifHead : String :=
  "WIDTH=32;\nDEPTH=29;\nADDRESS_RADIX=HEX;\nDATA_RADIX=HEX;\n\nCONTENT BEGIN\n  0 : a20;\n" ++
  "  1 : 10004030;\n  1c : 92000000;\nEND;\n"

#guard readAs "cpu.mif" cpuMifHead 5 32 == .ok [(0, 0xa20), (1, 0x10004030), (0x1c, 0x92000000)]

/-! ## Grammars -/

-- Radixes in any case and order, decimal addresses, octal and binary data,
-- `UNS`; a later entry of an address replaces an earlier one, and 0s are
-- not listed.
#guard readAs "a.mif" "data_radix = oct; address_radix = dec; content begin 10 : 17; 3 : 0; END;" 4 8
  == .ok [(10, 15)]
#guard readAs "a.mif" "DATA_RADIX=bin;CONTENT BEGIN 0:101; 0:110; END;" 1 3 == .ok [(0, 6)]
#guard readAs "a.mif" "DATA_RADIX=UNS;CONTENT BEGIN 0:255; END;" 1 8 == .ok [(0, 255)]
-- An image without a header: the radixes are hexadecimal.
#guard readAs "a.mif" "CONTENT BEGIN [0..1] : ff; END;" 1 8 == .ok [(0, 255), (1, 255)]
-- `@` moves where words go, back too; gaps are 0.
#guard readAs "a.hex" "@3 aa @1 bb cc" 3 8 == .ok [(1, 0xbb), (2, 0xcc), (3, 0xaa)]
#guard readAs "a.hex" "" 3 8 == .ok []

/-! ## Errors, each with its line -/

#guard readAs "a.hex" "00\n1ff\n" 3 8 == .error "2: the word 1ff does not fit in 8 bits"
#guard readAs "a.hex" "00\n\n@8 00\n" 3 8 ==
  .error "3: the address 8 is past the end of the memory's 8 entries"
#guard readAs "a.hex" "00 01 02 03 04 05 06 07 08" 3 8 ==
  .error "1: the address 8 is past the end of the memory's 8 entries"
#guard readAs "a.hex" "00\nzz\n" 3 8 == .error "2: zz is not a word of hexadecimal digits"
#guard readAs "a.bin" "0 2" 3 8 == .error "1: 2 is not a word of binary digits"
#guard readAs "a.hex" "@zz" 3 8 == .error "1: @zz is not an address, @ and hexadecimal digits"
#guard readAs "a.hex" "00\n/* open\n\n" 3 8 == .error "2: a comment /* that does not end with */"
#guard readAs "a.mif" "WIDTH=16;\nCONTENT BEGIN END;" 3 8 ==
  .error "1: WIDTH is 16, and the memory's words have 8 bits"
#guard readAs "a.mif" "\nDEPTH=9;\nCONTENT BEGIN END;" 3 8 ==
  .error "2: DEPTH is 9, and the memory has 8 entries"
#guard readAs "a.mif" "CONTENT BEGIN\n 0 : 100;\nEND;" 3 8 ==
  .error "2: the word 100 does not fit in 8 bits"
#guard readAs "a.mif" "CONTENT BEGIN\n [6..8] : 1;\nEND;" 3 8 ==
  .error "2: the address 8 is past the end of the memory's 8 entries"
#guard readAs "a.mif" "CONTENT BEGIN\n 0 : 1\nEND;" 3 8 == .error "2: expected ; after the word 1"
#guard readAs "a.mif" "CONTENT BEGIN\n 0 : g;\nEND;" 3 8 ==
  .error "2: g is not a word of hexadecimal digits"
#guard readAs "a.mif" "WIDE=8;\nCONTENT BEGIN END;" 3 8 ==
  .error "1: WIDE is not WIDTH, DEPTH, ADDRESS_RADIX, DATA_RADIX or CONTENT"
#guard readAs "a.mif" "DATA_RADIX=TEN;\nCONTENT BEGIN END;" 3 8 ==
  .error "1: DATA_RADIX is TEN, not HEX, DEC, BIN, OCT or UNS"
#guard readAs "a.mif" "% open\nCONTENT BEGIN END;" 3 8 == .error "1: a comment % that does not end with %"
#guard readAs "a.mif" "CONTENT BEGIN\n 0 : 1;\n" 3 8 == .error "2: no END; after the entries"
#guard readAs "a.mif" "WIDTH=8;\n" 3 8 == .error "1: no CONTENT BEGIN"
#guard readAs "a.txt" "00" 3 8 == .error "1: a.txt is not a .hex, .bin or .mif file"

/-! ## The writer -/

/-- Whether `toHex` writes `img` so that `read` reads it back. -/
def writesBack (addr data : Nat) (img : MemFile.Image) : Bool :=
  readAs "x.hex" (MemFile.toHex data img "a comment") addr data == .ok (MemFile.normalize img) &&
  -- And every word of the memory, as `tuna images` writes it.
  readAs "x.hex" (MemFile.toHex data img (words := some (2 ^ addr))) addr data ==
    .ok (MemFile.normalize img)

#guard writesBack 3 8 romHexImage
#guard writesBack 3 8 romMifImage
#guard writesBack 3 8 romBinImage
#guard writesBack 5 32 [(0, 0xa20), (1, 0x10004030), (0x1c, 0x92000000)]
#guard writesBack 12 1 [(4095, 1), (7, 1), (8, 1)]
#guard writesBack 4 70 [(3, 2 ^ 69), (0, 0)]
#guard MemFile.toHex 8 [(4, 0xff), (0, 1), (1, 2)] ==
  "@0\n01\n02\n@4\nff\n"
#guard MemFile.toHex 8 [(4, 0xff), (0, 1), (1, 2)] (words := some 6) ==
  "@0\n01\n02\n00\n00\nff\n00\n"

/-! ## A memory from a file -/

/-- A design whose memory holds the image of `rom.hex`, and whose rule
copies its entry 3 to a register. -/
def romDesign : String :=
  "design rom\n" ++
  "module top @(clk) : {}\n" ++
  "  reg r : bits 8 @clk = 0\n" ++
  "  mem m : [bits 3] bits 8 @clk = file \"rom.hex\"\n" ++
  "  rule go @clk =\n" ++
  "    r.wr0(m.rd0(3))\n" ++
  "  schedule clk = [go]\n"

/-- The design elaborated with `rom.hex`. -/
def romParsed : Except String Design :=
  (Design.parse romDesign [("rom.hex", .ok romHex)]).mapError (·.toString)

-- The contents print in the usual form, and read back to the same text.
#guard match romParsed with
  | .ok d =>
    d.toString.contains "mem m : [bits 3] bits 8 @clk = [0xde#8, 0xad#8, 0xbe#8, 0xef#8, 0x01#8," &&
      (match Design.parse d.toString with
       | .ok d' => d'.toString == d.toString
       | .error _ => false)
  | .error _ => false
-- An image that does not fit, a file not given, one that could not be read.
#guard errorOf (Design.parse romDesign [("rom.hex", .ok "1ff")]) ==
  "4:39: rom.hex:1: the word 1ff does not fit in 8 bits"
#guard errorOf (Design.parse romDesign) == "4:39: cannot read rom.hex"
#guard errorOf (Design.parse romDesign [("rom.hex", .error "no such file")]) ==
  "4:39: cannot read rom.hex: no such file"
-- The driver reads a design's images relative to its directory.
#guard filesToRead ["run", "d/x.tuna"] Examples.all [("d/x.tuna", .ok romDesign)] ==
  [("d/x.tuna", false), ("d/rom.hex", false)]
#guard (exec ["run", "d/x.tuna", "1"] [("d/x.tuna", .ok romDesign), ("d/rom.hex", .ok romHex)]).out.contains
  "r := 0xef#8"
#guard (exec ["run", "d/x.tuna"] [("d/x.tuna", .ok romDesign)]).err ==
  "tuna: d/x.tuna:4:39: cannot read rom.hex\n"

end Tuna.MemFileTest

open Tuna.MemFileTest in
/-- Reads `rom.hex`, `rom.mif`, `rom.bin` and `cpu.mif` of the directory
`dir` (`fixtures/`) and checks that they read as the texts above do. -/
def main (args : List String) : IO UInt32 := do
  let [dir] := args | IO.eprintln "usage: memfile--bin <fixtures dir>"; return 2
  let mut failed := false
  for (file, addr, data, want) in
      [("rom.hex", 3, 8, romHexImage), ("rom.mif", 3, 8, romMifImage),
       ("rom.bin", 3, 8, romBinImage)] do
    let got := readAs file (← IO.FS.readFile s!"{dir}/{file}") addr data
    if got != .ok want then
      IO.eprintln s!"{dir}/{file}: read as {repr got}, not {repr want}"
      failed := true
    else IO.println s!"{dir}/{file}: {want.length} entries"
  match readAs "cpu.mif" (← IO.FS.readFile s!"{dir}/cpu.mif") 5 32 with
  | .ok img =>
    if img.length != 29 || img.head? != some (0, 0xa20) || img.getLast? != some (0x1c, 0x92000000)
    then
      IO.eprintln s!"{dir}/cpu.mif: read as {repr img}"
      failed := true
    else IO.println s!"{dir}/cpu.mif: {img.length} entries"
  | .error e => IO.eprintln s!"{dir}/cpu.mif:{e}"; failed := true
  return if failed then 1 else 0
