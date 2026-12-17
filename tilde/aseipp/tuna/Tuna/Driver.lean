-- SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
-- SPDX-License-Identifier: Apache-2.0

module

public import Tuna.Semantics.Kernel
public import Tuna.Flat.Flatten
public import Tuna.Opt.Local
public import Tuna.Opt.Schedule
public import Tuna.Check.Lint
public import Tuna.Concrete.Pretty
public import Tuna.Backend.Verilog
public import Tuna.Backend.Cpp
public import Tuna.Backend.Testbench
public import Tuna.Examples
public import Tuna.Concrete.Elab

/-!
# The command-line driver

What the `tuna` program does, as a pure function from its arguments to
what it prints and its exit code (`Driver.exec`), so that tests can run it
while they elaborate and `Driver.main`, which `Main.lean` runs, only reads
files and prints:

```
tuna list                                    one example per line
tuna externs                                 the library's externs (`Tuna.Externs`)
tuna print <example>                         the design in the concrete syntax
tuna flatten <example>                       the design flattened (`Design.flatten`)
tuna opt <example> [--schedule]              ... and optimized (`Design.optimize`), scheduled
tuna check <example>                         problems, unbound externs, unsupported memories, lints
tuna run <example> [cycles=5] [--mode M]     the cycle semantics, cycle by cycle
         [--plain] [--stimulus F]            ... driven by the stimulus F
tuna fire <example> <rule>... [--mode M]     the kernel, one rule at a time
tuna verilog <example> [--externs]           the design compiled to SystemVerilog
tuna images <example> <dir>                  the $readmemh files its SystemVerilog reads
tuna parse <file>                            whether a design file parses and elaborates
tuna cpp <example>                           the design as a C++ simulator
tuna testbench <example>                     a Verilator harness for its SystemVerilog
```

`check`, `run`, `fire`, `verilog`, `images`, `cpp` and `testbench` take
the design flattened and optimized, and `verilog` and `testbench` compile
it with every optimization of the compiler; `--no-opt` turns all of that
off. `check` also checks the design as written, whose problems and lints
it reports first: the tree's bindings and sub-modules are its own, which
the flattening has resolved.

Every `<example>` may also be a design file, `path.tuna`, in the concrete
syntax (`Design.parse`); its externs are bound by name to the library's
(`Externs.oracle`), each on the clock its interface declares, and the
calls of one the library does not have abort.
An example runs under its own oracle, which is the library's after the
example's own externs (`Examples.Entry`). `check` reports every extern
that its oracle does not cover, by name and interface, with how its
interface differs from the extern of its name (`Externs.unbound`), and
every memory larger than the backends support (`Design.unsupported`), and
exits with 1 if there is one, as if it were a problem: such a design
cannot run or simulate, or cannot be written down. `externs` prints the library, each extern with
the declaration a design file makes to use it, on a placeholder clock that
the design replaces with its own. `exec` stays pure:
`main` reads the design argument if it ends in `.tuna`, or if it names an
existing file and no example, and the stimulus file (`filesToRead`), then
the image files the design file names (`file "rom.hex"`, relative to its
directory), and hands the contents to `exec` (`Files`). A file that does not parse or
elaborate is reported as `tuna: path:line:col: message`, with exit code 2.

The names refer to a registry, `Examples.all` unless `exec` and `main`
are given another: the test program of `Test/Cpp.lean` is this program on
the examples and the designs of that file, so that the `sim-*` targets
run both programs with the same arguments.

Options may appear anywhere, and each applies to some commands only
(`optionTable`): `--mode`, `fjfj` (the default) or `strict`, to `run`
and `fire`; `--flatten`, which makes a command take the example flattened
(`Design.flatten`), so that `tuna verilog --flatten fifoPipe` compiles a
design with sub-modules, to every command that takes an example;
`--no-opt`, the one switch of the optimizations, to `check`, `run`,
`fire`, `verilog`, `images`, `cpp` and `testbench` (`optimizedCommands`):
those take the example flattened and optimized (`Design.optimize`), as
`opt` prints it, whatever `--flatten` says, so that `fire` knows no rule
the optimizations dropped and `verilog` compiles what `run` runs, and
`verilog` and `testbench` compile it with every optimization of the
compiler (`Flags.optimized`: the static certificate, the one-hot merge of
a port's writes and the fold of a rule's own write flag out of its
checks); with `--no-opt` they take the example as written, flattened if
`--flatten`, and compile it as Kôika would (`Flags.plain`, every check
kept, writes merged by priority, no folding). `--mode strict` takes the
example as written too, as with `--no-opt`, since the optimizations are
proved for `fjfj` only (`prepare`). The netlist's hash-consing and
peephole rules and the circuits' smart constructors are on either way;
`--plain`, which makes `run` print the plain trace (`Cpp.runEvents`) that
the C++ simulator of `cpp` prints, to `run`; `--externs`, which makes
`verilog` print after the design the modules of the library's externs
that it instantiates (`Extern.verilog`, the modules of
`sv/tuna_externs.sv`), so that the output elaborates by itself, to
`verilog`; `--rtl`, which makes `run` print the plain trace as a
simulation of the SystemVerilog shows it (`Cpp.runEvents` with `rtl`:
failures without why, no state of externs), which the program of
`testbench` prints, to `run`; `--schedule`, which runs the scheduler
(`Design.schedule`, *Optimizations* in the notes) on the design as the
command takes it otherwise, flattened first if it is not (so with
`--no-opt` or `--mode strict`, the design flattened and scheduled only),
to `opt` and the commands of `optimizedCommands`: it changes which rules
fire together in a tick and so the design's timing, which is why it is
asked for, and `check` then also reports the cycles of ports the
scheduler broke, with the orders dropped (`Design.scheduleLints`); and
`--stimulus F` to `run`. An option given to any other
command is an error rather than ignored: `tuna cpp x --mode strict` would
print the model of `fjfj`, the only mode the simulator and the circuits
have. A cycle of `run` is one tick of each of
the design's clocks, in the order the design declares them, with no
inputs driven and no resets asserted; outputs in the schedule are read
with argument 0. With `--stimulus F` the run is the events of the
stimulus file `F` instead (`Tuna.Stimulus`), and a number of cycles, if
given, makes it a run of that many cycles (`Stimulus.fit`); each tick's
line shows what the stimulus drives, reads and asserts. `main` reads `F`
as it reads design files. Arguments that make no sense, an unknown
example and an unknown rule are reported on standard error with exit code
2, and so are a stimulus that does not parse (`tuna: F:line: message`)
and a design that `verilog` or `cpp` cannot compile (one whose top module
is not flat, unless flattened, or that has a memory of more than `2 ^ 20`
entries; for `verilog`, also one that calls a method of an instance of a
library extern with several arguments, which the library's module has one
port for). `print`,
`flatten`, `opt` and `run --plain` refuse a memory of more than `2 ^ 20` entries
too, with the same message (`Mem.unsupported?`), since they enumerate its
contents, and `check` reports it.
-/

@[expose] public section

namespace Tuna.Driver

open Std (Format)
open Examples

/-- What a run of the program prints on standard output and standard
error, and its exit code. -/
structure Output where
  out : String := ""
  err : String := ""
  code : UInt32 := 0
  /-- The files to write, by path, with their contents: what `tuna images`
  makes, which `main` writes, creating their directory. -/
  files : List (String × String) := []
  deriving Inhabited, DecidableEq, Repr

/-- The width the program renders at. -/
def width : Nat := 80

/-- A format rendered at `width`, as lines. -/
def render (f : Format) : String := f.pretty width ++ "\n"

/-- How to use the program. -/
def usage : String :=
  "usage:\n" ++
  "  tuna list                                 the examples, one per line\n" ++
  "  tuna externs                              the library's externs and interfaces\n" ++
  "  tuna print <example>                      the design in Tuna's syntax\n" ++
  "  tuna flatten <example>                    the design flattened, in Tuna's syntax\n" ++
  "  tuna opt <example>                        the design flattened and optimized\n" ++
  "  tuna check <example>                      its problems, unbound externs and lints\n" ++
  "                                            (exit 1 if problems, unbound externs or\n" ++
  "                                            unsupported memories)\n" ++
  "  tuna run <example> [cycles] [--mode M]    cycles of the cycle semantics (default 5)\n" ++
  "           [--plain] [--stimulus F]         ... driven by the stimulus file F\n" ++
  "  tuna fire <example> <rule>... [--mode M]  rules one at a time in the kernel\n" ++
  "  tuna verilog <example> [--externs]        the design compiled to SystemVerilog\n" ++
  "  tuna images <example> <dir>               the $readmemh files of its SystemVerilog\n" ++
  "  tuna parse <file>                         whether a design file parses and elaborates\n" ++
  "  tuna cpp <example>                        the design as a C++ simulator\n" ++
  "  tuna testbench <example>                  a Verilator harness for its SystemVerilog\n" ++
  "an <example> may also be a design file, path.tuna\n" ++
  "modes: fjfj (the default), strict, for run and fire; strict takes the design\n" ++
  "       as written, as --no-opt does\n" ++
  "--flatten: a command that takes an example takes it flattened\n" ++
  "--no-opt: check, run, fire, verilog, images, cpp and testbench take the design\n" ++
  "          as written (flattened with --flatten), compiled as Kôika would: every\n" ++
  "          check kept, writes merged by priority, no folding; the default takes\n" ++
  "          it flattened and optimized\n" ++
  "--plain: run prints the plain trace, as the C++ simulator does\n" ++
  "--rtl: run prints the plain trace as the RTL shows it, as the testbench does\n" ++
  "--externs: verilog also prints the modules of the library's externs it uses\n" ++
  "--schedule: opt, check, run, fire, verilog, images, cpp and testbench take the\n" ++
  "          design flattened (and optimized, unless --no-opt or strict) with each\n" ++
  "          clock's rules ordered by the ports they use, which changes its timing;\n" ++
  "          check also reports the cycles broken and the orders dropped\n" ++
  "--stimulus F: run runs the events of F, padded or cut to cycles if given\n" ++
  "an option given to a command it does not apply to is an error\n"

/-- An error: `tuna: msg` on standard error, with exit code 2. -/
def fail (msg : String) : Output := { err := "tuna: " ++ msg ++ "\n", code := 2 }

/-- A usage error: the message and how to use the program, on standard
error, with exit code 2. -/
def misuse (msg : String) : Output :=
  let o := fail msg
  { o with err := o.err ++ usage }

/-- That the file `path` cannot be read, and why if the system said. -/
def cannotRead (path : String) (why : Option String := none) : Output :=
  fail (s!"cannot read {path}" ++ (why.map (": " ++ ·)).getD "")

/-- The options of a command line: the mode, if given, whether to
flatten the example first, whether to leave every optimization out
(`--no-opt`), whether to schedule it (`--schedule`), whether `run` prints
the plain trace, and as the RTL shows it, whether `verilog` appends the
library's modules, and the stimulus file `run` runs, if given. -/
structure Options where
  mode : Option Mode := none
  flatten : Bool := false
  noOpt : Bool := false
  schedule : Bool := false
  plain : Bool := false
  rtl : Bool := false
  externs : Bool := false
  stimulus : Option String := none

/-- Takes `--mode M`, `--flatten`, `--no-opt`, `--schedule`, `--plain`, `--rtl`,
`--externs` and `--stimulus F` out of the arguments, wherever they are, and returns the options and
the other arguments in order. `--help` is the command `help`; any other argument
starting with `--` is an error. -/
def splitOptions : List String → Except String (Options × List String)
  | [] => .ok ({}, [])
  | ["--mode"] => .error "--mode needs a value: fjfj or strict"
  | "--mode" :: m :: rest => do
    let some mode := Mode.ofString? m
      | throw s!"unknown mode {m}; the modes are fjfj and strict"
    let (opts, args) ← splitOptions rest
    if opts.mode.isSome then throw "--mode given twice"
    return ({ opts with mode := some mode }, args)
  | ["--stimulus"] => .error "--stimulus needs a file"
  | "--stimulus" :: f :: rest => do
    let (opts, args) ← splitOptions rest
    if opts.stimulus.isSome then throw "--stimulus given twice"
    return ({ opts with stimulus := some f }, args)
  | a :: rest => do
    let (opts, args) ← splitOptions rest
    if a == "--help" || a == "-h" then return (opts, "help" :: args)
    else if a == "--flatten" then return ({ opts with flatten := true }, args)
    else if a == "--no-opt" then return ({ opts with noOpt := true }, args)
    else if a == "--schedule" then return ({ opts with schedule := true }, args)
    else if a == "--plain" then return ({ opts with plain := true }, args)
    else if a == "--rtl" then return ({ opts with rtl := true }, args)
    else if a == "--externs" then return ({ opts with externs := true }, args)
    else if a.startsWith "--" then throw s!"unknown option {a}"
    else return (opts, a :: args)

/-- The commands, as `usage` lists them. -/
def commands : List String :=
  ["list", "externs", "print", "flatten", "opt", "check", "run", "fire", "verilog", "images",
   "parse", "cpp", "testbench"]

/-- The commands that take an example or a design file: all but `list` and
`externs`. -/
def designCommands : List String :=
  ["print", "flatten", "opt", "check", "run", "fire", "verilog", "images", "parse", "cpp",
   "testbench"]

/-- The commands that take the example flattened and optimized unless
`--no-opt` is given: those that run, compile, simulate or check the
design, so that each sees what the others do; `opt` prints it, and
`print` and `flatten` the design as it is. -/
def optimizedCommands : List String :=
  ["check", "run", "fire", "verilog", "images", "cpp", "testbench"]

/-- Every option: as the command line writes it, whether `Options` has it,
and the commands it applies to. `exec` refuses an option given to any
other command (`misapplied`), which would otherwise ignore it. -/
def optionTable : List (String × (Options → Bool) × List String) :=
  [("--mode", (·.mode.isSome), ["run", "fire"]),
   ("--flatten", (·.flatten), designCommands),
   ("--no-opt", (·.noOpt), optimizedCommands),
   ("--schedule", (·.schedule), "opt" :: optimizedCommands),
   ("--plain", (·.plain), ["run"]),
   ("--rtl", (·.rtl), ["run"]),
   ("--externs", (·.externs), ["verilog"]),
   ("--stimulus", (·.stimulus.isSome), ["run"])]

/-- Names joined as a sentence lists them: `a`, `a and b`, `a, b and c`. -/
def andList : List String → String
  | [] => ""
  | [a] => a
  | [a, b] => s!"{a} and {b}"
  | a :: rest => s!"{a}, {andList rest}"

/-- The first option of `opts`, in the order of `optionTable`, that the
command `cmd` does not take, as the error that says which commands take
it: `--mode is an option of run and fire only`. -/
def misapplied (opts : Options) (cmd : String) : Option String :=
  optionTable.findSome? fun (name, given, cmds) =>
    if given opts && !cmds.contains cmd then some s!"{name} is an option of {andList cmds} only"
    else none

/-- `n` things, with the plural when `n ≠ 1`: `1 lint`, `2 lints`. -/
def count (n : Nat) (what : String) : String :=
  s!"{n} {what}" ++ if n = 1 then "" else "s"

/-! ## Commands -/

/-- `tuna list`: the name of every entry of the registry, one per line. -/
def list (entries : List Entry := all) : Output :=
  { out := joinLines (entries.map (·.name)) }

/-- `tuna externs`: the library's externs, each with what it is and the
declaration a design makes to use it (`Externs.listing`). -/
def externs : Output :=
  { out := Externs.listing width }

/-- `k`'s output, unless the example has a memory larger than the
backends support (`Design.unsupported`): then that the example cannot be
`what`, and why, as `tuna cpp` and `tuna verilog` say it, with exit code
2. -/
def supported (e : Entry) (what : String) (k : Unit → Output) : Output :=
  match e.design.unsupported with
  | [] => k ()
  | whys => fail s!"{e.name} cannot be {what}: {"; ".intercalate whys}"

/-- `tuna print`: the design in the concrete syntax (`Design.toString`),
which writes every memory the backends support exactly, and no other. -/
def print (e : Entry) : Output :=
  supported e "printed" fun _ => { out := e.design.toString width ++ "\n" }

/-- `tuna flatten`: the design flattened (`Design.flatten`), in the concrete
syntax: one module whose children are registers, memories, externs, reset
levels and the tokens of the former sub-modules. -/
def flatten (e : Entry) : Output :=
  supported e "printed" fun _ => { out := e.design.flatten.toString width ++ "\n" }

/-- `tuna opt`: the design flattened and optimized (`Design.optimize`, every
pass of `Opt.default` on the flattened top module's body), and with
`schedule` scheduled (`Design.schedule`), in the concrete syntax, refusing
what `flatten` refuses. -/
def opt (e : Entry) (schedule : Bool := false) : Output :=
  let D := e.design.flatten.optimize
  supported e "printed" fun _ =>
    { out := (if schedule then D.schedule else D).toString width ++ "\n" }

/-- `tuna check`: a summary line, then every problem, every extern that
the example's oracle does not cover (`Externs.unbound`, against
`Entry.externs` and the library), every memory larger than the backends
support (`Design.unsupported`, with their message) and every lint, one per
line, each once. The problems are those of `tree`, the design as written,
whose check sees them all, a sub-module's binding that does not match and
a loop of derived resets across modules too (`Design.derivedLoops`); only
if it has none, those of the design as the command takes it (`e.design`,
flattened and optimized unless `--no-opt` is given), which would
otherwise restate the tree's in the flattening's names, but which a
well-formed tree whose flattening is not would need said. The lints are
the tree's, then those of `e.design` about something no lint of the tree
is about (`Lint.key`, which names the item as the flattening does): the
register `y` of `k` is `k: register y is never written` in the tree and
`(top): register k.y is never written` in the flattening, one lint, while
a register that only a method no one calls reads is never read in the
flattening alone. With `schedule`, the design scheduled, the lints end
with the scheduler's (`Design.scheduleLints`): the items of a schedule
whose ports order them in a cycle, each broken at its most urgent item,
with the orders dropped. The exit
code is 1 if the design is not well formed, has an unbound extern or has
such a memory: it cannot run, simulate, compile or print as it is. -/
def check (e : Entry) (tree : Design := e.design) (schedule : Bool := false) : Output :=
  let ps := (match tree.problems with
    | [] => e.design.problems
    | ps => ps).map (toString ∘ Problem.format)
  let treeLints := tree.lints
  let keys := treeLints.map Lint.key
  let ls := (treeLints ++ e.design.lints.filter (fun l => !keys.contains l.key) ++
    (if schedule then e.design.scheduleLints else [])).map (toString ∘ Lint.format)
  let us := Externs.unbound e.externs e.design
  let ms := e.design.unsupported
  let verdict := if ps.isEmpty then "well formed" else count ps.length "problem"
  let unbound := if us.isEmpty then "" else ", " ++ count us.length "unbound extern"
  let large := match ms.length with
    | 0 => ""
    | 1 => ", 1 unsupported memory"
    | k => s!", {k} unsupported memories"
  let lines :=
    [s!"{e.name}: {verdict}{unbound}{large}, {count ls.length "lint"}"] ++
      ps.map ("  problem: " ++ ·) ++
      us.map ("  unbound extern: " ++ ·) ++
      ms.map ("  unsupported: " ++ ·) ++
      ls.map ("  lint: " ++ ·)
  { out := joinLines lines,
    code := if ps.isEmpty && us.isEmpty && ms.isEmpty then 0 else 1 }

/-- What one tick did, as `cycle k @c` (`k` its number among the ticks of
`c`), what the environment did if anything (`args`, `Stimulus.args`:
` [put=0x05#8 rst]`), and below it the rules that fired and failed, the
outputs read, and the state after the commit. -/
def tickFormat (O : Oracle) (D : Design) (k : Nat) (c : String) (args : String)
    (r : TickResult D) (s : D.State O) : Format :=
  let outs := match r.out.format with
    | [] => Format.nil
    | fs => Format.line ++ "outputs: " ++ Format.joinSep fs ", "
  Format.text s!"cycle {k} @{c}{args}" ++
    Format.nest 2 (Format.line ++ r.fired.format ++ outs ++ Format.line ++ "state: " ++
      D.formatState O s)

/-- An asynchronous reset, as `async rs` and below it the state after
it. -/
def asyncFormat (O : Oracle) (D : Design) (rs : String) (s : D.State O) : Format :=
  Format.text s!"async {rs}" ++ Format.nest 2 (Format.line ++ "state: " ++ D.formatState O s)

/-- The clocks of `D`, as a header names them. -/
def clockList (D : Design) : String :=
  match D.clocks with
  | [] => "no clock"
  | cs => ", ".intercalate cs

/-- The events `evs` of `D` under `O` in the cycle semantics, from the
state a simulation starts in (`Design.start`): a header, `{D.name}: {what}, mode M`, the initial state,
every event (`tickFormat`, `asyncFormat`), and the final state. -/
def runEvents (mode : Mode) (O : Oracle) (D : Design) (what : String)
    (evs : List (Design.CycleEvent D)) : Format :=
  let steps := Stimulus.run mode O D evs
  let final := (steps.getLast?.map (·.state)).getD (D.start O)
  Format.joinSep
    ([Format.text s!"{D.name}: {what}, mode {mode.name}",
      "initial: " ++ D.formatState O (D.start O)] ++
      steps.map (fun
        | .tick k c args r s => tickFormat O D k c args r s
        | .async rs s => asyncFormat O D rs s) ++
      ["final: " ++ D.formatState O final])
    Format.line

/-- `n` cycles of `D` under `O` in the cycle semantics (`Stimulus.cycles`),
as `runEvents` prints them. -/
def runDesign (mode : Mode) (O : Oracle) (D : Design) (n : Nat) : Format :=
  runEvents mode O D s!"{count n "cycle"} of {clockList D}" (Stimulus.cycles D n)

/-- `tuna run`: `runDesign` on the example under its oracle, or with
`plain` the plain trace (`Cpp.runPlain`), which digests every entry of
every memory and so, like the C++ simulator it is compared with, refuses a
memory larger than the backends support; with `rtl` too, the plain trace
as a simulation of the SystemVerilog shows it, which `tuna testbench`'s
program prints. -/
def run (mode : Mode) (e : Entry) (n : Nat) (plain : Bool := false) (rtl : Bool := false) :
    Output :=
  if plain || rtl then
    supported e "traced" fun _ => { out := Cpp.runPlain mode e.oracle e.design n rtl }
  else { out := render (runDesign mode e.oracle e.design n) }

/-- `tuna run --stimulus`: the events of the stimulus `text`, read from
`path`, on the example under its oracle, as a run of `n` cycles if given
(`Stimulus.fit`), printed as `runEvents` does or with `plain` as the
plain trace (`Cpp.runEvents`, refused as by `run`); or the stimulus's
first error, `tuna: path:line: message`, with exit code 2. -/
def runStimulus (mode : Mode) (e : Entry) (path text : String) (n : Option Nat)
    (plain : Bool := false) (rtl : Bool := false) : Output :=
  match Stimulus.parse e.design text with
  | .error err => fail s!"{path}:{err.line}: {err.msg}"
  | .ok evs =>
    let evs := match n with
      | some n => Stimulus.fit e.design n evs
      | none => evs
    if plain || rtl then
      supported e "traced" fun _ => { out := Cpp.runEvents mode e.oracle e.design evs rtl }
    else
      { out := render (runEvents mode e.oracle e.design
          s!"{count evs.length "event"} of a stimulus on {clockList e.design}" evs) }

/-- The rules of `D` fired one at a time in the kernel, in order, from the
initial state (`Design.trace`): a header, the initial state, then for each
rule its failure, if it failed, and the state after it, which a failure
leaves as it was. -/
def fireDesign (mode : Mode) (O : Oracle) (D : Design) (rules : List String) : Format :=
  let (_, steps) := (D.trace mode O (rules.map .fire) (D.init O)).foldl
    (fun (acc : D.State O × Array Format) (ev, r) =>
      let name := match ev with
        | .fire n => n
        | .action _ _ => "an input"
        | .reset rs ds => ", ".intercalate (rs ++ ds)
        | .level rs b => s!"the level of {rs}, {b}"
        | .settle => "a settle"
      let (s, failure) := match r with
        | .ok s => (s, Format.nil)
        | .error f => (acc.1, Format.line ++ "failed: " ++ f.format)
      (s, acc.2.push (Format.text ("fire " ++ name) ++
        Format.nest 2 (failure ++ Format.line ++ "state: " ++ D.formatState O s))))
    (D.init O, #[])
  Format.joinSep
    ([Format.text s!"{D.name}: {count rules.length "rule"} one at a time, mode {mode.name}",
      "initial: " ++ D.formatState O (D.init O)] ++ steps.toList)
    Format.line

/-- `tuna fire`: `fireDesign` on the example under its oracle, once every
rule named is known to be one of the design's (`Design.ruleNames`). -/
def fire (mode : Mode) (e : Entry) (rules : List String) : Output :=
  match rules.filter (!e.design.ruleNames.contains ·) with
  | [] => { out := render (fireDesign mode e.oracle e.design rules) }
  | unknown =>
    fail (s!"{e.name} has no rule named {", ".intercalate unknown}; " ++
      s!"its rules are {", ".intercalate e.design.ruleNames}")

/-- `tuna verilog`: the design compiled to circuits and printed as a
SystemVerilog module (`Design.toVerilog`), its instances of the library's
externs instances of the library's modules, which follow it if `externs`;
or why it cannot be compiled (its top module is not flat; it calls a
method of an instance of a library extern with several arguments). The
circuits are compiled under the flags `f`, by default every optimization
(`Flags.optimized`). -/
def verilog (e : Entry) (externs : Bool := false) (f : Flags := .optimized) : Output :=
  match e.design.toVerilog Externs.all externs f with
  | .ok v => { out := v }
  | .error why => fail s!"{e.name} cannot be compiled: {why}"

/-- `tuna images`: the `$readmemh` files that the SystemVerilog of `tuna
verilog` reads (`Verilog.Emitted.images`), one per instance of a library
extern with an image, `design_instance.hex` in the directory `dir`, which
an instance's `INIT_FILE` names without the directory, so that a
simulation or synthesis run in `dir` finds them: each the image in the
`.hex` grammar (`MemFile.toHex`), every word of the memory, which the
reader reads back. It prints a
line per file; a design without such an instance has none. Or why the
design cannot be compiled, as `tuna verilog` says it, under the flags
`f`, as `verilog`. -/
def images (e : Entry) (dir : String) (f : Flags := .optimized) : Output :=
  match e.design.emitVerilog Externs.all false f with
  | .ok E =>
    let files := E.images.map fun (file, a, d, img) =>
      (s!"{dir}/{file}",
        MemFile.toHex d img s!"{file}: the image of an instance of {E.module}, every word"
          (words := some (2 ^ a)))
    { out := joinLines (E.images.map fun (file, _, _, img) =>
        s!"{dir}/{file}: {img.length} " ++ if img.length = 1 then "entry" else "entries"),
      files }
  | .error why => fail s!"{e.name} cannot be compiled: {why}"

/-- `tuna cpp`: the design as one C++ translation unit that simulates it
(`Design.toCpp`), with values of any width, if its top module is flat and
its memories are of a size every backend supports. -/
def cpp (e : Entry) : Output :=
  match e.design.toCpp with
  | .ok code => { out := code }
  | .error why => fail s!"{e.name} cannot be compiled to C++: {why}"

/-- `tuna testbench`: the C++ harness for Verilator's model of the design's
SystemVerilog (`Design.toTestbench`), which prints the trace of `tuna run
--plain --rtl`, or why the design cannot be compiled, as `tuna verilog`
says it, for the SystemVerilog compiled under the flags `f`, as `verilog`. -/
def testbench (e : Entry) (f : Flags := .optimized) : Output :=
  match e.design.toTestbench f with
  | .ok code => { out := code }
  | .error why => fail s!"{e.name} cannot be compiled: {why}"

/-- Whether the command `cmd` takes the design optimized, as the options
say: a command of `optimizedCommands`, without `--no-opt` and not in mode
`strict`, since the optimizations are proved for `fjfj` only. -/
def Options.optimizes (opts : Options) (cmd : String) : Bool :=
  optimizedCommands.contains cmd && !opts.noOpt && opts.mode != some .strict

/-- The design as the options make the command `cmd` take it: flattened
and optimized (`Design.optimize`, which sees the top module's body only)
for a command of `optimizedCommands`, whatever `--flatten` says, unless
`--no-opt` is given or the mode is `strict` (`Options.optimizes`); else as
written, flattened if `--flatten` is given. With `--schedule`, a command of
`optimizedCommands` takes that design flattened if it is not yet, and
scheduled (`Design.schedule`); `opt` schedules what it prints itself. -/
def prepare (opts : Options) (cmd : String) (D : Design) : Design :=
  if opts.schedule && optimizedCommands.contains cmd then
    (if opts.optimizes cmd then D.flatten.optimize else D.flatten).schedule
  else if opts.optimizes cmd then D.flatten.optimize
  else if opts.flatten then D.flatten else D

/-- Runs `k` on the entry of `entries` called `name`, the first if there
are several, its design prepared as `opts` say (`prepare`), and on the
design as written, or reports that there is none. -/
def withEntry (entries : List Entry) (opts : Options) (cmd name : String)
    (k : Entry → Design → Output) : Output :=
  match entries.find? (·.name == name) with
  | some e => k { e with design := prepare opts cmd e.design } e.design
  | none => fail s!"no example named {name}; `tuna list` lists them"

/-! ## Design files -/

/-- The design files the program was given, by the path as written: the
contents of each, or why it could not be read. `Main` reads them, so that
`exec` stays a function of its arguments. -/
abbrev Files := List (String × Except String String)

/-- Whether an argument can only be a design file: it ends in `.tuna`. -/
def isDesignFile (arg : String) : Bool := arg.endsWith ".tuna"

/-- The path of the image file `path` that the design file `design` names
(`file "rom.hex"`): relative to the design file's directory, unless it is
absolute. -/
def imagePath (design path : String) : String :=
  if path.startsWith "/" then path
  else match (System.FilePath.mk design).parent with
    | some dir => (dir / path).toString
    | none => path

/-- Runs `k` on the design `arg` names, prepared as `opts` say (`prepare`),
and on the design as written: the file of that path if `main` read one,
and otherwise the entry of `entries` of that name (`withEntry`). A file's
design is named as it says, and its externs are the library's
(`Entry.of`). -/
def withDesign (entries : List Entry) (files : Files) (opts : Options) (cmd arg : String)
    (k : Entry → Design → Output) : Output :=
  match files.lookup arg with
  | some (.ok text) =>
    let parsed := do
      let sd ← Parse.design text
      -- The image files it names, which `main` read relative to it.
      let images := sd.imagePaths.filterMap fun p =>
        (files.lookup (imagePath arg p)).map (p, ·)
      Elab.elabDesign sd images
    match parsed with
    | .ok d => k (.of (prepare opts cmd d)) d
    | .error e => fail s!"{arg}:{e.toString}"
  | some (.error msg) => cannotRead arg (some msg)
  | none => if isDesignFile arg then cannotRead arg else withEntry entries opts cmd arg k

/-- Runs `k` on the contents of the stimulus file `path`, which `main`
read, or reports that it could not be read. -/
def withStimulus (files : Files) (path : String) (k : String → Output) : Output :=
  match files.lookup path with
  | some (.ok text) => k text
  | some (.error msg) => cannotRead path (some msg)
  | none => cannotRead path

/-- `tuna parse`: the design file parsed and elaborated, which is all
there is to say. -/
def parse (arg : String) (e : Entry) : Output :=
  { out := s!"{arg}: design {e.name}, {count e.design.size "instance"}, " ++
      s!"{count e.design.rules.length "rule"}\n" }

/-- The program: what it prints and its exit code, given its arguments, the
files among them (`Files`), and the registry its names refer to, the
examples unless told otherwise (a test program adds designs of its own). -/
def exec (args : List String) (files : Files := []) (entries : List Entry := all) : Output :=
  match splitOptions args with
  | .error msg => misuse msg
  | .ok (opts, positional) =>
    let mode := opts.mode.getD .fjfj
    -- Without a command the program prints its usage, which takes no
    -- option; an unknown command is reported as such below.
    let cmd := positional.head?.getD "help"
    -- The compiler's optimizations go with the design's.
    let flags : Flags := if opts.optimizes cmd then .optimized else .plain
    -- `check` reads the design as written too; every other command takes
    -- it as `opts` prepare it.
    let withTree := withDesign entries files opts cmd
    let withEntry (arg : String) (k : Entry → Output) := withTree arg fun e _ => k e
    -- `run` with a number of cycles, if given, and the stimulus, if any.
    let runWith (n : Option Nat) (e : Entry) : Output :=
      match opts.stimulus with
      | none => run mode e (n.getD 5) opts.plain opts.rtl
      | some path => withStimulus files path fun text =>
        runStimulus mode e path text n opts.plain opts.rtl
    let wrongOption := if cmd == "help" || commands.contains cmd then misapplied opts cmd else none
    if let some msg := wrongOption then misuse msg
    else
    match positional with
    | [] | ["help"] => { out := usage }
    | ["list"] => list entries
    | ["externs"] => externs
    | ["print", name] => withEntry name print
    | ["flatten", name] => withEntry name flatten
    | ["opt", name] => withEntry name (opt · opts.schedule)
    | ["check", name] => withTree name fun e tree => check e tree opts.schedule
    | ["run", name] => withEntry name (runWith none)
    | ["run", name, n] =>
      match n.toNat? with
      | some k => withEntry name (runWith (some k))
      | none => misuse s!"the number of cycles is a natural number, not {n}"
    | "fire" :: name :: rules => withEntry name (fire mode · rules)
    | ["verilog", name] => withEntry name (verilog · opts.externs flags)
    | ["images", name, dir] => withEntry name (images · dir flags)
    | ["parse", name] => withEntry name (parse name)
    | ["cpp", name] => withEntry name cpp
    | ["testbench", name] => withEntry name (testbench · flags)
    | cmd :: _ =>
      if commands.contains cmd then misuse s!"wrong arguments for {cmd}"
      else misuse s!"unknown command {cmd}"

/-! ## The program -/

/-- The files that `exec` looks up among the arguments `args`, read as
`splitOptions` reads them, for `main` to read first; each with whether to
read it only if it exists. They are the stimulus file, whatever its name,
and the design argument of a command that takes one: always if it ends in
`.tuna` (`isDesignFile`), only if it exists if it names no entry of
`entries`, and never if it names one. Arguments that do not split name no
file, as `exec` refuses them. Given the files read so far (`files`), they
are also the image files that the design file names (`file "rom.hex"`,
`Surface.Design.imagePaths`), relative to its directory (`imagePath`), if
it was read and parses: so `main` reads the arguments' files, then the
images of the design among them, and `exec` elaborates the design with
them (`withDesign`). -/
def filesToRead (args : List String) (entries : List Entry := all) (files : Files := []) :
    List (String × Bool) :=
  match splitOptions args with
  | .error _ => []
  | .ok (opts, positional) =>
    let design := match positional with
      | cmd :: arg :: _ =>
        if !designCommands.contains cmd then []
        else if isDesignFile arg then [(arg, false)]
        else if entries.any (·.name == arg) then []
        else [(arg, true)]
      | _ => []
    let images := design.flatMap fun (arg, _) =>
      match files.lookup arg with
      | some (.ok text) =>
        match Parse.design text with
        | .ok sd => sd.imagePaths.map fun p => (imagePath arg p, false)
        | .error _ => []
      | _ => []
    opts.stimulus.toList.map (·, false) ++ design ++ images

/-- The contents of the file `path`, or why it could not be read. -/
def readFile (path : String) : IO (Except String String) := do
  try return .ok (← IO.FS.readFile path)
  catch e => return .error (toString e)

/-- The program on the registry `entries`, as `tuna` (`Main.lean`) and the
test program of `Test/Cpp.lean` run it: reads the files its arguments name
(`filesToRead`), prints what `exec` says to, and returns its exit code. -/
def main (args : List String) (entries : List Entry := all) : IO UInt32 := do
  let readAll (paths : List (String × Bool)) (files : Files) : IO Files := do
    let new ← (paths.filter fun (p, _) => (files.lookup p).isNone).filterMapM
      fun (path, ifExists) => do
        if ifExists && !(← System.FilePath.pathExists path) then return none
        return some (path, ← readFile path)
    return files ++ new
  -- The arguments' files, then the image files of the design among them.
  let files ← readAll (filesToRead args entries) []
  let files ← readAll (filesToRead args entries files) files
  let r := exec args files entries
  for (path, text) in r.files do
    if let some dir := (System.FilePath.mk path).parent then IO.FS.createDirAll dir
    IO.FS.writeFile path text
  IO.print r.out
  IO.eprint r.err
  return r.code

end Tuna.Driver
