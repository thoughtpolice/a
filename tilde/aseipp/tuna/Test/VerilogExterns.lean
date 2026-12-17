-- SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
-- SPDX-License-Identifier: Apache-2.0

module

public import Tuna.Driver
public import Tuna.Examples
-- Lets `#guard` run the emitter while this module elaborates.
meta import Tuna.Driver
meta import Tuna.Examples

/-!
# The library's SystemVerilog modules

The modules of the library's externs (`Extern.verilog`, the file
`sv/tuna_externs.sv`) against what the emitter expects of them: every
module declares exactly the ports `Verilog.libraryPorts` derives from its
extern's interface, by direction, width and name, in that order; and every
instance of a library extern that `tuna verilog` prints, in every example
and in the designs here, connects exactly those ports. While this module
elaborates, the checks run on `Externs.verilogFile`; the test program
reads `sv/tuna_externs.sv` (its path is the argument `BUILD` gives it),
checks that it is that text, and runs the checks on what it read. No
SystemVerilog tool is in the build, so the modules are not elaborated or
simulated here (notes/design.md, "Externs", says how they were checked).
-/

-- Exposed so that the code generator sees the definitions here as other
-- modules would, which it insists on for code whose types mention them.
@[expose] public section

open Tuna Tuna.Examples Tuna.Verilog

namespace Tuna.VerilogExternsTest

/-- The words of a line, split at spaces and commas. -/
def words (line : String) : List String :=
  ((line.splitOn " ").flatMap (·.splitOn ",")).filter (· != "")

/-- The width a range says, `[31:0]` for 32, if it is one from 0. -/
def rangeWidth (r : String) : Option Nat :=
  match ((r.dropWhile (· == '[')).takeWhile (· != ']')).toString.splitOn ":" with
  | [hi, "0"] => hi.toNat?.map (· + 1)
  | _ => none

/-- A port as a module declares it, `input logic [15:0] read_arg,`: its
name, whether it is an input, its width. -/
def portDecl? (line : String) : Option (String × Bool × Nat) :=
  let dir : String → Option Bool
    | "input" => some true
    | "output" => some false
    | _ => none
  match words line with
  | [d, "logic", name] => (dir d).map fun i => (name, i, 1)
  | [d, "logic", r, name] => do
    let i ← dir d
    let w ← rangeWidth r
    return (name, i, w)
  | _ => none

/-- The ports module `name` of `text` declares, in order: the lines from
`module name (` to `);`, each a port; none if there is no such module or a
line between is no port declaration. -/
def modulePorts (text name : String) : Option (List (String × Bool × Nat)) :=
  match (text.splitOn "\n").dropWhile (· != s!"module {name} (") with
  | [] => none
  | _ :: rest => (rest.takeWhile (· != ");")).mapM portDecl?

/-- The ports the emitter connects for an instance of the library's `e`, as
`modulePorts` reads them. -/
def expected (e : Externs.Extern) : List (String × Bool × Nat) :=
  (libraryPorts (e.iface Externs.placeholder)).map fun p => (p.name, p.input, p.width)

/-- The names of the modules `text` declares, in order. -/
def moduleNames (text : String) : List String :=
  (text.splitOn "\n").filterMap fun l =>
    if l.startsWith "module " then (words l)[1]? else none

/-- What is wrong with `text` as the library's modules: every module of
`Externs.all`, in its order and no other, with the ports `expected` says. -/
def problems (text : String) : List String :=
  (if moduleNames text == Externs.all.map (·.name) then []
   else [s!"the modules are {moduleNames text}, not those of the library in its order"]) ++
  Externs.all.filterMap fun e =>
    match modulePorts text e.name with
    | none => some s!"module {e.name}: no module, or a port declaration that does not read"
    | some ps =>
      if ps == expected e then none
      else some s!"module {e.name} declares the ports {ps}, and the emitter connects {expected e}"

-- Each module, alone and in the file, has the ports the emitter connects.
#guard Externs.all.all fun e => modulePorts e.verilog e.name == some (expected e)
#guard problems Externs.verilogFile == []
#guard moduleNames Externs.verilogFile == ["tick", "random", "ddr"]
-- The ports, written out for one: the clock and the two resets, then no
-- `deq_arg` or `deq_rdy_arg`, since `deq` takes unit.
#guard modulePorts Externs.verilogFile "ddr" == some
  [("clk", true, 1), ("rst", true, 1), ("arst", true, 1), ("valid_ret", false, 1),
   ("data_ret", false, 32),
   ("deq_rdy", false, 1), ("deq_en", true, 1), ("read_rdy_arg", true, 16), ("read_rdy", false, 1),
   ("read_en", true, 1), ("read_arg", true, 16), ("write_rdy_arg", true, 48),
   ("write_rdy", false, 1), ("write_en", true, 1), ("write_arg", true, 48)]
-- The checks see a port that differs.
#guard (problems (Externs.verilogFile.replace "input  logic [15:0] read_arg"
  "input  logic [7:0] read_arg")).length == 1
#guard (problems (Externs.verilogFile.replace "output logic        seed_rdy"
  "input  logic        seed_rdy")).length == 1
-- The file is the modules, after a header with the license.
#guard Externs.verilogFile.startsWith "// SPDX-FileCopyrightText: © 2024-2026 Austin Seipp\n"
#guard Externs.all.all fun e => (Externs.verilogFile.splitOn e.verilog).length == 2
#guard Externs.all.all fun e =>
  e.verilog.endsWith "endmodule\n" && e.verilog.startsWith s!"// {e.name} "

/-! ## Instances -/

/-- The instances a module `v` prints, `  m i (` then a `    .p(x)` line per
port and `  );`: each module, instance and the ports it connects, in
order. -/
def instances (v : String) : List (String × String × List String) :=
  let step (acc : List (String × String × List String) × Option (String × String × List String))
      (l : String) :=
    match acc.2 with
    | some (m, i, ps) =>
      if l == "  );" then (acc.1 ++ [(m, i, ps)], none)
      else
        let port := ((l.dropWhile (· == ' ')).drop 1).takeWhile (· != '(')
        (acc.1, some (m, i, ps ++ [port.toString]))
    | none =>
      match words l with
      | [m, i, "("] =>
        if l.startsWith "  " && !l.startsWith "   " then (acc.1, some (m, i, [])) else acc
      | _ => acc
  ((v.splitOn "\n").foldl step ([], none)).1

/-- The instances of library modules `v` prints, and whether each connects
exactly the ports of its module, as `expected` says. -/
def libraryInstances (v : String) : List (String × Bool) :=
  (instances v).filterMap fun (m, i, ps) =>
    (Externs.all.find? (·.name == m)).map fun e => (i, ps == (expected e).map (·.1))

/-- How many instances of library externs `D` has (`Externs.find?`). -/
def boundCount (D : Design) : Nat :=
  (D.externs.filter fun (_, e, I) => (Externs.find? e I).isSome).length

/-- A design with `ddr` read on `clk` only, through a method, and resets on
both of its clocks: its instance connects every port, the unused ones idle,
`rst` to the synchronous reset of `clk` and `arst` to its asynchronous one;
the reset of `other` reaches it nowhere. -/
def peekText : String :=
  "design peek\nclock clk\nclock other\nreset r1 : sync @clk\nreset r2 : async @clk\n" ++
    "reset r3 : sync @other\nmodule top : { value word : unit -> bits 32 @clk }\n" ++
    s!"  {(Module.externLine "mem" "ddr" (Externs.Ddr.iface "clk")).pretty 1000}\n" ++
    "  method word(arg) =\n    mem.data\n  schedule clk = [value word]\n"

/-- `peekText`, elaborated. -/
def peek : Design := (Design.parse peekText).toOption.getD collatz.design

#guard peek.name == "peek"

/-- The designs whose library instances are checked: every example,
flattened, and `peek`. -/
def designs : List Design := (all.map (·.design.flatten)) ++ [peek]

-- Every instance of a library extern connects exactly its module's ports,
-- and every one is printed.
#guard designs.all fun D =>
  match D.toVerilog with
  | .ok v => (libraryInstances v).all (·.2) && (libraryInstances v).length == boundCount D
  | .error _ => false
#guard (designs.map fun D => (D.toVerilog.toOption.map (libraryInstances · |>.length)).getD 0) ==
  (List.replicate 18 0 ++ [3, 4, 0, 1])
-- The idle ports of `peek`'s instance, and its resets.
#guard ((peek.toVerilog.toOption.getD "").splitOn "\n").filter (·.startsWith "    .") ==
  ["    .clk(clk),", "    .rst(r1),", "    .arst(r2),", "    .valid_ret(),",
   "    .data_ret(mem_data_ret),",
   "    .deq_rdy(),", "    .deq_en(1'b0),", "    .read_rdy_arg('0),", "    .read_rdy(),",
   "    .read_en(1'b0),", "    .read_arg('0),", "    .write_rdy_arg('0),", "    .write_rdy(),",
   "    .write_en(1'b0),", "    .write_arg('0)"]

end Tuna.VerilogExternsTest

open Tuna Tuna.VerilogExternsTest in
/-- `check <file>` checks that the file is `Externs.verilogFile` and that
its modules have the ports the emitter connects; `print` prints
`Externs.verilogFile`, which `sv/tuna_externs.sv` is. -/
def main (args : List String) : IO UInt32 := do
  match args with
  | ["print"] => IO.print Externs.verilogFile; return 0
  | ["check", path] =>
    let text ← IO.FS.readFile path
    let ps := problems text
    for p in ps do IO.eprintln s!"{path}: {p}"
    if text != Externs.verilogFile then
      IO.eprintln (s!"{path} is not Tuna.Externs.verilogFile; print it again with " ++
        "`buck2 run depot-tilde//aseipp/tuna:verilog-externs--bin -- print " ++
        "> tilde/aseipp/tuna/sv/tuna_externs.sv`")
      return 1
    if !ps.isEmpty then return 1
    for e in Externs.all do
      IO.println s!"{path}: module {e.name}: the {(expected e).length} ports the emitter connects"
    return 0
  | _ => IO.eprintln "usage: verilog-externs--bin (print | check <file>)"; return 2
