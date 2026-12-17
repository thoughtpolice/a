-- SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
-- SPDX-License-Identifier: Apache-2.0

module

public import Tuna.Driver
public import Tuna.Examples
-- Lets `#guard` run the reader and the program while this module elaborates.
meta import Tuna.Driver
meta import Tuna.Examples

/-!
# Stimuli

The reader of stimulus files (`Tuna.Stimulus`), checked while this module
elaborates: its words and values, the events it reads from good lines,
every error it reports with its line, `fit` and `cycles`, and `tuna run
--stimulus` through `Driver.exec`, with the plain and the formatted trace.
The `sim-*-stim` and `sim-stim-errors` targets of `BUILD` compare the
same with the C++ simulator's reader.
-/

-- Exposed so that the code generator sees the definitions here as other
-- modules would, which it insists on for code whose types mention them.
@[expose] public section

open Tuna Tuna.Examples Tuna.Driver

namespace Tuna.StimulusTest

/-! ## Words and values -/

#guard Stimulus.words "  tick clk\tput=0x05#8  # a comment" == ["tick", "clk", "put=0x05#8"]
#guard Stimulus.words "tick clk put=5#8#" == ["tick", "clk", "put=5#8#"]
#guard Stimulus.words "#8 tick" == [] && Stimulus.words "" == [] && Stimulus.words "tick\r" == ["tick"]

-- The IR's literals: a binary one has as many bits as digits.
#guard Stimulus.parseValue "42" == some (42, none)
#guard Stimulus.parseValue "0x2a" == some (42, none) && Stimulus.parseValue "0X2A#8" == some (42, some 8)
#guard Stimulus.parseValue "0b0101" == some (5, some 4) && Stimulus.parseValue "0b101#8" == some (5, some 8)
#guard Stimulus.parseValue "tt" == some (0, some 0) && Stimulus.parseValue "007#08" == some (7, some 8)
#guard ["", "0x", "0b2", "5#", "#8", "12ab", "0x5#8x", "tt#0", "-1", "0x-1", "5#x"].all
  (Stimulus.parseValue · == none)

/-! ## Events -/

/-- The events of the stimulus `stim` for `D` as stimulus lines
(`Stimulus.describe`), or its error. -/
def events (D : Design) (stim : String) : String :=
  match Stimulus.parse D stim with
  | .ok evs => "; ".intercalate (evs.map Stimulus.describe)
  | .error e => "error " ++ e.toString

/-- A design with inputs and outputs on two clocks, one of them 128 bits
wide, an input that takes no argument, and three resets. -/
def twoText : String := "design two\nmodule top @(clk, clkB, r1 : sync @clk, r2 : async @clkB, r3 : sync @clkB) : { value get : unit -> bits 8 @clk; value peek : bits 4 -> bits 8 @clkB; action put : bits 8 @clk; action ping : unit @clk; action wide : bits 128 @clkB }\n  reg v : bits 8 @clk = 0 reset r1\n  reg w : bits 128 @clkB = 0 reset r2\n  rule bump @clk =\n    v.wr1(v.rd1 + 1)\n  method get(arg) =\n    v.rd1\n  method peek(arg) =\n    slice[0,8](w.rd0) + zext[8](arg)\n  method put(arg) =\n    v.wr0(arg)\n  method ping(arg) =\n    skip\n  method wide(arg) =\n    w.wr0(arg)\n  schedule clk = [action put; action ping; value get; bump]\n  schedule clkB = [value peek; action wide]\n"

/-- `events` for the design of `twoText`. -/
def twoEvents (stim : String) : String :=
  match Design.parse twoText with
  | .ok D => events D stim
  | .error e => "the design: " ++ e.toString

-- Inputs, outputs and resets, in any order and shown in declaration order;
-- an output read with 0 is not shown, nor is a unit output's `tt`.
#guard events io.design "tick clk\n\n# nothing\ntick clk put=0x05#8 get=tt\n  tick clk put=255 # x\n" ==
  "tick clk; tick clk [put=0x05#8]; tick clk [put=0xff#8]"
#guard twoEvents "tick clk ping=tt r1 put=0b00000001 get=0\ntick clkB peek=0xf r3 wide=0x1#128 r2" ==
  "tick clk [put=0x01#8 ping=0x0#0 r1]; tick clkB [wide=0x00000000000000000000000000000001#128 peek=0xf#4 r2 r3]"
#guard twoEvents ("tick clkB wide=" ++ toString (2 ^ 128 - 1)) ==
  "tick clkB [wide=0xffffffffffffffffffffffffffffffff#128]"
#guard twoEvents "async r2\nasync r2" == "async r2; async r2"
#guard events twoClocks.design "tick clkA rstA\nasync rstB\ntick clkB rstB" ==
  "tick clkA [rstA]; async rstB; tick clkB [rstB]"
#guard events io.design "" == "" && events io.design "\n# only a comment\n\n" == ""

-- Every error, with its line.
#guard events io.design "tick clk\ntock clk" == "error 2: expected tick or async, found tock"
#guard events io.design "tick # a comment" == "error 1: expected a clock after tick"
#guard events io.design "tick clkB" == "error 1: no clock named clkB; the clocks are clk"
#guard events twoClocks.design "tick clk" ==
  "error 1: no clock named clk; the clocks are clkA, clkB"
#guard events { name := "none", iface := .empty, top := .node' (.noMethodsOn [] [] [] fun _ => []) .nil }
    "tick clk" ==
  "error 1: no clock named clk; the design has no clocks"
#guard events io.design "tick clk foo=1" == "error 1: no input or output named foo"
#guard events io.design "tick clk put" == "error 1: put needs a value, put=v"
#guard events io.design "tick clk get" == "error 1: get needs a value, get=v"
#guard events io.design "tick clk rst" == "error 1: no reset named rst"
#guard events io.design "tick clk put=1 put=2" == "error 1: put given twice"
#guard events io.design "tick clk get=0 get=0" == "error 1: get given twice"
#guard events io.design "tick clk put=" == "error 1: expected a value after put="
#guard events io.design "tick clk =5" == "error 1: expected a name before = in =5"
#guard events io.design "tick clk put==5" == "error 1: =5 is not a value"
#guard events io.design "tick clk put=0x" == "error 1: 0x is not a value"
#guard events io.design "tick clk put=0x05#4" == "error 1: put takes bits 8, not 0x05#4"
#guard events io.design "tick clk put=0b101" == "error 1: put takes bits 8, not 0b101"
#guard events io.design "\n\ntick clk put=256" == "error 3: 256 does not fit in 8 bits"
#guard events io.design "tick clk put=0x100#8" == "error 1: 0x100#8 does not fit in 8 bits"
#guard events io.design "tick clk get=1" == "error 1: 1 does not fit in 0 bits"
#guard twoEvents ("tick clkB wide=" ++ toString (2 ^ 128)) ==
  s!"error 1: {2 ^ 128} does not fit in 128 bits"
#guard events io.design "async" == "error 1: async takes one reset"
#guard events twoClocks.design "async rstB rstA" == "error 1: async takes one reset"
#guard events twoClocks.design "async nope" == "error 1: no reset named nope"
#guard events twoClocks.design "async rstA" ==
  "error 1: rstA is synchronous; assert it on a tick of clkA"
#guard events twoClocks.design "tick clkA rstB" == "error 1: rstB is on clock clkB, not clkA"
#guard events twoClocks.design "tick clkA rstA rstA" == "error 1: rstA given twice"
#guard events twoClocks.design "tick clkA rstA=1" ==
  "error 1: rstA is a reset, asserted without a value"
#guard twoEvents "tick clk peek=1" == "error 1: peek is on clock clkB, not clk"
#guard twoEvents "tick clkB put=1" == "error 1: put is on clock clk, not clkB"
-- The first error is the one reported.
#guard events io.design "tick clk put=1\ntick clk put=x\ntock" == "error 2: x is not a value"

/-! ## Runs of `n` cycles -/

/-- `fit` of the stimulus `stim` for `D` to `n` cycles, as stimulus
lines. -/
def fitted (D : Design) (n : Nat) (stim : String) : String :=
  match Stimulus.parse D stim with
  | .ok evs => "; ".intercalate ((Stimulus.fit D n evs).map Stimulus.describe)
  | .error e => "error " ++ e.toString

-- Without a stimulus, `n` cycles of every clock in declaration order.
#guard (Stimulus.cycles twoClocks.design 2).map Stimulus.describe ==
  ["tick clkA", "tick clkB", "tick clkA", "tick clkB"]
-- A stimulus is cut where a clock would tick more than `n` times, and
-- padded until every clock has ticked `n` times, by tick number.
#guard fitted twoClocks.design 2 "tick clkA rstA\ntick clkA\nasync rstB\ntick clkA\ntick clkB" ==
  "tick clkA [rstA]; tick clkA; async rstB; tick clkB; tick clkB"
#guard fitted twoClocks.design 3 "tick clkB\ntick clkB\nasync rstB" ==
  "tick clkB; tick clkB; async rstB; tick clkA; tick clkA; tick clkA; tick clkB"
#guard fitted twoClocks.design 0 "async rstB\ntick clkA\nasync rstB" == "async rstB"
#guard fitted io.design 2 "tick clk put=1\ntick clk put=2\ntick clk put=3" ==
  "tick clk [put=0x01#8]; tick clk [put=0x02#8]"

/-! ## `tuna run --stimulus` -/

/-- The files `Main` would have read. -/
def files : Files :=
  [("io.stim", .ok "tick clk\ntick clk put=0x05#8\n"),
   ("two.stim", .ok "tick clkA\ntick clkB\ntick clkA rstA\nasync rstB\ntick clkB rstB\n"),
   ("cycles.stim", .ok "tick clkA\ntick clkB\ntick clkA\ntick clkB\ntick clkA\ntick clkB\n"),
   ("empty.stim", .ok ""), ("bad.stim", .ok "tick clk\ntick clk put=0x5#4\n"),
   ("gone.stim", .error "no such file or directory"), ("two.tuna", .ok twoText)]

-- Each tick's line shows what the stimulus drove and asserted.
#guard exec ["run", "--plain", "io", "--stimulus", "io.stim"] files ==
  { out := "initial\n  v = 0x00#8\ntick 1 clk: fired bump; get = 0x00#8\n  v = 0x01#8\n" ++
      "tick 2 clk [put=0x05#8]: fired bump; get = 0x05#8; put ok\n  v = 0x06#8\n" }
#guard exec ["run", "io", "--stimulus", "io.stim"] files == { out := r#"io: 2 events of a stimulus on clk, mode fjfj
initial: { v := 0x00#8 }
cycle 1 @clk
  fired: bump
  outputs: get = 0x00#8
  state: { v := 0x01#8 }
cycle 2 @clk [put=0x05#8]
  fired: bump
  outputs: get = 0x05#8, put ok
  state: { v := 0x06#8 }
final: { v := 0x06#8 }
"# }
-- Ticks are numbered per clock; a synchronous reset takes effect at the
-- commit, an asynchronous one between ticks.
#guard exec ["run", "--plain", "twoClocks", "--stimulus", "two.stim"] files ==
  { out := "initial\n  a = 0x00#8\n  s1 = 0x00#8\n  s2 = 0x00#8\n" ++
      "tick 1 clkA: fired countA\n  a = 0x01#8\n  s1 = 0x00#8\n  s2 = 0x00#8\n" ++
      "tick 1 clkB: fired sync2 sync1\n  a = 0x01#8\n  s1 = 0x01#8\n  s2 = 0x00#8\n" ++
      "tick 2 clkA [rstA]: fired countA\n  a = 0x00#8\n  s1 = 0x01#8\n  s2 = 0x00#8\n" ++
      "async rstB\n  a = 0x00#8\n  s1 = 0x00#8\n  s2 = 0x00#8\n" ++
      "tick 2 clkB [rstB]: fired sync2 sync1\n  a = 0x00#8\n  s1 = 0x00#8\n  s2 = 0x00#8\n" }
#guard ((exec ["run", "twoClocks", "--stimulus", "two.stim"] files).out.splitOn "\n").take 8 ==
  ["twoClocks: 5 events of a stimulus on clkA, clkB, mode fjfj",
   "initial: { a := 0x00#8, s1 := 0x00#8, s2 := 0x00#8 }", "cycle 1 @clkA", "  fired: countA",
   "  state: { a := 0x01#8, s1 := 0x00#8, s2 := 0x00#8 }", "cycle 1 @clkB",
   "  fired: sync2, sync1", "  state: { a := 0x01#8, s1 := 0x01#8, s2 := 0x00#8 }"]
#guard ((exec ["run", "twoClocks", "--stimulus", "two.stim"] files).out.splitOn "\n").contains
  "async rstB"
-- The ticks of `n` cycles as a stimulus, or the empty stimulus fitted to `n`
-- cycles, give the trace of `n` cycles.
#guard exec ["run", "--plain", "twoClocks", "--stimulus", "cycles.stim"] files ==
  exec ["run", "--plain", "twoClocks", "3"]
#guard exec ["run", "--plain", "--flatten", "fifoPipe", "4", "--stimulus", "empty.stim"] files ==
  exec ["run", "--plain", "--flatten", "fifoPipe", "4"]
#guard exec ["run", "--plain", "io", "1", "--stimulus", "io.stim"] files ==
  exec ["run", "--plain", "io", "1"]
-- A design file takes a stimulus too.
#guard ((exec ["run", "--plain", "two.tuna", "1", "--stimulus", "two.stim"] files).err) ==
  "tuna: two.stim:1: no clock named clkA; the clocks are clk, clkB\n"
#guard ((exec ["run", "--plain", "two.tuna", "--stimulus", "empty.stim"] files).out) ==
  "initial\n  v = 0x00#8\n  w = 0x00000000000000000000000000000000#128\n"

-- Errors go to standard error with exit code 2, a stimulus's with its line.
#guard exec ["run", "io", "--stimulus", "bad.stim"] files ==
  { err := "tuna: bad.stim:2: put takes bits 8, not 0x5#4\n", code := 2 }
#guard exec ["run", "io", "--stimulus", "gone.stim"] files ==
  { err := "tuna: cannot read gone.stim: no such file or directory\n", code := 2 }
#guard exec ["run", "io", "--stimulus", "unread.stim"] files ==
  { err := "tuna: cannot read unread.stim\n", code := 2 }
#guard (exec ["print", "io", "--stimulus", "io.stim"] files).err.startsWith
  "tuna: --stimulus is an option of run only\nusage:"
#guard (exec ["run", "io", "--stimulus"] files).err.startsWith "tuna: --stimulus needs a file\n"
#guard (exec ["run", "io", "--stimulus", "io.stim", "--stimulus", "io.stim"] files).err.startsWith
  "tuna: --stimulus given twice\n"
#guard [["print", "io", "--stimulus", "io.stim"], ["run", "io", "--stimulus"],
    ["run", "io", "x", "--stimulus", "io.stim"]].all fun a =>
  (exec a files).code == 2 && (exec a files).out.isEmpty

end Tuna.StimulusTest
