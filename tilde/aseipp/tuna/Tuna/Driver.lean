-- SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
-- SPDX-License-Identifier: Apache-2.0

module

public import Tuna.Kernel
public import Tuna.Flatten
public import Tuna.Lint
public import Tuna.Pretty
public import Tuna.Verilog
public import Tuna.Cpp
public import Tuna.Examples
public import Tuna.Elab

/-!
# The command-line driver

What the `tuna` program does, as a pure function from its arguments to
what it prints and its exit code (`Driver.exec`), so that tests can run it
while they elaborate and `Main.lean` only does the printing:

```
tuna list                                    one example per line
tuna externs                                 the library's externs (`Tuna.Externs`)
tuna print <example>                         the design in the concrete syntax
tuna flatten <example>                       the design flattened (`Design.flatten`)
tuna check <example>                         problems, unbound externs, unsupported memories, lints
tuna run <example> [cycles=5] [--mode M]     the cycle semantics, cycle by cycle
         [--stimulus F]                      ... driven by the stimulus F
tuna fire <example> <rule>... [--mode M]     the kernel, one rule at a time
tuna verilog <example> [--externs]           the design compiled to SystemVerilog
tuna parse <file>                            whether a design file parses and elaborates
tuna cpp <example>                           the design as a C++ simulator
```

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
the design replaces with its own. The driver stays pure:
`Main` reads the file of every argument that ends in `.tuna`, or that
names an existing file and no example, and hands the contents to `exec`
(`Files`). A file that does not parse or elaborate is reported as `tuna:
path:line:col: message`, with exit code 2.

`--mode` is `fjfj` (the default) or `strict`, and may appear anywhere;
so may `--flatten`, which makes every command take the example flattened
(`Design.flatten`), so that `tuna verilog --flatten fifoPipe` compiles a
design with sub-modules; `--plain`, which makes `run` print the plain
trace (`Cpp.runEvents`) that the C++ simulator of `cpp` prints;
`--externs`, which makes `verilog` print after the design the modules of
the library's externs that it instantiates (`Extern.verilog`, the modules
of `sv/tuna_externs.sv`), so that the output elaborates by itself; and
`--stimulus F`, for `run` only. A cycle of `run` is one tick of each of
the design's clocks, in the order the design declares them, with no
inputs driven and no resets asserted; outputs in the schedule are read
with argument 0. With `--stimulus F` the run is the events of the
stimulus file `F` instead (`Tuna.Stimulus`), and a number of cycles, if
given, makes it a run of that many cycles (`Stimulus.fit`); each tick's
line shows what the stimulus drives, reads and asserts. `Main` reads `F`
as it reads design files. Arguments that make no sense, an unknown
example and an unknown rule are reported on standard error with exit code
2, and so are a stimulus that does not parse (`tuna: F:line: message`)
and a design that `verilog` or `cpp` cannot compile (one whose top module
is not flat, unless flattened, or that has a memory of more than `2 ^ 20`
entries; for `verilog`, also one that calls a method of an instance of a
library extern with several arguments, which the library's module has one
port for). `print`,
`flatten` and `run --plain` refuse a memory of more than `2 ^ 20` entries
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
  "  tuna check <example>                      its problems, unbound externs and lints\n" ++
  "                                            (exit 1 if problems, unbound externs or\n" ++
  "                                            unsupported memories)\n" ++
  "  tuna run <example> [cycles] [--mode M]    cycles of the cycle semantics (default 5)\n" ++
  "           [--stimulus F]                   ... driven by the stimulus file F\n" ++
  "  tuna fire <example> <rule>... [--mode M]  rules one at a time in the kernel\n" ++
  "  tuna verilog <example> [--externs]        the design compiled to SystemVerilog\n" ++
  "  tuna parse <file>                         whether a design file parses and elaborates\n" ++
  "  tuna cpp <example>                        the design as a C++ simulator\n" ++
  "an <example> may also be a design file, path.tuna\n" ++
  "modes: fjfj (the default), strict\n" ++
  "--flatten: every command takes the example flattened\n" ++
  "--plain: run prints the plain trace, as the C++ simulator does\n" ++
  "--externs: verilog also prints the modules of the library's externs it uses\n" ++
  "--stimulus F: run runs the events of F, padded or cut to cycles if given\n"

/-- A usage error: the message and how to use the program, on standard
error, with exit code 2. -/
def misuse (msg : String) : Output :=
  { err := "tuna: " ++ msg ++ "\n" ++ usage, code := 2 }

/-- The options of a command line: the mode, if given, whether to
flatten the example first, whether `run` prints the plain trace, whether
`verilog` appends the library's modules, and the stimulus file `run`
runs, if given. -/
structure Options where
  mode : Option Mode := none
  flatten : Bool := false
  plain : Bool := false
  externs : Bool := false
  stimulus : Option String := none

/-- Takes `--mode M`, `--flatten`, `--plain`, `--externs` and `--stimulus
F` out of the arguments, wherever they are, and returns the options and
the other arguments in order. `--help` is the command `help`; any other argument
starting with `--` is an error. -/
def splitOptions : List String → Except String (Options × List String)
  | [] => .ok ({}, [])
  | ["--mode"] => .error "--mode needs a value: fjfj or strict"
  | "--mode" :: m :: rest =>
    match Mode.ofString? m, splitOptions rest with
    | none, _ => .error s!"unknown mode {m}; the modes are fjfj and strict"
    | _, .error e => .error e
    | some mode, .ok (opts, args) =>
      if opts.mode.isSome then .error "--mode given twice"
      else .ok ({ opts with mode := some mode }, args)
  | ["--stimulus"] => .error "--stimulus needs a file"
  | "--stimulus" :: f :: rest =>
    match splitOptions rest with
    | .error e => .error e
    | .ok (opts, args) =>
      if opts.stimulus.isSome then .error "--stimulus given twice"
      else .ok ({ opts with stimulus := some f }, args)
  | a :: rest =>
    match splitOptions rest with
    | .error e => .error e
    | .ok (opts, args) =>
      if a == "--help" || a == "-h" then .ok (opts, "help" :: args)
      else if a == "--flatten" then .ok ({ opts with flatten := true }, args)
      else if a == "--plain" then .ok ({ opts with plain := true }, args)
      else if a == "--externs" then .ok ({ opts with externs := true }, args)
      else if a.startsWith "--" then .error s!"unknown option {a}"
      else .ok (opts, a :: args)

/-- `n` things, with the plural when `n ≠ 1`: `1 lint`, `2 lints`. -/
def count (n : Nat) (what : String) : String :=
  s!"{n} {what}" ++ if n = 1 then "" else "s"

/-! ## Commands -/

/-- `tuna list`: the name of every example, one per line. -/
def list : Output :=
  { out := String.join (all.map (·.name ++ "\n")) }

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
  | whys => { err := s!"tuna: {e.name} cannot be {what}: {"; ".intercalate whys}\n", code := 2 }

/-- `tuna print`: the design in the concrete syntax (`Design.toString`),
which writes every memory the backends support exactly, and no other. -/
def print (e : Entry) : Output :=
  supported e "printed" fun _ => { out := e.design.toString width ++ "\n" }

/-- `tuna flatten`: the design flattened (`Design.flatten`), in the concrete
syntax: one module whose children are registers, memories, externs and the
tokens of the former sub-modules. -/
def flatten (e : Entry) : Output :=
  supported e "printed" fun _ => { out := e.design.flatten.toString width ++ "\n" }

/-- `tuna check`: a summary line, then every problem, every extern that
the example's oracle does not cover (`Externs.unbound`, against
`Entry.externs` and the library), every memory larger than the backends
support (`Design.unsupported`, with their message) and every lint, one per
line. The exit code is 1 if the design is not well formed, has an unbound
extern or has such a memory: it cannot run, simulate, compile or print as
it is. -/
def check (e : Entry) : Output :=
  let ps := e.design.problems
  let us := Externs.unbound e.externs e.design
  let ms := e.design.unsupported
  let ls := e.design.lints
  let verdict := if ps.isEmpty then "well formed" else count ps.length "problem"
  let unbound := if us.isEmpty then "" else ", " ++ count us.length "unbound extern"
  let large := match ms.length with
    | 0 => ""
    | 1 => ", 1 unsupported memory"
    | k => s!", {k} unsupported memories"
  let lines :=
    [s!"{e.name}: {verdict}{unbound}{large}, {count ls.length "lint"}"] ++
      ps.map (fun p => "  problem: " ++ toString p.format) ++
      us.map ("  unbound extern: " ++ ·) ++
      ms.map ("  unsupported: " ++ ·) ++
      ls.map (fun l => "  lint: " ++ toString l.format)
  { out := String.join (lines.map (· ++ "\n")),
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
initial state: a header, `{D.name}: {what}, mode M`, the initial state,
every event (`tickFormat`, `asyncFormat`), and the final state. -/
def runEvents (mode : Mode) (O : Oracle) (D : Design) (what : String)
    (evs : List (Design.CycleEvent D)) : Format :=
  let steps := Stimulus.run mode O D evs
  let final := (steps.getLast?.map (·.state)).getD (D.init O)
  Format.joinSep
    ([Format.text s!"{D.name}: {what}, mode {mode.name}",
      "initial: " ++ D.formatState O (D.init O)] ++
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
memory larger than the backends support. -/
def run (mode : Mode) (e : Entry) (n : Nat) (plain : Bool := false) : Output :=
  if plain then supported e "traced" fun _ => { out := Cpp.runPlain mode e.oracle e.design n }
  else { out := render (runDesign mode e.oracle e.design n) }

/-- `tuna run --stimulus`: the events of the stimulus `text`, read from
`path`, on the example under its oracle, as a run of `n` cycles if given
(`Stimulus.fit`), printed as `runEvents` does or with `plain` as the
plain trace (`Cpp.runEvents`, refused as by `run`); or the stimulus's
first error, `tuna: path:line: message`, with exit code 2. -/
def runStimulus (mode : Mode) (e : Entry) (path text : String) (n : Option Nat)
    (plain : Bool := false) : Output :=
  match Stimulus.parse e.design text with
  | .error err => { err := s!"tuna: {path}:{err.line}: {err.msg}\n", code := 2 }
  | .ok evs =>
    let evs := match n with
      | some n => Stimulus.fit e.design n evs
      | none => evs
    if plain then supported e "traced" fun _ => { out := Cpp.runEvents mode e.oracle e.design evs }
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
        | .reset rs => rs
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
    { err := s!"tuna: {e.name} has no rule named {", ".intercalate unknown}; " ++
        s!"its rules are {", ".intercalate e.design.ruleNames}\n",
      code := 2 }

/-- `tuna verilog`: the design compiled to circuits and printed as a
SystemVerilog module (`Design.toVerilog`), its instances of the library's
externs instances of the library's modules, which follow it if `externs`;
or why it cannot be compiled (its top module is not flat; it calls a
method of an instance of a library extern with several arguments). -/
def verilog (e : Entry) (externs : Bool := false) : Output :=
  match e.design.toVerilog Externs.all externs with
  | .ok v => { out := v }
  | .error why => { err := s!"tuna: {e.name} cannot be compiled: {why}\n", code := 2 }

/-- `tuna cpp`: the design as one C++ translation unit that simulates it
(`Design.toCpp`), with values of any width, if its top module is flat and
its memories are of a size every backend supports. -/
def cpp (e : Entry) : Output :=
  match e.design.toCpp with
  | .ok code => { out := code }
  | .error why => { err := s!"tuna: {e.name} cannot be compiled to C++: {why}\n", code := 2 }

/-- Runs `k` on the example called `name`, flattened if `flat`, or reports
that there is none. -/
def withEntry (flat : Bool) (name : String) (k : Entry → Output) : Output :=
  match find name with
  | some e => k (if flat then { e with design := e.design.flatten } else e)
  | none =>
    { err := s!"tuna: no example named {name}; `tuna list` lists them\n", code := 2 }

/-! ## Design files -/

/-- The design files the program was given, by the path as written: the
contents of each, or why it could not be read. `Main` reads them, so that
`exec` stays a function of its arguments. -/
abbrev Files := List (String × Except String String)

/-- Whether an argument can only be a design file: it ends in `.tuna`. -/
def isDesignFile (arg : String) : Bool := arg.endsWith ".tuna"

/-- Runs `k` on the design `arg` names, flattened if `flat`: the file of
that path if `Main` read one, and otherwise the example of that name
(`withEntry`). A file's design is named as it says, and its externs are
the library's (`Entry.of`). -/
def withDesign (files : Files) (flat : Bool) (arg : String) (k : Entry → Output) : Output :=
  match files.lookup arg with
  | some (.ok text) =>
    match Design.parse text with
    | .ok d => k (.of (if flat then d.flatten else d))
    | .error e => { err := s!"tuna: {arg}:{e.toString}\n", code := 2 }
  | some (.error msg) => { err := s!"tuna: cannot read {arg}: {msg}\n", code := 2 }
  | none =>
    if isDesignFile arg then { err := s!"tuna: cannot read {arg}\n", code := 2 }
    else withEntry flat arg k

/-- Runs `k` on the contents of the stimulus file `path`, which `Main`
read, or reports that it could not be read. -/
def withStimulus (files : Files) (path : String) (k : String → Output) : Output :=
  match files.lookup path with
  | some (.ok text) => k text
  | some (.error msg) => { err := s!"tuna: cannot read {path}: {msg}\n", code := 2 }
  | none => { err := s!"tuna: cannot read {path}\n", code := 2 }

/-- `tuna parse`: the design file parsed and elaborated, which is all
there is to say. -/
def parse (arg : String) (e : Entry) : Output :=
  { out := s!"{arg}: design {e.name}, {count e.design.size "instance"}, " ++
      s!"{count e.design.rules.length "rule"}\n" }

/-- The program: what it prints and its exit code, given its arguments and
the design files among them (`Files`). -/
def exec (args : List String) (files : Files := []) : Output :=
  match splitOptions args with
  | .error msg => misuse msg
  | .ok (opts, positional) =>
    let mode := opts.mode.getD .fjfj
    let withEntry := withDesign files opts.flatten
    -- `run` with a number of cycles, if given, and the stimulus, if any.
    let runWith (n : Option Nat) (e : Entry) : Output :=
      match opts.stimulus with
      | none => run mode e (n.getD 5) opts.plain
      | some path => withStimulus files path fun text => runStimulus mode e path text n opts.plain
    if opts.stimulus.isSome && positional.head? != some "run" then
      misuse "--stimulus is an option of run only"
    else
    match positional with
    | [] | ["help"] => { out := usage }
    | ["list"] => list
    | ["externs"] => externs
    | ["print", name] => withEntry name print
    | ["flatten", name] => withEntry name flatten
    | ["check", name] => withEntry name check
    | ["run", name] => withEntry name (runWith none)
    | ["run", name, n] =>
      match n.toNat? with
      | some k => withEntry name (runWith (some k))
      | none => misuse s!"the number of cycles is a natural number, not {n}"
    | "fire" :: name :: rules => withEntry name (fire mode · rules)
    | ["verilog", name] => withEntry name (verilog · opts.externs)
    | ["parse", name] => withEntry name (parse name)
    | ["cpp", name] => withEntry name cpp
    | cmd :: _ =>
      if ["list", "externs", "print", "flatten", "check", "run", "fire", "verilog", "parse",
          "cpp"].contains cmd then
        misuse s!"wrong arguments for {cmd}"
      else misuse s!"unknown command {cmd}"

end Tuna.Driver
