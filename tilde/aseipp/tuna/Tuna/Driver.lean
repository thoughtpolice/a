-- SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
-- SPDX-License-Identifier: Apache-2.0

module

public import Tuna.Kernel
public import Tuna.Lint
public import Tuna.Pretty
public import Tuna.Examples

/-!
# The command-line driver

What the `tuna` program does, as a pure function from its arguments to
what it prints and its exit code (`Driver.exec`), so that tests can run it
while they elaborate and `Main.lean` only does the printing:

```
tuna list                                    one example per line
tuna print <example>                         the design in the concrete syntax
tuna check <example>                         problems and lints (exit 1 if problems)
tuna run <example> [cycles=5] [--mode M]     the cycle semantics, cycle by cycle
tuna fire <example> <rule>... [--mode M]     the kernel, one rule at a time
```

`--mode` is `fjfj` (the default) or `strict`, and may appear anywhere. A
cycle of `run` is one tick of each of the design's clocks, in the order
the design declares them, with no inputs driven and no resets asserted;
outputs in the schedule are read with argument 0. Arguments that make no
sense, an unknown example and an unknown rule are reported on standard
error with exit code 2.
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
  "  tuna print <example>                      the design in Tuna's syntax\n" ++
  "  tuna check <example>                      its problems and lints (exit 1 if problems)\n" ++
  "  tuna run <example> [cycles] [--mode M]    cycles of the cycle semantics (default 5)\n" ++
  "  tuna fire <example> <rule>... [--mode M]  rules one at a time in the kernel\n" ++
  "modes: fjfj (the default), strict\n"

/-- A usage error: the message and how to use the program, on standard
error, with exit code 2. -/
def misuse (msg : String) : Output :=
  { err := "tuna: " ++ msg ++ "\n" ++ usage, code := 2 }

/-- Takes `--mode M` out of the arguments, wherever it is, and returns the
mode, if given, and the other arguments in order. `--help` is the command
`help`; any other argument starting with `--` is an error. -/
def splitOptions : List String → Except String (Option Mode × List String)
  | [] => .ok (none, [])
  | ["--mode"] => .error "--mode needs a value: fjfj or strict"
  | "--mode" :: m :: rest =>
    match Mode.ofString? m, splitOptions rest with
    | none, _ => .error s!"unknown mode {m}; the modes are fjfj and strict"
    | _, .error e => .error e
    | some _, .ok (some _, _) => .error "--mode given twice"
    | some mode, .ok (none, args) => .ok (some mode, args)
  | a :: rest =>
    match splitOptions rest with
    | .error e => .error e
    | .ok (mode, args) =>
      if a == "--help" || a == "-h" then .ok (mode, "help" :: args)
      else if a.startsWith "--" then .error s!"unknown option {a}"
      else .ok (mode, a :: args)

/-- `n` things, with the plural when `n ≠ 1`: `1 lint`, `2 lints`. -/
def count (n : Nat) (what : String) : String :=
  s!"{n} {what}" ++ if n = 1 then "" else "s"

/-! ## Commands -/

/-- `tuna list`: the name of every example, one per line. -/
def list : Output :=
  { out := String.join (all.map (·.name ++ "\n")) }

/-- `tuna print`: the design in the concrete syntax (`Design.toString`). -/
def print (e : Entry) : Output :=
  { out := e.design.toString width ++ "\n" }

/-- `tuna check`: a summary line, then every problem and every lint, one
per line. The exit code is 1 if the design is not well formed. -/
def check (e : Entry) : Output :=
  let ps := e.design.problems
  let ls := e.design.lints
  let verdict := if ps.isEmpty then "well formed" else count ps.length "problem"
  let lines :=
    [s!"{e.name}: {verdict}, {count ls.length "lint"}"] ++
      ps.map (fun p => "  problem: " ++ toString p.format) ++
      ls.map (fun l => "  lint: " ++ toString l.format)
  { out := String.join (lines.map (· ++ "\n")), code := if ps.isEmpty then 0 else 1 }

/-- What one tick did, as `cycle k @c` and below it the rules that fired
and failed, the outputs read, and the state after the commit. -/
def tickFormat (O : Oracle) (D : Design) (k : Nat) (c : String) (r : TickResult D)
    (s : D.State O) : Format :=
  let outs := match r.out.format with
    | [] => Format.nil
    | fs => Format.line ++ "outputs: " ++ Format.joinSep fs ", "
  Format.text s!"cycle {k} @{c}" ++
    Format.nest 2 (Format.line ++ r.fired.format ++ outs ++ Format.line ++ "state: " ++
      D.formatState O s)

/-- `n` cycles of `D` under `O` in the cycle semantics, from the initial
state: a header, the initial state, every tick (`tickFormat`), and the
final state. -/
def runDesign (mode : Mode) (O : Oracle) (D : Design) (n : Nat) : Format :=
  let ticks := (List.range n).flatMap fun k => D.clocks.map fun c => (k + 1, c)
  let (final, steps) := ticks.foldl
    (fun (acc : D.State O × Array Format) (k, c) =>
      match D.tick mode O c (TickEnv.silent D.iface) acc.1 with
      | (s', r) => (s', acc.2.push (tickFormat O D k c r s')))
    (D.init O, #[])
  let clocks := match D.clocks with
    | [] => "no clock"
    | cs => ", ".intercalate cs
  Format.joinSep
    ([Format.text s!"{D.name}: {count n "cycle"} of {clocks}, mode {mode.name}",
      "initial: " ++ D.formatState O (D.init O)] ++ steps.toList ++
      ["final: " ++ D.formatState O final])
    Format.line

/-- `tuna run`: `runDesign` on the example under its oracle. -/
def run (mode : Mode) (e : Entry) (n : Nat) : Output :=
  { out := render (runDesign mode e.oracle e.design n) }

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

/-- Runs `k` on the example called `name`, or reports that there is none. -/
def withEntry (name : String) (k : Entry → Output) : Output :=
  match find name with
  | some e => k e
  | none =>
    { err := s!"tuna: no example named {name}; `tuna list` lists them\n", code := 2 }

/-- The program: what it prints and its exit code, given its arguments. -/
def exec (args : List String) : Output :=
  match splitOptions args with
  | .error msg => misuse msg
  | .ok (mode?, positional) =>
    let mode := mode?.getD .fjfj
    match positional with
    | [] | ["help"] => { out := usage }
    | ["list"] => list
    | ["print", name] => withEntry name print
    | ["check", name] => withEntry name check
    | ["run", name] => withEntry name (run mode · 5)
    | ["run", name, n] =>
      match n.toNat? with
      | some k => withEntry name (run mode · k)
      | none => misuse s!"the number of cycles is a natural number, not {n}"
    | "fire" :: name :: rules => withEntry name (fire mode · rules)
    | cmd :: _ =>
      if ["list", "print", "check", "run", "fire"].contains cmd then
        misuse s!"wrong arguments for {cmd}"
      else misuse s!"unknown command {cmd}"

end Tuna.Driver
