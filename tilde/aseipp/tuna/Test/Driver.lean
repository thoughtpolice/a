-- SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
-- SPDX-License-Identifier: Apache-2.0

module

public import Tuna.Driver
-- Lets `#guard` run the program while this module elaborates.
meta import Tuna.Driver

/-!
# The command-line driver

`Driver.exec` is what the `tuna` program prints and its exit code, so the
program can be run here as a function: each command on an example, with
its output where it is short enough to read, and every way to call it
wrongly. The `cli-*` targets run the program itself.
-/

-- Exposed so that the code generator sees the definitions here as other
-- modules would, which it insists on for code whose types mention them.
@[expose] public section

open Tuna Tuna.Examples Tuna.Driver

/-! ## Commands -/

#guard exec ["list"] ==
  { out := "increment\nswap\naborts\nconditionalAbort\ncollatz\ncollatzEhr\nfwd\nblocked\n" ++
      "parallel\noraat\npipeline\nfifoPipe\nfifoPipe2\nfjfjViolation\ntwoClocks\nio\nmemSum\n" ++
      "memFwd\n" ++
      "memConflict\ndma\nclockDomains\nresetDomains\n" }
-- Every design of the registry is found by its name, and is the design of
-- that name.
#guard all.all fun e => (find e.name).map (·.design.name) == some e.name
#guard (find "pipeline").isSome && (find "fifo1").isNone

#guard exec ["print", "fifoPipe"] == { out := fifoPipe.design.toString ++ "\n" }
#guard exec ["flatten", "fifoPipe"] == { out := fifoPipe.design.flatten.toString ++ "\n" }
-- A design without sub-modules is its own flattening.
#guard exec ["flatten", "collatz"] == exec ["print", "collatz"]
#guard ((exec ["flatten", "fjfjViolation"]).out.splitOn "\n").contains "    q.tok.deq();"

#guard exec ["check", "twoClocks"] ==
  { out := "twoClocks: well formed, 2 lints\n" ++
      "  lint: (top): sync1, on clkB, reads a.rd0, on clkA\n" ++
      "  lint: (top): register s2 is never read\n" }
#guard exec ["check", "swap"] == { out := "swap: well formed, 0 lints\n" }

-- From 7, both rules fire in every cycle: 7 is odd, so `multiply` gives 22;
-- 22 is even but not a multiple of 4, so `divide` gives 11 and `multiply`
-- 34; and 34 likewise gives 52.
#guard exec ["run", "collatzEhr", "3"] == { out := r#"collatzEhr: 3 cycles of clk, mode fjfj
initial: { r := 0x07#8 }
cycle 1 @clk
  fired: divide, multiply
  state: { r := 0x16#8 }
cycle 2 @clk
  fired: divide, multiply
  state: { r := 0x22#8 }
cycle 3 @clk
  fired: divide, multiply
  state: { r := 0x34#8 }
final: { r := 0x34#8 }
"# }

-- Five cycles unless told otherwise; one tick of each clock per cycle, in
-- the order the design declares them.
#guard ((exec ["run", "collatzEhr"]).out.splitOn "\ncycle ").length == 6
#guard ((exec ["run", "twoClocks", "2"]).out.splitOn "\n").filter (·.startsWith "cycle") ==
  ["cycle 1 @clkA", "cycle 1 @clkB", "cycle 2 @clkA", "cycle 2 @clkB"]

-- A failed rule is reported with why, and the design's outputs with what
-- they returned.
#guard ((exec ["run", "pipeline", "1"]).out.splitOn "\n").take 6 ==
  ["pipeline: 1 cycle of clk, mode fjfj",
   "initial: { clock := 0x00#8, input := 0x00#8, r := 0x00#8, empty := 0x1#1,",
   "  out := 0x00#8, input_stream := (), f1 := (), f2 := () }",
   "cycle 1 @clk",
   "  fired: feed_pipeline, do_f1",
   "  failed: do_f2 (abort)"]
#guard ((exec ["run", "io", "1"]).out.splitOn "\n").take 6 ==
  ["io: 1 cycle of clk, mode fjfj", "initial: { v := 0x00#8 }", "cycle 1 @clk",
   "  fired: bump", "  outputs: get = 0x00#8", "  state: { v := 0x01#8 }"]

-- The kernel: `incr`, `copy`, `decr` one at a time, as the cycle in which
-- all three fire explains them (Kôika §4).
#guard exec ["fire", "oraat", "incr", "copy", "decr"] ==
  { out := r#"oraat: 3 rules one at a time, mode fjfj
initial: { x := 0x00#8, y := 0x00#8 }
fire incr
  state: { x := 0x01#8, y := 0x00#8 }
fire copy
  state: { x := 0x01#8, y := 0x01#8 }
fire decr
  state: { x := 0x00#8, y := 0x01#8 }
"# }

-- A rule that fails leaves the state as it was, and the run goes on.
#guard exec ["fire", "fjfjViolation", "enq_deq"] ==
  { out := r#"fjfjViolation: 1 rule one at a time, mode fjfj
initial: { q := { valid := 0x0#1, data := 0x00#8 } }
fire enq_deq
  failed: a second action call on q
  state: { q := { valid := 0x0#1, data := 0x00#8 } }
"# }

-- A memory's state is its first entries. In a cycle `readSame` sees
-- `writer`'s write through port 1, and `readOther` the memory.
#guard exec ["run", "memFwd", "1"] == { out := r#"memFwd: 1 cycle of clk, mode fjfj
initial: { rf := [0xa0#8, 0xa1#8, 0xa2#8, 0xa3#8], x := 0x2a#8, y := 0x00#8,
  z := 0x00#8 }
cycle 1 @clk
  fired: writer, readSame, readOther
  state: { rf := [0x2a#8, 0xa1#8, 0xa2#8, 0xa3#8], x := 0x2a#8, y := 0x2a#8,
    z := 0xa1#8 }
final: { rf := [0x2a#8, 0xa1#8, 0xa2#8, 0xa3#8], x := 0x2a#8, y := 0x2a#8,
  z := 0xa1#8 }
"# }

-- Two writes of one memory conflict in a cycle, whatever the addresses, and
-- not one at a time.
#guard ((exec ["run", "memConflict", "1"]).out.splitOn "\n").take 5 ==
  ["memConflict: 1 cycle of clk, mode fjfj", "initial: { rf := [0x00#8, 0x00#8, 0x00#8, 0x00#8] }",
   "cycle 1 @clk", "  fired: first",
   "  failed: second (rf.wr0 after a write or an rd1 in the cycle)"]
#guard ((exec ["fire", "memConflict", "first", "second"]).out.splitOn "\n").contains
  "  state: { rf := [0x11#8, 0x22#8, 0x00#8, 0x00#8] }"
#guard exec ["check", "memSum"] ==
  { out := "memSum: well formed, 1 lint\n  lint: (top): memory rf is never written\n" }

/-! ## Modes -/

-- `--mode` can come anywhere.
#guard exec ["--mode", "strict", "run", "collatzEhr", "2"] ==
  exec ["run", "collatzEhr", "--mode", "strict", "2"]
#guard ((exec ["run", "collatzEhr", "1", "--mode", "strict"]).out.splitOn "\n").head? ==
  some "collatzEhr: 1 cycle of clk, mode strict"
-- A second action call on one instance fails in every mode.
#guard [Mode.fjfj, .strict].all fun m =>
  ((exec ["fire", "fjfjViolation", "enq_deq", "--mode", m.name]).out.splitOn "\n").contains
    "  failed: a second action call on q"

/-! ## Flattening first -/

-- `--flatten` gives every command the example flattened, wherever it is.
#guard exec ["print", "--flatten", "fifoPipe"] == exec ["flatten", "fifoPipe"]
#guard exec ["--flatten", "run", "fifoPipe", "2"] ==
  { out := render (runDesign .fjfj .empty fifoPipe.design.flatten 2) }
#guard exec ["verilog", "fifoPipe", "--flatten"] == { out := fifoPipe.design.flatten.toVerilog.toOption.get! }
#guard (exec ["verilog", "fifoPipe"]).err.startsWith
  "tuna: fifoPipe cannot be compiled: its top module has a sub-module, and only flat modules compile (`--flatten` flattens it)"
-- A flat design is its own flattening.
#guard exec ["--flatten", "run", "collatzEhr", "2"] == exec ["run", "collatzEhr", "2"]

/-! ## Options and the commands they apply to

An option applies to the commands its entry of `optionTable` lists, and
given to any other is an error, rather than ignored. -/

-- The simulator and the circuits are `fjfj`'s whatever `--mode` says.
#guard (exec ["cpp", "collatz", "--mode", "strict"]).err.startsWith
  "tuna: --mode is an option of run and fire only\nusage:"
#guard (exec ["--mode", "fjfj", "verilog", "collatz"]).code == 2
#guard (exec ["print", "collatz", "--plain"]).err.startsWith
  "tuna: --plain is an option of run only\nusage:"
#guard (exec ["fire", "oraat", "incr", "--plain"]).code == 2
#guard (exec ["run", "collatz", "--externs"]).err.startsWith
  "tuna: --externs is an option of verilog only\nusage:"
#guard (exec ["verilog", "collatz", "--rtl"]).err.startsWith
  "tuna: --rtl is an option of run only\nusage:"
#guard (exec ["list", "--flatten"]).err.startsWith
  ("tuna: --flatten is an option of print, flatten, check, run, fire, verilog, images, parse, " ++
    "cpp and testbench only\n")
-- Nor does the usage take one.
#guard (exec ["--plain"]).err.startsWith "tuna: --plain is an option of run only\n"
-- The option is refused before the command's arguments are looked at, and
-- the first in the order of the table is the one reported.
#guard (exec ["print", "--externs"]).err.startsWith "tuna: --externs is an option of verilog only\n"
#guard (exec ["print", "x", "--stimulus", "s", "--mode", "fjfj"]).err.startsWith
  "tuna: --mode is an option of run and fire only\n"
-- An unknown command is reported as one, whatever its options.
#guard (exec ["frobnicate", "--plain"]).err.startsWith "tuna: unknown command frobnicate\n"
-- Every command refuses `--plain` but `run`, and takes `--flatten` but
-- `list` and `externs`; nothing is printed on standard output.
#guard commands.all fun cmd =>
  let o := exec [cmd, "collatz", "--plain"]
  (o.err.startsWith "tuna: --plain is an option of run only\n" && o.code == 2 && o.out.isEmpty) ==
    (cmd != "run")
#guard commands.all fun cmd =>
  (exec [cmd, "collatz", "--flatten"]).err.startsWith "tuna: --flatten is an option of" ==
    ["list", "externs"].contains cmd

/-! ## The files `main` reads

Those that `exec` looks up, found as `exec` finds the options: the
stimulus file, and the design argument of a command that takes one, only
if it exists unless it ends in `.tuna`, and not if it names an example. -/

#guard filesToRead ["run", "--plain", "io", "3", "--stimulus", "s.txt"] == [("s.txt", false)]
#guard filesToRead ["run", "d.tuna", "--stimulus", "s.stim"] ==
  [("s.stim", false), ("d.tuna", false)]
#guard filesToRead ["print", "some/design"] == [("some/design", true)]
-- Neither a rule nor a number of cycles, nor the value of `--mode`, is a
-- file; nor is anything after a command that takes no design.
#guard filesToRead ["fire", "c.tuna", "r.tuna"] == [("c.tuna", false)]
#guard filesToRead ["--mode", "strict", "run", "collatz", "5"] == []
#guard filesToRead ["list", "x.tuna"] == []
-- An example's name is a file only where the registry has no such entry.
#guard filesToRead ["cpp", "collatz"] == [] && filesToRead ["cpp", "collatz"] [] == [("collatz", true)]
-- Arguments that `exec` refuses name no file.
#guard filesToRead ["run", "io", "--stimulus"] == []

/-! ## A design that is not well formed -/

/-- `increment` without its rule in the schedule. -/
def unscheduled : Entry :=
  .of
    { name := "unscheduled", clocks := ["clk"], resets := [], iface := .empty,
      top := .node' (.noMethods [increment.increment] fun _ => [])
        (.cons "r" (.reg increment.r) .nil) }

#guard check unscheduled ==
  { out := "unscheduled: 1 problem, 0 lints\n" ++
      "  problem: (top): rule increment is not in the schedule of its clock clk\n",
    code := 1 }

/-! ## Errors

Everything that is not a command reports itself on standard error and
exits with 2. -/

#guard exec ["print", "nope"] ==
  { err := "tuna: no example named nope; `tuna list` lists them\n", code := 2 }
#guard exec ["fire", "oraat", "incr", "nope"] ==
  { err := "tuna: oraat has no rule named nope; its rules are incr, copy, decr\n", code := 2 }
#guard (exec ["run", "collatzEhr", "x"]).code == 2
#guard (exec ["run", "collatzEhr", "--mode", "fast"]).code == 2
#guard (exec ["run", "collatzEhr", "--mode"]).code == 2
#guard (exec ["run", "collatzEhr", "--mode", "fjfj", "--mode", "strict"]).code == 2
#guard (exec ["run", "collatzEhr", "--mode", "koika"]).code == 2
#guard (exec ["run", "collatzEhr", "--verbose"]).code == 2
#guard (exec ["frobnicate"]).code == 2
#guard (exec ["print"]).code == 2
#guard (exec ["flatten"]).code == 2
#guard (exec ["flatten", "nope"]).code == 2
#guard (exec ["list", "extra"]).code == 2
#guard (exec ["frobnicate"]).err.startsWith "tuna: unknown command frobnicate\nusage:"
#guard (exec ["print"]).err.startsWith "tuna: wrong arguments for print\nusage:"
-- Errors print nothing on standard output.
#guard [["print", "nope"], ["run", "collatzEhr", "x"], ["frobnicate"]].all fun a =>
  (exec a).out.isEmpty

-- Without a command, or asked for help, the program says how to use it.
#guard exec [] == { out := usage }
#guard exec ["help"] == { out := usage } && exec ["--help"] == { out := usage }

/-! ## Memories larger than the backends support

Every command that writes a memory's contents down refuses one of more than
`2 ^ 20` entries, with one message (`Mem.unsupported?`): `cpp`, `verilog`,
`print`, `flatten` and `run --plain`, and `check` reports it as an error.
The cycle semantics takes it, so `run` without `--plain` and `fire` do. -/

/-- A memory of `2 ^ 24` bytes, all 0, and a rule writing it. The bounds
are proved by hand, as `decide` does not see through `Mem.mk'`. -/
def huge : Design where
  name := "huge"
  clocks := ["clk"]
  resets := []
  iface := .empty
  top := .node' (S := [("big", (Mem.mk' 24 8 0).iface)])
    (.noMethods [⟨"poke", "clk", .act 0 0 (.const 1) Nat.zero_lt_one (by simp [Mem.iface])⟩]
      (Body.singleClock "clk" [.ruleAt 0 Nat.zero_lt_one]))
    (.cons "big" (.mem (.mk' 24 8 0)) .nil)

/-- What every backend says of it. -/
def hugeWhy : String := "memory big has 2 ^ 24 entries (up to 2 ^ 20 are supported)"

#guard cpp (.of huge) == { err := s!"tuna: huge cannot be compiled to C++: {hugeWhy}\n", code := 2 }
#guard verilog (.of huge) == { err := s!"tuna: huge cannot be compiled: {hugeWhy}\n", code := 2 }
#guard print (.of huge) == { err := s!"tuna: huge cannot be printed: {hugeWhy}\n", code := 2 }
#guard flatten (.of huge) == { err := s!"tuna: huge cannot be printed: {hugeWhy}\n", code := 2 }
#guard run .fjfj (.of huge) 1 true ==
  { err := s!"tuna: huge cannot be traced: {hugeWhy}\n", code := 2 }
#guard runStimulus .fjfj (.of huge) "s.stim" "tick clk\n" none true ==
  { err := s!"tuna: huge cannot be traced: {hugeWhy}\n", code := 2 }
#guard check (.of huge) ==
  { out := s!"huge: well formed, 1 unsupported memory, 1 lint\n  unsupported: {hugeWhy}\n" ++
      "  lint: (top): memory big is never read\n",
    code := 1 }
#guard (run .fjfj (.of huge) 1).code == 0 && (fire .fjfj (.of huge) ["poke"]).code == 0
-- The library's printer writes its entry 0, which does not read back.
#guard match Design.parse huge.toString with
  | .error e => e.msg == hugeWhy
  | .ok _ => false
