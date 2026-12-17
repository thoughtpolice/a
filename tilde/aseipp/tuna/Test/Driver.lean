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
      "memConflict\ndma\nclockDomains\nresetDomains\nresetLevels\n" }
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

-- A rule that fails leaves the state as it was, and the run goes on. The
-- design as written (`--no-opt`), whose state is its instance's.
#guard exec ["fire", "--no-opt", "fjfjViolation", "enq_deq"] ==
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
  ((exec ["fire", "--no-opt", "fjfjViolation", "enq_deq", "--mode", m.name]).out.splitOn "\n").contains
    "  failed: a second action call on q"

/-! ## Flattening first -/

-- `--flatten` gives every command the example flattened, wherever it is.
#guard exec ["print", "--flatten", "fifoPipe"] == exec ["flatten", "fifoPipe"]
#guard exec ["--flatten", "run", "fifoPipe", "2"] ==
  { out := render (runDesign .fjfj .empty fifoPipe.design.flatten 2) }
#guard exec ["verilog", "fifoPipe", "--flatten"] == { out := fifoPipe.design.flatten.toVerilog.toOption.get! }
#guard (exec ["verilog", "--no-opt", "fifoPipe"]).err.startsWith
  "tuna: fifoPipe cannot be compiled: its top module has a sub-module, and only flat modules compile (`--flatten` flattens it)"
-- Without `--no-opt`, the design is flattened anyway.
#guard exec ["verilog", "fifoPipe"] ==
  { out := fifoPipe.design.flatten.optimize.toVerilog.toOption.get! }
-- A flat design is its own flattening.
#guard exec ["--flatten", "run", "collatzEhr", "2"] == exec ["run", "collatzEhr", "2"]

/-! ## Optimizing first

`opt` prints the design flattened and optimized (`Design.optimize`), and
`run`, `fire` and the commands that compile, simulate or check the design
take it so by default; `--no-opt` makes them take it as written, and
compile it as Kôika would. -/

/-- A design file whose rule `bump` folds to one write and whose rule
`never` always aborts, once its condition is folded. -/
def deadText : String :=
  "design dead\n" ++
  "module top @(clk) : {}\n" ++
  "  reg r : bits 8 @clk = 0\n" ++
  "  rule bump @clk =\n" ++
  "    if 1#2 + 0 == 1 then r.wr0(r.rd0 + (2 + 3)) else r.wr0(0)\n" ++
  "  rule never @clk =\n" ++
  "    if 0#1 == 1 then r.wr0(1) else abort\n" ++
  "  schedule clk = [never; bump]\n"

/-- The program with `dead.tuna` read as `deadText`. -/
def execDead (args : List String) : Output := exec args [("dead.tuna", .ok deadText)]

-- Nothing in `collatz` folds: its optimization is its flattening, and runs
-- the same, the plain trace and the formatted one alike.
#guard exec ["opt", "collatz"] == exec ["flatten", "collatz"]
#guard exec ["run", "--plain", "collatz"] == exec ["run", "--plain", "--no-opt", "--flatten", "collatz"]
#guard exec ["run", "collatz", "3"] == exec ["run", "--no-opt", "collatz", "3"]
-- Constants fold: `bump`'s condition is true and `2 + 3` is 5, and `never`'s
-- condition is false, so it is `abort`, a rule that always fails, which is
-- dropped with its item of the schedule.
#guard execDead ["opt", "dead.tuna"] == { out := r#"design dead
module top @(clk) : {}
  reg r : bits 8 @clk = 0x00#8
  rule bump @clk =
    r.wr0(r.rd0 + 0x05#8)
  schedule clk = [bump]
"# }
-- The trace of the optimized design is the one written's without the
-- dropped rule's failures.
#guard execDead ["run", "--plain", "--no-opt", "dead.tuna", "2"] ==
  { out := "initial\n  r = 0x00#8\n" ++
      "tick 1 clk: fired bump; failed never (abort)\n  r = 0x05#8\n" ++
      "tick 2 clk: fired bump; failed never (abort)\n  r = 0x0a#8\n" }
#guard execDead ["run", "--plain", "dead.tuna", "2"] ==
  { out := "initial\n  r = 0x00#8\n" ++
      "tick 1 clk: fired bump\n  r = 0x05#8\n" ++
      "tick 2 clk: fired bump\n  r = 0x0a#8\n" }
-- `run` by default is `run --no-opt --flatten` of the optimized design, as
-- `opt` prints it.
#guard execDead ["run", "dead.tuna", "2"] ==
  exec ["run", "--no-opt", "--flatten", "opt.tuna", "2"]
    [("opt.tuna", .ok (execDead ["opt", "dead.tuna"]).out)]
-- `fire` fires the optimized design's rules, which have no `never`, and
-- with `--no-opt` the design's as written.
#guard execDead ["fire", "dead.tuna", "never"] ==
  { err := "tuna: dead has no rule named never; its rules are bump\n", code := 2 }
#guard (execDead ["fire", "dead.tuna", "bump"]).out.endsWith
  "fire bump\n  state: { r := 0x05#8 }\n"
#guard (execDead ["fire", "--no-opt", "dead.tuna", "never"]).code == 0
-- A concatenation of constants is not folded, so `memConflict`'s writes
-- keep printing their address and data as two arguments.
#guard ((exec ["flatten", "memConflict"]).out.splitOn "\n").contains "    rf.wr0(0x0#2, 0x11#8)"
#guard ((exec ["opt", "memConflict"]).out.splitOn "\n").contains "    rf.wr0(0x0#2, 0x11#8)"
-- The default flattens, with `--flatten` or without; `--no-opt` does only
-- with `--flatten`.
#guard exec ["run", "fifoPipe", "2"] ==
  { out := render (runDesign .fjfj .empty fifoPipe.design.flatten.optimize 2) }
#guard exec ["run", "--flatten", "fifoPipe", "2"] == exec ["run", "fifoPipe", "2"]
#guard exec ["run", "--no-opt", "fifoPipe", "2"] ==
  { out := render (runDesign .fjfj .empty fifoPipe.design 2) }
#guard exec ["run", "--no-opt", "--flatten", "fifoPipe", "2"] ==
  { out := render (runDesign .fjfj .empty fifoPipe.design.flatten 2) }
-- The optimizations are proved for `fjfj` only: `--mode strict` runs and
-- fires the design as written, as `--no-opt` does.
#guard exec ["run", "fifoPipe", "--mode", "strict", "2"] ==
  { out := render (runDesign .strict .empty fifoPipe.design 2) }
#guard ["run", "fire"].all fun cmd =>
  exec [cmd, "collatz", "divide", "--mode", "strict"] ==
    exec [cmd, "collatz", "divide", "--no-opt", "--mode", "strict"]
#guard (execDead ["fire", "--mode", "strict", "dead.tuna", "never"]).code == 0
#guard (exec ["run", "collatz", "--no-opt", "--mode", "fjfj"]).code == 0
-- Every command that does not run, compile, simulate or check the design
-- refuses `--no-opt`, `opt` too.
#guard (exec ["print", "collatz", "--no-opt"]).err.startsWith
  "tuna: --no-opt is an option of check, run, fire, verilog, images, cpp and testbench only\nusage:"
#guard commands.all fun cmd =>
  let o := exec [cmd, "collatz", "--no-opt"]
  (o.err.startsWith
      "tuna: --no-opt is an option of check, run, fire, verilog, images, cpp and testbench only\n" &&
      o.code == 2) ==
    !optimizedCommands.contains cmd
-- The optimizations reach the backends: the dead rule's `fire` wire is
-- present with `--no-opt` and gone by default, the harness and the checks
-- take the same design, and a design the optimizer leaves alone compiles
-- to the same netlist, but for what the compiler's own optimizations do.
#guard ((execDead ["verilog", "--no-opt", "dead.tuna"]).out.splitOn "never_fired").length > 1
#guard ((execDead ["verilog", "dead.tuna"]).out.splitOn "never_fired").length == 1
#guard ((execDead ["verilog", "dead.tuna"]).out.splitOn "bump_fired").length > 1
#guard (execDead ["testbench", "dead.tuna"]).code == 0
#guard (execDead ["testbench", "--no-opt", "dead.tuna"]).code == 0
#guard (execDead ["check", "dead.tuna"]).code == 0
#guard (execDead ["check", "--no-opt", "dead.tuna"]).code == 0
-- `verilog` and `testbench` compile with every optimization by default
-- (`Flags.optimized`), and with `--no-opt` as Kôika's compiler did
-- (`Flags.plain`). `collatz` is flat and nothing in it folds, so the
-- design is the same either way and only the compiler's flags differ.
#guard exec ["verilog", "collatz"] == { out := collatz.design.toVerilog.toOption.get! }
#guard exec ["verilog", "collatz", "--no-opt"] ==
  { out := (collatz.design.toVerilog (f := .plain)).toOption.get! }
#guard exec ["testbench", "--no-opt", "collatz"] ==
  { out := (collatz.design.toTestbench .plain).toOption.get! }
#guard exec ["testbench", "collatz"] == { out := collatz.design.toTestbench.toOption.get! }
-- A design the optimizer leaves alone, compiled under the same flags,
-- prints the same whether optimized or not.
#guard exec ["verilog", "collatz"] ==
  { out := (collatz.design.flatten.optimize.toVerilog (f := .optimized)).toOption.get! }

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
  ("tuna: --flatten is an option of print, flatten, opt, check, run, fire, verilog, images, " ++
    "parse, cpp and testbench only\n")
#guard (exec ["print", "collatz", "--schedule"]).err.startsWith
  ("tuna: --schedule is an option of opt, check, run, fire, verilog, images, cpp and " ++
    "testbench only\nusage:")
-- `--dynamic` and `--opt` are gone: `--no-opt` is the one switch.
#guard ["--dynamic", "--opt"].all fun o =>
  (exec ["verilog", "collatz", o]).err.startsWith s!"tuna: unknown option {o}\n"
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
    { name := "unscheduled", iface := .onClocks ["clk"],
      top := .node' (.noMethods [increment.increment] fun _ => [])
        (.cons "r" (.reg increment.r) .nil) }

#guard check unscheduled ==
  { out := "unscheduled: 1 problem, 0 lints\n" ++
      "  problem: (top): rule increment is not in the schedule of its clock clk\n",
    code := 1 }

/-- A sub-module whose asynchronous reset port is bound to its parent's
synchronous reset: a problem of the tree's binding (`boundResetMismatch`),
which the flattening resolves away, binding the register to the top's
reset, so that only the design as written shows it. -/
def boundWrong : String := "design e3
module child() @(c, rr : async @c) : { value q : unit -> bool @c }
  reg y : bits 8 @c = 0 reset rr
  method q(arg) = y.rd0 == 0
module top @(clk, r : sync @clk) : { value v : unit -> bool @clk }
  inst k = child() @(clk, r)
  method v(arg) = k.q
  schedule clk = [value v; inst k]
"

-- `check` reports the tree's problems and lints, then the flattening's lints
-- that are about something no lint of the tree is about (`Lint.key`): the
-- register `y` of `k` is the flattening's `k.y`, one lint.
#guard exec ["check", "e3.tuna"] [("e3.tuna", .ok boundWrong)] ==
  { out := "e3: 1 problem, 1 lint\n" ++
      "  problem: (top): instance k connects its reset rr to r, which is on another clock, " ++
        "of another kind or of another polarity\n" ++
      "  lint: k: register y is never written\n",
    code := 1 }
-- With `--no-opt` the design as written is all there is.
#guard exec ["check", "--no-opt", "e3.tuna"] [("e3.tuna", .ok boundWrong)] ==
  { out := "e3: 1 problem, 1 lint\n" ++
      "  problem: (top): instance k connects its reset rr to r, which is on another clock, " ++
        "of another kind or of another polarity\n" ++
      "  lint: k: register y is never written\n",
    code := 1 }
-- The flattening alone is well formed: the problem is the tree's.
#guard (Design.parse boundWrong).toOption.map (·.flatten.problems) == some []
#guard (Design.parse boundWrong).toOption.map (·.flatten.lints.map Lint.key) ==
  some [("registerNeverWritten", "k.y")]
-- A lint the flattening alone has is reported: `q.data` is read only by
-- `q.first`, which nothing calls.
#guard exec ["check", "fjfjViolation"] ==
  { out := "fjfjViolation: well formed, 1 lint\n" ++
      "  lint: (top): register q.data is never read\n" }
#guard exec ["check", "--no-opt", "fjfjViolation"] ==
  { out := "fjfjViolation: well formed, 0 lints\n" }

/-- A clock crossing of the top's method `v` through `k`'s value method
`z`, which reads `o` on the other clock: the tree reads `k.z` across, the
flattening `k.o.rd0`, one crossing of one caller. -/
def crossing : String := "design x1
module kid() @(c, d) : { value z : unit -> bits 8 @d }
  reg o : bits 8 @d = 0
  rule go @d =
    o.wr0(o.rd0 + 1)
  method z(arg) = o.rd0
  schedule d = [go]
module top @(clk, clk2) : { value v : unit -> bits 8 @clk }
  inst k = kid() @(clk, clk2)
  method v(arg) = k.z
  schedule clk = [value v]
  schedule clk2 = [inst k]
"

#guard (Design.parse crossing).toOption.map (·.flatten.lints) ==
  some [.clockCrossing [] "v" "k.o" "rd0" "clk2" "clk"]
#guard [[], ["--no-opt"]].all fun o =>
  exec (["check", "x1.tuna"] ++ o) [("x1.tuna", .ok crossing)] ==
    { out := "x1: well formed, 1 lint\n  lint: (top): v, on clk, reads k.z, on clk2\n" }

/-- A clock crossing inside `k`'s value method `z`, on `c`, which reads
`o` on `d`, called by the top's `v` on the clock bound to `c`: the tree
reports it in `k`, and the flattening by `v`, reading `k.o.rd0`; a
flattening's crossing is always one the tree reports (`Lint.key`), so it
is printed once. -/
def innerCrossing : String := "design x2
module kid() @(c, d) : { value z : unit -> bits 8 @c }
  reg o : bits 8 @d = 0
  rule go @d =
    o.wr0(o.rd0 + 1)
  method z(arg) = o.rd0
  schedule d = [go]
module top @(clk, clk2) : { value v : unit -> bits 8 @clk }
  inst k = kid() @(clk, clk2)
  method v(arg) = k.z
  schedule clk = [value v]
  schedule clk2 = [inst k]
"

#guard (Design.parse innerCrossing).toOption.map (·.flatten.lints) ==
  some [.clockCrossing [] "v" "k.o" "rd0" "clk2" "clk"]
#guard [[], ["--no-opt"]].all fun o =>
  exec (["check", "x2.tuna"] ++ o) [("x2.tuna", .ok innerCrossing)] ==
    { out := "x2: well formed, 1 lint\n  lint: k: z, on c, reads o.rd0, on d\n" }

/-- A loop of asynchronous derived resets inside an instance, `a` and `b`
of `k`: a problem of the design, at the top and by the resets' paths, the
tree's line and the flattening's the same. -/
def innerLoop : String := "design l4
module kid() @(clk) : { value o : unit -> bool @clk }
  reg x : bool @clk = 0 reset b
  reg y : bool @clk = 0 reset a
  reset a : async @clk = not(x.rd0)
  reset b : async @clk = not(y.rd0)
  rule go @clk =
    x.wr0(1);
    y.wr0(1)
  method o(arg) = x.rd0
  schedule clk = [go]
module top @(clk) : { value o : unit -> bool @clk }
  inst k = kid() @(clk)
  method o(arg) = k.o
  schedule clk = [value o; inst k]
"

#guard [[], ["--no-opt"]].all fun o =>
  exec (["check", "l4.tuna"] ++ o) [("l4.tuna", .ok innerLoop)] ==
    { out := "l4: 1 problem, 0 lints\n" ++
        "  problem: (top): the asynchronous derived resets k.a, k.b form a loop: each resets " ++
          "what the next one's condition reads, the last the first's\n",
      code := 1 }

/-- A loop across modules: `a` reads `k.up`, which reads `y`, reset by
`k`'s own derived reset `d`, whose condition reads `x`, reset by `k`'s port
`rst`, bound to `a`. The design's graph resolves both through the
bindings, so the tree's check sees it, as the flattening's does. -/
def crossLoop : String := "design l3
module kid() @(clk, rst : async @clk) : { value up : unit -> bool @clk }
  reg x : bool @clk = 0 reset rst
  reset d : async @clk = not(x.rd0)
  reg y : bool @clk = 0 reset d
  rule go @clk =
    x.wr0(1);
    y.wr0(1)
  method up(arg) =
    y.rd0
  schedule clk = [go]
module top @(clk, rst : async @clk) : { value o : unit -> bool @clk }
  reset a : async @clk = not(k.up)
  inst k = kid() @(clk, a)
  method o(arg) =
    k.up
  schedule clk = [value o; inst k]
"

#guard [[], ["--no-opt"]].all fun o =>
  exec (["check", "l3.tuna"] ++ o) [("l3.tuna", .ok crossLoop)] ==
    { out := "l3: 1 problem, 0 lints\n" ++
        "  problem: (top): the asynchronous derived resets a, k.d form a loop: each resets " ++
          "what the next one's condition reads, the last the first's\n",
      code := 1 }
#guard (Design.parse crossLoop).toOption.map (·.problems) ==
  some [.derivedResetLoop [] ["a", "k.d"]]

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
`print`, `flatten`, `opt` and `run --plain`, and `check` reports it as an error.
The cycle semantics takes it, so `run` without `--plain` and `fire` do. -/

/-- A memory of `2 ^ 24` bytes, all 0, and a rule writing it. The bounds
are proved by hand, as `decide` does not see through `Mem.mk'`. -/
def huge : Design where
  name := "huge"
  iface := .onClocks ["clk"]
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
#guard opt (.of huge) == { err := s!"tuna: huge cannot be printed: {hugeWhy}\n", code := 2 }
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
